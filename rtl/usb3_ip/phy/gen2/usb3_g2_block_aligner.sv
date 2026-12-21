// USB 3.2 Gen 2 RX block aligner (6.4.1.2.4): DW-bit transceiver words (bit 0
// received first) to 132-bit blocks. Rewritten from usb3_pipe (enjoy-digital,
// BSD-2) Gen2BlockAligner; cycle behaviour is identical (checked against the
// Migen-generated reference by tb_eq_g2_aligner).
//
// - Unaligned: the 132-bit SYNC block is searched at the DW bit offsets of each
//   new word. An inverted SYNC (6.4.2.2) toggles the RX polarity; the search
//   resumes once the window is refilled, the next SYNC aligns.
// - Aligned: blocks are extracted at the alignment; an SDS moves to Locked. A
//   SYNC with a different alignment realigns (error pulse).
// - Locked: blocks are extracted at the alignment.
// In Aligned/Locked an undefined Block Header (2+ bits from 0011b/1100b) drops
// to Unaligned (error pulse); single bit errors are corrected (header_error).
// SKP Ordered Sets (control block starting with SKP or SKPEND, 0 to 36 SKP
// Symbols in Dwords of 4) are consumed, not output: skp pulses with the
// received LFSR state and SKP count.
//
// Structure: the last words are kept in a window and blocks are read at a
// one-hot bit pointer in R = 2**ceil(log2(DW+24)) positions. Per position
// decodes are registered with the window and shifted with it. One pointer
// vector per context (block, SKP Ordered Set continued after 4*M*(k+1) SKP
// Symbols); each position is set from the previous cycle's positions, so a
// dropped pointer bit is an alignment loss. Outputs are registered (4 cycles).
//
// Known approximations (as in the reference): a SYNC with a different
// alignment received during a SKP Ordered Set does not realign (the next SYNC
// does); the 2 blocks following a realigning SYNC are taken as 132-bit blocks.
// The source side has no backpressure (one block every 132 bits).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_block_aligner #(
    parameter int DW = 40
) (
    input  wire           clk,
    input  wire           rst,
    input  wire           snk_valid,
    input  wire [DW-1:0]  snk_data,
    output logic          src_valid,
    output wire  [3:0]    src_header,
    output wire  [127:0]  src_data,
    output wire           src_header_error,
    output logic          src_sync,      // SYNC Ordered Set block
    output logic          polarity,
    output wire           aligned,
    output logic          locked,
    output logic          error,         // alignment loss / realign (pulse)
    output logic          skp,           // SKP Ordered Set received (pulse)
    output logic [22:0]   skp_lfsr,      // received LFSR state, valid with skp
    output logic [5:0]    skp_count      // SKP Symbols, valid with skp
);
    `include "usb3_g2_block.vh"

    localparam int KR   = $clog2(DW + 24);
    localparam int R    = 1 << KR;              // pointer range
    localparam int N    = R + 131 + DW;         // window
    localparam int M    = (DW <= 64) ? 2 : 4;   // SKP Dwords consumed per cycle
    localparam int NPOS = R + 32*(M - 1) + 4;   // SKP Dword/SKPEND decode positions
    localparam int K    = 9 / M;                // SKP contexts
    localparam int P    = R + 132 - DW;         // pointer positions
    localparam int NG   = (R + 15) / 16;        // pointer groups of 16
    localparam int HP   = P / 2;
    localparam int DWL  = 132 + 15;             // window shifted by the pointer group
    localparam int SWW  = $clog2(N/DW + 3);

    function automatic int popc4(input logic [3:0] b);
        return int'(b[0]) + int'(b[1]) + int'(b[2]) + int'(b[3]);
    endfunction
    function automatic logic f_skp(input logic [11:0] b);
        return (popc4(b[3:0] ^ G2_BH_CONTROL) <= 1) &&
               ((b[11:4] == G2_SKP) || (b[11:4] == G2_SKPEND));
    endfunction
    function automatic logic f_norm(input logic [11:0] b);
        return !((popc4(b[3:0] ^ G2_BH_DATA) > 1) && (popc4(b[3:0] ^ G2_BH_CONTROL) > 1)) &&
               !f_skp(b);
    endfunction

    // ------------------------------------------------------------------
    // Window (oldest bits at the bottom)
    // ------------------------------------------------------------------
    logic [N-1:0]  win = '0;
    logic          toggle;
    wire  [DW-1:0] data    = snk_data ^ {DW{polarity}};
    wire  [N-1:0]  win_new = {data, win[N-1:DW]};
    always_ff @(posedge clk) if (snk_valid) win <= win_new;

    // ------------------------------------------------------------------
    // Per position decodes, registered with the window and shifted with it
    // ------------------------------------------------------------------
    localparam int NQ_B = R + DW;       // 12-bit block decodes
    localparam int NQ_S = NPOS + DW;    // SKP Dword/SKPEND decodes
    localparam int NQ_P = N - 15;       // SYNC Symbol pair decodes

    logic [NQ_B-1:0] skp_pos = '0, norm_pos = '0, ctrl_pos = '0, ctrl_inv_pos = '0;
    logic [NQ_S-1:0] dword_v = '0, end_v = '0;
    logic [NQ_P-1:0] pairs = '0, pairs_inv = '0;

    logic [NQ_B-1:0] skp_pos_n, norm_pos_n, ctrl_pos_n, ctrl_inv_pos_n;
    logic [NQ_S-1:0] dword_n, end_n;
    logic [NQ_P-1:0] pairs_n, pairs_inv_n;
    always_comb begin
        for (int q = 0; q < NQ_B; q++) begin
            if (q + DW < NQ_B) begin
                skp_pos_n[q]      = skp_pos[q + DW];
                norm_pos_n[q]     = norm_pos[q + DW];
                ctrl_pos_n[q]     = ctrl_pos[q + DW];
                ctrl_inv_pos_n[q] = ctrl_inv_pos[q + DW];
            end else begin
                skp_pos_n[q]      = f_skp(win_new[q +: 12]);
                norm_pos_n[q]     = f_norm(win_new[q +: 12]);
                ctrl_pos_n[q]     = (win_new[q +: 4] == G2_BH_CONTROL);
                ctrl_inv_pos_n[q] = (win_new[q +: 4] == ~G2_BH_CONTROL);
            end
        end
        for (int q = 0; q < NQ_S; q++) begin
            if (q + DW < NQ_S) begin
                dword_n[q] = dword_v[q + DW];
                end_n[q]   = end_v[q + DW];
            end else begin
                dword_n[q] = (win_new[q +: 32] == {4{G2_SKP}});
                end_n[q]   = (win_new[q +: 8] == G2_SKPEND);
            end
        end
        for (int q = 0; q < NQ_P; q++) begin
            if (q + DW < NQ_P) begin
                pairs_n[q]     = pairs[q + DW];
                pairs_inv_n[q] = pairs_inv[q + DW];
            end else begin
                pairs_n[q]     = (win_new[q +: 16] == 16'hFF00);
                pairs_inv_n[q] = (win_new[q +: 16] == 16'h00FF);
            end
        end
    end
    always_ff @(posedge clk) if (snk_valid) begin
        skp_pos <= skp_pos_n; norm_pos <= norm_pos_n;
        ctrl_pos <= ctrl_pos_n; ctrl_inv_pos <= ctrl_inv_pos_n;
        dword_v <= dword_n; end_v <= end_n;
        pairs <= pairs_n; pairs_inv <= pairs_inv_n;
    end

    // Current-cycle view of the shifted decodes (positions < NQ - DW).
    logic [R-1:0]    skp_c;
    logic [NPOS-1:0] dword_c, end_c;
    always_comb begin
        for (int q = 0; q < R; q++)    skp_c[q]   = snk_valid ? skp_pos[q + DW] : skp_pos[q];
        for (int q = 0; q < NPOS; q++) dword_c[q] = snk_valid ? dword_v[q + DW] : dword_v[q];
        for (int q = 0; q < NPOS; q++) end_c[q]   = snk_valid ? end_v[q + DW]   : end_v[q];
    end

    // SKP Ordered Set decodes per pointer position (registered every cycle).
    logic [R-1:0] bskp_pos [M] = '{default: '0};  // SKP: SKPEND after j Dwords
    logic [R-1:0] bcont_pos = '0;                 // SKP: M Dwords (continued)
    logic [R-1:0] send_pos [M] = '{default: '0};  // SKPEND after j Dwords
    logic [R-1:0] scont_pos = '0;                 // M Dwords (continued)
    always_ff @(posedge clk) begin
        for (int p = 0; p < R; p++) begin
            for (int j = 0; j < M; j++) begin
                logic a, s;
                a = skp_c[p];
                s = 1'b1;
                for (int i = 0; i < j; i++) begin
                    a = a & dword_c[p + 4 + 32*i];
                    s = s & dword_c[p + 32*i];
                end
                bskp_pos[j][p] <= a & end_c[p + 4 + 32*j];
                send_pos[j][p] <= s & end_c[p + 32*j];
            end
            begin
                logic a, s;
                a = skp_c[p];
                s = 1'b1;
                for (int i = 0; i < M; i++) begin
                    a = a & dword_c[p + 4 + 32*i];
                    s = s & dword_c[p + 32*i];
                end
                bcont_pos[p] <= a;
                scont_pos[p] <= s;
            end
        end
    end

    // ------------------------------------------------------------------
    // SYNC search (registered, one-hot offset), one word ahead
    // ------------------------------------------------------------------
    logic [DW-1:0] sync_pos, sync_inv_pos;
    always_comb begin
        for (int k = 0; k < DW; k++) begin
            logic a, b;
            a = ctrl_pos[R + k];
            b = ctrl_inv_pos[R + k];
            for (int i = 0; i < 8; i++) begin
                a = a & pairs[R + k + 4 + 16*i];
                b = b & pairs_inv[R + k + 4 + 16*i];
            end
            sync_pos[k]     = a;
            sync_inv_pos[k] = b;
        end
    end

    logic [SWW-1:0] sync_wait;
    logic           toggle_d;
    logic           hit_r, hit_inv_r;
    logic [DW-1:0]  sync_oh_r;
    wire            sync_ok      = snk_valid && (sync_wait == '0);
    wire            sync_hit     = hit_r     && !toggle_d;
    wire            sync_inv_hit = hit_inv_r && !toggle_d;
    wire [DW-1:0]   sync_oh      = toggle_d ? '0 : sync_oh_r;
    always_ff @(posedge clk) begin
        if (rst) begin
            sync_wait <= '0;
            hit_r     <= 1'b0;
            hit_inv_r <= 1'b0;
            sync_oh_r <= '0;
        end else begin
            if (toggle)                              sync_wait <= SWW'(N/DW + 2);
            else if (snk_valid && sync_wait != '0)   sync_wait <= sync_wait - 1'b1;
            hit_r     <= (sync_pos != '0) && sync_ok;
            hit_inv_r <= (sync_inv_pos != '0) && sync_ok;
            sync_oh_r <= sync_ok ? sync_pos : '0;
        end
    end

    // ------------------------------------------------------------------
    // One-hot pointer
    // ------------------------------------------------------------------
    logic [P-1:0]  vb = '0;
    logic [P-1:0]  vs [K] = '{default: '0};
    logic          any_d, any_dd, load_d, load_dd;
    logic [DW-1:0] load_oh;
    logic          clear;                 // SYNC with a different alignment / reset
    logic [DW-1:0] realign_oh;
    wire unaligned = !any_d && !load_d && !load_dd;
    wire load      = unaligned && sync_hit && snk_valid;
    assign toggle  = unaligned && !sync_hit && sync_inv_hit && snk_valid;

    // Transitions: position p (context, decode at p, consumed bits c) -> p + c - DW.
    logic [P-1:0] next_b;
    logic [P-1:0] next_s [K];
    logic         ev_extract;
    logic [M-1:0] ev_skp_block;
    logic [M-1:0] ev_skp [K];
    always_comb begin
        int q;
        next_b       = '0;
        for (int k = 0; k < K; k++) begin next_s[k] = '0; ev_skp[k] = '0; end
        ev_extract   = 1'b0;
        ev_skp_block = '0;
        for (int p = 0; p < P; p++) begin
            if (p < R) begin
                q = p + 132 - DW;
                if (q >= 0) begin
                    next_b[q]  |= vb[p] & norm_pos[p];
                    ev_extract |= vb[p] & norm_pos[p];
                end
                for (int j = 0; j < M; j++) begin
                    q = p + 4 + 32*(j + 1) - DW;
                    if (q >= 0) begin
                        next_b[q]       |= vb[p] & bskp_pos[j][p];
                        ev_skp_block[j] |= vb[p] & bskp_pos[j][p];
                    end
                end
                q = p + 4 + 32*M - DW;
                if (q >= 0) next_s[0][q] |= vb[p] & bcont_pos[p];
                for (int k = 0; k < K; k++) begin
                    for (int j = 0; j < M; j++) begin
                        if (j < 10 - M*(k + 1)) begin
                            q = p + 32*(j + 1) - DW;
                            if (q >= 0) begin
                                next_b[q]    |= vs[k][p] & send_pos[j][p];
                                ev_skp[k][j] |= vs[k][p] & send_pos[j][p];
                            end
                        end
                    end
                    if (k + 1 < K) begin
                        q = p + 32*M - DW;
                        if (q >= 0) next_s[k + 1][q] |= vs[k][p] & scont_pos[p];
                    end
                end
            end else begin
                q = p - DW;
                if (q >= 0) begin
                    next_b[q] |= vb[p];
                    for (int k = 0; k < K; k++) next_s[k][q] |= vs[k][p];
                end
            end
        end
        // SYNC found while Unaligned (previous cycle): its 132-bit block consumed.
        for (int k = 0; k < DW; k++) next_b[R - DW + k + 132 - 2*DW] |= load_oh[k];
    end

    // Pointer set by a SYNC with a different alignment (blocks following it).
    logic [P-1:0] realign_vb;
    always_comb begin
        realign_vb = '0;
        for (int k = 0; k < DW; k++) begin
            int q;
            q = R - DW + k;
            for (int c = 0; c < 3; c++) q = q + (((c == 0) || (q < R)) ? 132 : 0) - DW;
            realign_vb[q] = realign_oh[k];
        end
    end

    always_ff @(posedge clk) begin
        if (clear)          vb[HP-1:0] <= realign_vb[HP-1:0];
        else if (snk_valid) vb[HP-1:0] <= next_b[HP-1:0];
        if (clear)          vb[P-1:HP] <= realign_vb[P-1:HP];
        else if (snk_valid) vb[P-1:HP] <= next_b[P-1:HP];
        for (int k = 0; k < K; k++) begin
            if (clear)          vs[k] <= '0;
            else if (snk_valid) vs[k] <= next_s[k];
        end
    end

    // SYNC with a different alignment: SYNC in the Block context away from the
    // pointer (not at it, not in a SKP Ordered Set), checked over 2 cycles.
    logic          hit_at_ptr, skp_at_ptr, in_skp;
    logic          sync_hit_d;
    logic [DW-1:0] sync_oh_d;
    logic [2:0]    realign_d;
    wire realign = sync_hit_d && any_dd && !hit_at_ptr && !skp_at_ptr && !in_skp &&
                   (realign_d == 3'd0);

    logic hit_at_ptr_n, skp_at_ptr_n, in_skp_n, any_v;
    always_comb begin
        hit_at_ptr_n = 1'b0;
        for (int k = 0; k < DW; k++) hit_at_ptr_n |= sync_oh[k] & vb[R - DW + k];
        skp_at_ptr_n = 1'b0;
        for (int p = 0; p < R; p++) skp_at_ptr_n |= vb[p] & skp_pos[p];
        in_skp_n = 1'b0;
        any_v    = (vb != '0);
        for (int k = 0; k < K; k++) begin
            in_skp_n |= (vs[k] != '0);
            any_v    |= (vs[k] != '0);
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            hit_at_ptr <= 1'b0; skp_at_ptr <= 1'b0; in_skp <= 1'b0;
            sync_hit_d <= 1'b0; sync_oh_d <= '0; realign_oh <= '0; realign_d <= '0;
            clear      <= 1'b1;
            load_d <= 1'b0; load_dd <= 1'b0; load_oh <= '0; any_d <= 1'b0; any_dd <= 1'b0;
            toggle_d <= 1'b0; polarity <= 1'b0;
        end else begin
            if (snk_valid) begin
                hit_at_ptr <= hit_at_ptr_n;
                skp_at_ptr <= skp_at_ptr_n;
                in_skp     <= in_skp_n;
                sync_hit_d <= sync_hit;
                sync_oh_d  <= sync_oh;
                realign_oh <= realign ? sync_oh_d : '0;
                realign_d  <= {realign_d[1:0], realign};
                load_d     <= load;
                load_dd    <= load_d;
                load_oh    <= unaligned ? sync_oh : '0;
                any_d      <= any_v;
                any_dd     <= any_d;
            end
            clear    <= snk_valid ? realign : realign_d[0];
            toggle_d <= toggle;
            if (toggle_d) polarity <= ~polarity;
        end
    end
    assign aligned = any_d;

    // ------------------------------------------------------------------
    // Events / pointer (registered)
    // ------------------------------------------------------------------
    logic [KR-1:0] e_idx = '0;
    logic [NG-1:0] e_grp = '0;
    logic [N-1:0]  e_win = '0;
    logic          e_found;
    logic          e_extract;
    logic [M-1:0]  e_skp_block;
    logic [M-1:0]  e_skp_k [K];

    logic [R-1:0] vany;
    always_comb begin
        for (int p = 0; p < R; p++) begin
            vany[p] = vb[p];
            for (int k = 0; k < K; k++) vany[p] |= vs[k][p];
        end
    end
    logic [KR-1:0] e_idx_n;
    logic [NG-1:0] e_grp_n;
    always_comb begin
        e_idx_n = '0;
        for (int i = 0; i < KR; i++)
            for (int p = 0; p < R; p++)
                if ((p >> i) & 1) e_idx_n[i] |= vany[p];
        e_grp_n = '0;
        for (int g = 0; g < NG; g++)
            for (int p = 16*g; p < 16*(g + 1) && p < R; p++) e_grp_n[g] |= vany[p];
    end
    always_ff @(posedge clk) begin
        e_idx <= e_idx_n;
        e_grp <= e_grp_n;
        e_win <= win;
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            e_found <= 1'b0; e_extract <= 1'b0; e_skp_block <= '0;
            for (int k = 0; k < K; k++) e_skp_k[k] <= '0;
        end else begin
            e_found     <= load_d && snk_valid;
            e_extract   <= ev_extract && snk_valid;
            e_skp_block <= snk_valid ? ev_skp_block : '0;
            for (int k = 0; k < K; k++) e_skp_k[k] <= snk_valid ? ev_skp[k] : '0;
        end
    end

    // SKP case: end offset of the SKPEND Symbol and SKP count (last match wins).
    logic       e_skp;
    logic [6:0] e_end;
    logic [5:0] e_total;
    always_comb begin
        e_skp   = 1'b0;
        e_end   = '0;
        e_total = '0;
        for (int j = 0; j < M; j++)
            if (e_skp_block[j]) begin
                e_skp = 1'b1; e_end = 7'(4 + 32*j); e_total = 6'(4*j);
            end
        for (int k = 0; k < K; k++)
            for (int j = 0; j < M; j++)
                if ((j < 10 - M*(k + 1)) && e_skp_k[k][j]) begin
                    e_skp = 1'b1; e_end = 7'(32*j); e_total = 6'(4*M*(k + 1) + 4*j);
                end
    end

    // Blocks following a realigning SYNC on the 2 next cycles (positions < R).
    logic [KR-1:0] ov_idx [2];
    logic [NG-1:0] ov_grp [2];
    logic [1:0]    ov_ext;
    logic [DW-1:0] ov_oh1;
    always_ff @(posedge clk) begin
        if (rst) begin
            ov_oh1 <= '0; ov_ext <= '0;
            for (int c = 0; c < 2; c++) begin ov_idx[c] <= '0; ov_grp[c] <= '0; end
        end else if (snk_valid) begin
            ov_oh1 <= sync_oh_d;
            for (int c = 0; c < 2; c++) begin
                logic          ext;
                logic [KR-1:0] idx;
                logic [NG-1:0] grp;
                ext = 1'b0; idx = '0; grp = '0;
                for (int k = 0; k < DW; k++) begin
                    int  q;
                    logic oh;
                    q = R - DW + k + 132 - DW;
                    for (int cc = 0; cc < c; cc++) q = q + ((q < R) ? 132 : 0) - DW;
                    oh = (c == 0) ? sync_oh_d[k] : ov_oh1[k];
                    if (q < R) begin
                        ext |= oh;
                        for (int i = 0; i < KR; i++) if ((q >> i) & 1) idx[i] |= oh;
                        for (int g = 0; g < NG; g++) if ((q >> 4) == g) grp[g] |= oh;
                    end
                end
                ov_ext[c] <= ext; ov_idx[c] <= idx; ov_grp[c] <= grp;
            end
        end
    end

    logic [KR-1:0]  d_idx = '0;
    logic [DWL-1:0] d_win = '0;
    logic [6:0]     d_end = '0;
    logic [5:0]     d_total = '0;
    logic           d_found, d_extract, d_skp;
    wire  [KR-1:0]  idx = realign_d[0] ? ov_idx[0] : realign_d[1] ? ov_idx[1] : e_idx;
    wire  [NG-1:0]  grp = realign_d[0] ? ov_grp[0] : realign_d[1] ? ov_grp[1] : e_grp;
    logic [DWL-1:0] d_win_n;
    always_comb begin
        d_win_n = '0;
        for (int g = 0; g < NG; g++) if (grp[g]) d_win_n |= e_win[16*g +: DWL];
    end
    always_ff @(posedge clk) begin
        d_win   <= d_win_n;
        d_end   <= e_end;
        d_total <= e_total;
        d_idx   <= idx;
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            d_found <= 1'b0; d_extract <= 1'b0; d_skp <= 1'b0;
        end else if (realign) begin
            d_found <= 1'b1; d_extract <= 1'b0;      d_skp <= 1'b0;
        end else if (realign_d[0]) begin
            d_found <= 1'b0; d_extract <= ov_ext[0]; d_skp <= 1'b0;
        end else if (realign_d[1]) begin
            d_found <= 1'b0; d_extract <= ov_ext[1]; d_skp <= 1'b0;
        end else begin
            d_found <= e_found; d_extract <= e_extract; d_skp <= e_skp;
        end
    end

    // ------------------------------------------------------------------
    // Outputs (registered)
    // ------------------------------------------------------------------
    logic [131:0] o_bits = '0, out_bits = '0;
    logic [6:0]   o_end = '0;
    logic [5:0]   o_total = '0;
    logic         o_valid, o_skp, out_ctl, out_err;
    wire  [131:0] bits = 132'(d_win >> d_idx[3:0]);
    always_ff @(posedge clk) begin
        o_bits  <= d_found ? G2_SYNC_BITS : bits;
        o_end   <= d_end;
        o_total <= d_total;
        out_bits <= o_bits;
    end

    logic [23:0] lfsr;
    always_comb begin
        lfsr = '0;
        for (int o = 0; o <= 4; o += 4)
            for (int e = o; e < o + 32*M; e += 32)
                if (o_end == 7'(e)) lfsr = o_bits[e + 8 +: 24];
    end

    wire o_ctl = popc4(o_bits[3:0] ^ G2_BH_CONTROL) <= 1;
    always_ff @(posedge clk) begin
        if (rst) begin
            o_valid <= 1'b0; o_skp <= 1'b0;
            src_valid <= 1'b0; src_sync <= 1'b0; skp <= 1'b0; skp_count <= '0; skp_lfsr <= '0;
            error <= 1'b0; out_ctl <= 1'b0; out_err <= 1'b0; locked <= 1'b0;
        end else begin
            o_valid   <= d_found || d_extract;
            o_skp     <= d_skp;
            src_valid <= o_valid;
            src_sync  <= (o_bits == G2_SYNC_BITS);
            skp       <= o_skp;
            skp_count <= o_total;
            skp_lfsr  <= {lfsr[6:0], lfsr[15:8], lfsr[23:16]};
            error     <= (any_dd && !any_d && (realign_d == 3'd0)) || realign_d[0];
            out_ctl   <= o_ctl;
            out_err   <= (popc4(o_bits[3:0] ^ G2_BH_DATA) != 0) &&
                         (popc4(o_bits[3:0] ^ G2_BH_CONTROL) != 0);
            if (src_valid && out_ctl && (out_bits[11:4] == G2_SDS)) locked <= 1'b1;
            if (error) locked <= 1'b0;
        end
    end

    assign src_header       = out_ctl ? G2_BH_CONTROL : G2_BH_DATA;
    assign src_data         = out_bits[131:4];
    assign src_header_error = out_err;
endmodule

`default_nettype wire
