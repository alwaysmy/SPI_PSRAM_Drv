`timescale 1ns / 1ps
//==============================================================================
// simple_uart_rx — 资源节约型 UART 接收器（8N1）
//
// 架构：2FF 同步 → 下降沿检测 → 半位中点确认起始位 → 单计数器逐位中点采样
//   - 采样点数学：确认点与采样点均读 r1（2 拍延迟信号），边沿锚点 +2 拍
//     恰好补偿，数据位采样点精确落在位中心（逐拍推导见 DESIGN.md §3）
//   - 停止位中点无条件收帧（v1 的"坏停止位 → rx_busying 卡死 → 盲区/伪字节"
//     缺陷已修复），frame_error 指示停止位电平
//
// 接口契约：
//   rx_data     : 帧完成时更新并保持到下一帧；与 rx_done 同拍有效
//   rx_done     : 停止位中点的单周期脉冲（比线路实际帧尾早半位，可背靠背接收）
//   frame_error : 与 rx_done 同拍有效，1 = 停止位采样为 0（波特率失配/break/
//                 噪声），下游可据此丢弃该字节
//   break 行为  : 线路持续低电平期间按"0x00 + frame_error"字节流逐帧上报
//                 （符合 UART break 语义），线路恢复后自动继续接收，无锁死
//   校验        : PARITY_MODE 编译期选择 无/even/odd/mark/space；parity_error 在
//                 rx_done 同拍指示校验失败（数据仍交付）
//   数据位宽    : DATA_BITS 8/9；接收侧对 1.5/2 停止位天然兼容（多余停止位=空闲）
//
// 资源（xc7a35t 实测见 TEST_REPORT.md）：无校验 ~34 FF，带校验 +2 FF
//==============================================================================
module simple_uart_rx #(
    parameter BAUD_RATE   = 115200,
    parameter CLK_FREQ    = 50_000_000,
    parameter DATA_BITS   = 8,   // 8 或 9（须与对端 TX 一致）
    parameter PARITY_MODE = 0,   // 0=无, 1=even, 2=odd, 3=mark, 4=space
    parameter STOP_MODE   = 0,   // 不影响接收：多于 1 位的停止位被视为空闲（仅为与 TX 对称）
    parameter MAJ3_EN     = 1    // 1=当 BIT_PERIOD>=8 时启用位中心 3 点多数表决（抗窄毛刺）；0=单点中心采样
)(
    input  wire       clk,
    input  wire       rst_n,       // 异步低复位
    input  wire       rx,
    output reg  [DATA_BITS-1:0] rx_data,
    output reg        rx_done,
    output reg        frame_error,
    output reg        parity_error   // 与 rx_done 同拍有效（PARITY_MODE=0 恒 0）
);
    localparam BIT_PERIOD   = (CLK_FREQ + BAUD_RATE/2) / BAUD_RATE;
    localparam CNT_W        = $clog2(BIT_PERIOD);
    localparam PARITY_EN    = (PARITY_MODE != 0);
    localparam STOP_BIT_IDX = DATA_BITS + PARITY_EN;
    localparam USE_MAJ3     = (MAJ3_EN != 0) && (BIT_PERIOD >= 8);
    localparam MAJ_STEP     = USE_MAJ3 ? ((BIT_PERIOD >= 16) ? (BIT_PERIOD / 16) : 1) : 0;
    // 3FF 同步（r0->r1->r2，边沿=r2&~r1，采样 r1）：cnt==k 读到线路@(1+k) 拍，
    // 对应真实下降沿后 (1+k, 2+k] 拍，均值为 k+1.5；令中心 k_mid=(BIT_PERIOD-3)/2。
    localparam HALF_BASE    = (BIT_PERIOD >= 5) ? ((BIT_PERIOD - 3) / 2) : 0;
    localparam CONFIRM_CNT  = HALF_BASE + MAJ_STEP;

    // 参数合法性 elaboration 检查（半位确认要求 BIT_PERIOD >= 4）
`ifndef SYNTHESIS
    initial begin
        if (BIT_PERIOD < 4) $error("BIT_PERIOD=%0d too small: need CLK_FREQ >= 4*BAUD_RATE", BIT_PERIOD);
        if (PARITY_MODE < 0 || PARITY_MODE > 4) $error("PARITY_MODE=%0d illegal (0..4)", PARITY_MODE);
        if (DATA_BITS != 8 && DATA_BITS != 9) $error("DATA_BITS=%0d illegal (8 or 9)", DATA_BITS);
    end
`endif

    // 3FF 同步（r0/r1 为 2 级同步器，r2 用于无亚稳态边沿检测；采样读已同步的 r1）
    (* ASYNC_REG = "TRUE" *) reg r0;
    (* ASYNC_REG = "TRUE" *) reg r1;
    reg r2;

    reg                 busy;
    reg                 armed;      // 已被下降沿武装；确认/拒绝/收帧后解除
    reg                 fall_pend;  // 下降沿粘滞锁存：覆盖帧尾采样沿前后 ±2 拍背靠背沿
    reg [CNT_W-1:0]     cnt;
    reg [3:0]           bit_cnt;    // 已采样位数：0..DATA_BITS-1 数据，DATA_BITS 校验(若启用)，STOP_BIT_IDX 停止位
    reg [DATA_BITS-1:0] shft;
    reg                 parity_smp; // 采样到的校验位（仅 PARITY_EN 使用）
    reg                 s0, s1;     // 3 点多数表决前两拍采样（仅 USE_MAJ3 使用）

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) {r2, r1, r0} <= 3'b111;
        else        {r2, r1, r0} <= {r1, r0, rx};
    end

    wire rx_fall    = r2 & ~r1;                                    // 无亚稳态 1 拍下降沿脉冲
    wire maj_bit    = USE_MAJ3 ? ((s0 & s1) | (s0 & r1) | (s1 & r1)) : r1;
    wire anchor_en  = !busy && (rx_fall || fall_pend);             // 起始沿锚定（含帧尾同拍沿）
    wire confirm_at = armed && !busy && (cnt == CONFIRM_CNT[CNT_W-1:0]);
    wire confirm_en = confirm_at && (maj_bit == 1'b0);

    // 期望校验值（在停止位采样沿与收到的校验位比对；shft 已含全部数据位）
    wire exp_par =
        (PARITY_MODE == 1) ? (^shft)    :  // even
        (PARITY_MODE == 2) ? (~(^shft)) :  // odd
        (PARITY_MODE == 3) ? 1'b1       :  // mark
        1'b0;                              // space

    // 粘滞沿锁存：消费 > 数据/校验位采样边清除 > 捕获（停止位槽不清除，保留背靠背沿）
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)                                                                   fall_pend <= 1'b0;
        else if (anchor_en)                                                           fall_pend <= 1'b0;
        else if (confirm_at)                                                          fall_pend <= 1'b0;
        else if (busy && cnt == BIT_PERIOD - 1 && bit_cnt != STOP_BIT_IDX[3:0])       fall_pend <= 1'b0;
        else if (rx_fall)                                                             fall_pend <= 1'b1;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy         <= 1'b0;
            armed        <= 1'b0;
            cnt          <= {CNT_W{1'b0}};
            bit_cnt      <= 4'd0;
            shft         <= {DATA_BITS{1'b0}};
            parity_smp   <= 1'b0;
            s0           <= 1'b1;
            s1           <= 1'b1;
            rx_data      <= {DATA_BITS{1'b0}};
            rx_done      <= 1'b0;
            frame_error  <= 1'b0;
            parity_error <= 1'b0;
        end else begin
            rx_done      <= 1'b0;
            parity_error <= 1'b0;

            if (USE_MAJ3) begin
                if (armed && !busy) begin
                    if (cnt == (CONFIRM_CNT - 2*MAJ_STEP)) s0 <= r1;
                    if (cnt == (CONFIRM_CNT - MAJ_STEP))   s1 <= r1;
                end else if (busy) begin
                    if (cnt == (BIT_PERIOD - 1 - 2*MAJ_STEP)) s0 <= r1;
                    if (cnt == (BIT_PERIOD - 1 - MAJ_STEP))   s1 <= r1;
                end
            end

            if (anchor_en) begin
                cnt     <= {CNT_W{1'b0}};          // 起始沿锚定
                armed   <= 1'b1;
            end else if (confirm_at) begin
                armed   <= 1'b0;
                if (confirm_en) begin
                    cnt     <= {CNT_W{1'b0}};      // 起始位中心确认，重锚定
                    busy    <= 1'b1;
                    bit_cnt <= 4'd0;
                end else begin
                    cnt     <= cnt + 1'b1;         // 毛刺拒绝，解除武装
                end
            end else if (busy && cnt == BIT_PERIOD - 1) begin
                cnt <= {CNT_W{1'b0}};
                if (bit_cnt < DATA_BITS[3:0]) begin
                    shft    <= {maj_bit, shft[DATA_BITS-1:1]}; // LSB first
                    bit_cnt <= bit_cnt + 4'd1;
                end else if (PARITY_EN && bit_cnt == DATA_BITS[3:0]) begin
                    parity_smp <= maj_bit;         // 数据后的下一个采样点 = 校验位中心
                    bit_cnt    <= bit_cnt + 4'd1;
                end else begin
                    // 最终采样点 = 停止位中心：无条件收帧
                    rx_data      <= shft;
                    rx_done      <= 1'b1;
                    frame_error  <= ~maj_bit;
                    parity_error <= PARITY_EN ? (parity_smp != exp_par) : 1'b0;
                    busy         <= 1'b0;
                    armed        <= 1'b0;          // 低电平残留（break）不再伪确认
                end
            end else begin
                cnt <= cnt + 1'b1;                 // 空闲时自由计数（自然回绕）
            end
        end
    end

endmodule
