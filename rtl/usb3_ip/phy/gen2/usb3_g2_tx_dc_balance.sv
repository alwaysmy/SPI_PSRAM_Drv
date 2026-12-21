// USB 3.2 Gen 2 DC Balance Symbols of transmitted TSEQ/TS1/TS2 (6.4.1.2.2).
// Rewritten from usb3_pipe (enjoy-digital, BSD-2) Gen2TXDCBalance, 3-cycle
// configuration (40-bit transceiver words: the gearbox takes a 132-bit block
// at most every 3 cycles).
//
// Running balance (1s - 0s) of the transmitted TSEQ/TS1/TS2 bits, Block Header
// included, saturated at +-511, reset at the start of the Data Blocks
// (dc_reset). At the end of Symbol 11: |balance| > 31 replaces Symbols 14 and
// 15, > 15 replaces Symbol 15 only (the TX LFSR still advanced over them).
// Pipeline: CAPTURE (block, popcounts) -> BALANCE -> OUTPUT (with update).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_tx_dc_balance (
    input  wire          clk,
    input  wire          rst,
    input  wire          snk_valid,
    output wire          snk_ready,
    input  wire [3:0]    snk_header,
    input  wire [191:0]  snk_data,
    input  wire          snk_skp,
    input  wire          snk_ts,
    input  wire          snk_dc_reset,
    output wire          src_valid,
    input  wire          src_ready,
    output wire [3:0]    src_header,
    output logic [191:0] src_data,
    output wire          src_skp,
    output logic signed [10:0] dc_balance
);
    `include "usb3_g2_block.vh"

    typedef enum logic [1:0] {S_CAPTURE, S_BALANCE, S_OUTPUT} state_t;
    state_t st;

    logic [3:0]   header;
    logic [191:0] data;
    logic         skp, ts, dc_reset;
    logic signed [7:0]  ones_11;
    logic signed [5:0]  ones_13;
    logic signed [4:0]  ones_14, ones_15;
    logic signed [11:0] balance;

    function automatic int popc(input logic [127:0] v, input int n);
        int c = 0;
        for (int b = 0; b < n; b++) c += v[b];
        return c;
    endfunction

    assign snk_ready  = (st == S_CAPTURE);
    assign src_valid  = (st == S_OUTPUT);
    assign src_header = header;
    assign src_skp    = skp;

    wire [10:0] magnitude = (balance < 0) ? 11'(-balance) : 11'(balance);
    wire        positive  = (balance > 0);
    wire        fix_14    = (magnitude > 11'd31);
    wire        fix_15    = (magnitude > 11'd15);
    wire [7:0]  sym14 = fix_14 ? (positive ? G2_DC_REDUCE_ONES_14 : G2_DC_REDUCE_ZEROS_14) : data[119:112];
    wire [7:0]  sym15 = fix_15 ? (positive ? G2_DC_REDUCE_ONES_15 : G2_DC_REDUCE_ZEROS_15) : data[127:120];
    wire signed [4:0] o14 = fix_14 ? (positive ? 5'sd1 : 5'sd7) : ones_14;  // popcount(20h)=1, (DFh)=7
    wire signed [4:0] o15 = fix_15 ? (positive ? 5'sd1 : 5'sd7) : ones_15;  // popcount(08h)=1, (F7h)=7
    // dc_balance + 2*ones(block) - 132, from the end-of-Symbol-11 balance.
    wire signed [11:0] new_balance = balance + 12'(2 * (ones_13 + o14 + o15)) - 12'sd32;

    always_comb begin
        if (ts) src_data = {data[191:128], sym15, sym14, data[111:0]};
        else    src_data = data;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            st <= S_CAPTURE;
            dc_balance <= '0;
            {header, data, skp, ts, dc_reset} <= '0;
            {ones_11, ones_13, ones_14, ones_15, balance} <= '0;
        end else begin
            case (st)
            S_CAPTURE: if (snk_valid) begin
                header   <= snk_header;
                data     <= snk_data;
                skp      <= snk_skp;
                ts       <= snk_ts;
                dc_reset <= snk_dc_reset;
                ones_11  <= 8'(popc({snk_data[95:0], snk_header}, 100));
                ones_13  <= 6'(popc(128'(snk_data[111:96]), 16));
                ones_14  <= 5'(popc(128'(snk_data[119:112]), 8));
                ones_15  <= 5'(popc(128'(snk_data[127:120]), 8));
                st       <= S_BALANCE;
            end
            S_BALANCE: begin
                balance <= 12'(dc_balance) + 12'(2 * ones_11) - 12'sd100;
                st      <= S_OUTPUT;
            end
            S_OUTPUT: if (src_ready) begin
                if (ts) begin
                    if (new_balance > 12'sd511)       dc_balance <= 11'sd511;
                    else if (new_balance < -12'sd511) dc_balance <= -11'sd511;
                    else                              dc_balance <= 11'(new_balance);
                end else if (dc_reset) begin
                    dc_balance <= '0;
                end
                st <= S_CAPTURE;
            end
            default: st <= S_CAPTURE;
            endcase
        end
    end
endmodule

`default_nettype wire
