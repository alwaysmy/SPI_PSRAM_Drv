// Per-endpoint expected OUT data sequence (USB 3.2 8.11.3 / Table 8-29).
//
// The expected number advances only for a DP that was stored and
// acknowledged. It is cleared by USB reset, SET_CONFIGURATION (all endpoints)
// and CLEAR_FEATURE(ENDPOINT_HALT) on that OUT endpoint (USB 3.2 9.4.5). The
// same two requests clear the IN acknowledgment history (in_clr_*).
//
// The request decodes are registered one cycle after the request_active pulse:
// the clear still precedes the status stage, and therefore any DP the host can
// send afterwards, while the control-transfer decode stays off the path into
// the sequence registers.
`timescale 1ns / 1ps
`default_nettype none

// EP_EN: bit n set when OUT endpoint n exists. Entries of absent endpoints are
// constant 0 (no registers); an absent endpoint never gets a stored DP.
module usb3_out_seq #(
    parameter [15:0] EP_EN = 16'hFFFF
) (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        warm_or_hot_reset,

    // EP0 setup request (valid while request_active)
    input  wire        request_active,
    input  wire [7:0]  bmRequestType,
    input  wire [7:0]  bRequest,
    input  wire [15:0] wValue,
    input  wire [15:0] wIndex,

    // stored-and-acknowledged DP on endpoint adv_ep (never EP0)
    input  wire        adv,
    input  wire [3:0]  adv_ep,

    // expected sequence lookup for an incoming DPH
    input  wire [3:0]  dph_ep,
    output wire [4:0]  dph_exp_seq,

    // IN acknowledgment history clears
    output reg         in_clr_all,
    output reg         in_clr_one,
    output reg  [3:0]  in_clr_ep
);
    reg [4:0] exp_seq [0:15];
    assign dph_exp_seq = exp_seq[dph_ep];

    reg       set_config_q;
    reg       clear_halt_q;
    reg [4:0] clear_halt_ep_q;   // {direction IN, endpoint}
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            set_config_q    <= 1'b0;
            clear_halt_q    <= 1'b0;
            clear_halt_ep_q <= 5'd0;
        end else begin
            set_config_q    <= request_active && bmRequestType == 8'h00 && bRequest == 8'h09;
            clear_halt_q    <= request_active && bmRequestType == 8'h02 && bRequest == 8'h01 && wValue == 16'd0;
            clear_halt_ep_q <= {wIndex[7], wIndex[3:0]};
        end
    end

    always @(*) begin
        in_clr_all = set_config_q;
        in_clr_one = clear_halt_q && clear_halt_ep_q[4];
        in_clr_ep  = clear_halt_ep_q[3:0];
    end

    genvar g;
    generate
        for (g = 0; g < 16; g = g + 1) begin : g_ep
            if (EP_EN[g] && g != 0) begin : g_on
                always @(posedge clk or negedge reset_n) begin
                    if (!reset_n)
                        exp_seq[g] <= 5'd0;
                    else if (warm_or_hot_reset || set_config_q)
                        exp_seq[g] <= 5'd0;
                    else if (clear_halt_q && !clear_halt_ep_q[4] && clear_halt_ep_q[3:0] == g)
                        exp_seq[g] <= 5'd0;
                    else if (adv && adv_ep == g)
                        exp_seq[g] <= exp_seq[g] + 5'd1;
                end
            end else begin : g_off
                // EP0 has no data sequence check (control stage), absent EPs none
                // Constant via `initial`: an `always @(*)` whose body has no
                // signals has an empty sensitivity list and never fires on
                // strict event simulators (ModelSim), leaving the element X.
                initial exp_seq[g] = 5'd0;
            end
        end
    endgenerate
endmodule

`default_nettype wire
