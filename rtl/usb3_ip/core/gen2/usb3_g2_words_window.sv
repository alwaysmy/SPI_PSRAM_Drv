// Link word pairs (word 0 first, 1 or 2 valid words per entry) -> window of the
// next two words (w0/c0/f0, w1/c1/f1, n: 0-2 available), consume: words taken
// this cycle (0-n). Rewritten from usb3_pipe (enjoy-digital, BSD-2) WordsWindow
// (nwords=2) for usb3_g2_tx_framer.
//
// The decode flags (NF bits per word) are computed by the caller on the
// incoming words (snk_f0/snk_f1) and stored with them. The sink ready and the
// entry placement come from the registered level only; consume selects last
// (6 slots, an entry is accepted when 4 or fewer are used).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_words_window #(
    parameter int NF = 9
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          snk_valid,
    output wire          snk_ready,
    input  wire [63:0]   snk_data,
    input  wire [7:0]    snk_ctrl,
    input  wire [1:0]    snk_words,
    input  wire [NF-1:0] snk_f0,
    input  wire [NF-1:0] snk_f1,
    output logic [1:0]   n,
    output wire [31:0]   w0,
    output wire [31:0]   w1,
    output wire [3:0]    c0,
    output wire [3:0]    c1,
    output wire [NF-1:0] f0,
    output wire [NF-1:0] f1,
    input  wire [1:0]    consume
);
    localparam int SIZE = 6;
    localparam int CW   = 4 + NF;
    localparam int NPOS = SIZE + 2;

    logic [31:0]   data [SIZE];
    logic [CW-1:0] ctrl [SIZE];
    logic [2:0]    level;

    assign w0 = data[0];
    assign w1 = data[1];
    assign c0 = ctrl[0][3:0];
    assign c1 = ctrl[1][3:0];
    assign f0 = ctrl[0][CW-1:4];
    assign f1 = ctrl[1][CW-1:4];
    assign snk_ready = (level <= 3'd4);

    wire accept = snk_valid && snk_ready;
    wire [31:0]   in_data [2] = '{snk_data[31:0], snk_data[63:32]};
    wire [CW-1:0] in_ctrl [2] = '{{snk_f0, snk_ctrl[3:0]}, {snk_f1, snk_ctrl[7:4]}};

    // Entry words at window positions p >= level (word p - level).
    logic [31:0]   in_d [NPOS];
    logic [CW-1:0] in_c [NPOS];
    logic          beyond [NPOS];
    always_comb begin
        for (int p = 0; p < NPOS; p++) begin
            in_d[p] = '0;
            in_c[p] = '0;
            for (int l = 0; l <= SIZE; l++)
                if (level == 3'(l) && (p - l) >= 0 && (p - l) < 2) begin
                    in_d[p] = in_data[p - l];
                    in_c[p] = in_ctrl[p - l];
                end
            beyond[p] = (int'(level) <= p);
        end
    end

    wire [3:0] base = 4'(level) + (accept ? 4'(snk_words) : 4'd0);

    always_ff @(posedge clk) begin
        for (int i = 0; i < SIZE; i++) begin
            int p;
            p = i + int'(consume);
            if (p < SIZE) begin
                data[i] <= beyond[p] ? in_d[p] : data[p];
                ctrl[i] <= beyond[p] ? in_c[p] : ctrl[p];
            end else begin
                data[i] <= in_d[p];
                ctrl[i] <= in_c[p];
            end
        end
        if (rst) begin
            level <= '0;
            n     <= '0;
        end else begin
            level <= 3'(base - 4'(consume));
            n     <= ((base - 4'(consume)) >= 4'd2) ? 2'd2 : 2'(base - 4'(consume));
        end
    end
endmodule

`default_nettype wire
