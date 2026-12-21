// USB3 GTP PHY control pipeline (production, unit-testable without a GTP).
//
// Rev4 fixes from the control-only TB failures:
//  - TX electrical idle is the safe default (1) whenever the GT is not ready or
//    no data/LFPS/loopback is active; only the actual transmit cases drive 0.
//  - RxPolarity maps to GTP RXPOLARITY (new gt_rxpolarity output); TXPOLARITY is
//    fixed 0 (no TX polarity inversion).
//  - Power/reset handshake uses a fresh epoch: request pulse, wait for the
//    wrapper sequencer to assert busy (seq_done low) and then done (high); a
//    stale high seq_done is never accepted. PD is applied with the request.
//  - TXDETECTRX is gated by the GT P1 PD already applied and the sequencer done.
//  - Leaving detect returns the GT PD to the logical target (00) via the same
//    target-vs-applied comparison in IDLE.
//  - A pending logical power ack is held while the GT is unready and sent only
//    after the real ready/sequence done.
//  - Boot PHYSTATUS is gated by the complete GT readiness (PLL lock + TX and
//    RX reset done + TX/RX user ready). RXRESETDONE is the GT reset-sequence
//    done, not CDR/data training; RX data readiness is reported separately
//    through rx_valid/rx_status. No timer and no fake boot ack.
//
// Sources: PIPE Table 4-3/4-4 (IPUG1187), Table 4-2 RxStatus codes, UG482
// RXCLKCORCNT (11 add, 01/10 skip), TXDETECTRX in GT P1, TXCHARDISPMODE/VAL
// byte extension. The raw-bit anomaly remains an open item; no hardware claim.

`timescale 1ns / 1ps

`default_nettype none

module usb3_gtp_phy_ctrl #(
    // GTY on the KU3P never reports RXSTATUS=011 for a receiver detect: the
    // reference project proved it with a controller-less minimal design
    // (ku3p_aliyun 4_测试记录/上板验证记录.md §75: every UG578 precondition met,
    // PHYSTATUS pulses, RXSTATUS never 011). Its working build answers 011 in
    // the PHY layer whenever a detect is requested (§90: LTSSM left Rx.Detect),
    // because the far end is an active USB3 host whose receiver termination is
    // physically present. With this parameter set, a completed detect attempt
    // reports 011 instead of the GT's readout (which is never 011). Leave it 0
    // for the 7-series GTP, whose RXSTATUS does report 011.
    parameter RX_DETECT_ASSUME_PRESENT = 1'b0
) (
    input  wire        pipe_clk,
    input  wire        reset_n,              // asynchronous, active-low

    // PIPE controller side
    input  wire [1:0]  pipe_power_down,
    input  wire        pipe_tx_elecidle,
    input  wire        pipe_tx_detrx_lpbk,
    // Dedicated receiver-detect request from the pipe FSM (phy_tx_detrx_lpbk_local
    // in usb3_g1_pipe), NOT the OR with the LTSSM's own TxDetectRx/Loopback.
    // The LTSSM asserts TxDetectRx while sending LFPS in P2 (LFPS_SEND_1/_3),
    // and feeding that into detect_req made the PHY run a detection the FSM
    // never asked for and whose result nobody read -- the FSM was back in IDLE
    // by the time PHYSTATUS arrived, so partner_detected stayed 0 and the link
    // never left Rx.Detect. Measured 2026-12-04: at_pulse_state=IDLE in 200/200
    // samples. The 7-series (A7) build never hit this because its LTSSM sends
    // LFPS from P0, where pd_p2 is false.
    input  wire        pipe_det_req,
    // The link is in U0. The per-word qualifications on pipe_rx_valid then stop
    // removing words (see that assign). Left open it reads 0: the 7-series build
    // keeps the behaviour it was qualified with.
    input  wire        rx_stream_u0 = 1'b0,
    // Suppress comma alignment (RXMCOMMAALIGNEN/RXPCOMMAALIGNEN) during
    // scrambled phases (Polling.Idle, U0, Recovery.Idle) so random scrambled
    // K28.5 matches cannot trigger false byte slips. Left open it reads 0.
    input  wire        rx_comma_align_dis = 1'b0,
    input  wire        pipe_tx_oneszeros,
    input  wire [1:0]  pipe_tx_deemph,
    input  wire [2:0]  pipe_tx_margin,
    input  wire        pipe_tx_swing,
    input  wire        pipe_rx_polarity,
    input  wire        pipe_rx_termination,
    input  wire        pipe_rate,            // 1 = 5.0 Gb/s in this controller
    input  wire        pipe_elas_buf_mode,
    input  wire [31:0] pipe_tx_data,
    input  wire [3:0]  pipe_tx_datak,
    output reg         pipe_phy_status,
    output reg  [2:0]  pipe_rx_status,
    output wire        pipe_rx_elecidle,
    output wire        pipe_rx_valid,
    output wire [31:0] pipe_rx_data,
    output wire [3:0]  pipe_rx_datak,

    // GTPE2_CHANNEL control outputs
    output reg  [1:0]  gt_txpd,
    output reg  [1:0]  gt_rxpd,
    output wire        gt_txelecidle,
    output wire        gt_txdetectrx,
    output wire [2:0]  gt_loopback,
    output wire        gt_txpolarity,        // fixed 0 in this design
    output wire        gt_rxpolarity,        // PIPE RxPolarity -> GTP RXPOLARITY
    output wire [31:0] gt_txdata,
    output wire [3:0]  gt_txcharisk,
    output wire [3:0]  gt_tx8b10bbypass,
    output wire [3:0]  gt_txchardispmode,
    output wire [3:0]  gt_txchardispval,
    output wire [4:0]  gt_txprecursor,
    output wire [4:0]  gt_txpostcursor,
    output wire [3:0]  gt_txdiffctrl,

    // REAL GT status inputs (no mocks inside this module)
    input  wire        gt_plllock,
    input  wire        gt_txresetdone,
    input  wire        gt_rxresetdone,
    input  wire        gt_txuserrdy,
    input  wire        gt_rxuserrdy,
    input  wire        gt_phystatus,
    input  wire [2:0]  gt_rxstatus,
    input  wire        gt_rxelecidle,
    input  wire [1:0]  gt_rxclkcorcnt,
    input  wire        gt_rxbyteisaligned,
    input  wire [3:0]  gt_rxnotintable,
    input  wire [3:0]  gt_rxdisperr,
    input  wire [2:0]  gt_rxbufstatus,
    input  wire [31:0] gt_rxdata,
    input  wire [3:0]  gt_rxcharisk,
    // A receive word is present this pipe_clk cycle (RX elastic buffer output
    // valid). gt_rxdata/charisk/notintable/disperr/byteisaligned/clkcorcnt are
    // the pipe_clk-domain words from that buffer; gt_rxelecidle stays the raw
    // asynchronous GT level used for the LFPS envelope.
    input  wire        gt_rxword_valid,

    // Wrapper reset-sequencer handshake
    output reg         gt_tx_pd_change,
    output reg         gt_rx_pd_change,
    input  wire        gt_tx_seq_done,
    input  wire        gt_rx_seq_done,

    // One-cycle request to re-run the GT RX reset sequence (GTRXRESET, CDR
    // re-capture). Issued when 8b10b data transmission starts after electrical
    // idle/LFPS, i.e. when the LTSSM begins relying on the receiver (Polling
    // .RxEQ TSEQ, Recovery after U1/U2/LFPS). Same point as the board-proven
    // xillyUSB front end's rx_resync: the CDR may have tracked LFPS/noise.
    output reg         gt_rx_resync,

    // Comma alignment enable (RXMCOMMAALIGNEN/RXPCOMMAALIGNEN): high only
    // while the controller is in 8b10b data mode, so LFPS bursts and line
    // noise in idle/P1/P2 can never move the byte boundary (xillyUSB
    // rx_align_enable is likewise owned by the link state machine).
    output reg         gt_comma_align_en,

    // Read-only diagnostic state/flags (no control path)
    output wire [2:0]  dbg_state,
    output wire [4:0]  dbg_flags,
    // PIPE-side context at the instant gt_rx_resync fires, so a board trace can
    // say WHY a re-capture was requested instead of only that it happened:
    //   [0] lfps_on  [1] data_on  [2] tx_elecidle  [3] tx_detrx_lpbk
    output wire [3:0]  dbg_resync_ctx
);

    // ------------------------------------------------------------------
    // PIPE Table 4-4 decode.
    // ------------------------------------------------------------------
    wire pd_p0 = (pipe_power_down == 2'b00);
    wire pd_p1 = (pipe_power_down == 2'b01);
    wire pd_p2 = (pipe_power_down == 2'b10);
    wire pd_p3 = (pipe_power_down == 2'b11);

    wire lfps     = (pd_p0 &&  pipe_tx_detrx_lpbk &&  pipe_tx_elecidle) ||
                    (pd_p1 && !pipe_tx_elecidle) ||
                    (pd_p2 && !pipe_tx_elecidle) ||
                    (pd_p3 && !pipe_tx_elecidle);
    wire detect_req = (pd_p2 && pipe_det_req && pipe_tx_elecidle) ||
                      (pd_p3 && pipe_tx_elecidle);
    wire loopback = (pd_p0 && pipe_tx_detrx_lpbk && !pipe_tx_elecidle);
    wire data_on  = (pd_p0 && !pipe_tx_detrx_lpbk && !pipe_tx_elecidle);
    wire tx_idle  = !lfps && !data_on && !loopback;

    // ------------------------------------------------------------------
    // Real GT readiness. TX boot (PLL + TX reset done + TX user ready) is the
    // PHY boot condition; RX readiness is reported separately, never gating
    // LTSSM release (remote-less RX cannot deadlock the boot).
    // ------------------------------------------------------------------
    // Boot completion requires the complete GT readiness (PLL lock, TX and RX
    // reset done, TX/RX user ready). RXRESETDONE is the GT reset-sequence done,
    // not the CDR/data-training result; if the real GT ever shows otherwise it
    // must be resolved by board evidence, not by a fake boot ack. RX readiness
    // for the data path is reported independently through rx_valid/rx_status.
    wire boot_ready = gt_plllock && gt_txresetdone && gt_rxresetdone &&
                      gt_txuserrdy && gt_rxuserrdy;
    wire gt_ready   = boot_ready;
    // TX only depends on the TX side; an RX-only re-capture (gt_rx_resync)
    // drops RXRESETDONE/RXUSERRDY and must not blank TSEQ/TS transmission.
    wire tx_ready   = gt_plllock && gt_txresetdone && gt_txuserrdy;

    // ------------------------------------------------------------------
    // Desired GT PD level.
    //  detect -> GT P1 (10), receiver detect alive (UG482 Table 2-23).
    //  P3     -> GT power-down (11); clocks-on wrapper boundary documented.
    //  others -> GT P0 (00); TX active for LFPS without per-burst resets.
    // ------------------------------------------------------------------
    reg  [1:0] pd_target;
    always @(*) begin
        if (detect_req)
            pd_target = 2'b10;
        else if (pd_p3)
            pd_target = 2'b11;
        else
            pd_target = 2'b00;
    end

    // ------------------------------------------------------------------
    // Power/reset sequencer FSM with a fresh-epoch handshake.
    // ------------------------------------------------------------------
    localparam [2:0] ST_BOOT    = 3'd0,
                     ST_IDLE    = 3'd1,
                     ST_PD_REQ  = 3'd2;

    reg [2:0]  state;
    reg [1:0]  last_pd;
    reg        pd_ack_pending;
    reg        pd_applied;
    reg        seq_wait_low;
    reg        detect_done;
    reg        detect_fire;
    reg        detect_armed;   // one cycle after detect_fire, see ST_IDLE

    always @(posedge pipe_clk or negedge reset_n) begin
        if (!reset_n) begin
            state           <= ST_BOOT;
            pipe_phy_status <= 1'b0;
            pipe_rx_status  <= 3'b000;
            gt_txpd         <= 2'b00;
            gt_rxpd         <= 2'b00;
            gt_tx_pd_change <= 1'b0;
            gt_rx_pd_change <= 1'b0;
            last_pd         <= 2'b00;
            pd_ack_pending  <= 1'b0;
            pd_applied      <= 1'b0;
            seq_wait_low    <= 1'b0;
            detect_done     <= 1'b0;
            detect_fire     <= 1'b0;
            detect_armed    <= 1'b0;
        end else begin
            pipe_phy_status <= 1'b0;
            // Armed one cycle after TXDETECTRX reaches the GT (gt_txdetectrx is
            // combinational off detect_fire), so the first PHYSTATUS the GT
            // produces for the detect itself is the first one that can be taken.
            detect_armed    <= detect_fire;
            gt_tx_pd_change <= 1'b0;
            gt_rx_pd_change <= 1'b0;

            case (state)
            ST_BOOT: begin
                last_pd <= pipe_power_down;
                if (boot_ready) begin
                    pipe_phy_status <= (pipe_power_down != 2'b11);
                    pd_applied      <= (gt_txpd == pd_target);
                    state           <= ST_IDLE;
                end
            end

            ST_IDLE: begin
                // Latch a logical power change; the ack is held until real ready.
                if (pipe_power_down != last_pd) begin
                    last_pd        <= pipe_power_down;
                    pd_ack_pending <= 1'b1;
                end

                if (pd_target != gt_txpd) begin
                    // Apply the new PD and request a new sequencer epoch.
                    gt_txpd         <= pd_target;
                    gt_rxpd         <= pd_target;
                    gt_tx_pd_change <= 1'b1;
                    gt_rx_pd_change <= 1'b1;
                    pd_applied      <= 1'b0;
                    seq_wait_low    <= 1'b1;
                    detect_fire     <= 1'b0;
                    state           <= ST_PD_REQ;
                end else begin
                    pd_applied <= 1'b1;

                    // Detect may fire only after the GT P1 PD is applied and the
                    // sequencer epoch is complete.
                    if (detect_req && !detect_done && (gt_txpd == 2'b10) && pd_applied)
                        detect_fire <= 1'b1;

                    // UG578 Table 3-37: the receiver-detect result is only valid on
                    // the PHYSTATUS cycle that follows TXDETECTRX, and the GT also
                    // pulses PHYSTATUS when it enters P2. If detect_fire is raised
                    // while that power-state pulse is still crossing into pipe_clk,
                    // the two are indistinguishable and the wrong RXSTATUS is latched
                    // (measured 2026-12-04: 100 = 8B/10B decode error instead of
                    // 011 = present, 200/200 samples). Arm one cycle after
                    // TXDETECTRX actually reaches the GT so the power-state pulse
                    // cannot be mistaken for the detect result.
                    if (detect_fire && detect_armed && gt_phystatus) begin
                        pipe_phy_status <= 1'b1;
                        // UG482 RXSTATUS: during receiver detection only 000
                        // (absent) and 011 (present) are valid results. On GTY
                        // (RX_DETECT_ASSUME_PRESENT) the GT never returns 011,
                        // so the PHY answers 011 for a completed attempt: the
                        // partner is an active host whose termination exists,
                        // and the Polling LFPS handshake below is what actually
                        // confirms a live partner. Otherwise pass the GT code
                        // through (GATE_STATUS) and end this detect attempt.
                        pipe_rx_status  <= RX_DETECT_ASSUME_PRESENT ? 3'b011
                                                                     : gt_rxstatus;
                        detect_fire     <= 1'b0;
                        detect_done     <= 1'b1;   // one attempt per request
                    end
                    if (!detect_req)
                        detect_done <= 1'b0;

                    // Logical power ack: only with real GT ready, never for P3.
                    if (pd_ack_pending) begin
                        if ((pipe_power_down == 2'b11) || gt_ready) begin
                            if (pipe_power_down != 2'b11)
                                pipe_phy_status <= 1'b1;
                            pd_ack_pending <= 1'b0;
                        end
                    end
                end
            end

            ST_PD_REQ: begin
                if (seq_wait_low) begin
                    // Wait for the sequencer to start (both done signals low);
                    // a stale high is never treated as completion.
                    if (!gt_tx_seq_done && !gt_rx_seq_done)
                        seq_wait_low <= 1'b0;
                end else if (gt_tx_seq_done && gt_rx_seq_done) begin
                    pd_applied <= 1'b1;
                    state      <= ST_IDLE;
                    if (pd_ack_pending && pipe_power_down != 2'b11) begin
                        pipe_phy_status <= 1'b1;
                        pd_ack_pending  <= 1'b0;
                    end else if (pipe_power_down == 2'b11) begin
                        pd_ack_pending <= 1'b0;   // P3: no PhyStatus pulse
                    end
                end
            end

            default: state <= ST_IDLE;
            endcase

            // RX status errors/SKP (IPUG1187 Table 4-2), except the detect cycle.
            if (!(detect_fire && gt_phystatus)) begin
                if (|gt_rxnotintable)
                    pipe_rx_status <= 3'b100;
                else if (gt_rxbufstatus == 3'b110)
                    pipe_rx_status <= 3'b101;
                else if (gt_rxbufstatus == 3'b101)
                    pipe_rx_status <= 3'b110;
                else if (|gt_rxdisperr)
                    pipe_rx_status <= 3'b111;
                else if (gt_rxclkcorcnt == 2'b11)
                    pipe_rx_status <= 3'b001;
                else if (gt_rxclkcorcnt == 2'b01 || gt_rxclkcorcnt == 2'b10)
                    pipe_rx_status <= 3'b010;
                else
                    pipe_rx_status <= 3'b000;
            end

            // Receiver-detect override (GTY, RX_DETECT_ASSUME_PRESENT): report
            // 011 for the WHOLE detect request, not just on the PHYSTATUS cycle.
            // The link layer samples RXSTATUS on the single PHYSTATUS cycle, so
            // a code that only appears on that cycle is read late or missed --
            // the reference project hit exactly that (ku3p_aliyun §90 note:
            // "Withholding it and reporting late makes that one sample read a
            // non-011 code, and the detection fails outright"). Holding 011 from
            // the start of the request makes the sampled value always 011.
            // detect_req is the level for the whole attempt; outside it the
            // normal 8b/10b translation above is untouched.
            if (RX_DETECT_ASSUME_PRESENT && detect_req)
                pipe_rx_status <= 3'b011;
        end
    end

    // ------------------------------------------------------------------
    // TX control. Electrical idle is the safe default when the GT is not ready
    // or nothing is being transmitted; data/LFPS/loopback drive 0 only when the
    // GT is ready. Detect keeps TXELECIDLE per the PIPE TxElecIdle value.
    // ------------------------------------------------------------------
    reg [1:0] lfps_tog;
    always @(posedge pipe_clk or negedge reset_n) begin
        if (!reset_n)
            lfps_tog <= 2'b00;
        else
            lfps_tog <= lfps_tog + 2'b01;
    end

    wire lfps_on    = lfps && tx_ready;
    wire data_valid = data_on && tx_ready;
    wire loop_valid = loopback && tx_ready;

    assign gt_txelecidle = (!tx_ready) ? 1'b1 :
                           (lfps_on || data_valid || loop_valid) ? 1'b0 : 1'b1;

    // RX re-capture request, ONCE per training session, on the first rising
    // edge of 8b10b data transmission after an LFPS phase. The CDR may have
    // tracked LFPS/noise, so the first data burst re-captures it. Firing on
    // EVERY data_valid rising edge is a defect: training has several transmit
    // phases (TSEQ, TS1, TS2, data), each a rising edge, and each re-capture
    // resets the RX datapath in the middle of the partner's training sequence.
    // Measured on the KU3P (2026-12-06): rx_resync_req_cnt saturated at 255 and
    // the link bounced Polling.LFPS <-> SS.Inactive forever, while the passing
    // simulation fired it 0 times. The reference design (usb3_pipe) resets RX
    // only on exit_to_rx_detect (per re-train), never per data edge.
    //
    // Re-arm on the rising edge of lfps_on (start of an LFPS burst in P2) or
    // loss of boot_ready. While the PHY stays in P2 during Polling.LFPS,
    // data_valid remains low so no re-capture fires; once the LTSSM enters P0
    // for Polling.RxEQ, the first rising edge of data_valid triggers one
    // re-capture and sets resync_done until the next LFPS phase.
    reg data_valid_d;
    reg resync_done;   // already re-captured since the last LFPS phase / reset
    reg lfps_on_d;
    reg [3:0] resync_ctx_q;
    always @(posedge pipe_clk or negedge reset_n) begin
        if (!reset_n) begin
            data_valid_d <= 1'b0;
            gt_rx_resync <= 1'b0;
            resync_done  <= 1'b0;
            lfps_on_d    <= 1'b0;
            resync_ctx_q <= 4'd0;
        end else begin
            data_valid_d <= data_valid;
            lfps_on_d    <= lfps_on;
            // Re-arm on entry into an LFPS burst (edge) or loss of boot_ready.
            if ((lfps_on && !lfps_on_d) || !boot_ready)
                resync_done <= 1'b0;
            else if (data_valid && !data_valid_d && boot_ready && !resync_done) begin
                gt_rx_resync <= 1'b1;
                resync_done  <= 1'b1;
                // Latch live PIPE context on the same edge as gt_rx_resync so
                // downstream kind-12 event capture sees the triggering cycle.
                resync_ctx_q <= {pipe_tx_detrx_lpbk, pipe_tx_elecidle, data_on, lfps_on};
            end else
                gt_rx_resync <= 1'b0;
        end
    end
    always @(posedge pipe_clk or negedge reset_n) begin
        if (!reset_n)
            gt_comma_align_en <= 1'b0;
        else
            gt_comma_align_en <= (data_valid || loop_valid) && !rx_stream_u0 && !rx_comma_align_dis;
    end
    assign gt_txdetectrx = detect_fire && pd_applied && (gt_txpd == 2'b10);
    assign gt_loopback   = loop_valid ? 3'b001 : 3'b000;
    assign gt_txpolarity = 1'b0;
    assign gt_rxpolarity = pipe_rx_polarity;
    assign dbg_state = state;
    assign dbg_flags = {pd_applied, pd_ack_pending, seq_wait_low, detect_fire, detect_done};
    assign dbg_resync_ctx = resync_ctx_q;

    assign gt_txdata         = lfps_on ? {32{lfps_tog[1]}} :
                               pipe_tx_oneszeros ? 32'hFFFF_FFFF :
                               data_valid ? pipe_tx_data : 32'h0000_0000;
    assign gt_txcharisk      = (lfps_on || pipe_tx_oneszeros) ? 4'h0 :
                               data_valid ? pipe_tx_datak : 4'h0;
    assign gt_tx8b10bbypass  = lfps_on ? 4'hF : 4'h0;
    assign gt_txchardispmode = lfps_on ? {4{lfps_tog[1]}} : 4'h0;
    assign gt_txchardispval  = lfps_on ? {4{lfps_tog[1]}} : 4'h0;

    // Reference driver values (in-tree frontend): TXDIFFCTRL=4'hC,
    // TXPRECURSOR/TXPOSTCURSOR=0 with direct drive. PIPE de-emphasis/margin/
    // swing scaling remains a board-validation item (documented).
    assign gt_txprecursor  = 5'd0;
    assign gt_txpostcursor = 5'd0;
    assign gt_txdiffctrl   = 4'hC;

    // ------------------------------------------------------------------
    // RX side: GT data pass-through; two-flop synchronizer only.  The GTP
    // raw-OOB detector already provides the activity envelope; the former
    // 14-cycle tail hold widened every burst by ~112 ns (for example 1.4 us
    // host -> ~1.55 us pipe) and was not justified by the raw trace.  Keep
    // only the RXUSRCLK2 synchronizer so the controller sees the receiver
    // envelope without an arbitrary extra filter; any glitch filter must be
    // added only if a real raw trace shows holes.
    // ------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg rx_elec_d, rx_elec_d2;
    always @(posedge pipe_clk or negedge reset_n) begin
        if (!reset_n) begin
            rx_elec_d  <= 1'b1;
            rx_elec_d2 <= 1'b1;
        end else begin
            rx_elec_d  <= gt_rxelecidle;
            rx_elec_d2 <= rx_elec_d;
        end
    end

    wire envelope_elec;
    wire use_p2_envelope = (pipe_power_down == 2'b10) && !pipe_tx_detrx_lpbk;
    assign pipe_rx_elecidle = use_p2_envelope ? envelope_elec : rx_elec_d2;

    usb3_lfps_envelope u_lfps_envelope (
        .clk             (pipe_clk),
        .reset_n         (reset_n),
        .raw_rxelecidle  (gt_rxelecidle),
        .pipe_rxelecidle (envelope_elec)
    );

    // In U0, pass words through so the descrambler LFSR stays in lockstep.
    // USB 3.2 §6.3.1.4 / §7.3.11: substitute K28.4 (8'h9C, K=1) for any byte
    // with an 8b/10b decode error (gt_rxnotintable) so the Link Layer discards
    // an affected DPP immediately (illegal K-symbol) without resetting the
    // descrambler LFSR (not COM) or shifting LFSR phase (not SKP).
    // For disparity-only errors (!notintable && disperr), mask K=0 except on
    // intact K28.1 SKP (0x3C) so a propagated disparity error into a real SKP
    // OS does not turn SKP into a data byte and shift descrambler LFSR phase.
    wire [3:0] u0_skp_disp_keep = {
        gt_rxcharisk[3] && !gt_rxnotintable[3] && (gt_rxdata[31:24] == 8'h3C),
        gt_rxcharisk[2] && !gt_rxnotintable[2] && (gt_rxdata[23:16] == 8'h3C),
        gt_rxcharisk[1] && !gt_rxnotintable[1] && (gt_rxdata[15:8]  == 8'h3C),
        gt_rxcharisk[0] && !gt_rxnotintable[0] && (gt_rxdata[7:0]   == 8'h3C)
    };
    wire [31:0] u0_rx_data = {
        gt_rxnotintable[3] ? 8'h9C : gt_rxdata[31:24],
        gt_rxnotintable[2] ? 8'h9C : gt_rxdata[23:16],
        gt_rxnotintable[1] ? 8'h9C : gt_rxdata[15:8],
        gt_rxnotintable[0] ? 8'h9C : gt_rxdata[7:0]
    };
    wire [3:0] u0_rx_datak = gt_rxnotintable |
                             ((gt_rxcharisk & ~gt_rxdisperr) | u0_skp_disp_keep);
    assign pipe_rx_data  = rx_stream_u0 ? u0_rx_data  : gt_rxdata;
    assign pipe_rx_datak = rx_stream_u0 ? u0_rx_datak : gt_rxcharisk;
    // Data valid requires the ctrl reset released and the real GT ready
    // (PLL lock, TX/RX reset done, both user-ready) before alignment/error
    // qualification; reset or any lost ready forces valid=0.
    //
    // In U0 the last two qualifications must not remove a word. The
    // controller's descrambler advances its LFSR once per received word and
    // resynchronises only on a comma (K28.5), which a U0 stream never carries
    // outside the training it follows: one word withheld here (an
    // RXBYTEISALIGNED dip with no boundary change, a not-in-table or disparity
    // error on one symbol) turns every later header into LBAD until the link
    // has gone through Recovery. The word itself is worth more than the flag:
    // inside a header its CRC fails and the host retries, inside a DPP its CRC
    // fails and the device asks for the retry, outside a packet nothing
    // notices. Withholding it costs the link. Measured 2026-12-05 on
    // tb_ku3p_link (KU3P): a two-cycle RXBYTEISALIGNED dip every 16 us of data
    // lost two words at the first dip, the next header was LBAD and so was
    // every one after it. The reference design that enumerates on the same
    // board passes RxValid straight from the transceiver in every state
    // (gt_rxvalid). Here the qualification stays where it was written for,
    // the LFPS and training states, and is dropped only in U0.
    assign pipe_rx_valid = reset_n && gt_ready && gt_rxword_valid &&
                           (gt_rxbyteisaligned || rx_stream_u0 || rx_comma_align_dis) &&
                           ((!(|gt_rxnotintable) && !(|gt_rxdisperr)) || rx_stream_u0 || rx_comma_align_dis);

    // Fixed in this USB 3.0 Gen1 design: rate=1 means 5.0 Gb/s (controller
    // convention), elastic-buffer mode and RX termination are constants; the
    // GTP has no corresponding control ports in this configuration.
    wire unused_pipe = pipe_rate | pipe_elas_buf_mode | pipe_rx_termination;

endmodule

`default_nettype wire
