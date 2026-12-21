`timescale 1ns / 1ps
//=============================================================================================
// psram_phy_ddr : 1x 速率 DDR-SCLK 零气泡流式 QPI/SPI PSRAM PHY（面向 ESP-PSRAM64H 133 MHz）
//
// 相对 psram_phy_stream（半速率 2x 逻辑时钟）的核心演进：
//  1. 1x 速率 DDR-SCLK：逻辑域与 SCLK 同频（如 clk = 133.33 MHz -> SCLK = 133.33 MHz），
//     Fabric 周期放宽至 7.5 ns，彻底摆脱 2x 逻辑时钟瓶颈；单字节 QPI 仅需 2 个 clk。
//  2. 无毛刺双速初始化：init 阶段自动关闭 DDR 模式，通过同一 ODDR 输出 <=33 MHz 慢速分频
//     时钟（133 MHz -> /6 = 22.2 MHz），无需 BUFGMUX 或运行时切时钟。
//  3. 硬件透明 1 KB 跨页拆段 + tCEM (3us) 自动分段，满足 ESP-PSRAM64H 3.3V 133 MHz 非跨页规格。
//  4. 独立 rx_clk 输入（可与 clk 同相或经 MMCM CLKOUT1 相移）+ RX_EXTRA_CYC 微调读眼图采样点。
//  5. 与 psram_phy_stream 保持 100% 事务接口兼容，可直接替换。
//=============================================================================================

`default_nettype none

module psram_phy_ddr #(
    parameter integer CLK_FREQ_MHZ = 133,    // PHY 工作时钟（MHz，CLK_FREQ_HZ==0 时生效）
    parameter integer CLK_FREQ_HZ  = 0,      // 精确 PHY 时钟（Hz，>0 时优先用于保守取整）
    parameter integer TCEM_US      = 3,      // 最大 CS# 低电平时间预算（3us=105°C 保守，8us=85°C）
    parameter integer TCPH_NS      = 50,     // 事务/分段间 CS# 最小高电平时间（ns）
    parameter integer TCHD_NS      = 20,     // 末沿 SCK 后 CS# 最小保持时间（ns）
    parameter integer PAGE_BYTES   = 1024,   // 线性页边界（字节），跨页自动拆段
    parameter integer FORCE_SLOW   = 0,      // 1=QPI 数据段也强制慢速分频（调试/降频用）
    parameter integer RX_EXTRA_CYC = 0       // 0=标准 2 拍捕获管线; 1=额外延迟 1 拍
)(
    input  wire        clk,
    input  wire        rx_clk,               // RX IOB 采样时钟（同源 MMCM，0° 或相移）
    input  wire        rst_n,

    input  wire        txn_req,
    output reg         txn_gnt,
    input  wire        txn_wr,
    input  wire [7:0]  txn_cmd,
    input  wire [23:0] txn_addr,
    input  wire [15:0] txn_len,
    input  wire        txn_qcmd,
    output reg         txn_done,
    output reg         txn_err,
    input  wire        qpi_mode,

    input  wire [7:0]  wbyte,
    input  wire        wbyte_valid,
    output wire        wbyte_ready,

    output reg  [7:0]  rbyte,
    output reg         rbyte_valid,
    input  wire        rbyte_ready,

    output wire        csn,
    output wire        sclk,
    inout  wire [3:0]  io
);

    localparam [7:0] CMD_RDID = 8'h9F;

    // -------------------------------------------------------------------------
    // 时序与分段参数计算（编译期常量，按精确周期扣减避免 FORCE_SLOW 越界）
    // -------------------------------------------------------------------------
    localparam integer CLK_KHZ_CEIL  = (CLK_FREQ_HZ > 0) ? ((CLK_FREQ_HZ + 999) / 1000)
                                                         : (CLK_FREQ_MHZ * 1000);
    localparam integer CLK_KHZ_FLOOR = (CLK_FREQ_HZ > 0) ? (CLK_FREQ_HZ / 1000)
                                                         : (CLK_FREQ_MHZ * 1000);
    // init 慢速分频：保证 init 期间 SCLK <= 33 MHz（133MHz -> /6=22.2MHz；<=132MHz -> /4）
    localparam [1:0] INIT_DIV     = (CLK_KHZ_CEIL > 198000) ? 2'd3 :
                                    (CLK_KHZ_CEIL > 132000) ? 2'd2 : 2'd1;
    localparam integer CLK_PER_SCLK = (FORCE_SLOW != 0) ? ((INIT_DIV + 1) * 2) : 1;

    localparam integer PAGE_BITS    = $clog2(PAGE_BYTES);
    localparam integer HOLD_RAW     = (TCHD_NS * CLK_KHZ_CEIL + 999999) / 1000000;
    localparam integer GUARD_RAW    = (TCPH_NS * CLK_KHZ_CEIL + 999999) / 1000000;
    localparam integer HOLD_CYCLES  = (HOLD_RAW  < 3) ? 3 : HOLD_RAW;
    localparam integer GUARD_CYCLES = (GUARD_RAW < 2) ? 2 : GUARD_RAW;
    localparam integer TCEM_CYCLES  = (TCEM_US * CLK_KHZ_FLOOR) / 1000;

    // 周期级 tCEM 预算：扣除 14 SCLK 最坏协议头（cmd+addr+dummy）+ HOLD + 20 clk 前导与安全余量
    localparam integer DATA_CLK_BUDGET = TCEM_CYCLES - HOLD_CYCLES - 20 - (14 * CLK_PER_SCLK);
    localparam integer SEG_MAX_RAW     = (DATA_CLK_BUDGET > 0)
                                         ? (DATA_CLK_BUDGET / (2 * CLK_PER_SCLK)) : 1;
    localparam integer SEG_MAX_BYTES   = (SEG_MAX_RAW < 1)   ? 1   :
                                         (SEG_MAX_RAW > 256) ? 256 : SEG_MAX_RAW;

    localparam integer TCEM_LAST    = TCEM_CYCLES - 1;
    localparam integer HOLD_LAST    = HOLD_CYCLES - 1;
    localparam integer GUARD_LAST   = GUARD_CYCLES - 1;
    localparam integer TCEM_W       = (TCEM_CYCLES < 2)  ? 1 : $clog2(TCEM_CYCLES + 1);
    localparam integer HOLD_W       = (HOLD_CYCLES < 2)  ? 1 : $clog2(HOLD_CYCLES);
    localparam integer GUARD_W      = (GUARD_CYCLES < 2) ? 1 : $clog2(GUARD_CYCLES);

    // -------------------------------------------------------------------------
    // init 阶段判定（qpi_mode 拉高前走 <=33MHz 慢速分频；之后走 1x DDR 高速）
    // -------------------------------------------------------------------------
    reg init_phase;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)        init_phase <= 1'b1;
        else if (qpi_mode) init_phase <= 1'b0;
    end
    wire fast_ddr = (!init_phase) && (FORCE_SLOW == 0);
    reg  l_fast_ddr;   // 在 S_PREP 锁存，确保单段事务内不中途切换 ODDR 模式

    // -------------------------------------------------------------------------
    // IO 层（1x DDR-SCLK ODDR + 全引脚 IOB 寄存）
    // -------------------------------------------------------------------------
    reg        e_sck_slow;
    reg        e_ce_n;
    wire       e_sck_en;
    wire [3:0] e_dout;
    wire [3:0] e_douten;
    wire [3:0] e_din;

    qspi_io_ddr u_io (
        .clk        (clk),
        .rx_clk     (rx_clk),
        .rst_n      (rst_n),
        .sck_ddr_i  (l_fast_ddr),
        .sck_en_i   (e_sck_en),
        .sck_slow_i (e_sck_slow),
        .csn_i      (e_ce_n),
        .dout_i     (e_dout),
        .douten_i   (e_douten),
        .din_o      (e_din),
        .sclk_o     (sclk),
        .csn_o      (csn),
        .io         (io)
    );

    // -------------------------------------------------------------------------
    // tCEM 看门狗（监控实际引脚 csn）
    // -------------------------------------------------------------------------
    reg [TCEM_W-1:0] tcem_cnt;
    wire             cs_low = ~csn;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tcem_cnt <= {TCEM_W{1'b0}};
            txn_err  <= 1'b0;
        end else if (cs_low) begin
            if (tcem_cnt < TCEM_CYCLES[TCEM_W-1:0])
                tcem_cnt <= tcem_cnt + {{(TCEM_W-1){1'b0}}, 1'b1};
            txn_err <= (tcem_cnt >= TCEM_LAST[TCEM_W-1:0]);
        end else begin
            tcem_cnt <= {TCEM_W{1'b0}};
            txn_err  <= 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // 主状态机与分段计算
    // -------------------------------------------------------------------------
    localparam [2:0] S_IDLE  = 3'd0,
                     S_PREP  = 3'd1,
                     S_START = 3'd2,
                     S_RUN   = 3'd3,
                     S_HOLD  = 3'd4,
                     S_GUARD = 3'd5;

    reg [2:0]  st;
    reg        l_wr, l_rdid, l_short, l_qpi;
    reg [7:0]  l_cmd;
    reg [23:0] cur_addr;
    reg [15:0] remaining;
    reg [15:0] seg_bytes;

    reg [10:0]        tick;
    reg [10:0]        data_start;
    reg [10:0]        final_tick;
    reg               sck_lead;
    reg [1:0]         div_cnt;
    reg [HOLD_W-1:0]  hold_cnt;
    reg [GUARD_W-1:0] guard_cnt;

    wire div_hit   = (div_cnt >= INIT_DIV);
    wire seg_done  = (st == S_RUN) && (tick == final_tick);
    assign e_sck_en = (st == S_RUN) && sck_lead && (tick < final_tick);
    wire tick_step = (st == S_RUN) && sck_lead && (tick < final_tick) &&
                     (l_fast_ddr ? 1'b1 : (e_sck_slow && div_hit));

    // 写字节流预取寄存器（单字节流式，零气泡：QPI 每 2 clk 消耗 1 字节）
    reg [7:0]  tx_byte;
    reg        tx_loaded;
    reg [15:0] tx_left;

    wire in_data      = (st == S_RUN) && (tick >= data_start) && (tick < final_tick);
    wire [10:0] d_off = tick - data_start;
    wire tx_byte_end  = in_data && l_wr && tick_step && (l_qpi ? d_off[0] : (d_off[2:0] == 3'd7));
    wire tx_need_byte = (st == S_RUN) && l_wr && !l_short && (tx_left != 16'd0) &&
                        (!tx_loaded || tx_byte_end);
    assign wbyte_ready = tx_need_byte;

    // 下一段长度组合计算（1 KB 页边界 + tCEM 上限裁切）
    wire [15:0] page_rem_w = PAGE_BYTES[15:0] - {{(16-PAGE_BITS){1'b0}}, cur_addr[PAGE_BITS-1:0]};
    wire [15:0] cap_rem_w  = (remaining < page_rem_w) ? remaining : page_rem_w;
    wire [15:0] next_seg_w = (cap_rem_w < SEG_MAX_BYTES[15:0]) ? cap_rem_w : SEG_MAX_BYTES[15:0];

    // -------------------------------------------------------------------------
    // 发送数据与三态使能（组合逻辑直接送入 qspi_io_ddr IOB FF）
    // -------------------------------------------------------------------------
    wire [10:0] addr_off = tick - (l_qpi ? 11'd2 : 11'd8);
    wire [3:0]  addr_nib = cur_addr[23 - 4*addr_off[2:0] -: 4];
    wire        addr_bit = cur_addr[23 - addr_off[4:0]];

    wire [3:0] dout_qpi = (tick < 11'd2) ? (tick[0] ? l_cmd[3:0] : l_cmd[7:4]) :
                          (tick < 11'd8) ? addr_nib :
                                           (d_off[0] ? tx_byte[3:0] : tx_byte[7:4]);

    wire [3:0] dout_spi = (tick < 11'd8)  ? {3'b000, l_cmd[7 - tick[2:0]]} :
                          (tick < 11'd32) ? {3'b000, addr_bit} :
                                            4'b0000;

    assign e_dout = (st != S_RUN) ? 4'b0000 :
                    l_qpi         ? dout_qpi : dout_spi;

    wire [3:0] douten_qpi = (tick < 11'd8)  ? 4'b1111 :
                            (l_wr)          ? 4'b1111 : 4'b0000;
    wire [3:0] douten_spi = 4'b0001;

    assign e_douten = (st != S_RUN) ? 4'b0000 :
                      l_qpi         ? douten_qpi : douten_spi;

    // -------------------------------------------------------------------------
    // 接收捕获管线（对齐 qspi_io_ddr 2 clk 环回延迟；RX_EXTRA_CYC=1 时延 1 拍）
    // -------------------------------------------------------------------------
    wire cap_en      = in_data && !l_wr && tick_step;
    wire cap_b_end   = l_qpi ? d_off[0] : (d_off[2:0] == 3'd7);

    reg       cap_en_d1, cap_en_d2, cap_en_d3;
    reg       cap_quad_d1, cap_quad_d2, cap_quad_d3;
    reg       cap_bend_d1, cap_bend_d2, cap_bend_d3;
    reg [7:0] rx_shift;

    wire cap_fire = (RX_EXTRA_CYC != 0) ? cap_en_d3   : cap_en_d2;
    wire cap_quad = (RX_EXTRA_CYC != 0) ? cap_quad_d3 : cap_quad_d2;
    wire cap_bend = (RX_EXTRA_CYC != 0) ? cap_bend_d3 : cap_bend_d2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cap_en_d1   <= 1'b0;
            cap_en_d2   <= 1'b0;
            cap_en_d3   <= 1'b0;
            cap_quad_d1 <= 1'b0;
            cap_quad_d2 <= 1'b0;
            cap_quad_d3 <= 1'b0;
            cap_bend_d1 <= 1'b0;
            cap_bend_d2 <= 1'b0;
            cap_bend_d3 <= 1'b0;
            rx_shift    <= 8'd0;
            rbyte       <= 8'd0;
            rbyte_valid <= 1'b0;
        end else begin
            cap_en_d1   <= cap_en;
            cap_en_d2   <= cap_en_d1;
            cap_en_d3   <= cap_en_d2;
            cap_quad_d1 <= l_qpi;
            cap_quad_d2 <= cap_quad_d1;
            cap_quad_d3 <= cap_quad_d2;
            cap_bend_d1 <= cap_b_end;
            cap_bend_d2 <= cap_bend_d1;
            cap_bend_d3 <= cap_bend_d2;

            if (rbyte_valid && rbyte_ready)
                rbyte_valid <= 1'b0;

            if (cap_fire) begin
                if (cap_quad) begin
                    rx_shift <= {rx_shift[3:0], e_din};
                    if (cap_bend) begin
                        rbyte       <= {rx_shift[3:0], e_din};
                        rbyte_valid <= 1'b1;
                    end
                end else begin
                    rx_shift <= {rx_shift[6:0], e_din[1]};
                    if (cap_bend) begin
                        rbyte       <= {rx_shift[6:0], e_din[1]};
                        rbyte_valid <= 1'b1;
                    end
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // 主控制 FSM
    // -------------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st         <= S_IDLE;
            txn_gnt    <= 1'b0;
            txn_done   <= 1'b0;
            l_wr       <= 1'b0;
            l_rdid     <= 1'b0;
            l_short    <= 1'b0;
            l_qpi      <= 1'b0;
            l_fast_ddr <= 1'b0;
            l_cmd      <= 8'd0;
            cur_addr   <= 24'd0;
            remaining  <= 16'd0;
            seg_bytes  <= 16'd0;
            tick       <= 11'd0;
            data_start <= 11'd0;
            final_tick <= 11'd0;
            e_sck_slow <= 1'b0;
            e_ce_n     <= 1'b1;
            sck_lead   <= 1'b0;
            div_cnt    <= 2'd0;
            hold_cnt   <= {HOLD_W{1'b0}};
            guard_cnt  <= {GUARD_W{1'b0}};
            tx_byte    <= 8'd0;
            tx_loaded  <= 1'b0;
            tx_left    <= 16'd0;
        end else begin
            txn_gnt  <= 1'b0;
            txn_done <= 1'b0;

            case (st)
                S_IDLE: begin
                    e_sck_slow <= 1'b0;
                    e_ce_n     <= 1'b1;
                    if (txn_req) begin
                        txn_gnt   <= 1'b1;
                        l_wr      <= txn_wr;
                        l_cmd     <= txn_cmd;
                        l_short   <= (txn_len == 16'd0);
                        l_rdid    <= (txn_cmd == CMD_RDID);
                        l_qpi     <= (txn_len == 16'd0) ? txn_qcmd :
                                     (txn_cmd == CMD_RDID) ? 1'b0 : qpi_mode;
                        cur_addr  <= (txn_cmd == CMD_RDID || txn_len == 16'd0) ? 24'd0 : txn_addr;
                        remaining <= (txn_cmd == CMD_RDID) ? 16'd2 : txn_len;
                        st        <= S_PREP;
                    end
                end

                S_PREP: begin
                    l_fast_ddr <= fast_ddr;
                    if (l_short) begin
                        seg_bytes  <= 16'd0;
                        data_start <= l_qpi ? 11'd2 : 11'd8;
                    end else if (l_rdid) begin
                        seg_bytes  <= 16'd2;
                        data_start <= 11'd32;
                    end else begin
                        seg_bytes  <= next_seg_w;
                        data_start <= (l_qpi ? 11'd8 : 11'd32) + (l_wr ? 11'd0 : 11'd6);
                    end
                    st <= S_START;
                end

                S_START: begin
                    if (l_short) begin
                        final_tick <= data_start;
                        tx_left    <= 16'd0;
                    end else if (l_rdid) begin
                        final_tick <= 11'd48;
                        tx_left    <= 16'd0;
                    end else begin
                        final_tick <= data_start +
                                      (l_qpi ? {seg_bytes[9:0], 1'b0} : {seg_bytes[7:0], 3'b000});
                        tx_left    <= l_wr ? seg_bytes : 16'd0;
                    end
                    tick       <= 11'd0;
                    e_ce_n     <= 1'b0;                      // 拉低 CS#，首拍留出 tCSP
                    e_sck_slow <= 1'b0;
                    sck_lead   <= 1'b0;
                    div_cnt    <= 2'd0;
                    tx_loaded  <= 1'b0;
                    st         <= S_RUN;
                end

                S_RUN: begin
                    if (tx_need_byte && wbyte_valid) begin
                        tx_byte   <= wbyte;
                        tx_loaded <= 1'b1;
                        tx_left   <= tx_left - 16'd1;
                    end else if (tx_byte_end) begin
                        tx_loaded <= 1'b0;
                    end

                    if (seg_done) begin
                        e_sck_slow <= 1'b0;
                        hold_cnt   <= {HOLD_W{1'b0}};
                        st         <= S_HOLD;
                    end else if (!sck_lead) begin
                        sck_lead   <= 1'b1;                  // 1 拍 tCSP 前导（+0.5 拍居中 = 11.25 ns @133M）
                        e_sck_slow <= 1'b0;
                        div_cnt    <= 2'd0;
                    end else if (l_fast_ddr) begin
                        // 1x DDR 高速：每拍输出 1 个完整 SCLK 脉冲，tick 每拍 +1
                        tick <= tick + 11'd1;
                    end else begin
                        // 慢速 init/读 ID：通过 div_cnt 分频翻转 e_sck_slow
                        div_cnt <= div_hit ? 2'd0 : div_cnt + 2'd1;
                        if (div_hit) begin
                            e_sck_slow <= ~e_sck_slow;
                            if (e_sck_slow)
                                tick <= tick + 11'd1;
                        end
                    end
                end

                S_HOLD: begin
                    e_sck_slow <= 1'b0;
                    if (hold_cnt == HOLD_LAST[HOLD_W-1:0]) begin
                        e_ce_n    <= 1'b1;
                        guard_cnt <= {GUARD_W{1'b0}};
                        st        <= S_GUARD;
                    end else begin
                        hold_cnt <= hold_cnt + {{(HOLD_W-1){1'b0}}, 1'b1};
                    end
                end

                S_GUARD: begin
                    e_sck_slow <= 1'b0;
                    e_ce_n     <= 1'b1;
                    if (!csn) begin
                        guard_cnt <= {GUARD_W{1'b0}};
                    end else if (guard_cnt == GUARD_LAST[GUARD_W-1:0]) begin
                        if (!l_short && !l_rdid && (remaining > seg_bytes)) begin
                            remaining <= remaining - seg_bytes;
                            cur_addr  <= cur_addr + {8'd0, seg_bytes};
                            st        <= S_PREP;
                        end else begin
                            txn_done <= 1'b1;
                            st       <= S_IDLE;
                        end
                    end else begin
                        guard_cnt <= guard_cnt + {{(GUARD_W-1){1'b0}}, 1'b1};
                    end
                end

                default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
