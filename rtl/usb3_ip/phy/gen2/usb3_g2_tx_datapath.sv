// USB 3.2 Gen 2 TX datapath: usb3_g2_tx -> usb3_g2_tx_dc_balance ->
// usb3_g2_block_gearbox, continuous DW-bit transceiver words (bit 0 first) in
// the transceiver TX clock domain. Rewritten from usb3_pipe (enjoy-digital,
// BSD-2) Gen2TXDatapath for DW <= 44 (3*DW <= 132: one block every 3 cycles is
// enough, no registered/one-per-cycle variants).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_tx_datapath #(
    parameter int          DW   = 40,
    parameter logic [22:0] SEED = 23'h1DBFBC
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          enable,
    input  wire          tx_tseq,
    input  wire          tx_ts1,
    input  wire          tx_ts2,
    input  wire          tx_data,
    input  wire [7:0]    link_config,
    output wire          tx_os,
    output wire          tx_idle,
    output wire          tx_skp,
    output wire          skp_pending,
    output wire          tx_data_blk,
    input  wire          snk_valid,
    output wire          snk_ready,
    input  wire          snk_last,
    input  wire [127:0]  snk_data,
    output wire          src_valid,
    output wire [DW-1:0] src_data
);
    initial assert (3 * DW <= 132);

    wire         b_valid, b_ready, b_skp, b_ts, b_dc_reset;
    wire [3:0]   b_header;
    wire [191:0] b_data;
    usb3_g2_tx #(.SEED(SEED)) u_tx (
        .clk, .rst, .enable, .tx_tseq, .tx_ts1, .tx_ts2, .tx_data, .link_config,
        .tx_os, .tx_idle, .tx_skp, .skp_pending, .tx_data_blk,
        .snk_valid, .snk_ready, .snk_last, .snk_data,
        .src_valid(b_valid), .src_ready(b_ready), .src_header(b_header), .src_data(b_data),
        .src_skp(b_skp), .src_ts(b_ts), .src_dc_reset(b_dc_reset));

    wire         g_valid, g_ready, g_skp;
    wire [3:0]   g_header;
    wire [191:0] g_data;
    usb3_g2_tx_dc_balance u_dc (
        .clk, .rst, .snk_valid(b_valid), .snk_ready(b_ready), .snk_header(b_header),
        .snk_data(b_data), .snk_skp(b_skp), .snk_ts(b_ts), .snk_dc_reset(b_dc_reset),
        .src_valid(g_valid), .src_ready(g_ready), .src_header(g_header), .src_data(g_data),
        .src_skp(g_skp), .dc_balance());

    usb3_g2_block_gearbox #(.DW(DW)) u_gb (
        .clk, .rst, .snk_valid(g_valid), .snk_ready(g_ready), .snk_header(g_header),
        .snk_data(g_data), .snk_skp(g_skp), .src_valid, .src_data);
endmodule

`default_nettype wire
