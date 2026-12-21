`timescale 1ns / 1ps
//=============================================================================================
// qspi_io : QSPI IO 层（可复用模块，Phase 2：全引脚 IOB 寄存 + ODDR 时钟前推）
//
// 职责：引擎侧 sck/csn/dout/douten/din <-> 板级 sclk/csn/io[3:0]；
//       全引脚打包至 Artix-7 IOB（ODDR + OLOGIC/ILOGIC FF），提供 1 clk 输出 + 1 clk 输入
//       （合计 2 clk 确定性环回延迟），消除布线偏斜并支撑 62.5MHz / 80MHz 高速运行。
// 双实现（编译期选择）：
//   SIM_BEHAVIORAL 定义时   —— 行为级等周期建模（与硬件完全一致的 1T 出 + 1T 入管线）
//   未定义（综合/Vivado sim）—— Xilinx 7-series 原语：ODDR(sclk) + IOB FF(csn/dout/t/din) + IOBUF×4
//=============================================================================================

module qspi_io (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             sck_i,
    input  wire             csn_i,
    input  wire [3:0]       dout_i,     // 引擎输出数据（已按线宽组织）
    input  wire [3:0]       douten_i,   // 1=驱动该线
    output wire [3:0]       din_o,      // IOB 寄存后的回读数据给引擎
    output wire             sclk_o,
    output wire             csn_o,
    inout  wire [3:0]       io
);

`ifdef SIM_BEHAVIORAL
    reg        sck_r;
    reg        csn_r;
    reg [3:0]  dout_r;
    reg [3:0]  douten_r;
    reg [3:0]  din_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sck_r    <= 1'b0;
            csn_r    <= 1'b1;
            dout_r   <= 4'b0000;
            douten_r <= 4'b0000;
            din_r    <= 4'b0000;
        end else begin
            sck_r    <= sck_i;
            csn_r    <= csn_i;
            dout_r   <= dout_i;
            douten_r <= douten_i;
            din_r    <= io;
        end
    end

    assign sclk_o = sck_r;
    assign csn_o  = csn_r;
    assign io[0]  = douten_r[0] ? dout_r[0] : 1'bz;
    assign io[1]  = douten_r[1] ? dout_r[1] : 1'bz;
    assign io[2]  = douten_r[2] ? dout_r[2] : 1'bz;
    assign io[3]  = douten_r[3] ? dout_r[3] : 1'bz;
    assign din_o  = din_r;
`else
    // SCLK 走专用 ODDR（D1=D2=sck_i，1 clk 延迟与 OLOGIC FF 完全对齐，零 fabric 抖动）
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) u_oddr_sclk (
        .Q  (sclk_o),
        .C  (clk),
        .CE (1'b1),
        .D1 (sck_i),
        .D2 (sck_i),
        .R  (~rst_n),
        .S  (1'b0)
    );

    (* IOB = "TRUE" *) reg        csn_r;
    (* IOB = "TRUE" *) reg [3:0]  dout_r;
    (* IOB = "TRUE" *) reg [3:0]  t_r;
    (* IOB = "TRUE" *) reg [3:0]  din_r;
    wire [3:0] din_pad;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            csn_r  <= 1'b1;
            dout_r <= 4'b0000;
            t_r    <= 4'b1111;     // 复位期间高阻
            din_r  <= 4'b0000;
        end else begin
            csn_r  <= csn_i;
            dout_r <= dout_i;
            t_r    <= ~douten_i;   // T=1 高阻
            din_r  <= din_pad;
        end
    end

    assign csn_o = csn_r;
    assign din_o = din_r;

    genvar g;
    generate
        for (g = 0; g < 4; g = g + 1) begin : g_iobuf
            IOBUF i_iobuf (
                .I  (dout_r[g]),
                .O  (din_pad[g]),
                .T  (t_r[g]),
                .IO (io[g])
            );
        end
    endgenerate
`endif

endmodule
