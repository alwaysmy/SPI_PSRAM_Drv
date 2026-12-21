// USB 3.2 Gen 2 packet framing between the Link Layer (link clock domain,
// 64-bit word pairs with Gen 1 K Symbols, framing Ordered Sets on word
// boundaries, as in Gen 1) and the Gen 2 PHY Data Blocks (phy/gen2/
// usb3_g2_phy.sv: blk_tx_* in the tx domain, blk_rx_* in the rx domain).
// Rewritten from usb3_pipe (enjoy-digital, BSD-2) Gen2PIPE (link_words=2,
// framing at 8 bytes/cycle), framing half.
//
// TX: usb3_g2_link_tx (framer, units buffer link -> tx, packer); flushed
//     while tx_ready is low (link not in U0).
// RX: usb3_g2_link_rx (blocks -> 8-byte chunks -> framing in the rx domain,
//     reset out of the Data Stream -> words buffer rx -> link), gated by
//     rx_ready. Fast LGOOD_n/LCRD_x/LBAD on src_lc with src_lc_enable.
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_link_framing #(
    parameter int TX_BUFFER_DEPTH = 512,
    parameter int RX_BUFFER_DEPTH = 1024
) (
    // link clock domain
    input  wire          clk,
    input  wire          rst,
    input  wire          rx_ready,
    input  wire          tx_ready,
    input  wire          snk_valid,
    output wire          snk_ready,
    input  wire [63:0]   snk_data,
    input  wire [7:0]    snk_ctrl,
    input  wire [1:0]    snk_words,
    output wire          src_valid,
    input  wire          src_ready,
    output wire [63:0]   src_data,
    output wire [7:0]    src_ctrl,
    output wire [1:0]    src_words,
    output wire          src_lc_valid,
    input  wire          src_lc_ready,
    output wire [31:0]   src_lc_data,
    input  wire          src_lc_enable,
    // PHY Data Blocks, tx domain
    input  wire          tx_clk,
    input  wire          tx_rst,
    output wire          blk_tx_valid,
    input  wire          blk_tx_ready,
    output wire          blk_tx_last,
    output wire [127:0]  blk_tx_data,
    input  wire          skp_pending,
    // PHY Data Blocks, rx domain
    input  wire          rx_clk,
    input  wire          rx_rst,
    input  wire          blk_rx_valid,
    input  wire [127:0]  blk_rx_data,
    input  wire          data_stream,
    output wire          rx_overflow
);
    wire snk_ready_i;
    usb3_g2_link_tx #(.BUFFER_DEPTH(TX_BUFFER_DEPTH)) u_link_tx (
        .clk, .rst,
        .snk_valid(snk_valid && tx_ready), .snk_ready(snk_ready_i),
        .snk_data, .snk_ctrl, .snk_words, .flush(!tx_ready),
        .tx_clk, .tx_rst,
        .src_valid(blk_tx_valid), .src_ready(blk_tx_ready), .src_last(blk_tx_last),
        .src_data(blk_tx_data), .skp_pending);
    assign snk_ready = snk_ready_i && tx_ready;

    usb3_g2_link_rx #(.BUFFER_DEPTH(RX_BUFFER_DEPTH)) u_link_rx (
        .rx_clk, .rx_rst, .snk_valid(blk_rx_valid), .snk_data(blk_rx_data), .data_stream,
        .overflow(rx_overflow),
        .clk, .rst, .rx_ready, .lc_enable(src_lc_enable),
        .src_valid, .src_ready, .src_data, .src_ctrl, .src_words,
        .src_lc_valid, .src_lc_ready, .src_lc_data);
endmodule

`default_nettype wire
