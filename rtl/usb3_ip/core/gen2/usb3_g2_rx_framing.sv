// USB 3.2 Gen 2 RX packet framing (7.2.1, Table 6-2): descrambled Data Block
// bytes (8 per cycle, transmission order from data[7:0]) to Link Layer word
// pairs. Rewritten from usb3_pipe (enjoy-digital, BSD-2) Gen2RXFraming,
// nbytes=8 configuration (40-bit transceiver words).
//
// Idle Symbols (5Ah) between packets are dropped; packets are re-aligned on
// words; framing Symbols become Gen 1 K Symbols (ctrl); DPHSTART becomes
// HPSTART and the Length Field Replicas are removed; DPP words carry the
// CRC-32/DPPEND padded to the word. A packet is identified by its first
// framing Symbol and its length (DPP: Length Field Replica of the preceding
// DPH; a bit error in one replica falls back to the DPH Data Length field).
// An unknown start with Symbols 1/2 identical and Symbol 3 EPF is taken as a
// start with a Symbol 0 error (corrected), else the byte is skipped (errors).
//
// With lc_enable, LGOOD_n/LCRD_x/LBAD Link Commands (both copies identical,
// or one fast copy with a valid CRC-5) go to src_lc instead of src, so the
// Link Layer gets them without waiting behind received packets.
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_rx_framing (
    input  wire          clk,
    input  wire          rst,
    input  wire          snk_valid,
    output wire          snk_ready,
    input  wire [63:0]   snk_data,
    // Link Layer word pairs
    output logic         src_valid,
    input  wire          src_ready,
    output logic [63:0]  src_data,
    output logic [7:0]   src_ctrl,
    output logic [1:0]   src_words,
    // fast Link Commands
    output logic         src_lc_valid,
    input  wire          src_lc_ready,
    output wire  [31:0]  src_lc_data,
    input  wire          lc_enable,
    // statistics
    output logic [15:0]  errors,
    output logic [15:0]  corrected
);
    `include "usb3_g2_framing.vh"

    localparam int NB = 8;
    // Gen 1 K Symbols on the Link Layer side (K27.7, K28.2, K28.3, K29.7, K30.7, K23.7)
    localparam logic [7:0] K_SHP = 8'hFB, K_SDP = 8'h5C, K_EDB = 8'h7C, K_END = 8'hFD,
                           K_SLC = 8'hFE, K_EPF = 8'hF7;
    localparam logic [2:0] KIND_HP = 3'd0, KIND_DPH = 3'd1, KIND_LC = 3'd2, KIND_DPP = 3'd3,
                           KIND_EDB = 3'd4;
    localparam logic [2:0] CODE_UNKNOWN = 3'd7;

    function automatic logic [2:0] start_code(input logic [7:0] b);
        case (b)
            G2_IDLE: return 3'd0;
            G2_SHP:  return KIND_HP  + 3'd1;
            G2_DPHP: return KIND_DPH + 3'd1;
            G2_SLC:  return KIND_LC  + 3'd1;
            G2_SDP:  return KIND_DPP + 3'd1;
            G2_EDB:  return KIND_EDB + 3'd1;
            default: return CODE_UNKNOWN;
        endcase
    endfunction

    // CRC-5 (x^5+x^2+1, init 1Fh) of an 11-bit Link Command, inverted and bit-reversed.
    function automatic logic [4:0] crc5(input logic [10:0] d);
        logic [4:0] s;
        logic       fb;
        s = 5'h1F;
        for (int i = 0; i < 11; i++) begin
            fb = s[4] ^ d[i];
            s  = {s[3:0], 1'b0} ^ (fb ? 5'b00101 : 5'b00000);
        end
        for (int i = 0; i < 5; i++) crc5[i] = ~s[4 - i];
    endfunction

    // ------------------------------------------------------------------
    // Input stage: bytes with their start codes
    // ------------------------------------------------------------------
    logic           in_valid, in_ready;
    logic [63:0]    in_data;
    logic [3*NB-1:0] in_codes;
    assign snk_ready = !in_valid || in_ready;
    always_ff @(posedge clk) begin
        if (rst) in_valid <= 1'b0;
        else if (snk_ready) in_valid <= snk_valid;
        if (snk_ready) begin
            in_data <= snk_data;
            for (int i = 0; i < NB; i++) in_codes[3*i +: 3] <= start_code(snk_data[8*i +: 8]);
        end
    end

    // ------------------------------------------------------------------
    // Window: R (oldest NB bytes) + incoming word
    // ------------------------------------------------------------------
    logic [63:0]  r;
    logic [NB-1:0] r_edb;
    logic         r_valid, shift;
    wire  [127:0] win   = {in_data, r};
    wire          avail = r_valid && in_valid;
    assign in_ready = !r_valid || shift;

    logic [NB-1:0] in_edb, nxt_found;
    logic [2:0]    nxt_q    [NB];
    logic [2:0]    nxt_code [NB];
    always_comb begin
        for (int j = 0; j < NB; j++) in_edb[j] = (in_codes[3*j +: 3] == KIND_EDB + 3'd1);
        for (int i = 0; i < NB; i++) begin
            nxt_found[i] = 1'b0;
            nxt_q[i]     = 3'(NB - 1);
            nxt_code[i]  = in_codes[3*(NB - 1) +: 3];
            for (int j = NB - 1; j >= i; j--)
                if (in_codes[3*j +: 3] != 3'd0) begin
                    nxt_found[i] = 1'b1;
                    nxt_q[i]     = 3'(j);
                    nxt_code[i]  = in_codes[3*j +: 3];
                end
        end
    end
    logic [NB-1:0] r_found, r_skip;
    logic [2:0]    r_q    [NB];
    logic [2:0]    r_code [NB];
    always_ff @(posedge clk) begin
        if (rst) r_valid <= 1'b0;
        else if (in_valid && in_ready) r_valid <= 1'b1;
        if (in_valid && in_ready) begin
            r     <= in_data;
            r_edb <= in_edb;
            for (int i = 0; i < NB; i++) begin
                r_found[i] <= nxt_found[i];
                r_q[i]     <= nxt_q[i];
                r_code[i]  <= nxt_code[i];
                r_skip[i]  <= !nxt_found[i];
            end
        end
    end

    // ------------------------------------------------------------------
    // Packet start search and output
    // ------------------------------------------------------------------
    logic [2:0]  p, p_out;
    wire         skip  = r_skip[p];
    wire         found = r_found[p];
    wire  [2:0]  q     = r_q[p];
    wire  [2:0]  first = r_code[p];

    logic [2:0]  kind;
    logic [10:0] rem;
    logic        start;
    logic [10:0] dpp_len12;
    wire         last = (rem <= 11'(NB));
    wire  [63:0] out     = 64'(win >> {p_out, 3'b000});
    wire  [NB-1:0] out_edb = NB'({in_edb, r_edb} >> p_out);

    logic [7:0] start_k;
    always_comb begin
        case (kind)
            KIND_HP, KIND_DPH: start_k = K_SHP;
            KIND_LC:           start_k = K_SLC;
            KIND_DPP:          start_k = K_SDP;
            KIND_EDB:          start_k = K_EDB;
            default:           start_k = 8'h00;
        endcase
    end
    // Byte j of the chunk is packet byte i: i >= length <-> j >= rem.
    always_comb begin
        for (int j = 0; j < NB; j++) begin
            logic is_end;
            is_end = (kind == KIND_DPP) && (11'(j + 4) >= rem);
            src_ctrl[j]       = 1'b0;
            src_data[8*j +: 8] = out[8*j +: 8];
            if (11'(j) >= rem)                     src_data[8*j +: 8] = 8'h00;
            else if (start && j < 3)               begin src_ctrl[j] = 1'b1; src_data[8*j +: 8] = start_k; end
            else if (start && j == 3)              begin src_ctrl[j] = 1'b1; src_data[8*j +: 8] = K_EPF; end
            else if (is_end && 11'(j + 1) == rem)  begin src_ctrl[j] = 1'b1; src_data[8*j +: 8] = K_EPF; end
            else if (is_end)                       begin src_ctrl[j] = 1'b1; src_data[8*j +: 8] = out_edb[j] ? K_EDB : K_END; end
        end
    end

    // Fast Link Commands (LGOOD_n, LCRD_x, LBAD): identical copies, or a valid CRC-5 copy.
    function automatic logic fast_kind(input logic [15:0] c);
        return ((c[10:0] & 11'h7F0) == 11'h000) || ((c[10:0] & 11'h7F8) == 11'h080) ||
               (c[10:0] == 11'h180);
    endfunction
    wire [31:0] lc_w    = out[63:32];
    wire        fast_lc = (fast_kind(lc_w[15:0]) && ((lc_w[15:0] == lc_w[31:16]) ||
                                                    (crc5(lc_w[10:0]) == lc_w[15:11]))) ||
                          (fast_kind(lc_w[31:16]) && (crc5(lc_w[26:16]) == lc_w[31:27]));
    wire        lc_fast   = lc_enable && (kind == KIND_LC) && fast_lc;
    wire        out_ready = src_lc_ready && src_ready;
    assign src_lc_data = lc_w;

    // Resync on an unknown start: Symbols 1/2 identical start Symbols, Symbol 3 EPF
    // (Idle is not a start Symbol here: unknown).
    wire [2:0] resync_code0 = start_code(out[15:8]);
    wire [2:0] resync_code  = (resync_code0 == 3'd0) ? CODE_UNKNOWN : resync_code0;
    wire       resync_ok    = (resync_code != CODE_UNKNOWN) &&
                              (out[23:16] == out[15:8]) && (out[31:24] == G2_EPF);
    logic       resync_ok_r;
    logic [2:0] resync_code_r;

    // DPP length: the DPH Length Field Replicas (bytes 20-21, 22-23) when identical,
    // else the DPH Data Length field (bytes 10-11).
    localparam int HLEN_REM = 24 - NB * (10 / NB);   // 16
    logic [15:0] hlen;
    wire  [15:0] hlen_now = out[8*(10 % NB) +: 16];
    wire  [15:0] replica0 = out[8*(20 % NB) +: 16];
    wire  [15:0] replica1 = out[8*(20 % NB) + 16 +: 16];
    wire  [15:0] hlen_sel = (HLEN_REM <= NB) ? hlen_now : hlen;
    wire  [10:0] dph_len12 = (replica0 == replica1) ? (replica0[10:0] + 11'd12) : (hlen_sel[10:0] + 11'd12);

    function automatic logic [10:0] rem_of(input logic [2:0] code, input logic [10:0] dpp_len);
        case (code)
            KIND_HP  + 3'd1: return 11'd20;
            KIND_DPH + 3'd1: return 11'd24;
            KIND_LC  + 3'd1: return 11'd8;
            KIND_DPP + 3'd1: return dpp_len;
            KIND_EDB + 3'd1: return 11'd4;
            default:         return 11'd0;
        endcase
    endfunction

    typedef enum logic [1:0] {S_IDLE, S_PACKET, S_RESYNC, S_RESYNC_CHECK} st_t;
    st_t st;
    wire [3:0] p_next = 4'(p) + 4'(rem[3:0]);

    always_comb begin
        shift        = 1'b0;
        src_valid    = 1'b0;
        src_lc_valid = 1'b0;
        src_words    = 2'd2;
        case (st)
        S_IDLE:  if (avail) shift = skip;
        S_PACKET: if (avail) begin
            src_valid    = !lc_fast;
            src_lc_valid = lc_fast;
            src_words    = last ? 2'((4'(rem[3:0]) + 4'd3) >> 2) : 2'd2;
            if (kind == KIND_DPH && last) src_words = 2'((20 % NB) / 4);
            if (out_ready && (!last || (p_next >= 4'(NB)))) shift = 1'b1;
        end
        S_RESYNC_CHECK: if (avail && !resync_ok_r && p == 3'(NB - 1)) shift = 1'b1;
        default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; p <= '0; p_out <= '0; kind <= '0; rem <= '0; start <= 1'b0;
            dpp_len12 <= 11'd12; hlen <= '0; errors <= '0; corrected <= '0;
            resync_ok_r <= 1'b0; resync_code_r <= '0;
        end else begin
            if (st == S_PACKET && avail && out_ready && kind == KIND_DPH && rem == 11'(HLEN_REM))
                hlen <= hlen_now;
            case (st)
            S_IDLE: if (avail) begin
                if (found) begin
                    p <= q; p_out <= q;
                    start <= 1'b1;
                    kind  <= first - 3'd1;
                    rem   <= rem_of(first, dpp_len12);
                    st    <= (first != CODE_UNKNOWN) ? S_PACKET : S_RESYNC;
                end else begin
                    p <= '0; p_out <= '0;
                end
            end
            S_RESYNC: if (avail) begin
                resync_ok_r   <= resync_ok;
                resync_code_r <= resync_code;
                st            <= S_RESYNC_CHECK;
            end
            S_RESYNC_CHECK: if (avail) begin
                if (resync_ok_r) begin
                    corrected <= corrected + 1'b1;
                    kind      <= resync_code_r - 3'd1;
                    rem       <= rem_of(resync_code_r, dpp_len12);
                    st        <= S_PACKET;
                end else begin
                    errors <= errors + 1'b1;
                    st     <= S_IDLE;
                    if (p == 3'(NB - 1)) begin p <= '0; p_out <= '0; end
                    else begin p <= p + 1'b1; p_out <= p + 1'b1; end
                end
            end
            S_PACKET: if (avail && out_ready) begin
                if (kind == KIND_DPH && last) dpp_len12 <= dph_len12;
                rem   <= rem - 11'(NB);
                start <= 1'b0;
                if (last) begin
                    st <= S_IDLE;
                    if (p_next >= 4'(NB)) begin p <= 3'(p_next - 4'(NB)); p_out <= 3'(p_next - 4'(NB)); end
                    else begin p <= 3'(p_next); p_out <= 3'(p_next); end
                end
            end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
