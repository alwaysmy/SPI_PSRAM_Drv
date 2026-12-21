`timescale 1ns / 1ps
`default_nettype none
// LFPS envelope qualifier between the raw transceiver RXELECIDLE and the PIPE
// RxElecIdle seen by the controller. Raw activity, including carrier and
// half-period fragmentation, becomes one low envelope: start is delayed by
// HOLD (8 cycles) consecutive active cycles, a high hole shorter than HOLD is
// bridged, and release adds one sample. Measured clean envelopes are 78
// samples (624 ns) for 600 ns and 178 samples (1424 ns) for 1400 ns; the
// controller's rc is 77/177 (window 70..179). This is a bounded quantization
// guard, not exact-width preservation. The controller standard 70..179 /
// 700..1799 windows are not changed. Vendor and generation independent.
module usb3_lfps_envelope (
    input  wire clk,
    input  wire reset_n,
    input  wire raw_rxelecidle,   // 0=activity, 1=idle; asynchronous source
    output reg  pipe_rxelecidle   // 0=activity, 1=idle
);
    localparam [4:0] HOLD = 5'd8; // fixed; 64 ns covers 50 ns half-period + sampling guard

    (* ASYNC_REG = "TRUE" *) reg raw_d;
    (* ASYNC_REG = "TRUE" *) reg raw_d2;
    reg        raw_d3;
    reg [4:0]  quiet_cnt;
    reg [4:0]  active_hold;
    reg        low_ext;
    wire       raw_edge = raw_d2 ^ raw_d3;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            raw_d          <= 1'b1;
            raw_d2         <= 1'b1;
            raw_d3         <= 1'b1;
            quiet_cnt      <= 5'd0;
            active_hold    <= 5'd0;
            low_ext        <= 1'b0;
            pipe_rxelecidle<= 1'b1;
        end else begin
            raw_d  <= raw_rxelecidle;
            raw_d2 <= raw_d;
            raw_d3 <= raw_d2;

            // Any raw transition starts/retriggers the activity window.
            if (raw_edge)
                quiet_cnt <= HOLD;
            else if (quiet_cnt != 5'd0)
                quiet_cnt <= quiet_cnt - 5'd1;

            // Activity is present while raw is low or while a recently seen
            // edge is still inside the hole-bridging window.
            if (raw_edge || (!raw_d2) || (quiet_cnt != 5'd0)) begin
                if (active_hold < HOLD)
                    active_hold <= active_hold + 5'd1;
            end else begin
                active_hold <= 5'd0;
            end

            // Symmetric start/release delay: low only after HOLD consecutive
            // active cycles and low-occupancy qualification. Because the
            // start is delayed by the same HOLD, envelope width follows the
            // raw activity span instead of being extended by a release-only tail.
            low_ext <= (active_hold == HOLD);
            // One-sample release extension removes the controller's
            // LFPS_IDLE rc+1 sampling bias at the 70-count lower boundary.
            pipe_rxelecidle <= ((active_hold == HOLD) || low_ext) ? 1'b0 : 1'b1;
        end
    end
endmodule
`default_nettype wire
