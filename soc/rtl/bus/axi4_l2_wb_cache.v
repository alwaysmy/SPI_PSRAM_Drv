`timescale 1ns / 1ps
//=============================================================================================
// axi4_l2_wb_cache : 64 KB 统一写回式 L2 Cache v3
//                    （2-Way 组相联 × 128 sets × 256 B 物理行 + 4×64 B 子块，零新增 BRAM）
//
// 架构特性（保持外部端口、参数与 MMIO 寄存器协议完全兼容）：
//   · 几何组织：SET_BITS=10（兼容 64 KB 总容量）-> 128 sets × 2 ways × 256 B（4 × 64 B 子块）
//     - Data RAM：2 × (8192 × 32b 分字节写) = 16 RAMB36（0 新增 BRAM，双路并行读 0 周期命中开销）
//     - Tag  RAM：128 × 33b（{lru, way1[15:0], way0[15:0]}，1 RAMB18，0 新增 BRAM）
//     - 2-Way 组相联彻底消除 64 KB 整数倍双流（如 Sobel src/dst 1 MiB、FFT 64 KB 蝶形）冲突抖动
//   · 自适应 64 B / 256 B 读填充 + Early-Restart（边收边吐）：
//     - 内置步进顺序流检测器（last_rd_64b + seq_streak）：
//       * 随机/冷缺失仅补读 64 B 子块（16-beat），避免 Radix/A*/FFT 随机阶段 4× 过度预取惩罚
//       * 顺序流缺失自动切换 256 B 整行填充（64-beat）+ Early-Restart 边收边吐
//   · 后台非阻塞 Next-256B 流式预取（pf_inflight）：
//     - 顺序读期间自动向 psram_axi4_to_native 预发下一 256 B 行 AR，后台排入干净/无效路
//     - 预取在飞期间不阻塞对其他 set 的 CPU 读/写命中，实现 CPU 计算与 PSRAM 传输完全重叠
//     - 若目标 set 双路均脏则自动跳过预取，零非预期脏驱逐
//   · 1 拍/字流式写 + 64 B 整行写免 RFO + 连续脏子块合并回写（64/128/192/256 B）
//   · 严格边界保护（USER_ADDR_LIMIT=0x7FFC00 SLVERR）与时序隔离
//=============================================================================================

`default_nettype none

module axi4_l2_wb_cache #(
    parameter integer ADDR_WIDTH      = 23,                  // 8 MiB PSRAM 字节地址宽度
    parameter integer ID_WIDTH        = 4,
    parameter integer SET_BITS        = 10,                  // 兼容参数：总容量 = 2^SET_BITS × 64 B (默认 64 KB)
    parameter integer USER_ADDR_LIMIT = (1 << 23) - 1024     // 保留顶 1 KB (0x7FFC00)，越界直接回 SLVERR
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

    // ---- AXI4 主机口（接 axi4_psram_arb -> psram_axi4_to_native）----
    output wire [ID_WIDTH-1:0]    m_axi_awid,
    output reg  [ADDR_WIDTH-1:0]  m_axi_awaddr,
    output reg  [7:0]             m_axi_awlen,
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
    output reg  [7:0]             m_axi_arlen,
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

    // 2-Way 组相联：128 sets × 2 ways × 256 B = 64 KB
    localparam integer PHYS_SET_BITS = SET_BITS - 3;                   // 7 (128 sets)
    localparam integer NUM_SETS      = 1 << PHYS_SET_BITS;             // 128
    localparam integer LINE_WORDS    = 64;                             // 256 B / 4 B
    localparam integer WAY_DEPTH     = NUM_SETS * LINE_WORDS;          // 8192 words / way (32 KB)
    localparam integer WAY_AW        = PHYS_SET_BITS + 6;              // 13
    localparam integer TAG_W         = ADDR_WIDTH - PHYS_SET_BITS - 8; // 23 - 7 - 8 = 8
    localparam integer WAY_META_W    = TAG_W + 8;                      // {sv[3:0], sd[3:0], tag[7:0]} = 16
    localparam integer TAG_MEM_W     = 2 * WAY_META_W + 1;             // {lru, m1[15:0], m0[15:0]} = 33
    localparam integer LINE_NUM_W    = ADDR_WIDTH - 8;                 // 15 (256 B line index)
    localparam [ADDR_WIDTH:0]   USER_LIM_W      = USER_ADDR_LIMIT[ADDR_WIDTH:0];
    localparam [LINE_NUM_W-1:0] USER_LINE_LIMIT = USER_ADDR_LIMIT[ADDR_WIDTH-1:8];

    assign m_axi_awid    = {ID_WIDTH{1'b0}};
    assign m_axi_awsize  = 3'd2;
    assign m_axi_awburst = 2'b01;
    assign m_axi_wstrb   = 4'b1111;
    assign m_axi_bready  = 1'b1;

    assign m_axi_arid    = {ID_WIDTH{1'b0}};
    assign m_axi_arsize  = 3'd2;
    assign m_axi_arburst = 2'b01;

    //================== 1. Tag RAM (128 x 33b -> 1 RAMB18) ==================
    (* ram_style = "block" *) reg [TAG_MEM_W-1:0] tag_ram [0:NUM_SETS-1];
    reg                      tag_we;
    reg [PHYS_SET_BITS-1:0]  tag_waddr;
    reg [TAG_MEM_W-1:0]      tag_wdata;
    reg [PHYS_SET_BITS-1:0]  tag_raddr;
    reg [TAG_MEM_W-1:0]      tag_rdata;

    always @(posedge clk) begin
        if (tag_we)
            tag_ram[tag_waddr] <= tag_wdata;
        tag_rdata <= tag_ram[tag_raddr];
    end

    wire                  tag_r_lru = tag_rdata[2*WAY_META_W];
    wire [WAY_META_W-1:0] tag_r_m1  = tag_rdata[WAY_META_W +: WAY_META_W];
    wire [WAY_META_W-1:0] tag_r_m0  = tag_rdata[0          +: WAY_META_W];

    wire [3:0]            sv0 = tag_r_m0[TAG_W+4 +: 4];
    wire [3:0]            sd0 = tag_r_m0[TAG_W   +: 4];
    wire [TAG_W-1:0]      tg0 = tag_r_m0[TAG_W-1 : 0];
    wire                  av0 = |sv0;
    wire                  ad0 = |sd0;

    wire [3:0]            sv1 = tag_r_m1[TAG_W+4 +: 4];
    wire [3:0]            sd1 = tag_r_m1[TAG_W   +: 4];
    wire [TAG_W-1:0]      tg1 = tag_r_m1[TAG_W-1 : 0];
    wire                  av1 = |sv1;
    wire                  ad1 = |sd1;

    function [TAG_MEM_W-1:0] f_pack_tag(
        input                  nlru,
        input                  w,
        input [WAY_META_W-1:0] new_m,
        input [WAY_META_W-1:0] oth_m
    );
        begin
            f_pack_tag = w ? {nlru, new_m, oth_m} : {nlru, oth_m, new_m};
        end
    endfunction

    //================== 2. Data RAM: 2 Ways x (8192 x 32b 分字节写) -> 16 RAMB36 ==================
    (* ram_style = "block" *) reg [7:0] data_w0_b0 [0:WAY_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_w0_b1 [0:WAY_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_w0_b2 [0:WAY_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_w0_b3 [0:WAY_DEPTH-1];

    (* ram_style = "block" *) reg [7:0] data_w1_b0 [0:WAY_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_w1_b1 [0:WAY_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_w1_b2 [0:WAY_DEPTH-1];
    (* ram_style = "block" *) reg [7:0] data_w1_b3 [0:WAY_DEPTH-1];

    reg [3:0]            data_w0_we;
    reg [3:0]            data_w1_we;
    reg [WAY_AW-1:0]     data_waddr;
    reg [31:0]           data_wdata;
    reg [WAY_AW-1:0]     data_raddr;
    reg [31:0]           data_w0_rdata;
    reg [31:0]           data_w1_rdata;

    always @(posedge clk) begin
        if (data_w0_we[0]) data_w0_b0[data_waddr] <= data_wdata[7:0];
        if (data_w0_we[1]) data_w0_b1[data_waddr] <= data_wdata[15:8];
        if (data_w0_we[2]) data_w0_b2[data_waddr] <= data_wdata[23:16];
        if (data_w0_we[3]) data_w0_b3[data_waddr] <= data_wdata[31:24];
        data_w0_rdata <= {data_w0_b3[data_raddr], data_w0_b2[data_raddr], data_w0_b1[data_raddr], data_w0_b0[data_raddr]};

        if (data_w1_we[0]) data_w1_b0[data_waddr] <= data_wdata[7:0];
        if (data_w1_we[1]) data_w1_b1[data_waddr] <= data_wdata[15:8];
        if (data_w1_we[2]) data_w1_b2[data_waddr] <= data_wdata[23:16];
        if (data_w1_we[3]) data_w1_b3[data_waddr] <= data_wdata[31:24];
        data_w1_rdata <= {data_w1_b3[data_raddr], data_w1_b2[data_raddr], data_w1_b1[data_raddr], data_w1_b0[data_raddr]};
    end

    //================== 3. 连续脏子块解码辅助函数 ==================
    function [7:0] f_wb_run(input [3:0] mask);
        begin
            case (mask)
                4'b0001: f_wb_run = {4'b0001, 2'd0, 2'd0};
                4'b0010: f_wb_run = {4'b0010, 2'd1, 2'd0};
                4'b0011: f_wb_run = {4'b0011, 2'd0, 2'd1};
                4'b0100: f_wb_run = {4'b0100, 2'd2, 2'd0};
                4'b0101: f_wb_run = {4'b0001, 2'd0, 2'd0};
                4'b0110: f_wb_run = {4'b0110, 2'd1, 2'd1};
                4'b0111: f_wb_run = {4'b0111, 2'd0, 2'd2};
                4'b1000: f_wb_run = {4'b1000, 2'd3, 2'd0};
                4'b1001: f_wb_run = {4'b0001, 2'd0, 2'd0};
                4'b1010: f_wb_run = {4'b0010, 2'd1, 2'd0};
                4'b1011: f_wb_run = {4'b0011, 2'd0, 2'd1};
                4'b1100: f_wb_run = {4'b1100, 2'd2, 2'd1};
                4'b1101: f_wb_run = {4'b0001, 2'd0, 2'd0};
                4'b1110: f_wb_run = {4'b1110, 2'd1, 2'd2};
                4'b1111: f_wb_run = {4'b1111, 2'd0, 2'd3};
                default: f_wb_run = {4'b0000, 2'd0, 2'd0};
            endcase
        end
    endfunction

    //================== 4. 主状态机与寄存器 ==================
    localparam [4:0]
        ST_INIT         = 5'd0,
        ST_IDLE         = 5'd1,
        ST_WR_WAIT_W    = 5'd2,
        ST_TAG_CHK      = 5'd3,
        ST_WR_STREAM    = 5'd4,
        ST_WR_ALLOC_W0  = 5'd5,
        ST_WB_PRE       = 5'd6,
        ST_WB_PRIME     = 5'd7,
        ST_WB_SEND      = 5'd8,
        ST_FILL_AR      = 5'd9,
        ST_FILL_R       = 5'd10,
        ST_RD_PRIME     = 5'd11,
        ST_RD_SEND      = 5'd12,
        ST_RD_NEXT_LINE = 5'd13,
        ST_ERR_W        = 5'd14,
        ST_ERR_R        = 5'd15,
        ST_FLUSH_RD     = 5'd16,
        ST_FLUSH_CHK    = 5'd17,
        ST_FLUSH_WAIT   = 5'd18,
        ST_PF_CHK       = 5'd19,
        ST_PF_DRAIN     = 5'd20,
        ST_TAG_RECHK    = 5'd21;

    reg [4:0]                st;
    reg                      rr_prio;
    reg                      req_is_wr;
    reg [ID_WIDTH-1:0]       req_id;
    reg [ADDR_WIDTH-1:0]     req_addr;
    reg [7:0]                req_rem;
    reg [1:0]                req_burst;
    reg [2:0]                req_size;
    reg                      req_is_64b_line;
    reg                      req_rd_fresh;     // 防止 ST_PF_DRAIN 重试重复更新顺序流检测器
    reg [31:0]               req_wdata;
    reg [3:0]                req_wstrb;
    reg                      req_wlast;

    reg                      active_way;       // 当前命中的或选中的 victim way
    reg [WAY_META_W-1:0]     active_other_meta;// 另一路的元数据备份（写 Tag 时保持另一路不变）
    reg [3:0]                cur_svalid;
    reg [3:0]                cur_sdirty;

    reg [PHYS_SET_BITS-1:0]  idx_cnt;          // INIT / FLUSH 组索引 (0..127)
    reg                      flush_way;        // FLUSH 当前扫描路 (0 / 1)
    reg                      flush_pend;
    reg                      flush_inv_r;
    reg                      wb_for_flush;
    reg                      wb_way;
    reg [TAG_W-1:0]          wb_tag;
    reg [3:0]                wb_dirty_mask;
    reg [3:0]                wb_cur_run_mask;
    reg [5:0]                wb_start_word;
    reg [5:0]                wb_end_word;
    reg [7:0]                wb_awlen_r;
    reg [5:0]                beat_cnt;
    reg [2:0]                wb_b_pend;

    reg                      fill_is_sub;      // 1=仅填 64 B 子块, 0=填整行 256 B
    reg [1:0]                fill_sub;
    reg [5:0]                fill_end_beat;
    reg [3:0]                fill_keep_svalid;
    reg [3:0]                fill_keep_sdirty;
    reg                      fill_err;
    reg                      er_active;
    reg                      er_need_more_rd;

    // 顺序流检测器 & 后台非阻塞 Next-256B 预取器
    reg [ADDR_WIDTH-7:0]     last_rd_64b;      // 上一次读请求的 64 B 行号 [22:6]
    reg [1:0]                seq_streak;       // 连续步进计数 (0..3)
    reg                      pf_pend;          // 有待检查并启动的 Next-256B 预取
    reg                      pf_inflight;      // 256 B 预取 AR 已发，正在后台排水
    reg [LINE_NUM_W-1:0]     pf_line;          // {pf_tag[7:0], pf_set[6:0]}
    reg [LINE_NUM_W-1:0]     pf_last_line;     // 避免对同一行重复触发预取
    reg                      pf_way;
    reg [WAY_META_W-1:0]     pf_other_meta;
    reg [5:0]                pf_beat;
    reg                      pf_err;
    reg [4:0]                pf_ret_st;

    wire [PHYS_SET_BITS-1:0] req_set       = req_addr[PHYS_SET_BITS+7 : 8];
    wire [TAG_W-1:0]         req_tag       = req_addr[ADDR_WIDTH-1 : PHYS_SET_BITS+8];
    wire [1:0]               req_sub       = req_addr[7:6];
    wire [5:0]               req_word      = req_addr[7:2];
    wire [3:0]               req_sub_oh    = 4'b0001 << req_sub;
    wire [LINE_NUM_W-1:0]    req_line      = req_addr[ADDR_WIDTH-1:8];
    wire [LINE_NUM_W-1:0]    req_next_line = req_line + {{(LINE_NUM_W-1){1'b0}}, 1'b1};

    wire [PHYS_SET_BITS-1:0] pf_set        = pf_line[PHYS_SET_BITS-1:0];
    wire [TAG_W-1:0]         pf_tag        = pf_line[LINE_NUM_W-1:PHYS_SET_BITS];

    wire [ADDR_WIDTH-1:0]    req_addr_next = req_addr + {{(ADDR_WIDTH-3){1'b0}}, 3'd4};
    wire [1:0]               next_sub      = req_addr_next[7:6];
    wire [3:0]               next_sub_oh   = 4'b0001 << next_sub;

    // 精确 24-bit 越界检查
    wire [ADDR_WIDTH:0] aw_end_bytes = {1'b0, s_axi_awaddr[ADDR_WIDTH-1:2], 2'b00}
                                     + {{(ADDR_WIDTH-9){1'b0}}, s_axi_awlen, 2'b00}
                                     + {{(ADDR_WIDTH-2){1'b0}}, 3'd4};
    wire [ADDR_WIDTH:0] ar_end_bytes = {1'b0, s_axi_araddr[ADDR_WIDTH-1:2], 2'b00}
                                     + {{(ADDR_WIDTH-9){1'b0}}, s_axi_arlen, 2'b00}
                                     + {{(ADDR_WIDTH-2){1'b0}}, 3'd4};
    wire aw_oob = (aw_end_bytes > USER_LIM_W);
    wire ar_oob = (ar_end_bytes > USER_LIM_W);

    // 2-Way 命中与 Victim 选择
    wire                  tm0            = av0 && (tg0 == req_tag);
    wire                  tm1            = av1 && (tg1 == req_tag);
    wire                  tag_match      = tm0 || tm1;
    wire                  hit_way        = tm1;
    wire [3:0]            hit_sv         = tm1 ? sv1 : sv0;
    wire [3:0]            hit_sd         = tm1 ? sd1 : sd0;
    wire                  sub_hit        = tag_match && hit_sv[req_sub];
    wire [WAY_META_W-1:0] other_meta_hit = hit_way ? tag_r_m0 : tag_r_m1;

    wire                  vic_way        = !av0 ? 1'b0 : (!av1 ? 1'b1 : tag_r_lru);
    wire                  vic_av         = vic_way ? av1 : av0;
    wire                  vic_ad         = vic_way ? ad1 : ad0;
    wire [3:0]            vic_sd         = vic_way ? sd1 : sd0;
    wire [TAG_W-1:0]      vic_tg         = vic_way ? tg1 : tg0;
    wire [WAY_META_W-1:0] other_meta_vic = vic_way ? tag_r_m0 : tag_r_m1;

    wire [31:0]           hit_rdata      = hit_way    ? data_w1_rdata : data_w0_rdata;
    wire [31:0]           active_rdata   = active_way ? data_w1_rdata : data_w0_rdata;
    wire [31:0]           wb_rdata       = wb_way     ? data_w1_rdata : data_w0_rdata;

    // 顺序流判定
    wire [ADDR_WIDTH-7:0] cur_rd_64b = req_addr[ADDR_WIDTH-1:6];
    wire                  rd_is_seq  = (cur_rd_64b == (last_rd_64b + {{(ADDR_WIDTH-7){1'b0}}, 1'b1})) ||
                                       (cur_rd_64b == (last_rd_64b + {{(ADDR_WIDTH-8){1'b0}}, 2'd2}));
    wire                  do_256b_fill = rd_is_seq || (seq_streak >= 2'd1);

    wire can_no_rfo = req_is_wr && req_is_64b_line && (req_wstrb == 4'hF) && (req_addr[5:0] == 6'd0);

    // 仅在 IDLE 且上笔 B/R 已清空、无 flush 挂起时接收新请求（不阻塞于 pf_inflight！）
    wire idle_ready = (st == ST_IDLE) && !s_axi_bvalid && !s_axi_rvalid && !flush_pend && !flush_req;
    wire pick_wr    = s_axi_awvalid && (!s_axi_arvalid || !rr_prio);
    wire pick_rd    = s_axi_arvalid && (!s_axi_awvalid ||  rr_prio);
    wire wb_start   = (st == ST_WB_PRIME) && !m_axi_awvalid && (wb_b_pend < 3'd3);

    // 严格 AXI4 & 切断时序关键路径：READY 不组合依赖 AWADDR / ARADDR / oob / wvalid
    assign s_axi_awready = idle_ready && (!s_axi_arvalid || !rr_prio);
    assign s_axi_arready = idle_ready && (!s_axi_awvalid ||  rr_prio);
    assign s_axi_wready  = (st == ST_WR_WAIT_W) ||
                           (st == ST_WR_STREAM) ||
                           (idle_ready && (!s_axi_arvalid || !rr_prio)) ||
                           (st == ST_ERR_W);

    // 后台预取排水与 CPU 写口/Tag 口无冲突仲裁
    wire pf_is_last = m_axi_rlast || (pf_beat == 6'd63);
    wire cpu_chk_set_conflict = pf_inflight && (req_set == pf_set);
    wire cpu_chk_wr_data = (st == ST_TAG_CHK) && req_is_wr && !cpu_chk_set_conflict &&
                           (sub_hit || (!pf_inflight && can_no_rfo && (tag_match || !vic_av || !vic_ad)));
    wire cpu_uses_data_w = cpu_chk_wr_data ||
                           (st == ST_WR_ALLOC_W0) ||
                           ((st == ST_WR_STREAM) && s_axi_wvalid) ||
                           (st == ST_FILL_R);
    wire cpu_uses_tag_w  = (st == ST_INIT) ||
                           (st == ST_TAG_CHK) ||
                           (st == ST_WR_ALLOC_W0) ||
                           ((st == ST_WR_STREAM) && s_axi_wvalid) ||
                           (st == ST_FILL_R) ||
                           (st == ST_FLUSH_CHK);
    wire cpu_reads_tag = ((st == ST_IDLE) && (pick_wr || pick_rd || flush_pend || flush_req || pf_pend)) ||
                         (st == ST_WR_WAIT_W) || (st == ST_RD_NEXT_LINE) ||
                         (st == ST_TAG_RECHK) || (st == ST_FLUSH_RD);
    wire pf_rready = pf_inflight && !cpu_uses_data_w &&
                     (!pf_is_last || (!cpu_uses_tag_w && !cpu_reads_tag));
    wire pf_take_r = pf_inflight && m_axi_rvalid && pf_rready;

    wire er_match_beat = !req_is_wr && er_active && (beat_cnt == req_word);
    assign m_axi_rready = (st == ST_FILL_R) ? (!er_match_beat || !s_axi_rvalid || s_axi_rready)
                                            : pf_rready;

    assign flush_busy = (st == ST_INIT) || flush_pend ||
                        (st == ST_FLUSH_RD) || (st == ST_FLUSH_CHK) ||
                        (st == ST_FLUSH_WAIT) || wb_for_flush ||
                        ((st == ST_PF_DRAIN) && (pf_ret_st == ST_FLUSH_RD));

    // 回写段解码
    wire [7:0] wb_dec          = f_wb_run(wb_dirty_mask);
    wire [3:0] wb_dec_run_mask = wb_dec[7:4];
    wire [1:0] wb_dec_start    = wb_dec[3:2];
    wire [1:0] wb_dec_lencode  = wb_dec[1:0];
    wire [7:0] wb_dec_awlen    = {2'b00, wb_dec_lencode, 4'hF};
    wire [5:0] wb_dec_s_word   = {wb_dec_start, 4'd0};
    wire [5:0] wb_dec_e_word   = {wb_dec_start + wb_dec_lencode, 4'hF};
    wire [PHYS_SET_BITS-1:0] wb_set = wb_for_flush ? idx_cnt : req_set;

    wire [5:0] rd_next_word = req_word + 6'd1;
    wire [5:0] wb_next_word = beat_cnt + 6'd1;

    // 预取受害路选择（仅选无效或干净路，绝不驱逐脏路）
    wire pf_hit0  = av0 && (tg0 == pf_tag);
    wire pf_hit1  = av1 && (tg1 == pf_tag);
    wire pf_c0    = !av0 || !ad0;
    wire pf_c1    = !av1 || !ad1;
    wire pf_can_launch = !(pf_hit0 || pf_hit1) && (pf_c0 || pf_c1);
    wire pf_pick_way   = !av0 ? 1'b0 :
                         (!av1 ? 1'b1 :
                         ((pf_c0 && pf_c1) ? tag_r_lru : (pf_c1 ? 1'b1 : 1'b0)));

    //================== 5. BRAM 读写控制组合逻辑 ==================
    always @(*) begin
        tag_we     = 1'b0;
        tag_waddr  = req_set;
        tag_wdata  = {TAG_MEM_W{1'b0}};
        tag_raddr  = req_set;

        data_w0_we = 4'b0000;
        data_w1_we = 4'b0000;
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
                    tag_raddr = {PHYS_SET_BITS{1'b0}};
                end else if (pick_wr) begin
                    tag_raddr = s_axi_awaddr[PHYS_SET_BITS+7 : 8];
                end else if (pick_rd) begin
                    tag_raddr  = s_axi_araddr[PHYS_SET_BITS+7 : 8];
                    data_raddr = {s_axi_araddr[PHYS_SET_BITS+7 : 8], s_axi_araddr[7:2]};
                end else if (pf_pend && !pf_inflight && !m_axi_arvalid) begin
                    tag_raddr  = pf_set;
                end
            end
            ST_WR_WAIT_W: begin
                tag_raddr = req_set;
            end
            ST_TAG_RECHK: begin
                tag_raddr  = req_set;
                data_raddr = {req_set, req_word};
            end
            ST_TAG_CHK: begin
                if (!cpu_chk_set_conflict) begin
                    if (req_is_wr) begin
                        if (sub_hit) begin
                            if (hit_way) data_w1_we = req_wstrb;
                            else         data_w0_we = req_wstrb;
                            data_waddr = {req_set, req_word};
                            data_wdata = req_wdata;
                            if (!hit_sd[req_sub] || (tag_r_lru == hit_way)) begin
                                tag_we    = 1'b1;
                                tag_waddr = req_set;
                                tag_wdata = f_pack_tag(~hit_way, hit_way,
                                                       {hit_sv, (hit_sd | req_sub_oh), req_tag},
                                                       other_meta_hit);
                            end
                        end else if (!pf_inflight && can_no_rfo && (tag_match || !vic_av || !vic_ad)) begin
                            if (tag_match) begin
                                if (hit_way) data_w1_we = 4'b1111;
                                else         data_w0_we = 4'b1111;
                                tag_we    = 1'b1;
                                tag_waddr = req_set;
                                tag_wdata = f_pack_tag(~hit_way, hit_way,
                                                       {(hit_sv | req_sub_oh), (hit_sd | req_sub_oh), req_tag},
                                                       other_meta_hit);
                            end else begin
                                if (vic_way) data_w1_we = 4'b1111;
                                else         data_w0_we = 4'b1111;
                                tag_we    = 1'b1;
                                tag_waddr = req_set;
                                tag_wdata = f_pack_tag(~vic_way, vic_way,
                                                       {req_sub_oh, req_sub_oh, req_tag},
                                                       other_meta_vic);
                            end
                            data_waddr = {req_set, req_word};
                            data_wdata = req_wdata;
                        end
                    end else begin
                        if (sub_hit) begin
                            data_raddr = {req_set, rd_next_word};
                            if (tag_r_lru == hit_way) begin
                                tag_we    = 1'b1;
                                tag_waddr = req_set;
                                tag_wdata = f_pack_tag(~hit_way, hit_way,
                                                       {hit_sv, hit_sd, req_tag},
                                                       other_meta_hit);
                            end
                        end
                    end
                end
            end
            ST_WR_ALLOC_W0: begin
                if (active_way) data_w1_we = 4'b1111;
                else            data_w0_we = 4'b1111;
                data_waddr = {req_set, req_word};
                data_wdata = req_wdata;
                tag_we     = 1'b1;
                tag_waddr  = req_set;
                tag_wdata  = f_pack_tag(~active_way, active_way,
                                        {req_sub_oh, req_sub_oh, req_tag},
                                        active_other_meta);
            end
            ST_WR_STREAM: begin
                if (s_axi_wvalid) begin
                    if (active_way) data_w1_we = s_axi_wstrb;
                    else            data_w0_we = s_axi_wstrb;
                    data_waddr = {req_set, req_word};
                    data_wdata = s_axi_wdata;
                    if (!cur_sdirty[req_sub]) begin
                        tag_we    = 1'b1;
                        tag_waddr = req_set;
                        tag_wdata = f_pack_tag(~active_way, active_way,
                                               {cur_svalid, (cur_sdirty | req_sub_oh), req_tag},
                                               active_other_meta);
                    end
                end
            end
            ST_WB_PRE: begin
                data_raddr = {wb_set, wb_dec_s_word};
            end
            ST_WB_PRIME: begin
                data_raddr = {wb_set, wb_start ? (wb_start_word + 6'd1) : wb_start_word};
            end
            ST_WB_SEND: begin
                if (m_axi_wvalid && m_axi_wready)
                    data_raddr = {wb_set, beat_cnt + 6'd2};
                else
                    data_raddr = {wb_set, wb_next_word};
            end
            ST_FILL_R: begin
                if (m_axi_rvalid && m_axi_rready) begin
                    if (active_way) data_w1_we = 4'b1111;
                    else            data_w0_we = 4'b1111;
                    data_waddr = {req_set, beat_cnt};
                    if (req_is_wr && (beat_cnt == req_word)) begin
                        data_wdata[7:0]   = req_wstrb[0] ? req_wdata[7:0]   : m_axi_rdata[7:0];
                        data_wdata[15:8]  = req_wstrb[1] ? req_wdata[15:8]  : m_axi_rdata[15:8];
                        data_wdata[23:16] = req_wstrb[2] ? req_wdata[23:16] : m_axi_rdata[23:16];
                        data_wdata[31:24] = req_wstrb[3] ? req_wdata[31:24] : m_axi_rdata[31:24];
                    end else begin
                        data_wdata = m_axi_rdata;
                    end
                    if (m_axi_rlast || (beat_cnt == fill_end_beat)) begin
                        tag_we    = 1'b1;
                        tag_waddr = req_set;
                        if (fill_is_sub) begin
                            tag_wdata = f_pack_tag(~active_way, active_way,
                                                   {(fill_keep_svalid | (4'b0001 << fill_sub)),
                                                    (req_is_wr ? (fill_keep_sdirty | (4'b0001 << fill_sub)) : fill_keep_sdirty),
                                                    req_tag},
                                                   active_other_meta);
                        end else begin
                            tag_wdata = f_pack_tag(~active_way, active_way,
                                                   {4'b1111,
                                                    (req_is_wr ? req_sub_oh : 4'b0000),
                                                    req_tag},
                                                   active_other_meta);
                        end
                    end
                end
            end
            ST_RD_PRIME: begin
                data_raddr = {req_set, req_word};
            end
            ST_RD_SEND: begin
                if (!s_axi_rvalid || s_axi_rready)
                    data_raddr = {req_set, rd_next_word};
                else
                    data_raddr = {req_set, req_word};
            end
            ST_RD_NEXT_LINE: begin
                tag_raddr  = req_set;
                data_raddr = {req_set, req_word};
            end
            ST_FLUSH_RD: begin
                tag_raddr = idx_cnt;
            end
            ST_FLUSH_CHK: begin
                if (!flush_way) begin
                    if (av0 && ad0) begin
                        tag_we    = 1'b1;
                        tag_waddr = idx_cnt;
                        tag_wdata = f_pack_tag(tag_r_lru, 1'b0,
                                               flush_inv_r ? {WAY_META_W{1'b0}} : {sv0, 4'b0000, tg0},
                                               tag_r_m1);
                    end else if (flush_inv_r && av0) begin
                        tag_we    = 1'b1;
                        tag_waddr = idx_cnt;
                        tag_wdata = f_pack_tag(tag_r_lru, 1'b0, {WAY_META_W{1'b0}}, tag_r_m1);
                    end
                    tag_raddr = idx_cnt;
                end else begin
                    if (av1 && ad1) begin
                        tag_we    = 1'b1;
                        tag_waddr = idx_cnt;
                        tag_wdata = f_pack_tag(tag_r_lru, 1'b1,
                                               flush_inv_r ? {WAY_META_W{1'b0}} : {sv1, 4'b0000, tg1},
                                               tag_r_m0);
                    end else begin
                        if (flush_inv_r && av1) begin
                            tag_we    = 1'b1;
                            tag_waddr = idx_cnt;
                            tag_wdata = f_pack_tag(tag_r_lru, 1'b1, {WAY_META_W{1'b0}}, tag_r_m0);
                        end
                        tag_raddr = idx_cnt + {{(PHYS_SET_BITS-1){1'b0}}, 1'b1};
                    end
                end
            end
            default: ;
        endcase

        // 后台预取排水（仅在 CPU 未占用 Data 写口 / Tag 写口时生效，完全无冲突）
        if (pf_take_r) begin
            if (pf_way) data_w1_we = 4'b1111;
            else        data_w0_we = 4'b1111;
            data_waddr = {pf_set, pf_beat};
            data_wdata = m_axi_rdata;
            if (pf_is_last) begin
                tag_we    = 1'b1;
                tag_waddr = pf_set;
                tag_wdata = f_pack_tag(~pf_way, pf_way,
                                       {(pf_err || (m_axi_rresp != 2'b00)) ? 4'b0000 : 4'b1111,
                                        4'b0000, pf_tag},
                                       pf_other_meta);
            end
        end
    end

    //================== 6. 主时序逻辑 ==================
    wire [3:0] wb_rem_after_cur = wb_dirty_mask & ~wb_cur_run_mask;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st                <= ST_INIT;
            rr_prio           <= 1'b0;
            req_is_wr         <= 1'b0;
            req_id            <= {ID_WIDTH{1'b0}};
            req_addr          <= {ADDR_WIDTH{1'b0}};
            req_rem           <= 8'd0;
            req_burst         <= 2'b01;
            req_size          <= 3'd2;
            req_is_64b_line   <= 1'b0;
            req_rd_fresh      <= 1'b0;
            req_wdata         <= 32'd0;
            req_wstrb         <= 4'd0;
            req_wlast         <= 1'b0;
            active_way        <= 1'b0;
            active_other_meta <= {WAY_META_W{1'b0}};
            cur_svalid        <= 4'd0;
            cur_sdirty        <= 4'd0;
            idx_cnt           <= {PHYS_SET_BITS{1'b0}};
            flush_way         <= 1'b0;
            flush_pend        <= 1'b0;
            flush_inv_r       <= 1'b0;
            wb_for_flush      <= 1'b0;
            wb_way            <= 1'b0;
            wb_tag            <= {TAG_W{1'b0}};
            wb_dirty_mask     <= 4'd0;
            wb_cur_run_mask   <= 4'd0;
            wb_start_word     <= 6'd0;
            wb_end_word       <= 6'd0;
            wb_awlen_r        <= 8'd15;
            beat_cnt          <= 6'd0;
            wb_b_pend         <= 3'd0;
            fill_is_sub       <= 1'b0;
            fill_sub          <= 2'd0;
            fill_end_beat     <= 6'd63;
            fill_keep_svalid  <= 4'd0;
            fill_keep_sdirty  <= 4'd0;
            fill_err          <= 1'b0;
            er_active         <= 1'b0;
            er_need_more_rd   <= 1'b0;
            last_rd_64b       <= {1'b1, {(ADDR_WIDTH-7){1'b0}}};
            seq_streak        <= 2'd0;
            pf_pend           <= 1'b0;
            pf_inflight       <= 1'b0;
            pf_line           <= {LINE_NUM_W{1'b0}};
            pf_last_line      <= {LINE_NUM_W{1'b1}};
            pf_way            <= 1'b0;
            pf_other_meta     <= {WAY_META_W{1'b0}};
            pf_beat           <= 6'd0;
            pf_err            <= 1'b0;
            pf_ret_st         <= ST_TAG_RECHK;
            s_axi_bid         <= {ID_WIDTH{1'b0}};
            s_axi_bresp       <= 2'b00;
            s_axi_bvalid      <= 1'b0;
            s_axi_rid         <= {ID_WIDTH{1'b0}};
            s_axi_rdata       <= 32'd0;
            s_axi_rresp       <= 2'b00;
            s_axi_rlast       <= 1'b0;
            s_axi_rvalid      <= 1'b0;
            m_axi_awaddr      <= {ADDR_WIDTH{1'b0}};
            m_axi_awlen       <= 8'd15;
            m_axi_awvalid     <= 1'b0;
            m_axi_wdata       <= 32'd0;
            m_axi_wlast       <= 1'b0;
            m_axi_wvalid      <= 1'b0;
            m_axi_araddr      <= {ADDR_WIDTH{1'b0}};
            m_axi_arlen       <= 8'd63;
            m_axi_arvalid     <= 1'b0;
            stat_hits         <= 32'd0;
            stat_misses       <= 32'd0;
            stat_wb           <= 32'd0;
        end else begin
            if (stat_clr) begin
                stat_hits   <= 32'd0;
                stat_misses <= 32'd0;
                stat_wb     <= 32'd0;
            end

            if (flush_req) begin
                flush_pend  <= 1'b1;
                flush_inv_r <= flush_inv;
            end

            if (m_axi_awvalid && m_axi_awready)
                m_axi_awvalid <= 1'b0;
            if (m_axi_arvalid && m_axi_arready)
                m_axi_arvalid <= 1'b0;

            wb_b_pend <= wb_b_pend
                         + (wb_start ? 3'd1 : 3'd0)
                         - ((m_axi_bvalid && m_axi_bready) ? 3'd1 : 3'd0);

            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            if ((st != ST_RD_SEND) && (st != ST_ERR_R) && s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
                s_axi_rlast  <= 1'b0;
            end

            // 后台预取节拍推进
            if (pf_take_r) begin
                if (m_axi_rresp != 2'b00)
                    pf_err <= 1'b1;
                if (pf_is_last) begin
                    pf_inflight <= 1'b0;
                    pf_beat     <= 6'd0;
                end else begin
                    pf_beat     <= pf_beat + 6'd1;
                end
            end

            case (st)
                ST_INIT: begin
                    if (idx_cnt == {PHYS_SET_BITS{1'b1}}) begin
                        idx_cnt <= {PHYS_SET_BITS{1'b0}};
                        st      <= ST_IDLE;
                    end else begin
                        idx_cnt <= idx_cnt + {{(PHYS_SET_BITS-1){1'b0}}, 1'b1};
                    end
                end

                ST_IDLE: begin
                    if (!s_axi_bvalid && !s_axi_rvalid) begin
                        if (flush_pend || flush_req) begin
                            flush_pend   <= 1'b0;
                            pf_pend      <= 1'b0;
                            pf_last_line <= {LINE_NUM_W{1'b1}};
                            seq_streak   <= 2'd0;
                            last_rd_64b  <= {1'b1, {(ADDR_WIDTH-7){1'b0}}};
                            if (flush_req) flush_inv_r <= flush_inv;
                            idx_cnt      <= {PHYS_SET_BITS{1'b0}};
                            flush_way    <= 1'b0;
                            wb_for_flush <= 1'b0;
                            if (pf_inflight || m_axi_arvalid) begin
                                pf_ret_st <= ST_FLUSH_RD;
                                st        <= ST_PF_DRAIN;
                            end else begin
                                st <= ST_FLUSH_CHK;
                            end
                        end else if (pick_wr) begin
                            rr_prio         <= 1'b1;
                            req_is_wr       <= 1'b1;
                            req_rd_fresh    <= 1'b0;
                            req_id          <= s_axi_awid;
                            req_addr        <= {s_axi_awaddr[ADDR_WIDTH-1:2], 2'b00};
                            req_rem         <= s_axi_awlen;
                            req_burst       <= s_axi_awburst;
                            req_size        <= s_axi_awsize;
                            req_is_64b_line <= (s_axi_awlen == 8'd15) && (s_axi_awsize == 3'd2) &&
                                               (s_axi_awburst == 2'b01) && (s_axi_awaddr[5:0] == 6'd0);
                            if (aw_oob) begin
                                if (s_axi_wvalid) begin
                                    if (s_axi_wlast || (s_axi_awlen == 8'd0)) begin
                                        s_axi_bid    <= s_axi_awid;
                                        s_axi_bresp  <= 2'b10;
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
                                req_wdata <= s_axi_wdata;
                                req_wstrb <= s_axi_wstrb;
                                req_wlast <= s_axi_wlast;
                                st        <= ST_TAG_CHK;
                            end else begin
                                st        <= ST_WR_WAIT_W;
                            end
                        end else if (pick_rd) begin
                            rr_prio         <= 1'b0;
                            req_is_wr       <= 1'b0;
                            req_rd_fresh    <= 1'b1;
                            req_id          <= s_axi_arid;
                            req_addr        <= {s_axi_araddr[ADDR_WIDTH-1:2], 2'b00};
                            req_rem         <= s_axi_arlen;
                            req_burst       <= s_axi_arburst;
                            req_size        <= s_axi_arsize;
                            req_is_64b_line <= 1'b0;
                            if (ar_oob) begin
                                st <= ST_ERR_R;
                            end else begin
                                st <= ST_TAG_CHK;
                            end
                        end else if (pf_pend && !pf_inflight && !m_axi_arvalid) begin
                            pf_pend <= 1'b0;
                            st      <= ST_PF_CHK;
                        end
                    end
                end

                ST_PF_CHK: begin
                    if (pf_can_launch) begin
                        pf_way        <= pf_pick_way;
                        pf_other_meta <= pf_pick_way ? tag_r_m0 : tag_r_m1;
                        pf_inflight   <= 1'b1;
                        pf_beat       <= 6'd0;
                        pf_err        <= 1'b0;
                        m_axi_araddr  <= {pf_line, 8'd0};
                        m_axi_arlen   <= 8'd63;
                        m_axi_arvalid <= 1'b1;
                    end
                    st <= ST_IDLE;
                end

                ST_PF_DRAIN: begin
                    if (!pf_inflight && !m_axi_arvalid) begin
                        st <= pf_ret_st;
                    end
                end

                ST_TAG_RECHK: begin
                    st <= ST_TAG_CHK;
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
                    // 更新顺序流检测器（每次新读请求仅更新一次）
                    if (!req_is_wr && req_rd_fresh) begin
                        req_rd_fresh <= 1'b0;
                        last_rd_64b  <= cur_rd_64b;
                        if (rd_is_seq)
                            seq_streak <= (seq_streak == 2'd3) ? 2'd3 : (seq_streak + 2'd1);
                        else if (cur_rd_64b != last_rd_64b)
                            seq_streak <= 2'd0;
                    end

                    // 若后台预取命中同 set，或本请求需要访问 PSRAM（缺失），先排空后台预取再重查 Tag
                    if (cpu_chk_set_conflict || (pf_inflight && !sub_hit)) begin
                        pf_ret_st <= ST_TAG_RECHK;
                        st        <= ST_PF_DRAIN;
                    end else if (req_is_wr) begin
                        if (sub_hit) begin
                            stat_hits         <= stat_hits + 32'd1;
                            active_way        <= hit_way;
                            active_other_meta <= other_meta_hit;
                            cur_svalid        <= hit_sv;
                            cur_sdirty        <= hit_sd | req_sub_oh;
                            if (req_wlast || (req_rem == 8'd0)) begin
                                s_axi_bid    <= req_id;
                                s_axi_bresp  <= 2'b00;
                                s_axi_bvalid <= 1'b1;
                                st           <= ST_IDLE;
                            end else begin
                                req_addr <= req_addr_next;
                                req_rem  <= req_rem - 8'd1;
                                if ((req_word != 6'd63) && hit_sv[next_sub])
                                    st <= ST_WR_STREAM;
                                else
                                    st <= ST_WR_WAIT_W;
                            end
                        end else if (tag_match) begin
                            stat_misses       <= stat_misses + 32'd1;
                            active_way        <= hit_way;
                            active_other_meta <= other_meta_hit;
                            if (can_no_rfo) begin
                                cur_svalid <= hit_sv | req_sub_oh;
                                cur_sdirty <= hit_sd | req_sub_oh;
                                req_addr   <= req_addr_next;
                                req_rem    <= req_rem - 8'd1;
                                st         <= ST_WR_STREAM;
                            end else begin
                                fill_is_sub      <= 1'b1;
                                fill_sub         <= req_sub;
                                fill_end_beat    <= {req_sub, 4'd15};
                                fill_keep_svalid <= hit_sv;
                                fill_keep_sdirty <= hit_sd;
                                beat_cnt         <= {req_sub, 4'd0};
                                m_axi_araddr     <= {req_tag, req_set, req_sub, 6'd0};
                                m_axi_arlen      <= 8'd15;
                                m_axi_arvalid    <= 1'b1;
                                fill_err         <= 1'b0;
                                er_active        <= 1'b0;
                                er_need_more_rd  <= 1'b0;
                                st               <= ST_FILL_AR;
                            end
                        end else begin
                            stat_misses       <= stat_misses + 32'd1;
                            active_way        <= vic_way;
                            active_other_meta <= other_meta_vic;
                            if (vic_av && vic_ad) begin
                                wb_for_flush  <= 1'b0;
                                wb_way        <= vic_way;
                                wb_tag        <= vic_tg;
                                wb_dirty_mask <= vic_sd;
                                st            <= ST_WB_PRE;
                            end else if (can_no_rfo) begin
                                cur_svalid <= req_sub_oh;
                                cur_sdirty <= req_sub_oh;
                                req_addr   <= req_addr_next;
                                req_rem    <= req_rem - 8'd1;
                                st         <= ST_WR_STREAM;
                            end else begin
                                // 窄/非整行写缺失：仅补读目标 64 B 子块，不放大写 RFO
                                fill_is_sub      <= 1'b1;
                                fill_sub         <= req_sub;
                                fill_end_beat    <= {req_sub, 4'd15};
                                fill_keep_svalid <= 4'b0000;
                                fill_keep_sdirty <= 4'b0000;
                                beat_cnt         <= {req_sub, 4'd0};
                                m_axi_araddr     <= {req_tag, req_set, req_sub, 6'd0};
                                m_axi_arlen      <= 8'd15;
                                m_axi_arvalid    <= 1'b1;
                                fill_err         <= 1'b0;
                                er_active        <= 1'b0;
                                er_need_more_rd  <= 1'b0;
                                st               <= ST_FILL_AR;
                            end
                        end
                    end else begin
                        // 读请求
                        if (sub_hit) begin
                            stat_hits         <= stat_hits + 32'd1;
                            active_way        <= hit_way;
                            active_other_meta <= other_meta_hit;
                            cur_svalid        <= hit_sv;
                            cur_sdirty        <= hit_sd;
                            s_axi_rid         <= req_id;
                            s_axi_rdata       <= hit_rdata;
                            s_axi_rresp       <= 2'b00;
                            s_axi_rvalid      <= 1'b1;
                            s_axi_rlast       <= (req_rem == 8'd0);

                            // 顺序流读命中且尚未预取下一 256 B 行 -> 挂起后台预取
                            if (do_256b_fill && !pf_inflight && !pf_pend &&
                                (req_next_line < USER_LINE_LIMIT) && (req_next_line != pf_last_line)) begin
                                pf_pend      <= 1'b1;
                                pf_line      <= req_next_line;
                                pf_last_line <= req_next_line;
                            end

                            if (req_rem == 8'd0) begin
                                st <= ST_IDLE;
                            end else begin
                                req_addr <= req_addr_next;
                                req_rem  <= req_rem - 8'd1;
                                if ((req_word == 6'd63) || !hit_sv[next_sub])
                                    st <= ST_RD_NEXT_LINE;
                                else
                                    st <= ST_RD_SEND;
                            end
                        end else if (tag_match) begin
                            // 同 Tag 缺子块：仅补读该 64 B 子块
                            stat_misses       <= stat_misses + 32'd1;
                            active_way        <= hit_way;
                            active_other_meta <= other_meta_hit;
                            fill_is_sub       <= 1'b1;
                            fill_sub          <= req_sub;
                            fill_end_beat     <= {req_sub, 4'd15};
                            fill_keep_svalid  <= hit_sv;
                            fill_keep_sdirty  <= hit_sd;
                            beat_cnt          <= {req_sub, 4'd0};
                            m_axi_araddr      <= {req_tag, req_set, req_sub, 6'd0};
                            m_axi_arlen       <= 8'd15;
                            m_axi_arvalid     <= 1'b1;
                            fill_err          <= 1'b0;
                            er_active         <= (req_burst == 2'b01);
                            er_need_more_rd   <= 1'b0;
                            st                <= ST_FILL_AR;
                        end else begin
                            stat_misses       <= stat_misses + 32'd1;
                            active_way        <= vic_way;
                            active_other_meta <= other_meta_vic;
                            if (vic_av && vic_ad) begin
                                wb_for_flush  <= 1'b0;
                                wb_way        <= vic_way;
                                wb_tag        <= vic_tg;
                                wb_dirty_mask <= vic_sd;
                                st            <= ST_WB_PRE;
                            end else if (do_256b_fill) begin
                                // 顺序流读缺失 -> 256 B 满速整行填充 + Early-Restart
                                fill_is_sub      <= 1'b0;
                                fill_sub         <= req_sub;
                                fill_end_beat    <= 6'd63;
                                fill_keep_svalid <= 4'b0000;
                                fill_keep_sdirty <= 4'b0000;
                                beat_cnt         <= 6'd0;
                                m_axi_araddr     <= {req_tag, req_set, 8'd0};
                                m_axi_arlen      <= 8'd63;
                                m_axi_arvalid    <= 1'b1;
                                fill_err         <= 1'b0;
                                er_active        <= (req_burst == 2'b01);
                                er_need_more_rd  <= 1'b0;
                                st               <= ST_FILL_AR;
                            end else begin
                                // 随机/冷读缺失 -> 仅填 64 B 子块，零 4× 过度预取惩罚
                                fill_is_sub      <= 1'b1;
                                fill_sub         <= req_sub;
                                fill_end_beat    <= {req_sub, 4'd15};
                                fill_keep_svalid <= 4'b0000;
                                fill_keep_sdirty <= 4'b0000;
                                beat_cnt         <= {req_sub, 4'd0};
                                m_axi_araddr     <= {req_tag, req_set, req_sub, 6'd0};
                                m_axi_arlen      <= 8'd15;
                                m_axi_arvalid    <= 1'b1;
                                fill_err         <= 1'b0;
                                er_active        <= (req_burst == 2'b01);
                                er_need_more_rd  <= 1'b0;
                                st               <= ST_FILL_AR;
                            end
                        end
                    end
                end

                ST_WR_ALLOC_W0: begin
                    cur_svalid <= req_sub_oh;
                    cur_sdirty <= req_sub_oh;
                    req_addr   <= req_addr_next;
                    req_rem    <= req_rem - 8'd1;
                    st         <= ST_WR_STREAM;
                end

                ST_WR_STREAM: begin
                    if (s_axi_wvalid) begin
                        cur_sdirty <= cur_sdirty | req_sub_oh;
                        if (s_axi_wlast || (req_rem == 8'd0)) begin
                            s_axi_bid    <= req_id;
                            s_axi_bresp  <= 2'b00;
                            s_axi_bvalid <= 1'b1;
                            st           <= ST_IDLE;
                        end else begin
                            req_addr <= req_addr_next;
                            req_rem  <= req_rem - 8'd1;
                            if ((req_word == 6'd63) || !cur_svalid[next_sub])
                                st <= ST_WR_WAIT_W;
                        end
                    end
                end

                ST_WB_PRE: begin
                    wb_cur_run_mask <= wb_dec_run_mask;
                    wb_start_word   <= wb_dec_s_word;
                    wb_end_word     <= wb_dec_e_word;
                    wb_awlen_r      <= wb_dec_awlen;
                    m_axi_awaddr    <= {wb_tag, wb_set, wb_dec_start, 6'd0};
                    beat_cnt        <= wb_dec_s_word;
                    stat_wb         <= stat_wb + 32'd1;
                    st              <= ST_WB_PRIME;
                end

                ST_WB_PRIME: begin
                    if (!m_axi_awvalid && (wb_b_pend < 3'd3)) begin
                        m_axi_awlen   <= wb_awlen_r;
                        m_axi_awvalid <= 1'b1;
                        m_axi_wdata   <= wb_rdata;
                        m_axi_wlast   <= 1'b0;
                        m_axi_wvalid  <= 1'b1;
                        beat_cnt      <= wb_start_word;
                        st            <= ST_WB_SEND;
                    end
                end

                ST_WB_SEND: begin
                    if (m_axi_wvalid && m_axi_wready) begin
                        if (beat_cnt == wb_end_word) begin
                            m_axi_wvalid  <= 1'b0;
                            m_axi_wlast   <= 1'b0;
                            wb_dirty_mask <= wb_rem_after_cur;
                            if (wb_rem_after_cur != 4'b0000) begin
                                st <= ST_WB_PRE;
                            end else if (wb_for_flush) begin
                                wb_for_flush <= 1'b0;
                                if (!flush_way) begin
                                    flush_way <= 1'b1;
                                    st        <= ST_FLUSH_RD;
                                end else if (idx_cnt == {PHYS_SET_BITS{1'b1}}) begin
                                    st <= ST_FLUSH_WAIT;
                                end else begin
                                    flush_way <= 1'b0;
                                    idx_cnt   <= idx_cnt + {{(PHYS_SET_BITS-1){1'b0}}, 1'b1};
                                    st        <= ST_FLUSH_RD;
                                end
                            end else if (can_no_rfo) begin
                                st <= ST_WR_ALLOC_W0;
                            end else if (!req_is_wr && do_256b_fill) begin
                                fill_is_sub      <= 1'b0;
                                fill_sub         <= req_sub;
                                fill_end_beat    <= 6'd63;
                                fill_keep_svalid <= 4'b0000;
                                fill_keep_sdirty <= 4'b0000;
                                beat_cnt         <= 6'd0;
                                m_axi_araddr     <= {req_tag, req_set, 8'd0};
                                m_axi_arlen      <= 8'd63;
                                m_axi_arvalid    <= 1'b1;
                                fill_err         <= 1'b0;
                                er_active        <= (req_burst == 2'b01);
                                er_need_more_rd  <= 1'b0;
                                st               <= ST_FILL_AR;
                            end else begin
                                fill_is_sub      <= 1'b1;
                                fill_sub         <= req_sub;
                                fill_end_beat    <= {req_sub, 4'd15};
                                fill_keep_svalid <= 4'b0000;
                                fill_keep_sdirty <= 4'b0000;
                                beat_cnt         <= {req_sub, 4'd0};
                                m_axi_araddr     <= {req_tag, req_set, req_sub, 6'd0};
                                m_axi_arlen      <= 8'd15;
                                m_axi_arvalid    <= 1'b1;
                                fill_err         <= 1'b0;
                                er_active        <= (!req_is_wr && (req_burst == 2'b01));
                                er_need_more_rd  <= 1'b0;
                                st               <= ST_FILL_AR;
                            end
                        end else begin
                            beat_cnt    <= beat_cnt + 6'd1;
                            m_axi_wdata <= wb_rdata;
                            m_axi_wlast <= ((beat_cnt + 6'd1) == wb_end_word);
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

                        if (er_match_beat) begin
                            s_axi_rid    <= req_id;
                            s_axi_rdata  <= m_axi_rdata;
                            s_axi_rresp  <= (m_axi_rresp != 2'b00) ? 2'b10 : 2'b00;
                            s_axi_rvalid <= 1'b1;
                            s_axi_rlast  <= (req_rem == 8'd0);
                            if (req_rem == 8'd0) begin
                                er_active <= 1'b0;
                            end else begin
                                req_addr <= req_addr_next;
                                req_rem  <= req_rem - 8'd1;
                                if (beat_cnt == fill_end_beat) begin
                                    er_active       <= 1'b0;
                                    er_need_more_rd <= 1'b1;
                                end
                            end
                        end

                        if (m_axi_rlast || (beat_cnt == fill_end_beat)) begin
                            if (req_is_wr) begin
                                if (req_wlast || (req_rem == 8'd0)) begin
                                    s_axi_bid    <= req_id;
                                    s_axi_bresp  <= (fill_err || (m_axi_rresp != 2'b00)) ? 2'b10 : 2'b00;
                                    s_axi_bvalid <= 1'b1;
                                    st           <= ST_IDLE;
                                end else begin
                                    cur_svalid <= fill_is_sub ? (fill_keep_svalid | (4'b0001 << fill_sub)) : 4'b1111;
                                    cur_sdirty <= fill_is_sub ? (fill_keep_sdirty | (4'b0001 << fill_sub)) : req_sub_oh;
                                    req_addr   <= req_addr_next;
                                    req_rem    <= req_rem - 8'd1;
                                    if ((req_word != 6'd63) && (!fill_is_sub || fill_keep_svalid[next_sub] || (next_sub == fill_sub)))
                                        st <= ST_WR_STREAM;
                                    else
                                        st <= ST_WR_WAIT_W;
                                end
                            end else begin
                                // 256 B 顺序填充完成 -> 立即挂起下一 256 B 行后台预取
                                if (!fill_is_sub && (req_next_line < USER_LINE_LIMIT) && (req_next_line != pf_last_line)) begin
                                    pf_pend      <= 1'b1;
                                    pf_line      <= req_next_line;
                                    pf_last_line <= req_next_line;
                                end
                                if (req_burst != 2'b01) begin
                                    cur_svalid <= fill_is_sub ? (fill_keep_svalid | (4'b0001 << fill_sub)) : 4'b1111;
                                    st         <= ST_RD_PRIME;
                                end else if (er_need_more_rd || (er_match_beat && (req_rem != 8'd0) && (beat_cnt == fill_end_beat))) begin
                                    st <= ST_RD_NEXT_LINE;
                                end else begin
                                    st <= ST_IDLE;
                                end
                            end
                        end else begin
                            beat_cnt <= beat_cnt + 6'd1;
                        end
                    end
                end

                ST_RD_PRIME: begin
                    s_axi_rid    <= req_id;
                    s_axi_rresp  <= fill_err ? 2'b10 : 2'b00;
                    s_axi_rvalid <= 1'b0;
                    st           <= ST_RD_SEND;
                end

                ST_RD_SEND: begin
                    if (!s_axi_rvalid || s_axi_rready) begin
                        s_axi_rdata  <= active_rdata;
                        s_axi_rvalid <= 1'b1;
                        s_axi_rlast  <= (req_rem == 8'd0);
                        if (req_rem == 8'd0) begin
                            st <= ST_IDLE;
                        end else begin
                            req_addr <= req_addr_next;
                            req_rem  <= req_rem - 8'd1;
                            if ((req_word == 6'd63) || !cur_svalid[next_sub])
                                st <= ST_RD_NEXT_LINE;
                        end
                    end
                end

                ST_RD_NEXT_LINE: begin
                    if (!s_axi_rvalid || s_axi_rready) begin
                        st <= ST_TAG_CHK;
                    end
                end

                ST_ERR_W: begin
                    if (s_axi_wvalid && (s_axi_wlast || (req_rem == 8'd0))) begin
                        s_axi_bid    <= req_id;
                        s_axi_bresp  <= 2'b10;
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
                        s_axi_rresp  <= 2'b10;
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
                    if (!flush_way) begin
                        if (av0 && ad0) begin
                            wb_for_flush  <= 1'b1;
                            wb_way        <= 1'b0;
                            wb_tag        <= tg0;
                            wb_dirty_mask <= sd0;
                            st            <= ST_WB_PRE;
                        end else begin
                            flush_way <= 1'b1;
                            st        <= ST_FLUSH_RD;
                        end
                    end else begin
                        if (av1 && ad1) begin
                            wb_for_flush  <= 1'b1;
                            wb_way        <= 1'b1;
                            wb_tag        <= tg1;
                            wb_dirty_mask <= sd1;
                            st            <= ST_WB_PRE;
                        end else if (idx_cnt == {PHYS_SET_BITS{1'b1}}) begin
                            st <= ST_FLUSH_WAIT;
                        end else begin
                            flush_way <= 1'b0;
                            idx_cnt   <= idx_cnt + {{(PHYS_SET_BITS-1){1'b0}}, 1'b1};
                            st        <= ST_FLUSH_CHK;
                        end
                    end
                end

                ST_FLUSH_WAIT: begin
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
