`timescale 1ns / 1ps
//=============================================================================================
// psram_axi4_async_wrap : 双时钟域 AXI4 PSRAM 封装（sys_clk AXI4 <-> ram_clk 高频 PHY/Core）
//
// 典型应用场景（VexRiscv RV32GC / MicroBlaze / SoC 主存）：
//  · sys_clk  = 80~100 MHz（CPU / Crossbar / AXI4 前端，时序轻松收敛）
//  · ram_clk  = 131.25 MHz（黄金已验证 PSRAM Core + DDR PHY，零改动满速运行）
//  · 中间通过可插拔 psram_native_cdc（4 路分布式 LUTRAM async_fifo，0 BRAM）桥接
//
// 复位要求：
//  · sys_rst_n 与 ram_rst_n 须来自统一系统复位源经各时钟域同步释放，不可单独热复位一侧。
//=============================================================================================

module psram_axi4_async_wrap #(
    parameter integer DATA_WIDTH        = 32,
    parameter integer ADDR_WIDTH        = 23,
    parameter integer USER_ADDR_LIMIT   = (1 << ADDR_WIDTH) - 1024,
    parameter integer ID_WIDTH          = 4,
    parameter integer BURST_BYTES       = 32,
    parameter integer CLK_FREQ_MHZ      = 131,
    parameter integer CLK_FREQ_HZ       = 0,
    parameter integer INIT_US           = 150,
    parameter integer INIT_RETRY        = 3,
    parameter integer EN_HAZARD_BARRIER = 1,
    parameter integer CMD_AW            = 3,
    parameter integer WCPL_AW           = 3,
    parameter integer WDATA_AW          = (BURST_BYTES <= 32) ? 5 : 7,
    parameter integer RDATA_AW          = (BURST_BYTES <= 32) ? 5 : 7
)(
    // ---- sys_clk 域（AXI4 从机端口）----
    input  wire                        sys_clk,
    input  wire                        sys_rst_n,

    input  wire [ID_WIDTH-1:0]         awid,
    input  wire [ADDR_WIDTH-1:0]       awaddr,
    input  wire [7:0]                  awlen,
    input  wire [2:0]                  awsize,
    input  wire [1:0]                  awburst,
    input  wire                        awvalid,
    output wire                        awready,

    input  wire [DATA_WIDTH-1:0]       wdata,
    input  wire [DATA_WIDTH/8-1:0]     wstrb,
    input  wire                        wlast,
    input  wire                        wvalid,
    output wire                        wready,

    output wire [ID_WIDTH-1:0]         bid,
    output wire [1:0]                  bresp,
    output wire                        bvalid,
    input  wire                        bready,

    input  wire [ID_WIDTH-1:0]         arid,
    input  wire [ADDR_WIDTH-1:0]       araddr,
    input  wire [7:0]                  arlen,
    input  wire [2:0]                  arsize,
    input  wire [1:0]                  arburst,
    input  wire                        arvalid,
    output wire                        arready,

    output wire [ID_WIDTH-1:0]         rid,
    output wire [DATA_WIDTH-1:0]       rdata,
    output wire [1:0]                  rresp,
    output wire                        rlast,
    output wire                        rvalid,
    input  wire                        rready,

    // sys_clk 域初始化完成标志（已同步）
    output wire                        init_done,

    // ---- ram_clk 域（PSRAM Core + QSPI PHY 事务端口）----
    input  wire                        ram_clk,
    input  wire                        ram_rst_n,

    output wire                        ram_init_done,
    output wire                        cal_pass,
    output wire [7:0]                  dbg_info,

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

    // sys_clk 域 Native 互连
    wire [ADDR_WIDTH-1:0] s_wr_addr;
    wire [LEN_W-1:0]      s_wr_len;
    wire [DATA_WIDTH-1:0] s_wr_data;
    wire                  s_wr_valid, s_wr_ready;
    wire                  s_wr_done,  s_wr_err;

    wire [ADDR_WIDTH-1:0] s_rd_addr;
    wire [LEN_W-1:0]      s_rd_len;
    wire                  s_rd_req,   s_rd_accept;
    wire [DATA_WIDTH-1:0] s_rd_data;
    wire                  s_rd_valid, s_rd_ready, s_rd_err;

    // ram_clk 域 Native 互连
    wire [ADDR_WIDTH-1:0] m_wr_addr;
    wire [LEN_W-1:0]      m_wr_len;
    wire [DATA_WIDTH-1:0] m_wr_data;
    wire                  m_wr_valid, m_wr_ready;
    wire                  m_wr_done,  m_wr_err;

    wire [ADDR_WIDTH-1:0] m_rd_addr;
    wire [LEN_W-1:0]      m_rd_len;
    wire                  m_rd_req,   m_rd_accept;
    wire [DATA_WIDTH-1:0] m_rd_data;
    wire                  m_rd_valid, m_rd_ready, m_rd_err;

    psram_axi4_to_native #(
        .DATA_WIDTH        (DATA_WIDTH),
        .ADDR_WIDTH        (ADDR_WIDTH),
        .USER_ADDR_LIMIT   (USER_ADDR_LIMIT),
        .ID_WIDTH          (ID_WIDTH),
        .BURST_BYTES       (BURST_BYTES),
        .EN_HAZARD_BARRIER (EN_HAZARD_BARRIER)
    ) u_axi4_to_native (
        .clk       (sys_clk),
        .rst_n     (sys_rst_n),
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
        .wr_addr   (s_wr_addr),
        .wr_len    (s_wr_len),
        .wr_data   (s_wr_data),
        .wr_valid  (s_wr_valid),
        .wr_ready  (s_wr_ready),
        .wr_done   (s_wr_done),
        .wr_err    (s_wr_err),
        .rd_addr   (s_rd_addr),
        .rd_len    (s_rd_len),
        .rd_req    (s_rd_req),
        .rd_accept (s_rd_accept),
        .rd_data   (s_rd_data),
        .rd_valid  (s_rd_valid),
        .rd_ready  (s_rd_ready),
        .rd_err    (s_rd_err)
    );

    psram_native_cdc #(
        .DW          (DATA_WIDTH),
        .AW          (ADDR_WIDTH),
        .BURST_BYTES (BURST_BYTES),
        .CMD_AW      (CMD_AW),
        .WCPL_AW     (WCPL_AW),
        .WDATA_AW    (WDATA_AW),
        .RDATA_AW    (RDATA_AW)
    ) u_native_cdc (
        .sys_clk     (sys_clk),
        .sys_rst_n   (sys_rst_n),
        .s_wr_addr   (s_wr_addr),
        .s_wr_len    (s_wr_len),
        .s_wr_data   (s_wr_data),
        .s_wr_valid  (s_wr_valid),
        .s_wr_ready  (s_wr_ready),
        .s_wr_done   (s_wr_done),
        .s_wr_err    (s_wr_err),
        .s_rd_addr   (s_rd_addr),
        .s_rd_len    (s_rd_len),
        .s_rd_req    (s_rd_req),
        .s_rd_accept (s_rd_accept),
        .s_rd_data   (s_rd_data),
        .s_rd_valid  (s_rd_valid),
        .s_rd_ready  (s_rd_ready),
        .s_rd_err    (s_rd_err),
        .s_init_done (init_done),
        .ram_clk     (ram_clk),
        .ram_rst_n   (ram_rst_n),
        .m_wr_addr   (m_wr_addr),
        .m_wr_len    (m_wr_len),
        .m_wr_data   (m_wr_data),
        .m_wr_valid  (m_wr_valid),
        .m_wr_ready  (m_wr_ready),
        .m_wr_done   (m_wr_done),
        .m_wr_err    (m_wr_err),
        .m_rd_addr   (m_rd_addr),
        .m_rd_len    (m_rd_len),
        .m_rd_req    (m_rd_req),
        .m_rd_accept (m_rd_accept),
        .m_rd_data   (m_rd_data),
        .m_rd_valid  (m_rd_valid),
        .m_rd_ready  (m_rd_ready),
        .m_rd_err    (m_rd_err),
        .m_init_done (ram_init_done)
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
        .clk           (ram_clk),
        .rst_n         (ram_rst_n),
        .wr_addr       (m_wr_addr),
        .wr_len        (m_wr_len),
        .wr_data       (m_wr_data),
        .wr_valid      (m_wr_valid),
        .wr_ready      (m_wr_ready),
        .rd_addr       (m_rd_addr),
        .rd_len        (m_rd_len),
        .rd_req        (m_rd_req),
        .rd_accept     (m_rd_accept),
        .rd_data       (m_rd_data),
        .rd_valid      (m_rd_valid),
        .rd_ready      (m_rd_ready),
        .init_done     (ram_init_done),
        .cal_pass      (cal_pass),
        .dbg_info      (dbg_info),
        .wr_full       (),
        .rd_busy       (),
        .wr_done       (m_wr_done),
        .wr_err        (m_wr_err),
        .rd_err        (m_rd_err),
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
