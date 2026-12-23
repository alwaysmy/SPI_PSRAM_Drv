`timescale 1ns / 1ps
//=============================================================================================
// axi4_psram_dma : 256B 突发 AXI4 DMA 引擎（MMIO 控制，旁路 L2 直连 psram_axi4_to_native）
//
// 支持模式（cfg_mode[1:0]）：
//   · 2'b00 FILL     : 以 256B (64-beat × 32b INCR) 突发高速填充 DST（cfg_fill_inc=1 时逐字自增）
//                      最多 4 笔 AW 在飞，喂满 psram_axi4_to_native 4-credit 写流水
//   · 2'b01 READ_SUM : 以 256B 突发 2-in-flight 预取高速读 SRC，硬件实时计算 32-bit XOR 校验和
//   · 2'b10 COPY     : 内置 512-word (2 KB = 8 × 256B, 1 RAMB18) 缓冲 FIFO，读写并发流水搬运
//                      SRC -> DST，同时输出 32-bit XOR 校验和
//
// 内置硬件周期计数器 dma_cycles：精确统计从 start 脉冲到最后一笔 BVALID/RLAST 的 soc_clk 周期数
//=============================================================================================

`default_nettype none

module axi4_psram_dma #(
    parameter integer ADDR_WIDTH = 23,
    parameter integer ID_WIDTH   = 4
)(
    input  wire                  clk,
    input  wire                  rst_n,

    // ---- MMIO 控制与状态接口（soc_clk 域）----
    input  wire                  cfg_start,      // 1 拍启动脉冲（空闲时生效）
    input  wire [1:0]            cfg_mode,       // 0=FILL, 1=READ_SUM, 2=COPY
    input  wire                  cfg_fill_inc,   // FILL 模式 1=每字 +1
    input  wire [ADDR_WIDTH-1:0] cfg_src,        // 源地址（4B 对齐）
    input  wire [ADDR_WIDTH-1:0] cfg_dst,        // 目的地址（4B 对齐）
    input  wire [23:0]           cfg_len_bytes,  // 字节数（4B 对齐，最大 8 MiB）
    input  wire [31:0]           cfg_fill_val,   // FILL 初始字

    output reg                   dma_busy,
    output reg                   dma_done,
    output reg                   dma_err,
    output reg  [31:0]           dma_cycles,
    output reg  [31:0]           dma_result,

    // ---- AXI4 主机口（接 axi4_psram_arb M1）----
    output wire [ID_WIDTH-1:0]   m_axi_awid,
    output reg  [ADDR_WIDTH-1:0] m_axi_awaddr,
    output reg  [7:0]            m_axi_awlen,
    output wire [2:0]            m_axi_awsize,
    output wire [1:0]            m_axi_awburst,
    output reg                   m_axi_awvalid,
    input  wire                  m_axi_awready,

    output reg  [31:0]           m_axi_wdata,
    output wire [3:0]            m_axi_wstrb,
    output reg                   m_axi_wlast,
    output reg                   m_axi_wvalid,
    input  wire                  m_axi_wready,

    input  wire [ID_WIDTH-1:0]   m_axi_bid,
    input  wire [1:0]            m_axi_bresp,
    input  wire                  m_axi_bvalid,
    output wire                  m_axi_bready,

    output wire [ID_WIDTH-1:0]   m_axi_arid,
    output reg  [ADDR_WIDTH-1:0] m_axi_araddr,
    output reg  [7:0]            m_axi_arlen,
    output wire [2:0]            m_axi_arsize,
    output wire [1:0]            m_axi_arburst,
    output reg                   m_axi_arvalid,
    input  wire                  m_axi_arready,

    input  wire [ID_WIDTH-1:0]   m_axi_rid,
    input  wire [31:0]           m_axi_rdata,
    input  wire [1:0]            m_axi_rresp,
    input  wire                  m_axi_rlast,
    input  wire                  m_axi_rvalid,
    output wire                  m_axi_rready
);

    localparam [1:0] MODE_FILL     = 2'b00;
    localparam [1:0] MODE_READ_SUM = 2'b01;
    localparam [1:0] MODE_COPY     = 2'b10;

    localparam integer MAX_BURST_W = 64;     // 256 B = 64 × 4 B
    localparam integer FIFO_BITS   = 9;      // 512 words = 2 KB (1 RAMB18)
    localparam integer FIFO_DEPTH  = 1 << FIFO_BITS;

    assign m_axi_awid    = {ID_WIDTH{1'b0}};
    assign m_axi_awsize  = 3'd2;             // 4 bytes
    assign m_axi_awburst = 2'b01;            // INCR
    assign m_axi_wstrb   = 4'b1111;
    assign m_axi_bready  = 1'b1;

    assign m_axi_arid    = {ID_WIDTH{1'b0}};
    assign m_axi_arsize  = 3'd2;
    assign m_axi_arburst = 2'b01;            // INCR

    //================== 1. 内部 512×32b 同步 BRAM FIFO（供 COPY 模式读写并发）==================
    (* ram_style = "block" *) reg [31:0] fifo_ram [0:FIFO_DEPTH-1];
    reg [FIFO_BITS:0]   fifo_wr_ptr;
    reg [FIFO_BITS:0]   fifo_rd_ptr;
    reg [FIFO_BITS:0]   fifo_reserved;       // 已预约字数 = FIFO 中字数 + 在飞 AR 尚未回填字数
    wire [FIFO_BITS:0]  fifo_count = fifo_wr_ptr - fifo_rd_ptr;
    wire [FIFO_BITS:0]  fifo_space_rsv = FIFO_DEPTH[FIFO_BITS:0] - fifo_reserved;

    reg                 fifo_we;
    reg [FIFO_BITS-1:0] fifo_raddr;
    reg [31:0]          fifo_rdata;

    always @(posedge clk) begin
        if (fifo_we)
            fifo_ram[fifo_wr_ptr[FIFO_BITS-1:0]] <= m_axi_rdata;
        fifo_rdata <= fifo_ram[fifo_raddr];
    end

    //================== 2. 控制与读写独立流水寄存器 ==================
    reg [1:0]            mode_r;
    reg                  fill_inc_r;
    reg [31:0]           fill_cur;

    // 读引擎状态（MODE_READ_SUM / MODE_COPY）
    reg [ADDR_WIDTH-1:0] rd_addr_cur;
    reg [21:0]           rd_words_rem;       // 尚未发起 AR 的剩余字数
    reg [21:0]           r_words_rem;        // 尚未收到 R 数据的剩余字数
    reg [2:0]            ar_inflight;        // 在飞未收完 RLAST 的读突发数 (0..2)

    // 写引擎状态（MODE_FILL / MODE_COPY）
    localparam [1:0]
        W_IDLE   = 2'd0,
        W_PRIME0 = 2'd1,
        W_PRIME1 = 2'd2,
        W_SEND   = 2'd3;

    reg [1:0]            w_st;
    reg [ADDR_WIDTH-1:0] wr_addr_cur;
    reg [21:0]           wr_words_rem;       // 尚未发起写突发的剩余字数
    reg [6:0]            w_cur_words;        // 当前写突发总字数 (1..64)
    reg [6:0]            w_beats_left;       // 当前写突发剩余待发拍数 (0..63)
    reg [2:0]            aw_inflight;        // 在飞未收完 BVALID 的写突发数 (0..4)

    wire [6:0] next_ar_w = (rd_words_rem >= 22'd64) ? 7'd64 : rd_words_rem[6:0];
    wire [6:0] next_aw_w = (wr_words_rem >= 22'd64) ? 7'd64 : wr_words_rem[6:0];

    wire need_rd = (mode_r == MODE_READ_SUM) || (mode_r == MODE_COPY);
    wire need_wr = (mode_r == MODE_FILL)     || (mode_r == MODE_COPY);

    // 读通道随时准备接收（COPY 模式下 fifo_reserved 已确保 FIFO 永不溢出）
    assign m_axi_rready = dma_busy && need_rd;

    wire ar_fire = m_axi_arvalid && m_axi_arready;
    wire r_fire  = m_axi_rvalid  && m_axi_rready;
    wire aw_fire = m_axi_awvalid && m_axi_awready;
    wire w_fire  = m_axi_wvalid  && m_axi_wready;
    wire b_fire  = m_axi_bvalid  && m_axi_bready;

    // 组合生成 BRAM FIFO 读写控制
    always @(*) begin
        fifo_we    = (mode_r == MODE_COPY) && r_fire;
        fifo_raddr = fifo_rd_ptr[FIFO_BITS-1:0];
        case (w_st)
            W_PRIME0: fifo_raddr = fifo_rd_ptr[FIFO_BITS-1:0];
            W_PRIME1: fifo_raddr = fifo_rd_ptr[FIFO_BITS-1:0] + {{(FIFO_BITS-1){1'b0}}, 1'b1};
            W_SEND:   fifo_raddr = w_fire ? (fifo_rd_ptr[FIFO_BITS-1:0] + {{(FIFO_BITS-1){1'b0}}, 1'b1})
                                          :  fifo_rd_ptr[FIFO_BITS-1:0];
            default:  fifo_raddr = fifo_rd_ptr[FIFO_BITS-1:0];
        endcase
    end

    // 本拍 FIFO 弹出事件（仅 COPY 模式）
    wire copy_pop = (mode_r == MODE_COPY) &&
                    ((w_st == W_PRIME1) || ((w_st == W_SEND) && w_fire && (w_beats_left != 7'd0)));

    // 判定新 AR 是否可以发射
    wire can_issue_ar = dma_busy && need_rd && !m_axi_arvalid && (rd_words_rem != 22'd0) &&
                        (ar_inflight < 3'd2) &&
                        ((mode_r == MODE_READ_SUM) || (fifo_space_rsv >= {{(FIFO_BITS-6){1'b0}}, next_ar_w}));

    // 判定新 AW/W 突发是否可以启动
    wire can_start_wr = dma_busy && need_wr && (w_st == W_IDLE) && !m_axi_awvalid &&
                        (wr_words_rem != 22'd0) && (aw_inflight < 3'd4) &&
                        ((mode_r == MODE_FILL) || (fifo_count >= {{(FIFO_BITS-6){1'b0}}, next_aw_w}));

    // 任务完成条件
    wire rd_all_done = !need_rd || ((rd_words_rem == 22'd0) && (r_words_rem == 22'd0) && !m_axi_arvalid);
    wire wr_all_done = !need_wr || ((wr_words_rem == 22'd0) && (w_st == W_IDLE) && !m_axi_awvalid && (aw_inflight == 3'd0));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dma_busy      <= 1'b0;
            dma_done      <= 1'b0;
            dma_err       <= 1'b0;
            dma_cycles    <= 32'd0;
            dma_result    <= 32'd0;
            mode_r        <= MODE_FILL;
            fill_inc_r    <= 1'b0;
            fill_cur      <= 32'd0;
            rd_addr_cur   <= {ADDR_WIDTH{1'b0}};
            rd_words_rem  <= 22'd0;
            r_words_rem   <= 22'd0;
            ar_inflight   <= 3'd0;
            w_st          <= W_IDLE;
            wr_addr_cur   <= {ADDR_WIDTH{1'b0}};
            wr_words_rem  <= 22'd0;
            w_cur_words   <= 7'd0;
            w_beats_left  <= 7'd0;
            aw_inflight   <= 3'd0;
            fifo_wr_ptr   <= {(FIFO_BITS+1){1'b0}};
            fifo_rd_ptr   <= {(FIFO_BITS+1){1'b0}};
            fifo_reserved <= {(FIFO_BITS+1){1'b0}};
            m_axi_awaddr  <= {ADDR_WIDTH{1'b0}};
            m_axi_awlen   <= 8'd0;
            m_axi_awvalid <= 1'b0;
            m_axi_wdata   <= 32'd0;
            m_axi_wlast   <= 1'b0;
            m_axi_wvalid  <= 1'b0;
            m_axi_araddr  <= {ADDR_WIDTH{1'b0}};
            m_axi_arlen   <= 8'd0;
            m_axi_arvalid <= 1'b0;
        end else begin
            // ---- 启动新任务 ----
            if (!dma_busy) begin
                if (cfg_start) begin
                    if (cfg_len_bytes[23:2] == 22'd0) begin
                        dma_busy   <= 1'b0;
                        dma_done   <= 1'b1;
                        dma_err    <= 1'b0;
                        dma_cycles <= 32'd0;
                        dma_result <= 32'd0;
                    end else begin
                        dma_busy      <= 1'b1;
                        dma_done      <= 1'b0;
                        dma_err       <= 1'b0;
                        dma_cycles    <= 32'd0;
                        dma_result    <= 32'd0;
                        mode_r        <= cfg_mode;
                        fill_inc_r    <= cfg_fill_inc;
                        fill_cur      <= cfg_fill_val;
                        rd_addr_cur   <= {cfg_src[ADDR_WIDTH-1:2], 2'b00};
                        rd_words_rem  <= cfg_len_bytes[23:2];
                        r_words_rem   <= cfg_len_bytes[23:2];
                        ar_inflight   <= 3'd0;
                        w_st          <= W_IDLE;
                        wr_addr_cur   <= {cfg_dst[ADDR_WIDTH-1:2], 2'b00};
                        wr_words_rem  <= cfg_len_bytes[23:2];
                        aw_inflight   <= 3'd0;
                        fifo_wr_ptr   <= {(FIFO_BITS+1){1'b0}};
                        fifo_rd_ptr   <= {(FIFO_BITS+1){1'b0}};
                        fifo_reserved <= {(FIFO_BITS+1){1'b0}};
                    end
                end
            end else begin
                // ---- 运行期周期统计 ----
                dma_cycles <= dma_cycles + 32'd1;

                // ---- 1. 读地址发射 (AR) ----
                if (ar_fire) begin
                    m_axi_arvalid <= 1'b0;
                end else if (can_issue_ar) begin
                    m_axi_araddr  <= rd_addr_cur;
                    m_axi_arlen   <= {1'b0, next_ar_w} - 8'd1;
                    m_axi_arvalid <= 1'b1;
                    rd_addr_cur   <= rd_addr_cur + {{(ADDR_WIDTH-9){1'b0}}, next_ar_w, 2'b00};
                    rd_words_rem  <= rd_words_rem - {{15{1'b0}}, next_ar_w};
                end

                // 在飞 AR 计数：发射 +1，收到 RLAST -1
                ar_inflight <= ar_inflight
                               + (can_issue_ar ? 3'd1 : 3'd0)
                               - ((r_fire && m_axi_rlast) ? 3'd1 : 3'd0);

                // ---- 2. 读数据接收 (R) ----
                if (r_fire) begin
                    dma_result  <= dma_result ^ m_axi_rdata;
                    r_words_rem <= r_words_rem - 22'd1;
                    if (m_axi_rresp != 2'b00)
                        dma_err <= 1'b1;
                    if (mode_r == MODE_COPY)
                        fifo_wr_ptr <= fifo_wr_ptr + {{FIFO_BITS{1'b0}}, 1'b1};
                end

                // FIFO 预约字数更新（COPY 模式）
                if (mode_r == MODE_COPY) begin
                    fifo_reserved <= fifo_reserved
                                     + (can_issue_ar ? {{(FIFO_BITS-6){1'b0}}, next_ar_w} : {(FIFO_BITS+1){1'b0}})
                                     - (copy_pop     ? {{FIFO_BITS{1'b0}}, 1'b1}           : {(FIFO_BITS+1){1'b0}});
                end

                // ---- 3. 写地址与写数据流水 (AW + W + B) ----
                if (aw_fire)
                    m_axi_awvalid <= 1'b0;

                if (b_fire && (m_axi_bresp != 2'b00))
                    dma_err <= 1'b1;

                aw_inflight <= aw_inflight
                               + (can_start_wr ? 3'd1 : 3'd0)
                               - (b_fire       ? 3'd1 : 3'd0);

                case (w_st)
                    W_IDLE: begin
                        if (can_start_wr) begin
                            m_axi_awaddr  <= wr_addr_cur;
                            m_axi_awlen   <= {1'b0, next_aw_w} - 8'd1;
                            m_axi_awvalid <= 1'b1;
                            wr_addr_cur   <= wr_addr_cur + {{(ADDR_WIDTH-9){1'b0}}, next_aw_w, 2'b00};
                            wr_words_rem  <= wr_words_rem - {{15{1'b0}}, next_aw_w};
                            w_cur_words   <= next_aw_w;

                            if (mode_r == MODE_FILL) begin
                                m_axi_wdata  <= fill_cur;
                                m_axi_wlast  <= (next_aw_w == 7'd1);
                                m_axi_wvalid <= 1'b1;
                                w_beats_left <= next_aw_w - 7'd1;
                                if (fill_inc_r)
                                    fill_cur <= fill_cur + 32'd1;
                                w_st         <= W_SEND;
                            end else begin
                                w_st         <= W_PRIME0;
                            end
                        end
                    end

                    W_PRIME0: begin
                        // 本拍 fifo_raddr = fifo_rd_ptr，下拍 fifo_rdata 产出字 0
                        w_st <= W_PRIME1;
                    end

                    W_PRIME1: begin
                        // 本拍 fifo_rdata 为字 0，fifo_raddr 预读字 1
                        m_axi_wdata  <= fifo_rdata;
                        m_axi_wlast  <= (w_cur_words == 7'd1);
                        m_axi_wvalid <= 1'b1;
                        w_beats_left <= w_cur_words - 7'd1;
                        fifo_rd_ptr  <= fifo_rd_ptr + {{FIFO_BITS{1'b0}}, 1'b1};
                        w_st         <= W_SEND;
                    end

                    W_SEND: begin
                        if (w_fire) begin
                            if (w_beats_left == 7'd0) begin
                                m_axi_wvalid <= 1'b0;
                                m_axi_wlast  <= 1'b0;
                                w_st         <= W_IDLE;
                            end else begin
                                w_beats_left <= w_beats_left - 7'd1;
                                m_axi_wlast  <= (w_beats_left == 7'd1);
                                if (mode_r == MODE_FILL) begin
                                    m_axi_wdata <= fill_cur;
                                    if (fill_inc_r)
                                        fill_cur <= fill_cur + 32'd1;
                                end else begin
                                    m_axi_wdata <= fifo_rdata;
                                    fifo_rd_ptr <= fifo_rd_ptr + {{FIFO_BITS{1'b0}}, 1'b1};
                                end
                            end
                        end
                    end
                endcase

                // ---- 4. 任务收口 ----
                if (rd_all_done && wr_all_done) begin
                    dma_busy <= 1'b0;
                    dma_done <= 1'b1;
                end
            end
        end
    end

endmodule

`default_nettype wire
