// USB 3.2 Gen 2 packet framing constants (7.2.1, Table 6-2), included inside
// core/gen2 framing modules and phy/gen2 (Logical Idle). Gen 2 counterpart of
// core/gen1/include/usb3_g1_framing.vh. Values from usb3_pipe (enjoy-digital,
// BSD-2) common.py.

// Framing Symbols (scrambled, Data Blocks only)
localparam logic [7:0] G2_SHP  = 8'h9A;     // Start Header Packet
localparam logic [7:0] G2_DPHP = 8'h95;     // Start Data Packet Header (non-deferred DPH)
localparam logic [7:0] G2_SDP  = 8'h96;     // Start Data Packet Payload
localparam logic [7:0] G2_EDB  = 8'h69;     // End Bad
localparam logic [7:0] G2_END  = 8'h65;     // End
localparam logic [7:0] G2_SLC  = 8'h4B;     // Start Link Command
localparam logic [7:0] G2_EPF  = 8'h36;     // End Packet Framing

// Logical Idle (7.2.3, Table 7-6): Idle Symbol and Data Block payload
localparam logic [7:0]   G2_IDLE       = 8'h5A;
localparam logic [127:0] G2_IDLE_BLOCK = {16{G2_IDLE}};
