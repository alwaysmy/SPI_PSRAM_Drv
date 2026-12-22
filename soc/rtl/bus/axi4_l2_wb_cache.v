`timescale 1ns / 1ps
//=============================================================================================
// axi4_l2_wb_cache : 64 KB 统一写回式 L2 Cache（64 B 行，1-way 直接映射，BRAM 实现）
//
// 设计目标：
//   · 位于 rv_axi4_xbar S1 与 psram_axi4_to_native 之间（soc_clk 单时钟域）
//   · 彻底吸收 VexRiscv L1 Write-Through 的高频 4B 零散写：命中仅 2-3 拍返回 BVALID
//   · 脏行驱逐与缺失填充均以 64 B (16-beat × 32-bit INCR) 整行突发访问 PSRAM，
//     并将回写 B 响应与填充 AR 并发隐藏
//   · 统一缓存 IBus + DBus，天然保证自修改代码 / JTAG / UART 加载的指令数据一致性
//   · 提供硬件 Clean/Invalidate 刷盘接口（供 MMIO 触发全盘回写到物理 PSRAM）及命中率计数器
//=============================================================================================

`default_nettype none

module axi4_l2_wb_cache #(
    parameter integer ADDR_WIDTH      = 23,                  // 8 MiB PSRAM 字节地址宽度
    parameter integer ID_WIDTH        = 4,
    parameter integer SET_BITS        = 10,                  // 1024 行 × 64 B = 64 KB (16 RAMB36 + 1 RAMB18)
    parameter integer USER_ADDR_LIMIT = (1 << 23) - 1024     // 保留顶 1 KB，越界直接回 SLVERR
)(
    input  wire                   clk,
    input  wire                   rst_n,

    // ---- AXI4 从机口（接 rv_axi4_xbar S1）----
    input  wire [ID_WIDTH-1:0]    s_axi_awid,
    input  wire [ADDR_WIDTH-1:0]  s_axi_awaddr,
    input  wire [7:0]             s_axi_awlen,
    input  wire [2:0]             s_axi_awsize,
    input  wire [1:0]             s_axi_awburst,
    input  wire                   s_axi_awvalid,
    output wire                   s_axi_awready,

    input  wire [31:0]            s_axi_wdata,
    input  wire [3:0]             s_axi_wstrb,
    input  wire                   s_axi_wlast,
    input  wire                   s_axi_wvalid,
    output wire                   s_axi_wready,

    output reg  [ID_WIDTH-1:0]    s_axi_bid,
    output reg  [1:0]             s_axi_bresp,
    output reg                    s_axi_bvalid,
    input  wire                   s_axi_bready,

    input  wire [ID_WIDTH-1:0]    s_axi_arid,
    input  wire [ADDR_WIDTH-1:0]  s_axi_araddr,
    input  wire [7:0]             s_axi_arlen,
    input  wire [2:0]             s_axi_arsize,
    input  wire [1:0]             s_axi_arburst,
    input  wire                   s_axi_arvalid,
    output wire                   s_axi_arready,

    output reg  [ID_WIDTH-1:0]    s_axi_rid,
    output reg  [31:0]            s_axi_rdata,
    output reg  [1:0]             s_axi_rresp,
    output reg                    s_axi_rlast,
    output reg                    s_axi_rvalid,
    input  wire                   s_axi_rready,

    // ---- AXI4 主机口（接 psram_axi4_to_native）----
    output wire [ID_WIDTH-1:0]    m_axi_awid,
    output reg  [ADDR_WIDTH-1:0]  m_axi_awaddr,
    output wire [7:0]             m_axi_awlen,
    output wire [2:0]             m_axi_awsize,
    output wire [1:0]             m_axi_awburst,
    output reg                    m_axi_awvalid,
    input  wire                   m_axi_awready,

    output reg  [31:0]            m_axi_wdata,
    output wire [3:0]             m_axi_wstrb,
    output reg                    m_axi_wlast,
    output reg                    m_axi_wvalid,
    input  wire                   m_axi_wready,

    input  wire [ID_WIDTH-1:0]    m_axi_bid,
    input  wire [1:0]             m_axi_bresp,
    input  wire                   m_axi_bvalid,
    output wire                   m_axi_bready,

    output wire [ID_WIDTH-1:0]    m_axi_arid,
    output reg  [ADDR_WIDTH-1:0]  m_axi_araddr,
    output wire [7:0]             m_axi_arlen,
    output wire [2:0]             m_axi_arsize,
    output wire [1:0]             m_axi_arburst,
    output reg                    m_axi_arvalid,
    input  wire                   m_axi_arready,

    input  wire [ID_WIDTH-1:0]    m_axi_rid,
    input  wire [31:0]            m_axi_rdata,
    input  wire [1:0]             m_axi_rresp,
    input  wire                   m_axi_rlast,
    input  wire                   m_axi_rvalid,
    output wire                   m_axi_rready,

    // ---- 控制与性能统计（soc_clk 域）----
    input  wire                   flush_req,      // 1 拍脉冲触发全盘回写（若 flush_inv=1 同时失效）
    input  wire                   flush_inv,
    output wire                   flush_busy,
    input  wire                   stat_clr,
    output reg  [31:0]            stat_hits,
    output reg  [31:0]            stat_misses,
    output reg  [31:0]            stat_wb
);

    localparam integer NUM_SETS   = 1 << SET_BITS;           // 1024
    localparam integer LINE_WORDS = 16;                      // 64 B / 4 B
    localparam integer DATA_DEPTH = NUM_SETS * LINE_WORDS;   // 16384 words = 64 KB
    localparam integer DATA_AW    = SET_BITS + 4;            // 14
    localparam integer TAG_W      = ADDR_WIDTH - SET_BITS - 6; // 23 - 10 - 6 = 7
    localparam integer TAG_MEM_W  = TAG_W + 2;               // {valid, dirty, tag} = 9
    localparam [ADDR_WIDTH:0] USER_LIM_W = USER_ADDR_LIMIT[ADDR_WIDTH:0];

    // 主机口固定 64 B (16-beat × 4B INCR) 整行传输
    assign m_axi_awid    = {ID_WIDTH{1'b0}};
    assign m_axi_awlen   = 8'd15;
    assign m_axi_awsize  = 3'd2;
    assign m_axi_awburst = 2'b01;
    assign m_axi_wstrb   = 4'b1111;
    assign m_axi_bready  = 1'b1;

    assign m_axi_arid    = {ID_WIDTH{1'b0}};
    assign m_axi_arlen   = 8'd15;
    assign m_axi_arsize  = 3'd2;
    assign m_axi_arburst = 2'b01;

    //================== 1. Tag RAM (1024 x 9b -> 1 RAMB18) ==================
    (* ram_style = "block" *) reg [TAG_MEM_W-1:0] tag_ram [0:NUM_SETS-1];
    reg                  tag_we;
    reg [SET_BITS-1:0]   tag_waddr;
    reg [TAG_MEM_W-1:0]  tag_wdata;
    reg [SET_BITS-1:0]   tag_raddr;
    reg [TAG_MEM_W-1:0]  tag_rdata;

    always @(posedge clk) begin
        if (tag_we)
            tag_ram[tag_waddr] <= tag_wdata;
        tag_rdata <= tag_ram[tag_raddr];
    end

    wire             tag_r_valid = tag_rdata[TAG_MEM_W-1];
    wire             tag_r_dirty = tag_rdata[TAG_MEM_W-2];
    wire [TAG_W-1:0] tag_r_val   = tag_rdata[TAG_W-1:0];

    //================== 2. Data RAM (16384 x 32b 分字节写 -> 16 RAMB36) ==================
    (* ram_style = "block" *) reg [7:0] data_b0 [0:DATA_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_b1 [0:DATA_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_b2 [0:DATA_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_b3 [0:DATA_DEPTH-1];

    reg [3:0]            data_we;
    reg [DATA_AW-1:0]    data_waddr;
    reg [31:0]           data_wdata;
    reg [DATA_AW-1:0]    data_raddr;
    reg [31:0]           data_rdata;

    always @(posedge clk) begin
        if (data_we[0]) data_b0[data_waddr] <= data_wdata[7:0];
        if (data_we[1]) data_b1[data_waddr] <= data_wdata[15:8];
        if (data_we[2]) data_b2[data_waddr] <= data_wdata[23:16];
        if (data_we[3]) data_b3[data_waddr] <= data_wdata[31:24];
        data_rdata <= {data_b3[data_raddr], data_b2[data_raddr], data_b1[data_raddr], data_b0[data_raddr]};
    end

    //================== 3. 主状态机 ==================
    localparam [3:0]
        ST_INIT       = 4'd0,
        ST_IDLE       = 4'd1,
        ST_WR_WAIT_W  = 4'd2,
        ST_TAG_CHK    = 4'd3,
        ST_WB_PRIME   = 4'd4,
        ST_WB_SEND    = 4'd5,
        ST_FILL_AR    = 4'd6,
        ST_FILL_R     = 4'd7,
        ST_RD_PRIME   = 4'd8,
        ST_RD_SEND    = 4'd9,
        ST_ERR_W      = 4'd10,
        ST_ERR_R      = 4'd11,
        ST_FLUSH_RD   = 4'd12,
        ST_FLUSH_CHK  = 4'd13,
        ST_FLUSH_WAIT = 4'd14;

    reg [3:0]            st;
    reg                  rr_prio;         // 0=写优先, 1=读优先
    reg                  req_is_wr;
    reg [ID_WIDTH-1:0]   req_id;
    reg [ADDR_WIDTH-1:0] req_addr;        // 当前字地址（按 4B 对齐操作）
    reg [7:0]            req_rem;         // 剩余拍数 - 1
    reg [1:0]            req_burst;
    reg [31:0]           req_wdata;
    reg [3:0]            req_wstrb;
    reg                  req_wlast;

    reg [SET_BITS-1:0]   idx_cnt;         // INIT / FLUSH 扫描索引
    reg                  flush_pend;
    reg                  flush_inv_r;
    reg                  wb_for_flush;
    reg [3:0]            beat_cnt;        // 0..15（WB/FILL 行内字偏移）
    reg [2:0]            wb_b_pend;       // 在飞未回收的回写 B 响应数
    reg                  fill_err;

    wire [SET_BITS-1:0]  req_set  = req_addr[SET_BITS+5 : 6];
    wire [TAG_W-1:0]     req_tag  = req_addr[ADDR_WIDTH-1 : SET_BITS+6];
    wire [3:0]           req_word = req_addr[5:2];

    wire [ADDR_WIDTH-1:0] aw_end_approx = {s_axi_awaddr[ADDR_WIDTH-1:2], 2'b00} + {{(ADDR_WIDTH-10){1'b0}}, s_axi_awlen, 2'b00};
    wire [ADDR_WIDTH-1:0] ar_end_approx = {s_axi_araddr[ADDR_WIDTH-1:2], 2'b00} + {{(ADDR_WIDTH-10){1'b0}}, s_axi_arlen, 2'b00};
    wire aw_oob = ({1'b0, aw_end_approx} + {{ADDR_WIDTH{1'b0}}, 1'b1}) > USER_LIM_W;
    wire ar_oob = ({1'b0, ar_end_approx} + {{ADDR_WIDTH{1'b0}}, 1'b1}) > USER_LIM_W;

    // 仅在 IDLE 且上笔 B/R 均已清空、且无 flush 挂起时接收新请求
    wire idle_ready = (st == ST_IDLE) && !s_axi_bvalid && !s_axi_rvalid && !flush_pend && !flush_req;
    wire pick_wr    = s_axi_awvalid && (!s_axi_arvalid || !rr_prio);
    wire pick_rd    = s_axi_arvalid && (!s_axi_awvalid ||  rr_prio);
    wire wb_start   = (st == ST_WB_PRIME) && !m_axi_awvalid && (wb_b_pend < 3'd3);

    // 严格 AXI4 & 切断时序关键路径：READY 不组合依赖 AWVALID / AWADDR / aw_oob
    assign s_axi_awready = idle_ready && (!s_axi_arvalid || !rr_prio);
    assign s_axi_arready = idle_ready && (!s_axi_awvalid ||  rr_prio);
    assign s_axi_wready  = (st == ST_WR_WAIT_W) ||
                           (idle_ready && (!s_axi_arvalid || !rr_prio)) ||
                           (st == ST_ERR_W);

    assign m_axi_rready  = (st == ST_FILL_R);
    assign flush_busy    = (st == ST_INIT) || flush_pend ||
                           (st == ST_FLUSH_RD) || (st == ST_FLUSH_CHK) ||
                           (st == ST_FLUSH_WAIT) || wb_for_flush;

    // 组合生成 BRAM 读写地址与使能（零冗余周期）
    wire hit_now = tag_r_valid && (tag_r_val == req_tag);

    wire [3:0] rd_next_word = req_word + 4'd1;
    wire [3:0] wb_next_word = beat_cnt + 4'd1;

    always @(*) begin
        tag_we     = 1'b0;
        tag_waddr  = req_set;
        tag_wdata  = {TAG_MEM_W{1'b0}};
        tag_raddr  = req_set;

        data_we    = 4'b0000;
        data_waddr = {req_set, req_word};
        data_wdata = req_wdata;
        data_raddr = {req_set, req_word};

        case (st)
            ST_INIT: begin
                tag_we    = 1'b1;
                tag_waddr = idx_cnt;
                tag_wdata = {TAG_MEM_W{1'b0}};
            end
            ST_IDLE: begin
                if (flush_pend || flush_req) begin
                    tag_raddr = {SET_BITS{1'b0}};
                end else if (pick_wr) begin
                    tag_raddr = s_axi_awaddr[SET_BITS+5 : 6];
                end else if (pick_rd) begin
                    tag_raddr  = s_axi_araddr[SET_BITS+5 : 6];
                    data_raddr = {s_axi_araddr[SET_BITS+5 : 6], s_axi_araddr[5:2]};
                end
            end
            ST_WR_WAIT_W: begin
                tag_raddr = req_set;
            end
            ST_TAG_CHK: begin
                if (req_is_wr) begin
                    if (hit_now) begin
                        data_we    = req_wstrb;
                        data_waddr = {req_set, req_word};
                        data_wdata = req_wdata;
                        if (!tag_r_dirty) begin
                            tag_we    = 1'b1;
                            tag_waddr = req_set;
                            tag_wdata = {1'b1, 1'b1, req_tag};
                        end
                    end else if (tag_r_valid && tag_r_dirty) begin
                        // 立刻预读脏行字 0 供下拍 WB 发送
                        data_raddr = {req_set, 4'd0};
                    end
                end else begin
                    if (hit_now) begin
                        // 读命中：data_rdata 已含 word 0；预读下一字（若有）
                        data_raddr = {req_set, rd_next_word};
                    end else if (tag_r_valid && tag_r_dirty) begin
                        data_raddr = {req_set, 4'd0};
                    end
                end
            end
            ST_WB_PRIME: begin
                // 若本拍发射 word 0，预读 word 1；否则保持 word 0 防止被覆盖
                data_raddr = {wb_for_flush ? idx_cnt : req_set, wb_start ? 4'd1 : 4'd0};
            end
            ST_WB_SEND: begin
                // 保持当前字直到握手；握手时预读 beat_cnt+2（提前 1 拍喂 BRAM）
                if (m_axi_wvalid && m_axi_wready)
                    data_raddr = {wb_for_flush ? idx_cnt : req_set, beat_cnt + 4'd2};
                else
                    data_raddr = {wb_for_flush ? idx_cnt : req_set, wb_next_word};
            end
            ST_FILL_R: begin
                if (m_axi_rvalid && m_axi_rready) begin
                    data_we    = 4'b1111;
                    data_waddr = {req_set, beat_cnt};
                    if (req_is_wr && (beat_cnt == req_word)) begin
                        // 在填充对应字时直接合并待写入的字节，零额外周期！
                        data_wdata[7:0]   = req_wstrb[0] ? req_wdata[7:0]   : m_axi_rdata[7:0];
                        data_wdata[15:8]  = req_wstrb[1] ? req_wdata[15:8]  : m_axi_rdata[15:8];
                        data_wdata[23:16] = req_wstrb[2] ? req_wdata[23:16] : m_axi_rdata[23:16];
                        data_wdata[31:24] = req_wstrb[3] ? req_wdata[31:24] : m_axi_rdata[31:24];
                    end else begin
                        data_wdata = m_axi_rdata;
                    end
                    if (m_axi_rlast || (beat_cnt == 4'd15)) begin
                        tag_we    = 1'b1;
                        tag_waddr = req_set;
                        tag_wdata = {1'b1, req_is_wr, req_tag};
                    end
                end
            end
            ST_RD_PRIME: begin
                data_raddr = {req_set, req_word};
            end
            ST_RD_SEND: begin
                if (s_axi_rvalid && s_axi_rready && (req_word == 4'd0))
                    data_raddr = {req_set, 4'd0};
                else if (!s_axi_rvalid || s_axi_rready)
                    data_raddr = {req_set, rd_next_word};
                else
                    data_raddr = {req_set, req_word};
            end
            ST_FLUSH_RD: begin
                tag_raddr = idx_cnt;
            end
            ST_FLUSH_CHK: begin
                if (tag_r_valid && tag_r_dirty) begin
                    data_raddr = {idx_cnt, 4'd0};
                    tag_we     = 1'b1;
                    tag_waddr  = idx_cnt;
                    tag_wdata  = flush_inv_r ? {TAG_MEM_W{1'b0}} : {1'b1, 1'b0, tag_r_val};
                end else begin
                    if (flush_inv_r && tag_r_valid) begin
                        tag_we    = 1'b1;
                        tag_waddr = idx_cnt;
                        tag_wdata = {TAG_MEM_W{1'b0}};
                    end
                    tag_raddr = idx_cnt + {{(SET_BITS-1){1'b0}}, 1'b1};
                end
            end
            default: ;
        endcase
    end

    wire [ADDR_WIDTH-1:0] req_addr_next = req_addr + {{(ADDR_WIDTH-3){1'b0}}, 3'd4};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st            <= ST_INIT;
            rr_prio       <= 1'b0;
            req_is_wr     <= 1'b0;
            req_id        <= {ID_WIDTH{1'b0}};
            req_addr      <= {ADDR_WIDTH{1'b0}};
            req_rem       <= 8'd0;
            req_burst     <= 2'b01;
            req_wdata     <= 32'd0;
            req_wstrb     <= 4'd0;
            req_wlast     <= 1'b0;
            idx_cnt       <= {SET_BITS{1'b0}};
            flush_pend    <= 1'b0;
            flush_inv_r   <= 1'b0;
            wb_for_flush  <= 1'b0;
            beat_cnt      <= 4'd0;
            wb_b_pend     <= 3'd0;
            fill_err      <= 1'b0;
            s_axi_bid     <= {ID_WIDTH{1'b0}};
            s_axi_bresp   <= 2'b00;
            s_axi_bvalid  <= 1'b0;
            s_axi_rid     <= {ID_WIDTH{1'b0}};
            s_axi_rdata   <= 32'd0;
            s_axi_rresp   <= 2'b00;
            s_axi_rlast   <= 1'b0;
            s_axi_rvalid  <= 1'b0;
            m_axi_awaddr  <= {ADDR_WIDTH{1'b0}};
            m_axi_awvalid <= 1'b0;
            m_axi_wdata   <= 32'd0;
            m_axi_wlast   <= 1'b0;
            m_axi_wvalid  <= 1'b0;
            m_axi_araddr  <= {ADDR_WIDTH{1'b0}};
            m_axi_arvalid <= 1'b0;
            stat_hits     <= 32'd0;
            stat_misses   <= 32'd0;
            stat_wb       <= 32'd0;
        end else begin
            // 统计清零
            if (stat_clr) begin
                stat_hits   <= 32'd0;
                stat_misses <= 32'd0;
                stat_wb     <= 32'd0;
            end

            // 锁存外部刷盘请求
            if (flush_req) begin
                flush_pend  <= 1'b1;
                flush_inv_r <= flush_inv;
            end

            // 主机口 AW / AR / B 握手独立管理
            if (m_axi_awvalid && m_axi_awready)
                m_axi_awvalid <= 1'b0;
            if (m_axi_arvalid && m_axi_arready)
                m_axi_arvalid <= 1'b0;

            wb_b_pend <= wb_b_pend
                         + (wb_start ? 3'd1 : 3'd0)
                         - ((m_axi_bvalid && m_axi_bready) ? 3'd1 : 3'd0);

            // 从机口 B 握手释放
            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            case (st)
                ST_INIT: begin
                    if (idx_cnt == {SET_BITS{1'b1}}) begin
                        idx_cnt <= {SET_BITS{1'b0}};
                        st      <= ST_IDLE;
                    end else begin
                        idx_cnt <= idx_cnt + {{(SET_BITS-1){1'b0}}, 1'b1};
                    end
                end

                ST_IDLE: begin
                    if (s_axi_rvalid && s_axi_rready) begin
                        s_axi_rvalid <= 1'b0;
                        s_axi_rlast  <= 1'b0;
                    end
                    if (!s_axi_bvalid && !s_axi_rvalid) begin
                        if (flush_pend || flush_req) begin
                            flush_pend   <= 1'b0;
                            if (flush_req) flush_inv_r <= flush_inv;
                            idx_cnt      <= {SET_BITS{1'b0}};
                            wb_for_flush <= 1'b0;
                            st           <= ST_FLUSH_CHK;
                        end else if (pick_wr) begin
                            rr_prio   <= 1'b1;
                            req_is_wr <= 1'b1;
                            req_id    <= s_axi_awid;
                            req_addr  <= {s_axi_awaddr[ADDR_WIDTH-1:2], 2'b00};
                            req_rem   <= s_axi_awlen;
                            req_burst <= s_axi_awburst;
                            if (aw_oob) begin
                                if (s_axi_wvalid) begin
                                    if (s_axi_wlast || (s_axi_awlen == 8'd0)) begin
                                        s_axi_bid    <= s_axi_awid;
                                        s_axi_bresp  <= 2'b10; // SLVERR
                                        s_axi_bvalid <= 1'b1;
                                        st           <= ST_IDLE;
                                    end else begin
                                        req_rem <= s_axi_awlen - 8'd1;
                                        st      <= ST_ERR_W;
                                    end
                                end else begin
                                    st <= ST_ERR_W;
                                end
                            end else if (s_axi_wvalid) begin
                                // 同拍接走 AW + W，直接进 TAG_CHK（2 拍写命中！）
                                req_wdata <= s_axi_wdata;
                                req_wstrb <= s_axi_wstrb;
                                req_wlast <= s_axi_wlast;
                                st        <= ST_TAG_CHK;
                            end else begin
                                st        <= ST_WR_WAIT_W;
                            end
                        end else if (pick_rd) begin
                            rr_prio   <= 1'b0;
                            req_is_wr <= 1'b0;
                            req_id    <= s_axi_arid;
                            req_addr  <= {s_axi_araddr[ADDR_WIDTH-1:2], 2'b00};
                            req_rem   <= s_axi_arlen;
                            req_burst <= s_axi_arburst;
                            if (ar_oob) begin
                                st <= ST_ERR_R;
                            end else begin
                                st <= ST_TAG_CHK;
                            end
                        end
                    end
                end

                ST_WR_WAIT_W: begin
                    if (s_axi_wvalid) begin
                        req_wdata <= s_axi_wdata;
                        req_wstrb <= s_axi_wstrb;
                        req_wlast <= s_axi_wlast;
                        st        <= ST_TAG_CHK;
                    end
                end

                ST_TAG_CHK: begin
                    if (req_is_wr) begin
                        if (hit_now) begin
                            stat_hits <= stat_hits + 32'd1;
                            if (req_wlast || (req_rem == 8'd0)) begin
                                s_axi_bid    <= req_id;
                                s_axi_bresp  <= 2'b00;
                                s_axi_bvalid <= 1'b1;
                                st           <= ST_IDLE;
                            end else begin
                                req_addr <= req_addr_next;
                                req_rem  <= req_rem - 8'd1;
                                st       <= ST_WR_WAIT_W;
                            end
                        end else begin
                            stat_misses <= stat_misses + 32'd1;
                            if (tag_r_valid && tag_r_dirty) begin
                                wb_for_flush <= 1'b0;
                                m_axi_awaddr <= {tag_r_val, req_set, 6'd0};
                                beat_cnt     <= 4'd0;
                                stat_wb      <= stat_wb + 32'd1;
                                st           <= ST_WB_PRIME;
                            end else begin
                                m_axi_araddr  <= {req_tag, req_set, 6'd0};
                                m_axi_arvalid <= 1'b1;
                                beat_cnt      <= 4'd0;
                                fill_err      <= 1'b0;
                                st            <= ST_FILL_AR;
                            end
                        end
                    end else begin
                        if (hit_now) begin
                            stat_hits    <= stat_hits + 32'd1;
                            s_axi_rid    <= req_id;
                            s_axi_rdata  <= data_rdata;
                            s_axi_rresp  <= 2'b00;
                            s_axi_rvalid <= 1'b1;
                            s_axi_rlast  <= (req_rem == 8'd0);
                            if (req_rem == 8'd0) begin
                                st <= ST_IDLE;
                            end else begin
                                req_addr <= req_addr_next;
                                req_rem  <= req_rem - 8'd1;
                                st       <= ST_RD_SEND;
                            end
                        end else begin
                            stat_misses <= stat_misses + 32'd1;
                            if (tag_r_valid && tag_r_dirty) begin
                                wb_for_flush <= 1'b0;
                                m_axi_awaddr <= {tag_r_val, req_set, 6'd0};
                                beat_cnt     <= 4'd0;
                                stat_wb      <= stat_wb + 32'd1;
                                st           <= ST_WB_PRIME;
                            end else begin
                                m_axi_araddr  <= {req_tag, req_set, 6'd0};
                                m_axi_arvalid <= 1'b1;
                                beat_cnt      <= 4'd0;
                                fill_err      <= 1'b0;
                                st            <= ST_FILL_AR;
                            end
                        end
                    end
                end

                ST_WB_PRIME: begin
                    // 等在飞回写数 < 3 防止拥堵，启动主机口 AW + W 首拍
                    if (!m_axi_awvalid && (wb_b_pend < 3'd3)) begin
                        m_axi_awvalid <= 1'b1;
                        m_axi_wdata   <= data_rdata;
                        m_axi_wlast   <= 1'b0;
                        m_axi_wvalid  <= 1'b1;
                        beat_cnt      <= 4'd0;
                        st            <= ST_WB_SEND;
                    end
                end

                ST_WB_SEND: begin
                    if (m_axi_wvalid && m_axi_wready) begin
                        if (beat_cnt == 4'd15) begin
                            m_axi_wvalid <= 1'b0;
                            m_axi_wlast  <= 1'b0;
                            if (wb_for_flush) begin
                                wb_for_flush <= 1'b0;
                                if (idx_cnt == {SET_BITS{1'b1}}) begin
                                    st <= ST_FLUSH_WAIT;
                                end else begin
                                    idx_cnt <= idx_cnt + {{(SET_BITS-1){1'b0}}, 1'b1};
                                    st      <= ST_FLUSH_RD;
                                end
                            end else begin
                                // 写完 16 拍后立刻并发发起填充 AR（无需傻等 m_axi_bvalid！）
                                m_axi_araddr  <= {req_tag, req_set, 6'd0};
                                m_axi_arvalid <= 1'b1;
                                beat_cnt      <= 4'd0;
                                fill_err      <= 1'b0;
                                st            <= ST_FILL_AR;
                            end
                        end else begin
                            beat_cnt    <= beat_cnt + 4'd1;
                            m_axi_wdata <= data_rdata;
                            m_axi_wlast <= (beat_cnt == 4'd14);
                        end
                    end
                end

                ST_FILL_AR: begin
                    if (!m_axi_arvalid || m_axi_arready) begin
                        st <= ST_FILL_R;
                    end
                end

                ST_FILL_R: begin
                    if (m_axi_rvalid && m_axi_rready) begin
                        if (m_axi_rresp != 2'b00)
                            fill_err <= 1'b1;
                        if (m_axi_rlast || (beat_cnt == 4'd15)) begin
                            if (req_is_wr) begin
                                if (req_wlast || (req_rem == 8'd0)) begin
                                    s_axi_bid    <= req_id;
                                    s_axi_bresp  <= (fill_err || (m_axi_rresp != 2'b00)) ? 2'b10 : 2'b00;
                                    s_axi_bvalid <= 1'b1;
                                    st           <= ST_IDLE;
                                end else begin
                                    req_addr <= req_addr_next;
                                    req_rem  <= req_rem - 8'd1;
                                    st       <= ST_WR_WAIT_W;
                                end
                            end else begin
                                st <= ST_RD_PRIME;
                            end
                        end else begin
                            beat_cnt <= beat_cnt + 4'd1;
                        end
                    end
                end

                ST_RD_PRIME: begin
                    // data_raddr = {req_set, req_word}，下拍数据就绪
                    st <= ST_RD_SEND;
                    s_axi_rid    <= req_id;
                    s_axi_rresp  <= fill_err ? 2'b10 : 2'b00;
                    s_axi_rvalid <= 1'b0;
                end

                ST_RD_SEND: begin
                    if (!s_axi_rvalid) begin
                        s_axi_rdata  <= data_rdata;
                        s_axi_rvalid <= 1'b1;
                        s_axi_rlast  <= (req_rem == 8'd0);
                        if (req_rem == 8'd0) begin
                            st <= ST_IDLE;
                        end else begin
                            req_addr <= req_addr_next;
                            req_rem  <= req_rem - 8'd1;
                        end
                    end else if (s_axi_rready) begin
                        // 检查是否跨 64 B 行边界（req_word == 0 表示刚跨到新行）
                        if (req_word == 4'd0) begin
                            s_axi_rvalid <= 1'b0;
                            s_axi_rlast  <= 1'b0;
                            st           <= ST_TAG_CHK;
                        end else begin
                            s_axi_rdata  <= data_rdata;
                            s_axi_rvalid <= 1'b1;
                            s_axi_rlast  <= (req_rem == 8'd0);
                            if (req_rem == 8'd0) begin
                                st <= ST_IDLE;
                            end else begin
                                req_addr <= req_addr_next;
                                req_rem  <= req_rem - 8'd1;
                            end
                        end
                    end
                end

                ST_ERR_W: begin
                    if (s_axi_wvalid && (s_axi_wlast || (req_rem == 8'd0))) begin
                        s_axi_bid    <= req_id;
                        s_axi_bresp  <= 2'b10; // SLVERR
                        s_axi_bvalid <= 1'b1;
                        st           <= ST_IDLE;
                    end else if (s_axi_wvalid) begin
                        req_rem <= req_rem - 8'd1;
                    end
                end

                ST_ERR_R: begin
                    if (!s_axi_rvalid || s_axi_rready) begin
                        s_axi_rid    <= req_id;
                        s_axi_rdata  <= 32'd0;
                        s_axi_rresp  <= 2'b10; // SLVERR
                        s_axi_rvalid <= 1'b1;
                        s_axi_rlast  <= (req_rem == 8'd0);
                        if (req_rem == 8'd0)
                            st <= ST_IDLE;
                        else
                            req_rem <= req_rem - 8'd1;
                    end
                end

                ST_FLUSH_RD: begin
                    st <= ST_FLUSH_CHK;
                end

                ST_FLUSH_CHK: begin
                    if (tag_r_valid && tag_r_dirty) begin
                        wb_for_flush <= 1'b1;
                        m_axi_awaddr <= {tag_r_val, idx_cnt, 6'd0};
                        beat_cnt     <= 4'd0;
                        stat_wb      <= stat_wb + 32'd1;
                        st           <= ST_WB_PRIME;
                    end else if (idx_cnt == {SET_BITS{1'b1}}) begin
                        st <= ST_FLUSH_WAIT;
                    end else begin
                        idx_cnt <= idx_cnt + {{(SET_BITS-1){1'b0}}, 1'b1};
                    end
                end

                ST_FLUSH_WAIT: begin
                    // 等所有在飞回写 B 响应落盘到物理 PSRAM 再退出刷盘
                    if (!m_axi_awvalid && (wb_b_pend == 3'd0)) begin
                        st <= ST_IDLE;
                    end
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
