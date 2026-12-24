`timescale 1ns / 1ps
//==============================================================================
// simple_uart_tx — 资源节约型 UART 发送器（8N1）
//
// 架构：PicoSoC 风格移位寄存器 {stop,[parity,]d7..d0,start}，tx = shift[0]
// 校验：PARITY_MODE 编译期选择 无/even/odd/mark/space；停止位 STOP_MODE 1/1.5/2
//   - 物理输出 FF 直出（0 组合级），无数 据 MUX，无位边界毛刺
//   - 移位空载自动填 1，空闲/停止位天然为高
//
// 接口契约：
//   tx_en   : 同域上升沿触发一帧发送（单拍边沿检测，tx_en 持续拉高只发一帧；
//             跨时钟域调用请由上游先同步或使用 simple_uart_stream）。
//   tx_data : 在 tx_en 上升沿当拍被锁存，下一拍即可改变。
//   tx_busy : 帧发送期间为高。busy 期间新的 tx_en 上升沿被忽略（字节丢弃，
//             无缓冲——这是资源节约型设计的既定取舍，见 DESIGN.md）。
//   tx_done : 停止位结束时的单周期脉冲。
//
// 资源优化：仅 tx_out / busy / tx_done / tx_en_d（4 FF）带复位，移位链与计数器
//           全免复位，tx_out 独立 FF 直出（0 组合级、无毛刺）。
//==============================================================================
module simple_uart_tx #(
    parameter BAUD_RATE   = 115200,
    parameter CLK_FREQ    = 50_000_000,
    parameter DATA_BITS   = 8,   // 8 或 9（9 位常用于 RS485 多机地址位）
    parameter PARITY_MODE = 0,   // 0=无, 1=even, 2=odd, 3=mark(恒1), 4=space(恒0)
    parameter STOP_MODE   = 0    // 0=1 位, 1=1.5 位, 2=2 位
)(
    input  wire       clk,
    input  wire       rst_n,     // 异步低复位
    input  wire [DATA_BITS-1:0] tx_data,
    input  wire       tx_en,     // 上升沿启动一帧
    output wire       tx,
    output wire       tx_busy,
    output reg        tx_done
);
    localparam BIT_PERIOD = (CLK_FREQ + BAUD_RATE/2) / BAUD_RATE; // 四舍五入
    localparam HALF       = BIT_PERIOD / 2;
    // 1.5 停止位时停止位槽要数到 BIT_PERIOD+HALF，计数器按需加宽
    localparam CNT_W      = $clog2(BIT_PERIOD + (STOP_MODE == 1 ? HALF : 0));
    localparam PARITY_EN  = (PARITY_MODE != 0);
    localparam STOP_BITS  = (STOP_MODE == 2) ? 2 : 1;
    // 整位槽数：start + DATA_BITS [+parity] + STOP_BITS；1.5 位 = 单停止位槽延长半位
    localparam FRAME_BITS = 1 + DATA_BITS + PARITY_EN + STOP_BITS;

    // 参数合法性 elaboration 检查
`ifndef SYNTHESIS
    initial begin
        if (BIT_PERIOD < 2) $error("BIT_PERIOD=%0d too small: need CLK_FREQ >= 2*BAUD_RATE", BIT_PERIOD);
        if (PARITY_MODE < 0 || PARITY_MODE > 4) $error("PARITY_MODE=%0d illegal (0..4)", PARITY_MODE);
        if (DATA_BITS != 8 && DATA_BITS != 9) $error("DATA_BITS=%0d illegal (8 or 9)", DATA_BITS);
        if (STOP_MODE < 0 || STOP_MODE > 2) $error("STOP_MODE=%0d illegal (0/1/2)", STOP_MODE);
    end
`endif

    // 校验位装载时组合计算（进移位链 D 端，有整拍周期）
    wire parity_bit =
        (PARITY_MODE == 1) ? (^tx_data)   :  // even：使 1 的个数为偶
        (PARITY_MODE == 2) ? (~(^tx_data)):  // odd
        (PARITY_MODE == 3) ? 1'b1         :  // mark
        1'b0;                                 // space

    // tx_en 同域单拍上升沿检测：在上升沿当拍即锁存 tx_data
    reg tx_en_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) tx_en_d <= 1'b0;
        else        tx_en_d <= tx_en;
    end
    wire tx_en_rise = tx_en & ~tx_en_d;

    reg                    tx_out;    // 独立 1-bit 输出 FF（复位为 1，0 组合级无毛刺）
    reg [FRAME_BITS-2:0]   tx_shift;  // 免复位：{stop..,[parity,]d..d0}，右移发送，空载填 1
    reg [3:0]              bit_cnt;   // 免复位：剩余位数 FRAME_BITS..1
    reg [CNT_W-1:0]        clk_cnt;   // 免复位：位周期计数器
    reg                    busy;

    assign tx      = tx_out;
    assign tx_busy = busy;
    // 停止位槽（bit_cnt==1）在 1.5 位模式下延长半位
    wire bit_end = (STOP_MODE == 1 && bit_cnt == 4'd1)
                 ? (clk_cnt == BIT_PERIOD + HALF - 1)
                 : (clk_cnt == BIT_PERIOD - 1);

    // 控制通路 + 物理输出 FF（仅 3 FF 带复位）
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_out  <= 1'b1;
            busy    <= 1'b0;
            tx_done <= 1'b0;
        end else begin
            tx_done <= 1'b0;
            if (!busy) begin
                if (tx_en_rise) begin
                    tx_out <= 1'b0;           // 起始位直出
                    busy   <= 1'b1;
                end
            end else if (bit_end) begin
                if (bit_cnt == 4'd1) begin    // 停止位最后一个周期
                    tx_out  <= 1'b1;
                    busy    <= 1'b0;
                    tx_done <= 1'b1;
                end else begin
                    tx_out  <= tx_shift[0];
                end
            end
        end
    end

    // 数据移位链与计数器（免复位，最小化控制集）
    always @(posedge clk) begin
        if (!busy) begin
            if (tx_en_rise) begin
                tx_shift <= PARITY_EN ? {{STOP_BITS{1'b1}}, parity_bit, tx_data}
                                      : {{STOP_BITS{1'b1}},             tx_data};
                bit_cnt  <= FRAME_BITS[3:0];
                clk_cnt  <= {CNT_W{1'b0}};
            end
        end else if (bit_end) begin
            clk_cnt  <= {CNT_W{1'b0}};
            tx_shift <= {1'b1, tx_shift[FRAME_BITS-2:1]};
            bit_cnt  <= bit_cnt - 4'd1;
        end else begin
            clk_cnt  <= clk_cnt + 1'b1;
        end
    end

endmodule
