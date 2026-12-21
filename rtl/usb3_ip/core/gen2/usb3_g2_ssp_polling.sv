// SuperSpeedPlus Polling substates (USB 3.2 7.5.4.3-7.5.4.6) on the
// Configuration Lane. Rewritten from usb3_pipe (enjoy-digital, BSD-2)
// SSPPolling.
//
// start (level, LTSSM in Polling.LFPS) runs: Polling.LFPS (SCD1; 2 more SCD1
// sent after a SCD1/SCD2 is received) -> Polling.LFPSPlus (SCD2; 2 more SCD2
// after a SCD2 is received, then end of SCD) -> Polling.PortMatch (PHY
// Capability LBPMs; the common capability is the AND of both ports; 4 matched
// LBPMs sent after 2 consecutive matched received) -> Polling.PortConfig (PHY
// Ready LBPMs; 4 sent after 2 consecutive identical received, bit 7 clear) ->
// done (level until start drops). x2/gen2 report the negotiated mode
// (Table 7-14). On done with gen2 the PHY switches to 10 Gb/s before
// Polling.RxEQ.
//
// 16 Polling.LFPS bursts without SCD after 4 SCD1 sent: ss_fallback (Gen 1
// partner, 7.5.4.3.1). tPollingLBPMLFPSTimeout (12 ms) in PortMatch /
// PortConfig: fail.
// Not implemented (as in the reference): tPollingSCDLFPSTimeout, re-timer
// presence/RT Config, PortMatch re-entry after a training failure (Table 7-15).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_ssp_polling #(
    parameter longint CLK_HZ      = 125000000,
    parameter int     TIMER_SCALE = 1
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire        ds_port,
    input  wire        x2_capable,
    input  wire        gen2_capable,
    input  wire        idle,          // RX electrical idle (asynchronous)
    output logic       tx_lfps,       // LFPS burst request (else electrical idle)
    output logic       tx_active,     // SSP LFPS owns the transmitter
    output logic       done,
    output logic       x2,
    output logic       gen2,
    output logic       ss_fallback,
    output logic       fail,
    output logic [3:0] state
);
    localparam logic [1:0] LBPM_PHY_CAPABILITY = 2'b00;
    localparam logic [1:0] LBPM_PHY_READY      = 2'b01;

    function automatic int cyc(input real t, input int floor_v);
        int v;
        v = int'($rtoi(t * real'(CLK_HZ) / real'(TIMER_SCALE) + 0.5));
        return (v < floor_v) ? floor_v : v;
    endfunction
    localparam int T_1US         = cyc(1.0e-6, 2);
    localparam int LBPM_TIMEOUT  = cyc(12.0e-3, 2);
    localparam int SCD_END       = T_1US + 2 * cyc(14.0e-6, 2);

    // LFPS signaling blocks
    logic        scd_enable, lbpm_enable;
    logic [1:0]  scd_mode;
    logic [7:0]  lbpm_data;
    wire         scd_tx, lbpm_tx, lbpm_sent, lbpm_received;
    wire         scd1, scd2, plain;
    wire  [15:0] scd_count;
    wire  [7:0]  lbpm_current, lbpm_rx;
    usb3_g2_lfps_ssp #(.CLK_HZ(CLK_HZ), .TIMER_SCALE(TIMER_SCALE)) u_lfps (
        .clk, .rst, .rx_idle(idle),
        .burst_start(), .burst_end(), .burst(), .period(), .gap(),
        .scd_enable, .scd_mode, .scd_tx_lfps(scd_tx), .scd_count,
        .scd1, .scd2, .polling(), .plain,
        .lbpm_enable, .lbpm_data, .lbpm_tx_lfps(lbpm_tx), .lbpm_sent, .lbpm_current,
        .lbpm_received, .lbpm_rx_data(lbpm_rx));

    typedef enum logic [3:0] {
        S_IDLE, S_LFPS, S_LFPSPLUS, S_SCD_END, S_PORTMATCH, S_PORTCONFIG, S_DONE, S_SS_FALLBACK, S_FAIL
    } st_t;
    st_t st;
    assign state = st;

    logic [31:0] timer;
    logic [7:0]  rx_last, tx_cap;
    logic [1:0]  rx_count;
    logic [2:0]  tx_count;
    logic        scd_rx;
    logic [15:0] scd_sent_ref;
    logic [4:0]  plain_count;
    logic        partner_x2;
    wire  [7:0]  own_cap  = {2'b00, x2_capable, 2'b00, gen2_capable, LBPM_PHY_CAPABILITY};
    wire  [7:0]  tx_ready = {1'b0, x2 & ds_port, 4'b0000, LBPM_PHY_READY};
    wire rx_matched  = ((lbpm_rx[1:0] == LBPM_PHY_CAPABILITY) && (lbpm_rx == tx_cap)) ||
                       (lbpm_rx[1:0] == LBPM_PHY_READY);
    wire rx_ready_ok = (lbpm_rx[1:0] == LBPM_PHY_READY) && (lbpm_rx == rx_last) && !lbpm_rx[7];

    always_comb begin
        tx_active   = 1'b0;
        tx_lfps     = 1'b0;
        scd_enable  = 1'b0;
        scd_mode    = 2'd0;
        lbpm_enable = 1'b0;
        done        = (st == S_DONE);
        ss_fallback = (st == S_SS_FALLBACK);
        fail        = (st == S_FAIL);
        lbpm_data   = (st == S_PORTCONFIG) ? tx_ready : tx_cap;
        case (st)
            S_LFPS:       begin tx_active = 1'b1; scd_enable = 1'b1; scd_mode = 2'd1; tx_lfps = scd_tx; end
            S_LFPSPLUS:   begin tx_active = 1'b1; scd_enable = 1'b1; scd_mode = 2'd2; tx_lfps = scd_tx; end
            S_SCD_END:    begin tx_active = 1'b1; tx_lfps = (timer < 32'(T_1US)); end
            S_PORTMATCH,
            S_PORTCONFIG: begin tx_active = 1'b1; lbpm_enable = 1'b1; tx_lfps = lbpm_tx; end
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE;
            {timer, rx_last, tx_cap, rx_count, tx_count, scd_rx, scd_sent_ref, plain_count,
             partner_x2, x2, gen2} <= '0;
        end else begin
            case (st)
            S_IDLE: begin
                tx_cap <= own_cap; scd_rx <= 1'b0; plain_count <= '0; timer <= '0;
                x2 <= 1'b0; gen2 <= 1'b0;
                if (start) st <= S_LFPS;
            end
            S_LFPS: begin
                if ((scd1 || scd2) && !scd_rx) begin
                    scd_rx <= 1'b1; scd_sent_ref <= scd_count;
                end
                if (plain && plain_count != 5'd16) plain_count <= plain_count + 1'b1;
                if (scd_rx && (scd_count >= scd_sent_ref + 16'd2)) begin
                    scd_rx <= 1'b0; st <= S_LFPSPLUS;
                end else if (!scd_rx && (plain_count >= 5'd16) && (scd_count >= 16'd4)) begin
                    st <= S_SS_FALLBACK;
                end
                if (!start) st <= S_IDLE;
            end
            S_LFPSPLUS: begin
                if (scd2 && !scd_rx) begin
                    scd_rx <= 1'b1; scd_sent_ref <= scd_count;
                end
                if (scd_rx && (scd_count >= scd_sent_ref + 16'd2)) begin
                    timer <= '0; st <= S_SCD_END;
                end
                if (!start) st <= S_IDLE;
            end
            S_SCD_END: begin
                // End of SCD (Figure 6-36 (c)/(d)): extra tBurst then EI of 2x max tRepeat.
                timer <= timer + 1'b1;
                if (timer == 32'(SCD_END)) begin
                    timer <= '0; rx_count <= '0; tx_count <= '0; st <= S_PORTMATCH;
                end
                if (!start) st <= S_IDLE;
            end
            S_PORTMATCH: begin
                timer <= timer + 1'b1;
                if (lbpm_received) begin
                    if (lbpm_rx[1:0] == LBPM_PHY_CAPABILITY) begin
                        tx_cap     <= lbpm_rx & tx_cap;    // highest common capability
                        partner_x2 <= lbpm_rx[5];
                    end
                    if (rx_matched) begin
                        if (rx_count != 2'd2) rx_count <= rx_count + 1'b1;
                    end else begin
                        rx_count <= '0; tx_count <= '0;
                    end
                end
                if (lbpm_sent) begin
                    if ((lbpm_current == tx_cap) && (rx_count == 2'd2)) tx_count <= tx_count + 1'b1;
                    else tx_count <= '0;
                end
                if (tx_count == 3'd4) begin
                    x2 <= tx_cap[5]; gen2 <= tx_cap[2];
                    rx_count <= '0; tx_count <= '0; st <= S_PORTCONFIG;
                end
                if (timer == 32'(LBPM_TIMEOUT)) st <= S_FAIL;
                if (!start) st <= S_IDLE;
            end
            S_PORTCONFIG: begin
                timer <= timer + 1'b1;
                if (lbpm_received) begin
                    rx_last <= lbpm_rx;
                    if (rx_ready_ok) begin
                        if (rx_count != 2'd2) rx_count <= rx_count + 1'b1;
                    end else if (lbpm_rx[1:0] == LBPM_PHY_READY) begin
                        rx_count <= 2'd1; tx_count <= '0;
                    end else begin
                        rx_count <= '0; tx_count <= '0;
                    end
                end
                if (lbpm_sent && (lbpm_current == tx_ready) && (rx_count == 2'd2))
                    tx_count <= tx_count + 1'b1;
                if (tx_count == 3'd4) st <= S_DONE;
                if (timer == 32'(LBPM_TIMEOUT)) st <= S_FAIL;
                if (!start) st <= S_IDLE;
            end
            S_DONE, S_SS_FALLBACK, S_FAIL: if (!start) st <= S_IDLE;
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
