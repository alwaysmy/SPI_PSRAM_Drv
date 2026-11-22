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
    parameter [19:0] POR_CYCLES  = 20'd1000000,  // 内部 POR 计数（仿真调小）
    parameter integer FORCE_SLOW = 1             // [调试] PHY QPI 数据段 clk/4（31.25MHz sclk 闭环）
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

    //------------------------------------------------------------------ 8bit 调试通道（write_8 发地址 / read_8 回寄存器值）
    wire        d8_wren, d8_wopen, d8_rden, d8_ropen;
    wire [7:0]  d8_wdata;
    reg  [7:0]  d8_rdata;
    wire        d8_full, d8_empty;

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
        .user_w_write_8_wren  (d8_wren), .user_w_write_8_data (d8_wdata), .user_w_write_8_full (d8_full), .user_w_write_8_open (d8_wopen),
        .user_w_mem_8_wren    (), .user_w_mem_8_data    (), .user_w_mem_8_full    (1'b1), .user_w_mem_8_open    (),
        .user_r_mem_8_rden    (), .user_r_mem_8_data  (8'd0), .user_r_mem_8_empty  (1'b1), .user_r_mem_8_eof  (1'b0),
        .user_r_mem_8_open    (), .user_mem_8_addr     (), .user_mem_8_addr_update (),
        .user_r_read_32_rden  (u_r_rden), .user_r_read_32_eof  (1'b0), .user_r_read_32_open (u_r_open),
        .user_r_read_32_data  (r_data), .user_r_read_32_empty(r_empty),
        .user_r_read_8_rden   (d8_rden), .user_r_read_8_eof   (1'b0), .user_r_read_8_open  (d8_ropen),
        .user_r_read_8_data   (d8_rdata), .user_r_read_8_empty (d8_empty),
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
        .TCEM_US(8),
        .FORCE_SLOW(FORCE_SLOW)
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

    //------------------------------------------------------------------ 8bit 调试寄存器文件（write_8=地址请求 / read_8=数据应答）
    // 协议：PC 向 write_8 写 1 字节地址（full 在 pending 期间拉起节流），从 read_8 读 1 字节值。
    // 寄存器表（地址: 内容）：
    //   0x00=A5 魔术字  0x01=tst  0x02=dbg_info  0x03={init_done,qpi_mode,cal_pass,txn_err}
    //   0x04=MFID 0x05=KGD
    //   0x10..0x13=wptr[23:0] 0x14={wcnt,wsend} 0x15={wskid_n,wissue,wrestart}
    //   0x20..0x23=rptr[23:0] 0x24=rwc 0x25=rrc 0x26={rden_d,rinflight,rdiscard}
    //   0x30..0x37=cnt_wren(48b) 0x38..0x3F=cnt_rden 0x40..0x47=cnt_rdvalid
    //   0x48..0x4F=cnt_burstdone 0x50..0x57=cnt_wrstall 0x58..0x5F=cnt_raccep
`ifndef SIM_NO_USB
    reg  [7:0]  d8_addr;
    reg         d8_pend;
    reg [47:0]  cnt_wren, cnt_rden, cnt_rdv, cnt_bd, cnt_stall, cnt_racc;
    reg [23:0]  wptr_q;
    wire        wptr_step = (u_bridge.wptr != wptr_q);

    assign d8_full  = d8_pend;             // 一次一个请求
    assign d8_empty = !d8_pend;

    always @(posedge bus_clk) begin
        if (!rst_n) begin
            d8_pend <= 1'b0; d8_addr <= 8'd0;
            cnt_wren <= 48'd0; cnt_rden <= 48'd0; cnt_rdv <= 48'd0;
            cnt_bd <= 48'd0; cnt_stall <= 48'd0; cnt_racc <= 48'd0; wptr_q <= 24'd0;
        end else begin
        // 计数器（事件统计）
        if (u_w_wren)                            cnt_wren  <= cnt_wren  + 1;
        if (u_r_rden)                            cnt_rden  <= cnt_rden  + 1;
        if (rd_valid && rd_ready)                cnt_rdv   <= cnt_rdv   + 1;
        if (rd_accept)                           cnt_racc  <= cnt_racc  + 1;
        if (wptr_step)                           cnt_bd    <= cnt_bd    + 1;
        if (u_bridge.pushing && !wr_ready)         cnt_stall <= cnt_stall + 1;
        wptr_q <= u_bridge.wptr;
        // 请求-应答状态机
        if (d8_wren && !d8_pend) begin
            d8_addr  <= d8_wdata;
            d8_pend  <= 1'b1;
        end else if (d8_rden && d8_pend)
            d8_pend  <= 1'b0;
        end
    end

    always @* begin
        case (d8_addr)
            8'h00: d8_rdata = 8'hA5;
            8'h01: d8_rdata = {5'b0, tst};
            8'h02: d8_rdata = dbg_info;
            8'h03: d8_rdata = {init_done, qpi_mode, cal_pass, txn_err, 4'b0};
            8'h04: d8_rdata = u_native.u_core.idbuf[0];
            8'h05: d8_rdata = u_native.u_core.idbuf[1];
            8'h10: d8_rdata = u_bridge.wptr[7:0];
            8'h11: d8_rdata = u_bridge.wptr[15:8];
            8'h12: d8_rdata = u_bridge.wptr[23:16];
            8'h13: d8_rdata = 8'd0;
            8'h14: d8_rdata = {2'b0, u_bridge.wocc};          // [O1] FIFO 占用
            8'h15: d8_rdata = {5'b0, u_bridge.pushing, u_bridge.wrestart};
            8'h16: d8_rdata = {6'b0, u_native.u_core.wr_full, u_native.u_core.rd_busy};
            8'h17: d8_rdata = u_native.u_core.state;          // core FSM（S_WSEND=12 S_WDONE=13）
            8'h20: d8_rdata = u_bridge.rptr[7:0];
            8'h21: d8_rdata = u_bridge.rptr[15:8];
            8'h22: d8_rdata = u_bridge.rptr[23:16];
            8'h23: d8_rdata = 8'd0;
            8'h24: d8_rdata = {2'b0, u_bridge.rwc};
            8'h25: d8_rdata = {2'b0, u_bridge.rrc};
            8'h26: d8_rdata = {5'b0, u_bridge.rden_d, u_bridge.rflight[0], u_bridge.rdiscard};
            8'h30: d8_rdata = cnt_wren[7:0];
            8'h31: d8_rdata = cnt_wren[15:8];
            8'h32: d8_rdata = cnt_wren[23:16];
            8'h33: d8_rdata = cnt_wren[31:24];
            8'h34: d8_rdata = cnt_wren[39:32];
            8'h35: d8_rdata = cnt_wren[47:40];
            8'h38: d8_rdata = cnt_rden[7:0];
            8'h39: d8_rdata = cnt_rden[15:8];
            8'h3A: d8_rdata = cnt_rden[23:16];
            8'h3B: d8_rdata = cnt_rden[31:24];
            8'h3C: d8_rdata = cnt_rden[39:32];
            8'h3D: d8_rdata = cnt_rden[47:40];
            8'h40: d8_rdata = cnt_rdv[7:0];
            8'h41: d8_rdata = cnt_rdv[15:8];
            8'h42: d8_rdata = cnt_rdv[23:16];
            8'h43: d8_rdata = cnt_rdv[31:24];
            8'h44: d8_rdata = cnt_rdv[39:32];
            8'h45: d8_rdata = cnt_rdv[47:40];
            8'h48: d8_rdata = cnt_bd[7:0];
            8'h49: d8_rdata = cnt_bd[15:8];
            8'h4A: d8_rdata = cnt_bd[23:16];
            8'h4B: d8_rdata = cnt_bd[31:24];
            8'h4C: d8_rdata = cnt_bd[39:32];
            8'h4D: d8_rdata = cnt_bd[47:40];
            8'h50: d8_rdata = cnt_stall[7:0];
            8'h51: d8_rdata = cnt_stall[15:8];
            8'h52: d8_rdata = cnt_stall[23:16];
            8'h53: d8_rdata = cnt_stall[31:24];
            8'h54: d8_rdata = cnt_stall[39:32];
            8'h55: d8_rdata = cnt_stall[47:40];
            8'h58: d8_rdata = cnt_racc[7:0];
            8'h59: d8_rdata = cnt_racc[15:8];
            8'h5A: d8_rdata = cnt_racc[23:16];
            8'h5B: d8_rdata = cnt_racc[31:24];
            8'h5C: d8_rdata = cnt_racc[39:32];
            8'h5D: d8_rdata = cnt_racc[47:40];
            default: d8_rdata = 8'hEE;
        endcase
    end
`endif

    //------------------------------------------------------------------ ILA（上板调试）
`ifndef SIM_NO_USB
    wire        clk_ila;
    BUFG u_bufg_ila (.I(bus_clk), .O(clk_ila));
    // 桥写通道调试探针（[O1] 适配 FIFO 重构后的信号名）
    wire [5:0]  dbg_wocc   = u_bridge.wocc;
    wire        dbg_wissue = u_bridge.pushing;
    wire [7:0]  dbg_wptr   = u_bridge.wptr[7:0];
    wire [6:0]  dbg_wbus   = {u_w_open, u_w_wren, bw_wr_valid, wr_ready, bridge_w_full, dbg_wocc[0], dbg_wissue};
    wire [6:0]  dbg_rbus   = {u_r_open, u_r_rden, r_empty, bw_rd_req, rd_accept, rd_valid, rd_ready};
    ila_0 u_ila (
        .clk    (clk_ila),
        .probe0 (dbg_wbus),        // {w_open,w_wren,wr_valid,wr_ready,w_full,wskid_v,wissue}
        .probe1 (u_w_data),        // 主机字流
        .probe2 ({dbg_wcnt, dbg_wsend, dbg_wptr}),   // {3,3,8}
        .probe3 (dbg_rbus),        // 读通道握手
        .probe4 (tst),             // 自测状态：6=T_DONE(PASS) 7=T_FAIL
        .probe5 (dbg_info)
    );
`endif

endmodule
