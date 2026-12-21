`timescale 1ns / 1ps
//=============================================================================================
// psram_phy_stream : 流式零气泡 QSPI/QPI PSRAM PHY（Phase 3，替代 psram_phy_ef + qspi_engine_ef）
//
// 核心特性：
//  1. 零 256-bit 并行缓存：单字节 TX/RX 移位流式收发，消除写前 32 拍装填与读后 32 拍推出，
//     同时相比原 psram_phy_ef + qspi_engine_ef 节省 ~800 LUT / ~600 FF。
//  2. 硬件自动分段：单笔事务超过 1 KB 页边界（PAGE_BYTES）或 tCEM 安全预算时自动拉高 CS#
//     保持 tCPH 后无缝续传，无需运行时切时钟，对上层 psram_ctrl_core 完全透明。
//  3. 保守物料兼容默认参数：TCEM_US=3（105°C 扩展温安全）、TCPH_NS=50、TCHD_NS=20、
//     PAGE_BYTES=1024，全部支持顶层参数微调；init 阶段自动分频至 <=33 MHz（9F 兼容）。
//  4. 全引脚经 qspi_io 打包至 Artix-7 IOB（ODDR sclk + OLOGIC/ILOGIC FF），2 clk 确定性环回。
//=============================================================================================

`default_nettype none

module psram_phy_stream #(
    parameter integer CLK_FREQ_MHZ = 125,    // PHY 工作时钟（MHz，CLK_FREQ_HZ==0 时生效）
    parameter integer CLK_FREQ_HZ  = 0,      // 精确 PHY 时钟（Hz，>0 时优先用于保守取整）
    parameter integer TCEM_US      = 3,      // 最大 CS# 低电平时间预算（3us=105°C 保守，8us=85°C）
    parameter integer TCPH_NS      = 50,     // 事务/分段间 CS# 最小高电平时间（ns）
    parameter integer TCHD_NS      = 20,     // 末沿 SCK 后 CS# 最小保持时间（ns）
    parameter integer PAGE_BYTES   = 1024,   // 线性页边界（字节），跨页自动拆段
    parameter integer FORCE_SLOW   = 0,      // 1=QPI 数据段也强制慢速分频（调试/降频用）
    parameter integer RX_EXTRA_CYC = 0       // 0=2拍环回(<=80MHz); 1=3拍环回(>=100MHz 高速采样试验)
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire        txn_req,
    output reg         txn_gnt,
    input  wire        txn_wr,
    input  wire [7:0]  txn_cmd,
    input  wire [23:0] txn_addr,
    input  wire [15:0] txn_len,
    input  wire        txn_qcmd,     // 纯命令按 QPI 格式执行（init 双格式前导）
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
    // init 慢速分频：保证 init 期间 SCLK <= 33 MHz（125MHz -> /4=31.25MHz；160MHz -> /6=26.67MHz；200~216MHz -> /8=25~27MHz）
    localparam [1:0] INIT_DIV     = (CLK_KHZ_CEIL > 198000) ? 2'd3 :
                                    (CLK_KHZ_CEIL > 132000) ? 2'd2 : 2'd1;
    localparam integer CLK_PER_SCLK = (FORCE_SLOW != 0) ? ((INIT_DIV + 1) * 2) : 2;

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
    // init 阶段判定（qpi_mode 拉高前全部走 <=33MHz 慢速分频）
    // -------------------------------------------------------------------------
    reg init_phase;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)        init_phase <= 1'b1;
        else if (qpi_mode) init_phase <= 1'b0;
    end
    wire [1:0] cur_sck_div = (init_phase || FORCE_SLOW != 0) ? INIT_DIV : 2'd0;

    // -------------------------------------------------------------------------
    // IO 层（全引脚 IOB 寄存 + ODDR sclk，2 clk 确定性环回）
    // -------------------------------------------------------------------------
    reg        e_sck;
    reg        e_ce_n;
    wire [3:0] e_dout;
    wire [3:0] e_douten;
    wire [3:0] e_din;

    qspi_io u_io (
        .clk      (clk),
        .rst_n    (rst_n),
        .sck_i    (e_sck),
        .csn_i    (e_ce_n),
        .dout_i   (e_dout),
        .douten_i (e_douten),
        .din_o    (e_din),
        .sclk_o   (sclk),
        .csn_o    (csn),
        .io       (io)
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

    // 串行相位计数器（支持最大 256B QPI = 526 ticks，11 位足够）
    reg [10:0]        tick;
    reg [10:0]        data_start;
    reg [10:0]        final_tick;
    reg               sck_lead;
    reg [1:0]         div_cnt;
    reg [HOLD_W-1:0]  hold_cnt;
    reg [GUARD_W-1:0] guard_cnt;

    wire div_hit   = (cur_sck_div == 2'd0) || (div_cnt >= cur_sck_div);
    wire tick_step = (st == S_RUN) && sck_lead && e_sck && div_hit && (tick < final_tick);
    wire seg_done  = (st == S_RUN) && (tick == final_tick);

    // 写字节流预取寄存器（单字节流式，零气泡）
    reg [7:0]  tx_byte;
    reg        tx_loaded;
    reg [15:0] tx_left;        // 当前分段还需从 core 取走的字节数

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
    // 发送数据与三态使能（组合逻辑直接送入 qspi_io IOB FF）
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
    // 接收捕获管线（精确对齐 qspi_io 2 clk 环回延迟；RX_EXTRA_CYC=1 时额外延 1 拍用于 >=100MHz 高速标定）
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
            l_cmd      <= 8'd0;
            cur_addr   <= 24'd0;
            remaining  <= 16'd0;
            seg_bytes  <= 16'd0;
            tick       <= 11'd0;
            data_start <= 11'd0;
            final_tick <= 11'd0;
            e_sck      <= 1'b0;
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
                    e_sck  <= 1'b0;
                    e_ce_n <= 1'b1;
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

                // 流水第一拍：完成 1 KB 页边界 + tCEM 上限裁切，切断 200 MHz 组合关键路径
                S_PREP: begin
                    if (l_short) begin
                        seg_bytes  <= 16'd0;
                        data_start <= l_qpi ? 11'd2 : 11'd8;
                    end else if (l_rdid) begin
                        seg_bytes  <= 16'd2;
                        data_start <= 11'd32;               // SPI 8 cmd + 24 addr
                    end else begin
                        seg_bytes  <= next_seg_w;
                        data_start <= (l_qpi ? 11'd8 : 11'd32) + (l_wr ? 11'd0 : 11'd6);
                    end
                    st <= S_START;
                end

                // 流水第二拍：基于已寄存的 seg_bytes / data_start 计算 final_tick 并拉低 CS#
                S_START: begin
                    if (l_short) begin
                        final_tick <= data_start;
                        tx_left    <= 16'd0;
                    end else if (l_rdid) begin
                        final_tick <= 11'd48;               // + 16 bit (MFID + KGD)
                        tx_left    <= 16'd0;
                    end else begin
                        final_tick <= data_start +
                                      (l_qpi ? {seg_bytes[9:0], 1'b0} : {seg_bytes[7:0], 3'b000});
                        tx_left    <= l_wr ? seg_bytes : 16'd0;
                    end
                    tick      <= 11'd0;
                    e_ce_n    <= 1'b0;                      // 拉低 CS#，首拍留出 tCSP
                    e_sck     <= 1'b0;
                    sck_lead  <= 1'b0;
                    div_cnt   <= 2'd0;
                    tx_loaded <= 1'b0;
                    st        <= S_RUN;
                end

                S_RUN: begin
                    // 写字节流预取（在发 cmd/addr 期间提前锁存首字节，之后零气泡衔接）
                    if (tx_need_byte && wbyte_valid) begin
                        tx_byte   <= wbyte;
                        tx_loaded <= 1'b1;
                        tx_left   <= tx_left - 16'd1;
                    end else if (tx_byte_end) begin
                        tx_loaded <= 1'b0;
                    end

                    if (seg_done) begin
                        e_sck    <= 1'b0;
                        hold_cnt <= {HOLD_W{1'b0}};
                        st       <= S_HOLD;
                    end else begin
                        div_cnt <= div_hit ? 2'd0 : div_cnt + 2'd1;
                        if (!sck_lead) begin
                            sck_lead <= 1'b1;
                            e_sck    <= 1'b0;
                        end else if (div_hit) begin
                            e_sck <= ~e_sck;
                            if (e_sck)
                                tick <= tick + 11'd1;
                        end
                    end
                end

                S_HOLD: begin
                    e_sck <= 1'b0;
                    if (hold_cnt == HOLD_LAST[HOLD_W-1:0]) begin
                        e_ce_n    <= 1'b1;                  // 结束 tCHD 保持，释放 CS#
                        guard_cnt <= {GUARD_W{1'b0}};
                        st        <= S_GUARD;
                    end else begin
                        hold_cnt <= hold_cnt + {{(HOLD_W-1){1'b0}}, 1'b1};
                    end
                end

                S_GUARD: begin
                    e_sck  <= 1'b0;
                    e_ce_n <= 1'b1;
                    if (!csn) begin
                        guard_cnt <= {GUARD_W{1'b0}};       // 等待 IOB csn 实际拉高
                    end else if (guard_cnt == GUARD_LAST[GUARD_W-1:0]) begin
                        if (!l_short && !l_rdid && (remaining > seg_bytes)) begin
                            remaining <= remaining - seg_bytes;
                            cur_addr  <= cur_addr + {8'd0, seg_bytes};
                            st        <= S_PREP;            // 自动续传下一分段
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
