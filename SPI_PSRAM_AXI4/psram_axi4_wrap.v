`timescale 1ns / 1ps
//=============================================================================================
// psram_axi4_wrap : 单时钟域 AXI4 全双工高性能存储端口封装（v3.1 薄封装，零 CDC 开销）
//
// 结构：
//  · psram_axi4_to_native（纯协议前端，4-bit 依赖位图 RAW/WAR + 4-credit 写限流）
//  · 直连 psram_ctrl_core（同频单时钟域，零跨时钟延迟与面积开销）
//  · 端口与参数与 v2.0/v3.0 完全向后兼容；异频应用请使用 psram_axi4_async_wrap
//=============================================================================================

module psram_axi4_wrap #(
    parameter integer DATA_WIDTH        = 32,
    parameter integer ADDR_WIDTH        = 23,
    parameter integer USER_ADDR_LIMIT   = (1 << ADDR_WIDTH) - 1024,
    parameter integer ID_WIDTH          = 4,
    parameter integer BURST_BYTES       = 32,
    parameter integer CLK_FREQ_MHZ      = 50,
    parameter integer CLK_FREQ_HZ       = 0,
    parameter integer INIT_US           = 150,
    parameter integer INIT_RETRY        = 3,
    parameter integer EN_HAZARD_BARRIER = 1
)(
    input  wire                        clk,
    input  wire                        rst_n,

    // ---- 写地址通道 ----
    input  wire [ID_WIDTH-1:0]         awid,
    input  wire [ADDR_WIDTH-1:0]       awaddr,
    input  wire [7:0]                  awlen,
    input  wire [2:0]                  awsize,
    input  wire [1:0]                  awburst,
    input  wire                        awvalid,
    output wire                        awready,
    // ---- 写数据通道 ----
    input  wire [DATA_WIDTH-1:0]       wdata,
    input  wire [DATA_WIDTH/8-1:0]     wstrb,
    input  wire                        wlast,
    input  wire                        wvalid,
    output wire                        wready,
    // ---- 写响应通道 ----
    output wire [ID_WIDTH-1:0]         bid,
    output wire [1:0]                  bresp,
    output wire                        bvalid,
    input  wire                        bready,

    // ---- 读地址通道 ----
    input  wire [ID_WIDTH-1:0]         arid,
    input  wire [ADDR_WIDTH-1:0]       araddr,
    input  wire [7:0]                  arlen,
    input  wire [2:0]                  arsize,
    input  wire [1:0]                  arburst,
    input  wire                        arvalid,
    output wire                        arready,
    // ---- 读数据通道 ----
    output wire [ID_WIDTH-1:0]         rid,
    output wire [DATA_WIDTH-1:0]       rdata,
    output wire [1:0]                  rresp,
    output wire                        rlast,
    output wire                        rvalid,
    input  wire                        rready,

    // ---- 状态 ----
    output wire                        init_done,
    output wire                        cal_pass,
    output wire [7:0]                  dbg_info,

    // ---- QSPI PHY 事务接口 ----
    output wire                        txn_req,
    output wire                        txn_wr,
    output wire [7:0]                  txn_cmd,
    output wire [23:0]                 txn_addr,
    output wire [15:0]                 txn_len,
    input  wire                        txn_gnt,
    input  wire                        txn_done,
    input  wire                        txn_err,
    output wire                        txn_qcmd,
    output wire [7:0]                  wbyte,
    output wire                        wbyte_valid,
    input  wire                        wbyte_ready,
    input  wire [7:0]                  rbyte,
    input  wire                        rbyte_valid,
    output wire                        rbyte_ready,
    output wire                        qpi_mode
);

    localparam integer LEN_W = $clog2(BURST_BYTES + 1);

    wire [ADDR_WIDTH-1:0] c_wr_addr, c_rd_addr;
    wire [LEN_W-1:0]      c_wr_len,  c_rd_len;
    wire [DATA_WIDTH-1:0] c_wr_data, c_rd_data;
    wire                  c_wr_valid, c_wr_ready;
    wire                  c_wr_done,  c_wr_err;
    wire                  c_rd_req,   c_rd_accept;
    wire                  c_rd_valid, c_rd_ready, c_rd_err;

    psram_axi4_to_native #(
        .DATA_WIDTH        (DATA_WIDTH),
        .ADDR_WIDTH        (ADDR_WIDTH),
        .USER_ADDR_LIMIT   (USER_ADDR_LIMIT),
        .ID_WIDTH          (ID_WIDTH),
        .BURST_BYTES       (BURST_BYTES),
        .EN_HAZARD_BARRIER (EN_HAZARD_BARRIER)
    ) u_axi4_to_native (
        .clk       (clk),
        .rst_n     (rst_n),
        .awid      (awid),
        .awaddr    (awaddr),
        .awlen     (awlen),
        .awsize    (awsize),
        .awburst   (awburst),
        .awvalid   (awvalid),
        .awready   (awready),
        .wdata     (wdata),
        .wstrb     (wstrb),
        .wlast     (wlast),
        .wvalid    (wvalid),
        .wready    (wready),
        .bid       (bid),
        .bresp     (bresp),
        .bvalid    (bvalid),
        .bready    (bready),
        .arid      (arid),
        .araddr    (araddr),
        .arlen     (arlen),
        .arsize    (arsize),
        .arburst   (arburst),
        .arvalid   (arvalid),
        .arready   (arready),
        .rid       (rid),
        .rdata     (rdata),
        .rresp     (rresp),
        .rlast     (rlast),
        .rvalid    (rvalid),
        .rready    (rready),
        .init_done (init_done),
        .wr_addr   (c_wr_addr),
        .wr_len    (c_wr_len),
        .wr_data   (c_wr_data),
        .wr_valid  (c_wr_valid),
        .wr_ready  (c_wr_ready),
        .wr_done   (c_wr_done),
        .wr_err    (c_wr_err),
        .rd_addr   (c_rd_addr),
        .rd_len    (c_rd_len),
        .rd_req    (c_rd_req),
        .rd_accept (c_rd_accept),
        .rd_data   (c_rd_data),
        .rd_valid  (c_rd_valid),
        .rd_ready  (c_rd_ready),
        .rd_err    (c_rd_err)
    );

    psram_ctrl_core #(
        .DW              (DATA_WIDTH),
        .AW              (ADDR_WIDTH),
        .BURST_BYTES     (BURST_BYTES),
        .CLK_FREQ_MHZ    (CLK_FREQ_MHZ),
        .CLK_FREQ_HZ     (CLK_FREQ_HZ),
        .INIT_US         (INIT_US),
        .INIT_RETRY      (INIT_RETRY),
        .EN_ACCEPT_ORDER (EN_HAZARD_BARRIER)
    ) u_core (
        .clk           (clk),
        .rst_n         (rst_n),
        .wr_addr       (c_wr_addr),
        .wr_len        (c_wr_len),
        .wr_data       (c_wr_data),
        .wr_valid      (c_wr_valid),
        .wr_ready      (c_wr_ready),
        .rd_addr       (c_rd_addr),
        .rd_len        (c_rd_len),
        .rd_req        (c_rd_req),
        .rd_accept     (c_rd_accept),
        .rd_data       (c_rd_data),
        .rd_valid      (c_rd_valid),
        .rd_ready      (c_rd_ready),
        .init_done     (init_done),
        .cal_pass      (cal_pass),
        .dbg_info      (dbg_info),
        .wr_full       (),
        .rd_busy       (),
        .wr_done       (c_wr_done),
        .wr_err        (c_wr_err),
        .rd_err        (c_rd_err),
        .o_txn_req     (txn_req),
        .o_txn_wr      (txn_wr),
        .o_txn_cmd     (txn_cmd),
        .o_txn_addr    (txn_addr),
        .o_txn_len     (txn_len),
        .i_txn_gnt     (txn_gnt),
        .i_txn_done    (txn_done),
        .i_txn_err     (txn_err),
        .o_txn_qcmd    (txn_qcmd),
        .o_wbyte       (wbyte),
        .o_wbyte_valid (wbyte_valid),
        .i_wbyte_ready (wbyte_ready),
        .i_rbyte       (rbyte),
        .i_rbyte_valid (rbyte_valid),
        .o_rbyte_ready (rbyte_ready),
        .o_qpi_mode    (qpi_mode)
    );

endmodule
