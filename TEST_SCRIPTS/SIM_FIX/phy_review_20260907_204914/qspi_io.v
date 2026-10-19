`timescale 1ns / 1ps
//=============================================================================================
// qspi_io : QSPI IO 层（可复用模块）
//
// 职责：引擎侧 dout/douten/din <-> 板级 io[3:0] 三态总线；sck/csn 直通输出。
// 双实现（编译期选择）：
//   SIM_BEHAVIORAL 定义时   —— 纯行为三态（iverilog/xsim 功能仿真用）
//   未定义（综合/Vivado sim）—— Xilinx 7-series 原语：IOBUF×4 + IOB 约束建议
//                              （sck 走 ODDR 由 L4 阶段按 STA 结果决定，先直出）
// 引脚契约：SDR mode0，MSB first，io0=SI/MOSI io1=SO/MISO io2/io3=WP#/HOLD#(QPI 复用)
//=============================================================================================

module qspi_io (
    input  wire             sck_i,
    input  wire             csn_i,
    input  wire [3:0]       dout_i,     // 引擎输出数据（已按线宽组织）
    input  wire [3:0]       douten_i,   // 1=驱动该线
    output wire [3:0]       din_o,      // 回读给引擎
    inout  wire [3:0]       io
);

`ifdef SIM_BEHAVIORAL
    // 逐位三态（向量整体条件会让 douten 非零时把全部位驱动力，与其他驱动者冲突）
    assign io[0] = douten_i[0] ? dout_i[0] : 1'bz;
    assign io[1] = douten_i[1] ? dout_i[1] : 1'bz;
    assign io[2] = douten_i[2] ? dout_i[2] : 1'bz;
    assign io[3] = douten_i[3] ? dout_i[3] : 1'bz;
    assign din_o = io;
`else
    genvar g;
    generate
        for (g = 0; g < 4; g = g + 1) begin : g_iobuf
            IOBUF i_iobuf (
                .I  (dout_i[g]),
                .O  (din_o[g]),
                .T  (~douten_i[g]),     // T=1 高阻
                .IO (io[g])
            );
        end
    endgenerate
`endif

endmodule
