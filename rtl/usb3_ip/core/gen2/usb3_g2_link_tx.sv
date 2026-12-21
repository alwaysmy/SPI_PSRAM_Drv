// USB 3.2 Gen 2 Link TX: Link Layer word pairs (link clock domain) ->
// usb3_g2_tx_framer -> units buffer (link -> tx clock domain) ->
// usb3_g2_tx_packer -> Data Block payloads (tx clock domain, to usb3_g2_tx).
// Rewritten from usb3_pipe (enjoy-digital, BSD-2) Gen2LinkTX (nbytes=8,
// link_words=2).
//
// Units are stored and forwarded: a unit is started once completely written
// and visible on the buffer read side. The units-written count crosses to the
// tx domain as a gray counter, then is delayed UNITS_DELAY tx cycles to cover
// the buffer CDC latency (else the packer could start a unit whose last
// entries are not yet readable: Idle Symbols inside a packet).
// flush (link domain, link not in U0) resets the framer and drains the buffers.
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_link_tx #(
    parameter int BUFFER_DEPTH = 512,
    parameter int UNITS_DELAY  = 8
) (
    input  wire          clk,           // link clock domain
    input  wire          rst,
    input  wire          snk_valid,
    output wire          snk_ready,
    input  wire [63:0]   snk_data,
    input  wire [7:0]    snk_ctrl,
    input  wire [1:0]    snk_words,
    input  wire          flush,
    input  wire          tx_clk,        // transceiver TX clock domain
    input  wire          tx_rst,
    output wire          src_valid,
    input  wire          src_ready,
    output wire          src_last,
    output wire [127:0]  src_data,
    input  wire          skp_pending    // tx domain
);
    // framer (link domain), reset by flush
    wire        f_valid, f_ready, f_last;
    wire [63:0] f_data;
    wire [3:0]  f_bytes;
    usb3_g2_tx_framer u_framer (
        .clk, .rst(rst || flush),
        .snk_valid, .snk_ready, .snk_data, .snk_ctrl, .snk_words,
        .src_valid(f_valid), .src_ready(f_ready), .src_data(f_data), .src_bytes(f_bytes),
        .src_last(f_last));

    // units buffer (link -> tx), entries {last, bytes, data}
    wire        b_valid, b_ready;
    wire [68:0] b_out;
    cdc_stream_fifo #(.W(69), .DEPTH(BUFFER_DEPTH), .BUFFERED(1)) u_buf (
        .wclk(clk), .wrst(rst), .snk_valid(f_valid), .snk_ready(f_ready),
        .snk_data({f_last, f_bytes, f_data}),
        .rclk(tx_clk), .rrst(tx_rst), .src_valid(b_valid), .src_ready(b_ready), .src_data(b_out));

    // units written (link) -> gray -> tx, delayed
    function automatic logic [15:0] b2g(input logic [15:0] b);
        return b ^ (b >> 1);
    endfunction
    logic [15:0] written_b, written_g;
    always_ff @(posedge clk) begin
        if (rst) begin
            written_b <= '0; written_g <= '0;
        end else if (f_valid && f_ready && f_last) begin
            written_b <= written_b + 1'b1;
            written_g <= b2g(written_b + 1'b1);
        end
    end
    (* ASYNC_REG = "TRUE" *) logic [15:0] written_t1, written_t2;
    (* ASYNC_REG = "TRUE" *) logic flush_t1, flush_t2;
    logic [15:0] written_d [UNITS_DELAY];
    always_ff @(posedge tx_clk) begin
        if (tx_rst) begin
            written_t1 <= '0; written_t2 <= '0; flush_t1 <= 1'b0; flush_t2 <= 1'b0;
            for (int i = 0; i < UNITS_DELAY; i++) written_d[i] <= '0;
        end else begin
            written_t1   <= written_g;
            written_t2   <= written_t1;
            flush_t1     <= flush;
            flush_t2     <= flush_t1;
            written_d[0] <= written_t2;
            for (int i = 1; i < UNITS_DELAY; i++) written_d[i] <= written_d[i - 1];
        end
    end

    // units read (tx)
    wire unit_end;
    logic [15:0] read_b, read_g;
    always_ff @(posedge tx_clk) begin
        if (tx_rst) begin
            read_b <= '0; read_g <= '0;
        end else if (unit_end) begin
            read_b <= read_b + 1'b1;
            read_g <= b2g(read_b + 1'b1);
        end
    end

    usb3_g2_tx_packer u_packer (
        .clk(tx_clk), .rst(tx_rst),
        .snk_valid(b_valid), .snk_ready(b_ready), .snk_last(b_out[68]),
        .snk_data(b_out[63:0]), .snk_bytes(b_out[67:64]),
        .src_valid, .src_ready, .src_last, .src_data,
        .units_available(written_d[UNITS_DELAY - 1] != read_g),
        .unit_end, .flush(flush_t2), .skp_pending);
endmodule

`default_nettype wire
