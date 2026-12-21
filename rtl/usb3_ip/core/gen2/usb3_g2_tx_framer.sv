// USB 3.2 Gen 2 TX packet framer (7.2.1, 7.2.1.2.3): Link Layer word pairs
// (Symbol 0 on data[7:0], K Symbols on ctrl, framing Ordered Sets on word
// boundaries) to transmission unit bytes (8 per entry). Rewritten from
// usb3_pipe (enjoy-digital, BSD-2) Gen2TXFramer (nwords=2).
//
// Gen 1 K Symbols become Gen 2 framing bytes; Header Packets whose DW0 Type is
// DP become non-deferred DPHs (DPHSTART = DPHP x3, EPF) followed by two Length
// Field Replicas; bytes after DPPEND/DPPABORT are removed. Units: Header
// Packet, Link Command, DPH with its DPP (no spacing allowed between them).
// One word per cycle, two in the DPP data words (8 bytes per cycle).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_tx_framer (
    input  wire         clk,
    input  wire         rst,
    input  wire         snk_valid,
    output wire         snk_ready,
    input  wire [63:0]  snk_data,
    input  wire [7:0]   snk_ctrl,
    input  wire [1:0]   snk_words,
    output logic        src_valid,
    input  wire         src_ready,
    output logic [63:0] src_data,
    output logic [3:0]  src_bytes,
    output logic        src_last
);
    `include "usb3_g2_framing.vh"

    localparam logic [7:0] K_SHP = 8'hFB, K_SDP = 8'h5C, K_EDB = 8'h7C, K_END = 8'hFD,
                           K_SLC = 8'hFE, K_EPF = 8'hF7;
    localparam logic [4:0] TYPE_DP = 5'h08;

    // Word decodes stored with the words: HPSTART, LCSTART, EPF per byte,
    // Symbol 0 EDB, DW0 Type DP, data word.
    function automatic logic [8:0] decode(input logic [31:0] d, input logic [3:0] c);
        logic [8:0] f;
        f[0] = (c == 4'b1111) && (d[7:0] == K_SHP);
        f[1] = (c == 4'b1111) && (d[7:0] == K_SLC);
        for (int j = 0; j < 4; j++) f[2 + j] = c[j] && (d[8*j +: 8] == K_EPF);
        f[6] = (d[7:0] == K_EDB);
        f[7] = (d[4:0] == TYPE_DP);
        f[8] = (c == 4'b0000);
        return f;
    endfunction

    function automatic logic [7:0] k2g(input logic [7:0] b);
        case (b)
            K_SHP: return G2_SHP;
            K_SDP: return G2_SDP;
            K_EDB: return G2_EDB;
            K_END: return G2_END;
            K_SLC: return G2_SLC;
            K_EPF: return G2_EPF;
            default: return b;
        endcase
    endfunction
    function automatic logic [31:0] mapped(input logic [31:0] d, input logic [3:0] c, input logic dphp);
        logic [31:0] r;
        for (int j = 0; j < 4; j++) begin
            logic [7:0] b, k;
            b = d[8*j +: 8];
            k = k2g(b);
            if (j < 3 && dphp && b == K_SHP) k = G2_DPHP;
            r[8*j +: 8] = c[j] ? k : b;
        end
        return r;
    endfunction

    // ------------------------------------------------------------------
    // Words window
    // ------------------------------------------------------------------
    wire [1:0]  n;
    wire [31:0] w0, w1;
    wire [3:0]  c0, c1;
    wire [8:0]  f0, f1;
    logic [1:0] consume;
    usb3_g2_words_window #(.NF(9)) u_win (
        .clk, .rst, .snk_valid, .snk_ready, .snk_data, .snk_ctrl, .snk_words,
        .snk_f0(decode(snk_data[31:0], snk_ctrl[3:0])),
        .snk_f1(decode(snk_data[63:32], snk_ctrl[7:4])),
        .n, .w0, .w1, .c0, .c1, .f0, .f1, .consume);

    wire       valid0  = (n != 2'd0);
    wire       hpstart = f0[0];
    wire       lcstart = f0[1];
    wire [3:0] epf     = f0[5:2];
    wire       edb0    = f0[6];
    wire       type_dp = f0[7];
    wire [2:0] epf_bytes = epf[0] ? 3'd1 : epf[1] ? 3'd2 : epf[2] ? 3'd3 : 3'd4;
    wire       dpp_two = (n >= 2'd2) && f0[8] && f1[8];

    // ------------------------------------------------------------------
    // Words -> chunks (4 bytes; 8 in the DPP data; last chunk 1-4 bytes)
    // ------------------------------------------------------------------
    logic        ch_valid, ch_ready, ch_last;
    logic [63:0] ch_data;
    logic [3:0]  ch_bytes;
    logic        ready0, two;

    typedef enum logic [2:0] {S_IDLE, S_LC, S_HP_START, S_HP, S_REPLICA, S_DPP_START, S_DPP} st_t;
    st_t st;
    logic        is_dph;
    logic [15:0] dph_len;
    logic [2:0]  hn;
    logic [31:0] word0;
    logic [3:0]  word0_c;

    always_comb begin
        ch_valid = 1'b0; ch_data = '0; ch_bytes = 4'd4; ch_last = 1'b0;
        ready0   = 1'b0; two = 1'b0;
        case (st)
        S_IDLE: if (valid0) begin
            if (hpstart)      ready0 = 1'b1;
            else if (lcstart) begin
                ch_valid = 1'b1; ch_data = {32'd0, mapped(w0, c0, 1'b0)}; ready0 = ch_ready;
            end else          ready0 = 1'b1;   // unexpected word: dropped
        end
        S_LC: begin
            ch_valid = valid0; ch_data = {32'd0, w0}; ch_last = 1'b1; ready0 = ch_ready;
        end
        S_HP_START: if (valid0) begin
            ch_valid = 1'b1; ch_data = {32'd0, mapped(word0, word0_c, type_dp)};
        end
        S_HP: begin
            ch_valid = valid0; ch_data = {32'd0, w0}; ch_last = (hn == 3'd4) && !is_dph;
            ready0 = ch_ready;
        end
        S_REPLICA: begin
            ch_valid = 1'b1; ch_data = {32'd0, dph_len, dph_len};
        end
        S_DPP_START: begin
            ch_valid = valid0; ch_data = {32'd0, mapped(w0, c0, 1'b0)}; ch_last = edb0;
            ready0 = ch_ready;
        end
        S_DPP: begin
            ch_valid = valid0;
            ch_data  = {w1, mapped(w0, c0, 1'b0)};
            if (dpp_two) begin
                ch_bytes = 4'd8; two = ch_ready;
            end else begin
                ch_bytes = 4'(epf_bytes); ch_last = (epf != 4'd0); ready0 = ch_ready;
            end
        end
        default: ;
        endcase
        consume = two ? 2'd2 : (valid0 && ready0) ? 2'd1 : 2'd0;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; is_dph <= 1'b0; dph_len <= '0; hn <= '0; word0 <= '0; word0_c <= '0;
        end else begin
            case (st)
            S_IDLE: if (valid0) begin
                if (hpstart) begin word0 <= w0; word0_c <= c0; st <= S_HP_START; end
                else if (lcstart && ch_ready) st <= S_LC;
            end
            S_LC: if (valid0 && ch_ready) st <= S_IDLE;
            S_HP_START: if (valid0 && ch_ready) begin
                is_dph <= type_dp; hn <= 3'd1; st <= S_HP;
            end
            S_HP: if (valid0 && ch_ready) begin
                hn <= hn + 1'b1;
                if (hn == 3'd2) dph_len <= w0[31:16];       // DW1 Data Length
                if (hn == 3'd4) st <= is_dph ? S_REPLICA : S_IDLE;
            end
            S_REPLICA: if (ch_ready) st <= S_DPP_START;
            S_DPP_START: if (valid0 && ch_ready) st <= edb0 ? S_IDLE : S_DPP;
            S_DPP: if (valid0 && ch_ready && !dpp_two && epf != 4'd0) st <= S_IDLE;
            default: st <= S_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Chunk buffer (PipeValid then PipeReady), then 4-byte chunks paired
    // into 8-byte entries (8-byte chunks are never last)
    // ------------------------------------------------------------------
    // PipeValid
    logic        pv_valid, pv_last;
    logic [63:0] pv_data;
    logic [3:0]  pv_bytes;
    wire         pv_ready;
    assign ch_ready = !pv_valid || pv_ready;
    always_ff @(posedge clk) begin
        if (rst) begin
            pv_valid <= 1'b0; pv_last <= 1'b0; pv_data <= '0; pv_bytes <= '0;
        end else if (!pv_valid || pv_ready) begin
            pv_valid <= ch_valid; pv_last <= ch_last; pv_data <= ch_data; pv_bytes <= ch_bytes;
        end
    end
    // PipeReady
    logic        pr_full, pr_last_d;
    logic [63:0] pr_data_d;
    logic [3:0]  pr_bytes_d;
    wire         ck_ready;
    assign pv_ready = !pr_full;
    wire         ck_valid = pr_full ? 1'b1       : pv_valid;
    wire         ck_last  = pr_full ? pr_last_d  : pv_last;
    wire  [63:0] ck_data  = pr_full ? pr_data_d  : pv_data;
    wire  [3:0]  ck_bytes = pr_full ? pr_bytes_d : pv_bytes;
    always_ff @(posedge clk) begin
        if (rst) pr_full <= 1'b0;
        else if (pv_valid && !ck_ready) pr_full <= 1'b1;
        else if (ck_ready)              pr_full <= 1'b0;
        if (!pr_full) begin pr_last_d <= pv_last; pr_data_d <= pv_data; pr_bytes_d <= pv_bytes; end
    end

    logic [31:0] held;
    logic        held_v;
    wire         wide = (ck_bytes == 4'd8);
    logic        ck_rdy;
    always_comb begin
        src_valid = 1'b0; src_data = ck_data; src_bytes = ck_bytes; src_last = ck_last; ck_rdy = 1'b0;
        if (!held_v) begin
            if (wide || ck_last) begin
                src_valid = ck_valid; ck_rdy = src_ready;
            end else begin
                ck_rdy = 1'b1;
            end
        end else begin
            src_valid = ck_valid;
            src_data  = {ck_data[31:0], held};
            src_bytes = wide ? 4'd8 : (4'd4 + ck_bytes);
            ck_rdy    = src_ready;
        end
    end
    assign ck_ready = ck_rdy;
    always_ff @(posedge clk) begin
        if (rst) begin
            held <= '0; held_v <= 1'b0;
        end else if (ck_valid && ck_rdy) begin
            if (held_v && wide)                    held <= ck_data[63:32];
            else if (!held_v && !ck_last && !wide) begin held <= ck_data[31:0]; held_v <= 1'b1; end
            else                                   held_v <= 1'b0;
        end
    end
endmodule

`default_nettype wire
