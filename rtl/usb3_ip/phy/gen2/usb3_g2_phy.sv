// USB 3.2 Gen 2 (Gen 2x1, 10 Gb/s) PHY, vendor independent part: 128b/132b
// block coding on raw DW-bit transceiver words, Training Sequences and the
// Idle Symbol handshake for the LTSSM. Rewritten from usb3_pipe (enjoy-digital,
// BSD-2) Gen2PIPE (data_width=40), PHY half; the packet framing half is
// core/gen2/usb3_g2_link_framing.sv.
//
// This is the Gen 2 counterpart of the GTP 8b/10b hard logic plus
// phy/gen1/usb3_g1_rx_bridge.sv: the controller side sees Data Block payloads.
//
// LTSSM side (link clock domain `clk`):
// - ts_tx_tseq/ts1/ts2 with ts_tx_enable: TSEQ/TS1/TS2 with SYNC (6.4.1.2.1);
//   ts_tx_done pulses every TSEQ_COUNT TSEQ (Polling.RxEQ, 7.5.4.7.2) or
//   TS_COUNT TS1/TS2 transmitted.
// - ts_rx_ts1/ts_rx_ts2: 8 consecutive TS1/TS2 received (Symbols 14/15
//   excluded, SYNC/SKP not interruptions, 7.5.4.8.2); ts_rx_ts2_reset /
//   _loopback from the last TS1/TS2 Link Functionality. Polarity is corrected
//   by the block aligner.
// - idle_handshake/tx_ready: SDS then Data Blocks (Logical Idle 5Ah, 7.2.3);
//   idle_handshake_done once a Logical Idle Data Block is received and one is
//   transmitted after it (7.5.4.10.2).
// Data Block side: blk_tx_* (tx domain, from the link framing; blk_tx_last ends
// a unit, SKP allowed after it; skp_pending asks the framing to close the
// block), blk_rx_* (rx domain, Data Blocks after an SDS; data_stream).
// Not implemented (as in the reference): Disable Scrambling, Gen 2 elastic
// buffer (the RX path runs in the recovered clock domain).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_phy #(
    parameter int DW         = 40,
    parameter int TSEQ_COUNT = 524288,
    parameter int TS_COUNT   = 16
) (
    // link clock domain (LTSSM controls)
    input  wire          clk,
    input  wire          rst,
    input  wire          ts_tx_enable,
    input  wire          ts_tx_tseq,
    input  wire          ts_tx_ts1,
    input  wire          ts_tx_ts2,
    input  wire          ts_tx_ts2_reset,
    input  wire          ts_tx_ts2_loopback,
    output wire          ts_tx_done,
    output wire          ts_rx_ts1,
    output wire          ts_rx_ts1_inv,
    output wire          ts_rx_ts2,
    output wire          ts_rx_ts2_reset,
    output wire          ts_rx_ts2_loopback,
    input  wire          idle_handshake,
    output wire          idle_handshake_done,
    input  wire          tx_ready,
    // transceiver TX and Data Blocks in (tx domain)
    input  wire          tx_clk,
    input  wire          tx_rst,
    output wire [DW-1:0] tx_data,
    input  wire          blk_tx_valid,
    output wire          blk_tx_ready,
    input  wire          blk_tx_last,
    input  wire [127:0]  blk_tx_data,
    output wire          skp_pending,
    // transceiver RX and Data Blocks out (rx domain)
    input  wire          rx_clk,
    input  wire          rx_rst,
    input  wire [DW-1:0] rx_data,
    output wire          blk_rx_valid,
    output wire [127:0]  blk_rx_data,
    output wire          data_stream,
    // RX status (rx domain, bring-up)
    output wire          rx_aligned,
    output wire          rx_locked,
    output wire          rx_polarity
);
    `include "usb3_g2_framing.vh"

    // ------------------------------------------------------------------
    // TX command: registered in clk, applied in tx once stable (2 samples)
    // ------------------------------------------------------------------
    logic [6:0] cmd;
    always_ff @(posedge clk) begin
        if (rst) cmd <= '0;
        else cmd <= {ts_tx_ts2_loopback, ts_tx_ts2_reset, idle_handshake | tx_ready,
                     ts_tx_enable & ts_tx_ts2, ts_tx_enable & ts_tx_ts1, ts_tx_enable & ts_tx_tseq,
                     ts_tx_enable | idle_handshake | tx_ready};
    end
    (* ASYNC_REG = "TRUE" *) logic [6:0] cmd_t1, cmd_tx;
    logic [6:0] cmd_tx_d, cmd_cur, cmd_cur_d;
    always_ff @(posedge tx_clk) begin
        if (tx_rst) begin
            {cmd_t1, cmd_tx, cmd_tx_d, cmd_cur, cmd_cur_d} <= '0;
        end else begin
            cmd_t1   <= cmd;
            cmd_tx   <= cmd_t1;
            cmd_tx_d <= cmd_tx;
            if (cmd_tx == cmd_tx_d) cmd_cur <= cmd_tx;
            cmd_cur_d <= cmd_cur;
        end
    end

    // ------------------------------------------------------------------
    // TX datapath (tx domain)
    // ------------------------------------------------------------------
    wire tx_os, tx_idle;
    usb3_g2_tx_datapath #(.DW(DW)) u_tx (
        .clk(tx_clk), .rst(tx_rst),
        .enable(cmd_cur[0]), .tx_tseq(cmd_cur[1]), .tx_ts1(cmd_cur[2]), .tx_ts2(cmd_cur[3]),
        .tx_data(cmd_cur[4]),
        .link_config({5'd0, cmd_cur[6], 1'b0, cmd_cur[5]}),   // Reset bit 0, Loopback bit 2 (Table 6-6)
        .tx_os, .tx_idle, .tx_skp(), .skp_pending, .tx_data_blk(),
        .snk_valid(blk_tx_valid), .snk_ready(blk_tx_ready), .snk_last(blk_tx_last),
        .snk_data(blk_tx_data),
        .src_valid(), .src_data(tx_data));

    // TSEQ/TS1/TS2 bursts: tx_done every TSEQ_COUNT TSEQ / TS_COUNT TS1/TS2;
    // the count restarts on a command change (as applied by usb3_g2_tx).
    localparam int CNTW = $clog2((TSEQ_COUNT > TS_COUNT) ? TSEQ_COUNT : TS_COUNT);
    logic [CNTW-1:0] tx_count;
    logic            tx_done;
    logic [6:0]      cmd_tx2_d;
    always_ff @(posedge tx_clk) begin
        if (tx_rst) begin
            tx_count <= '0; tx_done <= 1'b0; cmd_tx2_d <= '0;
        end else begin
            cmd_tx2_d <= cmd_cur;
            tx_done   <= 1'b0;
            if (cmd_cur != cmd_tx2_d) tx_count <= '0;
            else if (tx_os) begin
                if (tx_count == (cmd_cur[1] ? CNTW'(TSEQ_COUNT - 1) : CNTW'(TS_COUNT - 1))) begin
                    tx_count <= '0;
                    tx_done  <= 1'b1;
                end else tx_count <= tx_count + 1'b1;
            end
        end
    end
    cdc_pulse_sync u_ps_txdone (.iclk(tx_clk), .i(tx_done), .oclk(clk), .o(ts_tx_done));

    // ------------------------------------------------------------------
    // RX datapath (rx domain)
    // ------------------------------------------------------------------
    wire       rx_ts1, rx_ts2;
    wire [7:0] rx_lc;
    usb3_g2_rx_datapath #(.DW(DW)) u_rx (
        .clk(rx_clk), .rst(rx_rst), .snk_valid(1'b1), .snk_data(rx_data),
        .src_valid(blk_rx_valid), .src_data(blk_rx_data),
        .rx_tseq(), .rx_ts1, .rx_ts2, .rx_sync(), .rx_sds(),
        .aligned(rx_aligned), .locked(rx_locked), .polarity(rx_polarity),
        .data_stream, .link_config(rx_lc), .clear(1'b0),
        .cnt_blocks(), .cnt_header_errors(), .cnt_align_errors(), .cnt_sync(), .cnt_tseq(),
        .cnt_ts1(), .cnt_ts2(), .cnt_sds(), .cnt_skp(), .cnt_unknown());
    cdc_pulse_sync u_ps_ts1 (.iclk(rx_clk), .i(rx_ts1), .oclk(clk), .o(ts_rx_ts1));
    cdc_pulse_sync u_ps_ts2 (.iclk(rx_clk), .i(rx_ts2), .oclk(clk), .o(ts_rx_ts2));
    (* ASYNC_REG = "TRUE" *) logic [7:0] lc_s1, lc_s2;
    always_ff @(posedge clk) begin lc_s1 <= rx_lc; lc_s2 <= lc_s1; end
    assign ts_rx_ts1_inv      = 1'b0;
    assign ts_rx_ts2_reset    = lc_s2[0];
    assign ts_rx_ts2_loopback = lc_s2[2];

    // ------------------------------------------------------------------
    // Idle Symbol handshake (7.5.4.10.2)
    // ------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) logic en_r1, en_rx, en_t1, en_tx;
    logic rx_idle, tx_idle_seen;
    (* ASYNC_REG = "TRUE" *) logic rxi_t1, rxi_tx, rxi_s1, rxi_s2, txi_s1, txi_s2;
    always_ff @(posedge rx_clk) begin
        en_r1 <= idle_handshake; en_rx <= en_r1;
        if (rx_rst || !en_rx) rx_idle <= 1'b0;
        else if (blk_rx_valid && blk_rx_data == G2_IDLE_BLOCK) rx_idle <= 1'b1;
    end
    always_ff @(posedge tx_clk) begin
        en_t1 <= idle_handshake; en_tx <= en_t1;
        rxi_t1 <= rx_idle; rxi_tx <= rxi_t1;
        if (tx_rst || !en_tx) tx_idle_seen <= 1'b0;
        else if (rxi_tx && tx_idle) tx_idle_seen <= 1'b1;
    end
    always_ff @(posedge clk) begin
        rxi_s1 <= rx_idle;      rxi_s2 <= rxi_s1;
        txi_s1 <= tx_idle_seen; txi_s2 <= txi_s1;
    end
    assign idle_handshake_done = idle_handshake && rxi_s2 && txi_s2;
endmodule

`default_nettype wire
