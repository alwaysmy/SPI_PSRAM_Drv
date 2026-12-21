`timescale 1ns / 1ps
//=============================================================================================
// psram_usb3ip_fast80_top : USB3 IP <-> 异步 FIFO CDC <-> 独立高速 PSRAM 域顶层
//
// 默认高速合规档（strict-spec 131.25 MHz）：
//   · sys_clk (50MHz, E15) -> MMCME2_ADV (VCO=1050MHz, ×21 / 8) -> psram_clk (131.25MHz)
//   · 1× DDR-SCLK PHY（USE_DDR_PHY=1）+ 上电动态 MMCM 细相移校准（ENABLE_PHASE_CAL=1）
//   · 可选 133.33 MHz 性能档：MMCM_MULT_F=16.000, MMCM_DIV_F=6.000, PSRAM_CLK_HZ=133333333
//   · 顶端 1 KB [0x7FFC00, 0x800000) 保留给上电相位训练与自测，桥指针自动回绕于 0x7FFC00
// 跨时钟复位与会话安全：
//   · psram_clk / usb_clk 各自异步置位、同步释放复位树，任一域失锁或 USB 温复位均联动复位双 FIFO
//   · device_ready (init_done) 与 user_ready (use_bridge = cal_ok && selftest_ok) 严格分离
//=============================================================================================

module psram_usb3ip_fast80_top #(
    parameter integer INIT_US            = 150,
    parameter integer FORCE_SLOW         = 0,
    parameter integer BURST_BYTES        = 256,
    parameter integer TCEM_US            = 5,
    parameter integer TCPH_NS            = 50,
    parameter integer TCHD_NS            = 20,
    parameter integer PAGE_BYTES         = 1024,
    parameter integer PSRAM_CLK_MHZ      = 131,
    parameter integer PSRAM_CLK_HZ       = 131250000,
    parameter integer MMCM_MULT_F        = 21,
    parameter integer MMCM_DIV_F         = 8,
    parameter integer RX_EXTRA_CYC       = 0,
    parameter integer ENABLE_SELFTEST    = 1,
    parameter integer ENABLE_DEBUG_STATS = 1,
    parameter integer USE_DDR_PHY        = 1,
    parameter integer RX_CLK_PHASE       = 135,
    parameter integer MMCM_RX_DIV        = 0,      // 0 = 自动与 MMCM_DIV_F 保持同频
    parameter integer ENABLE_PHASE_CAL   = 1,      // 1 = DDR 模式下上电自动 360° 扫描找眼图中心
    parameter integer USER_ADDR_LIMIT    = 8387584 // 23'h7FFC00：保留顶 1 KB 给校准与自测
)(
    input  wire        sys_clk,       // 50MHz（E15）——PHY 复位域、POR 与 PSRAM MMCM 参考时钟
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

    //================== 参数一致性约束（防 RX/TX 频偏漂移）==================
    localparam integer EFF_CLK_HZ   = (PSRAM_CLK_HZ > 0) ? PSRAM_CLK_HZ : (PSRAM_CLK_MHZ * 1000000);
    // DDR 模式下强制 CLKOUT1 与 CLKOUT0 同频分频，杜绝参数错配导致 RX/TX 异步漂移
    localparam integer EFF_RX_DIV   = (USE_DDR_PHY != 0)
                                      ? MMCM_DIV_F
                                      : ((MMCM_RX_DIV > 0) ? MMCM_RX_DIV : MMCM_DIV_F);
    localparam integer USE_DYN_CAL  = ((USE_DDR_PHY != 0) && (ENABLE_PHASE_CAL != 0)) ? 1 : 0;
    localparam integer USE_RX_BUFG  = ((USE_DDR_PHY != 0) && ((RX_CLK_PHASE != 0) || (ENABLE_PHASE_CAL != 0))) ? 1 : 0;
    localparam [22:0]  RESV_ST_BASE = 23'h7FFC00;   // 256 B 自测区 [0x7FFC00, 0x7FFCFF]
    localparam [22:0]  RESV_CAL_BASE= 23'h7FFD00;   // 128 B 相位训练区 [0x7FFD00, 0x7FFD7F]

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

    //================== 独立 PSRAM MMCM（CLKOUT1 独立细相移，不扰动 CLKOUT0）==================
    wire mmcm_fb_out, mmcm_fb_bufg;
    wire psram_clk_unbuf, psram_clk;
    wire psram_rx_clk_unbuf, psram_rx_clk;
    wire psram_mmcm_locked;
    wire ps_done;
    reg  ps_en_r, ps_incdec_r;

    MMCME2_ADV #(
        .BANDWIDTH            ("OPTIMIZED"),
        .COMPENSATION         ("ZHOLD"),
        .STARTUP_WAIT         ("FALSE"),
        .DIVCLK_DIVIDE        (1),
        .CLKFBOUT_MULT_F      (MMCM_MULT_F * 1.000),
        .CLKFBOUT_PHASE       (0.000),
        .CLKFBOUT_USE_FINE_PS ("FALSE"),
        .CLKIN1_PERIOD        (20.000),
        .CLKOUT0_DIVIDE_F     (MMCM_DIV_F * 1.000),
        .CLKOUT0_DUTY_CYCLE   (0.500),
        .CLKOUT0_PHASE        (0.000),
        .CLKOUT0_USE_FINE_PS  ("FALSE"),
        .CLKOUT1_DIVIDE       (EFF_RX_DIV),
        .CLKOUT1_DUTY_CYCLE   (0.500),
        .CLKOUT1_PHASE        (RX_CLK_PHASE * 1.000),
        .CLKOUT1_USE_FINE_PS  ((USE_DYN_CAL != 0) ? "TRUE" : "FALSE"),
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
        .PSCLK                ((USE_DYN_CAL != 0) ? psram_clk   : 1'b0),
        .PSEN                 ((USE_DYN_CAL != 0) ? ps_en_r     : 1'b0),
        .PSINCDEC             ((USE_DYN_CAL != 0) ? ps_incdec_r : 1'b0),
        .PSDONE               (ps_done),
        .CLKINSTOPPED         (),
        .CLKFBSTOPPED         ()
    );

    BUFG u_mmcm_fb_bufg    (.I(mmcm_fb_out),     .O(mmcm_fb_bufg));
    BUFG u_psram_clk_bufg  (.I(psram_clk_unbuf), .O(psram_clk));

    generate
        if (USE_RX_BUFG != 0) begin : g_rx_clk_bufg
            BUFG u_psram_rx_clk_bufg (.I(psram_rx_clk_unbuf), .O(psram_rx_clk));
        end else begin : g_rx_clk_same
            assign psram_rx_clk = psram_clk;
        end
    endgenerate

    // psram_clk 域无毛刺异步置位、同步释放复位树（MMCM 失锁立刻拉低，重锁后 5 拍释放）
    (* ASYNC_REG = "TRUE" *) reg [4:0] psram_rst_sync;
    always @(posedge psram_clk or negedge psram_mmcm_locked) begin
        if (!psram_mmcm_locked)
            psram_rst_sync <= 5'b00000;
        else
            psram_rst_sync <= {psram_rst_sync[3:0], 1'b1};
    end
    wire psram_rst_n = psram_rst_sync[4];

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

    //================== usb_clk 域无毛刺异步置位、同步释放复位树 + 30 拍恢复门控 ==================
    (* ASYNC_REG = "TRUE" *) reg [4:0] usb_rst_sync;
    always @(posedge usb_clk or negedge usb_clk_locked) begin
        if (!usb_clk_locked)
            usb_rst_sync <= 5'b00000;
        else
            usb_rst_sync <= {usb_rst_sync[3:0], 1'b1};
    end
    wire usb_rst_n = usb_rst_sync[4];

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

    //================== 双时钟域复位协同与会话控制同步 ==================
    wire u_w_open    = stream_active[1] && !warm_or_hot_reset && usb_ready;
    wire u_r_open    = stream_active[0] && !warm_or_hot_reset && usb_ready;
    wire usb_alive_u = usb_rst_n && !warm_or_hot_reset;

    (* ASYNC_REG = "TRUE" *) reg [1:0] w_open_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] r_open_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] usb_alive_sync;
    always @(posedge psram_clk or negedge psram_rst_n) begin
        if (!psram_rst_n) begin
            w_open_sync    <= 2'b00;
            r_open_sync    <= 2'b00;
            usb_alive_sync <= 2'b00;
        end else begin
            w_open_sync    <= {w_open_sync[0], u_w_open};
            r_open_sync    <= {r_open_sync[0], u_r_open};
            usb_alive_sync <= {usb_alive_sync[0], usb_alive_u};
        end
    end
    wire w_open_psram    = w_open_sync[1];
    wire r_open_psram    = r_open_sync[1];
    wire usb_alive_psram = usb_alive_sync[1];

    // psram_clk -> usb_clk 协同状态（use_bridge / psram_rst_n / r_open_ack）
    wire use_bridge;
    (* ASYNC_REG = "TRUE" *) reg [1:0] use_bridge_usb_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] psram_alive_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] r_open_ack_sync;
    always @(posedge usb_clk or negedge usb_rst_n) begin
        if (!usb_rst_n) begin
            use_bridge_usb_sync <= 2'b00;
            psram_alive_sync    <= 2'b00;
            r_open_ack_sync     <= 2'b00;
        end else begin
            use_bridge_usb_sync <= {use_bridge_usb_sync[0], use_bridge};
            psram_alive_sync    <= {psram_alive_sync[0], psram_rst_n};
            r_open_ack_sync     <= {r_open_ack_sync[0], r_open_psram};
        end
    end
    wire use_bridge_usb  = use_bridge_usb_sync[1];
    wire psram_alive_usb = psram_alive_sync[1];
    wire r_open_ack_usb  = r_open_ack_sync[1];

    // 无毛刺寄存式双端 FIFO 复位（覆盖 wr_fifo 与 rd_fifo，任一域失锁或 USB 温复位均同步清空）
    reg wr_fifo_rst_usb_n,   rd_fifo_rst_usb_n;
    reg wr_fifo_rst_psram_n, rd_fifo_rst_psram_n;

    always @(posedge usb_clk or negedge usb_rst_n) begin
        if (!usb_rst_n) begin
            wr_fifo_rst_usb_n <= 1'b0;
            rd_fifo_rst_usb_n <= 1'b0;
        end else begin
            wr_fifo_rst_usb_n <= !warm_or_hot_reset && psram_alive_usb;
            rd_fifo_rst_usb_n <= !warm_or_hot_reset && psram_alive_usb && u_r_open;
        end
    end

    always @(posedge psram_clk or negedge psram_rst_n) begin
        if (!psram_rst_n) begin
            wr_fifo_rst_psram_n <= 1'b0;
            rd_fifo_rst_psram_n <= 1'b0;
        end else begin
            wr_fifo_rst_psram_n <= usb_alive_psram;
            rd_fifo_rst_psram_n <= usb_alive_psram && r_open_psram;
        end
    end

    //================== 双时钟异步 FIFO（125MHz usb_clk <-> psram_clk）==================
    // 写 FIFO：usb_clk 写入 -> psram_clk FWFT 读出送入 psram_usb_bridge
    wire        wr_fifo_full, wr_fifo_afull, wr_fifo_empty;
    wire [31:0] wr_fifo_dout;
    wire        bridge_w_full;
    wire        wr_fifo_rd_en = !wr_fifo_empty && !bridge_w_full && use_bridge && wr_fifo_rst_psram_n;

    async_fifo #(
        .DW(32), .AW(7), .AFULL_MARG(8), .FWFT(1)
    ) u_wr_fifo (
        .wr_clk   (usb_clk),
        .wr_rst_n (wr_fifo_rst_usb_n),
        .wr_en    (u_w_wren && u_w_open && use_bridge_usb && wr_fifo_rst_usb_n),
        .wr_data  (u_w_data),
        .wr_full  (wr_fifo_full),
        .wr_afull (wr_fifo_afull),
        .rd_clk   (psram_clk),
        .rd_rst_n (wr_fifo_rst_psram_n),
        .rd_en    (wr_fifo_rd_en),
        .rd_data  (wr_fifo_dout),
        .rd_empty (wr_fifo_empty)
    );

    // 读 FIFO：psram_clk 泵入 -> usb_clk Standard 1 拍读出送入 usb3_app_ep_in
    wire        rd_fifo_full, rd_fifo_afull, rd_fifo_empty;
    wire [31:0] bridge_r_data;
    wire        bridge_r_empty;
    wire        bridge_r_open = r_open_psram && wr_fifo_empty && rd_fifo_rst_psram_n;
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
        .DW(32), .AW(7), .AFULL_MARG(8), .FWFT(0)
    ) u_rd_fifo (
        .wr_clk   (psram_clk),
        .wr_rst_n (rd_fifo_rst_psram_n),
        .wr_en    (rd_pump_d && rd_fifo_rst_psram_n),
        .wr_data  (bridge_r_data),
        .wr_full  (rd_fifo_full),
        .wr_afull (rd_fifo_afull),
        .rd_clk   (usb_clk),
        .rd_rst_n (rd_fifo_rst_usb_n),
        .rd_en    (u_r_rden && u_r_open && r_open_ack_usb && use_bridge_usb && rd_fifo_rst_usb_n),
        .rd_data  (r_data),
        .rd_empty (rd_fifo_empty)
    );

    assign w_full  = !usb_ready || !use_bridge_usb || !wr_fifo_rst_usb_n || wr_fifo_afull;
    assign r_empty = !usb_ready || !use_bridge_usb || !rd_fifo_rst_usb_n || !r_open_ack_usb || rd_fifo_empty;

    //================== PSRAM 控制链（独立 psram_clk 域）==================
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
    wire         init_done, core_cal_pass;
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
        .DW(32), .AW(23), .BURST_BYTES(BURST_BYTES),
        .CLK_FREQ_MHZ(PSRAM_CLK_MHZ), .CLK_FREQ_HZ(EFF_CLK_HZ), .INIT_US(INIT_US)
    ) u_native (
        .clk(psram_clk), .rst_n(psram_rst_n),
        .wr_addr(wr_addr), .wr_len(wr_len), .wr_data(wr_data),
        .wr_valid(wr_valid), .wr_ready(wr_ready),
        .rd_addr(rd_addr), .rd_len(rd_len), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(rd_ready),
        .init_done(init_done), .cal_pass(core_cal_pass), .dbg_info(dbg_info),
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
                .CLK_FREQ_HZ(EFF_CLK_HZ),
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
                .CLK_FREQ_HZ(EFF_CLK_HZ),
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

    psram_usb_bridge #(
        .AW(23), .BURST_BYTES(BURST_BYTES), .USER_ADDR_LIMIT(USER_ADDR_LIMIT)
    ) u_bridge (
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

    //================== 上电动态相位校准 + 保留区自测统一状态机 ==================
    // 保留区隔离：[0x7FFC00, 0x7FFCFF] 256B 自测，[0x7FFD00, 0x7FFD7F] 128B 训练图样
    // device_ready = init_done；user_ready = use_bridge（cal_pass && selftest_pass 后才放行）
    localparam integer NBURST      = 8;     // 256 B selftest
    localparam integer CAL_NBURST  = 4;     // 128 B phase-cal pattern
    localparam integer CAL_PTS     = 56;    // 每点步进 EFF_RX_DIV 细步 -> 56 点精确覆盖 360°
    localparam [2:0] T_IDLE=3'd0, T_WR=3'd1, T_WWAIT=3'd2, T_RD=3'd3,
                     T_RWAIT=3'd4, T_CHK=3'd5, T_DONE=3'd6, T_FAIL=3'd7;

    localparam [4:0] B_IDLE       = 5'd0,
                     B_CAL_WR     = 5'd1,
                     B_CAL_WWAIT  = 5'd2,
                     B_CAL_WDRAIN = 5'd3,
                     B_CAL_RD     = 5'd4,
                     B_CAL_RWAIT  = 5'd5,
                     B_CAL_CHK    = 5'd6,
                     B_CAL_STEP   = 5'd7,
                     B_CAL_PSWAIT = 5'd8,
                     B_CAL_SCAN   = 5'd9,
                     B_CAL_APPLY  = 5'd10,
                     B_CAL_APWAIT = 5'd11,
                     B_CAL_VFY_RD = 5'd12,
                     B_CAL_VFY_RW = 5'd13,
                     B_CAL_VFY_CK = 5'd14,
                     B_ST_WR      = 5'd15,
                     B_ST_WWAIT   = 5'd16,
                     B_ST_RD      = 5'd17,
                     B_ST_RWAIT   = 5'd18,
                     B_ST_CHK     = 5'd19,
                     B_DONE       = 5'd20,
                     B_FAIL       = 5'd21;

    wire [2:0] tst;
    wire       cal_done_w, cal_pass_w, selftest_pass_w;
    wire [5:0] cal_best_len_w, cal_center_pt_w;

    generate
        if ((USE_DYN_CAL != 0) || (ENABLE_SELFTEST != 0)) begin : g_boot_fsm
            reg [4:0]  bst;
            reg [2:0]  burst_r, beat_r;
            reg [5:0]  cal_pt;
            reg [55:0] cal_pass_map;
            reg        cal_pt_ok;
            reg [9:0]  ps_rem;
            reg [6:0]  scan_i;
            reg [5:0]  cur_len, cur_start, best_len, best_start, center_pt;
            reg        cal_done_r, cal_pass_r, selftest_pass_r;

            assign cal_done_w      = cal_done_r;
            assign cal_pass_w      = cal_pass_r;
            assign selftest_pass_w = selftest_pass_r;
            assign cal_best_len_w  = best_len;
            assign cal_center_pt_w = center_pt;

            assign use_bridge = (bst == B_DONE);
            assign tst = (bst == B_DONE) ? T_DONE :
                         (bst == B_FAIL) ? T_FAIL :
                         (bst == B_IDLE) ? T_IDLE :
                         (bst <= B_CAL_VFY_CK) ? T_WR :
                         (bst <= B_ST_WWAIT)   ? T_WWAIT : T_CHK;

            assign wr_addr  = use_bridge ? bw_wr_addr             : st_wr_addr;
            assign wr_len   = use_bridge ? BURST_BYTES[LEN_W-1:0] : st_wr_len;
            assign wr_data  = use_bridge ? bw_wr_data             : st_wr_data;
            assign wr_valid = use_bridge ? bw_wr_valid            : st_wr_valid;
            assign rd_addr  = use_bridge ? bw_rd_addr             : st_rd_addr;
            assign rd_len   = use_bridge ? BURST_BYTES[LEN_W-1:0] : st_rd_len;
            assign rd_req   = use_bridge ? bw_rd_req              : st_rd_req;
            assign rd_ready = use_bridge ? 1'b1                   : st_rd_ready;

            function [31:0] exp_word(input [7:0] seed, input [2:0] b);
                reg [7:0] s;
                begin
                    s = seed + {5'd0, b};
                    exp_word = {s, ~s, s, ~s};
                end
            endfunction

            // 高翻转率训练图样：覆盖全 0/全 1/交替 55AA/33CC/移位边界，敏感检测采样窗口边沿
            function [31:0] cal_word(input [2:0] br, input [2:0] bt);
                reg [7:0] t;
                begin
                    t = {br[1:0], bt, 3'b101};
                    case (bt)
                        3'd0: cal_word = 32'h55AA_33CC ^ {4{t}};
                        3'd1: cal_word = 32'hAA55_CC33 ^ {4{t}};
                        3'd2: cal_word = 32'h00FF_0F0F ^ {t, ~t, t, ~t};
                        3'd3: cal_word = 32'hFF00_F0F0 ^ {~t, t, ~t, t};
                        3'd4: cal_word = 32'hA55A_5AA5;
                        3'd5: cal_word = 32'h5AA5_A55A;
                        3'd6: cal_word = 32'h0123_4567 ^ {4{br, 5'h15}};
                        default: cal_word = 32'hFEDC_BA98 ^ {4{br, 5'h0A}};
                    endcase
                end
            endfunction

            wire [7:0] seed_i   = 8'hA0 + {5'd0, burst_r};
            wire [5:0] scan_idx = (scan_i >= 7'd56) ? (scan_i - 7'd56) : scan_i[5:0];
            wire [6:0] ctr_raw  = {1'b0, best_start} + {2'b00, best_len[5:1]};
            wire [5:0] ctr_mod  = (ctr_raw >= 7'd56) ? (ctr_raw - 7'd56) : ctr_raw[5:0];

            always @(posedge psram_clk or negedge psram_rst_n) begin
                if (!psram_rst_n) begin
                    bst <= B_IDLE; burst_r <= 3'd0; beat_r <= 3'd0;
                    st_wr_addr <= 23'd0; st_rd_addr <= 23'd0;
                    st_wr_len <= 32; st_rd_len <= 32;
                    st_wr_valid <= 1'b0; st_wr_data <= 32'd0;
                    st_rd_req <= 1'b0; st_rd_ready <= 1'b0;
                    ps_en_r <= 1'b0; ps_incdec_r <= 1'b1;
                    cal_pt <= 6'd0; cal_pass_map <= 56'd0; cal_pt_ok <= 1'b1;
                    ps_rem <= 10'd0; scan_i <= 7'd0;
                    cur_len <= 6'd0; cur_start <= 6'd0;
                    best_len <= 6'd0; best_start <= 6'd0; center_pt <= 6'd0;
                    cal_done_r <= (USE_DYN_CAL == 0);
                    cal_pass_r <= (USE_DYN_CAL == 0);
                    selftest_pass_r <= (ENABLE_SELFTEST == 0);
                end else begin
                    ps_en_r <= 1'b0;
                    case (bst)
                        B_IDLE: begin
                            if (init_done) begin
                                burst_r <= 3'd0;
                                if (USE_DYN_CAL != 0)
                                    bst <= B_CAL_WR;
                                else if (ENABLE_SELFTEST != 0)
                                    bst <= B_ST_WR;
                                else
                                    bst <= B_DONE;
                            end
                        end

                        // ---- 阶段 1：写入 128B 训练图样到保留区 0x7FFD00 ----
                        B_CAL_WR: begin
                            st_wr_addr  <= RESV_CAL_BASE + {15'd0, burst_r, 5'd0};
                            st_wr_len   <= 32;
                            st_wr_valid <= 1'b1;
                            st_wr_data  <= cal_word(burst_r, 3'd0);
                            beat_r      <= 3'd0;
                            bst         <= B_CAL_WWAIT;
                        end
                        B_CAL_WWAIT: begin
                            if (wr_ready) begin
                                if (beat_r == 3'd7) begin
                                    st_wr_valid <= 1'b0;
                                    if (burst_r == CAL_NBURST - 1) begin
                                        burst_r <= 3'd0;
                                        bst     <= B_CAL_WDRAIN;
                                    end else begin
                                        burst_r <= burst_r + 3'd1;
                                        bst     <= B_CAL_WR;
                                    end
                                end else begin
                                    beat_r     <= beat_r + 3'd1;
                                    st_wr_data <= cal_word(burst_r, beat_r + 3'd1);
                                end
                            end
                        end
                        B_CAL_WDRAIN: begin
                            if (!wr_busy) begin
                                cal_pt       <= 6'd0;
                                cal_pass_map <= 56'd0;
                                cal_pt_ok    <= 1'b1;
                                burst_r      <= 3'd0;
                                bst          <= B_CAL_RD;
                            end
                        end

                        // ---- 阶段 2：56 点 360° 读校验扫描 ----
                        B_CAL_RD: begin
                            st_rd_addr  <= RESV_CAL_BASE + {15'd0, burst_r, 5'd0};
                            st_rd_len   <= 32;
                            st_rd_req   <= 1'b1;
                            st_rd_ready <= 1'b1;
                            beat_r      <= 3'd0;
                            bst         <= B_CAL_RWAIT;
                        end
                        B_CAL_RWAIT: begin
                            if (rd_accept) begin
                                st_rd_req <= 1'b0;
                                bst       <= B_CAL_CHK;
                            end
                        end
                        B_CAL_CHK: begin
                            if (rd_valid) begin
                                if (rd_data !== cal_word(burst_r, beat_r))
                                    cal_pt_ok <= 1'b0;
                                if (beat_r == 3'd7) begin
                                    if (burst_r == CAL_NBURST - 1) begin
                                        st_rd_ready          <= 1'b0;
                                        cal_pass_map[cal_pt] <= cal_pt_ok && (rd_data === cal_word(burst_r, beat_r));
                                        ps_rem               <= EFF_RX_DIV[9:0];
                                        bst                  <= B_CAL_STEP;
                                    end else begin
                                        burst_r <= burst_r + 3'd1;
                                        bst     <= B_CAL_RD;
                                    end
                                end else begin
                                    beat_r <= beat_r + 3'd1;
                                end
                            end
                        end
                        B_CAL_STEP: begin
                            if (ps_rem != 10'd0) begin
                                ps_en_r     <= 1'b1;
                                ps_incdec_r <= 1'b1;
                                ps_rem      <= ps_rem - 10'd1;
                                bst         <= B_CAL_PSWAIT;
                            end else if (cal_pt == CAL_PTS - 1) begin
                                // 56 点步进完成，精确回到 360° ≡ 0°
                                scan_i     <= 7'd0;
                                cur_len    <= 6'd0;
                                cur_start  <= 6'd0;
                                best_len   <= 6'd0;
                                best_start <= 6'd0;
                                bst        <= B_CAL_SCAN;
                            end else begin
                                cal_pt    <= cal_pt + 6'd1;
                                cal_pt_ok <= 1'b1;
                                burst_r   <= 3'd0;
                                bst       <= B_CAL_RD;
                            end
                        end
                        B_CAL_PSWAIT: begin
                            if (ps_done)
                                bst <= B_CAL_STEP;
                        end

                        // ---- 阶段 3：环形最长连续 PASS 窗口搜索（112 拍）----
                        B_CAL_SCAN: begin
                            if (cal_pass_map[scan_idx]) begin
                                if (cur_len == 6'd0) begin
                                    cur_start <= scan_idx;
                                    cur_len   <= 6'd1;
                                    if (6'd1 > best_len) begin
                                        best_len   <= 6'd1;
                                        best_start <= scan_idx;
                                    end
                                end else if (cur_len < 6'd56) begin
                                    cur_len <= cur_len + 6'd1;
                                    if ((cur_len + 6'd1) > best_len) begin
                                        best_len   <= cur_len + 6'd1;
                                        best_start <= cur_start;
                                    end
                                end
                            end else begin
                                cur_len <= 6'd0;
                            end

                            if (scan_i == 7'd111) begin
                                bst <= B_CAL_APPLY;
                            end else begin
                                scan_i <= scan_i + 7'd1;
                            end
                        end

                        // ---- 阶段 4：计算中心点并移相锁定 ----
                        B_CAL_APPLY: begin
                            if (best_len < 6'd4) begin
                                cal_done_r <= 1'b1;
                                cal_pass_r <= 1'b0;
                                bst        <= B_FAIL;
                            end else if (ps_rem == 10'd0 && center_pt == 6'd0 && ctr_mod != 6'd0) begin
                                center_pt <= ctr_mod;
                                ps_rem    <= ctr_mod * EFF_RX_DIV[9:0];
                            end else if (ps_rem != 10'd0) begin
                                ps_en_r     <= 1'b1;
                                ps_incdec_r <= 1'b1;
                                ps_rem      <= ps_rem - 10'd1;
                                bst         <= B_CAL_APWAIT;
                            end else begin
                                // 相位锁定完成，执行最终读校验确认
                                burst_r   <= 3'd0;
                                cal_pt_ok <= 1'b1;
                                bst       <= B_CAL_VFY_RD;
                            end
                        end
                        B_CAL_APWAIT: begin
                            if (ps_done)
                                bst <= B_CAL_APPLY;
                        end

                        // ---- 阶段 5：锁定相位后最终复检 ----
                        B_CAL_VFY_RD: begin
                            st_rd_addr  <= RESV_CAL_BASE + {15'd0, burst_r, 5'd0};
                            st_rd_len   <= 32;
                            st_rd_req   <= 1'b1;
                            st_rd_ready <= 1'b1;
                            beat_r      <= 3'd0;
                            bst         <= B_CAL_VFY_RW;
                        end
                        B_CAL_VFY_RW: begin
                            if (rd_accept) begin
                                st_rd_req <= 1'b0;
                                bst       <= B_CAL_VFY_CK;
                            end
                        end
                        B_CAL_VFY_CK: begin
                            if (rd_valid) begin
                                if (rd_data !== cal_word(burst_r, beat_r)) begin
                                    st_rd_ready <= 1'b0;
                                    cal_done_r  <= 1'b1;
                                    cal_pass_r  <= 1'b0;
                                    bst         <= B_FAIL;
                                end else if (beat_r == 3'd7) begin
                                    if (burst_r == CAL_NBURST - 1) begin
                                        st_rd_ready <= 1'b0;
                                        cal_done_r  <= 1'b1;
                                        cal_pass_r  <= 1'b1;
                                        burst_r     <= 3'd0;
                                        bst         <= (ENABLE_SELFTEST != 0) ? B_ST_WR : B_DONE;
                                    end else begin
                                        burst_r <= burst_r + 3'd1;
                                        bst     <= B_CAL_VFY_RD;
                                    end
                                end else begin
                                    beat_r <= beat_r + 3'd1;
                                end
                            end
                        end

                        // ---- 阶段 6：保留区 256B 自测 [0x7FFC00, 0x7FFCFF] ----
                        B_ST_WR: begin
                            st_wr_addr  <= RESV_ST_BASE + {15'd0, burst_r, 5'd0};
                            st_wr_len   <= 32;
                            st_wr_valid <= 1'b1;
                            st_wr_data  <= exp_word(seed_i, 3'd0);
                            beat_r      <= 3'd0;
                            bst         <= B_ST_WWAIT;
                        end
                        B_ST_WWAIT: begin
                            if (wr_ready) begin
                                if (beat_r == 3'd7) begin
                                    st_wr_valid <= 1'b0;
                                    if (burst_r == NBURST - 1) begin
                                        burst_r <= 3'd0;
                                        bst     <= B_ST_RD;
                                    end else begin
                                        burst_r <= burst_r + 3'd1;
                                        bst     <= B_ST_WR;
                                    end
                                end else begin
                                    beat_r     <= beat_r + 3'd1;
                                    st_wr_data <= exp_word(seed_i, beat_r + 3'd1);
                                end
                            end
                        end
                        B_ST_RD: begin
                            st_rd_addr  <= RESV_ST_BASE + {15'd0, burst_r, 5'd0};
                            st_rd_len   <= 32;
                            st_rd_req   <= 1'b1;
                            st_rd_ready <= 1'b1;
                            beat_r      <= 3'd0;
                            bst         <= B_ST_RWAIT;
                        end
                        B_ST_RWAIT: if (rd_accept) begin st_rd_req <= 1'b0; bst <= B_ST_CHK; end
                        B_ST_CHK: begin
                            if (rd_valid) begin
                                if (rd_data !== exp_word(seed_i, beat_r)) begin
                                    st_rd_ready     <= 1'b0;
                                    selftest_pass_r <= 1'b0;
                                    bst             <= B_FAIL;
                                end else if (beat_r == 3'd7) begin
                                    if (burst_r == NBURST - 1) begin
                                        st_rd_ready     <= 1'b0;
                                        selftest_pass_r <= 1'b1;
                                        bst             <= B_DONE;
                                    end else begin
                                        burst_r <= burst_r + 3'd1;
                                        bst     <= B_ST_RD;
                                    end
                                end else begin
                                    beat_r <= beat_r + 3'd1;
                                end
                            end
                        end

                        B_DONE: bst <= B_DONE;
                        B_FAIL: bst <= B_FAIL;
                        default: bst <= B_IDLE;
                    endcase
                end
            end
        end else begin : g_no_boot_fsm
            always @* begin
                ps_en_r     = 1'b0;
                ps_incdec_r = 1'b0;
            end
            assign cal_done_w      = 1'b1;
            assign cal_pass_w      = core_cal_pass;
            assign selftest_pass_w = 1'b1;
            assign cal_best_len_w  = 6'd0;
            assign cal_center_pt_w = 6'd0;
            assign tst             = init_done ? T_DONE : T_IDLE;
            assign use_bridge      = init_done;
            assign wr_addr         = bw_wr_addr;
            assign wr_len          = BURST_BYTES[LEN_W-1:0];
            assign wr_data         = bw_wr_data;
            assign wr_valid        = bw_wr_valid;
            assign rd_addr         = bw_rd_addr;
            assign rd_len          = BURST_BYTES[LEN_W-1:0];
            assign rd_req          = bw_rd_req;
            assign rd_ready        = 1'b1;
        end
    endgenerate

    //================== 准静态状态同步（psram_clk -> usb_clk）与 8-bit 调试寄存器 ==================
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
    (* ASYNC_REG = "TRUE" *) reg [5:0]  cal_len_s1, cal_len_s2;
    (* ASYNC_REG = "TRUE" *) reg [5:0]  cal_ctr_s1, cal_ctr_s2;
    (* ASYNC_REG = "TRUE" *) reg [2:0]  cal_stat_s1, cal_stat_s2;

    always @(posedge usb_clk or negedge usb_rst_n) begin
        if (!usb_rst_n) begin
            tst_s1      <= 3'd0;  tst_s2      <= 3'd0;
            dbg_s1      <= 8'd0;  dbg_s2      <= 8'd0;
            flg_s1      <= 4'd0;  flg_s2      <= 4'd0;
            id0_s1      <= 8'd0;  id0_s2      <= 8'd0;
            id1_s1      <= 8'd0;  id1_s2      <= 8'd0;
            wocc_nz_s1  <= 1'b0;  wocc_nz_s2  <= 1'b0;
            wstat_s1    <= 3'd0;  wstat_s2    <= 3'd0;
            wptr_s1     <= 24'd0; wptr_s2     <= 24'd0;
            cal_len_s1  <= 6'd0;  cal_len_s2  <= 6'd0;
            cal_ctr_s1  <= 6'd0;  cal_ctr_s2  <= 6'd0;
            cal_stat_s1 <= 3'd0;  cal_stat_s2 <= 3'd0;
        end else begin
            tst_s1      <= tst;      tst_s2      <= tst_s1;
            dbg_s1      <= dbg_info; dbg_s2      <= dbg_s1;
            flg_s1      <= {init_done, qpi_mode, cal_pass_w, txn_err};
            flg_s2      <= flg_s1;
            id0_s1      <= u_native.u_core.idbuf[0]; id0_s2 <= id0_s1;
            id1_s1      <= u_native.u_core.idbuf[1]; id1_s2 <= id1_s1;
            wocc_nz_s1  <= wocc_nz_p;                wocc_nz_s2 <= wocc_nz_s1;
            wstat_s1    <= wstat_p;                  wstat_s2   <= wstat_s1;
            wptr_s1     <= u_bridge.wptr;            wptr_s2    <= wptr_s1;
            cal_len_s1  <= cal_best_len_w;           cal_len_s2 <= cal_len_s1;
            cal_ctr_s1  <= cal_center_pt_w;          cal_ctr_s2 <= cal_ctr_s1;
            cal_stat_s1 <= {cal_done_w, cal_pass_w, selftest_pass_w};
            cal_stat_s2 <= cal_stat_s1;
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
                    if (u_w_wren && u_w_open && use_bridge_usb && wr_fifo_rst_usb_n && !wr_fifo_full)
                        cnt_wren_r <= cnt_wren_r + 32'd1;
                    if (u_r_rden && u_r_open && r_open_ack_usb && use_bridge_usb && rd_fifo_rst_usb_n && !rd_fifo_empty)
                        cnt_rden_r <= cnt_rden_r + 32'd1;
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
            8'h08: d8_mux = PSRAM_CLK_MHZ[7:0];           // PSRAM 域工作时钟 MHz（131/133/160/200）
            8'h09: d8_mux = {2'b0, cal_len_s2};           // 动态调相窗口宽度（每格 6.43°）
            8'h0A: d8_mux = {2'b0, cal_ctr_s2};           // 动态调相锁定中心点（0..55）
            8'h0B: d8_mux = {4'b0, USE_DYN_CAL[0], cal_stat_s2}; // {4'b0, dyn_en, cal_done, cal_pass, st_pass}
            8'h0C: d8_mux = BURST_BYTES[15:8];            // BURST_BYTES 高字节（0x0C:0x07 拼出完整 16-bit）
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
