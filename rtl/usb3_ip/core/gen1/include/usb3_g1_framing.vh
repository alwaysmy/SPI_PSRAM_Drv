// USB 3.2 Gen1 (8b/10b) link framing, included inside usb3_g1_link.
// Every K-symbol the link layer emits or matches is defined here; a Gen2
// (128b/132b) link replaces this framing with block/sync-header framing.
//
// 32-bit PIPE word, byte 0 first on the wire; datak bit n marks byte n as K.

// K-symbols (USB 3.2 Table 6-4)
localparam [7:0] G1_K_SHP = 8'hFB;   // K27.7 start of header packet
localparam [7:0] G1_K_SDP = 8'h5C;   // K28.2 start of data packet payload
localparam [7:0] G1_K_SLC = 8'hFE;   // K30.7 start of link command
localparam [7:0] G1_K_EPF = 8'hF7;   // K23.7 end packet framing
localparam [7:0] G1_K_END = 8'hFD;   // K29.7 end of data packet payload
localparam [7:0] G1_K_EDB = 8'h7C;   // K28.3 end bad (nullified/aborted DPP)

// Start-of-packet ordered sets {byte3, byte2, byte1, byte0}, datak = 4'b1111
localparam [31:0] G1_LCMD_SOP = {G1_K_SLC, G1_K_SLC, G1_K_SLC, G1_K_EPF};
localparam [31:0] G1_HP_SOP   = {G1_K_SHP, G1_K_SHP, G1_K_SHP, G1_K_EPF};
localparam [31:0] G1_DPP_SOP  = {G1_K_SDP, G1_K_SDP, G1_K_SDP, G1_K_EPF};

// Link command start: the full SLC SLC SLC EPF set, or any single corrupted
// symbol among the four (USB 3.2 7.2.2: three of four valid K-symbols).
function g1_lcmd_sop;
	input [31:0] d;
	input [3:0]  k;
	input        a;
	g1_lcmd_sop =
		 {d, k, a} == {G1_LCMD_SOP, 4'b1111, 1'b1} ||
		 {d[23:0], k[2:0], a} == {G1_K_SLC, G1_K_SLC, G1_K_EPF, 3'b111, 1'b1} ||
		 {d[31:24], d[15:0], k[3], k[1:0], a} == {G1_K_SLC, G1_K_SLC, G1_K_EPF, 3'b111, 1'b1} ||
		 {d[31:16], d[7:0], k[3:2], k[0], a} == {G1_K_SLC, G1_K_SLC, G1_K_EPF, 3'b111, 1'b1} ||
		 {d[31:8], k[3:1], a} == {G1_K_SLC, G1_K_SLC, G1_K_SLC, 3'b111, 1'b1};
endfunction

// Number of valid framing K-symbols in a header/data packet start word:
// byte 0 must be EPF, bytes 1..3 must be sym (SHP or SDP). The caller
// accepts the start at three or more.
function [2:0] g1_sop_count;
	input [31:0] d;
	input [3:0]  k;
	input        a;
	input [7:0]  sym;
	g1_sop_count = ((k[0] & a) ? (d[7:0]   == G1_K_EPF) : 1'b0)
	             + ((k[1] & a) ? (d[15:8]  == sym)      : 1'b0)
	             + ((k[2] & a) ? (d[23:16] == sym)      : 1'b0)
	             + ((k[3] & a) ? (d[31:24] == sym)      : 1'b0);
endfunction
