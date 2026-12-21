// Pulse synchronizer (toggle + 2-FF + edge detect), behaviour of Migen
// PulseSynchronizer: one input pulse gives one output pulse in oclk.
`timescale 1ns / 1ps
`default_nettype none

module cdc_pulse_sync (
    input  wire iclk,
    input  wire i,
    input  wire oclk,
    output wire o
);
    logic toggle_i = 1'b0;
    always_ff @(posedge iclk) if (i) toggle_i <= ~toggle_i;
    (* ASYNC_REG = "TRUE" *) logic t1 = 1'b0, t2 = 1'b0;
    logic t3 = 1'b0;
    always_ff @(posedge oclk) begin
        t1 <= toggle_i;
        t2 <= t1;
        t3 <= t2;
    end
    assign o = t2 ^ t3;
endmodule

`default_nettype wire
