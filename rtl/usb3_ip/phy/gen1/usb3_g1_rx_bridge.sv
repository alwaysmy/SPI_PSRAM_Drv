// RX elastic buffer for the GTP RX buffer bypass architecture.
//
// The GTP RX datapath runs on RXUSRCLK2, derived from the recovered clock
// (remote transmitter: SSC down-spread up to -5000 ppm plus +/-300 ppm). The
// PIPE controller runs on pipe_clk (local TX clock). This module carries the
// native RX words (DATA/K/NIT/DIS plus per-word byte-alignment) across with a
// small dual-clock FIFO and rate-matches the way a PIPE PHY elastic buffer
// does, on SKP symbols:
//
//  * Write side (rx_clk): a word that is entirely SKP (K28.1 x4, 3C3C3C3C/K=F)
//    is dropped while the FIFO is above HIGH. Other words are never dropped
//    except after an overflow: a write into a full FIFO is refused, reported
//    (overflow_sticky) and input is discarded until the level is back at the
//    centre, so the bridge recovers its full margin in one step.
//  * Read side (pipe_clk): while the input stream is running and the FIFO is
//    below LOW, a synthetic SKP word is presented instead of reading. The
//    controller's descrambler (usb3_g1_descramble.v step 1) removes SKP symbols
//    wherever they occur before descrambling, framing and ordered-set
//    detection, so an inserted SKP word is transparent to it.
//  * When the input stops (electrical idle, end of a burst) the remaining
//    words are drained to empty without insertion, then the reader waits for
//    the FIFO to refill to its centre. Only an empty FIFO while the input is
//    still running counts as an underflow (underflow_sticky).
//
// Depth is 32 words (centre 16): about 130 ns of added receive latency, far
// below the 3 us tPENDING_HP link timer. The dominant direction (remote slower
// because of down-spread SSC) is handled by insertion at any word boundary,
// so it does not depend on SKP placement, including during TSEQ (which has no
// SKP). The opposite direction (remote faster by at most ~600 ppm) relies on
// pure SKP words; if the remote never sends them, a TSEQ-length burst can
// overflow, which drops TSEQ words only (reported).
//
// Reset: rx_rst asserts asynchronously and both sides release synchronously.

`timescale 1ns / 1ps
`default_nettype none

module usb3_g1_rx_bridge #(
    parameter integer AW = 5                 // 32 words
) (
    // RX recovered domain
    input  wire        rx_clk,
    input  wire        rx_rst,               // async, active high
    input  wire        rx_in_valid,          // RX ready and not electrically idle
    input  wire [31:0] rx_data,
    input  wire [3:0]  rx_charisk,
    input  wire [3:0]  rx_notintable,
    input  wire [3:0]  rx_disperr,
    input  wire        rx_byteisaligned,

    // PIPE domain
    input  wire        pipe_clk,
    output reg  [31:0] pipe_data,
    output reg  [3:0]  pipe_charisk,
    output reg  [3:0]  pipe_notintable,
    output reg  [3:0]  pipe_disperr,
    output reg         pipe_byteisaligned,
    output reg         pipe_word_valid,      // a word is presented this cycle
    output reg  [1:0]  pipe_clkcorcnt,       // PIPE RxStatus: 01 SKP removed, 11 SKP added

    // diagnostics (sticky; overflow in rx_clk, underflow in pipe_clk domain)
    output reg         overflow_sticky,
    output reg         underflow_sticky,
    // read-only pipe_clk observations: FIFO level seen by the reader, primed,
    // input-stream running, and saturating SKP insert/drop/primed-entry counts
    output wire [AW:0] obs_rd_level,
    output wire        obs_primed,
    output wire        obs_wr_running,
    output reg  [7:0]  obs_inserts,
    output reg  [7:0]  obs_drops,
    output reg  [7:0]  obs_primes
);
    localparam integer DEPTH  = 1 << AW;
    localparam integer CENTRE = DEPTH / 2;
    localparam integer HIGH   = CENTRE + 4;
    localparam integer LOW    = CENTRE - 4;
    localparam integer W      = 32 + 4 + 4 + 4 + 1;

    function automatic [AW:0] bin2gray(input [AW:0] b);
        bin2gray = b ^ (b >> 1);
    endfunction
    function automatic [AW:0] gray2bin(input [AW:0] g);
        integer i;
        begin
            gray2bin[AW] = g[AW];
            for (i = AW - 1; i >= 0; i = i - 1)
                gray2bin[i] = gray2bin[i + 1] ^ g[i];
        end
    endfunction

    (* ram_style = "distributed" *) reg [W-1:0] mem [0:DEPTH-1];

    // ------------------------------------------------------------------
    // Resets: asynchronous assert, synchronous release in each domain.
    // ------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] wr_rst_sync;
    always @(posedge rx_clk or posedge rx_rst)
        if (rx_rst) wr_rst_sync <= 2'b11;
        else        wr_rst_sync <= {wr_rst_sync[0], 1'b0};
    wire wr_rst = wr_rst_sync[1];

    (* ASYNC_REG = "TRUE" *) reg [1:0] rd_rst_sync;
    always @(posedge pipe_clk or posedge rx_rst)
        if (rx_rst) rd_rst_sync <= 2'b11;
        else        rd_rst_sync <= {rd_rst_sync[0], 1'b0};
    wire rd_rst = rd_rst_sync[1];

    // ------------------------------------------------------------------
    // Write side (rx_clk)
    // Each pointer is a single Gray register; its binary value is decoded
    // from it, so the value a domain uses and the value it publishes can
    // never differ. Board capture 2026-10-29 (token 6fec19c7): with the RX
    // clock running, RX not idle and the bridge out of reset for the whole
    // Polling.Active window, the writer never wrote (overflow sticky already
    // set, input never running) while the reader never primed. Writer "full"
    // and reader "below centre" at once is only possible when a binary
    // pointer copy disagrees with its Gray copy (inference for the trigger:
    // a runt edge of the ungated RX PLL clock around an RX re-capture).
    // With one register per pointer every state is consistent: a high level
    // primes the reader and drains normally.
    // ------------------------------------------------------------------
    reg  [AW:0] wr_gray;
    wire [AW:0] wr_bin = gray2bin(wr_gray);
    reg  [AW:0] rd_gray;
    (* ASYNC_REG = "TRUE" *) reg [AW:0] rd_gray_w1, rd_gray_w2;
    wire [AW:0] wr_level = wr_bin - gray2bin(rd_gray_w2);
    wire        skp_word = (rx_charisk == 4'hF) && (rx_data == 32'h3C3C3C3C) &&
                           (rx_notintable == 4'h0) && (rx_disperr == 4'h0);
    reg         drop_tog;
    // After an overflow the writer drops input until the level is back at the
    // centre, so the reader regains full margin at once instead of the FIFO
    // staying pinned at full with single-word holes. Data is lost only inside
    // that one window; pointers keep advancing one step at a time.
    reg         ovf_recentre;

    always @(posedge rx_clk) begin
        if (wr_rst) begin
            wr_gray         <= {(AW+1){1'b0}};
            rd_gray_w1      <= {(AW+1){1'b0}};
            rd_gray_w2      <= {(AW+1){1'b0}};
            overflow_sticky <= 1'b0;
            drop_tog        <= 1'b0;
            ovf_recentre    <= 1'b0;
        end else begin
            rd_gray_w1 <= rd_gray;
            rd_gray_w2 <= rd_gray_w1;
            if (rx_in_valid) begin
                if (ovf_recentre) begin
                    if (wr_level <= CENTRE)
                        ovf_recentre <= 1'b0;              // resume on the next word
                end else if (skp_word && (wr_level > HIGH)) begin
                    drop_tog <= ~drop_tog;                 // one SKP word removed
                end else if (wr_level >= DEPTH - 1) begin
                    overflow_sticky <= 1'b1;               // never overwrite unread data
                    ovf_recentre    <= 1'b1;
                end else begin
                    mem[wr_bin[AW-1:0]] <= {rx_data, rx_charisk, rx_notintable,
                                            rx_disperr, rx_byteisaligned};
                    wr_gray <= bin2gray(wr_bin + 1'b1);
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Read side (pipe_clk)
    // ------------------------------------------------------------------
    wire [AW:0] rd_bin = gray2bin(rd_gray);   // single pointer register (see write side)
    (* ASYNC_REG = "TRUE" *) reg [AW:0] wr_gray_r1, wr_gray_r2;
    reg  [AW:0] wr_gray_r3;
    wire [AW:0] rd_level = gray2bin(wr_gray_r2) - rd_bin;
    reg         primed;
    reg  [2:0]  wr_quiet;          // pipe cycles without a write-pointer change
    wire        wr_running = (wr_quiet != 3'd7);
    (* ASYNC_REG = "TRUE" *) reg [2:0] drop_s;
    assign obs_rd_level   = rd_level;
    assign obs_primed     = primed;
    assign obs_wr_running = wr_running;

    always @(posedge pipe_clk) begin
        if (rd_rst) begin
            rd_gray            <= {(AW+1){1'b0}};
            wr_gray_r1         <= {(AW+1){1'b0}};
            wr_gray_r2         <= {(AW+1){1'b0}};
            wr_gray_r3         <= {(AW+1){1'b0}};
            wr_quiet           <= 3'd7;
            primed             <= 1'b0;
            pipe_word_valid    <= 1'b0;
            underflow_sticky   <= 1'b0;
            pipe_data          <= 32'h0;
            pipe_charisk       <= 4'h0;
            pipe_notintable    <= 4'h0;
            pipe_disperr       <= 4'h0;
            pipe_byteisaligned <= 1'b0;
            pipe_clkcorcnt     <= 2'b00;
            drop_s             <= 3'b000;
            obs_inserts        <= 8'd0;
            obs_drops          <= 8'd0;
            obs_primes         <= 8'd0;
        end else begin
            wr_gray_r1     <= wr_gray;
            wr_gray_r2     <= wr_gray_r1;
            wr_gray_r3     <= wr_gray_r2;
            // a running remote writes every rx_clk (~every pipe_clk); 7 quiet
            // pipe cycles mean the input stream has stopped
            if (wr_gray_r2 != wr_gray_r3) wr_quiet <= 3'd0;
            else if (wr_quiet != 3'd7)    wr_quiet <= wr_quiet + 3'd1;
            drop_s         <= {drop_s[1:0], drop_tog};
            pipe_clkcorcnt <= (drop_s[2] ^ drop_s[1]) ? 2'b01 : 2'b00;
            if ((drop_s[2] ^ drop_s[1]) && obs_drops != 8'hFF) obs_drops <= obs_drops + 8'd1;

            if (!primed) begin
                pipe_word_valid <= 1'b0;
                if (rd_level >= CENTRE) begin
                    primed <= 1'b1;
                    if (obs_primes != 8'hFF) obs_primes <= obs_primes + 8'd1;
                end
            end else if (rd_level == {(AW+1){1'b0}}) begin
                // drained: stream stopped (normal) or a sustained deficit
                pipe_word_valid <= 1'b0;
                primed          <= 1'b0;
                if (wr_running)
                    underflow_sticky <= 1'b1;
            end else if (wr_running && rd_level < LOW) begin
                // remote slower: insert one SKP word, do not read
                {pipe_data, pipe_charisk, pipe_notintable, pipe_disperr,
                 pipe_byteisaligned} <= {32'h3C3C3C3C, 4'hF, 4'h0, 4'h0, 1'b1};
                pipe_word_valid <= 1'b1;
                pipe_clkcorcnt  <= 2'b11;
                if (obs_inserts != 8'hFF) obs_inserts <= obs_inserts + 8'd1;
            end else begin
                {pipe_data, pipe_charisk, pipe_notintable, pipe_disperr,
                 pipe_byteisaligned} <= mem[rd_bin[AW-1:0]];
                rd_gray         <= bin2gray(rd_bin + 1'b1);
                pipe_word_valid <= 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
