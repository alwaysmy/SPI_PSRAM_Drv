// USB 3.2 Gen 2 TX block gearbox (6.3.2): 132-bit blocks (4-bit Block Header +
// 128-bit payload) or 196-bit SKP blocks (skp=1, 192-bit payload) to DW-bit
// transceiver words, bit 0 transmitted first. Rewritten from usb3_pipe
// (enjoy-digital, BSD-2) Gen2BlockGearbox.
//
// Output is continuous once started (src_valid stays set; the transceiver
// side never stalls). A block is accepted when at most DW bits remain
// (snk_ready, registered). Placement uses a registered one-hot position in
// steps of 4 bits (block and word lengths are multiples of 4): no barrel
// shifter on the accept path.
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_block_gearbox #(
    parameter int DW = 40
) (
    input  wire          clk,
    input  wire          rst,
    // blocks
    input  wire          snk_valid,
    output logic         snk_ready,
    input  wire [3:0]    snk_header,
    input  wire [191:0]  snk_data,
    input  wire          snk_skp,
    // transceiver words
    output logic         src_valid,
    output wire [DW-1:0] src_data
);
    localparam int BW   = 196 + DW;      // buffer bits
    localparam int NPOS = DW / 4 + 1;    // placement positions 0, 4, .., DW
    localparam int LW   = $clog2(BW + 1);

    initial assert (DW % 4 == 0 && DW < 132);

    logic [BW-1:0]   buf_q;
    logic [LW-1:0]   rl;                 // bits held after this cycle's output
    logic [NPOS-1:0] pos_oh;             // registered placement position

    assign src_data = buf_q[DW-1:0];

    logic [195:0] block;
    logic [7:0]   length;
    always_comb begin
        if (snk_skp) begin
            block  = {snk_data, snk_header};
            length = 8'd196;
        end else begin
            block  = {64'd0, snk_data[127:0], snk_header};
            length = 8'd132;
        end
    end

    wire accept = snk_valid && snk_ready;

    logic [BW-1:0] shifted, placed;
    assign shifted = src_valid ? (buf_q >> DW) : buf_q;

    always_comb begin
        placed = '0;
        for (int j = 0; j < NPOS; j++)
            if (pos_oh[j]) placed |= BW'(block) << (4 * j);
    end

    logic [LW-1:0] rl_next;
    always_comb begin
        if (accept)            rl_next = rl + LW'(length) - LW'(DW);
        else if (rl >= LW'(DW)) rl_next = rl - LW'(DW);
        else                   rl_next = rl;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            buf_q     <= '0;
            rl        <= '0;
            src_valid <= 1'b0;
            snk_ready <= 1'b1;
            pos_oh    <= NPOS'(1);
        end else begin
            if (accept) begin
                buf_q     <= shifted | placed;
                src_valid <= 1'b1;            // >= 132 bits > DW: a word next cycle
            end else begin
                buf_q     <= shifted;
                src_valid <= (rl >= LW'(DW));
            end
            rl        <= rl_next;
            snk_ready <= (rl_next <= LW'(DW));
            for (int j = 0; j < NPOS; j++)
                pos_oh[j] <= (rl_next[LW-1:2] == (LW-2)'(j));
        end
    end
endmodule

`default_nettype wire
