`timescale 1ns / 1ps
//=============================================================================================
// axi4_plic : 轻量 SiFive 兼容 PLIC（基址 0x0C00_0000，1 Hart，2 Contexts M/S，4 中断源）
//
// 寄存器映射（偏移 [21:0]）：
//   0x000004..0x000010 : Source 1..4 Priority (3-bit, RW)
//   0x001000           : Pending Bits [4:1] (RO)
//   0x002000           : Context 0 (M-mode) Enable Bits [4:1] (RW)
//   0x002080           : Context 1 (S-mode) Enable Bits [4:1] (RW)
//   0x200000           : Context 0 Priority Threshold (3-bit, RW)
//   0x200004           : Context 0 Claim / Complete (RW)
//   0x201000           : Context 1 Priority Threshold (3-bit, RW)
//   0x201004           : Context 1 Claim / Complete (RW)
//=============================================================================================

`default_nettype none

module axi4_plic #(
    parameter integer ID_WIDTH = 4
)(
    input  wire                clk,
    input  wire                rst_n,

    // AXI4 从机口
    input  wire [ID_WIDTH-1:0] s_axi_awid,
    input  wire [31:0]         s_axi_awaddr,
    input  wire [7:0]          s_axi_awlen,
    input  wire [2:0]          s_axi_awsize,
    input  wire [1:0]          s_axi_awburst,
    input  wire                s_axi_awvalid,
    output wire                s_axi_awready,

    input  wire [31:0]         s_axi_wdata,
    input  wire [3:0]          s_axi_wstrb,
    input  wire                s_axi_wlast,
    input  wire                s_axi_wvalid,
    output wire                s_axi_wready,

    output reg  [ID_WIDTH-1:0] s_axi_bid,
    output wire [1:0]          s_axi_bresp,
    output reg                 s_axi_bvalid,
    input  wire                s_axi_bready,

    input  wire [ID_WIDTH-1:0] s_axi_arid,
    input  wire [31:0]         s_axi_araddr,
    input  wire [7:0]          s_axi_arlen,
    input  wire [2:0]          s_axi_arsize,
    input  wire [1:0]          s_axi_arburst,
    input  wire                s_axi_arvalid,
    output wire                s_axi_arready,

    output reg  [ID_WIDTH-1:0] s_axi_rid,
    output reg  [31:0]         s_axi_rdata,
    output wire [1:0]          s_axi_rresp,
    output reg                 s_axi_rlast,
    output reg                 s_axi_rvalid,
    input  wire                s_axi_rready,

    // 4 路高电平触发外设中断源（irq_src[1] = UART16550A）
    input  wire [4:1]          irq_src,
    output wire                meip_o,
    output wire                seip_o
);

    reg [2:0] prio [1:4];
    reg [4:1] claimed;
    reg [4:1] en_c0;
    reg [4:1] en_c1;
    reg [2:0] th_c0;
    reg [2:0] th_c1;

    wire [4:1] pending = irq_src & ~claimed;

    // 计算 Context 0 / Context 1 最高优先级胜出中断源
    function [2:0] best_irq(
        input [4:1] f_pend,
        input [4:1] f_en,
        input [2:0] f_th,
        input [2:0] p1,
        input [2:0] p2,
        input [2:0] p3,
        input [2:0] p4
    );
        reg [2:0] max_p;
        reg [2:0] win_id;
        begin
            max_p  = f_th;
            win_id = 3'd0;
            if (f_pend[1] && f_en[1] && (p1 > max_p)) begin max_p = p1; win_id = 3'd1; end
            if (f_pend[2] && f_en[2] && (p2 > max_p)) begin max_p = p2; win_id = 3'd2; end
            if (f_pend[3] && f_en[3] && (p3 > max_p)) begin max_p = p3; win_id = 3'd3; end
            if (f_pend[4] && f_en[4] && (p4 > max_p)) begin max_p = p4; win_id = 3'd4; end
            best_irq = win_id;
        end
    endfunction

    wire [2:0] c0_win = best_irq(pending, en_c0, th_c0, prio[1], prio[2], prio[3], prio[4]);
    wire [2:0] c1_win = best_irq(pending, en_c1, th_c1, prio[1], prio[2], prio[3], prio[4]);

    assign meip_o = (c0_win != 3'd0);
    assign seip_o = (c1_win != 3'd0);

    // 写通道
    reg        wr_busy;
    reg [21:0] wr_off;
    assign s_axi_awready = !wr_busy && !s_axi_bvalid;
    assign s_axi_wready  = wr_busy;
    assign s_axi_bresp   = 2'b00;

    // 读通道
    reg        rd_active;
    reg [7:0]  rd_rem;
    reg [21:0] rd_off;
    assign s_axi_arready = !rd_active && (!s_axi_rvalid || s_axi_rready);
    assign s_axi_rresp   = 2'b00;

    function [31:0] read_plic(
        input [21:0] off,
        input [2:0]  p1, input [2:0] p2, input [2:0] p3, input [2:0] p4,
        input [4:1]  f_pend,
        input [4:1]  f_en0, input [4:1] f_en1,
        input [2:0]  f_th0, input [2:0] f_th1,
        input [2:0]  f_c0_win, input [2:0] f_c1_win
    );
        begin
            case (off[21:2])
                20'h00001: read_plic = {29'd0, p1};
                20'h00002: read_plic = {29'd0, p2};
                20'h00003: read_plic = {29'd0, p3};
                20'h00004: read_plic = {29'd0, p4};
                20'h00400: read_plic = {27'd0, f_pend, 1'b0};
                20'h00800: read_plic = {27'd0, f_en0,  1'b0};
                20'h00820: read_plic = {27'd0, f_en1,  1'b0};
                20'h80000: read_plic = {29'd0, f_th0};
                20'h80001: read_plic = {29'd0, f_c0_win};
                20'h80400: read_plic = {29'd0, f_th1};
                20'h80401: read_plic = {29'd0, f_c1_win};
                default:   read_plic = 32'd0;
            endcase
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prio[1]      <= 3'd0;
            prio[2]      <= 3'd0;
            prio[3]      <= 3'd0;
            prio[4]      <= 3'd0;
            claimed      <= 4'b0000;
            en_c0        <= 4'b0000;
            en_c1        <= 4'b0000;
            th_c0        <= 3'd0;
            th_c1        <= 3'd0;
            wr_busy      <= 1'b0;
            wr_off       <= 22'd0;
            s_axi_bid    <= {ID_WIDTH{1'b0}};
            s_axi_bvalid <= 1'b0;
            rd_active    <= 1'b0;
            rd_rem       <= 8'd0;
            rd_off       <= 22'd0;
            s_axi_rid    <= {ID_WIDTH{1'b0}};
            s_axi_rdata  <= 32'd0;
            s_axi_rlast  <= 1'b0;
            s_axi_rvalid <= 1'b0;
        end else begin
            // AXI 写通道
            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            if (s_axi_awvalid && s_axi_awready) begin
                wr_busy   <= 1'b1;
                wr_off    <= s_axi_awaddr[21:0];
                s_axi_bid <= s_axi_awid;
            end else if (wr_busy && s_axi_wvalid && s_axi_wready) begin
                if (s_axi_wstrb[0]) begin
                    case (wr_off[21:2])
                        20'h00001: prio[1] <= s_axi_wdata[2:0];
                        20'h00002: prio[2] <= s_axi_wdata[2:0];
                        20'h00003: prio[3] <= s_axi_wdata[2:0];
                        20'h00004: prio[4] <= s_axi_wdata[2:0];
                        20'h00800: en_c0   <= s_axi_wdata[4:1];
                        20'h00820: en_c1   <= s_axi_wdata[4:1];
                        20'h80000: th_c0   <= s_axi_wdata[2:0];
                        20'h80400: th_c1   <= s_axi_wdata[2:0];
                        20'h80001, 20'h80401: begin
                            // Complete: 清除对应 source 的 claimed 标志
                            case (s_axi_wdata[2:0])
                                3'd1: claimed[1] <= 1'b0;
                                3'd2: claimed[2] <= 1'b0;
                                3'd3: claimed[3] <= 1'b0;
                                3'd4: claimed[4] <= 1'b0;
                                default: ;
                            endcase
                        end
                        default: ;
                    endcase
                end
                if (s_axi_wlast) begin
                    wr_busy      <= 1'b0;
                    s_axi_bvalid <= 1'b1;
                end else begin
                    wr_off <= wr_off + 22'd4;
                end
            end

            // AXI 读通道
            if (s_axi_rvalid && s_axi_rready) begin
                if (rd_active) begin
                    s_axi_rdata <= read_plic(rd_off, prio[1], prio[2], prio[3], prio[4],
                                             pending, en_c0, en_c1, th_c0, th_c1, c0_win, c1_win);
                    s_axi_rlast <= (rd_rem == 8'd0);
                    if (rd_rem == 8'd0) rd_active <= 1'b0;
                    else begin
                        rd_rem <= rd_rem - 8'd1;
                        rd_off <= rd_off + 22'd4;
                    end
                end else begin
                    s_axi_rvalid <= 1'b0;
                    s_axi_rlast  <= 1'b0;
                end
            end

            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rid    <= s_axi_arid;
                s_axi_rdata  <= read_plic(s_axi_araddr[21:0], prio[1], prio[2], prio[3], prio[4],
                                          pending, en_c0, en_c1, th_c0, th_c1, c0_win, c1_win);
                s_axi_rvalid <= 1'b1;
                s_axi_rlast  <= (s_axi_arlen == 8'd0);

                // Claim: 读 claim 寄存器时锁存 claimed 位
                if (s_axi_araddr[21:2] == 20'h80001 && c0_win != 3'd0) begin
                    case (c0_win)
                        3'd1: claimed[1] <= 1'b1;
                        3'd2: claimed[2] <= 1'b1;
                        3'd3: claimed[3] <= 1'b1;
                        3'd4: claimed[4] <= 1'b1;
                        default: ;
                    endcase
                end else if (s_axi_araddr[21:2] == 20'h80401 && c1_win != 3'd0) begin
                    case (c1_win)
                        3'd1: claimed[1] <= 1'b1;
                        3'd2: claimed[2] <= 1'b1;
                        3'd3: claimed[3] <= 1'b1;
                        3'd4: claimed[4] <= 1'b1;
                        default: ;
                    endcase
                end

                if (s_axi_arlen != 8'd0) begin
                    rd_active <= 1'b1;
                    rd_rem    <= s_axi_arlen - 8'd1;
                    rd_off    <= s_axi_araddr[21:0] + 22'd4;
                end
            end
        end
    end

endmodule

`default_nettype wire
