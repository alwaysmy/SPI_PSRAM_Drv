// USB 3.2 Gen 2 TX packer: transmission unit bytes (8 per entry) to Data Block
// payloads (16 bytes, transmission order from data[7:0]) for usb3_g2_tx.
// Rewritten from usb3_pipe (enjoy-digital, BSD-2) Gen2TXPacker(8).
//
// Units are packed back to back; Idle Symbols (5Ah) pad a block after a unit
// when the next one is not available (src_last: block ending a unit, SKP
// Ordered Sets allowed after it). A unit starts only once complete
// (units_available: no Idle Symbols inside a unit, 7.2.1.2.2), and in a
// partially filled block only when its first entry completes that block. With
// a SKP Ordered Set pending, the block ending a unit is closed (Idle padded)
// instead of packing the next unit (SKP only between packets).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_tx_packer (
    input  wire          clk,
    input  wire          rst,
    input  wire          snk_valid,
    output wire          snk_ready,
    input  wire          snk_last,
    input  wire [63:0]   snk_data,
    input  wire [3:0]    snk_bytes,
    output logic         src_valid,
    input  wire          src_ready,
    output logic         src_last,
    output logic [127:0] src_data,
    input  wire          units_available,
    output wire          unit_end,
    input  wire          flush,
    input  wire          skp_pending
);
    `include "usb3_g2_framing.vh"

    logic [191:0] buf_q;      // bytes, oldest at buf_q[7:0]
    logic [4:0]   fill;       // bytes in buf_q (0-24)
    logic         in_unit, ending, hold;

    logic [127:0] pad_mask;
    always_comb for (int i = 0; i < 16; i++) pad_mask[8*i +: 8] = (5'(i) >= fill) ? 8'hFF : 8'h00;

    always_comb begin
        src_valid = 1'b0;
        src_last  = 1'b0;
        src_data  = buf_q[127:0];
        if (fill >= 5'd16) begin
            src_valid = 1'b1;
        end else if (ending && fill != 5'd0) begin
            src_valid = 1'b1;
            src_data  = (buf_q[127:0] & ~pad_mask) | (G2_IDLE_BLOCK & pad_mask);
            src_last  = 1'b1;
        end
        if (ending && fill == 5'd16) src_last = 1'b1;
    end
    wire out_fire = src_valid && src_ready;

    wire [4:0] fill_fire = (fill >= 5'd16) ? fill - 5'd16 : 5'd0;
    function automatic logic read_ok(input logic [4:0] f);
        logic start;
        start = (f == 5'd0) || ((f + 5'(snk_bytes)) >= 5'd16);
        return snk_valid && !flush && (in_unit || (units_available && !hold && start)) && (f <= 5'd16);
    endfunction
    wire       rd       = out_fire ? read_ok(fill_fire) : read_ok(fill);
    wire [4:0] fill_eff = out_fire ? fill_fire : fill;
    assign snk_ready = rd || flush;
    assign unit_end  = snk_valid && snk_ready && snk_last;

    wire [191:0] buf_shift = out_fire ? (buf_q >> 128) : buf_q;
    // Entry placed at the fill level: byte k keeps the buffer byte when k < f,
    // else takes entry byte k - f (per-byte selection, no mask subtractor).
    logic [191:0] placed;
    always_comb begin
        logic [191:0] base;
        logic [4:0]   f;
        base = out_fire ? (buf_q >> 128) : buf_q;
        f    = fill_eff;
        for (int k = 0; k < 24; k++) begin
            placed[8*k +: 8] = base[8*k +: 8];
            if (5'(k) >= f) begin
                placed[8*k +: 8] = 8'h00;
                for (int j = 0; j < 8; j++)
                    if (k - j >= 0 && 5'(k - j) == f) placed[8*k +: 8] = snk_data[8*j +: 8];
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            buf_q <= '0; fill <= '0; in_unit <= 1'b0; ending <= 1'b0; hold <= 1'b0;
        end else begin
            if (flush) begin
                fill <= '0; in_unit <= 1'b0;
            end else if (rd) begin
                buf_q   <= placed;
                fill    <= fill_eff + 5'(snk_bytes);
                in_unit <= !snk_last;
            end else if (out_fire) begin
                buf_q <= buf_shift;
                fill  <= fill_eff;
            end
            if (flush || (out_fire && fill <= 5'd16)) hold <= 1'b0;
            else if (rd && snk_last && skp_pending)    hold <= 1'b1;
            if (flush)                         ending <= 1'b0;
            else if (rd && snk_last)           ending <= 1'b1;
            else if (rd)                       ending <= 1'b0;
            else if (out_fire && fill < 5'd16) ending <= 1'b0;
        end
    end
endmodule

`default_nettype wire
