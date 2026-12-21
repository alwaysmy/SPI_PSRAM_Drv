// USB3 GTP PHY wrapper: real GTPE2 core + PIPE control + real status bundle.
//
// Instantiates the canonical generated GTP core (repo phy/gtp) and the vendor
// user-clock source, with the PIPE-required primitive signals exposed through
// the hierarchy (TXDETECTRX, TX8B10BBYPASS, PHYSTATUS, RXSTATUS, RXELECIDLE,
// RXBUFSTATUS) by a mechanical port addition documented in the regen patch.
//
// Clocking/reset architecture (fixes from design review):
//  - Fabric sysclk = the support IBUFDS_GTE2 reference output -> BUFG (not the
//    differential MGT pad directly), 125 MHz; the reset/pd domain uses the
//    independent board sys_clk (50 MHz, STABLE_CLOCK_PERIOD=20), supplied by
//    the caller already through the board's single IBUF+BUFG.
//  - The initial GT reset sequence and the soft-reset pulse run in that stable
//    sysclk domain, independent of TXOUTCLK/MMCM, so a clock-startup deadlock
//    cannot occur. PIPE power/detect PD changes are transferred with a toggle
//    handshake into the sysclk domain.
//  - GT resets are active-high pulses; reset_n (async, active-low) and
//    local_power_good actually gate the ctrl and the GT resets (power loss
//    produces reset/idle, not just a status bit).
//  - The ctrl sequence epoch is a real raw-GT epoch: seq_done is cleared by the
//    GT reset pulse and set only by primitive pll lock + TX/RX RESETDONE +
//    real user-ready; the vendor frame/data_valid-gated FSM done is NOT used as
//    the sequence completion (kept only as a debug observation).
//  - TXUSERRDY/RXUSERRDY are GTPE2 inputs; dbg_gt_txuserrdy/rxuserrdy are the
//    wrapper request levels (from the support MMCM locks), labelled as such.
//    RX uses the support RX MMCM lock, not the TX lock.

`timescale 1ns / 1ps

`default_nettype none

module usb3_gtp_phy #(
    parameter SIM_GTRESET_SPEEDUP  = "FALSE",
    parameter SIM_EXAMPLE_SIMULATION = 0,
    parameter STABLE_CLOCK_PERIOD  = 20
) (
    // Board / clocks / reset
    input  wire        refclk_p,
    input  wire        refclk_n,
    input  wire        sys_clk,             // independent stable board clock (50 MHz); reset/MMCM-reset domain
    input  wire        reset_n,             // asynchronous, active-low (GT boot)
    input  wire        local_power_good,    // active-high
    input  wire        pipe_reset_n = 1'b1, // PIPE Reset from the controller (ctrl only)
    input  wire        pipe_rx_stream_u0 = 1'b0, // 1 in U0: enable K28.4 sub & disable comma align
    output wire        pipe_clk,            // 125 MHz PIPE clock
    output wire        pll_locked,          // raw GT PLL0LOCK only (unchanged semantics)
    output wire        clock_locked,        // combined valid: PLL0LOCK && !PLL0REFCLKLOST && both MMCM LOCKED
    output wire        gt_reset_done,

    // PIPE RX
    output wire [31:0] pipe_rx_data,
    output wire [3:0]  pipe_rx_datak,
    output wire        pipe_rx_valid,
    output wire        pipe_rx_elecidle,
    output wire [2:0]  pipe_rx_status,
    output wire        pipe_phy_status,
    output wire        pipe_pwrpresent,

    // PIPE TX / control
    input  wire [31:0] pipe_tx_data,
    input  wire [3:0]  pipe_tx_datak,
    input  wire        pipe_tx_elecidle,
    input  wire        pipe_tx_detrx_lpbk,
    // FSM-only receiver-detect request, same as on GTY. Behaviour on 7 series is
    // unchanged: its LTSSM sends LFPS from P0, where the pd_p2 term in
    // detect_req is false, so the LTSSM's TxDetectRx never triggered a detection
    // here anyway.
    input  wire        pipe_det_req,
    input  wire [1:0]  pipe_power_down,
    input  wire        pipe_rx_polarity,
    input  wire        pipe_tx_oneszeros,
    input  wire [1:0]  pipe_tx_deemph,
    input  wire [2:0]  pipe_tx_margin,
    input  wire        pipe_tx_swing,
    input  wire        pipe_rx_termination,
    input  wire        pipe_rate,           // 1 = 5.0 Gb/s in this controller
    input  wire        pipe_elas_buf_mode,

    // GT pins
    output wire        gt_txp,
    output wire        gt_txn,
    input  wire        gt_rxp,
    input  wire        gt_rxn,

    // Real GT status bundle (tapped from the instantiated primitive) and the
    // raw/data-ready split required by the boot contract.
    output wire        dbg_gt_plllock,
    output wire        dbg_gt_pll0refclklost, // async, 1 = reference clock lost
    output wire        dbg_tx_mmcm_lock,
    output wire        dbg_rx_mmcm_lock,
    output wire        dbg_gt_txresetdone,
    output wire        dbg_gt_rxresetdone,
    output wire        dbg_gt_txuserrdy,     // wrapper request level (GTP input)
    output wire        dbg_gt_rxuserrdy,     // wrapper request level (GTP input)
    output wire        dbg_gt_phystatus,
    output wire [2:0]  dbg_gt_rxstatus,
    output wire        dbg_gt_rxelecidle,
    output wire [1:0]  dbg_gt_rxclkcorcnt,
    output wire        dbg_gt_rxbyteisaligned,
    output wire [3:0]  dbg_gt_rxnotintable,
    output wire [3:0]  dbg_gt_rxdisperr,
    output wire [2:0]  dbg_gt_rxbufstatus,
    output wire [31:0] dbg_gt_rxdata,
    output wire [3:0]  dbg_gt_rxcharisk,
    output wire        gt_rxresetdone_raw,
    output wire        rx_data_ready,
    output wire        dbg_gt_ready,
    output wire        dbg_gt_rxcdrlock_reserved,
    output wire        dbg_gt_rxpmaresetdone,
    output wire        dbg_gt_drp_reset_helper_done,
    output wire        dbg_rx_fsm_done,
    output wire        dbg_tx_fsm_done,
    output wire        dbg_gt_rxpolarity,
    output wire [63:0] dbg_status,
    // Read-only RX buffer bypass observation (pipe_clk domain, live). Layout
    // in test/usb3_rx256_schema.json "rx_path_obs".
    output wire [55:0] dbg_rx_path,
    // Channel DRP pass-through for host-driven eye scan (debug builds only;
    // driven inactive by the top when unused). clk domain = pipe_clk.
    input  wire        drp_master_en,
    input  wire [8:0]  drp_addr_i,
    input  wire [15:0] drp_di_i,
    input  wire        drp_en_i,
    input  wire        drp_we_i,
    output wire [15:0] drp_do_o,
    output wire        drp_rdy_o,
    output wire        es_data_error_o
);

    // ------------------------------------------------------------------
    // Stable reset/PD domain clock comes from the independent board sys_clk
    // (50 MHz), NOT from the GT reference: the reference can disappear and the
    // reset FSM must still observe the loss and re-pulse MMCM/GT resets.
    // STABLE_CLOCK_PERIOD=20 matches 50 MHz (support + init FSM).
    //
    // sys_clk is supplied already buffered: the board top has the single
    // IBUF+BUFG for the oscillator pin and feeds both the Clocking Wizard and
    // this wrapper from that net. Do not add another buffer here; the IP input
    // buffer is disabled (PRIM_SOURCE=No_buffer) and the pin must drive exactly
    // one IBUF (RPBF-2). Keep the internal name for the existing hierarchy.
    // ------------------------------------------------------------------
    wire refclk_fabric;
    wire sysclk;
    assign sysclk = sys_clk;

    // Slow gray heartbeats for read-only JTAG diagnostics. The source clock
    // holds the counter if it stops; no wait/feedback to the live design.
    function [3:0] gray4_next(input [3:0] g);
        reg [3:0] b;
        begin
            b = g ^ (g >> 1);
            b = b + 4'd1;
            gray4_next = b ^ (b >> 1);
        end
    endfunction
    reg [21:0] sys_div;
    reg [23:0] ref_div, pipe_div;
    reg [3:0] sys_hb_gray, ref_hb_gray, pipe_hb_gray;
    always @(posedge sysclk) begin
        sys_div <= sys_div + 22'd1;
        if (sys_div[21]) sys_hb_gray <= gray4_next(sys_hb_gray);
    end
    always @(posedge refclk_fabric) begin
        ref_div <= ref_div + 24'd1;
        if (ref_div[23]) ref_hb_gray <= gray4_next(ref_hb_gray);
    end
    always @(posedge pipe_clk) begin
        pipe_div <= pipe_div + 24'd1;
        if (pipe_div[23]) pipe_hb_gray <= gray4_next(pipe_hb_gray);
    end
    wire [2:0] ctrl_dbg_state;
    wire [4:0] ctrl_dbg_flags;

    // ------------------------------------------------------------------
    // Power-good + reset sync in the stable domain. local_power_good gates the
    // ctrl and the GT resets (real power-loss effect, not a status bit).
    // ------------------------------------------------------------------
    reg pg_s1, pg_s2;
    always @(posedge sysclk or negedge reset_n) begin
        if (!reset_n) begin
            pg_s1 <= 1'b0;
            pg_s2 <= 1'b0;
        end else begin
            pg_s1 <= local_power_good;
            pg_s2 <= pg_s1;
        end
    end
    wire sys_reset_n = pg_s2;

    // Power-good/reset is generated in the stable sysclk domain. The PIPE
    // logic must see it asynchronous-asserted and synchronously deasserted.
    // combine board reset and PG so a PG drop holds pipe logic even if pipe_clk
    // stops. The synchronizer's D is constant; the async reset is the only
    // sys->pipe reset path.
    wire pipe_arst_n = reset_n && sys_reset_n;
    (* ASYNC_REG = "TRUE" *) reg [1:0] pipe_rst_sync;
    always @(posedge pipe_clk or negedge pipe_arst_n) begin
        if (!pipe_arst_n)
            pipe_rst_sync <= 2'b00;
        else
            pipe_rst_sync <= {pipe_rst_sync[0], 1'b1};
    end
    wire pipe_reset_sync_n = pipe_rst_sync[1];


    wire gt_tx_pd_change, gt_rx_pd_change;

    // PIPE pd_change (pipe_clk domain) -> toggle -> sysclk domain pulse.
    reg pd_tog;
    always @(posedge pipe_clk or negedge pipe_reset_sync_n) begin
        if (!pipe_reset_sync_n)
            pd_tog <= 1'b0;
        else if (gt_tx_pd_change | gt_rx_pd_change)
            pd_tog <= ~pd_tog;
    end
    (* ASYNC_REG = "TRUE" *) reg pd_tog_s1, pd_tog_s2;
    reg pd_tog_s3;
    always @(posedge sysclk or negedge sys_reset_n) begin
        if (!sys_reset_n) begin
            pd_tog_s1 <= 1'b0;
            pd_tog_s2 <= 1'b0;
            pd_tog_s3 <= 1'b0;
        end else begin
            pd_tog_s1 <= pd_tog;
            pd_tog_s2 <= pd_tog_s1;
            pd_tog_s3 <= pd_tog_s2;
        end
    end
    wire pd_req = pd_tog_s2 ^ pd_tog_s3;

    wire        gt_plllock;
    wire        gt_pll0refclklost;
    wire        tx_mmcm_lock, rx_mmcm_lock;

    localparam RST_INIT  = 3'd0,
               RST_ARMED = 3'd1,
               RST_PULSE = 3'd2,
               RST_WAIT  = 3'd3,
               RST_PD    = 3'd4,
               RST_IPULSE = 3'd5,
               RST_IWAIT  = 3'd6;

    reg  [2:0]  rst_st;
    reg  [5:0]  gt_rst_cnt;
    wire        gt_gttxreset, gt_gtrxreset;

    // Synchronize the raw GT reset event into the pipe domain for the
    // seq_done epoch clear; the event is a level/pulse, not a data bus.
    (* ASYNC_REG = "TRUE" *) reg [1:0] gt_rst_sync;
    always @(posedge pipe_clk or negedge pipe_reset_sync_n) begin
        if (!pipe_reset_sync_n)
            gt_rst_sync <= 2'b00;
        else
            gt_rst_sync <= {gt_rst_sync[0], (gt_gttxreset | gt_gtrxreset)};
    end
    wire gt_rst_active_pipe = gt_rst_sync[1];

    // Exact-width TX / loopback / detect nets (were implicit 1-bit nets).
    // Production RX / status / PD nets (explicit widths; no implicit nets).
    wire [1:0]  gt_rxpd, gt_txpd;
    wire [2:0]  gt_rxstatus, gt_rxbufstatus;
    wire [1:0]  gt_rxclkcorcnt;
    wire [31:0] gt_rxdata;
    wire [3:0]  gt_rxcharisk;
    wire [3:0]  gt_rxnotintable, gt_rxdisperr;
    wire        gt_rxbyteisaligned;
    wire        gt_rxelecidle;
    wire        gt_phystatus;
    wire        gt_rxresetdone, gt_txresetdone;
    wire        gt_rxcdrlock_reserved;
    wire        gt_rxpmaresetdone;
    wire        gt_drp_reset_helper_done;

    // GT/MMCM status is asynchronous to both the stable sysclk FSM and the
    // pipe sequencer. Synchronize each level separately; these are status
    // levels, not multi-bit data, and the FSM/sequencer consumes the second
    // stage only.
    (* ASYNC_REG = "TRUE" *) reg [1:0] gt_plllock_sys, gt_refclklost_sys;
    (* ASYNC_REG = "TRUE" *) reg [1:0] tx_mmcm_lock_sys, rx_mmcm_lock_sys;
    (* ASYNC_REG = "TRUE" *) reg [1:0] txdone_sys, rxdone_sys;
    always @(posedge sysclk or negedge sys_reset_n) begin
        if (!sys_reset_n) begin
            gt_plllock_sys <= 2'b00; gt_refclklost_sys <= 2'b00;
            tx_mmcm_lock_sys <= 2'b00; rx_mmcm_lock_sys <= 2'b00;
            txdone_sys <= 2'b00; rxdone_sys <= 2'b00;
        end else begin
            gt_plllock_sys <= {gt_plllock_sys[0], gt_plllock};
            gt_refclklost_sys <= {gt_refclklost_sys[0], gt_pll0refclklost};
            tx_mmcm_lock_sys <= {tx_mmcm_lock_sys[0], tx_mmcm_lock};
            rx_mmcm_lock_sys <= {rx_mmcm_lock_sys[0], rx_mmcm_lock};
            txdone_sys <= {txdone_sys[0], gt_txresetdone};
            rxdone_sys <= {rxdone_sys[0], gt_rxresetdone};
        end
    end
    wire gt_plllock_q = gt_plllock_sys[1];
    wire gt_refclklost_q = gt_refclklost_sys[1];
    wire tx_mmcm_lock_q = tx_mmcm_lock_sys[1];
    wire rx_mmcm_lock_q = rx_mmcm_lock_sys[1];
    wire txdone_q = txdone_sys[1];
    wire rxdone_q = rxdone_sys[1];

    (* ASYNC_REG = "TRUE" *) reg [1:0] tx_rdy_pipe, rx_rdy_pipe;
    (* ASYNC_REG = "TRUE" *) reg [1:0] txdone_pipe, rxdone_pipe, plllock_pipe;
    always @(posedge pipe_clk or negedge pipe_reset_sync_n) begin
        if (!pipe_reset_sync_n) begin
            tx_rdy_pipe <= 2'b00; rx_rdy_pipe <= 2'b00;
            txdone_pipe <= 2'b00; rxdone_pipe <= 2'b00; plllock_pipe <= 2'b00;
        end else begin
            tx_rdy_pipe <= {tx_rdy_pipe[0], tx_mmcm_lock};
            rx_rdy_pipe <= {rx_rdy_pipe[0], rx_mmcm_lock};
            txdone_pipe <= {txdone_pipe[0], gt_txresetdone};
            rxdone_pipe <= {rxdone_pipe[0], gt_rxresetdone};
            plllock_pipe <= {plllock_pipe[0], gt_plllock};
        end
    end
    wire tx_rdy_pipe_q = tx_rdy_pipe[1];
    wire rx_rdy_pipe_q = rx_rdy_pipe[1];
    wire txdone_pipe_q = txdone_pipe[1];
    wire rxdone_pipe_q = rxdone_pipe[1];
    wire plllock_pipe_q = plllock_pipe[1];

    wire [31:0] gt_txdata;
    wire [3:0]  gt_txcharisk;
    wire [3:0]  gt_tx8b10bbypass, gt_txchardispmode, gt_txchardispval;
    wire        gt_txelecidle_c, gt_txdetectrx, gt_txpolarity, gt_rxpolarity;
    wire [2:0]  gt_loopback;
    wire [4:0]  gt_txprecursor, gt_txpostcursor;
    wire [3:0]  gt_txdiffctrl;

    // The RX user-clock PLL now follows the recovered clock (RX buffer
    // bypass); its lock is owned by the vendor RX startup FSM and an RX
    // re-capture legitimately drops it. Only TX/reference clocking defines a
    // loss episode for the full GT reset FSM.
    wire mmcm_ready = gt_plllock_q && !gt_refclklost_q && tx_mmcm_lock_q;
    wire gt_ready   = txdone_q && rxdone_q;
    wire loss_level = gt_refclklost_q || !gt_plllock_q || !tx_mmcm_lock_q;
    reg  pd_pending;
    always @(posedge sysclk or negedge sys_reset_n) begin
        if (!sys_reset_n)
            pd_pending <= 1'b0;
        else if (pd_req)
            pd_pending <= 1'b1;
        else if (rst_st == RST_PD)
            pd_pending <= 1'b0;
    end
    wire pd_consume = pd_req || pd_pending;
    wire ref_pulse  = (rst_st == RST_PULSE);
    wire pd_pulse   = (rst_st == RST_PD);
    reg gt_gttxreset_r, gt_gtrxreset_r;
    always @(posedge sysclk or negedge sys_reset_n) begin
        if (!sys_reset_n) begin
            gt_gttxreset_r <= 1'b1;
            gt_gtrxreset_r <= 1'b1;
        end else begin
            gt_gttxreset_r <= ref_pulse || pd_pulse;
            gt_gtrxreset_r <= ref_pulse || pd_pulse;
        end
    end
    reg soft_rst_r;
    always @(posedge sysclk or negedge sys_reset_n) begin
        if (!sys_reset_n)
            soft_rst_r <= 1'b1;
        else
            soft_rst_r <= (rst_st == RST_PULSE) || (rst_st == RST_PD) ||
                          (rst_st == RST_IPULSE);
    end
    assign gt_gttxreset = gt_gttxreset_r;
    assign gt_gtrxreset = gt_gtrxreset_r;

    // RX-only re-capture. With EXAMPLE_USE_CHIPSCOPE=0 the primitive GTRXRESET
    // is driven solely by the vendor RX startup FSM, so the re-capture is a
    // soft_reset_rx pulse: the FSM re-runs GTRXRESET (through the silicon
    // reset helper), waits the CDR settle time and RESETDONE. PLL0 is shared
    // (TX_PLL0_USED=RX_PLL0_USED=TRUE), so the FSM does not reset the PLL, and
    // its RX MMCM reset output is unconnected (RXUSRCLK = TXUSRCLK); the TX
    // path and pipe_clk keep running. Requested by the ctrl when 8b10b data
    // transmission starts (board-proven xillyUSB rx_resync point).
    wire gt_rx_resync;
    wire gt_comma_align_en;   // pipe_clk = TXUSRCLK2 = RXUSRCLK2 domain
    reg  resync_tog;
    always @(posedge pipe_clk or negedge pipe_reset_sync_n) begin
        if (!pipe_reset_sync_n)
            resync_tog <= 1'b0;
        else if (gt_rx_resync)
            resync_tog <= ~resync_tog;
    end
    (* ASYNC_REG = "TRUE" *) reg resync_s1, resync_s2;
    reg resync_s3;
    reg [3:0] rx_resync_cnt;
    always @(posedge sysclk or negedge sys_reset_n) begin
        if (!sys_reset_n) begin
            resync_s1 <= 1'b0; resync_s2 <= 1'b0; resync_s3 <= 1'b0;
            rx_resync_cnt <= 4'd0;
        end else begin
            resync_s1 <= resync_tog;
            resync_s2 <= resync_s1;
            resync_s3 <= resync_s2;
            if (resync_s2 ^ resync_s3)
                rx_resync_cnt <= 4'd15;
            else if (rx_resync_cnt != 4'd0)
                rx_resync_cnt <= rx_resync_cnt - 4'd1;
        end
    end
    reg soft_rst_rx_r;
    reg [7:0] rx_resync_events;   // diagnostic count, saturating
    always @(posedge sysclk or negedge sys_reset_n) begin
        if (!sys_reset_n) begin
            soft_rst_rx_r    <= 1'b1;
            rx_resync_events <= 8'd0;
        end else begin
            soft_rst_rx_r <= (rst_st == RST_PULSE) || (rst_st == RST_PD) ||
                             (rst_st == RST_IPULSE) || (rx_resync_cnt != 4'd0);
            if ((resync_s2 ^ resync_s3) && rx_resync_events != 8'hFF)
                rx_resync_events <= rx_resync_events + 8'd1;
        end
    end

    // Soft reset is also held during RST_INIT: the vendor init FSM must run
    // its initial sequence before the first real lock, otherwise GT/MMCM come
    // up without vendor reset and ctrl seq/ready and LFPS bypass are invalid.
    wire init_pulse = (rst_st == RST_IPULSE);

    // Explicit reset state machine: one vendor soft-reset + GT-reset sequence
    // per real loss episode. MMCM unlocked during WAIT is expected; reset is
    // released there and readiness only returns on real PLL/refclklost/MMCM
    // lock plus real GT resetdone.
    always @(posedge sysclk or negedge sys_reset_n) begin
        if (!sys_reset_n) begin
            rst_st       <= RST_INIT;
            gt_rst_cnt   <= 6'd0;
        end else begin
            case (rst_st)
                RST_INIT:  begin
                               rst_st     <= RST_IPULSE;
                               gt_rst_cnt <= 6'd15;
                           end
                RST_IPULSE: if (gt_rst_cnt == 6'd0)
                               rst_st <= RST_IWAIT;
                            else
                               gt_rst_cnt <= gt_rst_cnt - 6'd1;
                RST_IWAIT:  if (mmcm_ready) rst_st <= RST_ARMED;
                RST_ARMED: if (loss_level) begin
                               rst_st     <= RST_PULSE;
                               gt_rst_cnt <= 6'd63;
                           end else if (pd_consume) begin
                               rst_st     <= RST_PD;
                               gt_rst_cnt <= 6'd31;
                           end
                RST_PULSE: if (gt_rst_cnt == 6'd0)
                               rst_st <= RST_WAIT;
                           else
                               gt_rst_cnt <= gt_rst_cnt - 6'd1;
                RST_WAIT:  if (!loss_level && gt_ready)
                               rst_st <= RST_ARMED;
                RST_PD:    if (gt_rst_cnt == 6'd0)
                               rst_st <= RST_ARMED;
                           else
                               gt_rst_cnt <= gt_rst_cnt - 6'd1;
                default:   rst_st <= RST_INIT;
            endcase
        end
    end

    wire        tx_fsm_done, rx_fsm_done;   // debug observation only

    // User-ready request levels. The PHY power/boot sequencer depends on the
    // pipe_clk source only (TX MMCM), as before: the RX user-clock PLL now
    // tracks the recovered clock, may legitimately unlock in P1/P2 (RxDetect,
    // RXOUTCLK stopped) and is re-locked by the vendor RX FSM, which drives the
    // primitive RXUSERRDY itself (EXAMPLE_USE_CHIPSCOPE=0). Receive data
    // validity is gated separately by the RX elastic buffer (phase alignment).
    wire gt_txuserrdy = tx_mmcm_lock;
    wire gt_rxuserrdy = tx_mmcm_lock;
    wire gt_txuserrdy_pipe = tx_rdy_pipe_q;
    wire gt_rxuserrdy_pipe = tx_rdy_pipe_q;

    wire gt_txelecidle = gt_txelecidle_c | !pipe_reset_sync_n;

    assign gt_rxresetdone_raw = gt_rxresetdone;

    // ------------------------------------------------------------------
    // RX buffer bypass: GT RX outputs are in the recovered-clock domain
    // (rx_usrclk2). usb3_g1_rx_bridge rate-matches them into pipe_clk on SKP.
    // The bridge is held in reset until the RX phase/delay alignment has
    // completed (RXUSRCLK valid and phase aligned); during RX electrical idle
    // no words are written.
    // ------------------------------------------------------------------
    wire        rx_usrclk2;
    wire        rx_phalign_done;   // sysclk domain level from the GT init wrapper
    wire [2:0]  rx_phalign_state;  // sysclk domain, observation only
    wire [31:0] rxb_data;
    wire [3:0]  rxb_charisk, rxb_notintable, rxb_disperr;
    wire        rxb_aligned, rxb_word_valid, rxb_ovf, rxb_unf;
    wire [1:0]  rxb_clkcorcnt;
    wire [5:0]  rxb_level;
    wire        rxb_primed, rxb_running;
    wire [7:0]  rxb_inserts, rxb_drops, rxb_primes;
    usb3_g1_rx_bridge u_rx_bridge (
        .rx_clk             (rx_usrclk2),
        .rx_rst             (!rx_phalign_done),
        .rx_in_valid        (!gt_rxelecidle),
        .rx_data            (gt_rxdata),
        .rx_charisk         (gt_rxcharisk),
        .rx_notintable      (gt_rxnotintable),
        .rx_disperr         (gt_rxdisperr),
        .rx_byteisaligned   (gt_rxbyteisaligned),
        .pipe_clk           (pipe_clk),
        .pipe_data          (rxb_data),
        .pipe_charisk       (rxb_charisk),
        .pipe_notintable    (rxb_notintable),
        .pipe_disperr       (rxb_disperr),
        .pipe_byteisaligned (rxb_aligned),
        .pipe_word_valid    (rxb_word_valid),
        .pipe_clkcorcnt     (rxb_clkcorcnt),
        .overflow_sticky    (rxb_ovf),
        .underflow_sticky   (rxb_unf),
        .obs_rd_level       (rxb_level),
        .obs_primed         (rxb_primed),
        .obs_wr_running     (rxb_running),
        .obs_inserts        (rxb_inserts),
        .obs_drops          (rxb_drops),
        .obs_primes         (rxb_primes)
    );
    // ------------------------------------------------------------------
    // Remaining RX-domain crossings (RX buffer bypass: the GT RX PCS ports
    // RXRESETDONE, PHYSTATUS, RXSTATUS, RXPOLARITY, RX*COMMAALIGNEN are on
    // RXUSRCLK2 = rx_usrclk2, asynchronous to pipe_clk).
    //  * RXRESETDONE: level, 2FF into pipe_clk (rxdone_pipe already does it).
    //  * PHYSTATUS + RXSTATUS (receiver detect result): PHYSTATUS is a
    //    one-RXUSRCLK2 pulse; RXSTATUS is captured on that pulse in rx_usrclk2,
    //    a toggle crosses to pipe_clk and regenerates a one-cycle pulse there
    //    with the held RXSTATUS (stable for many cycles before the toggle is
    //    seen, so no multi-bit skew).
    //  * RXPOLARITY and comma enable: levels from pipe_clk, 2FF into
    //    rx_usrclk2 before the GT ports.
    // ------------------------------------------------------------------
    // One event per PHYSTATUS rising edge: in P1/P2 with the RX user clock
    // taken from the recovered-clock PLL, the level can stay high for more
    // than one RXUSRCLK2 cycle; each assertion is one completion event.
    reg        phys_tog_rx, phys_d_rx;
    reg  [2:0] rxstatus_hold_rx;
    always @(posedge rx_usrclk2) begin
        phys_d_rx <= gt_phystatus;
        if (gt_phystatus && !phys_d_rx) begin
            phys_tog_rx      <= ~phys_tog_rx;
            rxstatus_hold_rx <= gt_rxstatus;
        end
    end
    initial begin phys_tog_rx = 1'b0; phys_d_rx = 1'b0; rxstatus_hold_rx = 3'b000; end
    (* ASYNC_REG = "TRUE" *) reg [1:0] phys_tog_p;
    reg        phys_tog_p_d;
    reg        gt_phystatus_p;
    reg  [2:0] gt_rxstatus_p;
    always @(posedge pipe_clk or negedge pipe_reset_sync_n) begin
        if (!pipe_reset_sync_n) begin
            phys_tog_p     <= 2'b00;
            phys_tog_p_d   <= 1'b0;
            gt_phystatus_p <= 1'b0;
            gt_rxstatus_p  <= 3'b000;
        end else begin
            phys_tog_p     <= {phys_tog_p[0], phys_tog_rx};
            phys_tog_p_d   <= phys_tog_p[1];
            gt_phystatus_p <= phys_tog_p[1] ^ phys_tog_p_d;
            if (phys_tog_p[1] ^ phys_tog_p_d)
                gt_rxstatus_p <= rxstatus_hold_rx;
        end
    end
    (* ASYNC_REG = "TRUE" *) reg [1:0] rxpol_rx, comma_en_rx;
    always @(posedge rx_usrclk2) begin
        rxpol_rx    <= {rxpol_rx[0], gt_rxpolarity};
        comma_en_rx <= {comma_en_rx[0], gt_comma_align_en};
    end
    initial begin rxpol_rx = 2'b00; comma_en_rx = 2'b00; end
    // Bridge overflow flag is sticky in rx_usrclk2; observe it in pipe_clk.
    (* ASYNC_REG = "TRUE" *) reg [1:0] rxb_ovf_p;
    always @(posedge pipe_clk) rxb_ovf_p <= {rxb_ovf_p[0], rxb_ovf};
    initial rxb_ovf_p = 2'b00;

    // ------------------------------------------------------------------
    // RX path observation (read-only). Asynchronous sources cross through
    // independent 2FF observers into pipe_clk; values are not cycle-exact to
    // each other. rx_usrclk2 liveness is a 4-bit Gray heartbeat (changes every
    // 2^10 RXUSRCLK2 cycles) sampled in pipe_clk.
    // ------------------------------------------------------------------
    reg [9:0] rxclk_div;
    reg [3:0] rxclk_hb_gray;
    always @(posedge rx_usrclk2) begin
        rxclk_div <= rxclk_div + 10'd1;
        if (&rxclk_div) rxclk_hb_gray <= gray4_next(rxclk_hb_gray);
    end
    initial begin rxclk_div = 10'd0; rxclk_hb_gray = 4'd0; end
    (* ASYNC_REG = "TRUE" *) reg [11:0] rxobs_s1, rxobs_s2;
    always @(posedge pipe_clk) begin
        rxobs_s1 <= {rxclk_hb_gray, rx_phalign_state, rx_phalign_done,
                     rx_mmcm_lock, rx_fsm_done, gt_rxresetdone, rxb_ovf};
        rxobs_s2 <= rxobs_s1;
    end
    initial begin rxobs_s1 = 12'd0; rxobs_s2 = 12'd0; end
    // pipe_clk-domain counters of RX re-capture requests
    reg [7:0] rx_resync_req_cnt;
    always @(posedge pipe_clk or negedge pipe_reset_sync_n)
        if (!pipe_reset_sync_n)                           rx_resync_req_cnt <= 8'd0;
        else if (gt_rx_resync && rx_resync_req_cnt != 8'hFF) rx_resync_req_cnt <= rx_resync_req_cnt + 8'd1;
    assign dbg_rx_path = {
        rx_resync_req_cnt,                // [55:48]
        rxb_primes,                       // [47:40]
        rxb_drops,                        // [39:32]
        rxb_inserts,                      // [31:24]
        rxobs_s2[11:8],                   // [23:20] rx_usrclk2 heartbeat (gray)
        rxobs_s2[7:5],                    // [19:17] aligner state
        rxobs_s2[4],                      // [16]    phase alignment done
        rxobs_s2[3],                      // [15]    RX user-clock PLL locked
        rxobs_s2[2],                      // [14]    vendor RX startup FSM done
        rxobs_s2[1],                      // [13]    GT RXRESETDONE
        rxobs_s2[0],                      // [12]    bridge overflow (sticky)
        rxb_unf,                          // [11]    bridge underflow (sticky)
        rxb_running,                      // [10]    bridge input stream running
        rxb_primed,                       // [9]     bridge reader primed
        rxb_word_valid,                   // [8]     bridge word presented
        2'b00,                            // [7:6]   reserved
        rxb_level                         // [5:0]   bridge level seen by reader
    };

    reg rx_data_ready_r;
    always @(posedge pipe_clk or negedge pipe_reset_sync_n) begin
        if (!pipe_reset_sync_n)
            rx_data_ready_r <= 1'b0;
        else
            rx_data_ready_r <= rxb_aligned && rxb_word_valid &&
                               !(|rxb_notintable) && !(|rxb_disperr);
    end
    assign rx_data_ready = rx_data_ready_r;

    // Real sequence epoch for the ctrl: cleared by the GT reset pulse, set only
    // by primitive lock + TX/RX RESETDONE + both user-ready requests.
    reg seq_done;
    always @(posedge pipe_clk or negedge pipe_reset_sync_n) begin
        if (!pipe_reset_sync_n)
            seq_done <= 1'b0;
        else if (gt_rst_active_pipe)
            seq_done <= 1'b0;
        else if (plllock_pipe_q && txdone_pipe_q && rxdone_pipe_q &&
                 gt_txuserrdy_pipe && gt_rxuserrdy_pipe)
            seq_done <= 1'b1;
    end

    // ------------------------------------------------------------------
    // Canonical GTP core + vendor user-clock source (support).
    // ------------------------------------------------------------------
    usb3_gtp_support #(
        .EXAMPLE_SIM_GTRESET_SPEEDUP(SIM_GTRESET_SPEEDUP),
        .EXAMPLE_SIMULATION(SIM_EXAMPLE_SIMULATION),
        .STABLE_CLOCK_PERIOD(STABLE_CLOCK_PERIOD)
    ) u_support (
        .soft_reset_tx_in              (soft_rst_r),
        .soft_reset_rx_in              (soft_rst_rx_r),
        .dont_reset_on_data_error_in   (1'b1),
        .q0_clk1_gtrefclk_pad_n_in     (refclk_n),
        .q0_clk1_gtrefclk_pad_p_in     (refclk_p),
        .q0_clk1_gtrefclk_out          (refclk_fabric),
        .gt0_tx_mmcm_lock_out          (tx_mmcm_lock),
        .gt0_rx_mmcm_lock_out          (rx_mmcm_lock),
        .gt0_tx_fsm_reset_done_out     (tx_fsm_done),
        .gt0_rx_fsm_reset_done_out     (rx_fsm_done),
        .gt0_rxpmaresetdone_out        (gt_rxpmaresetdone),
        .gt0_rxcdrlock_reserved_out    (gt_rxcdrlock_reserved),
        .gt0_drp_reset_helper_done_out (gt_drp_reset_helper_done),
        .gt0_data_valid_in             (rx_data_ready),
        .gt0_txusrclk_out              (),
        .gt0_txusrclk2_out             (pipe_clk),
        .gt0_rxusrclk_out              (),
        .gt0_rxusrclk2_out             (rx_usrclk2),
        .gt0_rxdlysresetdone_out       (),
        .gt0_rxphaligndone_out         (),
        .gt0_rxsyncdone_out            (),
        .gt0_rx_phalign_done_out       (rx_phalign_done),
        .gt0_rx_phalign_state_out      (rx_phalign_state),
        .gt0_drpaddr_in                (drp_master_en ? drp_addr_i : 9'd0),
        .gt0_drpdi_in                  (drp_master_en ? drp_di_i   : 16'd0),
        .gt0_drpen_in                  (drp_master_en ? drp_en_i   : 1'b0),
        .gt0_drpwe_in                  (drp_master_en ? drp_we_i   : 1'b0),
        .gt0_drpdo_out                 (drp_do_o),
        .gt0_drprdy_out                (drp_rdy_o),
        .gt0_loopback_in               (gt_loopback),
        .gt0_rxrate_in                 (3'd0),
        .gt0_rxpd_in                   (gt_rxpd),
        .gt0_txpd_in                   (gt_txpd),
        .gt0_eyescanreset_in           (1'b0),   // eye scan reset is a DRP-sequenced op here
        .gt0_rxuserrdy_in              (gt_rxuserrdy),
        .gt0_eyescantrigger_in         (1'b0),
        .gt0_rxcdrhold_in              (1'b0),
        .gt0_rxprbssel_in              (3'd0),
        .gt0_rxprbscntreset_in         (1'b0),
        .gt0_gtprxn_in                 (gt_rxn),
        .gt0_gtprxp_in                 (gt_rxp),
        .gt0_rxmcommaalignen_in        (comma_en_rx[1]),
        .gt0_rxpcommaalignen_in        (comma_en_rx[1]),
        .gt0_rxlpmhfhold_in            (1'b0),
        .gt0_rxlpmhfovrden_in          (1'b0),
        .gt0_rxlpmlfhold_in            (1'b0),
        .gt0_gtrxreset_in              (gt_gtrxreset),
        .gt0_rxlpmreset_in             (1'b0),
        .gt0_rxpcsreset_in             (1'b0),
        .gt0_rxpmareset_in             (1'b0),
        .gt0_rxpolarity_in             (rxpol_rx[1]),
        .gt0_txpostcursor_in           (gt_txpostcursor),
        .gt0_txprecursor_in            (gt_txprecursor),
        .gt0_gttxreset_in              (gt_gttxreset),
        .gt0_txuserrdy_in              (gt_txuserrdy),
        .gt0_txdata_in                 (gt_txdata),
        .gt0_txelecidle_in             (gt_txelecidle),
        .gt0_txchardispmode_in         (gt_txchardispmode),
        .gt0_txchardispval_in          (gt_txchardispval),
        .gt0_txcharisk_in              (gt_txcharisk),
        .gt0_txdetectrx_in             (gt_txdetectrx),
        .gt0_tx8b10bbypass_in          (gt_tx8b10bbypass),
        .gt0_txdiffctrl_in             (gt_txdiffctrl),
        .gt0_txpolarity_in             (1'b0),
        .gt0_txpcsreset_in             (1'b0),
        .gt0_txpmareset_in             (1'b0),
        .gt0_txprbssel_in              (3'd0),
        .gt0_txprbsforceerr_in         (1'b0),
        .gt0_eyescandataerror_out      (es_data_error_o),
        .gt0_txbufstatus_out           (),
        .gt0_gtptxn_out                (gt_txn),
        .gt0_gtptxp_out                (gt_txp),
        .gt0_rxclkcorcnt_out           (gt_rxclkcorcnt),
        .gt0_rxdata_out                (gt_rxdata),
        .gt0_rxchariscomma_out         (),
        .gt0_rxcharisk_out             (gt_rxcharisk),
        .gt0_rxdisperr_out             (gt_rxdisperr),
        .gt0_rxnotintable_out          (gt_rxnotintable),
        .gt0_rxbyteisaligned_out       (gt_rxbyteisaligned),
        .gt0_rxbyterealign_out         (),
        .gt0_rxcommadet_out            (),
        .gt0_dmonitorout_out           (),
        .gt0_rxprbserr_out             (),
        .gt0_rxratedone_out            (),
        .gt0_rxoutclkfabric_out        (),
        .gt0_rxresetdone_out           (gt_rxresetdone),
        .gt0_txresetdone_out           (gt_txresetdone),
        .gt0_rxbufstatus_out           (gt_rxbufstatus),
        .gt0_phystatus_out             (gt_phystatus),
        .gt0_rxstatus_out              (gt_rxstatus),
        .gt0_rxelecidle_out            (gt_rxelecidle),
        .gt0_pll0outclk_out            (),
        .gt0_pll0outrefclk_out         (),
        .gt0_pll0lock_out              (gt_plllock),
        .gt0_pll0refclklost_out        (gt_pll0refclklost),
        .gt0_pll1outclk_out            (),
        .gt0_pll1outrefclk_out         (),
        .sysclk_in                     (sysclk)
    );

    // ------------------------------------------------------------------
    // PIPE control instance (ctrl reset is gated by reset_n + power-good).
    // ------------------------------------------------------------------
    usb3_gtp_phy_ctrl u_ctrl (
        .pipe_clk              (pipe_clk),
        .reset_n               (pipe_reset_sync_n && pipe_reset_n),
        .pipe_power_down       (pipe_power_down),
        .pipe_tx_elecidle      (pipe_tx_elecidle),
        .pipe_tx_detrx_lpbk    (pipe_tx_detrx_lpbk),
        .pipe_det_req         (pipe_det_req),
        .rx_stream_u0          (pipe_rx_stream_u0),
        .pipe_tx_oneszeros     (pipe_tx_oneszeros),
        .pipe_tx_deemph        (pipe_tx_deemph),
        .pipe_tx_margin        (pipe_tx_margin),
        .pipe_tx_swing         (pipe_tx_swing),
        .pipe_rx_polarity      (pipe_rx_polarity),
        .pipe_rx_termination   (pipe_rx_termination),
        .pipe_rate             (pipe_rate),
        .pipe_elas_buf_mode    (pipe_elas_buf_mode),
        .pipe_tx_data          (pipe_tx_data),
        .pipe_tx_datak         (pipe_tx_datak),
        .pipe_phy_status       (pipe_phy_status),
        .pipe_rx_status        (pipe_rx_status),
        .pipe_rx_elecidle      (pipe_rx_elecidle),
        .pipe_rx_valid         (pipe_rx_valid),
        .pipe_rx_data          (pipe_rx_data),
        .pipe_rx_datak         (pipe_rx_datak),
        .gt_txpd               (gt_txpd),
        .gt_rxpd               (gt_rxpd),
        .gt_txelecidle         (gt_txelecidle_c),
        .gt_txdetectrx         (gt_txdetectrx),
        .gt_loopback           (gt_loopback),
        .gt_txpolarity         (),
        .gt_rxpolarity         (gt_rxpolarity),
        .gt_txdata             (gt_txdata),
        .gt_txcharisk          (gt_txcharisk),
        .gt_tx8b10bbypass      (gt_tx8b10bbypass),
        .gt_txchardispmode     (gt_txchardispmode),
        .gt_txchardispval      (gt_txchardispval),
        .gt_txprecursor        (gt_txprecursor),
        .gt_txpostcursor       (gt_txpostcursor),
        .gt_txdiffctrl         (gt_txdiffctrl),
        .gt_plllock            (gt_plllock),
        .gt_txresetdone        (gt_txresetdone),
        .gt_rxresetdone        (rxdone_pipe_q),
        .gt_txuserrdy          (gt_txuserrdy_pipe),
        .gt_rxuserrdy          (gt_rxuserrdy_pipe),
        .gt_phystatus          (gt_phystatus_p),
        .gt_rxstatus           (gt_rxstatus_p),
        .gt_rxelecidle         (gt_rxelecidle),
        .gt_rxclkcorcnt        (rxb_clkcorcnt),
        .gt_rxbyteisaligned    (rxb_aligned),
        .gt_rxnotintable       (rxb_notintable),
        .gt_rxdisperr          (rxb_disperr),
        .gt_rxbufstatus        (3'b000),     // GT RX buffer bypassed; bridge flags are diagnostics only
        .gt_rxdata             (rxb_data),
        .gt_rxcharisk          (rxb_charisk),
        .gt_rxword_valid       (rxb_word_valid),
        .gt_tx_pd_change       (gt_tx_pd_change),
        .gt_rx_pd_change       (gt_rx_pd_change),
        .gt_tx_seq_done        (seq_done),
        .gt_rx_seq_done        (seq_done),
        .dbg_state             (ctrl_dbg_state),
        .gt_rx_resync          (gt_rx_resync),
        .gt_comma_align_en     (gt_comma_align_en),
        .dbg_flags             (ctrl_dbg_flags),
        .dbg_resync_ctx        ()
    );

    // ------------------------------------------------------------------
    // Status outputs.
    // ------------------------------------------------------------------
    // USB clock valid = PLL locked AND reference clock present AND the TX
    // user-clock MMCM locked (pipe_clk source). The RX user-clock PLL follows
    // the recovered clock and is re-locked by every RX re-capture; it is a
    // receive-path state, not a pipe_clk validity condition.
    assign pll_locked      = gt_plllock;
    assign clock_locked    = gt_plllock && !gt_pll0refclklost && tx_mmcm_lock;
    assign gt_reset_done   = gt_txresetdone && gt_rxresetdone;
    assign pipe_pwrpresent = local_power_good;
    assign dbg_gt_ready    = gt_ready;
    assign dbg_gt_rxcdrlock_reserved = gt_rxcdrlock_reserved;
    assign dbg_gt_rxpmaresetdone = gt_rxpmaresetdone;
    assign dbg_gt_drp_reset_helper_done = gt_drp_reset_helper_done;
    assign dbg_rx_fsm_done = rx_fsm_done;
    assign dbg_tx_fsm_done = tx_fsm_done;
    assign dbg_gt_rxpolarity = gt_rxpolarity;

    assign dbg_gt_plllock        = gt_plllock;
    assign dbg_gt_pll0refclklost = gt_pll0refclklost;
    assign dbg_tx_mmcm_lock      = tx_mmcm_lock;
    assign dbg_rx_mmcm_lock      = rx_mmcm_lock;
    assign dbg_gt_txresetdone    = gt_txresetdone;
    assign dbg_gt_rxresetdone    = gt_rxresetdone;
    assign dbg_gt_txuserrdy      = gt_txuserrdy;
    assign dbg_gt_rxuserrdy      = gt_rxuserrdy;
    assign dbg_gt_phystatus      = gt_phystatus_p;
    assign dbg_gt_rxstatus       = gt_rxstatus_p;
    assign dbg_gt_rxelecidle     = gt_rxelecidle;
    // RX word observations are presented in pipe_clk (after the RX elastic
    // buffer) so every pipe-domain observer samples a single clock domain.
    // RXBUFSTATUS reuses the PIPE codes for the bridge's sticky flags:
    // 110 overflow seen, 101 underflow seen (diagnostic only).
    assign dbg_gt_rxclkcorcnt    = rxb_clkcorcnt;
    assign dbg_gt_rxbyteisaligned= rxb_aligned;
    assign dbg_gt_rxnotintable   = rxb_notintable;
    assign dbg_gt_rxdisperr      = rxb_disperr;
    assign dbg_gt_rxbufstatus    = rxb_ovf_p[1] ? 3'b110 : rxb_unf ? 3'b101 : 3'b000;
    assign dbg_gt_rxdata         = rxb_data;
    assign dbg_gt_rxcharisk      = rxb_charisk;
    // Read-only 64-bit diagnostic snapshot: W0 PHY/boot, W1 PIPE/ctrl and
    // slow gray heartbeats. Bits 36..43 and 56..63 are filled by usb3_device.
    assign dbg_status[0]  = gt_plllock;
    assign dbg_status[1]  = tx_mmcm_lock;       // shared MMCM lock observation
    assign dbg_status[2]  = rx_mmcm_lock;       // same physical MMCM, named output
    assign dbg_status[3]  = gt_txresetdone;
    assign dbg_status[4]  = gt_rxresetdone;
    assign dbg_status[5]  = gt_txuserrdy;       // wrapper request, not primitive raw
    assign dbg_status[6]  = gt_rxuserrdy;       // wrapper request, not primitive raw
    assign dbg_status[7]  = gt_phystatus_p;
    assign dbg_status[8]  = gt_rxelecidle;
    assign dbg_status[9]  = gt_pll0refclklost;
    assign dbg_status[10] = gt_reset_done;
    assign dbg_status[11] = rx_data_ready;
    assign dbg_status[12] = pipe_reset_sync_n;
    assign dbg_status[13] = sys_reset_n;
    assign dbg_status[14] = gt_gttxreset_r;
    assign dbg_status[15] = gt_gtrxreset_r;
    assign dbg_status[16] = seq_done;
    assign dbg_status[17] = gt_txelecidle_c;
    assign dbg_status[20:18] = rst_st;
    assign dbg_status[21] = pipe_pwrpresent;
    assign dbg_status[22] = pipe_tx_elecidle;
    assign dbg_status[23] = pipe_tx_detrx_lpbk;
    assign dbg_status[25:24] = pipe_power_down;
    assign dbg_status[28:26] = ctrl_dbg_state;
    assign dbg_status[29] = ctrl_dbg_flags[4];  // pd_applied
    assign dbg_status[30] = ctrl_dbg_flags[3];  // pd_ack_pending
    assign dbg_status[31] = ctrl_dbg_flags[2];  // seq_wait_low
    assign dbg_status[32] = ctrl_dbg_flags[1];  // detect_fire
    assign dbg_status[33] = ctrl_dbg_flags[0];  // detect_done
    assign dbg_status[34] = pipe_phy_status;
    assign dbg_status[35] = 1'b0;               // reserved: no DRP observation
    assign dbg_status[47:44] = sys_hb_gray;
    assign dbg_status[51:48] = ref_hb_gray;
    assign dbg_status[55:52] = pipe_hb_gray;
    assign dbg_status[43:36] = 8'h00;           // reserved W1
    assign dbg_status[63:56] = 8'h00;           // filled by usb3_device

endmodule

`default_nettype wire
