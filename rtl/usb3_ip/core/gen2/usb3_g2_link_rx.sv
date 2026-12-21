// USB 3.2 Gen 2 Link RX: Data Blocks (rx clock domain, one every 3.3 cycles
// at 40-bit, not held) -> 8-byte chunks -> usb3_g2_rx_framing (rx domain,
// reset out of the Data Stream) -> word pairs buffer (rx -> link domain) and
// fast Link Command buffer (rx -> link domain), both gated by rx_ready (U0).
// Rewritten from usb3_pipe (enjoy-digital, BSD-2) Gen2LinkRX (nbytes=8,
// link_words=2).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_link_rx #(
    parameter int BUFFER_DEPTH = 1024
) (
    input  wire          rx_clk,
    input  wire          rx_rst,
    input  wire          snk_valid,
    input  wire [127:0]  snk_data,
    input  wire          data_stream,     // rx domain
    output logic         overflow,        // sticky, rx domain
    input  wire          clk,             // link clock domain
    input  wire          rst,
    input  wire          rx_ready,        // U0 (link domain)
    input  wire          lc_enable,       // link domain, static
    output wire          src_valid,
    input  wire          src_ready,
    output wire [63:0]   src_data,
    output wire [7:0]    src_ctrl,
    output wire [1:0]    src_words,
    output wire          src_lc_valid,
    input  wire          src_lc_ready,
    output wire [31:0]   src_lc_data
);
    // blocks FIFO (8 entries, sync, rx domain)
    logic [127:0] fifo_mem [8];
    logic [3:0]   level;
    logic [2:0]   wp, rp;
    wire          f_writable = (level != 4'd8);
    wire          f_readable = (level != 4'd0);
    wire          f_re;
    wire          do_read  = f_readable && f_re;
    wire          do_write = snk_valid && f_writable;
    always_ff @(posedge rx_clk) begin
        if (rx_rst) begin
            level <= '0; wp <= '0; rp <= '0; overflow <= 1'b0;
        end else begin
            if (do_write) begin fifo_mem[wp] <= snk_data; wp <= wp + 1'b1; end
            if (do_read) rp <= rp + 1'b1;
            if (do_write && !do_read) level <= level + 1'b1;
            else if (do_read && !do_write) level <= level - 1'b1;
            if (snk_valid && !f_writable) overflow <= 1'b1;
        end
    end

    // 128 -> 64 down converter (low half first)
    logic half;
    wire  c_ready;
    wire  [63:0] c_data = half ? fifo_mem[rp][127:64] : fifo_mem[rp][63:0];
    assign f_re = half && c_ready;
    always_ff @(posedge rx_clk) begin
        if (rx_rst) half <= 1'b0;
        else if (f_readable && c_ready) half <= ~half;
    end

    // framing (rx domain), reset out of the Data Stream
    (* ASYNC_REG = "TRUE" *) logic lce_r1, lce_r2;
    always_ff @(posedge rx_clk) begin lce_r1 <= lc_enable; lce_r2 <= lce_r1; end
    wire        fr_valid, fr_ready, frl_valid, frl_ready;
    wire [63:0] fr_data;
    wire [7:0]  fr_ctrl;
    wire [1:0]  fr_words;
    wire [31:0] frl_data;
    usb3_g2_rx_framing u_framing (
        .clk(rx_clk), .rst(rx_rst || !data_stream),
        .snk_valid(f_readable), .snk_ready(c_ready), .snk_data(c_data),
        .src_valid(fr_valid), .src_ready(fr_ready), .src_data(fr_data), .src_ctrl(fr_ctrl),
        .src_words(fr_words),
        .src_lc_valid(frl_valid), .src_lc_ready(frl_ready), .src_lc_data(frl_data),
        .lc_enable(lce_r2), .errors(), .corrected());

    // words buffer and Link Command buffer (rx -> link)
    wire        w_valid, l_valid;
    wire [73:0] w_out;
    wire [35:0] l_out;
    cdc_stream_fifo #(.W(74), .DEPTH(BUFFER_DEPTH), .BUFFERED(1)) u_words (
        .wclk(rx_clk), .wrst(rx_rst), .snk_valid(fr_valid), .snk_ready(fr_ready),
        .snk_data({fr_words, fr_ctrl, fr_data}),
        .rclk(clk), .rrst(rst), .src_valid(w_valid), .src_ready(!rx_ready || src_ready), .src_data(w_out));
    cdc_stream_fifo #(.W(36), .DEPTH(16), .BUFFERED(1)) u_lc (
        .wclk(rx_clk), .wrst(rx_rst), .snk_valid(frl_valid), .snk_ready(frl_ready),
        .snk_data({4'd0, frl_data}),
        .rclk(clk), .rrst(rst), .src_valid(l_valid), .src_ready(!rx_ready || src_lc_ready), .src_data(l_out));

    assign src_valid    = w_valid && rx_ready;
    assign src_data     = w_out[63:0];
    assign src_ctrl     = w_out[71:64];
    assign src_words    = w_out[73:72];
    assign src_lc_valid = l_valid && rx_ready;
    assign src_lc_data  = l_out[31:0];
endmodule

`default_nettype wire
