`timescale 1ns / 1ps
//============================================================================
// jtag_axi_stub.v —— jtag_axi IP 的综合黑盒声明（实现阶段用 OOC DCP 融合）
// 端口表按 PG174（JTAG to AXI Master, AXI4 FULL, 32bit, ID 宽 4）
//============================================================================

module jtag_axi (
    input  wire        aclk,
    input  wire        aresetn,
    output wire [3:0]  s_axi_awid,
    output wire [31:0] s_axi_awaddr,
    output wire [7:0]  s_axi_awlen,
    output wire [2:0]  s_axi_awsize,
    output wire [1:0]  s_axi_awburst,
    output wire        s_axi_awlock,
    output wire [3:0]  s_axi_awcache,
    output wire [2:0]  s_axi_awprot,
    output wire [3:0]  s_axi_awqos,
    output wire        s_axi_awvalid,
    input  wire        s_axi_awready,
    output wire [31:0] s_axi_wdata,
    output wire [3:0]  s_axi_wstrb,
    output wire        s_axi_wlast,
    output wire        s_axi_wvalid,
    input  wire        s_axi_wready,
    input  wire [3:0]  s_axi_bid,
    input  wire [1:0]  s_axi_bresp,
    input  wire        s_axi_bvalid,
    output wire        s_axi_bready,
    output wire [3:0]  s_axi_arid,
    output wire [31:0] s_axi_araddr,
    output wire [7:0]  s_axi_arlen,
    output wire [2:0]  s_axi_arsize,
    output wire [1:0]  s_axi_arburst,
    output wire        s_axi_arlock,
    output wire [3:0]  s_axi_arcache,
    output wire [2:0]  s_axi_arprot,
    output wire [3:0]  s_axi_arqos,
    output wire        s_axi_arvalid,
    input  wire        s_axi_arready,
    input  wire [3:0]  s_axi_rid,
    input  wire [31:0] s_axi_rdata,
    input  wire [1:0]  s_axi_rresp,
    input  wire        s_axi_rlast,
    input  wire        s_axi_rvalid,
    output wire        s_axi_rready
);
endmodule
