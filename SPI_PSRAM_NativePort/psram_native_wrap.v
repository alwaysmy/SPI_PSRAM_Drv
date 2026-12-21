`timescale 1ns / 1ps
//=============================================================================================
// psram_native_wrap : Native 端口封装（SPI_PSRAM_NativePort 交付件）
//
// 定位：对 psram_ctrl_core 的集成外壳——同名端口整理为规范的 native 存储端口，
//       补充系统级观测信号；单时钟域版本（wr_clk/rd_clk 异步 CDC 见 doc/01 §8 后续规划）。
//
// 端口语义与 core 完全一致（详见 rtl/core/psram_ctrl_core.v 头注释）：
//  · 写：第一拍 {wr_addr, wr_len, wr_data}，随后 ceil(wr_len/BPB) 拍数据，valid/ready
//  · 读：rd_req 登记（rd_accept 打拍），数据 ceil(rd_len/BPB) 拍流式返回
//  · init_done=0 期间 wr_ready 恒 0、读请求被忽略
//=============================================================================================

module psram_native_wrap #(
    parameter integer DW           = 32,    // 数据位宽（8 的倍数）
    parameter integer AW           = 23,    // 字节地址位宽（8MB）
    parameter integer BURST_BYTES  = 32,    // 单笔最大字节数（DW/8 的倍数）
    parameter integer CLK_FREQ_MHZ = 50,
    parameter integer CLK_FREQ_HZ  = 0,     // 非零时优先生效（如 131250000）
    parameter integer INIT_US      = 150,
    parameter integer INIT_RETRY   = 3
)(
    input  wire                        clk,
    input  wire                        rst_n,      // 建议来自 PLL locked 同步复位

    // ---- 写口 ----
    input  wire [AW-1:0]               wr_addr,
    input  wire [$clog2(BURST_BYTES+1)-1:0] wr_len,
    input  wire [DW-1:0]               wr_data,
    input  wire                        wr_valid,
    output wire                        wr_ready,

    // ---- 读口 ----
    input  wire [AW-1:0]               rd_addr,
    input  wire [$clog2(BURST_BYTES+1)-1:0] rd_len,
    input  wire                        rd_req,
    output wire                        rd_accept,
    output wire [DW-1:0]               rd_data,
    output wire                        rd_valid,
    input  wire                        rd_ready,

    // ---- 状态观测 ----
    output wire                        init_done,   // 初始化完成，可开始访问
    output wire                        cal_pass,    // 预留（>84MHz 采样训练）
    output wire [7:0]                  dbg_info,    // bit0=ID失败锁定 bit1=PHY错误
    output wire                        wr_busy,     // 写通道有在飞/待发事务
    output wire                        rd_busy,     // 读通道有在飞/待流出数据

    // ---- QSPI PHY 事务接口（对接 psram_phy / 自有 SPI FIFO 桥）----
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

    psram_ctrl_core #(
        .DW           (DW),
        .AW           (AW),
        .BURST_BYTES  (BURST_BYTES),
        .CLK_FREQ_MHZ (CLK_FREQ_MHZ),
        .CLK_FREQ_HZ  (CLK_FREQ_HZ),
        .INIT_US      (INIT_US),
        .INIT_RETRY   (INIT_RETRY)
    ) u_core (
        .clk           (clk),
        .rst_n         (rst_n),
        .wr_addr       (wr_addr),
        .wr_len        (wr_len),
        .wr_data       (wr_data),
        .wr_valid      (wr_valid),
        .wr_ready      (wr_ready),
        .rd_addr       (rd_addr),
        .rd_len        (rd_len),
        .rd_req        (rd_req),
        .rd_accept     (rd_accept),
        .rd_data       (rd_data),
        .rd_valid      (rd_valid),
        .rd_ready      (rd_ready),
        .init_done     (init_done),
        .cal_pass      (cal_pass),
        .dbg_info      (dbg_info),
        .wr_full       (wr_busy),
        .rd_busy       (rd_busy),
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
