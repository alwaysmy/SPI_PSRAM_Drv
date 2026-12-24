`timescale 1ns / 1ps
//=============================================================================================
// vexriscv_psram_soc : VexRiscv (RV32IMAC + 4KB I/D-Cache + LR/SC + AMO) + PSRAM 最小 SoC
//
// 时钟架构：
//   · sys_clk  (80–100 MHz) : VexRiscv + rv_axi4_xbar + BootROM + simple_uart/MMIO + AXI4 前端
//   · ram_clk  (131.25 MHz) : psram_ctrl_core + psram_phy_ddr（通过 psram_axi4_async_wrap 异步桥接）
//=============================================================================================

`default_nettype none

module vexriscv_psram_soc #(
    parameter integer SYS_CLK_HZ      = 100_000_000,
    parameter integer UART_BAUD       = 115200,
    parameter integer RAM_CLK_MHZ     = 131,
    parameter integer RAM_CLK_HZ      = 131_250_000,
    parameter integer BURST_BYTES     = 256,
    parameter integer INIT_US         = 150,
    parameter integer USER_ADDR_LIMIT = (1 << 23) - 1024,
    parameter         ROM_HEX         = ""
)(
    input  wire        sys_clk,
    input  wire        sys_rst_n,
    input  wire        ram_clk,
    input  wire        ram_rst_n,

    // ---- 串口与 LED ----
    input  wire        uart_rx,
    output wire        uart_tx,
    output wire [1:0]  led,

    // ---- PSRAM 状态与 PHY 事务接口（供板顶层或仿真连接 psram_phy_ddr）----
    output wire        init_done_sys,
    output wire        ram_init_done,
    output wire        cal_pass,
    output wire [7:0]  dbg_info,

    output wire        txn_req,
    output wire        txn_wr,
    output wire [7:0]  txn_cmd,
    output wire [23:0] txn_addr,
    output wire [15:0] txn_len,
    input  wire        txn_gnt,
    input  wire        txn_done,
    input  wire        txn_err,
    output wire        txn_qcmd,
    output wire [7:0]  wbyte,
    output wire        wbyte_valid,
    input  wire        wbyte_ready,
    input  wire [7:0]  rbyte,
    input  wire        rbyte_valid,
    output wire        rbyte_ready,
    output wire        qpi_mode,

    // ---- 仿真观测口 ----
    output wire        sim_ctrl_wr,
    output wire [31:0] sim_ctrl_data
);

    // ---- VexRiscv IBus / DBus ----
    wire        ib_arvalid, ib_arready, ib_rvalid, ib_rready, ib_rlast;
    wire [31:0] ib_araddr, ib_rdata;
    wire [0:0]  ib_arid, ib_rid;
    wire [7:0]  ib_arlen;
    wire [2:0]  ib_arsize;
    wire [1:0]  ib_arburst, ib_rresp;

    wire        db_awvalid, db_awready, db_wvalid, db_wready, db_wlast, db_bvalid, db_bready;
    wire [31:0] db_awaddr, db_wdata;
    wire [0:0]  db_awid, db_bid;
    wire [7:0]  db_awlen;
    wire [2:0]  db_awsize;
    wire [1:0]  db_awburst, db_bresp;
    wire [3:0]  db_wstrb;

    wire        db_arvalid, db_arready, db_rvalid, db_rready, db_rlast;
    wire [31:0] db_araddr, db_rdata;
    wire [0:0]  db_arid, db_rid;
    wire [7:0]  db_arlen;
    wire [2:0]  db_arsize;
    wire [1:0]  db_arburst, db_rresp;

    wire        io_awvalid, io_awready, io_wvalid, io_wready, io_wlast, io_bvalid, io_bready;
    wire [31:0] io_awaddr, io_wdata;
    wire [7:0]  io_awlen;
    wire [2:0]  io_awsize;
    wire [1:0]  io_awburst, io_bresp;
    wire [3:0]  io_wstrb;

    wire        io_arvalid, io_arready, io_rvalid, io_rready, io_rlast;
    wire [31:0] io_araddr, io_rdata;
    wire [7:0]  io_arlen;
    wire [2:0]  io_arsize;
    wire [1:0]  io_arburst, io_rresp;

    assign ib_arid = 1'b0;
    assign db_awid = 1'b0;
    assign db_arid = 1'b0;

    VexiiRiscvPsramAxi4 u_cpu (
        .clk                     (sys_clk),
        .resetn                  (sys_rst_n),
        .debugResetn             (sys_rst_n),
        .jtag_clk                (1'b0),
        .jtagInstruction_tdi     (1'b0),
        .jtagInstruction_enable  (1'b0),
        .jtagInstruction_capture (1'b0),
        .jtagInstruction_shift   (1'b0),
        .jtagInstruction_update  (1'b0),
        .jtagInstruction_reset   (1'b1),
        .jtagInstruction_tdo     (),
        .ndmreset                (),
        .timerInterrupt          (1'b0),
        .externalInterrupt       (1'b0),
        .softwareInterrupt       (1'b0),
        .iBusAxi_arvalid   (ib_arvalid),
        .iBusAxi_arready   (ib_arready),
        .iBusAxi_araddr    (ib_araddr),
        .iBusAxi_arregion  (),
        .iBusAxi_arlen     (ib_arlen),
        .iBusAxi_arsize    (ib_arsize),
        .iBusAxi_arburst   (ib_arburst),
        .iBusAxi_arlock    (),
        .iBusAxi_arcache   (),
        .iBusAxi_arqos     (),
        .iBusAxi_arprot    (),
        .iBusAxi_rvalid    (ib_rvalid),
        .iBusAxi_rready    (ib_rready),
        .iBusAxi_rdata     (ib_rdata),
        .iBusAxi_rresp     (ib_rresp),
        .iBusAxi_rlast     (ib_rlast),
        .dBusAxi_awvalid   (db_awvalid),
        .dBusAxi_awready   (db_awready),
        .dBusAxi_awaddr    (db_awaddr),
        .dBusAxi_awregion  (),
        .dBusAxi_awlen     (db_awlen),
        .dBusAxi_awsize    (db_awsize),
        .dBusAxi_awburst   (db_awburst),
        .dBusAxi_awlock    (),
        .dBusAxi_awcache   (),
        .dBusAxi_awqos     (),
        .dBusAxi_awprot    (),
        .dBusAxi_wvalid    (db_wvalid),
        .dBusAxi_wready    (db_wready),
        .dBusAxi_wdata     (db_wdata),
        .dBusAxi_wstrb     (db_wstrb),
        .dBusAxi_wlast     (db_wlast),
        .dBusAxi_bvalid    (db_bvalid),
        .dBusAxi_bready    (db_bready),
        .dBusAxi_bresp     (db_bresp),
        .dBusAxi_arvalid   (db_arvalid),
        .dBusAxi_arready   (db_arready),
        .dBusAxi_araddr    (db_araddr),
        .dBusAxi_arregion  (),
        .dBusAxi_arlen     (db_arlen),
        .dBusAxi_arsize    (db_arsize),
        .dBusAxi_arburst   (db_arburst),
        .dBusAxi_arlock    (),
        .dBusAxi_arcache   (),
        .dBusAxi_arqos     (),
        .dBusAxi_arprot    (),
        .dBusAxi_rvalid    (db_rvalid),
        .dBusAxi_rready    (db_rready),
        .dBusAxi_rdata     (db_rdata),
        .dBusAxi_rresp     (db_rresp),
        .dBusAxi_rlast     (db_rlast),
        .ioBusAxi_awvalid  (io_awvalid),
        .ioBusAxi_awready  (io_awready),
        .ioBusAxi_awaddr   (io_awaddr),
        .ioBusAxi_awregion (),
        .ioBusAxi_awlen    (io_awlen),
        .ioBusAxi_awsize   (io_awsize),
        .ioBusAxi_awburst  (io_awburst),
        .ioBusAxi_awlock   (),
        .ioBusAxi_awcache  (),
        .ioBusAxi_awqos    (),
        .ioBusAxi_awprot   (),
        .ioBusAxi_wvalid   (io_wvalid),
        .ioBusAxi_wready   (io_wready),
        .ioBusAxi_wdata    (io_wdata),
        .ioBusAxi_wstrb    (io_wstrb),
        .ioBusAxi_wlast    (io_wlast),
        .ioBusAxi_bvalid   (io_bvalid),
        .ioBusAxi_bready   (io_bready),
        .ioBusAxi_bresp    (io_bresp),
        .ioBusAxi_arvalid  (io_arvalid),
        .ioBusAxi_arready  (io_arready),
        .ioBusAxi_araddr   (io_araddr),
        .ioBusAxi_arregion (),
        .ioBusAxi_arlen    (io_arlen),
        .ioBusAxi_arsize   (io_arsize),
        .ioBusAxi_arburst  (io_arburst),
        .ioBusAxi_arlock   (),
        .ioBusAxi_arcache  (),
        .ioBusAxi_arqos    (),
        .ioBusAxi_arprot   (),
        .ioBusAxi_rvalid   (io_rvalid),
        .ioBusAxi_rready   (io_rready),
        .ioBusAxi_rdata    (io_rdata),
        .ioBusAxi_rresp    (io_rresp),
        .ioBusAxi_rlast    (io_rlast)
    );

    // ---- 3 路从机 AXI4 互连线 ----
    wire [3:0]  s0_awid, s0_bid, s0_arid, s0_rid;
    wire [31:0] s0_awaddr, s0_wdata, s0_araddr, s0_rdata;
    wire [7:0]  s0_awlen, s0_arlen; wire [2:0] s0_awsize, s0_arsize;
    wire [1:0]  s0_awburst, s0_bresp, s0_arburst, s0_rresp; wire [3:0] s0_wstrb;
    wire        s0_awvalid, s0_awready, s0_wvalid, s0_wready, s0_wlast, s0_bvalid, s0_bready;
    wire        s0_arvalid, s0_arready, s0_rvalid, s0_rready, s0_rlast;

    wire [3:0]  s1_awid, s1_bid, s1_arid, s1_rid;
    wire [31:0] s1_awaddr, s1_wdata, s1_araddr, s1_rdata;
    wire [7:0]  s1_awlen, s1_arlen; wire [2:0] s1_awsize, s1_arsize;
    wire [1:0]  s1_awburst, s1_bresp, s1_arburst, s1_rresp; wire [3:0] s1_wstrb;
    wire        s1_awvalid, s1_awready, s1_wvalid, s1_wready, s1_wlast, s1_bvalid, s1_bready;
    wire        s1_arvalid, s1_arready, s1_rvalid, s1_rready, s1_rlast;

    wire [3:0]  s2_awid, s2_bid, s2_arid, s2_rid;
    wire [31:0] s2_awaddr, s2_wdata, s2_araddr, s2_rdata;
    wire [7:0]  s2_awlen, s2_arlen; wire [2:0] s2_awsize, s2_arsize;
    wire [1:0]  s2_awburst, s2_bresp, s2_arburst, s2_rresp; wire [3:0] s2_wstrb;
    wire        s2_awvalid, s2_awready, s2_wvalid, s2_wready, s2_wlast, s2_bvalid, s2_bready;
    wire        s2_arvalid, s2_arready, s2_rvalid, s2_rready, s2_rlast;

    rv_axi4_xbar #(.ID_WIDTH(4)) u_xbar (
        .clk(sys_clk), .rst_n(sys_rst_n),
        .m0_arid(ib_arid), .m0_araddr(ib_araddr), .m0_arlen(ib_arlen), .m0_arsize(ib_arsize), .m0_arburst(ib_arburst),
        .m0_arvalid(ib_arvalid), .m0_arready(ib_arready),
        .m0_rid(ib_rid), .m0_rdata(ib_rdata), .m0_rresp(ib_rresp), .m0_rlast(ib_rlast), .m0_rvalid(ib_rvalid), .m0_rready(ib_rready),
        .m1_awid(db_awid), .m1_awaddr(db_awaddr), .m1_awlen(db_awlen), .m1_awsize(db_awsize), .m1_awburst(db_awburst),
        .m1_awvalid(db_awvalid), .m1_awready(db_awready),
        .m1_wdata(db_wdata), .m1_wstrb(db_wstrb), .m1_wlast(db_wlast), .m1_wvalid(db_wvalid), .m1_wready(db_wready),
        .m1_bid(db_bid), .m1_bresp(db_bresp), .m1_bvalid(db_bvalid), .m1_bready(db_bready),
        .m1_arid(db_arid), .m1_araddr(db_araddr), .m1_arlen(db_arlen), .m1_arsize(db_arsize), .m1_arburst(db_arburst),
        .m1_arvalid(db_arvalid), .m1_arready(db_arready),
        .m1_rid(db_rid), .m1_rdata(db_rdata), .m1_rresp(db_rresp), .m1_rlast(db_rlast), .m1_rvalid(db_rvalid), .m1_rready(db_rready),

        .s0_awid(s0_awid), .s0_awaddr(s0_awaddr), .s0_awlen(s0_awlen), .s0_awsize(s0_awsize), .s0_awburst(s0_awburst), .s0_awvalid(s0_awvalid), .s0_awready(s0_awready),
        .s0_wdata(s0_wdata), .s0_wstrb(s0_wstrb), .s0_wlast(s0_wlast), .s0_wvalid(s0_wvalid), .s0_wready(s0_wready),
        .s0_bid(s0_bid), .s0_bresp(s0_bresp), .s0_bvalid(s0_bvalid), .s0_bready(s0_bready),
        .s0_arid(s0_arid), .s0_araddr(s0_araddr), .s0_arlen(s0_arlen), .s0_arsize(s0_arsize), .s0_arburst(s0_arburst), .s0_arvalid(s0_arvalid), .s0_arready(s0_arready),
        .s0_rid(s0_rid), .s0_rdata(s0_rdata), .s0_rresp(s0_rresp), .s0_rlast(s0_rlast), .s0_rvalid(s0_rvalid), .s0_rready(s0_rready),

        .s1_awid(s1_awid), .s1_awaddr(s1_awaddr), .s1_awlen(s1_awlen), .s1_awsize(s1_awsize), .s1_awburst(s1_awburst), .s1_awvalid(s1_awvalid), .s1_awready(s1_awready),
        .s1_wdata(s1_wdata), .s1_wstrb(s1_wstrb), .s1_wlast(s1_wlast), .s1_wvalid(s1_wvalid), .s1_wready(s1_wready),
        .s1_bid(s1_bid), .s1_bresp(s1_bresp), .s1_bvalid(s1_bvalid), .s1_bready(s1_bready),
        .s1_arid(s1_arid), .s1_araddr(s1_araddr), .s1_arlen(s1_arlen), .s1_arsize(s1_arsize), .s1_arburst(s1_arburst), .s1_arvalid(s1_arvalid), .s1_arready(s1_arready),
        .s1_rid(s1_rid), .s1_rdata(s1_rdata), .s1_rresp(s1_rresp), .s1_rlast(s1_rlast), .s1_rvalid(s1_rvalid), .s1_rready(s1_rready),

        .s2_awid(s2_awid), .s2_awaddr(s2_awaddr), .s2_awlen(s2_awlen), .s2_awsize(s2_awsize), .s2_awburst(s2_awburst), .s2_awvalid(s2_awvalid), .s2_awready(s2_awready),
        .s2_wdata(s2_wdata), .s2_wstrb(s2_wstrb), .s2_wlast(s2_wlast), .s2_wvalid(s2_wvalid), .s2_wready(s2_wready),
        .s2_bid(s2_bid), .s2_bresp(s2_bresp), .s2_bvalid(s2_bvalid), .s2_bready(s2_bready),
        .s2_arid(s2_arid), .s2_araddr(s2_araddr), .s2_arlen(s2_arlen), .s2_arsize(s2_arsize), .s2_arburst(s2_arburst), .s2_arvalid(s2_arvalid), .s2_arready(s2_arready),
        .s2_rid(s2_rid), .s2_rdata(s2_rdata), .s2_rresp(s2_rresp), .s2_rlast(s2_rlast), .s2_rvalid(s2_rvalid), .s2_rready(s2_rready)
    );

    axi4_bootrom #(
        .ADDR_WIDTH (15),
        .ID_WIDTH   (4),
        .INIT_HEX   (ROM_HEX)
    ) u_bootrom (
        .clk(sys_clk), .rst_n(sys_rst_n),
        .s_axi_awid(s0_awid), .s_axi_awaddr(s0_awaddr), .s_axi_awlen(s0_awlen), .s_axi_awsize(s0_awsize), .s_axi_awburst(s0_awburst), .s_axi_awvalid(s0_awvalid), .s_axi_awready(s0_awready),
        .s_axi_wdata(s0_wdata), .s_axi_wstrb(s0_wstrb), .s_axi_wlast(s0_wlast), .s_axi_wvalid(s0_wvalid), .s_axi_wready(s0_wready),
        .s_axi_bid(s0_bid), .s_axi_bresp(s0_bresp), .s_axi_bvalid(s0_bvalid), .s_axi_bready(s0_bready),
        .s_axi_arid(s0_arid), .s_axi_araddr(s0_araddr), .s_axi_arlen(s0_arlen), .s_axi_arsize(s0_arsize), .s_axi_arburst(s0_arburst), .s_axi_arvalid(s0_arvalid), .s_axi_arready(s0_arready),
        .s_axi_rid(s0_rid), .s_axi_rdata(s0_rdata), .s_axi_rresp(s0_rresp), .s_axi_rlast(s0_rlast), .s_axi_rvalid(s0_rvalid), .s_axi_rready(s0_rready)
    );

    // ---- 64 KB 统一写回式 L2 Cache (位于 Xbar S1 与 PSRAM AXI4 前端之间) ----
    wire [3:0]  l2_awid, l2_bid, l2_arid, l2_rid;
    wire [22:0] l2_awaddr, l2_araddr;
    wire [31:0] l2_wdata, l2_rdata;
    wire [7:0]  l2_awlen, l2_arlen;
    wire [2:0]  l2_awsize, l2_arsize;
    wire [1:0]  l2_awburst, l2_bresp, l2_arburst, l2_rresp;
    wire [3:0]  l2_wstrb;
    wire        l2_awvalid, l2_awready, l2_wvalid, l2_wready, l2_wlast, l2_bvalid, l2_bready;
    wire        l2_arvalid, l2_arready, l2_rvalid, l2_rready, l2_rlast;
    wire        l2_flush_req, l2_flush_inv, l2_flush_busy, l2_stat_clr;
    wire [31:0] l2_stat_hits, l2_stat_misses, l2_stat_wb;

    axi4_l2_wb_cache #(
        .ADDR_WIDTH      (23),
        .ID_WIDTH        (4),
        .SET_BITS        (10),
        .USER_ADDR_LIMIT (USER_ADDR_LIMIT)
    ) u_l2_cache (
        .clk           (sys_clk),
        .rst_n         (sys_rst_n),
        .s_axi_awid    (s1_awid), .s_axi_awaddr(s1_awaddr[22:0]), .s_axi_awlen(s1_awlen), .s_axi_awsize(s1_awsize), .s_axi_awburst(s1_awburst), .s_axi_awvalid(s1_awvalid), .s_axi_awready(s1_awready),
        .s_axi_wdata   (s1_wdata), .s_axi_wstrb(s1_wstrb), .s_axi_wlast(s1_wlast), .s_axi_wvalid(s1_wvalid), .s_axi_wready(s1_wready),
        .s_axi_bid     (s1_bid), .s_axi_bresp(s1_bresp), .s_axi_bvalid(s1_bvalid), .s_axi_bready(s1_bready),
        .s_axi_arid    (s1_arid), .s_axi_araddr(s1_araddr[22:0]), .s_axi_arlen(s1_arlen), .s_axi_arsize(s1_arsize), .s_axi_arburst(s1_arburst), .s_axi_arvalid(s1_arvalid), .s_axi_arready(s1_arready),
        .s_axi_rid     (s1_rid), .s_axi_rdata(s1_rdata), .s_axi_rresp(s1_rresp), .s_axi_rlast(s1_rlast), .s_axi_rvalid(s1_rvalid), .s_axi_rready(s1_rready),
        .m_axi_awid    (l2_awid), .m_axi_awaddr(l2_awaddr), .m_axi_awlen(l2_awlen), .m_axi_awsize(l2_awsize), .m_axi_awburst(l2_awburst), .m_axi_awvalid(l2_awvalid), .m_axi_awready(l2_awready),
        .m_axi_wdata   (l2_wdata), .m_axi_wstrb(l2_wstrb), .m_axi_wlast(l2_wlast), .m_axi_wvalid(l2_wvalid), .m_axi_wready(l2_wready),
        .m_axi_bid     (l2_bid), .m_axi_bresp(l2_bresp), .m_axi_bvalid(l2_bvalid), .m_axi_bready(l2_bready),
        .m_axi_arid    (l2_arid), .m_axi_araddr(l2_araddr), .m_axi_arlen(l2_arlen), .m_axi_arsize(l2_arsize), .m_axi_arburst(l2_arburst), .m_axi_arvalid(l2_arvalid), .m_axi_arready(l2_arready),
        .m_axi_rid     (l2_rid), .m_axi_rdata(l2_rdata), .m_axi_rresp(l2_rresp), .m_axi_rlast(l2_rlast), .m_axi_rvalid(l2_rvalid), .m_axi_rready(l2_rready),
        .flush_req     (l2_flush_req),
        .flush_inv     (l2_flush_inv),
        .flush_busy    (l2_flush_busy),
        .stat_clr      (l2_stat_clr),
        .stat_hits     (l2_stat_hits),
        .stat_misses   (l2_stat_misses),
        .stat_wb       (l2_stat_wb)
    );

    // ---- 256B 突发 AXI4 DMA（旁路 L2）+ 2:1 AXI4 仲裁器 -> u_psram ----
    wire        dma_start, dma_fill_inc, dma_busy, dma_done, dma_err;
    wire [1:0]  dma_mode;
    wire [22:0] dma_src, dma_dst;
    wire [23:0] dma_len_bytes;
    wire [31:0] dma_fill_val, dma_cycles, dma_result;

    wire [3:0]  dm_awid, dm_bid, dm_arid, dm_rid;
    wire [22:0] dm_awaddr, dm_araddr;
    wire [31:0] dm_wdata, dm_rdata;
    wire [7:0]  dm_awlen, dm_arlen;
    wire [2:0]  dm_awsize, dm_arsize;
    wire [1:0]  dm_awburst, dm_bresp, dm_arburst, dm_rresp;
    wire [3:0]  dm_wstrb;
    wire        dm_awvalid, dm_awready, dm_wvalid, dm_wready, dm_wlast, dm_bvalid, dm_bready;
    wire        dm_arvalid, dm_arready, dm_rvalid, dm_rready, dm_rlast;

    axi4_psram_dma #(
        .ADDR_WIDTH (23),
        .ID_WIDTH   (4)
    ) u_psram_dma (
        .clk           (sys_clk),
        .rst_n         (sys_rst_n),
        .cfg_start     (dma_start),
        .cfg_mode      (dma_mode),
        .cfg_fill_inc  (dma_fill_inc),
        .cfg_src       (dma_src),
        .cfg_dst       (dma_dst),
        .cfg_len_bytes (dma_len_bytes),
        .cfg_fill_val  (dma_fill_val),
        .dma_busy      (dma_busy),
        .dma_done      (dma_done),
        .dma_err       (dma_err),
        .dma_cycles    (dma_cycles),
        .dma_result    (dma_result),
        .m_axi_awid    (dm_awid), .m_axi_awaddr(dm_awaddr), .m_axi_awlen(dm_awlen), .m_axi_awsize(dm_awsize), .m_axi_awburst(dm_awburst), .m_axi_awvalid(dm_awvalid), .m_axi_awready(dm_awready),
        .m_axi_wdata   (dm_wdata), .m_axi_wstrb(dm_wstrb), .m_axi_wlast(dm_wlast), .m_axi_wvalid(dm_wvalid), .m_axi_wready(dm_wready),
        .m_axi_bid     (dm_bid), .m_axi_bresp(dm_bresp), .m_axi_bvalid(dm_bvalid), .m_axi_bready(dm_bready),
        .m_axi_arid    (dm_arid), .m_axi_araddr(dm_araddr), .m_axi_arlen(dm_arlen), .m_axi_arsize(dm_arsize), .m_axi_arburst(dm_arburst), .m_axi_arvalid(dm_arvalid), .m_axi_arready(dm_arready),
        .m_axi_rid     (dm_rid), .m_axi_rdata(dm_rdata), .m_axi_rresp(dm_rresp), .m_axi_rlast(dm_rlast), .m_axi_rvalid(dm_rvalid), .m_axi_rready(dm_rready)
    );

    wire [3:0]  pm_awid, pm_bid, pm_arid, pm_rid;
    wire [22:0] pm_awaddr, pm_araddr;
    wire [31:0] pm_wdata, pm_rdata;
    wire [7:0]  pm_awlen, pm_arlen;
    wire [2:0]  pm_awsize, pm_arsize;
    wire [1:0]  pm_awburst, pm_bresp, pm_arburst, pm_rresp;
    wire [3:0]  pm_wstrb;
    wire        pm_awvalid, pm_awready, pm_wvalid, pm_wready, pm_wlast, pm_bvalid, pm_bready;
    wire        pm_arvalid, pm_arready, pm_rvalid, pm_rready, pm_rlast;

    axi4_psram_arb #(
        .ADDR_WIDTH (23),
        .ID_WIDTH   (4)
    ) u_psram_arb (
        .clk        (sys_clk),
        .rst_n      (sys_rst_n),
        .m0_awid    (l2_awid), .m0_awaddr(l2_awaddr), .m0_awlen(l2_awlen), .m0_awsize(l2_awsize), .m0_awburst(l2_awburst), .m0_awvalid(l2_awvalid), .m0_awready(l2_awready),
        .m0_wdata   (l2_wdata), .m0_wstrb(l2_wstrb), .m0_wlast(l2_wlast), .m0_wvalid(l2_wvalid), .m0_wready(l2_wready),
        .m0_bid     (l2_bid), .m0_bresp(l2_bresp), .m0_bvalid(l2_bvalid), .m0_bready(l2_bready),
        .m0_arid    (l2_arid), .m0_araddr(l2_araddr), .m0_arlen(l2_arlen), .m0_arsize(l2_arsize), .m0_arburst(l2_arburst), .m0_arvalid(l2_arvalid), .m0_arready(l2_arready),
        .m0_rid     (l2_rid), .m0_rdata(l2_rdata), .m0_rresp(l2_rresp), .m0_rlast(l2_rlast), .m0_rvalid(l2_rvalid), .m0_rready(l2_rready),
        .m1_awid    (dm_awid), .m1_awaddr(dm_awaddr), .m1_awlen(dm_awlen), .m1_awsize(dm_awsize), .m1_awburst(dm_awburst), .m1_awvalid(dm_awvalid), .m1_awready(dm_awready),
        .m1_wdata   (dm_wdata), .m1_wstrb(dm_wstrb), .m1_wlast(dm_wlast), .m1_wvalid(dm_wvalid), .m1_wready(dm_wready),
        .m1_bid     (dm_bid), .m1_bresp(dm_bresp), .m1_bvalid(dm_bvalid), .m1_bready(dm_bready),
        .m1_arid    (dm_arid), .m1_araddr(dm_araddr), .m1_arlen(dm_arlen), .m1_arsize(dm_arsize), .m1_arburst(dm_arburst), .m1_arvalid(dm_arvalid), .m1_arready(dm_arready),
        .m1_rid     (dm_rid), .m1_rdata(dm_rdata), .m1_rresp(dm_rresp), .m1_rlast(dm_rlast), .m1_rvalid(dm_rvalid), .m1_rready(dm_rready),
        .s_awid     (pm_awid), .s_awaddr(pm_awaddr), .s_awlen(pm_awlen), .s_awsize(pm_awsize), .s_awburst(pm_awburst), .s_awvalid(pm_awvalid), .s_awready(pm_awready),
        .s_wdata    (pm_wdata), .s_wstrb(pm_wstrb), .s_wlast(pm_wlast), .s_wvalid(pm_wvalid), .s_wready(pm_wready),
        .s_bid      (pm_bid), .s_bresp(pm_bresp), .s_bvalid(pm_bvalid), .s_bready(pm_bready),
        .s_arid     (pm_arid), .s_araddr(pm_araddr), .s_arlen(pm_arlen), .s_arsize(pm_arsize), .s_arburst(pm_arburst), .s_arvalid(pm_arvalid), .s_arready(pm_arready),
        .s_rid      (pm_rid), .s_rdata(pm_rdata), .s_rresp(pm_rresp), .s_rlast(pm_rlast), .s_rvalid(pm_rvalid), .s_rready(pm_rready)
    );

    psram_axi4_async_wrap #(
        .DATA_WIDTH        (32),
        .ADDR_WIDTH        (23),
        .USER_ADDR_LIMIT   (USER_ADDR_LIMIT),
        .ID_WIDTH          (4),
        .BURST_BYTES       (BURST_BYTES),
        .CLK_FREQ_MHZ      (RAM_CLK_MHZ),
        .CLK_FREQ_HZ       (RAM_CLK_HZ),
        .INIT_US           (INIT_US),
        .EN_HAZARD_BARRIER (1)
    ) u_psram (
        .sys_clk       (sys_clk),
        .sys_rst_n     (sys_rst_n),
        .awid          (pm_awid),
        .awaddr        (pm_awaddr),
        .awlen         (pm_awlen),
        .awsize        (pm_awsize),
        .awburst       (pm_awburst),
        .awvalid       (pm_awvalid),
        .awready       (pm_awready),
        .wdata         (pm_wdata),
        .wstrb         (pm_wstrb),
        .wlast         (pm_wlast),
        .wvalid        (pm_wvalid),
        .wready        (pm_wready),
        .bid           (pm_bid),
        .bresp         (pm_bresp),
        .bvalid        (pm_bvalid),
        .bready        (pm_bready),
        .arid          (pm_arid),
        .araddr        (pm_araddr),
        .arlen         (pm_arlen),
        .arsize        (pm_arsize),
        .arburst       (pm_arburst),
        .arvalid       (pm_arvalid),
        .arready       (pm_arready),
        .rid           (pm_rid),
        .rdata         (pm_rdata),
        .rresp         (pm_rresp),
        .rlast         (pm_rlast),
        .rvalid        (pm_rvalid),
        .rready        (pm_rready),
        .init_done     (init_done_sys),
        .ram_clk       (ram_clk),
        .ram_rst_n     (ram_rst_n),
        .ram_init_done (ram_init_done),
        .cal_pass      (cal_pass),
        .dbg_info      (dbg_info),
        .txn_req       (txn_req),
        .txn_wr        (txn_wr),
        .txn_cmd       (txn_cmd),
        .txn_addr      (txn_addr),
        .txn_len       (txn_len),
        .txn_gnt       (txn_gnt),
        .txn_done      (txn_done),
        .txn_err       (txn_err),
        .txn_qcmd      (txn_qcmd),
        .wbyte         (wbyte),
        .wbyte_valid   (wbyte_valid),
        .wbyte_ready   (wbyte_ready),
        .rbyte         (rbyte),
        .rbyte_valid   (rbyte_valid),
        .rbyte_ready   (rbyte_ready),
        .qpi_mode      (qpi_mode)
    );

    // VexiiRiscv Non-Cacheable IO 直连 u_mmio，Xbar S2 安全空接
    assign s2_awready = 1'b1; assign s2_wready = 1'b1;
    assign s2_bid = 4'd0; assign s2_bresp = 2'b10; assign s2_bvalid = 1'b0;
    assign s2_arready = 1'b1;
    assign s2_rid = 4'd0; assign s2_rdata = 32'd0; assign s2_rresp = 2'b10; assign s2_rlast = 1'b1; assign s2_rvalid = 1'b0;

    axi4_mmio_regs #(
        .ID_WIDTH  (4),
        .CLK_FREQ  (SYS_CLK_HZ),
        .BAUD_RATE (UART_BAUD)
    ) u_mmio (
        .clk               (sys_clk),
        .rst_n             (sys_rst_n),
        .s_axi_awid        (4'd0), .s_axi_awaddr(io_awaddr), .s_axi_awlen(io_awlen), .s_axi_awsize(io_awsize), .s_axi_awburst(io_awburst), .s_axi_awvalid(io_awvalid), .s_axi_awready(io_awready),
        .s_axi_wdata       (io_wdata), .s_axi_wstrb(io_wstrb), .s_axi_wlast(io_wlast), .s_axi_wvalid(io_wvalid), .s_axi_wready(io_wready),
        .s_axi_bid         (), .s_axi_bresp(io_bresp), .s_axi_bvalid(io_bvalid), .s_axi_bready(io_bready),
        .s_axi_arid        (4'd0), .s_axi_araddr(io_araddr), .s_axi_arlen(io_arlen), .s_axi_arsize(io_arsize), .s_axi_arburst(io_arburst), .s_axi_arvalid(io_arvalid), .s_axi_arready(io_arready),
        .s_axi_rid         (), .s_axi_rdata(io_rdata), .s_axi_rresp(io_rresp), .s_axi_rlast(io_rlast), .s_axi_rvalid(io_rvalid), .s_axi_rready(io_rready),
        .psram_init_done   (init_done_sys),
        .psram_cal_pass_raw(cal_pass),
        .psram_dbg_info_raw(dbg_info),
        .uart_rx           (uart_rx),
        .uart_tx           (uart_tx),
        .led               (led),
        .l2_flush_req      (l2_flush_req),
        .l2_flush_inv      (l2_flush_inv),
        .l2_flush_busy     (l2_flush_busy),
        .l2_stat_clr       (l2_stat_clr),
        .l2_stat_hits      (l2_stat_hits),
        .l2_stat_misses    (l2_stat_misses),
        .l2_stat_wb        (l2_stat_wb),
        .dma_start         (dma_start),
        .dma_mode          (dma_mode),
        .dma_fill_inc      (dma_fill_inc),
        .dma_src           (dma_src),
        .dma_dst           (dma_dst),
        .dma_len_bytes     (dma_len_bytes),
        .dma_fill_val      (dma_fill_val),
        .dma_busy          (dma_busy),
        .dma_done          (dma_done),
        .dma_err           (dma_err),
        .dma_cycles        (dma_cycles),
        .dma_result        (dma_result),
        .sim_ctrl_wr       (sim_ctrl_wr),
        .sim_ctrl_data     (sim_ctrl_data)
    );

endmodule

`default_nettype wire
