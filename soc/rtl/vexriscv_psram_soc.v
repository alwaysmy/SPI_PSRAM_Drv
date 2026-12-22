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

    VexRiscvPsramAxi4 u_cpu (
        .clk               (sys_clk),
        .resetn            (sys_rst_n),
        .timerInterrupt    (1'b0),
        .externalInterrupt (1'b0),
        .softwareInterrupt (1'b0),
        .iBusAxi_arvalid   (ib_arvalid),
        .iBusAxi_arready   (ib_arready),
        .iBusAxi_araddr    (ib_araddr),
        .iBusAxi_arid      (ib_arid),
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
        .iBusAxi_rid       (ib_rid),
        .iBusAxi_rresp     (ib_rresp),
        .iBusAxi_rlast     (ib_rlast),
        .dBusAxi_awvalid   (db_awvalid),
        .dBusAxi_awready   (db_awready),
        .dBusAxi_awaddr    (db_awaddr),
        .dBusAxi_awid      (db_awid),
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
        .dBusAxi_bid       (db_bid),
        .dBusAxi_bresp     (db_bresp),
        .dBusAxi_arvalid   (db_arvalid),
        .dBusAxi_arready   (db_arready),
        .dBusAxi_araddr    (db_araddr),
        .dBusAxi_arid      (db_arid),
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
        .dBusAxi_rid       (db_rid),
        .dBusAxi_rresp     (db_rresp),
        .dBusAxi_rlast     (db_rlast)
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
        .ADDR_WIDTH (14),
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
        .awid          (s1_awid),
        .awaddr        (s1_awaddr[22:0]),
        .awlen         (s1_awlen),
        .awsize        (s1_awsize),
        .awburst       (s1_awburst),
        .awvalid       (s1_awvalid),
        .awready       (s1_awready),
        .wdata         (s1_wdata),
        .wstrb         (s1_wstrb),
        .wlast         (s1_wlast),
        .wvalid        (s1_wvalid),
        .wready        (s1_wready),
        .bid           (s1_bid),
        .bresp         (s1_bresp),
        .bvalid        (s1_bvalid),
        .bready        (s1_bready),
        .arid          (s1_arid),
        .araddr        (s1_araddr[22:0]),
        .arlen         (s1_arlen),
        .arsize        (s1_arsize),
        .arburst       (s1_arburst),
        .arvalid       (s1_arvalid),
        .arready       (s1_arready),
        .rid           (s1_rid),
        .rdata         (s1_rdata),
        .rresp         (s1_rresp),
        .rlast         (s1_rlast),
        .rvalid        (s1_rvalid),
        .rready        (s1_rready),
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

    axi4_mmio_regs #(
        .ID_WIDTH  (4),
        .CLK_FREQ  (SYS_CLK_HZ),
        .BAUD_RATE (UART_BAUD)
    ) u_mmio (
        .clk               (sys_clk),
        .rst_n             (sys_rst_n),
        .s_axi_awid        (s2_awid), .s_axi_awaddr(s2_awaddr), .s_axi_awlen(s2_awlen), .s_axi_awsize(s2_awsize), .s_axi_awburst(s2_awburst), .s_axi_awvalid(s2_awvalid), .s_axi_awready(s2_awready),
        .s_axi_wdata       (s2_wdata), .s_axi_wstrb(s2_wstrb), .s_axi_wlast(s2_wlast), .s_axi_wvalid(s2_wvalid), .s_axi_wready(s2_wready),
        .s_axi_bid         (s2_bid), .s_axi_bresp(s2_bresp), .s_axi_bvalid(s2_bvalid), .s_axi_bready(s2_bready),
        .s_axi_arid        (s2_arid), .s_axi_araddr(s2_araddr), .s_axi_arlen(s2_arlen), .s_axi_arsize(s2_arsize), .s_axi_arburst(s2_arburst), .s_axi_arvalid(s2_arvalid), .s_axi_arready(s2_arready),
        .s_axi_rid         (s2_rid), .s_axi_rdata(s2_rdata), .s_axi_rresp(s2_rresp), .s_axi_rlast(s2_rlast), .s_axi_rvalid(s2_rvalid), .s_axi_rready(s2_rready),
        .psram_init_done   (init_done_sys),
        .psram_cal_pass_raw(cal_pass),
        .psram_dbg_info_raw(dbg_info),
        .uart_rx           (uart_rx),
        .uart_tx           (uart_tx),
        .led               (led),
        .sim_ctrl_wr       (sim_ctrl_wr),
        .sim_ctrl_data     (sim_ctrl_data)
    );

endmodule

`default_nettype wire
