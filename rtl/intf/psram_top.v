`timescale 1ns / 1ps
//=============================================================================================
// psram_top v3 : 上板顶层（USB3 数据通道 + 内置自测）
//
// 时钟：全部逻辑在 xillyusb 输出的 bus_clk 单域（GT refclk 125MHz 派生，实测 420MB/s）。
//       sclk = bus_clk/2（62.5MHz，84MHz 免训练档内）；tPU 参数按 125MHz 传（偏长无害）。
// 自测：上电 init 后自动写 8×32B -> 读回比对（led0 心跳=PASS / led1=FAIL 或 USB 链路未起）。
// USB3 数据通道（XillyUSB，PC 侧 Git Bash）：
//   dd if=data.bin of=\\\\.\\xillyusb_00_write_32 bs=32k   # 从 PSRAM 偏移 0 开始写
//   dd if=\\\\.\\xillyusb_00_read_32 of=out.bin bs=32k     # 从 PSRAM 偏移 0 开始读
//   通道 open 下降沿归零地址指针；写尾非 32B 倍数部分被丢弃。
// SIM_NO_USB：仿真分支——不含 xillyusb（edf 网表不可仿真），bus_clk=sys_clk。
//=============================================================================================

module psram_top #(
    parameter integer INIT_US    = 150,          // tPU（上电等待）
    parameter [19:0] POR_CYCLES  = 20'd1000000   // 内部 POR 计数（仿真调小）
)(
    input  wire        sys_clk,       // 50MHz（E15）——仅仿真分支用作 bus_clk；综合分支不用

    // ---- PSRAM 引脚 ----
    output wire        psram_csn,
    output wire        psram_sclk,
    inout  wire [3:0]  psram_io,

    // ---- USB3（GT）----
    input  wire        gtx_refclk_p,  // 125MHz（B6/B5）
    input  wire        gtx_refclk_n,
    input  wire        gtx_rxp,       // E4
    input  wire        gtx_rxn,
    output wire        gtx_txp,       // H2
    output wire        gtx_txn,

    // ---- LED（载板只有 2 个：U10=PL_LED / K18=PL_LED1）----
    output wire [1:0]  led
);

    //------------------------------------------------------------------ USB/桥共享信号（先于分支声明）
    wire        u_w_wren;
    wire [31:0] u_w_data;
    wire        u_r_rden;
    wire        w_full, r_empty, bridge_w_full;
    wire [31:0] r_data;
    wire        u_w_open, u_r_open;

`ifdef SIM_NO_USB
    //------------------------------------------------------------------ 仿真：bus_clk = sys_clk
    wire bus_clk = sys_clk;
    wire usb_link = 1'b1;
    assign u_w_wren = 1'b0;
    assign u_w_data = 32'd0;
    assign u_r_rden = 1'b0;
`else
    //------------------------------------------------------------------ xillyusb（网表 + GT）
    wire bus_clk;
    wire quiesce;
    wire [7:0]  gpio_led;

    xillyusb xillyusb_ins (
        .user_w_write_32_wren (u_w_wren),
        .user_w_write_32_data (u_w_data),
        .user_w_write_32_full (w_full),
        .user_w_write_32_open (u_w_open),
        // 其余通道按"不使用"绑死：写通道永远满、读通道永远空
        .user_w_write_8_wren  (), .user_w_write_8_data (), .user_w_write_8_full (1'b1), .user_w_write_8_open (),
        .user_w_mem_8_wren    (), .user_w_mem_8_data    (), .user_w_mem_8_full    (1'b1), .user_w_mem_8_open    (),
        .user_r_mem_8_rden    (), .user_r_mem_8_data  (8'd0), .user_r_mem_8_empty  (1'b1), .user_r_mem_8_eof  (1'b0),
        .user_r_mem_8_open    (), .user_mem_8_addr     (), .user_mem_8_addr_update (),
        .user_r_read_32_rden  (u_r_rden), .user_r_read_32_eof  (1'b0), .user_r_read_32_open (u_r_open),
        .user_r_read_32_data  (r_data), .user_r_read_32_empty(r_empty),
        .user_r_read_8_rden   (), .user_r_read_8_eof   (1'b0), .user_r_read_8_open  (),
        .user_r_read_8_data   (8'd0), .user_r_read_8_empty (1'b1),
        .gtx_refclk_n(gtx_refclk_n), .gtx_refclk_p(gtx_refclk_p),
        .gtx_rxn(gtx_rxn), .gtx_rxp(gtx_rxp), .gtx_txn(gtx_txn), .gtx_txp(gtx_txp),
        .gpio_led(gpio_led),
        .bus_clk(bus_clk), .quiesce(quiesce)
    );
    wire usb_link = gpio_led[0];
`endif

    //------------------------------------------------------------------ POR + 复位同步（bus_clk 域）
    reg [19:0] por_cnt = 20'd0;
    wire       por_done = (por_cnt >= POR_CYCLES);
    always @(posedge bus_clk)
        if (!por_done) por_cnt <= por_cnt + 1'b1;

    reg [1:0] rst_sync;
    wire rst_n = rst_sync[1];
    always @(posedge bus_clk)
        if (!por_done) rst_sync <= 2'b00;
        else           rst_sync <= {rst_sync[0], 1'b1};

    //------------------------------------------------------------------ PSRAM 控制链（bus_clk 域）
    // 引擎频率参数按 bus_clk=125MHz 传（GT 派生）；tPU 偏长无害；sclk=62.5MHz 免训练档内
    wire         txn_req, txn_wr, txn_gnt, txn_done, txn_err;
    wire         txn_qcmd;
    wire [7:0]   txn_cmd;
    wire [23:0]  txn_addr;
    wire [15:0]  txn_len;
    wire [7:0]   wbyte;
    wire         wbyte_valid, wbyte_ready;
    wire [7:0]   rbyte;
    wire         rbyte_valid, rbyte_ready;
    wire         qpi_mode;
    wire         init_done, cal_pass;
    wire [7:0]   dbg_info;

    wire         wr_ready;
    wire         rd_accept;
    wire [31:0]  rd_data;
    wire         rd_valid;
    wire         rd_ready;
    wire         wr_busy;      // core 写事务在飞 -> 桥的写→读顺序屏障（P1）
`ifdef SIM_NO_USB
    assign u_w_open = 1'b0;
    assign u_r_open = 1'b0;
`endif

    // native 口网线（双主 mux 输出）
    wire [22:0]  wr_addr;
    wire [5:0]   wr_len;
    wire [31:0]  wr_data;
    wire         wr_valid;
    wire [22:0]  rd_addr;
    wire [5:0]   rd_len;
    wire         rd_req;
    // 双主 mux：自测（上电一次）与 USB 桥（PC）分时使用 native 口
    reg  [22:0]  st_wr_addr, st_rd_addr;
    reg  [5:0]   st_wr_len, st_rd_len;
    reg  [31:0]  st_wr_data;
    reg          st_wr_valid, st_rd_req, st_rd_ready;
    wire [22:0]  bw_wr_addr, bw_rd_addr;
    wire [31:0]  bw_wr_data;
    wire         bw_wr_valid, bw_rd_req;
    wire         use_bridge;

    psram_native_wrap #(
        .DW           (32),
        .AW           (23),
        .BURST_BYTES  (32),
        .CLK_FREQ_MHZ (125),         // bus_clk 假设 125MHz（GT 派生）
        .INIT_US      (INIT_US)
    ) u_native (
        .clk(bus_clk), .rst_n(rst_n),
        .wr_addr(wr_addr), .wr_len(wr_len), .wr_data(wr_data),
        .wr_valid(wr_valid), .wr_ready(wr_ready),
        .rd_addr(rd_addr), .rd_len(rd_len), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(rd_ready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_busy(wr_busy), .rd_busy(),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );

    psram_phy_ef #(
        .DATA_BYTES(32),
        .CLK_FREQ_MHZ(125),          // 与引擎一致（tCEM 看门狗换算）
        .TCEM_US(8)
    ) u_phy (
        .clk(bus_clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd),
        .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(psram_csn), .sclk(psram_sclk), .io(psram_io)
    );

    //------------------------------------------------------------------ USB3 桥（PC <-> PSRAM）
    psram_usb_bridge #(.AW(23)) u_bridge (
        .bus_clk(bus_clk), .rst_n(rst_n && use_bridge),
        .w_wren(u_w_wren), .w_data(u_w_data), .w_full(bridge_w_full), .w_open(u_w_open),
        .r_rden(u_r_rden), .r_data(r_data), .r_empty(r_empty), .r_eof(), .r_open(u_r_open),
        .wr_addr(bw_wr_addr), .wr_data(bw_wr_data),
        .wr_valid(bw_wr_valid), .wr_ready(wr_ready && use_bridge), .wr_busy(wr_busy),
        .rd_addr(bw_rd_addr), .rd_req(bw_rd_req), .rd_accept(rd_accept && use_bridge),
        .rd_data(rd_data), .rd_valid(rd_valid && use_bridge), .rd_ready(rd_ready)
    );

    //------------------------------------------------------------------ 双主 mux
    localparam integer NBURST = 8;
    localparam [2:0] T_IDLE=3'd0, T_WR=3'd1, T_WWAIT=3'd2, T_RD=3'd3,
                     T_RWAIT=3'd4, T_CHK=3'd5, T_DONE=3'd6, T_FAIL=3'd7;
    reg [2:0]  tst;
    reg [2:0]  burst_i, beat_i;
    assign use_bridge = (tst == T_DONE);
    assign w_full = !use_bridge || bridge_w_full;
    assign wr_addr  = use_bridge ? bw_wr_addr  : st_wr_addr;
    assign wr_len   = use_bridge ? 6'd32       : st_wr_len;
    assign wr_data  = use_bridge ? bw_wr_data  : st_wr_data;
    assign wr_valid = use_bridge ? bw_wr_valid : st_wr_valid;
    assign rd_addr  = use_bridge ? bw_rd_addr  : st_rd_addr;
    assign rd_len   = use_bridge ? 6'd32       : st_rd_len;
    assign rd_req   = use_bridge ? bw_rd_req   : st_rd_req;
    assign rd_ready = use_bridge ? 1'b1 : st_rd_ready;   // 桥侧缓冲足额恒收；自测期间由自测 FSM 控制


    //------------------------------------------------------------------ 自测序列（init 后自动执行一次）
    function [31:0] exp_word(input [7:0] seed, input [2:0] b);
        reg [7:0] s;
        begin
            s = seed + {5'd0, b};
            exp_word = {s, ~s, s, ~s};
        end
    endfunction
    wire [7:0] seed_i = 8'hA0 + {5'd0, burst_i};

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            tst <= T_IDLE; burst_i <= 3'd0; beat_i <= 3'd0;
            st_wr_valid <= 1'b0; st_wr_data <= 32'd0;
            st_rd_req <= 1'b0; st_rd_ready <= 1'b0;
        end else begin
            case (tst)
                T_IDLE: if (init_done) begin burst_i <= 3'd0; tst <= T_WR; end
                T_WR: begin
                    st_wr_addr  <= {12'h000, burst_i, 5'd0};
                    st_wr_len   <= 6'd32;
                    st_wr_valid <= 1'b1;
                    st_wr_data  <= exp_word(seed_i, 3'd0);
                    beat_i      <= 3'd0;
                    tst         <= T_WWAIT;
                end
                T_WWAIT: begin
                    if (wr_ready) begin
                        if (beat_i == 3'd7) begin
                            st_wr_valid <= 1'b0;
                            if (burst_i == NBURST-1) begin burst_i <= 3'd0; tst <= T_RD; end
                            else begin burst_i <= burst_i + 1'b1; tst <= T_WR; end
                        end else begin
                            beat_i     <= beat_i + 1'b1;
                            st_wr_data <= exp_word(seed_i, beat_i + 1'b1);
                        end
                    end
                end
                T_RD: begin
                    st_rd_addr  <= {12'h000, burst_i, 5'd0};
                    st_rd_len   <= 6'd32;
                    st_rd_req   <= 1'b1;
                    st_rd_ready <= 1'b1;
                    beat_i      <= 3'd0;
                    tst         <= T_RWAIT;
                end
                T_RWAIT: if (rd_accept) begin st_rd_req <= 1'b0; tst <= T_CHK; end
                T_CHK: begin
                    if (rd_valid) begin
                        if (rd_data !== exp_word(seed_i, beat_i)) tst <= T_FAIL;
                        else if (beat_i == 3'd7) begin
                            if (burst_i == NBURST-1) begin st_rd_ready <= 1'b0; tst <= T_DONE; end
                            else begin burst_i <= burst_i + 1'b1; tst <= T_RD; end
                        end else beat_i <= beat_i + 1'b1;
                    end
                end
                T_DONE: tst <= T_DONE;
                T_FAIL: tst <= T_FAIL;
                default: tst <= T_IDLE;
            endcase
        end
    end

    //------------------------------------------------------------------ LED
    reg [24:0] blink;
    always @(posedge bus_clk) blink <= blink + 1'b1;
    assign led[0] = (tst == T_DONE) ? blink[24] : 1'b0;              // PASS 心跳
    assign led[1] = (tst == T_FAIL) || (dbg_info != 8'd0) ||
                    ((tst == T_DONE) && !usb_link);                  // FAIL 常亮 / USB 链路未起

    //------------------------------------------------------------------ ILA（上板调试）
`ifndef SIM_NO_USB
    wire        clk_ila;
    BUFG u_bufg_ila (.I(bus_clk), .O(clk_ila));
    ila_0 u_ila (
        .clk    (clk_ila),
        .probe0 (init_done),
        .probe1 (dbg_info),
        .probe2 (tst)          // 自测状态：6=T_DONE(PASS) 7=T_FAIL——ILA 直接读板上的判定结果
    );
`endif

endmodule
