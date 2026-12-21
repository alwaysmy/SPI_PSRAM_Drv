// USB 3.2 Gen 2 RX datapath: DW-bit transceiver words (bit 0 first,
// continuous) -> usb3_g2_block_aligner (SYNC alignment, polarity, SKP) ->
// usb3_g2_rx (descrambling, Ordered Sets), in the transceiver RX clock domain.
// Rewritten from usb3_pipe (enjoy-digital, BSD-2) Gen2RXDatapath; the 32-bit
// bring-up event counters are kept (cleared with clear).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_rx_datapath #(
    parameter int          DW   = 40,
    parameter logic [22:0] SEED = 23'h1DBFBC,
    parameter int          N_TS = 8
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          snk_valid,
    input  wire [DW-1:0] snk_data,
    output wire          src_valid,
    output wire [127:0]  src_data,
    // Ordered Sets
    output wire          rx_tseq,
    output wire          rx_ts1,
    output wire          rx_ts2,
    output wire          rx_sync,
    output wire          rx_sds,
    // status
    output wire          aligned,
    output wire          locked,
    output wire          polarity,
    output wire          data_stream,
    output wire [7:0]    link_config,
    // counters
    input  wire          clear,
    output logic [31:0]  cnt_blocks,
    output logic [31:0]  cnt_header_errors,
    output logic [31:0]  cnt_align_errors,
    output logic [31:0]  cnt_sync,
    output logic [31:0]  cnt_tseq,
    output logic [31:0]  cnt_ts1,
    output logic [31:0]  cnt_ts2,
    output logic [31:0]  cnt_sds,
    output logic [31:0]  cnt_skp,
    output logic [31:0]  cnt_unknown
);
    wire         a_valid, a_herr, a_sync, a_error, a_skp;
    wire [3:0]   a_header;
    wire [127:0] a_data;
    usb3_g2_block_aligner #(.DW(DW)) u_al (
        .clk, .rst, .snk_valid, .snk_data,
        .src_valid(a_valid), .src_header(a_header), .src_data(a_data),
        .src_header_error(a_herr), .src_sync(a_sync),
        .polarity, .aligned, .locked, .error(a_error),
        .skp(a_skp), .skp_lfsr(), .skp_count());

    wire tseq, ts1, ts2, unknown;
    usb3_g2_rx #(.SEED(SEED), .N_TS(N_TS)) u_rx (
        .clk, .rst, .snk_valid(a_valid), .snk_header(a_header), .snk_data(a_data),
        .snk_sync(a_sync), .src_valid, .src_data,
        .rx_tseq, .rx_ts1, .rx_ts2, .rx_sync, .rx_sds,
        .tseq, .ts1, .ts2, .unknown, .link_config, .data_stream, .lfsr());

    always_ff @(posedge clk) begin
        if (rst || clear) begin
            {cnt_blocks, cnt_header_errors, cnt_align_errors, cnt_sync, cnt_tseq,
             cnt_ts1, cnt_ts2, cnt_sds, cnt_skp, cnt_unknown} <= '0;
        end else begin
            cnt_blocks        <= cnt_blocks        + 32'(a_valid);
            cnt_header_errors <= cnt_header_errors + 32'(a_valid && a_herr);
            cnt_align_errors  <= cnt_align_errors  + 32'(a_error);
            cnt_sync          <= cnt_sync          + 32'(rx_sync);
            cnt_tseq          <= cnt_tseq          + 32'(tseq);
            cnt_ts1           <= cnt_ts1           + 32'(ts1);
            cnt_ts2           <= cnt_ts2           + 32'(ts2);
            cnt_sds           <= cnt_sds           + 32'(rx_sds);
            cnt_skp           <= cnt_skp           + 32'(a_skp);
            cnt_unknown       <= cnt_unknown       + 32'(unknown);
        end
    end
endmodule

`default_nettype wire
