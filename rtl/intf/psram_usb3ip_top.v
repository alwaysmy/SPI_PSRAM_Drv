`timescale 1ns / 1ps
//=============================================================================================
// psram_usb3ip_top : dide USB3 IP (usb3_device, A7 GTP) + PSRAM native/core/PHY 顶层
//
// 板卡：xc7a35tcsg325-2（GT: B6/B5 refclk, E4/E3 RX, H2/H1 TX; sys_clk: E15 50MHz）
// 时钟：数据通路全部在 usb_clk（125MHz PIPE）单时钟域，无需跨时钟异步 FIFO；
//       sys_clk（50MHz）经 IBUF+BUFG 后仅用于 PHY 复位域与 256 拍上电 POR。
// 通道映射（EP0 Vendor 0xB2 控制 user_stream_active[3:0]）：
//   bit0: EP1 IN  (0x81, 32-bit) <- PSRAM 读（Standard 非 FWFT，与桥 P11 次拍弹队头对齐）
//   bit1: EP1 OUT (0x01, 32-bit) -> PSRAM 写（w_full 零延迟反压至 USB3 NRDY/ERDY）
//   bit2: EP2 IN  (0x82, 8-bit)  <- 调试寄存器值应答（Standard 1 拍读延迟）
//   bit3: EP3 OUT (0x03, 8-bit)  -> 调试寄存器地址请求
// 会话边界：直接由 EP0 0xB2 对应 bit（stream_active[1]/[0]）驱动桥的 w_open/r_open，
//           下降沿触发写排空与地址指针归零，并同步清零 USB3 IP 侧端点缓冲避免旧预取残留。
//=============================================================================================

module psram_usb3ip_top #(
    parameter integer INIT_US            = 150,
    parameter integer FORCE_SLOW         = 0,
    parameter integer BURST_BYTES        = 64,
    parameter integer TCEM_US            = 3,
    parameter integer TCPH_NS            = 50,
    parameter integer TCHD_NS            = 20,
    parameter integer PAGE_BYTES         = 1024,
    parameter integer ENABLE_SELFTEST    = 1,
    parameter integer ENABLE_DEBUG_STATS = 1
)(
    input  wire        sys_clk,       // 50MHz（E15）——仅 PHY 复位域与 POR
    input  wire        gtx_refclk_p,  // 125MHz（B6）
    input  wire        gtx_refclk_n,  // 125MHz（B5）
    input  wire        gtx_rxp,       // E4
    input  wire        gtx_rxn,       // E3
    output wire        gtx_txp,       // H2
    output wire        gtx_txn,       // H1

    // ---- PSRAM 引脚 ----
    output wire        psram_csn,
    output wire        psram_sclk,
    inout  wire [3:0]  psram_io,

    // ---- LED（载板 U10=PL_LED / K18=PL_LED1）----
    output wire [1:0]  led
);

    //================== 50MHz sys_clk 缓冲 + 256 拍真实上电 POR ==================
    // 与 usb3_demo.sv 一致：usb3_device 消费已缓冲的 sys_clk_bufg 且要求真实 negedge reset_n
    wire sys_clk_ibuf;
    wire sys_clk_bufg;
    IBUF u_sys_clk_ibuf (.I(sys_clk), .O(sys_clk_ibuf));
    BUFG u_sys_clk_bufg (.I(sys_clk_ibuf), .O(sys_clk_bufg));

    reg [7:0] por_cnt = 8'h00;
    reg       por_rst_n_r = 1'b0;
    always @(posedge sys_clk_bufg) begin
        if (por_cnt != 8'hFF)
            por_cnt <= por_cnt + 8'h01;
        por_rst_n_r <= (por_cnt == 8'hFF);
    end
    wire por_rst_n = por_rst_n_r;

    //================== USB3 设备（A7 GTP PHY + 控制器 + 应用层）==================
    wire        usb_clk, usb_clk_locked;
    wire        u_w_wren, u_r_rden, d8_wren, d8_rden;
    wire [31:0] u_w_data, r_data;
    wire [7:0]  d8_wdata;
    reg  [7:0]  d8_rdata;
    wire        w_full, r_empty, d8_full, d8_empty;
    wire        bridge_w_full, bridge_r_empty;
    wire [3:0]  stream_active;
    wire [4:0]  ltssm_state;
    wire        usb_attached, usb_configured, warm_or_hot_reset;
    wire [7:0]  usb_debug_status;

    usb3_device #(
        .PHY_TYPE            ("GTP"),
        .USB3_VBUS_SENSE     (0),
        .STABLE_CLOCK_PERIOD (20),
        .DEBUG_ENABLE        (0),
        .IN_EVENTS_ENABLE    (0),
        .EP1_IN_IDLE_LIMIT   (1024)
    ) u_usb3 (
        .refclk_p(gtx_refclk_p), .refclk_n(gtx_refclk_n),
        .sys_clk(sys_clk_bufg),
        .reset_n(por_rst_n),
        .local_power_good(1'b1),
        .vbus_present_i(1'b0),
        .gt_txp(gtx_txp), .gt_txn(gtx_txn),
        .gt_rxp(gtx_rxp), .gt_rxn(gtx_rxn),
        .usb_clk(usb_clk), .usb_clk_locked(usb_clk_locked),

        // EP1 32-bit
        .user_w_write_32_wren(u_w_wren), .user_w_write_32_data(u_w_data),
        .user_w_write_32_full(w_full),
        .user_r_read_32_rden(u_r_rden), .user_r_read_32_data(r_data),
        .user_r_read_32_empty(r_empty),

        // EP3 OUT / EP2 IN 8-bit（调试寄存器）
        .user_w_write_8_wren(d8_wren), .user_w_write_8_data(d8_wdata),
        .user_w_write_8_full(d8_full),
        .user_r_read_8_rden(d8_rden), .user_r_read_8_data(d8_rdata),
        .user_r_read_8_empty(d8_empty),

        .usb_attached(usb_attached), .usb_configured(usb_configured),
        .user_stream_active(stream_active),
        .ltssm_state_o(ltssm_state),
        .warm_or_hot_reset_o(warm_or_hot_reset),
        .debug_status(usb_debug_status),
        .dbg_status(), .dbg_ep0_req(), .dbg_hp_tx_o(), .dbg_hp_tx_vld_o(),
        .dbg_lfps(), .dbg_runs(), .dbg_live(), .dpp_cnt(), .eob_cnt(), .dbg_rx256(),
        .es_drp_en(1'b0), .es_drp_addr(10'd0), .es_drp_di(16'd0), .es_drp_we(1'b0),
        .es_drp_do(), .es_drp_rdy(), .es_data_error()
    );

    //================== usb_clk 域同步释放复位 + 30 拍恢复门控 ==================
    reg [2:0] usb_rst_cnt;
    always @(posedge usb_clk or negedge usb_clk_locked) begin
        if (!usb_clk_locked)
            usb_rst_cnt <= 3'd0;
        else if (usb_rst_cnt != 3'd5)
            usb_rst_cnt <= usb_rst_cnt + 3'd1;
    end
    wire usb_rst_n = usb_clk_locked && (usb_rst_cnt == 3'd5);

    reg [4:0] usb_rec_cnt;
    reg       usb_ready;
    always @(posedge usb_clk or negedge usb_rst_n) begin
        if (!usb_rst_n) begin
            usb_rec_cnt <= 5'd0;
            usb_ready   <= 1'b0;
        end else begin
            if (usb_rec_cnt != 5'd30)
                usb_rec_cnt <= usb_rec_cnt + 5'd1;
            usb_ready <= (usb_rec_cnt == 5'd30);
        end
    end

    //================== PSRAM 控制链（usb_clk 125MHz 单域）==================
    localparam integer LEN_W = $clog2(BURST_BYTES + 1);

    wire         txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd;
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
    wire         wr_busy;

    // native 口（双主 mux 输出）
    wire [22:0]      wr_addr;
    wire [LEN_W-1:0] wr_len;
    wire [31:0]      wr_data;
    wire             wr_valid;
    wire [22:0]      rd_addr;
    wire [LEN_W-1:0] rd_len;
    wire             rd_req;

    // 双主 mux：自测（上电一次）与 USB 桥分时
    reg  [22:0]      st_wr_addr, st_rd_addr;
    reg  [LEN_W-1:0] st_wr_len, st_rd_len;
    reg  [31:0]      st_wr_data;
    reg              st_wr_valid, st_rd_req, st_rd_ready;
    wire [22:0]      bw_wr_addr, bw_rd_addr;
    wire [31:0]      bw_wr_data;
    wire             bw_wr_valid, bw_rd_req;
    wire             use_bridge;

    psram_native_wrap #(
        .DW(32), .AW(23), .BURST_BYTES(BURST_BYTES), .CLK_FREQ_MHZ(125), .INIT_US(INIT_US)
    ) u_native (
        .clk(usb_clk), .rst_n(usb_rst_n),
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

    psram_phy_stream #(
        .CLK_FREQ_MHZ(125),
        .TCEM_US(TCEM_US),
        .TCPH_NS(TCPH_NS),
        .TCHD_NS(TCHD_NS),
        .PAGE_BYTES(PAGE_BYTES),
        .FORCE_SLOW(FORCE_SLOW)
    ) u_phy (
        .clk(usb_clk), .rst_n(usb_rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(psram_csn), .sclk(psram_sclk), .io(psram_io)
    );

    //================== USB 桥（直接对接 usb3_device，open = stream_active）==================
    wire u_w_open = stream_active[1] && !warm_or_hot_reset && usb_ready;
    wire u_r_open = stream_active[0] && !warm_or_hot_reset && usb_ready;

    assign w_full  = !usb_ready || !use_bridge || bridge_w_full;
    assign r_empty = !usb_ready || !use_bridge || bridge_r_empty;

    psram_usb_bridge #(.AW(23), .BURST_BYTES(BURST_BYTES)) u_bridge (
        .bus_clk(usb_clk), .rst_n(usb_rst_n && use_bridge),
        .w_wren(u_w_wren && usb_ready && use_bridge), .w_data(u_w_data),
        .w_full(bridge_w_full), .w_open(u_w_open),
        .r_rden(u_r_rden && usb_ready && use_bridge), .r_data(r_data),
        .r_empty(bridge_r_empty), .r_eof(), .r_open(u_r_open),
        .wr_addr(bw_wr_addr), .wr_data(bw_wr_data),
        .wr_valid(bw_wr_valid), .wr_ready(wr_ready && use_bridge), .wr_busy(wr_busy),
        .rd_addr(bw_rd_addr), .rd_req(bw_rd_req), .rd_accept(rd_accept && use_bridge),
        .rd_data(rd_data), .rd_valid(rd_valid && use_bridge), .rd_ready(rd_ready)
    );

    //================== 双主 mux（ENABLE_SELFTEST=1 上电自测一次后交桥；=0 零开销直连）==================
    localparam integer NBURST = 8;
    localparam [2:0] T_IDLE=3'd0, T_WR=3'd1, T_WWAIT=3'd2, T_RD=3'd3,
                     T_RWAIT=3'd4, T_CHK=3'd5, T_DONE=3'd6, T_FAIL=3'd7;
    wire [2:0] tst;
    wire [2:0] burst_i, beat_i;

    generate
        if (ENABLE_SELFTEST != 0) begin : g_selftest
            reg [2:0] tst_r;
            reg [2:0] burst_r, beat_r;

            assign tst        = tst_r;
            assign burst_i    = burst_r;
            assign beat_i     = beat_r;
            assign use_bridge = (tst_r == T_DONE);
            assign wr_addr    = use_bridge ? bw_wr_addr             : st_wr_addr;
            assign wr_len     = use_bridge ? BURST_BYTES[LEN_W-1:0] : st_wr_len;
            assign wr_data    = use_bridge ? bw_wr_data             : st_wr_data;
            assign wr_valid   = use_bridge ? bw_wr_valid            : st_wr_valid;
            assign rd_addr    = use_bridge ? bw_rd_addr             : st_rd_addr;
            assign rd_len     = use_bridge ? BURST_BYTES[LEN_W-1:0] : st_rd_len;
            assign rd_req     = use_bridge ? bw_rd_req              : st_rd_req;
            assign rd_ready   = use_bridge ? 1'b1                   : st_rd_ready;

            function [31:0] exp_word(input [7:0] seed, input [2:0] b);
                reg [7:0] s;
                begin
                    s = seed + {5'd0, b};
                    exp_word = {s, ~s, s, ~s};
                end
            endfunction
            wire [7:0] seed_i = 8'hA0 + {5'd0, burst_r};

            always @(posedge usb_clk or negedge usb_rst_n) begin
                if (!usb_rst_n) begin
                    tst_r <= T_IDLE; burst_r <= 3'd0; beat_r <= 3'd0;
                    st_wr_addr <= 23'd0; st_rd_addr <= 23'd0;
                    st_wr_len <= 32; st_rd_len <= 32;
                    st_wr_valid <= 1'b0; st_wr_data <= 32'd0;
                    st_rd_req <= 1'b0; st_rd_ready <= 1'b0;
                end else begin
                    case (tst_r)
                        T_IDLE: if (init_done) begin burst_r <= 3'd0; tst_r <= T_WR; end
                        T_WR: begin
                            st_wr_addr  <= {12'h000, burst_r, 5'd0};
                            st_wr_len   <= 32;
                            st_wr_valid <= 1'b1;
                            st_wr_data  <= exp_word(seed_i, 3'd0);
                            beat_r      <= 3'd0;
                            tst_r       <= T_WWAIT;
                        end
                        T_WWAIT: begin
                            if (wr_ready) begin
                                if (beat_r == 3'd7) begin
                                    st_wr_valid <= 1'b0;
                                    if (burst_r == NBURST-1) begin burst_r <= 3'd0; tst_r <= T_RD; end
                                    else begin burst_r <= burst_r + 3'd1; tst_r <= T_WR; end
                                end else begin
                                    beat_r     <= beat_r + 3'd1;
                                    st_wr_data <= exp_word(seed_i, beat_r + 3'd1);
                                end
                            end
                        end
                        T_RD: begin
                            st_rd_addr  <= {12'h000, burst_r, 5'd0};
                            st_rd_len   <= 32;
                            st_rd_req   <= 1'b1;
                            st_rd_ready <= 1'b1;
                            beat_r      <= 3'd0;
                            tst_r       <= T_RWAIT;
                        end
                        T_RWAIT: if (rd_accept) begin st_rd_req <= 1'b0; tst_r <= T_CHK; end
                        T_CHK: begin
                            if (rd_valid) begin
                                if (rd_data !== exp_word(seed_i, beat_r)) tst_r <= T_FAIL;
                                else if (beat_r == 3'd7) begin
                                    if (burst_r == NBURST-1) begin st_rd_ready <= 1'b0; tst_r <= T_DONE; end
                                    else begin burst_r <= burst_r + 3'd1; tst_r <= T_RD; end
                                end else beat_r <= beat_r + 3'd1;
                            end
                        end
                        T_DONE: tst_r <= T_DONE;
                        T_FAIL: tst_r <= T_FAIL;
                        default: tst_r <= T_IDLE;
                    endcase
                end
            end
        end else begin : g_no_selftest
            assign tst        = init_done ? T_DONE : T_IDLE;
            assign burst_i    = 3'd0;
            assign beat_i     = 3'd0;
            assign use_bridge = init_done;
            assign wr_addr    = bw_wr_addr;
            assign wr_len     = BURST_BYTES[LEN_W-1:0];
            assign wr_data    = bw_wr_data;
            assign wr_valid   = bw_wr_valid;
            assign rd_addr    = bw_rd_addr;
            assign rd_len     = BURST_BYTES[LEN_W-1:0];
            assign rd_req     = bw_rd_req;
            assign rd_ready   = 1'b1;
        end
    endgenerate

    //================== 8-bit 调试寄存器（EP3 OUT 地址请求 / EP2 IN 值应答）==================
    // 严格遵守 usb3_app_ep_in Standard（1 拍读延迟）契约：d8_rden 拍锁存 d8_rdata
    reg  [7:0]  d8_addr;
    reg         d8_pend;
    reg  [7:0]  d8_mux;
    wire [31:0] cnt_wren, cnt_rden, cnt_rdv, cnt_bd;
    wire [15:0] cnt_stall, cnt_racc;
    wire [31:0] last_rd_dbg;
    wire [23:0] wocc_hist;

    wire [5:0]  wocc_dbg  = u_bridge.wocc;
    wire [23:0] dbg_wptr  = u_bridge.wptr;
    wire [23:0] dbg_rptr  = u_bridge.rptr;

    assign d8_full  = !usb_ready || d8_pend;
    assign d8_empty = !usb_ready || !d8_pend;

    generate
        if (ENABLE_DEBUG_STATS != 0) begin : g_dbg_stats
            reg [31:0] cnt_wren_r, cnt_rden_r, cnt_rdv_r, cnt_bd_r;
            reg [15:0] cnt_stall_r, cnt_racc_r;
            reg [23:0] wptr_q;
            reg [31:0] last_rd_r;
            reg [23:0] wocc_hist_r;
            wire       wptr_step = (dbg_wptr != wptr_q);

            assign cnt_wren    = cnt_wren_r;
            assign cnt_rden    = cnt_rden_r;
            assign cnt_rdv     = cnt_rdv_r;
            assign cnt_bd      = cnt_bd_r;
            assign cnt_stall   = cnt_stall_r;
            assign cnt_racc    = cnt_racc_r;
            assign last_rd_dbg = last_rd_r;
            assign wocc_hist   = wocc_hist_r;

            always @(posedge usb_clk or negedge usb_rst_n) begin
                if (!usb_rst_n) begin
                    cnt_wren_r  <= 32'd0;
                    cnt_rden_r  <= 32'd0;
                    cnt_rdv_r   <= 32'd0;
                    cnt_bd_r    <= 32'd0;
                    cnt_stall_r <= 16'd0;
                    cnt_racc_r  <= 16'd0;
                    wptr_q      <= 24'd0;
                    last_rd_r   <= 32'd0;
                    wocc_hist_r <= 24'd0;
                end else begin
                    if (rd_valid && !use_bridge) last_rd_r <= rd_data;
                    wocc_hist_r <= {wocc_hist_r[17:0], wocc_dbg};

                    if (u_w_wren && usb_ready && use_bridge) cnt_wren_r  <= cnt_wren_r  + 32'd1;
                    if (u_r_rden && usb_ready && use_bridge) cnt_rden_r  <= cnt_rden_r  + 32'd1;
                    if (rd_valid && rd_ready && use_bridge)  cnt_rdv_r   <= cnt_rdv_r   + 32'd1;
                    if (rd_accept && use_bridge)             cnt_racc_r  <= cnt_racc_r  + 16'd1;
                    if (wptr_step)                           cnt_bd_r    <= cnt_bd_r    + 32'd1;
                    if (u_bridge.pushing && !wr_ready)       cnt_stall_r <= cnt_stall_r + 16'd1;
                    wptr_q <= dbg_wptr;
                end
            end
        end else begin : g_no_dbg_stats
            assign cnt_wren    = 32'd0;
            assign cnt_rden    = 32'd0;
            assign cnt_rdv     = 32'd0;
            assign cnt_bd      = 32'd0;
            assign cnt_stall   = 16'd0;
            assign cnt_racc    = 16'd0;
            assign last_rd_dbg = 32'd0;
            assign wocc_hist   = 24'd0;
        end
    endgenerate

    always @(posedge usb_clk or negedge usb_rst_n) begin
        if (!usb_rst_n) begin
            d8_pend  <= 1'b0;
            d8_addr  <= 8'd0;
            d8_rdata <= 8'd0;
        end else begin
            if (warm_or_hot_reset) begin
                d8_pend <= 1'b0;
            end else if (d8_wren && usb_ready && !d8_pend) begin
                d8_addr <= d8_wdata;
                d8_pend <= 1'b1;
            end else if (d8_rden && usb_ready && d8_pend) begin
                d8_rdata <= d8_mux;
                d8_pend  <= 1'b0;
            end
        end
    end

    always @* begin
        case (d8_addr)
            8'h00: d8_mux = 8'hA6;                        // magic（区别于 xillyusb 版的 A5）
            8'h01: d8_mux = {5'b0, tst};
            8'h02: d8_mux = dbg_info;
            8'h03: d8_mux = {init_done, qpi_mode, cal_pass, txn_err, usb_configured, usb_attached, usb_ready, 1'b0};
            8'h04: d8_mux = u_native.u_core.idbuf[0];
            8'h05: d8_mux = u_native.u_core.idbuf[1];
            8'h06: d8_mux = usb_debug_status;
            8'h07: d8_mux = BURST_BYTES[7:0];
            8'h08: d8_mux = 8'd125;                       // PSRAM 域工作时钟 MHz（compact_62m5）
            8'h10: d8_mux = dbg_wptr[7:0];
            8'h11: d8_mux = dbg_wptr[15:8];
            8'h12: d8_mux = dbg_wptr[23:16];
            8'h13: d8_mux = 8'd0;
            8'h14: d8_mux = {2'b0, wocc_dbg};
            8'h15: d8_mux = {5'b0, u_bridge.pushing, u_bridge.wrestart, wr_busy};
            8'h16: d8_mux = {6'b0, u_native.u_core.wr_full, u_native.u_core.rd_busy};
            8'h17: d8_mux = u_native.u_core.state;
            8'h20: d8_mux = dbg_rptr[7:0];
            8'h21: d8_mux = dbg_rptr[15:8];
            8'h22: d8_mux = dbg_rptr[23:16];
            8'h23: d8_mux = 8'd0;
            8'h24: d8_mux = {2'b0, u_bridge.rwc};
            8'h25: d8_mux = {2'b0, u_bridge.rrc};
            8'h26: d8_mux = {5'b0, u_bridge.rden_d, u_bridge.rflight[0], u_bridge.rdiscard};
            8'h30: d8_mux = {3'b0, ltssm_state};
            8'h31: d8_mux = {4'b0, stream_active};
            8'h32: d8_mux = {2'b0, burst_i, beat_i};      // 修复原 11-bit 截断：2+3+3=8 bit
            8'h33: d8_mux = last_rd_dbg[7:0];
            8'h34: d8_mux = last_rd_dbg[15:8];
            8'h35: d8_mux = last_rd_dbg[23:16];
            8'h36: d8_mux = last_rd_dbg[31:24];
            8'h40: d8_mux = cnt_wren[7:0];
            8'h41: d8_mux = cnt_wren[15:8];
            8'h42: d8_mux = cnt_wren[23:16];
            8'h43: d8_mux = cnt_wren[31:24];
            8'h44: d8_mux = cnt_rden[7:0];
            8'h45: d8_mux = cnt_rden[15:8];
            8'h46: d8_mux = cnt_rden[23:16];
            8'h47: d8_mux = cnt_rden[31:24];
            8'h48: d8_mux = cnt_bd[7:0];
            8'h49: d8_mux = cnt_bd[15:8];
            8'h4A: d8_mux = cnt_bd[23:16];
            8'h4B: d8_mux = cnt_bd[31:24];
            8'h4C: d8_mux = cnt_stall[7:0];
            8'h4D: d8_mux = cnt_stall[15:8];
            8'h4E: d8_mux = cnt_racc[7:0];
            8'h4F: d8_mux = cnt_racc[15:8];
            8'h50: d8_mux = wocc_hist[5:0];               // 最新 wocc
            8'h51: d8_mux = wocc_hist[11:6];
            8'h52: d8_mux = wocc_hist[17:12];
            8'h53: d8_mux = wocc_hist[23:18];
            8'h54: d8_mux = cnt_rdv[7:0];
            8'h55: d8_mux = cnt_rdv[15:8];
            8'h56: d8_mux = cnt_rdv[23:16];
            8'h57: d8_mux = cnt_rdv[31:24];
            default: d8_mux = 8'hEE;
        endcase
    end

    //================== LED ===================
    reg [24:0] blink;
    always @(posedge usb_clk) blink <= blink + 25'd1;
    assign led[0] = (tst == T_DONE) ? blink[24] : 1'b0;
    assign led[1] = (tst == T_FAIL) || (dbg_info != 8'd0) || ((tst == T_DONE) && !usb_configured);

endmodule

