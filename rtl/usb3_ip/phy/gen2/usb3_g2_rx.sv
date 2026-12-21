// USB 3.2 Gen 2 block receiver (from usb3_g2_block_aligner). Rewritten from
// usb3_pipe (enjoy-digital, BSD-2) Gen2RX (sync_from_sink=True).
//
// Descrambling (6.3.2.3): Data Blocks advance/descramble; control blocks
// advance the LFSR with Symbol 0 bypassed; SDS advances without descrambling;
// SYNC re-initializes the LFSR (SKP Ordered Sets are removed by the aligner).
// TSEQ/TS1/TS2 detection on Symbols 0-13 (14/15 are DC Balance, not checked):
// rx_tseq/rx_ts1/rx_ts2 pulse every N_TS consecutive Ordered Sets (SYNC is not
// an interruption). Per block pulses: tseq/ts1/ts2/rx_sync/rx_sds/unknown.
// Data Blocks following an SDS are output on src.
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_rx #(
    parameter logic [22:0] SEED = 23'h1DBFBC,
    parameter int          N_TS = 8
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          snk_valid,
    input  wire [3:0]    snk_header,
    input  wire [127:0]  snk_data,
    input  wire          snk_sync,        // SYNC block flagged by the aligner
    output wire          src_valid,
    output wire [127:0]  src_data,
    output logic         rx_tseq,
    output logic         rx_ts1,
    output logic         rx_ts2,
    output wire          rx_sync,
    output wire          rx_sds,
    output logic         tseq,
    output logic         ts1,
    output logic         ts2,
    output logic         unknown,
    output logic [7:0]   link_config,
    output logic         data_stream,
    output wire  [22:0]  lfsr
);
    `include "usb3_g2_block.vh"

    wire       control = (snk_header == G2_BH_CONTROL);
    wire [7:0] sym0    = snk_data[7:0];
    wire       is_sync = control && snk_sync;
    wire       is_sds  = control && (sym0 == G2_SDS);

    logic        d_init, d_adv;
    logic [15:0] d_scr;
    always_comb begin
        d_init = 1'b0; d_adv = 1'b0; d_scr = '0;
        if (control) begin
            if (is_sync)     d_init = snk_valid;
            else if (is_sds) d_adv  = 1'b1;
            else begin       d_adv  = 1'b1; d_scr = 16'hFFFE; end
        end else begin
            d_adv = 1'b1; d_scr = 16'hFFFF;
        end
    end

    wire [127:0] dso;
    usb3_g2_scrambler #(.NBYTES(16), .PER_BYTE_ADVANCE(0), .SEED(SEED)) u_dscr (
        .clk, .rst, .ce(snk_valid), .init(d_init), .advance({15'd0, d_adv}),
        .scramble(d_scr), .i(snk_data), .o(dso), .state(lfsr));

    // Descrambled block (registered)
    logic         valid, ctl, sync, sds;
    logic [127:0] o;
    always_ff @(posedge clk) begin
        if (rst) begin
            valid <= 1'b0; ctl <= 1'b0; sync <= 1'b0; sds <= 1'b0; o <= '0; data_stream <= 1'b0;
        end else begin
            valid <= snk_valid;
            ctl   <= control;
            sync  <= is_sync;
            sds   <= is_sds;
            o     <= dso;
            if (valid && ctl) data_stream <= sds;
        end
    end
    assign src_valid = valid && !ctl && data_stream;
    assign src_data  = o;
    assign rx_sync   = valid && sync;
    assign rx_sds    = valid && sds;

    // Training Sequences detection (Symbols 0-3, 6-13 = id, 4 = 0, 5 = 0 for TSEQ)
    function automatic logic ts_match(input logic [127:0] b, input logic [7:0] id, input logic with_lc);
        logic m;
        m = (b[39:32] == 8'h00);
        if (!with_lc) m &= (b[47:40] == 8'h00);
        for (int i = 0; i < 14; i++)
            if (i < 4 || i >= 6) m &= (b[8*i +: 8] == id);
        return m;
    endfunction
    wire m_tseq = ts_match(o, G2_TSEQ, 1'b0);
    wire m_ts1  = ts_match(o, G2_TS1,  1'b1);
    wire m_ts2  = ts_match(o, G2_TS2,  1'b1);
    wire os_ok  = valid && ctl && !sync && !sds;

    localparam int CW = (N_TS > 1) ? $clog2(N_TS) : 1;
    logic [CW-1:0] c_tseq, c_ts1, c_ts2;
    logic          valid_d, sync_d;
    logic [7:0]    lc_d;
    always_ff @(posedge clk) begin
        if (rst) begin
            {tseq, ts1, ts2, rx_tseq, rx_ts1, rx_ts2, unknown} <= '0;
            {c_tseq, c_ts1, c_ts2} <= '0;
            valid_d <= 1'b0; sync_d <= 1'b0; lc_d <= '0; link_config <= '0;
        end else begin
            valid_d <= valid;
            sync_d  <= sync;
            lc_d    <= o[47:40];
            tseq    <= os_ok && m_tseq;
            ts1     <= os_ok && m_ts1;
            ts2     <= os_ok && m_ts2;
            unknown <= os_ok && !(m_tseq || m_ts1 || m_ts2);
            rx_tseq <= 1'b0; rx_ts1 <= 1'b0; rx_ts2 <= 1'b0;
            if (tseq) begin
                if (c_tseq == CW'(N_TS - 1)) begin c_tseq <= '0; rx_tseq <= 1'b1; end
                else c_tseq <= c_tseq + 1'b1;
            end else if (valid_d && !sync_d) c_tseq <= '0;
            if (ts1) begin
                if (c_ts1 == CW'(N_TS - 1)) begin c_ts1 <= '0; rx_ts1 <= 1'b1; end
                else c_ts1 <= c_ts1 + 1'b1;
                link_config <= lc_d;
            end else if (valid_d && !sync_d) c_ts1 <= '0;
            if (ts2) begin
                if (c_ts2 == CW'(N_TS - 1)) begin c_ts2 <= '0; rx_ts2 <= 1'b1; end
                else c_ts2 <= c_ts2 + 1'b1;
                link_config <= lc_d;
            end else if (valid_d && !sync_d) c_ts2 <= '0;
        end
    end
endmodule

`default_nettype wire
