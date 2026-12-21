// USB 3.2 Gen 2 scrambler / descrambler (6.3.2.3), NBYTES bytes per cycle,
// byte 0 first. Rewritten from usb3_pipe (enjoy-digital, BSD-2) Gen2Scrambler.
//
// G(X) = X^23 + X^21 + X^16 + X^8 + X^5 + X^2 + 1, seed 1DBFBCh. Galois LFSR of
// Figure 6-12: D0 <- D22, D2/D5/D8/D16/D21 <- D(n-1) ^ D22, Data Out =
// Data In ^ D22. Scrambling and descrambling are the same operation.
//
// PER_BYTE_ADVANCE=1: advance[b] steps the LFSR 8 bits for byte b; scramble[b]
// XORs byte b with the key (only meaningful when advancing).
// PER_BYTE_ADVANCE=0: advance[0] advances all bytes at once (blocks).
// init reloads the seed (SYNC Ordered Set) and has priority over ce.
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_scrambler #(
    parameter int          NBYTES           = 4,
    parameter bit          PER_BYTE_ADVANCE = 1,
    parameter logic [22:0] SEED             = 23'h1DBFBC
) (
    input  wire                  clk,
    input  wire                  rst,
    input  wire                  ce,
    input  wire                  init,
    input  wire [NBYTES-1:0]     advance,
    input  wire [NBYTES-1:0]     scramble,
    input  wire [8*NBYTES-1:0]   i,
    output logic [8*NBYTES-1:0]  o,
    output wire [22:0]           state
);
    localparam logic [22:0] TAPS = 23'b010_0001_0000_0001_0010_0101; // bits 21,16,8,5,2,0

    function automatic logic [22:0] step(input logic [22:0] s);
        logic msb;
        msb  = s[22];
        step = {s[21:0], 1'b0} ^ (msb ? TAPS : 23'd0);
    endfunction

    logic [22:0] cur;
    assign state = cur;

    // Bit k of the state after n single-bit steps is an XOR of the current
    // state bits: masks precomputed at elaboration (no step chain in logic).
    typedef logic [22:0] mask_t;
    function automatic mask_t mask_after(input int n, input int k);
        mask_t m [23];
        for (int j = 0; j < 23; j++) m[j] = mask_t'(1) << j;
        for (int s = 0; s < n; s++) begin
            mask_t msb;
            msb = m[22];
            for (int j = 22; j > 0; j--) m[j] = m[j - 1] ^ (TAPS[j] ? msb : '0);
            m[0] = TAPS[0] ? msb : '0;
        end
        return m[k];
    endfunction

    logic [22:0] nxt;
    generate if (PER_BYTE_ADVANCE) begin : g_per_byte
        // Each byte steps from the previous byte's state when it advances.
        always_comb begin
            logic [22:0] s;
            logic [7:0]  key;
            s = cur;
            for (int b = 0; b < NBYTES; b++) begin
                logic [22:0] t;
                t = s;
                for (int n = 0; n < 8; n++) begin
                    key[n] = t[22];
                    t = step(t);
                end
                o[8*b +: 8] = (advance[b] && scramble[b]) ? (i[8*b +: 8] ^ key) : i[8*b +: 8];
                if (advance[b]) s = t;
            end
            nxt = s;
        end
    end else begin : g_block
        // All bytes advance or none: every key bit and the next state are
        // fixed XORs of the current state.
        always_comb begin
            for (int b = 0; b < NBYTES; b++)
                for (int n = 0; n < 8; n++)
                    o[8*b + n] = (advance[0] && scramble[b]) ?
                                 (i[8*b + n] ^ ^(cur & mask_after(8*b + n, 22))) : i[8*b + n];
            for (int k = 0; k < 23; k++)
                nxt[k] = advance[0] ? ^(cur & mask_after(8*NBYTES, k)) : cur[k];
        end
    end endgenerate

    always_ff @(posedge clk) begin
        if (rst || init) cur <= SEED;
        else if (ce)     cur <= nxt;
    end
endmodule

`default_nettype wire
