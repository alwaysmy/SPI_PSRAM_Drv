`timescale 1ns / 1ps
//=============================================================================================
// psram_usb3ip_fast80_top : fast_80m 高速版顶层（125MHz USB3 <-> 异步 FIFO CDC <-> 160MHz PSRAM）
//
// 时钟架构（无运行时切时钟，零 MMCM 级联）：
//   · sys_clk (50MHz, E15) -> IBUF+BUFG -> 独立 MMCME2_ADV (VCO=800MHz, /5) -> psram_clk (160MHz)
//   · usb_clk (125MHz, GT PIPE) 独立服务 USB3 协议栈、EP1/EP2/EP3 与主机侧异步 FIFO 端口
//   · PSRAM SCLK = 80MHz Linear（ODDR 源同步 + 全引脚 IOB 寄存），硬件自动 1KB 跨页 / tCEM=3us 拆段
// 跨时钟会话安全：
//   · 写路径：psram_clk 侧 bridge_w_open = w_open_psram || !wr_fifo_empty，确保关流后异步 FIFO 零残余
//   · 读路径：r_open_psram && wr_fifo_empty 门控读预取，保证写→读严格有序；关流时双端同步清空读 FIFO
//=============================================================================================

module psram_usb3ip_fast80_top #(
    parameter integer INIT_US            = 150,
    parameter integer FORCE_SLOW         = 0,
    parameter integer BURST_BYTES        = 64,
    parameter integer TCEM_US            = 3,
    parameter integer TCPH_NS            = 50,
    parameter integer TCHD_NS            = 20,
    parameter integer PAGE_BYTES         = 1024,
    parameter integer PSRAM_CLK_MHZ      = 160,
    parameter real    MMCM_MULT_F        = 16.000,
    parameter real    MMCM_DIV_F         = 5.000,
    parameter integer RX_EXTRA_CYC       = 0,
    parameter integer ENABLE_SELFTEST    = 1,
    parameter integer ENABLE_DEBUG_STATS = 1,
    parameter integer USE_DDR_PHY        = 0,
    parameter real    RX_CLK_PHASE       = 0.000,
    parameter integer MMCM_RX_DIV        = 6
)(
    input  wire        sys_clk,       // 50MHz（E15）——PHY 复位域、POR 与 160MHz MMCM 参考时钟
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

    //================== 独立 PSRAM MMCM ==================
    wire mmcm_fb_out, mmcm_fb_bufg;
    wire psram_clk_unbuf, psram_clk;
    wire psram_rx_clk_unbuf, psram_rx_clk;
    wire psram_mmcm_locked;

    MMCME2_ADV #(
        .BANDWIDTH            ("OPTIMIZED"),
        .COMPENSATION         ("ZHOLD"),
        .STARTUP_WAIT         ("FALSE"),
        .DIVCLK_DIVIDE        (1),
        .CLKFBOUT_MULT_F      (MMCM_MULT_F),
        .CLKFBOUT_PHASE       (0.000),
        .CLKIN1_PERIOD        (20.000),
        .CLKOUT0_DIVIDE_F     (MMCM_DIV_F),
        .CLKOUT0_DUTY_CYCLE   (0.500),
        .CLKOUT0_PHASE        (0.000),
        .CLKOUT1_DIVIDE       (MMCM_RX_DIV),
        .CLKOUT1_DUTY_CYCLE   (0.500),
        .CLKOUT1_PHASE        (RX_CLK_PHASE),
        .REF_JITTER1          (0.010)
    ) u_psram_mmcm (
        .CLKIN1               (sys_clk_bufg),
        .CLKIN2               (1'b0),
        .CLKINSEL             (1'b1),
        .CLKFBIN              (mmcm_fb_bufg),
        .CLKFBOUT             (mmcm_fb_out),
        .CLKFBOUTB            (),
        .CLKOUT0              (psram_clk_unbuf),
        .CLKOUT0B             (),
        .CLKOUT1              (psram_rx_clk_unbuf),
        .CLKOUT1B             (),
        .CLKOUT2              (),
        .CLKOUT2B             (),
        .CLKOUT3              (),
        .CLKOUT3B             (),
        .CLKOUT4              (),
        .CLKOUT5              (),
        .CLKOUT6              (),
        .LOCKED               (psram_mmcm_locked),
        .PWRDWN               (1'b0),
        .RST                  (~por_rst_n),
        .DADDR                (7'd0),
        .DCLK                 (1'b0),
        .DEN                  (1'b0),
        .DI                   (16'd0),
        .DO                   (),
        .DRDY                 (),
        .DWE                  (1'b0),
        .PSCLK                (1'b0),
        .PSEN                 (1'b0),
        .PSINCDEC             (1'b0),
        .PSDONE               (),
        .CLKINSTOPPED         (),
        .CLKFBSTOPPED         ()
    );

    BUFG u_mmcm_fb_bufg    (.I(mmcm_fb_out),     .O(mmcm_fb_bufg));
    BUFG u_psram_clk_bufg  (.I(psram_clk_unbuf), .O(psram_clk));

    generate
        if (USE_DDR_PHY != 0 && RX_CLK_PHASE != 0.000) begin : g_rx_clk_bufg
            BUFG u_psram_rx_clk_bufg (.I(psram_rx_clk_unbuf), .O(psram_rx_clk));
        end else begin : g_rx_clk_same
            assign psram_rx_clk = psram_clk;
        end
    endgenerate

    // psram_clk 域同步释放复位
    reg [2:0] psram_rst_cnt;
    always @(posedge psram_clk or negedge psram_mmcm_locked) begin
        if (!psram_mmcm_locked)
            psram_rst_cnt <= 3'd0;
        else if (psram_rst_cnt != 3'd5)
            psram_rst_cnt <= psram_rst_cnt + 3'd1;
    end
    wire psram_rst_n = psram_mmcm_locked && (psram_rst_cnt == 3'd5);

    //================== USB3 设备（A7 GTP PHY + 控制器 + 应用层，125MHz usb_clk）==================
    wire        usb_clk, usb_clk_locked;
    wire        u_w_wren, u_r_rden, d8_wren, d8_rden;
    wire [31:0] u_w_data, r_data;
    wire [7:0]  d8_wdata;
    reg  [7:0]  d8_rdata;
    wire        w_full, r_empty, d8_full, d8_empty;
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

    //================== 跨时钟会话控制同步（usb_clk -> psram_clk）==================
    wire u_w_open = stream_active[1] && !warm_or_hot_reset && usb_ready;
    wire u_r_open = stream_active[0] && !warm_or_hot_reset && usb_ready;

    (* ASYNC_REG = "TRUE" *) reg [1:0] w_open_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] r_open_sync;
    always @(posedge psram_clk or negedge psram_rst_n) begin
        if (!psram_rst_n) begin
            w_open_sync <= 2'b00;
            r_open_sync <= 2'b00;
        end else begin
            w_open_sync <= {w_open_sync[0], u_w_open};
            r_open_sync <= {r_open_sync[0], u_r_open};
        end
    end
    wire w_open_psram = w_open_sync[1];
    wire r_open_psram = r_open_sync[1];

    // use_bridge 同步（psram_clk -> usb_clk）
    wire use_bridge;
    (* ASYNC_REG = "TRUE" *) reg [1:0] use_bridge_usb_sync;
    always @(posedge usb_clk or negedge usb_rst_n) begin
        if (!usb_rst_n) use_bridge_usb_sync <= 2'b00;
        else            use_bridge_usb_sync <= {use_bridge_usb_sync[0], use_bridge};
    end
    wire use_bridge_usb = use_bridge_usb_sync[1];

    //================== 双时钟异步 FIFO（125MHz usb_clk <-> 160MHz psram_clk）==================
    // 写 FIFO：usb_clk 写入 -> psram_clk FWFT 读出送入 psram_usb_bridge
    wire        wr_fifo_full, wr_fifo_afull, wr_fifo_empty;
    wire [31:0] wr_fifo_dout;
    wire        bridge_w_full;
    wire        wr_fifo_rd_en = !wr_fifo_empty && !bridge_w_full && use_bridge;

    async_fifo #(
        .DW(32), .AW(5), .AFULL_MARG(4), .FWFT(1)
    ) u_wr_fifo (
        .wr_clk   (usb_clk),
        .wr_rst_n (usb_rst_n),
        .wr_en    (u_w_wren && u_w_open && use_bridge_usb),
        .wr_data  (u_w_data),
        .wr_full  (wr_fifo_full),
        .wr_afull (wr_fifo_afull),
        .rd_clk   (psram_clk),
        .rd_rst_n (psram_rst_n),
        .rd_en    (wr_fifo_rd_en),
        .rd_data  (wr_fifo_dout),
        .rd_empty (wr_fifo_empty)
    );

    // 读 FIFO：psram_clk 泵入 -> usb_clk Standard 1 拍读出送入 usb3_app_ep_in
    // 关流（!u_r_open / !r_open_psram）时双端复位清空，防止旧预取残留进入下一次会话
    wire        rd_fifo_full, rd_fifo_afull, rd_fifo_empty;
    wire [31:0] bridge_r_data;
    wire        bridge_r_empty;
    wire        bridge_r_open = r_open_psram && wr_fifo_empty;
    wire        bridge_r_rden = !bridge_r_empty && !rd_fifo_afull && bridge_r_open && use_bridge;
    reg         rd_pump_d;

    always @(posedge psram_clk or negedge psram_rst_n) begin
        if (!psram_rst_n)
            rd_pump_d <= 1'b0;
        else if (!bridge_r_open)
            rd_pump_d <= 1'b0;
        else
            rd_pump_d <= bridge_r_rden;
    end

    async_fifo #(
        .DW(32), .AW(5), .AFULL_MARG(4), .FWFT(0)
    ) u_rd_fifo (
        .wr_clk   (psram_clk),
        .wr_rst_n (psram_rst_n && r_open_psram),
        .wr_en    (rd_pump_d && r_open_psram),
        .wr_data  (bridge_r_data),
        .wr_full  (rd_fifo_full),
        .wr_afull (rd_fifo_afull),
        .rd_clk   (usb_clk),
        .rd_rst_n (usb_rst_n && u_r_open),
        .rd_en    (u_r_rden && u_r_open && use_bridge_usb),
        .rd_data  (r_data),
        .rd_empty (rd_fifo_empty)
    );

    assign w_full  = !usb_ready || !use_bridge_usb || wr_fifo_afull;
    assign r_empty = !usb_ready || !use_bridge_usb || rd_fifo_empty;

    //================== PSRAM 控制链（160MHz psram_clk 独立域，80MHz SCLK）==================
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

    wire [22:0]      wr_addr;
    wire [LEN_W-1:0] wr_len;
    wire [31:0]      wr_data;
    wire             wr_valid;
    wire [22:0]      rd_addr;
    wire [LEN_W-1:0] rd_len;
    wire             rd_req;

    reg  [22:0]      st_wr_addr, st_rd_addr;
    reg  [LEN_W-1:0] st_wr_len, st_rd_len;
    reg  [31:0]      st_wr_data;
    reg              st_wr_valid, st_rd_req, st_rd_ready;
    wire [22:0]      bw_wr_addr, bw_rd_addr;
    wire [31:0]      bw_wr_data;
    wire             bw_wr_valid, bw_rd_req;

    psram_native_wrap #(
        .DW(32), .AW(23), .BURST_BYTES(BURST_BYTES), .CLK_FREQ_MHZ(PSRAM_CLK_MHZ), .INIT_US(INIT_US)
    ) u_native (
        .clk(psram_clk), .rst_n(psram_rst_n),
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

    generate
        if (USE_DDR_PHY != 0) begin : g_phy_ddr
            psram_phy_ddr #(
                .CLK_FREQ_MHZ(PSRAM_CLK_MHZ),
                .TCEM_US(TCEM_US),
                .TCPH_NS(TCPH_NS),
                .TCHD_NS(TCHD_NS),
                .PAGE_BYTES(PAGE_BYTES),
                .FORCE_SLOW(FORCE_SLOW),
                .RX_EXTRA_CYC(RX_EXTRA_CYC)
            ) u_phy (
                .clk(psram_clk), .rx_clk(psram_rx_clk), .rst_n(psram_rst_n),
                .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
                .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
                .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
                .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
                .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
                .csn(psram_csn), .sclk(psram_sclk), .io(psram_io)
            );
        end else begin : g_phy_stream
            psram_phy_stream #(
                .CLK_FREQ_MHZ(PSRAM_CLK_MHZ),
                .TCEM_US(TCEM_US),
                .TCPH_NS(TCPH_NS),
                .TCHD_NS(TCHD_NS),
                .PAGE_BYTES(PAGE_BYTES),
                .FORCE_SLOW(FORCE_SLOW),
                .RX_EXTRA_CYC(RX_EXTRA_CYC)
            ) u_phy (
                .clk(psram_clk), .rst_n(psram_rst_n),
                .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
                .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
                .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
                .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
                .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
                .csn(psram_csn), .sclk(psram_sclk), .io(psram_io)
            );
        end
    endgenerate

    // 写 open 保持到 wr_fifo 完全排空，保证关流后零丢字
    wire bridge_w_open = w_open_psram || !wr_fifo_empty;

    psram_usb_bridge #(.AW(23), .BURST_BYTES(BURST_BYTES)) u_bridge (
        .bus_clk(psram_clk), .rst_n(psram_rst_n && use_bridge),
        .w_wren(wr_fifo_rd_en), .w_data(wr_fifo_dout),
        .w_full(bridge_w_full), .w_open(bridge_w_open),
        .r_rden(bridge_r_rden), .r_data(bridge_r_data),
        .r_empty(bridge_r_empty), .r_eof(), .r_open(bridge_r_open),
        .wr_addr(bw_wr_addr), .wr_data(bw_wr_data),
        .wr_valid(bw_wr_valid), .wr_ready(wr_ready && use_bridge), .wr_busy(wr_busy),
        .rd_addr(bw_rd_addr), .rd_req(bw_rd_req), .rd_accept(rd_accept && use_bridge),
        .rd_data(rd_data), .rd_valid(rd_valid && use_bridge), .rd_ready(rd_ready)
    );

    //================== 上电自测（ENABLE_SELFTEST=1 上电自测一次后交桥；=0 零开销直连）==================
    localparam integer NBURST = 8;
    localparam [2:0] T_IDLE=3'd0, T_WR=3'd1, T_WWAIT=3'd2, T_RD=3'd3,
                     T_RWAIT=3'd4, T_CHK=3'd5, T_DONE=3'd6, T_FAIL=3'd7;
    wire [2:0] tst;

    generate
        if (ENABLE_SELFTEST != 0) begin : g_selftest
            reg [2:0] tst_r;
            reg [2:0] burst_r, beat_r;

            assign tst        = tst_r;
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

            always @(posedge psram_clk or negedge psram_rst_n) begin
                if (!psram_rst_n) begin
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

    //================== 准静态状态同步（psram_clk -> usb_clk）与 8-bit 调试寄存器 ==================
    // 写排空状态先在 psram_clk 寄存 1 拍再同步，避免跨时钟域组合毛刺
    reg        wocc_nz_p;
    reg [2:0]  wstat_p;
    always @(posedge psram_clk or negedge psram_rst_n) begin
        if (!psram_rst_n) begin
            wocc_nz_p <= 1'b0;
            wstat_p   <= 3'd0;
        end else begin
            wocc_nz_p <= (!wr_fifo_empty) || (u_bridge.wocc != 0);
            wstat_p   <= {u_bridge.pushing, u_bridge.wrestart, wr_busy};
        end
    end

    (* ASYNC_REG = "TRUE" *) reg [2:0]  tst_s1, tst_s2;
    (* ASYNC_REG = "TRUE" *) reg [7:0]  dbg_s1, dbg_s2;
    (* ASYNC_REG = "TRUE" *) reg [3:0]  flg_s1, flg_s2;
    (* ASYNC_REG = "TRUE" *) reg [7:0]  id0_s1, id0_s2;
    (* ASYNC_REG = "TRUE" *) reg [7:0]  id1_s1, id1_s2;
    (* ASYNC_REG = "TRUE" *) reg        wocc_nz_s1, wocc_nz_s2;
    (* ASYNC_REG = "TRUE" *) reg [2:0]  wstat_s1, wstat_s2;
    (* ASYNC_REG = "TRUE" *) reg [23:0] wptr_s1, wptr_s2;

    always @(posedge usb_clk or negedge usb_rst_n) begin
        if (!usb_rst_n) begin
            tst_s1     <= 3'd0;  tst_s2     <= 3'd0;
            dbg_s1     <= 8'd0;  dbg_s2     <= 8'd0;
            flg_s1     <= 4'd0;  flg_s2     <= 4'd0;
            id0_s1     <= 8'd0;  id0_s2     <= 8'd0;
            id1_s1     <= 8'd0;  id1_s2     <= 8'd0;
            wocc_nz_s1 <= 1'b0;  wocc_nz_s2 <= 1'b0;
            wstat_s1   <= 3'd0;  wstat_s2   <= 3'd0;
            wptr_s1    <= 24'd0; wptr_s2    <= 24'd0;
        end else begin
            tst_s1     <= tst;      tst_s2     <= tst_s1;
            dbg_s1     <= dbg_info; dbg_s2     <= dbg_s1;
            flg_s1     <= {init_done, qpi_mode, cal_pass, txn_err};
            flg_s2     <= flg_s1;
            id0_s1     <= u_native.u_core.idbuf[0]; id0_s2 <= id0_s1;
            id1_s1     <= u_native.u_core.idbuf[1]; id1_s2 <= id1_s1;
            wocc_nz_s1 <= wocc_nz_p;                wocc_nz_s2 <= wocc_nz_s1;
            wstat_s1   <= wstat_p;                  wstat_s2   <= wstat_s1;
            wptr_s1    <= u_bridge.wptr;            wptr_s2    <= wptr_s1;
        end
    end

    reg  [7:0]  d8_addr;
    reg         d8_pend;
    reg  [7:0]  d8_mux;
    wire [31:0] cnt_wren, cnt_rden;

    assign d8_full  = !usb_ready || d8_pend;
    assign d8_empty = !usb_ready || !d8_pend;

    generate
        if (ENABLE_DEBUG_STATS != 0) begin : g_dbg_stats
            reg [31:0] cnt_wren_r, cnt_rden_r;
            assign cnt_wren = cnt_wren_r;
            assign cnt_rden = cnt_rden_r;
            always @(posedge usb_clk or negedge usb_rst_n) begin
                if (!usb_rst_n) begin
                    cnt_wren_r <= 32'd0;
                    cnt_rden_r <= 32'd0;
                end else begin
                    if (u_w_wren && u_w_open && use_bridge_usb && !wr_fifo_full)  cnt_wren_r <= cnt_wren_r + 32'd1;
                    if (u_r_rden && u_r_open && use_bridge_usb && !rd_fifo_empty) cnt_rden_r <= cnt_rden_r + 32'd1;
                end
            end
        end else begin : g_no_dbg_stats
            assign cnt_wren = 32'd0;
            assign cnt_rden = 32'd0;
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
            8'h00: d8_mux = 8'hA6;                        // 保持与主机工具兼容
            8'h01: d8_mux = {5'b0, tst_s2};
            8'h02: d8_mux = dbg_s2;
            8'h03: d8_mux = {flg_s2, usb_configured, usb_attached, usb_ready, psram_mmcm_locked};
            8'h04: d8_mux = id0_s2;
            8'h05: d8_mux = id1_s2;
            8'h06: d8_mux = usb_debug_status;
            8'h07: d8_mux = BURST_BYTES[7:0];
            8'h08: d8_mux = PSRAM_CLK_MHZ[7:0];           // PSRAM 域工作时钟 MHz（160/200/216）
            8'h10: d8_mux = wptr_s2[7:0];
            8'h11: d8_mux = wptr_s2[15:8];
            8'h12: d8_mux = wptr_s2[23:16];
            8'h13: d8_mux = 8'd0;
            8'h14: d8_mux = {7'b0, wocc_nz_s2};           // 非零表示 wr_fifo 或桥写缓冲尚未排空
            8'h15: d8_mux = {5'b0, wstat_s2};             // {5'b0, pushing, wrestart, wr_busy}
            8'h30: d8_mux = {3'b0, ltssm_state};
            8'h31: d8_mux = {4'b0, stream_active};
            8'h40: d8_mux = cnt_wren[7:0];
            8'h41: d8_mux = cnt_wren[15:8];
            8'h42: d8_mux = cnt_wren[23:16];
            8'h43: d8_mux = cnt_wren[31:24];
            8'h44: d8_mux = cnt_rden[7:0];
            8'h45: d8_mux = cnt_rden[15:8];
            8'h46: d8_mux = cnt_rden[23:16];
            8'h47: d8_mux = cnt_rden[31:24];
            default: d8_mux = 8'hEE;
        endcase
    end

    //================== LED ===================
    reg [24:0] blink;
    always @(posedge usb_clk) blink <= blink + 25'd1;
    assign led[0] = (tst_s2 == T_DONE) ? blink[24] : 1'b0;
    assign led[1] = (tst_s2 == T_FAIL) || (dbg_s2 != 8'd0) || ((tst_s2 == T_DONE) && !usb_configured);

endmodule
