`timescale 1ns / 1ps
//=============================================================================================
// qspi_io_ddr : 1x 速率 DDR-SCLK QSPI IO 层（支撑 133.33 MHz SCLK，无需 2x 逻辑时钟）
//
// 核心机制：
//  1. 发送（TX）：csn/dout/douten 在 posedge clk 经 IOB OLOGIC FF 输出；
//     sclk_o 经单个 Artix-7 ODDR(SAME_EDGE) 输出：
//       · sck_ddr_i=1（高速 1x DDR 模式）：D1=0, D2=sck_en_i -> SCLK 在 negedge clk 上升（居中对齐
//         TX 数据，提供半周期 3.75 ns 建立 + 3.75 ns 保持），在下一 posedge clk 下降。
//       · sck_ddr_i=0（慢速 init/读ID 模式）：D1=D2=sck_slow_i -> 无毛刺低速分频时钟，零 BUFGMUX。
//  2. 接收（RX）：io[3:0] 经 IOB ILOGIC FF 在 posedge rx_clk 采样（rx_clk 可与 clk 同相或由同一
//     MMCM CLKOUT1 相移以对准高速读眼图中心，Vivado STA 自动按同源同步路径收敛）。
//=============================================================================================

module qspi_io_ddr (
    input  wire        clk,
    input  wire        rx_clk,
    input  wire        rst_n,
    input  wire        sck_ddr_i,   // 1=1x DDR-SCLK 模式, 0=慢速分频模式
    input  wire        sck_en_i,    // DDR 模式下本拍是否输出一个完整 SCLK 脉冲
    input  wire        sck_slow_i,  // 慢速模式下的 SCLK 电平
    input  wire        csn_i,
    input  wire [3:0]  dout_i,
    input  wire [3:0]  douten_i,
    output wire [3:0]  din_o,
    output wire        sclk_o,
    output wire        csn_o,
    inout  wire [3:0]  io
);

    wire oddr_d1 = sck_ddr_i ? 1'b0     : sck_slow_i;
    wire oddr_d2 = sck_ddr_i ? sck_en_i : sck_slow_i;

`ifdef SIM_BEHAVIORAL
    // 精确等周期建模 Xilinx ODDR (DDR_CLK_EDGE = "SAME_EDGE")：
    //   posedge clk 锁存 D1 与 D2 并输出 D1；随后的 negedge clk 输出锁存的 D2。
    reg        oddr_d2_lat;
    reg        sck_r;
    reg        csn_r;
    reg [3:0]  dout_r;
    reg [3:0]  douten_r;
    reg [3:0]  din_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sck_r       <= 1'b0;
            oddr_d2_lat <= 1'b0;
            csn_r       <= 1'b1;
            dout_r      <= 4'b0000;
            douten_r    <= 4'b0000;
        end else begin
            sck_r       <= oddr_d1;
            oddr_d2_lat <= oddr_d2;
            csn_r       <= csn_i;
            dout_r      <= dout_i;
            douten_r    <= douten_i;
        end
    end

    always @(negedge clk or negedge rst_n) begin
        if (!rst_n)
            sck_r <= 1'b0;
        else
            sck_r <= oddr_d2_lat;
    end

    always @(posedge rx_clk or negedge rst_n) begin
        if (!rst_n)
            din_r <= 4'b0000;
        else
            din_r <= io;
    end

    assign sclk_o = sck_r;
    assign csn_o  = csn_r;
    assign io[0]  = douten_r[0] ? dout_r[0] : 1'bz;
    assign io[1]  = douten_r[1] ? dout_r[1] : 1'bz;
    assign io[2]  = douten_r[2] ? dout_r[2] : 1'bz;
    assign io[3]  = douten_r[3] ? dout_r[3] : 1'bz;
    assign din_o  = din_r;
`else
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) u_oddr_sclk (
        .Q  (sclk_o),
        .C  (clk),
        .CE (1'b1),
        .D1 (oddr_d1),
        .D2 (oddr_d2),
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
            t_r    <= 4'b1111;
        end else begin
            csn_r  <= csn_i;
            dout_r <= dout_i;
            t_r    <= ~douten_i;
        end
    end

    always @(posedge rx_clk or negedge rst_n) begin
        if (!rst_n)
            din_r <= 4'b0000;
        else
            din_r <= din_pad;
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
