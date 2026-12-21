// USB3 device top: pure-PIPE controller + real GTP PHY (wrapper) + the user
// FIFO/status interface. The PHY PIPE Reset output from the controller drives
// the wrapper's pipe_reset_n (ctrl/PIPE logic only); the GT boot uses the board
// reset_n/local_power_good, so there is no reset<->PHYSTATUS boot loop.
//
// The FIFO/status interface is the same contract as usb3_pipe_device.

`timescale 1ns / 1ps

`default_nettype none

module usb3_device #(
    parameter USB3_VBUS_SENSE = 0,
    // Transceiver layer: "GTP" = Artix-7 GTP wizard, "GTY" = KU5P-family GTY
    // wizard (CPLL). The two PHY modules expose the same 71 ports in the same
    // order, so the only difference between the branches below is the module
    // name and the GTP simulation parameters; a port added to one PHY has to be
    // added to the other and to both connection lists here.
    parameter PHY_TYPE = "GTP",
    parameter SIM_GTRESET_SPEEDUP = "FALSE",
    parameter SIM_EXAMPLE_SIMULATION = 0,
    parameter STABLE_CLOCK_PERIOD = 20,
    // Debug observers (LFPS/run-length/RX256 status words, USER2 IN event
    // recorder). 0 = release build: no observer is built and every dbg_*
    // output is 0, so the controller's debug producers are pruned by synthesis.
    parameter DEBUG_ENABLE = 0,
    // USER2 IN event recorder. 7-series has four BSCANE2 sites; ILA builds that
    // add dbg_hub disable this (and the other observers) so the hub owns a site.
    parameter IN_EVENTS_ENABLE = 1,
    parameter integer EP1_IN_IDLE_LIMIT = 16
) (
    // Board / PHY
    input  wire        refclk_p,
    input  wire        refclk_n,
    input  wire        sys_clk,             // buffered 50 MHz board clock for PHY reset domain
    input  wire        reset_n,
    input  wire        local_power_good,
    input  wire        vbus_present_i,
    output wire        gt_txp,
    output wire        gt_txn,
    input  wire        gt_rxp,
    input  wire        gt_rxn,
    output wire        usb_clk,             // 125 MHz PIPE clock (PHY)
    output wire        usb_clk_locked,      // PHY PLL/clock lock

    // User FIFOs (standard, non-FWFT)
    output wire        user_w_write_32_wren,
    output wire [31:0] user_w_write_32_data,
    input  wire        user_w_write_32_full,
    output wire        user_r_read_32_rden,
    input  wire [31:0] user_r_read_32_data,
    input  wire        user_r_read_32_empty,
    output wire        user_w_write_8_wren,
    output wire [7:0]  user_w_write_8_data,
    input  wire        user_w_write_8_full,
    output wire        user_r_read_8_rden,
    input  wire [7:0]  user_r_read_8_data,
    input  wire        user_r_read_8_empty,

    // Status
    output wire        usb_attached,
    output wire        usb_configured,
    output wire [3:0]  user_stream_active,
    output wire [4:0]  ltssm_state_o,
    output wire        warm_or_hot_reset_o,
    output wire [7:0]  debug_status,
    output wire [63:0] dbg_status,
    output wire [127:0] dbg_ep0_req,
    output wire [127:0] dbg_hp_tx_o,
    output wire         dbg_hp_tx_vld_o,
    output wire [127:0] dbg_lfps,
    output wire [255:0] dbg_runs,
    output wire [127:0] dbg_live,
    // Burst telemetry: DP packets sent / DPs with EOB (free-running mod-256).
    output wire [7:0]  dpp_cnt,
    output wire [7:0]  eob_cnt,
    output wire [255:0] dbg_rx256,
    // eye-scan channel DRP pass-through (drive en=0 when unused)
    input  wire        es_drp_en,
    input  wire [9:0]  es_drp_addr,
    input  wire [15:0] es_drp_di,
    input  wire        es_drp_we,
    output wire [15:0] es_drp_do,
    output wire        es_drp_rdy,
    output wire        es_data_error
);

    wire        pipe_clk;
    assign usb_clk = pipe_clk;

    // 2-stage asynchronous-deassert synchronization of board reset + power-good
    // into the PIPE clock domain (the PHY supplies pipe_clk; no extra BUFG).
    (* ASYNC_REG = "TRUE" *) reg [1:0] dev_rst_n_sync;
    always @(posedge pipe_clk or negedge reset_n) begin
        if (!reset_n)
            dev_rst_n_sync <= 2'b00;
        else
            dev_rst_n_sync <= {dev_rst_n_sync[0], local_power_good};
    end
`ifdef USB3_ILA_DEBUG
    (* mark_debug = "true" *) wire dev_reset_n = dev_rst_n_sync[1];
`else
    wire dev_reset_n = dev_rst_n_sync[1];
`endif

    wire [31:0] phy_tx_data;
    wire [3:0]  phy_tx_datak;
    wire [63:0] phy_dbg_status;
    wire [127:0] pipe_dbg_lfps;
    wire [31:0]  pipe_dbg_train;
    wire [5:0]   pipe_dbg_state;
    wire [3:0]   pipe_dbg_first_cause;
    wire        gt_ready;
    wire        rx_data_ready;
    wire        gt_rxbyteisaligned;
    wire [3:0]  gt_rxnotintable;
    wire [3:0]  gt_rxdisperr;
    wire [2:0]  gt_rxbufstatus;
    wire [31:0] gt_rxdata_observe;
    wire [55:0] phy_dbg_rx_path;
    wire [31:0] phy_dbg_evt;
    wire [55:0] link_dbg_u0_epoch;
    wire [55:0] link_dbg_live;
    wire [98:0] link_dbg_evt;
`ifdef USB3_ILA_DEBUG
    (* mark_debug = "true" *) wire       link_dpp_pulse, link_eob_pulse;
    // Duplex-contention taps: link_dbg_live layout (usb3_g1_link.v:3116) puts
    // tx_link_busy at [27] and queue_state at [9:7] (IDLE=0 DP=3 TP=4 ...). In
    // duplex the single TX PIPE carries both IN data (DP) and OUT ACK/TP, so the
    // fraction of busy cycles spent in TP vs DP quantifies how much the ACK path
    // steals from IN throughput (single-dir IN=393, duplex=332 -> ~16% expected).
    (* mark_debug = "true" *) wire       dbg_tx_busy   = link_dbg_live[27];
    (* mark_debug = "true" *) wire [2:0] dbg_qstate    = link_dbg_live[9:7];
    // Protocol-layer IN state, from dbg_prot_live = link_dbg_live[55:28]
    // (usb3_protocol.sv:1351). Tells WHY the TX lane idles in duplex:
    //   [55]=burst_in_act [53]=do_send_dpp [52]=wt_in_ep_rdy[1]
    //   [51]=buf_out_has_data[1] [49:45]=host last-ACK NumP.
    (* mark_debug = "true" *) wire [8:0] dbg_in_state   = {link_dbg_live[55], link_dbg_live[53],
                                                        link_dbg_live[52], link_dbg_live[51],
                                                        link_dbg_live[49:45]};
`else
    wire       link_dpp_pulse, link_eob_pulse;
`endif
    wire [3:0]  gt_rxcharisk_observe;
    wire gt_rxcdrlock_reserved, gt_rxpmaresetdone;
    wire gt_drp_reset_helper_done, rx_fsm_done, tx_fsm_done;
    wire gt_rxpolarity_observe;
    wire [31:0] phy_rx_data;
    wire [3:0]  phy_rx_datak;
    wire        phy_rx_valid;
    wire        phy_rx_elec;
    wire [2:0]  phy_rx_status;
    wire        phy_phy_status;
    wire        phy_pwr_present;
    wire        phy_tx_elec;
    wire        phy_tx_detrx;
    wire        phy_det_req;
    wire [1:0]  phy_power_down;
    wire        phy_rx_polarity;
    wire        phy_tx_oneszeros;
    wire [1:0]  phy_tx_deemph;
    wire [2:0]  phy_tx_margin;
    wire        phy_tx_swing;
    wire        phy_rx_termination;
    wire        phy_rate;
    wire        phy_elas_buf_mode;
    wire        phy_reset_n_o;

    // eye-scan DRP pass-through nets (top-level ports; board tops tie them
    // inactive or drive them from the JTAG bridge)

    generate if (PHY_TYPE == "GTY") begin : g_phy_gty

    usb3_gty_phy u_phy (
        .refclk_p(refclk_p), .refclk_n(refclk_n), .sys_clk(sys_clk),
        .reset_n(reset_n), .local_power_good(local_power_good),
        .pipe_reset_n(phy_reset_n_o),
        // in U0 the RX face withholds no word (usb3_gty_phy, pipe_rx_stream_u0)
        .pipe_rx_stream_u0(ltssm_state_o == 5'd16),
        // Disable comma alignment during scrambled phases (Polling.Idle=15, U0=16, Recovery.Idle=31)
        .pipe_rx_comma_dis(ltssm_state_o == 5'd15 || ltssm_state_o == 5'd16 || ltssm_state_o == 5'd31),
        // PHY-level events for the USER2 recorder (the GTP front end has
        // no such port: tied to none below).
        .dbg_phy_evt(phy_dbg_evt),
        .pipe_clk(pipe_clk), .pll_locked(), .clock_locked(usb_clk_locked),
        .gt_reset_done(),
        .pipe_rx_data(phy_rx_data), .pipe_rx_datak(phy_rx_datak),
        .pipe_rx_valid(phy_rx_valid), .pipe_rx_elecidle(phy_rx_elec),
        .pipe_rx_status(phy_rx_status), .pipe_phy_status(phy_phy_status),
        .pipe_pwrpresent(phy_pwr_present),
        .pipe_tx_data(phy_tx_data), .pipe_tx_datak(phy_tx_datak),
        .pipe_tx_elecidle(phy_tx_elec), .pipe_tx_detrx_lpbk(phy_tx_detrx),
        .pipe_det_req(phy_det_req),
        .pipe_power_down(phy_power_down), .pipe_rx_polarity(phy_rx_polarity),
        .pipe_tx_oneszeros(phy_tx_oneszeros),
        .pipe_tx_deemph(phy_tx_deemph), .pipe_tx_margin(phy_tx_margin),
        .pipe_tx_swing(phy_tx_swing), .pipe_rx_termination(phy_rx_termination),
        .pipe_rate(phy_rate), .pipe_elas_buf_mode(phy_elas_buf_mode),
        .gt_txp(gt_txp), .gt_txn(gt_txn), .gt_rxp(gt_rxp), .gt_rxn(gt_rxn),
        .dbg_gt_plllock(), .dbg_gt_txresetdone(), .dbg_gt_rxresetdone(),
        .dbg_gt_txuserrdy(), .dbg_gt_rxuserrdy(), .dbg_gt_phystatus(),
        .dbg_gt_rxstatus(), .dbg_gt_rxelecidle(), .dbg_gt_rxclkcorcnt(),
        .dbg_gt_rxbyteisaligned(gt_rxbyteisaligned),
        .dbg_gt_rxnotintable(gt_rxnotintable), .dbg_gt_rxdisperr(gt_rxdisperr),
        .dbg_gt_rxbufstatus(gt_rxbufstatus),
        .dbg_gt_rxdata(gt_rxdata_observe), .dbg_gt_rxcharisk(gt_rxcharisk_observe),
        .gt_rxresetdone_raw(), .rx_data_ready(rx_data_ready),
        .dbg_gt_ready(gt_ready),
        .dbg_gt_rxcdrlock_reserved(gt_rxcdrlock_reserved),
        .dbg_gt_rxpmaresetdone(gt_rxpmaresetdone),
        .dbg_gt_drp_reset_helper_done(gt_drp_reset_helper_done),
        .dbg_rx_fsm_done(rx_fsm_done), .dbg_tx_fsm_done(tx_fsm_done),
        .dbg_gt_rxpolarity(gt_rxpolarity_observe),
        .dbg_status(phy_dbg_status),
        .dbg_rx_path(phy_dbg_rx_path),
        // eye-scan DRP pass-through (top-level ports; tie en=0 when unused)
        .drp_master_en(es_drp_en), .drp_addr_i(es_drp_addr),
        .drp_di_i(es_drp_di), .drp_en_i(es_drp_en), .drp_we_i(es_drp_we),
        .drp_do_o(es_drp_do), .drp_rdy_o(es_drp_rdy), .es_data_error_o(es_data_error)
    );

    end else begin : g_phy_gtp

    usb3_gtp_phy #(
        .SIM_GTRESET_SPEEDUP(SIM_GTRESET_SPEEDUP),
        .SIM_EXAMPLE_SIMULATION(SIM_EXAMPLE_SIMULATION),
        .STABLE_CLOCK_PERIOD(STABLE_CLOCK_PERIOD)
    ) u_phy (
        .refclk_p(refclk_p), .refclk_n(refclk_n), .sys_clk(sys_clk),
        .reset_n(reset_n), .local_power_good(local_power_good),
        .pipe_reset_n(phy_reset_n_o),
        // in U0 the RX face withholds no word and substitutes K28.4 on decode error (§6.3.1.4)
        .pipe_rx_stream_u0(ltssm_state_o == 5'd16),
        .pipe_clk(pipe_clk), .pll_locked(), .clock_locked(usb_clk_locked),
        .gt_reset_done(),
        .pipe_rx_data(phy_rx_data), .pipe_rx_datak(phy_rx_datak),
        .pipe_rx_valid(phy_rx_valid), .pipe_rx_elecidle(phy_rx_elec),
        .pipe_rx_status(phy_rx_status), .pipe_phy_status(phy_phy_status),
        .pipe_pwrpresent(phy_pwr_present),
        .pipe_tx_data(phy_tx_data), .pipe_tx_datak(phy_tx_datak),
        .pipe_tx_elecidle(phy_tx_elec), .pipe_tx_detrx_lpbk(phy_tx_detrx),
        .pipe_det_req(phy_det_req),
        .pipe_power_down(phy_power_down), .pipe_rx_polarity(phy_rx_polarity),
        .pipe_tx_oneszeros(phy_tx_oneszeros),
        .pipe_tx_deemph(phy_tx_deemph), .pipe_tx_margin(phy_tx_margin),
        .pipe_tx_swing(phy_tx_swing), .pipe_rx_termination(phy_rx_termination),
        .pipe_rate(phy_rate), .pipe_elas_buf_mode(phy_elas_buf_mode),
        .gt_txp(gt_txp), .gt_txn(gt_txn), .gt_rxp(gt_rxp), .gt_rxn(gt_rxn),
        .dbg_gt_plllock(), .dbg_gt_txresetdone(), .dbg_gt_rxresetdone(),
        .dbg_gt_txuserrdy(), .dbg_gt_rxuserrdy(), .dbg_gt_phystatus(),
        .dbg_gt_rxstatus(), .dbg_gt_rxelecidle(), .dbg_gt_rxclkcorcnt(),
        .dbg_gt_rxbyteisaligned(gt_rxbyteisaligned),
        .dbg_gt_rxnotintable(gt_rxnotintable), .dbg_gt_rxdisperr(gt_rxdisperr),
        .dbg_gt_rxbufstatus(gt_rxbufstatus),
        .dbg_gt_rxdata(gt_rxdata_observe), .dbg_gt_rxcharisk(gt_rxcharisk_observe),
        .gt_rxresetdone_raw(), .rx_data_ready(rx_data_ready),
        .dbg_gt_ready(gt_ready),
        .dbg_gt_rxcdrlock_reserved(gt_rxcdrlock_reserved),
        .dbg_gt_rxpmaresetdone(gt_rxpmaresetdone),
        .dbg_gt_drp_reset_helper_done(gt_drp_reset_helper_done),
        .dbg_rx_fsm_done(rx_fsm_done), .dbg_tx_fsm_done(tx_fsm_done),
        .dbg_gt_rxpolarity(gt_rxpolarity_observe),
        .dbg_status(phy_dbg_status),
        .dbg_rx_path(phy_dbg_rx_path),
        // eye-scan DRP pass-through (top-level ports; tie en=0 when unused)
        .drp_master_en(es_drp_en), .drp_addr_i(es_drp_addr[8:0]),
        .drp_di_i(es_drp_di), .drp_en_i(es_drp_en), .drp_we_i(es_drp_we),
        .drp_do_o(es_drp_do), .drp_rdy_o(es_drp_rdy), .es_data_error_o(es_data_error)
    );
    assign phy_dbg_evt = 32'd0;

    end endgenerate

    usb3_pipe_device #(.USB3_VBUS_SENSE(USB3_VBUS_SENSE),
                       .EP1_IN_IDLE_LIMIT(EP1_IN_IDLE_LIMIT)) u_dev (
        .pipe_clk(pipe_clk),
        .reset_n(dev_reset_n),
        .local_power_good(local_power_good),
        .vbus_present_i(vbus_present_i),

        .phy_pipe_rx_data(phy_rx_data), .phy_pipe_rx_datak(phy_rx_datak),
        .phy_pipe_rx_valid(phy_rx_valid), .phy_rx_elecidle(phy_rx_elec),
        .phy_rx_status(phy_rx_status), .phy_phy_status(phy_phy_status),
        .phy_pwrpresent(phy_pwr_present),

        .phy_pipe_tx_data(phy_tx_data), .phy_pipe_tx_datak(phy_tx_datak),
        .phy_tx_elecidle(phy_tx_elec), .phy_tx_detrx_lpbk(phy_tx_detrx),
        .phy_det_req(phy_det_req),
        .phy_power_down(phy_power_down), .phy_rx_polarity(phy_rx_polarity),
        .phy_tx_oneszeros(phy_tx_oneszeros), .phy_tx_deemph(phy_tx_deemph),
        .phy_tx_margin(phy_tx_margin), .phy_tx_swing(phy_tx_swing),
        .phy_rx_termination(phy_rx_termination), .phy_rate(phy_rate),
        .phy_elas_buf_mode(phy_elas_buf_mode), .phy_reset_n_o(phy_reset_n_o),

        .usb_attached(usb_attached), .usb_configured(usb_configured),
        .user_stream_active(user_stream_active),
        .ltssm_state_o(ltssm_state_o),
        .dbg_lfps(pipe_dbg_lfps),
        .dbg_train(pipe_dbg_train),
        .dbg_state(pipe_dbg_state),
        .dbg_first_cause(pipe_dbg_first_cause),
        .dbg_u0_epoch(link_dbg_u0_epoch),
        .dbg_live_obs(link_dbg_live),
        .dbg_evt(link_dbg_evt),
        .dbg_dpp_pulse(link_dpp_pulse), .dbg_eob_pulse(link_eob_pulse),
        .warm_or_hot_reset_o(warm_or_hot_reset_o),
        .debug_status(debug_status),
        .dbg_ep0_req(dbg_ep0_req),
        .dbg_hp_tx(dbg_hp_tx_o),
        .dbg_hp_tx_vld(dbg_hp_tx_vld_o),

        .user_w_write_32_wren(user_w_write_32_wren),
        .user_w_write_32_data(user_w_write_32_data),
        .user_w_write_32_full(user_w_write_32_full),
        .user_r_read_32_rden(user_r_read_32_rden),
        .user_r_read_32_data(user_r_read_32_data),
        .user_r_read_32_empty(user_r_read_32_empty),
        .user_w_write_8_wren(user_w_write_8_wren),
        .user_w_write_8_data(user_w_write_8_data),
        .user_w_write_8_full(user_w_write_8_full),
        .user_r_read_8_rden(user_r_read_8_rden),
        .user_r_read_8_data(user_r_read_8_data),
        .user_r_read_8_empty(user_r_read_8_empty)
    );

    generate if (DEBUG_ENABLE) begin : g_debug

    assign dbg_status = {
        debug_status,
        phy_dbg_status[55:44],
        usb_configured,
        usb_attached,
        usb_clk_locked,
        ltssm_state_o,
        phy_dbg_status[35:32],
        phy_dbg_status[31:0]
    };

    // ------------------------------------------------------------------
    // Raw GTP RXELECIDLE activity monitor for the LFPS trace. This is
    // observational only: it does not drive the PHY, controller, or reset.
    // PHY dbg_status[8] is the primitive gt_rxelecidle. The counter runs
    // only while the controller is in Polling.LFPS and is held on the
    // synchronized trace freeze. Non-cycle-exact by a few pipe_clk cycles.
    // ------------------------------------------------------------------
    wire raw_gt_rxelec = phy_dbg_status[8];
    (* ASYNC_REG = "TRUE" *) reg [1:0] lfps_freeze_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] lfps_window_sync;
    reg        lfps_window_d;
    reg        lfps_freeze_d;
    reg        raw_gt_prev;
    reg [11:0] raw_gt_edges;
    reg        raw_gt_sat;
    reg [11:0] raw_gt_edges_hold;
    reg        raw_gt_sat_hold;
    reg        raw_gt_level_hold;
    reg        raw_gt_hold_valid;

    always @(posedge pipe_clk or negedge dev_reset_n) begin
        if (!dev_reset_n) begin
            lfps_freeze_sync <= 2'b00;
            lfps_window_sync <= 2'b00;
            lfps_window_d <= 0;
            lfps_freeze_d <= 0;
            raw_gt_prev <= 0;
            raw_gt_edges <= 0;
            raw_gt_sat <= 0;
            raw_gt_edges_hold <= 0;
            raw_gt_sat_hold <= 0;
            raw_gt_level_hold <= 0;
            raw_gt_hold_valid <= 0;
        end else begin
            lfps_freeze_sync <= {lfps_freeze_sync[0], pipe_dbg_lfps[8]};
            lfps_window_sync <= {lfps_window_sync[0], (ltssm_state_o == 5'd10)};

            if (lfps_window_sync[1] && !lfps_window_d) begin
                raw_gt_edges <= 0;
                raw_gt_sat <= 0;
                raw_gt_prev <= raw_gt_rxelec;
                raw_gt_hold_valid <= 0;
            end else if (lfps_window_sync[1]) begin
                if (raw_gt_rxelec != raw_gt_prev) begin
                    if (raw_gt_edges == 12'hFFF)
                        raw_gt_sat <= 1;
                    else
                        raw_gt_edges <= raw_gt_edges + 1'b1;
                end
                raw_gt_prev <= raw_gt_rxelec;
            end
            lfps_window_d <= lfps_window_sync[1];

            if (lfps_freeze_sync[1] && !lfps_freeze_d) begin
                raw_gt_edges_hold <= raw_gt_edges;
                raw_gt_sat_hold <= raw_gt_sat;
                raw_gt_level_hold <= raw_gt_rxelec;
                raw_gt_hold_valid <= 1;
            end
            lfps_freeze_d <= lfps_freeze_sync[1];
        end
    end

    wire [11:0] raw_gt_edges_out = raw_gt_hold_valid ? raw_gt_edges_hold : raw_gt_edges;
    wire        raw_gt_sat_out   = raw_gt_hold_valid ? raw_gt_sat_hold : raw_gt_sat;
    wire        raw_gt_level_out = raw_gt_hold_valid ? raw_gt_level_hold : raw_gt_rxelec;
    wire        raw_gt_activity  = (raw_gt_edges_out != 12'd0);
    wire [127:0] trace_ext = pipe_dbg_lfps;

    // Override the LTSSM placeholder raw-controller fields with the real
    // primitive GTP activity and its held snapshot. Other fields pass through.
    assign dbg_lfps = {
        trace_ext[127:94],
        trace_ext[93:82],
        raw_gt_edges_out,
        trace_ext[69:64],
        trace_ext[63:32],
        trace_ext[31:27],
        raw_gt_level_out,
        trace_ext[25:13],
        raw_gt_sat_out,
        raw_gt_activity,
        trace_ext[10:0]
    };

    wire [31:0] run_evt;
    wire        run_evt_valid;
    wire [31:0] run_dbg;
    usb3_raw_runlength u_raw_runs (
        .clk             (pipe_clk),
        .reset_n         (dev_reset_n),
        .ltssm_state     (ltssm_state_o),
        .gt_ready        (gt_ready),
        .raw_rxelecidle  (phy_dbg_status[8]),
        .tx_elecidle     (phy_tx_elec),
        .dbg_runs        (dbg_runs),
        .run_evt         (run_evt),
        .run_evt_valid   (run_evt_valid),
        .run_dbg         (run_dbg)
    );
    // Two spare dbg_live bits carry the observer's liveness, so a ring that
    // shows no run-length rows can be diagnosed instead of guessed at:
    //   [111] arm count is non-zero        (the window is being armed at all)
    //   [121] freeze count tracks arm count (armed windows actually close)
    // Board run 2026-12-06: three kind-11 rows in a 2.2 s ring with 660/92/89 ms
    // dwells, when a 2.1 ms wait timeout should give ~300 per dwell.
    assign dbg_live[111] = (run_dbg[31:16] != 16'd0);
    assign dbg_live[121] = (run_dbg[15:0] == run_dbg[31:16]);
    // [118] carries the saturating count of RECEIVED TS2 ordered sets. The
    // per-cycle pulses (set_ts1_found / set_ts2_found, dbg_live[119]/[120]) are
    // unreadable by JTAG sampling, so the question "did Polling.Configuration
    // ever see a TS2" had no answer. It matters now: the ring shows the link
    // reaching Polling.Configuration repeatedly and leaving after ~10 ms, and
    // that state only exits on (tc==8 && tsc==64), where tsc does not even start
    // until tc>0 -- i.e. until at least one TS2 was received.
    assign dbg_live[118]    = (pipe_dbg_train[18:16] == 3'd7);

    // Live post-Polling status. BSCAN CAPTURE samples this through its 2FF;
    // this word is intentionally not frozen by the event-trace logic.
    // Board burst telemetry: count DPs sent and DPs with EOB from the event
    // bus (kind==DP at evt[28:27]==1, eob at evt[51]); sampled over the C#
    // continuous-flow window to measure the real EOB rate.
`ifdef USB3_ILA_DEBUG
    (* mark_debug = "true" *) reg [7:0] dpp_cnt_r, eob_cnt_r;
`else
    reg [7:0] dpp_cnt_r, eob_cnt_r;
`endif
    assign dpp_cnt = dpp_cnt_r;
    assign eob_cnt = eob_cnt_r;
    always @(posedge pipe_clk or negedge dev_reset_n) begin
        if (!dev_reset_n) begin
            dpp_cnt_r <= 8'd0;
            eob_cnt_r <= 8'd0;
        end else begin
            if (link_dpp_pulse)
                dpp_cnt_r <= dpp_cnt_r + 8'd1;
            if (link_eob_pulse)
                eob_cnt_r <= eob_cnt_r + 8'd1;
        end
    end
    assign dbg_live[7:0]    = 8'hA7;
    assign dbg_live[11:8]   = 4'h3;
    assign dbg_live[16:12]  = ltssm_state_o;
    assign dbg_live[17]     = phy_rx_valid;
    assign dbg_live[20:18]  = phy_rx_status;
    assign dbg_live[21]     = phy_rx_elec;
    assign dbg_live[22]     = phy_tx_elec;
    assign dbg_live[24:23]  = phy_power_down;
    assign dbg_live[25]     = usb_clk_locked;
    assign dbg_live[26]     = usb_attached;
    assign dbg_live[27]     = usb_configured;
    assign dbg_live[28]     = gt_ready;
    assign dbg_live[29]     = phy_dbg_status[10];
    assign dbg_live[30]     = rx_data_ready;
    assign dbg_live[31]     = 1'b0; // spare
    assign dbg_live[63:32]  = phy_dbg_status[31:0];
    assign dbg_live[95:64]  = phy_dbg_status[63:32];
    assign dbg_live[96]     = gt_rxbyteisaligned;
    assign dbg_live[100:97] = gt_rxnotintable;
    assign dbg_live[104:101]= gt_rxdisperr;
    assign dbg_live[107:105]= gt_rxbufstatus;
    assign dbg_live[110:108]= pipe_dbg_train[2:0];   // align_state
    // [118:110] was serdes_lock (pipe_dbg_train[10:3]); serdes_lock is
    // meaningless until the link trains, and the link cannot train until the
    // receiver-detect handshake below works, so those bits now carry it.
    assign dbg_live[119]    = pipe_dbg_train[11];    // set_ts1_found
    assign dbg_live[120]    = pipe_dbg_train[12];    // set_ts2_found
    // [127:121] carries the Polling.LFPS diagnosis while the link is stuck
    // before training, and the TS-detection counters once it gets there. The
    // LFPS fields (raw_runlength triggered / window_complete / seg_count /
    // max_high) are what identified the RX-buffer misconfiguration; ts1_seen
    // and ts2_seen are what identify the current stall in ACTIVE_QUIET.
    //
    // Note the two observation paths that misled earlier and are NOT used here:
    //  1. phy dbg_status[43:37] (rxel_edges) saturates at 127 and is never
    //     cleared, so 127 is its steady state, not evidence of chatter.
    //  2. dbg_live[95:64] aliases phy_dbg_status[63:32], so bits 69..76 are
    //     that same counter, not usb3_device's window-local raw_gt_edges.
    // LFPS burst measurement. The buffer fix (§9.13) made raw RXELECIDLE start
    // toggling inside Polling, so the question is no longer "is anything there"
    // but "does the burst fit the windows". raw_runlength froze the first 16
    // completed runs; seg_count and max_high/max_low are what decide it:
    //   [121]     triggered         -- a falling edge was seen in Polling
    //   [122]     window_complete   -- the 4096-sample window finished
    //   [124:123] seg_count[1:0]    -- completed runs, low bits
    //   [126:125] max_high[11:10]   -- longest idle gap, high bits
    //   [127]     max_low[11]       -- longest activity run, top bit
    // Receiver-detect result capture (observation only).
    //
    // This replaced the LFPS burst fields, which cannot be read while the link
    // never leaves Rx.Detect. The ctrl drives gt_rxstatus onto phy_rx_status for
    // exactly one cycle, alongside the pipe_phy_status pulse, and then resumes
    // its 8b/10b error translation (which is why every random JTAG sample reads
    // 3'b100 = RXNOTINTABLE). Sampling cannot land in that single cycle, so hold
    // the last result and count attempts against "present" outcomes instead.
    //   [124:122] last RXSTATUS seen at the detect pulse
    //   [125]     at least one attempt reported 011 (receiver present)
    //   [127:126] attempt counter, low bits
    reg [2:0] rxdet_result_q   = 3'b000;
    reg [7:0] rxdet_attempts_q = 8'd0;
    reg [7:0] rxdet_present_q  = 8'd0;
    always @(posedge pipe_clk) begin
        if (phy_dbg_status[34]) begin              // pipe_phy_status pulse
            rxdet_result_q   <= phy_rx_status;
            rxdet_attempts_q <= rxdet_attempts_q + 8'd1;
            if (phy_rx_status == 3'b011)
                rxdet_present_q <= rxdet_present_q + 8'd1;
        end
    end
    // [125:122] first link error that caused a Recovery, latched until reset:
    //   {err_hp_seq, err_lgood_order, err_lcrd_mismatch, err_lbad_recv}, 0 = none.
    // Replaces the RXSTATUS capture: the GT reporting 011 on a real detect is
    // established (109/200 after the detect_armed fix), so those bits are done.
    assign dbg_live[125:122] = pipe_dbg_first_cause;
    assign dbg_live[127:126] = rxdet_attempts_q[1:0];

    // Receiver-detect handshake, straight from the pipe FSM on dbg_state (see
    // usb3_g1_pipe.v). Together with the capture above this answers the only
    // question left: the GT reports 011, so does this FSM ever raise
    // partner_detected, and where is it when the result arrives?
    //   dbg_live[117:112] = dbg_state = {ever, at_pulse, state_at_pulse[2:0], live}
    assign dbg_live[117:112]  = pipe_dbg_state;

    usb3_rx_capture u_rx_capture (
        .clk(pipe_clk), .reset_n(dev_reset_n),
        .ltssm_state(ltssm_state_o), .align_state(pipe_dbg_train[2:0]),
        .serdes_lock(pipe_dbg_train[10:3]),
        .rxdata(gt_rxdata_observe), .rxcharisk(gt_rxcharisk_observe),
        .rxnotintable(gt_rxnotintable), .rxdisperr(gt_rxdisperr),
        .rxbufstatus(gt_rxbufstatus), .byte_aligned(gt_rxbyteisaligned),
        .raw_elecidle(phy_dbg_status[8]), .pipe_valid(phy_rx_valid),
        .rx_data_ready(rx_data_ready), .native_rxresetdone(phy_dbg_status[4]),
        .rxpmaresetdone(gt_rxpmaresetdone),
        .rxcdrlock_reserved(gt_rxcdrlock_reserved),
        .drp_reset_helper_done(gt_drp_reset_helper_done),
        .rxpolarity(gt_rxpolarity_observe), .gt_ready(gt_ready),
        .rx_fsm_done(rx_fsm_done), .tx_fsm_done(tx_fsm_done),
        .rx_path_obs(phy_dbg_rx_path),
        .u0_epoch_obs(link_dbg_u0_epoch),
        .link_live_obs(link_dbg_live),
        .status(dbg_rx256)
    );

    // USER2 IN event recorder (observation only); its inputs are registered
    // once so the recorder adds no load or logic depth on the production nets.
    // The protocol live word is dbg_live_obs[55:28], the link live word [27:0].
    reg [98:0] evt_q;
    reg [55:0] live_q;
    reg [4:0]  ltssm_q;
    always @(posedge pipe_clk) begin
        evt_q   <= link_dbg_evt;
        live_q  <= link_dbg_live;
        ltssm_q <= ltssm_state_o;
    end
    // RX error event for the recorder (link event class 3, kind 0): a
    // delivered word whose PIPE RxStatus reports an 8b/10b decode (100),
    // disparity (111) or elastic buffer (101/110) error, with the low half
    // of that word. pipe_rx_status is the ctrl's register of the previous
    // cycle's bridge flags, so the word is the one captured a cycle before
    // the status (the first version read the raw rxusrclk2 bus instead).
    // PHY events (class 3, kinds 1..10) come from the GTY front end behind
    // the link events; the periodic kinds 8..10 go ahead of the RX error
    // events, which a storm produces every cycle.
    reg        rx_word_q;
    reg [31:0] rx_data_q;
    reg [31:0] rx_err_evt;
    reg [31:0] phy_evt_q;
    reg [31:0] run_evt_q;
    reg        run_evt_v_q;
    always @(posedge pipe_clk) begin
        rx_word_q <= phy_rx_valid;
        rx_data_q <= phy_rx_data;
        rx_err_evt <= 32'd0;
        if (rx_word_q && phy_rx_status[2])
            rx_err_evt <= {2'b10, 2'd3, 4'd0, 1'b0, phy_rx_status[2:0], 4'd0, rx_data_q[15:0]};
        phy_evt_q <= phy_dbg_evt;
        run_evt_q <= run_evt;
        run_evt_v_q <= run_evt_valid;
    end
    if (IN_EVENTS_ENABLE) begin : g_in_events
        usb3_in_events #(.FREE_RUN(0), .U0_EXIT_TRIGGER(0), .OUT_ERR_TRIGGER(1)) u_in_events (
            .clk(pipe_clk), .reset_n(dev_reset_n), .ltssm_state(ltssm_q),
            .prot_evt(evt_q[61:0]), .link_evt(evt_q[66:62]),
            // Priority: link/protocol events, then the per-Polling.LFPS raw
            // run-length verdict (kind 11), then the periodic PHY samples
            // (kinds 8..10), then the RX error storm. The run-length row is
            // one row per Polling.LFPS window, so it cannot crowd the ring,
            // and it is the measurement that decides whether the LFPS carrier
            // reaches the LTSSM intact.
            //
            // The recovered-clock meter (kind 10) is suppressed while the LTSSM
            // is in Polling.LFPS. Measured 2026-12-06: that state is where the
            // link now lives (360 ms timeout), the meter fires every 1024
            // cycles, and it filled 984 of 1024 ring rows -- it evicted the very
            // run-length row this instrumentation exists for. The meter's
            // question ("is the recovered clock 125 MHz") is already answered
            // outside that state, and inside it the answer is meaningless
            // because the line carries LFPS, not 8b/10b data.
            .lk_evt(evt_q[98] ? evt_q[98:67] :
                     run_evt_v_q ? run_evt_q :
                     (phy_evt_q[31] && phy_evt_q[27:24] >= 4'd8 &&
                      !(ltssm_q == 5'd10 && phy_evt_q[27:24] == 4'd10)) ? phy_evt_q :
                     rx_err_evt[31] ? rx_err_evt : phy_evt_q),
            .prot_live(live_q[55:28]), .link_live(live_q[27:0]));
    end

    end else begin : g_no_debug
        assign dbg_status = 64'd0;
        assign dbg_lfps   = 128'd0;
        assign dbg_runs   = 256'd0;
        assign dbg_live   = 128'd0;
        assign dbg_rx256  = 256'd0;
        assign dpp_cnt    = 8'd0;
        assign eob_cnt    = 8'd0;
    end endgenerate

`ifdef USB3_ILA_DEBUG
// ILA-only aliases (no functional fan-out): GT 8b/10b decode errors.
(* mark_debug = "true", dont_touch = "true" *) wire [3:0] dbg_gt_nit  = gt_rxnotintable;
(* mark_debug = "true", dont_touch = "true" *) wire [3:0] dbg_gt_disp = gt_rxdisperr;
(* mark_debug = "true", dont_touch = "true" *) wire       dbg_gt_err_any = (|gt_rxnotintable) || (|gt_rxdisperr);

// RX bridge path observation (test/usb3_rx256_schema.json "rx_path_obs_layout"),
// the counters that prove whether the bridge dropped or re-framed words.
(* mark_debug = "true", dont_touch = "true" *) wire       dbg_rp_wordvalid = phy_dbg_rx_path[8];
(* mark_debug = "true", dont_touch = "true" *) wire       dbg_rp_primed    = phy_dbg_rx_path[9];
(* mark_debug = "true", dont_touch = "true" *) wire       dbg_rp_running   = phy_dbg_rx_path[10];
(* mark_debug = "true", dont_touch = "true" *) wire       dbg_rp_unf       = phy_dbg_rx_path[11];
(* mark_debug = "true", dont_touch = "true" *) wire       dbg_rp_ovf       = phy_dbg_rx_path[12];
(* mark_debug = "true", dont_touch = "true" *) wire       dbg_rp_phalign   = phy_dbg_rx_path[16];
(* mark_debug = "true", dont_touch = "true" *) wire [7:0] dbg_rp_skpdrops = phy_dbg_rx_path[39:32];
(* mark_debug = "true", dont_touch = "true" *) wire [7:0] dbg_rp_recap    = phy_dbg_rx_path[55:48];
`endif

endmodule
