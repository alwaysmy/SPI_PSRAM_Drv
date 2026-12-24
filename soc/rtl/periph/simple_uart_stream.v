`timescale 1ns / 1ps
//==============================================================================
// simple_uart_stream — 易对接、高稳健流式全双工 UART 内核
//
// 设计原则：
//   - 单时钟域 + 同步高有效复位（clk / rst），数据通路与 RAM 免复位（控制集最小化）
//   - 原生 valid/ready 流式接口（与 AXI4-Stream tvalid/tready/tdata 一一对应）
//     * s_tx_ready / m_rx_valid / m_rx_data 全部寄存器输出，无长组合反压链
//     * m_rx_frame_err / m_rx_parity_err 随字节同通道（in-band）穿过 RX 缓冲
//   - 可配深度 LUTRAM 友好 FIFO（TX_FIFO_DEPTH / RX_FIFO_DEPTH = 0 或 2 的幂 >=2）
//     * TX_FIFO_DEPTH > 0 时背靠背零气泡连续发送
//     * RX_FIFO_DEPTH = 0 时仍带 1 级保持寄存器与 o_rx_overrun 溢出检测
//   - RX 3FF 无亚稳态同步 + 可配位中心 3 点多数表决（MAJ3_EN）+ armed/fall_pend 抗坏帧与零间隙背靠背
//==============================================================================
module simple_uart_stream #(
    parameter CLK_FREQ      = 50_000_000,
    parameter BAUD_RATE     = 115200,
    parameter DATA_BITS     = 8,   // 8 或 9
    parameter PARITY_MODE   = 0,   // 0=无, 1=even, 2=odd, 3=mark, 4=space
    parameter STOP_MODE     = 0,   // 0=1 位, 1=1.5 位, 2=2 位
    parameter MAJ3_EN       = 1,   // 1=当 BIT_PERIOD>=8 时启用位中心 3 点多数表决
    parameter TX_FIFO_DEPTH = 0,   // 0=直通(无 FIFO), 或 >=2 的 2 的幂(如 16/32/64)
    parameter RX_FIFO_DEPTH = 0    // 0=1 级保持寄存器, 或 >=2 的 2 的幂(如 16/32/64)
)(
    input  wire                 clk,
    input  wire                 rst,           // 同步高有效复位

    // TX 原生 valid/ready 流式输入
    input  wire                 s_tx_valid,
    output wire                 s_tx_ready,
    input  wire [DATA_BITS-1:0] s_tx_data,

    // RX 原生 valid/ready 流式输出（错误标志随字节同通道携带）
    output wire                 m_rx_valid,
    input  wire                 m_rx_ready,
    output wire [DATA_BITS-1:0] m_rx_data,
    output wire                 m_rx_frame_err,
    output wire                 m_rx_parity_err,

    // 扁平状态端口
    output wire                 o_tx_busy,
    output wire                 o_rx_busy,
    output reg                  o_rx_overrun,  // RX 满时丢新字节的 1 拍脉冲

    // UART 物理引脚
    output wire                 o_tx,
    input  wire                 i_rx
);
    localparam BIT_PERIOD   = (CLK_FREQ + BAUD_RATE/2) / BAUD_RATE;
    localparam HALF         = BIT_PERIOD / 2;
    localparam TX_CNT_W     = $clog2(BIT_PERIOD + (STOP_MODE == 1 ? HALF : 0));
    localparam RX_CNT_W     = $clog2(BIT_PERIOD);
    localparam PARITY_EN    = (PARITY_MODE != 0);
    localparam STOP_BITS    = (STOP_MODE == 2) ? 2 : 1;
    localparam FRAME_BITS   = 1 + DATA_BITS + PARITY_EN + STOP_BITS;
    localparam STOP_BIT_IDX = DATA_BITS + PARITY_EN;
    localparam USE_MAJ3     = (MAJ3_EN != 0) && (BIT_PERIOD >= 8);
    localparam MAJ_STEP     = USE_MAJ3 ? ((BIT_PERIOD >= 16) ? (BIT_PERIOD / 16) : 1) : 0;
    localparam HALF_BASE    = (BIT_PERIOD >= 5) ? ((BIT_PERIOD - 3) / 2) : 0;
    localparam CONFIRM_CNT  = HALF_BASE + MAJ_STEP;
    localparam RX_PAY_W     = DATA_BITS + 1 + PARITY_EN; // 无校验时仅 {frame_err, data}，省 1 位宽

`ifndef SYNTHESIS
    initial begin
        if (BIT_PERIOD < 4)
            $error("BIT_PERIOD=%0d too small: need CLK_FREQ >= 4*BAUD_RATE", BIT_PERIOD);
        if (DATA_BITS != 8 && DATA_BITS != 9)
            $error("DATA_BITS=%0d illegal (8 or 9)", DATA_BITS);
        if (PARITY_MODE < 0 || PARITY_MODE > 4)
            $error("PARITY_MODE=%0d illegal (0..4)", PARITY_MODE);
        if (STOP_MODE < 0 || STOP_MODE > 2)
            $error("STOP_MODE=%0d illegal (0/1/2)", STOP_MODE);
        if (TX_FIFO_DEPTH != 0 && (TX_FIFO_DEPTH < 2 || ((TX_FIFO_DEPTH & (TX_FIFO_DEPTH - 1)) != 0)))
            $error("TX_FIFO_DEPTH=%0d must be 0 or power-of-2 >= 2", TX_FIFO_DEPTH);
        if (RX_FIFO_DEPTH != 0 && (RX_FIFO_DEPTH < 2 || ((RX_FIFO_DEPTH & (RX_FIFO_DEPTH - 1)) != 0)))
            $error("RX_FIFO_DEPTH=%0d must be 0 or power-of-2 >= 2", RX_FIFO_DEPTH);
    end
`endif

    //==========================================================================
    // 1. TX 缓冲（可选 LUTRAM FIFO）+ 移位发送器（移位链与计数器免复位）
    //==========================================================================
    reg                    tx_out;      // 1-bit 输出 FF（同步置 1，0 组合级无毛刺）
    reg  [FRAME_BITS-2:0]  tx_shift;    // 免复位数据移位链：{stop..,[parity,]d..d0}
    reg  [3:0]             tx_bit_cnt;  // 免复位
    reg  [TX_CNT_W-1:0]    tx_clk_cnt;  // 免复位
    reg                    tx_busy;

    wire tx_bit_end = (STOP_MODE == 1 && tx_bit_cnt == 4'd1)
                    ? (tx_clk_cnt == BIT_PERIOD + HALF - 1)
                    : (tx_clk_cnt == BIT_PERIOD - 1);
    wire tx_frame_end = tx_busy && tx_bit_end && (tx_bit_cnt == 4'd1);

    wire                 tx_load_en;
    wire [DATA_BITS-1:0] tx_load_data;
    wire                 tx_fifo_has_data;

    generate
        if (TX_FIFO_DEPTH == 0) begin : gen_tx_direct
            assign s_tx_ready       = ~tx_busy;
            assign tx_load_en       = s_tx_valid && ~tx_busy;
            assign tx_load_data     = s_tx_data;
            assign tx_fifo_has_data = 1'b0;
        end else begin : gen_tx_fifo
            localparam TX_AW = $clog2(TX_FIFO_DEPTH);

            (* ram_style = "distributed" *)
            reg [DATA_BITS-1:0] tx_mem [0:TX_FIFO_DEPTH-1]; // 免复位，推断 LUTRAM

            reg [TX_AW:0] tx_wr_ptr;
            reg [TX_AW:0] tx_rd_ptr;
            reg           tx_full_q;

            wire tx_empty = (tx_wr_ptr == tx_rd_ptr);
            wire tx_push  = s_tx_valid && ~tx_full_q;
            wire tx_pop   = ~tx_empty && (~tx_busy || tx_frame_end);

            wire [TX_AW:0] tx_wr_next = tx_wr_ptr + {{TX_AW{1'b0}}, tx_push};
            wire [TX_AW:0] tx_rd_next = tx_rd_ptr + {{TX_AW{1'b0}}, tx_pop};

            always @(posedge clk) begin
                if (tx_push)
                    tx_mem[tx_wr_ptr[TX_AW-1:0]] <= s_tx_data;
            end

            always @(posedge clk) begin
                if (rst) begin
                    tx_wr_ptr <= {(TX_AW+1){1'b0}};
                    tx_rd_ptr <= {(TX_AW+1){1'b0}};
                    tx_full_q <= 1'b0;
                end else begin
                    tx_wr_ptr <= tx_wr_next;
                    tx_rd_ptr <= tx_rd_next;
                    tx_full_q <= (tx_wr_next[TX_AW] != tx_rd_next[TX_AW]) &&
                                 (tx_wr_next[TX_AW-1:0] == tx_rd_next[TX_AW-1:0]);
                end
            end

            assign s_tx_ready       = ~tx_full_q;
            assign tx_load_en       = tx_pop;
            assign tx_load_data     = tx_mem[tx_rd_ptr[TX_AW-1:0]];
            assign tx_fifo_has_data = ~tx_empty;
        end
    endgenerate

    wire tx_parity_bit =
        (PARITY_MODE == 1) ? (^tx_load_data)    :
        (PARITY_MODE == 2) ? (~(^tx_load_data)) :
        (PARITY_MODE == 3) ? 1'b1               :
        1'b0;

    // TX 控制通路 + 输出 FF（仅 2 FF 带复位）
    always @(posedge clk) begin
        if (rst) begin
            tx_out  <= 1'b1;
            tx_busy <= 1'b0;
        end else if (tx_load_en) begin
            tx_out  <= 1'b0;           // 起始位直出
            tx_busy <= 1'b1;
        end else if (tx_busy && tx_bit_end) begin
            if (tx_bit_cnt == 4'd1) begin
                tx_out  <= 1'b1;
                tx_busy <= 1'b0;
            end else begin
                tx_out  <= tx_shift[0];
            end
        end
    end

    // TX 数据移位链与计数器（免复位）
    always @(posedge clk) begin
        if (tx_load_en) begin
            tx_shift   <= PARITY_EN ? {{STOP_BITS{1'b1}}, tx_parity_bit, tx_load_data}
                                    : {{STOP_BITS{1'b1}},                tx_load_data};
            tx_bit_cnt <= FRAME_BITS[3:0];
            tx_clk_cnt <= {TX_CNT_W{1'b0}};
        end else if (tx_busy) begin
            if (tx_bit_end) begin
                tx_clk_cnt <= {TX_CNT_W{1'b0}};
                tx_shift   <= {1'b1, tx_shift[FRAME_BITS-2:1]};
                tx_bit_cnt <= tx_bit_cnt - 4'd1;
            end else begin
                tx_clk_cnt <= tx_clk_cnt + 1'b1;
            end
        end
    end

    assign o_tx      = tx_out;
    assign o_tx_busy = tx_busy || tx_fifo_has_data;

    //==========================================================================
    // 2. RX 接收引擎（3FF 同步 + 可配 3 点多数表决 + armed/fall_pend）
    //==========================================================================
    (* ASYNC_REG = "TRUE" *) reg r0;
    (* ASYNC_REG = "TRUE" *) reg r1;
    reg r2;

    reg                 rx_busy;
    reg                 rx_armed;
    reg                 rx_fall_pend;
    reg [RX_CNT_W-1:0]  rx_cnt;         // 免复位：进入 armed/busy 时清零，空闲门控停计
    reg [3:0]           rx_bit_cnt;     // 免复位
    reg [DATA_BITS-1:0] rx_shft;        // 免复位数据通路
    reg                 rx_parity_smp;  // 免复位数据通路
    reg                 rx_s0, rx_s1;   // 免复位数据通路

    always @(posedge clk) begin
        if (rst) {r2, r1, r0} <= 3'b111;
        else     {r2, r1, r0} <= {r1, r0, i_rx};
    end

    wire rx_fall       = r2 & ~r1;
    wire rx_maj_bit    = USE_MAJ3 ? ((rx_s0 & rx_s1) | (rx_s0 & r1) | (rx_s1 & r1)) : r1;
    wire rx_anchor_en  = !rx_busy && (rx_fall || rx_fall_pend);
    wire rx_confirm_at = rx_armed && !rx_busy && (rx_cnt == CONFIRM_CNT[RX_CNT_W-1:0]);
    wire rx_confirm_en = rx_confirm_at && (rx_maj_bit == 1'b0);

    wire rx_exp_par =
        (PARITY_MODE == 1) ? (^rx_shft)    :
        (PARITY_MODE == 2) ? (~(^rx_shft)) :
        (PARITY_MODE == 3) ? 1'b1          :
        1'b0;

    wire rx_frame_done = rx_busy && (rx_cnt == BIT_PERIOD - 1) && (rx_bit_cnt == STOP_BIT_IDX[3:0]);
    wire rx_ferr_now   = ~rx_maj_bit;
    wire rx_perr_now   = PARITY_EN ? (rx_parity_smp != rx_exp_par) : 1'b0;
    wire [RX_PAY_W-1:0] rx_pay_in;

    generate
        if (PARITY_EN) begin : gen_rx_pay_par
            assign rx_pay_in = {rx_perr_now, rx_ferr_now, rx_shft};
        end else begin : gen_rx_pay_nopar
            assign rx_pay_in = {rx_ferr_now, rx_shft};
        end
    endgenerate

    always @(posedge clk) begin
        if (rst)                                                                         rx_fall_pend <= 1'b0;
        else if (rx_anchor_en)                                                           rx_fall_pend <= 1'b0;
        else if (rx_confirm_at)                                                          rx_fall_pend <= 1'b0;
        else if (rx_busy && rx_cnt == BIT_PERIOD - 1 && rx_bit_cnt != STOP_BIT_IDX[3:0]) rx_fall_pend <= 1'b0;
        else if (rx_fall)                                                                rx_fall_pend <= 1'b1;
    end

    // 数据通路与计数器（免复位，空闲停计降功耗）
    always @(posedge clk) begin
        if (USE_MAJ3) begin
            if (rx_armed && !rx_busy) begin
                if (rx_cnt == (CONFIRM_CNT - 2*MAJ_STEP)) rx_s0 <= r1;
                if (rx_cnt == (CONFIRM_CNT - MAJ_STEP))   rx_s1 <= r1;
            end else if (rx_busy) begin
                if (rx_cnt == (BIT_PERIOD - 1 - 2*MAJ_STEP)) rx_s0 <= r1;
                if (rx_cnt == (BIT_PERIOD - 1 - MAJ_STEP))   rx_s1 <= r1;
            end
        end

        if (rx_anchor_en) begin
            rx_cnt <= {RX_CNT_W{1'b0}};
        end else if (rx_confirm_at) begin
            if (rx_confirm_en) begin
                rx_cnt     <= {RX_CNT_W{1'b0}};
                rx_bit_cnt <= 4'd0;
            end
        end else if (rx_busy && rx_cnt == BIT_PERIOD - 1) begin
            rx_cnt <= {RX_CNT_W{1'b0}};
            if (rx_bit_cnt < DATA_BITS[3:0]) begin
                rx_shft    <= {rx_maj_bit, rx_shft[DATA_BITS-1:1]};
                rx_bit_cnt <= rx_bit_cnt + 4'd1;
            end else if (PARITY_EN && rx_bit_cnt == DATA_BITS[3:0]) begin
                rx_parity_smp <= rx_maj_bit;
                rx_bit_cnt    <= rx_bit_cnt + 4'd1;
            end
        end else if (rx_armed || rx_busy) begin
            rx_cnt <= rx_cnt + 1'b1;
        end
    end

    // 控制通路（同步高有效复位，仅 2 FF）
    always @(posedge clk) begin
        if (rst) begin
            rx_busy  <= 1'b0;
            rx_armed <= 1'b0;
        end else if (rx_anchor_en) begin
            rx_armed <= 1'b1;
        end else if (rx_confirm_at) begin
            rx_armed <= 1'b0;
            if (rx_confirm_en)
                rx_busy <= 1'b1;
        end else if (rx_frame_done) begin
            rx_busy  <= 1'b0;
            rx_armed <= 1'b0;
        end
    end

    assign o_rx_busy = rx_busy;

    //==========================================================================
    // 3. RX 缓冲（可选 LUTRAM FIFO）+ 寄存器化输出级
    //==========================================================================
    reg                rx_out_valid;
    reg [RX_PAY_W-1:0] rx_out_pay; // 免复位数据通路

    wire rx_out_free = ~rx_out_valid || m_rx_ready;

    generate
        if (RX_FIFO_DEPTH == 0) begin : gen_rx_hold
            always @(posedge clk) begin
                if (rx_frame_done && rx_out_free)
                    rx_out_pay <= rx_pay_in;
            end

            always @(posedge clk) begin
                if (rst) begin
                    rx_out_valid <= 1'b0;
                    o_rx_overrun <= 1'b0;
                end else begin
                    o_rx_overrun <= 1'b0;
                    if (rx_frame_done) begin
                        if (rx_out_free) rx_out_valid <= 1'b1;
                        else             o_rx_overrun <= 1'b1;
                    end else if (m_rx_ready) begin
                        rx_out_valid <= 1'b0;
                    end
                end
            end
        end else begin : gen_rx_fifo
            localparam RX_AW = $clog2(RX_FIFO_DEPTH);

            (* ram_style = "distributed" *)
            reg [RX_PAY_W-1:0] rx_mem [0:RX_FIFO_DEPTH-1]; // 免复位，推断 LUTRAM

            reg [RX_AW:0] rx_wr_ptr;
            reg [RX_AW:0] rx_rd_ptr;

            wire rx_fifo_empty = (rx_wr_ptr == rx_rd_ptr);
            wire rx_fifo_full  = (rx_wr_ptr[RX_AW] != rx_rd_ptr[RX_AW]) &&
                                 (rx_wr_ptr[RX_AW-1:0] == rx_rd_ptr[RX_AW-1:0]);
            wire rx_bypass     = rx_frame_done && rx_fifo_empty && rx_out_free;
            wire rx_pop        = ~rx_fifo_empty && rx_out_free;
            wire rx_push       = rx_frame_done && ~rx_bypass && (~rx_fifo_full || rx_pop);
            wire rx_drop       = rx_frame_done && ~rx_bypass && rx_fifo_full && ~rx_pop;

            always @(posedge clk) begin
                if (rx_push)
                    rx_mem[rx_wr_ptr[RX_AW-1:0]] <= rx_pay_in;
            end

            always @(posedge clk) begin
                if (rx_bypass)
                    rx_out_pay <= rx_pay_in;
                else if (rx_pop)
                    rx_out_pay <= rx_mem[rx_rd_ptr[RX_AW-1:0]];
            end

            always @(posedge clk) begin
                if (rst) begin
                    rx_wr_ptr    <= {(RX_AW+1){1'b0}};
                    rx_rd_ptr    <= {(RX_AW+1){1'b0}};
                    rx_out_valid <= 1'b0;
                    o_rx_overrun <= 1'b0;
                end else begin
                    o_rx_overrun <= rx_drop;
                    if (rx_push) rx_wr_ptr <= rx_wr_ptr + 1'b1;
                    if (rx_pop)  rx_rd_ptr <= rx_rd_ptr + 1'b1;

                    if (rx_bypass || rx_pop)
                        rx_out_valid <= 1'b1;
                    else if (m_rx_ready)
                        rx_out_valid <= 1'b0;
                end
            end
        end
    endgenerate

    assign m_rx_valid     = rx_out_valid;
    assign m_rx_data      = rx_out_pay[DATA_BITS-1:0];
    assign m_rx_frame_err = rx_out_pay[DATA_BITS];

    generate
        if (PARITY_EN) begin : gen_rx_perr_out
            assign m_rx_parity_err = rx_out_pay[DATA_BITS+1];
        end else begin : gen_rx_perr_zero
            assign m_rx_parity_err = 1'b0;
        end
    endgenerate

endmodule
