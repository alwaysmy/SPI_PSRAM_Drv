// USB 3.2 Gen 2 (10 Gb/s, 128b/132b) block coding constants, included inside
// phy/gen2 modules. Values from usb3_pipe (enjoy-digital, BSD-2) common.py/
// coding.py/datapath.py, with the USB 3.2 (Rev 1.1) table references kept.
// Logical Idle (G2_IDLE_BLOCK) is in core/gen2/include/usb3_g2_framing.vh.
//
// Block bit order (Figure 6-11): Block Header bit 0 first, then Symbols LSB
// first; a 132-bit block is {Symbol15..Symbol0, header[3:0]} with header at
// bits [3:0].

// Block Headers (6.3.2.2)
localparam logic [3:0] G2_BH_DATA    = 4'b0011;
localparam logic [3:0] G2_BH_CONTROL = 4'b1100;

// Ordered Set identifiers (Table 6-2, Tables 6-7 to 6-11, 6-13)
localparam logic [7:0] G2_SKP    = 8'hCC;
localparam logic [7:0] G2_SKPEND = 8'h33;
localparam logic [7:0] G2_SDS    = 8'hE1;
localparam logic [7:0] G2_TS1    = 8'h1E;
localparam logic [7:0] G2_TS2    = 8'h2D;
localparam logic [7:0] G2_TSEQ   = 8'h87;

// SKP Ordered Sets (6.4.3.3)
localparam int G2_SKP_TX_SYMBOLS = 20;      // transmitted SKP Symbols (24 Symbols total)

// DC Balance Symbols 14/15 (6.4.1.2.2)
localparam logic [7:0] G2_DC_REDUCE_ONES_14  = 8'h20;
localparam logic [7:0] G2_DC_REDUCE_ONES_15  = 8'h08;
localparam logic [7:0] G2_DC_REDUCE_ZEROS_14 = 8'hDF;
localparam logic [7:0] G2_DC_REDUCE_ZEROS_15 = 8'hF7;

// SYNC Ordered Set (Table 6-10): 00h FFh x 8, Control Block Header
localparam logic [131:0] G2_SYNC_BITS = {{8{8'hFF, 8'h00}}, G2_BH_CONTROL};
