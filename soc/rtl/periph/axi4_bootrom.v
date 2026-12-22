`timescale 1ns / 1ps
//=============================================================================================
// axi4_bootrom : 32-bit AXI4 只读 BootROM（支持 INCR / WRAP 突发，适配 VexRiscv Cache 填充）
//=============================================================================================

`default_nettype none

module axi4_bootrom #(
    parameter integer ADDR_WIDTH = 14,          // 16 KB = 4096 words
    parameter integer ID_WIDTH   = 4,
    parameter         INIT_HEX   = ""
)(
    input  wire                  clk,
    input  wire                  rst_n,

    // AXI4 写通道（只读保护：正常握手并返回 SLVERR）
    input  wire [ID_WIDTH-1:0]   s_axi_awid,
    input  wire [31:0]           s_axi_awaddr,
    input  wire [7:0]            s_axi_awlen,
    input  wire [2:0]            s_axi_awsize,
    input  wire [1:0]            s_axi_awburst,
    input  wire                  s_axi_awvalid,
    output wire                  s_axi_awready,

    input  wire [31:0]           s_axi_wdata,
    input  wire [3:0]            s_axi_wstrb,
    input  wire                  s_axi_wlast,
    input  wire                  s_axi_wvalid,
    output wire                  s_axi_wready,

    output reg  [ID_WIDTH-1:0]   s_axi_bid,
    output wire [1:0]            s_axi_bresp,
    output reg                   s_axi_bvalid,
    input  wire                  s_axi_bready,

    // AXI4 读通道
    input  wire [ID_WIDTH-1:0]   s_axi_arid,
    input  wire [31:0]           s_axi_araddr,
    input  wire [7:0]            s_axi_arlen,
    input  wire [2:0]            s_axi_arsize,
    input  wire [1:0]            s_axi_arburst,
    input  wire                  s_axi_arvalid,
    output wire                  s_axi_arready,

    output reg  [ID_WIDTH-1:0]   s_axi_rid,
    output reg  [31:0]           s_axi_rdata,
    output wire [1:0]            s_axi_rresp,
    output reg                   s_axi_rlast,
    output reg                   s_axi_rvalid,
    input  wire                  s_axi_rready
);

    localparam integer WORDS  = 1 << (ADDR_WIDTH - 2);
    localparam integer WORD_W = ADDR_WIDTH - 2;

    (* ram_style = "block" *) reg [31:0] rom [0:WORDS-1];

    integer init_i;
    initial begin
        for (init_i = 0; init_i < WORDS; init_i = init_i + 1)
            rom[init_i] = 32'h0000_0013; // RISC-V NOP (addi x0, x0, 0)
        if (INIT_HEX != "")
            $readmemh(INIT_HEX, rom);
    end

    // ---- 写通道：吞掉写突发并回 SLVERR ----
    reg wr_busy;
    assign s_axi_awready = !wr_busy && !s_axi_bvalid;
    assign s_axi_wready  = wr_busy;
    assign s_axi_bresp   = 2'b10; // SLVERR

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_busy      <= 1'b0;
            s_axi_bid    <= {ID_WIDTH{1'b0}};
            s_axi_bvalid <= 1'b0;
        end else begin
            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;
            if (s_axi_awvalid && s_axi_awready) begin
                wr_busy   <= 1'b1;
                s_axi_bid <= s_axi_awid;
            end else if (wr_busy && s_axi_wvalid && s_axi_wready && s_axi_wlast) begin
                wr_busy      <= 1'b0;
                s_axi_bvalid <= 1'b1;
            end
        end
    end

    // ---- 读通道：支持单拍 / INCR / WRAP 突发 ----
    reg                rd_active;
    reg [WORD_W-1:0]   rd_waddr;
    reg [7:0]          rd_rem;
    reg [1:0]          rd_burst;
    reg [7:0]          rd_wrap_mask;

    assign s_axi_arready = !rd_active && (!s_axi_rvalid || s_axi_rready);
    assign s_axi_rresp   = 2'b00; // OKAY

    wire [WORD_W-1:0] next_waddr_inc  = rd_waddr + {{(WORD_W-1){1'b0}}, 1'b1};
    wire [WORD_W-1:0] wrap_mask_ext   = {{(WORD_W-8){1'b0}}, rd_wrap_mask};
    wire [WORD_W-1:0] next_waddr_wrap = (rd_waddr & ~wrap_mask_ext) | (next_waddr_inc & wrap_mask_ext);
    wire [WORD_W-1:0] next_waddr      = (rd_burst == 2'b10) ? next_waddr_wrap : next_waddr_inc;

    // 单读口无复位 BRAM 推断结构（避免 16 KB BootROM 退化为 LUT）
    wire              rom_re   = (s_axi_arvalid && s_axi_arready) || (s_axi_rvalid && s_axi_rready && rd_active);
    wire [WORD_W-1:0] rom_addr = (s_axi_arvalid && s_axi_arready) ? s_axi_araddr[ADDR_WIDTH-1:2] : rd_waddr;

    always @(posedge clk) begin
        if (rom_re)
            s_axi_rdata <= rom[rom_addr];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_active    <= 1'b0;
            rd_waddr     <= {WORD_W{1'b0}};
            rd_rem       <= 8'd0;
            rd_burst     <= 2'b01;
            rd_wrap_mask <= 8'd0;
            s_axi_rid    <= {ID_WIDTH{1'b0}};
            s_axi_rlast  <= 1'b0;
            s_axi_rvalid <= 1'b0;
        end else begin
            if (s_axi_rvalid && s_axi_rready) begin
                if (rd_active) begin
                    s_axi_rvalid <= 1'b1;
                    s_axi_rlast  <= (rd_rem == 8'd0);
                    if (rd_rem == 8'd0) begin
                        rd_active <= 1'b0;
                    end else begin
                        rd_waddr <= next_waddr;
                        rd_rem   <= rd_rem - 8'd1;
                    end
                end else begin
                    s_axi_rvalid <= 1'b0;
                    s_axi_rlast  <= 1'b0;
                end
            end

            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rid    <= s_axi_arid;
                s_axi_rvalid <= 1'b1;
                s_axi_rlast  <= (s_axi_arlen == 8'd0);
                rd_burst     <= s_axi_arburst;
                rd_wrap_mask <= s_axi_arlen; // WRAP 合法长度 1/3/7/15 恰好等于掩码
                if (s_axi_arlen != 8'd0) begin
                    rd_active <= 1'b1;
                    rd_rem    <= s_axi_arlen - 8'd1;
                    if (s_axi_arburst == 2'b10) begin
                        rd_waddr <= (s_axi_araddr[ADDR_WIDTH-1:2] & ~{{(WORD_W-8){1'b0}}, s_axi_arlen}) |
                                    ((s_axi_araddr[ADDR_WIDTH-1:2] + {{(WORD_W-1){1'b0}}, 1'b1}) & {{(WORD_W-8){1'b0}}, s_axi_arlen});
                    end else begin
                        rd_waddr <= s_axi_araddr[ADDR_WIDTH-1:2] + {{(WORD_W-1){1'b0}}, 1'b1};
                    end
                end
            end
        end
    end

endmodule

`default_nettype wire
