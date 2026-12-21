// USB 3.2 Gen 2 block transmitter (one block per cycle on src). Rewritten from
// usb3_pipe (enjoy-digital, BSD-2) Gen2TX, unregistered configuration (40-bit
// transceiver words: 3*40 <= 132).
//
// Controls (levels, one at a time): tx_tseq / tx_ts1 / tx_ts2 (Ordered Sets: a
// SYNC first, also on a TSEQ <-> TS1/TS2 change, then every SYNC_INTERVAL_TS
// TS1/TS2 or SYNC_INTERVAL_TSEQ TSEQ, 6.4.1.2.1) or tx_data (SDS then Data
// Blocks from snk; Logical Idle Data Blocks of 5Ah when snk has no data).
//
// TSEQ/TS1/TS2 blocks leave with their scrambled Symbols 14/15 (src_ts set):
// usb3_g2_tx_dc_balance applies the DC Balance Symbols (src_dc_reset: SDS and
// Data Blocks reset the running balance).
//
// SKP Ordered Sets (6.4.3.3): Y counts non-SKP blocks (reset while sending
// TSEQ), one SKP owed every SKP_INTERVAL blocks (2 max), inserted after SYNC,
// TS1, TS2, SDS, Logical Idle and the last Data Block of a packet (snk_last),
// never inside a packet. SYNC has priority over SKP.
//
// Scrambling (6.3.2.3): SYNC bypass + LFSR re-init; SKP bypass, no advance;
// SDS bypass + advance; Data Blocks scrambled; TS Symbol 0 bypass/advance,
// Symbols 1-15 scrambled.
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_tx #(
    parameter logic [22:0] SEED               = 23'h1DBFBC,
    parameter int          SKP_INTERVAL       = 40,
    parameter int          SYNC_INTERVAL_TS   = 32,
    parameter int          SYNC_INTERVAL_TSEQ = 16384
) (
    input  wire          clk,
    input  wire          rst,
    // controls
    input  wire          enable,
    input  wire          tx_tseq,
    input  wire          tx_ts1,
    input  wire          tx_ts2,
    input  wire          tx_data,
    input  wire [7:0]    link_config,   // TS1/TS2 Link Functionality (Table 6-6)
    output wire          tx_os,         // TSEQ/TS1/TS2 sent (pulse)
    output wire          tx_idle,       // Logical Idle Data Block sent (pulse)
    output wire          tx_skp,        // SKP Ordered Set sent (pulse)
    output wire          skp_pending,   // SKP Ordered Set(s) scheduled
    output wire          tx_data_blk,   // Data Block with snk data sent (pulse)
    // Data Blocks in
    input  wire          snk_valid,
    output logic         snk_ready,
    input  wire          snk_last,
    input  wire [127:0]  snk_data,
    // blocks out
    output wire          src_valid,
    input  wire          src_ready,
    output logic [3:0]   src_header,
    output logic [191:0] src_data,
    output logic         src_skp,
    output logic         src_ts,
    output logic         src_dc_reset
);
    `include "usb3_g2_block.vh"
    `include "usb3_g2_framing.vh"

    localparam int SYNC_MAX = (SYNC_INTERVAL_TS > SYNC_INTERVAL_TSEQ) ? SYNC_INTERVAL_TS : SYNC_INTERVAL_TSEQ;
    localparam int SCW = $clog2(SYNC_MAX);
    localparam int YW  = $clog2(SKP_INTERVAL);

    // ------------------------------------------------------------------
    // Block selection
    // ------------------------------------------------------------------
    wire os = tx_tseq | tx_ts1 | tx_ts2;
    logic [SCW-1:0] sync_count;
    logic           sync_zero;
    wire  [SCW-1:0] sync_period = tx_tseq ? SCW'(SYNC_INTERVAL_TSEQ - 1) : SCW'(SYNC_INTERVAL_TS - 1);
    logic [YW-1:0]  y;
    logic [1:0]     skp_pend;
    logic           skp_allowed, skp_go, sds_sent;

    logic sel_sync, sel_skp, sel_sds, sel_data, sel_ts;
    always_comb begin
        {sel_sync, sel_skp, sel_sds, sel_data, sel_ts} = '0;
        if (enable) begin
            if (os && sync_zero)  sel_sync = 1'b1;
            else if (skp_go)      sel_skp  = 1'b1;
            else if (tx_data) begin
                if (!sds_sent)    sel_sds  = 1'b1;
                else              sel_data = 1'b1;
            end
            else if (os)          sel_ts   = 1'b1;
        end
    end

    wire [7:0]   ts_id      = tx_tseq ? G2_TSEQ : tx_ts1 ? G2_TS1 : G2_TS2;
    wire [127:0] ts_payload = {{10{ts_id}}, (tx_tseq ? 8'h00 : link_config), 8'h00, {4{ts_id}}};
    wire         idle       = sel_data && !snk_valid;

    logic         blk_valid, blk_advance, blk_sync;
    logic [15:0]  blk_scramble;
    logic [127:0] blk_data;
    always_comb begin
        blk_valid    = sel_sync | sel_skp | sel_sds | sel_data | sel_ts;
        src_header   = G2_BH_CONTROL;
        blk_data     = '0;
        blk_advance  = 1'b0;
        blk_scramble = '0;
        blk_sync     = 1'b0;
        snk_ready    = 1'b0;
        if (sel_sync) begin
            blk_data = G2_SYNC_BITS[131:4];
            blk_sync = 1'b1;
        end else if (sel_skp) begin
            // bypass, no advance
        end else if (sel_sds) begin
            blk_data    = {{12{8'h55}}, {4{G2_SDS}}};
            blk_advance = 1'b1;
        end else if (sel_data) begin
            src_header   = G2_BH_DATA;
            blk_data     = idle ? G2_IDLE_BLOCK : snk_data;
            blk_advance  = 1'b1;
            blk_scramble = 16'hFFFF;
            snk_ready    = src_ready;
        end else if (sel_ts) begin
            blk_data     = ts_payload;
            blk_advance  = 1'b1;
            blk_scramble = 16'hFFFE;
        end
    end

    assign src_valid    = blk_valid;
    assign src_skp      = sel_skp;
    assign src_ts       = sel_ts;
    assign src_dc_reset = sel_sds | sel_data;
    assign tx_os        = sel_ts && src_ready;
    assign tx_idle      = idle && src_ready;
    assign skp_pending  = (skp_pend != 2'd0);
    assign tx_skp       = sel_skp && src_ready;
    assign tx_data_blk  = sel_data && !idle && src_ready;

    // ------------------------------------------------------------------
    // Scrambling / output
    // ------------------------------------------------------------------
    wire [127:0] scr_o;
    wire [22:0]  lfsr;
    usb3_g2_scrambler #(.NBYTES(16), .PER_BYTE_ADVANCE(0), .SEED(SEED)) u_scr (
        .clk, .rst,
        .ce      (blk_valid && src_ready),
        .init    (blk_valid && blk_sync && src_ready),
        .advance ({15'd0, blk_advance}),
        .scramble(blk_scramble),
        .i       (blk_data),
        .o       (scr_o),
        .state   (lfsr)
    );
    // SKP Ordered Set (Table 6-13): 20 SKP, SKPEND, LFSR Symbols
    // (Bit[7] = ~LFSR[22], Bit[6:0] = LFSR[22:16], LFSR[15:8], LFSR[7:0]).
    always_comb begin
        if (sel_skp)
            src_data = {lfsr[7:0], lfsr[15:8], ~lfsr[22], lfsr[22:16], G2_SKPEND,
                        {G2_SKP_TX_SYMBOLS{G2_SKP}}};
        else
            src_data = {64'd0, scr_o};
    end

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------
    wire take = blk_valid && src_ready;
    logic [1:0] skp_next;
    logic       allowed_next;
    always_comb begin
        skp_next     = skp_pend;
        allowed_next = skp_allowed;
        if (!enable) begin
            skp_next     = 2'd0;
            allowed_next = 1'b0;
        end else if (take) begin
            if (!sel_skp) begin
                if (!(tx_tseq && !tx_data) && (y == YW'(SKP_INTERVAL - 1)) && (skp_pend != 2'd2))
                    skp_next = skp_pend + 2'd1;
                allowed_next = sel_sync | sel_sds | (sel_ts & ~tx_tseq) | idle | (sel_data & snk_last);
            end else begin
                skp_next = skp_pend - 2'd1;
            end
        end
    end

    logic tseq_d, enable_d;
    always_ff @(posedge clk) begin
        if (rst) begin
            skp_pend <= '0; skp_allowed <= 1'b0; skp_go <= 1'b0;
            sync_count <= '0; sync_zero <= 1'b1; y <= '0; sds_sent <= 1'b0;
            tseq_d <= 1'b0; enable_d <= 1'b0;
        end else begin
            skp_pend    <= skp_next;
            skp_allowed <= allowed_next;
            skp_go      <= (skp_next != 2'd0) && allowed_next;

            if (!enable) begin
                sync_count <= '0;
                sync_zero  <= 1'b1;
                y          <= '0;
                sds_sent   <= 1'b0;
            end else if (take) begin
                if (sel_ts) begin
                    if (sync_count == sync_period) begin
                        sync_count <= '0;
                        sync_zero  <= 1'b1;
                    end else begin
                        sync_count <= sync_count + 1'b1;
                        sync_zero  <= 1'b0;
                    end
                end else if (sel_sync) begin
                    sync_count <= SCW'(1);
                    sync_zero  <= 1'b0;
                end
                if (!sel_skp) begin
                    if (tx_tseq && !tx_data)                y <= '0;
                    else if (y == YW'(SKP_INTERVAL - 1))   y <= '0;
                    else                                   y <= y + 1'b1;
                end
                if (sel_sds)                 sds_sent <= 1'b1;
                else if (sel_sync || sel_ts) sds_sent <= 1'b0;
            end
            if (!tx_data && !os) sds_sent <= 1'b0;

            // SYNC first on a TSEQ <-> TS1/TS2 change (the SYNC periods differ).
            tseq_d   <= tx_tseq;
            enable_d <= enable;
            if (enable && enable_d && (tx_tseq != tseq_d)) begin
                sync_count <= '0;
                sync_zero  <= 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
