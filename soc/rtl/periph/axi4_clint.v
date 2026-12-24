`timescale 1ns / 1ps
//=============================================================================================
// axi4_clint : SiFive 兼容 CLINT（1 Hart，基址 0x1100_0000，64 KB）
//
// 寄存器映射（偏移 [15:0]）：
//   0x0000 : msip[0]     (RW, bit 0 -> 软件中断)
//   0x4000 : mtimecmp_lo (RW, 复位 0xFFFF_FFFF)
//   0x4004 : mtimecmp_hi (RW, 复位 0xFFFF_FFFF)
//   0xBFF8 : mtime_lo    (RW, 1 MHz 递增)
//   0xBFFC : mtime_hi    (RW)
//=============================================================================================

`default_nettype none

module axi4_clint #(
    parameter integer ID_WIDTH    = 4,
    parameter integer CLK_FREQ    = 100_000_000,
    parameter integer TIMEBASE_HZ = 1_000_000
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

    // 中断与 rdtime 输出
    output wire [63:0]         rdtime_o,
    output reg                 mtip_o,
    output wire                msip_o
);

    localparam integer DIV_MAX = (CLK_FREQ / TIMEBASE_HZ) - 1;
    localparam integer DIV_W   = (DIV_MAX > 0) ? $clog2(DIV_MAX + 1) : 1;

    reg [DIV_W-1:0] div_cnt;
    reg [63:0]      mtime;
    reg [63:0]      mtimecmp;
    reg             msip_r;

    assign rdtime_o = mtime;
    assign msip_o   = msip_r;

    // 写通道
    reg        wr_busy;
    reg [15:0] wr_off;
    assign s_axi_awready = !wr_busy && !s_axi_bvalid;
    assign s_axi_wready  = wr_busy;
    assign s_axi_bresp   = 2'b00;

    // 读通道
    reg        rd_active;
    reg [7:0]  rd_rem;
    reg [15:0] rd_off;
    assign s_axi_arready = !rd_active && (!s_axi_rvalid || s_axi_rready);
    assign s_axi_rresp   = 2'b00;

    function [31:0] apply_strb(input [31:0] old_v, input [31:0] new_v, input [3:0] strb);
        begin
            apply_strb[7:0]   = strb[0] ? new_v[7:0]   : old_v[7:0];
            apply_strb[15:8]  = strb[1] ? new_v[15:8]  : old_v[15:8];
            apply_strb[23:16] = strb[2] ? new_v[23:16] : old_v[23:16];
            apply_strb[31:24] = strb[3] ? new_v[31:24] : old_v[31:24];
        end
    endfunction

    function [31:0] read_clint(
        input [15:0] off,
        input        f_msip,
        input [63:0] f_mtime,
        input [63:0] f_mtimecmp
    );
        begin
            case (off[15:2])
                14'h0000: read_clint = {31'd0, f_msip};
                14'h1000: read_clint = f_mtimecmp[31:0];
                14'h1001: read_clint = f_mtimecmp[63:32];
                14'h2FFE: read_clint = f_mtime[31:0];
                14'h2FFF: read_clint = f_mtime[63:32];
                default:  read_clint = 32'd0;
            endcase
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_cnt      <= {DIV_W{1'b0}};
            mtime        <= 64'd0;
            mtimecmp     <= 64'hFFFF_FFFF_FFFF_FFFF;
            msip_r       <= 1'b0;
            mtip_o       <= 1'b0;
            wr_busy      <= 1'b0;
            wr_off       <= 16'd0;
            s_axi_bid    <= {ID_WIDTH{1'b0}};
            s_axi_bvalid <= 1'b0;
            rd_active    <= 1'b0;
            rd_rem       <= 8'd0;
            rd_off       <= 16'd0;
            s_axi_rid    <= {ID_WIDTH{1'b0}};
            s_axi_rdata  <= 32'd0;
            s_axi_rlast  <= 1'b0;
            s_axi_rvalid <= 1'b0;
        end else begin
            // 1 MHz 时基递增
            if (div_cnt == DIV_MAX[DIV_W-1:0]) begin
                div_cnt <= {DIV_W{1'b0}};
                mtime   <= mtime + 64'd1;
            end else begin
                div_cnt <= div_cnt + 1'b1;
            end

            // 寄存器化定时器中断比较
            mtip_o <= (mtime >= mtimecmp);

            // AXI 写通道
            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            if (s_axi_awvalid && s_axi_awready) begin
                wr_busy   <= 1'b1;
                wr_off    <= s_axi_awaddr[15:0];
                s_axi_bid <= s_axi_awid;
            end else if (wr_busy && s_axi_wvalid && s_axi_wready) begin
                case (wr_off[15:2])
                    14'h0000: if (s_axi_wstrb[0]) msip_r <= s_axi_wdata[0];
                    14'h1000: mtimecmp[31:0]  <= apply_strb(mtimecmp[31:0],  s_axi_wdata, s_axi_wstrb);
                    14'h1001: mtimecmp[63:32] <= apply_strb(mtimecmp[63:32], s_axi_wdata, s_axi_wstrb);
                    14'h2FFE: mtime[31:0]     <= apply_strb(mtime[31:0],     s_axi_wdata, s_axi_wstrb);
                    14'h2FFF: mtime[63:32]    <= apply_strb(mtime[63:32],    s_axi_wdata, s_axi_wstrb);
                    default: ;
                endcase
                if (s_axi_wlast) begin
                    wr_busy      <= 1'b0;
                    s_axi_bvalid <= 1'b1;
                end else begin
                    wr_off <= wr_off + 16'd4;
                end
            end

            // AXI 读通道
            if (s_axi_rvalid && s_axi_rready) begin
                if (rd_active) begin
                    s_axi_rdata <= read_clint(rd_off, msip_r, mtime, mtimecmp);
                    s_axi_rlast <= (rd_rem == 8'd0);
                    if (rd_rem == 8'd0) rd_active <= 1'b0;
                    else begin
                        rd_rem <= rd_rem - 8'd1;
                        rd_off <= rd_off + 16'd4;
                    end
                end else begin
                    s_axi_rvalid <= 1'b0;
                    s_axi_rlast  <= 1'b0;
                end
            end

            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rid    <= s_axi_arid;
                s_axi_rdata  <= read_clint(s_axi_araddr[15:0], msip_r, mtime, mtimecmp);
                s_axi_rvalid <= 1'b1;
                s_axi_rlast  <= (s_axi_arlen == 8'd0);
                if (s_axi_arlen != 8'd0) begin
                    rd_active <= 1'b1;
                    rd_rem    <= s_axi_arlen - 8'd1;
                    rd_off    <= s_axi_araddr[15:0] + 16'd4;
                end
            end
        end
    end

endmodule

`default_nettype wire
