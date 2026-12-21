`timescale 1ns / 1ps
//=============================================================================================
// async_fifo : 标准双时钟 Gray 码异步 FIFO（分布式 LUTRAM，支持标准 1 拍读 / FWFT 两种模式）
//=============================================================================================

`default_nettype none

module async_fifo #(
    parameter integer DW         = 32,
    parameter integer AW         = 5,    // 深度 = 2^AW（默认 32 字）
    parameter integer AFULL_MARG = 2,    // almost_full 裕量（>=2 可吸收 1 拍流水写）
    parameter integer FWFT       = 0     // 0=Standard 1-cycle read (适配 usb3_app_ep_in), 1=FWFT
)(
    input  wire          wr_clk,
    input  wire          wr_rst_n,
    input  wire          wr_en,
    input  wire [DW-1:0] wr_data,
    output wire          wr_full,
    output wire          wr_afull,

    input  wire          rd_clk,
    input  wire          rd_rst_n,
    input  wire          rd_en,
    output wire [DW-1:0] rd_data,
    output wire          rd_empty
);

    localparam integer DEPTH = 1 << AW;

    // 独立同步写块（无 async reset），确保 Vivado 综合为分布式 LUTRAM
    (* ram_style = "distributed" *) reg [DW-1:0] mem [0:DEPTH-1];

    // -------------------------------------------------------------------------
    // 指针声明（置顶，避免先用后声明）
    // -------------------------------------------------------------------------
    reg  [AW:0] wr_bin, wr_gray;
    reg  [AW:0] rd_bin, rd_gray;
    (* ASYNC_REG = "TRUE" *) reg [AW:0] rd_gray_w1, rd_gray_w2;
    (* ASYNC_REG = "TRUE" *) reg [AW:0] wr_gray_r1, wr_gray_r2;

    // -------------------------------------------------------------------------
    // 写时钟域
    // -------------------------------------------------------------------------
    wire [AW:0] wr_bin_next  = wr_bin + {{AW{1'b0}}, (wr_en && !wr_full)};
    wire [AW:0] wr_gray_next = (wr_bin_next >> 1) ^ wr_bin_next;

    // Gray -> Bin（用于 almost_full 裕量计算）
    function [AW:0] gray2bin(input [AW:0] g);
        integer k;
        begin
            gray2bin[AW] = g[AW];
            for (k = AW - 1; k >= 0; k = k - 1)
                gray2bin[k] = gray2bin[k+1] ^ g[k];
        end
    endfunction

    wire [AW:0] rd_bin_sync = gray2bin(rd_gray_w2);
    wire [AW:0] wr_used     = wr_bin - rd_bin_sync;

    assign wr_full  = (wr_gray == {~rd_gray_w2[AW:AW-1], rd_gray_w2[AW-2:0]});
    assign wr_afull = (wr_used >= (DEPTH - AFULL_MARG));

    always @(posedge wr_clk) begin
        if (wr_en && !wr_full)
            mem[wr_bin[AW-1:0]] <= wr_data;
    end

    always @(posedge wr_clk or negedge wr_rst_n) begin
        if (!wr_rst_n) begin
            wr_bin     <= {(AW+1){1'b0}};
            wr_gray    <= {(AW+1){1'b0}};
            rd_gray_w1 <= {(AW+1){1'b0}};
            rd_gray_w2 <= {(AW+1){1'b0}};
        end else begin
            wr_bin     <= wr_bin_next;
            wr_gray    <= wr_gray_next;
            rd_gray_w1 <= rd_gray;
            rd_gray_w2 <= rd_gray_w1;
        end
    end

    // -------------------------------------------------------------------------
    // 读时钟域
    // -------------------------------------------------------------------------
    wire [AW:0] rd_bin_next  = rd_bin + {{AW{1'b0}}, (rd_en && !rd_empty)};
    wire [AW:0] rd_gray_next = (rd_bin_next >> 1) ^ rd_bin_next;

    assign rd_empty = (rd_gray == wr_gray_r2);

    always @(posedge rd_clk or negedge rd_rst_n) begin
        if (!rd_rst_n) begin
            rd_bin     <= {(AW+1){1'b0}};
            rd_gray    <= {(AW+1){1'b0}};
            wr_gray_r1 <= {(AW+1){1'b0}};
            wr_gray_r2 <= {(AW+1){1'b0}};
        end else begin
            rd_bin     <= rd_bin_next;
            rd_gray    <= rd_gray_next;
            wr_gray_r1 <= wr_gray;
            wr_gray_r2 <= wr_gray_r1;
        end
    end

    generate
        if (FWFT != 0) begin : g_fwft
            assign rd_data = mem[rd_bin[AW-1:0]];
        end else begin : g_std
            reg [DW-1:0] rd_data_r;
            always @(posedge rd_clk or negedge rd_rst_n) begin
                if (!rd_rst_n)
                    rd_data_r <= {DW{1'b0}};
                else if (rd_en && !rd_empty)
                    rd_data_r <= mem[rd_bin[AW-1:0]];
            end
            assign rd_data = rd_data_r;
        end
    endgenerate

endmodule

`default_nettype wire
