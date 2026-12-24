`timescale 1ns / 1ps
//=============================================================================================
// axi4_io_demux : 1-to-4 轻量 Non-Cacheable IO AXI4 译码分配器
//
// 地址映射：
//   S0 : 0x0C00_0000 - 0x0CFF_FFFF (PLIC)
//   S1 : 0x1000_0000 - 0x1000_FFFF (NS16550A UART)
//   S2 : 0x1100_0000 - 0x1100_FFFF (CLINT)
//   S3 : 其余 (0xF000_0000 SoC MMIO)
//=============================================================================================

`default_nettype none

module axi4_io_demux (
    input  wire        clk,
    input  wire        rst_n,

    // 主机输入（来自 CPU ioBusAxi）
    input  wire [31:0] m_awaddr,
    input  wire [7:0]  m_awlen,
    input  wire [2:0]  m_awsize,
    input  wire [1:0]  m_awburst,
    input  wire        m_awvalid,
    output wire        m_awready,

    input  wire [31:0] m_wdata,
    input  wire [3:0]  m_wstrb,
    input  wire        m_wlast,
    input  wire        m_wvalid,
    output wire        m_wready,

    output wire [1:0]  m_bresp,
    output wire        m_bvalid,
    input  wire        m_bready,

    input  wire [31:0] m_araddr,
    input  wire [7:0]  m_arlen,
    input  wire [2:0]  m_arsize,
    input  wire [1:0]  m_arburst,
    input  wire        m_arvalid,
    output wire        m_arready,

    output wire [31:0] m_rdata,
    output wire [1:0]  m_rresp,
    output wire        m_rlast,
    output wire        m_rvalid,
    input  wire        m_rready,

    // S0: PLIC
    output wire [31:0] s0_awaddr, output wire [7:0] s0_awlen, output wire [2:0] s0_awsize, output wire [1:0] s0_awburst,
    output wire        s0_awvalid, input  wire s0_awready,
    output wire [31:0] s0_wdata,  output wire [3:0] s0_wstrb, output wire s0_wlast, output wire s0_wvalid, input wire s0_wready,
    input  wire [1:0]  s0_bresp,  input  wire s0_bvalid, output wire s0_bready,
    output wire [31:0] s0_araddr, output wire [7:0] s0_arlen, output wire [2:0] s0_arsize, output wire [1:0] s0_arburst,
    output wire        s0_arvalid, input  wire s0_arready,
    input  wire [31:0] s0_rdata,  input  wire [1:0] s0_rresp, input wire s0_rlast, input wire s0_rvalid, output wire s0_rready,

    // S1: UART16550A
    output wire [31:0] s1_awaddr, output wire [7:0] s1_awlen, output wire [2:0] s1_awsize, output wire [1:0] s1_awburst,
    output wire        s1_awvalid, input  wire s1_awready,
    output wire [31:0] s1_wdata,  output wire [3:0] s1_wstrb, output wire s1_wlast, output wire s1_wvalid, input wire s1_wready,
    input  wire [1:0]  s1_bresp,  input  wire s1_bvalid, output wire s1_bready,
    output wire [31:0] s1_araddr, output wire [7:0] s1_arlen, output wire [2:0] s1_arsize, output wire [1:0] s1_arburst,
    output wire        s1_arvalid, input  wire s1_arready,
    input  wire [31:0] s1_rdata,  input  wire [1:0] s1_rresp, input wire s1_rlast, input wire s1_rvalid, output wire s1_rready,

    // S2: CLINT
    output wire [31:0] s2_awaddr, output wire [7:0] s2_awlen, output wire [2:0] s2_awsize, output wire [1:0] s2_awburst,
    output wire        s2_awvalid, input  wire s2_awready,
    output wire [31:0] s2_wdata,  output wire [3:0] s2_wstrb, output wire s2_wlast, output wire s2_wvalid, input wire s2_wready,
    input  wire [1:0]  s2_bresp,  input  wire s2_bvalid, output wire s2_bready,
    output wire [31:0] s2_araddr, output wire [7:0] s2_arlen, output wire [2:0] s2_arsize, output wire [1:0] s2_arburst,
    output wire        s2_arvalid, input  wire s2_arready,
    input  wire [31:0] s2_rdata,  input  wire [1:0] s2_rresp, input wire s2_rlast, input wire s2_rvalid, output wire s2_rready,

    // S3: SoC MMIO
    output wire [31:0] s3_awaddr, output wire [7:0] s3_awlen, output wire [2:0] s3_awsize, output wire [1:0] s3_awburst,
    output wire        s3_awvalid, input  wire s3_awready,
    output wire [31:0] s3_wdata,  output wire [3:0] s3_wstrb, output wire s3_wlast, output wire s3_wvalid, input wire s3_wready,
    input  wire [1:0]  s3_bresp,  input  wire s3_bvalid, output wire s3_bready,
    output wire [31:0] s3_araddr, output wire [7:0] s3_arlen, output wire [2:0] s3_arsize, output wire [1:0] s3_arburst,
    output wire        s3_arvalid, input  wire s3_arready,
    input  wire [31:0] s3_rdata,  input  wire [1:0] s3_rresp, input wire s3_rlast, input wire s3_rvalid, output wire s3_rready
);

    function [1:0] decode_slave(input [31:0] addr);
        begin
            if (addr[31:24] == 8'h0C)       decode_slave = 2'd0; // PLIC
            else if (addr[31:16] == 16'h1000) decode_slave = 2'd1; // UART16550A
            else if (addr[31:16] == 16'h1100) decode_slave = 2'd2; // CLINT
            else                              decode_slave = 2'd3; // SoC MMIO
        end
    endfunction

    // ---- 写通道锁存路由（单未完成写事务）----
    reg       wr_active;
    reg [1:0] wr_sel;
    wire [1:0] aw_dec = decode_slave(m_awaddr);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_active <= 1'b0;
            wr_sel    <= 2'd0;
        end else begin
            if (!wr_active && m_awvalid && m_awready) begin
                wr_active <= 1'b1;
                wr_sel    <= aw_dec;
            end else if (wr_active && m_bvalid && m_bready) begin
                wr_active <= 1'b0;
            end
        end
    end

    assign s0_awaddr = m_awaddr; assign s0_awlen = m_awlen; assign s0_awsize = m_awsize; assign s0_awburst = m_awburst;
    assign s1_awaddr = m_awaddr; assign s1_awlen = m_awlen; assign s1_awsize = m_awsize; assign s1_awburst = m_awburst;
    assign s2_awaddr = m_awaddr; assign s2_awlen = m_awlen; assign s2_awsize = m_awsize; assign s2_awburst = m_awburst;
    assign s3_awaddr = m_awaddr; assign s3_awlen = m_awlen; assign s3_awsize = m_awsize; assign s3_awburst = m_awburst;

    assign s0_awvalid = !wr_active && m_awvalid && (aw_dec == 2'd0);
    assign s1_awvalid = !wr_active && m_awvalid && (aw_dec == 2'd1);
    assign s2_awvalid = !wr_active && m_awvalid && (aw_dec == 2'd2);
    assign s3_awvalid = !wr_active && m_awvalid && (aw_dec == 2'd3);

    assign m_awready = !wr_active && (
        (aw_dec == 2'd0) ? s0_awready :
        (aw_dec == 2'd1) ? s1_awready :
        (aw_dec == 2'd2) ? s2_awready : s3_awready
    );

    assign s0_wdata = m_wdata; assign s0_wstrb = m_wstrb; assign s0_wlast = m_wlast;
    assign s1_wdata = m_wdata; assign s1_wstrb = m_wstrb; assign s1_wlast = m_wlast;
    assign s2_wdata = m_wdata; assign s2_wstrb = m_wstrb; assign s2_wlast = m_wlast;
    assign s3_wdata = m_wdata; assign s3_wstrb = m_wstrb; assign s3_wlast = m_wlast;

    assign s0_wvalid = wr_active && m_wvalid && (wr_sel == 2'd0);
    assign s1_wvalid = wr_active && m_wvalid && (wr_sel == 2'd1);
    assign s2_wvalid = wr_active && m_wvalid && (wr_sel == 2'd2);
    assign s3_wvalid = wr_active && m_wvalid && (wr_sel == 2'd3);

    assign m_wready = wr_active && (
        (wr_sel == 2'd0) ? s0_wready :
        (wr_sel == 2'd1) ? s1_wready :
        (wr_sel == 2'd2) ? s2_wready : s3_wready
    );

    assign s0_bready = wr_active && m_bready && (wr_sel == 2'd0);
    assign s1_bready = wr_active && m_bready && (wr_sel == 2'd1);
    assign s2_bready = wr_active && m_bready && (wr_sel == 2'd2);
    assign s3_bready = wr_active && m_bready && (wr_sel == 2'd3);

    assign m_bvalid = wr_active && (
        (wr_sel == 2'd0) ? s0_bvalid :
        (wr_sel == 2'd1) ? s1_bvalid :
        (wr_sel == 2'd2) ? s2_bvalid : s3_bvalid
    );
    assign m_bresp = (wr_sel == 2'd0) ? s0_bresp :
                     (wr_sel == 2'd1) ? s1_bresp :
                     (wr_sel == 2'd2) ? s2_bresp : s3_bresp;

    // ---- 读通道锁存路由（单未完成读事务）----
    reg       rd_active;
    reg [1:0] rd_sel;
    wire [1:0] ar_dec = decode_slave(m_araddr);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_active <= 1'b0;
            rd_sel    <= 2'd0;
        end else begin
            if (!rd_active && m_arvalid && m_arready) begin
                rd_active <= 1'b1;
                rd_sel    <= ar_dec;
            end else if (rd_active && m_rvalid && m_rready && m_rlast) begin
                rd_active <= 1'b0;
            end
        end
    end

    assign s0_araddr = m_araddr; assign s0_arlen = m_arlen; assign s0_arsize = m_arsize; assign s0_arburst = m_arburst;
    assign s1_araddr = m_araddr; assign s1_arlen = m_arlen; assign s1_arsize = m_arsize; assign s1_arburst = m_arburst;
    assign s2_araddr = m_araddr; assign s2_arlen = m_arlen; assign s2_arsize = m_arsize; assign s2_arburst = m_arburst;
    assign s3_araddr = m_araddr; assign s3_arlen = m_arlen; assign s3_arsize = m_arsize; assign s3_arburst = m_arburst;

    assign s0_arvalid = !rd_active && m_arvalid && (ar_dec == 2'd0);
    assign s1_arvalid = !rd_active && m_arvalid && (ar_dec == 2'd1);
    assign s2_arvalid = !rd_active && m_arvalid && (ar_dec == 2'd2);
    assign s3_arvalid = !rd_active && m_arvalid && (ar_dec == 2'd3);

    assign m_arready = !rd_active && (
        (ar_dec == 2'd0) ? s0_arready :
        (ar_dec == 2'd1) ? s1_arready :
        (ar_dec == 2'd2) ? s2_arready : s3_arready
    );

    assign s0_rready = rd_active && m_rready && (rd_sel == 2'd0);
    assign s1_rready = rd_active && m_rready && (rd_sel == 2'd1);
    assign s2_rready = rd_active && m_rready && (rd_sel == 2'd2);
    assign s3_rready = rd_active && m_rready && (rd_sel == 2'd3);

    assign m_rvalid = rd_active && (
        (rd_sel == 2'd0) ? s0_rvalid :
        (rd_sel == 2'd1) ? s1_rvalid :
        (rd_sel == 2'd2) ? s2_rvalid : s3_rvalid
    );
    assign m_rdata = (rd_sel == 2'd0) ? s0_rdata :
                     (rd_sel == 2'd1) ? s1_rdata :
                     (rd_sel == 2'd2) ? s2_rdata : s3_rdata;
    assign m_rresp = (rd_sel == 2'd0) ? s0_rresp :
                     (rd_sel == 2'd1) ? s1_rresp :
                     (rd_sel == 2'd2) ? s2_rresp : s3_rresp;
    assign m_rlast = (rd_sel == 2'd0) ? s0_rlast :
                     (rd_sel == 2'd1) ? s1_rlast :
                     (rd_sel == 2'd2) ? s2_rlast : s3_rlast;

endmodule

`default_nettype wire
