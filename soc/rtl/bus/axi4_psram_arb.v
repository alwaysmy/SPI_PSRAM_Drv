`timescale 1ns / 1ps
//=============================================================================================
// axi4_psram_arb : 2M -> 1S 轻量 AXI4 仲裁器（M0=L2 Cache, M1=PSRAM DMA -> S=psram_axi4_to_native）
//
// 特性：
//   · ID 最高位编码主设备来源（0=M0 L2 Cache, 1=M1 DMA），B/R 响应零开销直通路由
//   · 写通道内置 4-deep W 归属 FIFO，允许最多 4 笔 AW 在飞同时严格保证 W 通道按 AW 顺序传输
//   · 读通道独立轮询仲裁，支持双主设备并发在飞读
//   · 纯轻量组合多路复用，适合 125 MHz 时序收敛
//=============================================================================================

`default_nettype none

module axi4_psram_arb #(
    parameter integer ADDR_WIDTH = 23,
    parameter integer ID_WIDTH   = 4
)(
    input  wire                   clk,
    input  wire                   rst_n,

    // ---- Master 0 (L2 Cache) ----
    input  wire [ID_WIDTH-1:0]    m0_awid,
    input  wire [ADDR_WIDTH-1:0]  m0_awaddr,
    input  wire [7:0]             m0_awlen,
    input  wire [2:0]             m0_awsize,
    input  wire [1:0]             m0_awburst,
    input  wire                   m0_awvalid,
    output wire                   m0_awready,
    input  wire [31:0]            m0_wdata,
    input  wire [3:0]             m0_wstrb,
    input  wire                   m0_wlast,
    input  wire                   m0_wvalid,
    output wire                   m0_wready,
    output wire [ID_WIDTH-1:0]    m0_bid,
    output wire [1:0]             m0_bresp,
    output wire                   m0_bvalid,
    input  wire                   m0_bready,
    input  wire [ID_WIDTH-1:0]    m0_arid,
    input  wire [ADDR_WIDTH-1:0]  m0_araddr,
    input  wire [7:0]             m0_arlen,
    input  wire [2:0]             m0_arsize,
    input  wire [1:0]             m0_arburst,
    input  wire                   m0_arvalid,
    output wire                   m0_arready,
    output wire [ID_WIDTH-1:0]    m0_rid,
    output wire [31:0]            m0_rdata,
    output wire [1:0]             m0_rresp,
    output wire                   m0_rlast,
    output wire                   m0_rvalid,
    input  wire                   m0_rready,

    // ---- Master 1 (PSRAM DMA) ----
    input  wire [ID_WIDTH-1:0]    m1_awid,
    input  wire [ADDR_WIDTH-1:0]  m1_awaddr,
    input  wire [7:0]             m1_awlen,
    input  wire [2:0]             m1_awsize,
    input  wire [1:0]             m1_awburst,
    input  wire                   m1_awvalid,
    output wire                   m1_awready,
    input  wire [31:0]            m1_wdata,
    input  wire [3:0]             m1_wstrb,
    input  wire                   m1_wlast,
    input  wire                   m1_wvalid,
    output wire                   m1_wready,
    output wire [ID_WIDTH-1:0]    m1_bid,
    output wire [1:0]             m1_bresp,
    output wire                   m1_bvalid,
    input  wire                   m1_bready,
    input  wire [ID_WIDTH-1:0]    m1_arid,
    input  wire [ADDR_WIDTH-1:0]  m1_araddr,
    input  wire [7:0]             m1_arlen,
    input  wire [2:0]             m1_arsize,
    input  wire [1:0]             m1_arburst,
    input  wire                   m1_arvalid,
    output wire                   m1_arready,
    output wire [ID_WIDTH-1:0]    m1_rid,
    output wire [31:0]            m1_rdata,
    output wire [1:0]             m1_rresp,
    output wire                   m1_rlast,
    output wire                   m1_rvalid,
    input  wire                   m1_rready,

    // ---- Slave (psram_axi4_to_native) ----
    output wire [ID_WIDTH-1:0]    s_awid,
    output wire [ADDR_WIDTH-1:0]  s_awaddr,
    output wire [7:0]             s_awlen,
    output wire [2:0]             s_awsize,
    output wire [1:0]             s_awburst,
    output wire                   s_awvalid,
    input  wire                   s_awready,
    output wire [31:0]            s_wdata,
    output wire [3:0]             s_wstrb,
    output wire                   s_wlast,
    output wire                   s_wvalid,
    input  wire                   s_wready,
    input  wire [ID_WIDTH-1:0]    s_bid,
    input  wire [1:0]             s_bresp,
    input  wire                   s_bvalid,
    output wire                   s_bready,
    output wire [ID_WIDTH-1:0]    s_arid,
    output wire [ADDR_WIDTH-1:0]  s_araddr,
    output wire [7:0]             s_arlen,
    output wire [2:0]             s_arsize,
    output wire [1:0]             s_arburst,
    output wire                   s_arvalid,
    input  wire                   s_arready,
    input  wire [ID_WIDTH-1:0]    s_rid,
    input  wire [31:0]            s_rdata,
    input  wire [1:0]             s_rresp,
    input  wire                   s_rlast,
    input  wire                   s_rvalid,
    output wire                   s_rready
);

    //================== 1. 写通道仲裁 (AW + 4-deep W 归属 FIFO + B 路由) ==================
    reg       aw_rr;
    reg [3:0] w_own_mem;
    reg [2:0] w_own_wr, w_own_rd;
    wire      w_own_empty = (w_own_wr == w_own_rd);
    wire      w_own_full  = ((w_own_wr - w_own_rd) == 3'd4);

    wire aw_sel1 = m1_awvalid && (!m0_awvalid || aw_rr);
    wire aw_sel0 = m0_awvalid && (!m1_awvalid || !aw_rr);

    assign s_awvalid  = !w_own_full && (aw_sel0 || aw_sel1);
    assign s_awid     = aw_sel1 ? {1'b1, m1_awid[ID_WIDTH-2:0]} : {1'b0, m0_awid[ID_WIDTH-2:0]};
    assign s_awaddr   = aw_sel1 ? m1_awaddr  : m0_awaddr;
    assign s_awlen    = aw_sel1 ? m1_awlen   : m0_awlen;
    assign s_awsize   = aw_sel1 ? m1_awsize  : m0_awsize;
    assign s_awburst  = aw_sel1 ? m1_awburst : m0_awburst;

    assign m0_awready = !w_own_full && aw_sel0 && s_awready;
    assign m1_awready = !w_own_full && aw_sel1 && s_awready;

    wire w_owner = w_own_mem[w_own_rd[1:0]];
    assign s_wvalid  = !w_own_empty && (w_owner ? m1_wvalid : m0_wvalid);
    assign s_wdata   = w_owner ? m1_wdata : m0_wdata;
    assign s_wstrb   = w_owner ? m1_wstrb : m0_wstrb;
    assign s_wlast   = w_owner ? m1_wlast : m0_wlast;
    assign m0_wready = !w_own_empty && !w_owner && s_wready;
    assign m1_wready = !w_own_empty &&  w_owner && s_wready;

    assign m0_bvalid = s_bvalid && !s_bid[ID_WIDTH-1];
    assign m1_bvalid = s_bvalid &&  s_bid[ID_WIDTH-1];
    assign m0_bid    = {1'b0, s_bid[ID_WIDTH-2:0]};
    assign m1_bid    = {1'b0, s_bid[ID_WIDTH-2:0]};
    assign m0_bresp  = s_bresp;
    assign m1_bresp  = s_bresp;
    assign s_bready  = s_bid[ID_WIDTH-1] ? m1_bready : m0_bready;

    //================== 2. 读通道仲裁 (AR + R 路由) ==================
    reg  ar_rr;
    wire ar_sel1 = m1_arvalid && (!m0_arvalid || ar_rr);
    wire ar_sel0 = m0_arvalid && (!m1_arvalid || !ar_rr);

    assign s_arvalid  = ar_sel0 || ar_sel1;
    assign s_arid     = ar_sel1 ? {1'b1, m1_arid[ID_WIDTH-2:0]} : {1'b0, m0_arid[ID_WIDTH-2:0]};
    assign s_araddr   = ar_sel1 ? m1_araddr  : m0_araddr;
    assign s_arlen    = ar_sel1 ? m1_arlen   : m0_arlen;
    assign s_arsize   = ar_sel1 ? m1_arsize  : m0_arsize;
    assign s_arburst  = ar_sel1 ? m1_arburst : m0_arburst;

    assign m0_arready = ar_sel0 && s_arready;
    assign m1_arready = ar_sel1 && s_arready;

    assign m0_rvalid  = s_rvalid && !s_rid[ID_WIDTH-1];
    assign m1_rvalid  = s_rvalid &&  s_rid[ID_WIDTH-1];
    assign m0_rid     = {1'b0, s_rid[ID_WIDTH-2:0]};
    assign m1_rid     = {1'b0, s_rid[ID_WIDTH-2:0]};
    assign m0_rdata   = s_rdata;
    assign m1_rdata   = s_rdata;
    assign m0_rresp   = s_rresp;
    assign m1_rresp   = s_rresp;
    assign m0_rlast   = s_rlast;
    assign m1_rlast   = s_rlast;
    assign s_rready   = s_rid[ID_WIDTH-1] ? m1_rready : m0_rready;

    //================== 3. 时序逻辑 ==================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_rr     <= 1'b0;
            ar_rr     <= 1'b0;
            w_own_mem <= 4'd0;
            w_own_wr  <= 3'd0;
            w_own_rd  <= 3'd0;
        end else begin
            if (s_awvalid && s_awready) begin
                w_own_mem[w_own_wr[1:0]] <= aw_sel1;
                w_own_wr                 <= w_own_wr + 3'd1;
                aw_rr                    <= ~aw_sel1;
            end
            if (s_wvalid && s_wready && s_wlast) begin
                w_own_rd <= w_own_rd + 3'd1;
            end
            if (s_arvalid && s_arready) begin
                ar_rr <= ~ar_sel1;
            end
        end
    end

endmodule

`default_nettype wire
