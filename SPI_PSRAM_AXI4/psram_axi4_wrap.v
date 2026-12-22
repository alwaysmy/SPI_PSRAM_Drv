`timescale 1ns / 1ps
//=============================================================================================
// psram_axi4_wrap : AXI4 全双工高性能存储端口封装（v3.0 流式 LUTRAM + 双槽并发版）
//
// AXI4 从机 -> psram_ctrl_core（可变长度 native 端口，双写槽 + 双读槽）：
//  · 支持突发：INCR（2'b01）与合法 WRAP（2'b10，len∈{1,3,7,15} 且按 AxSIZE 对齐），
//    支持全宽突发、单拍/多拍 8/16/32-bit 窄传输及合法非对齐访问；
//    FIXED、非法 WRAP、非法 AxSIZE(>2)、越界/踩入保留区：不访问 core，规范返回 SLVERR
//  · 流式 LUTRAM 数据通路（消除 v2 二维 FF 阵列）：
//    写侧 1-word/clk 写入分布式 RAM + 段描述符 FIFO，写收集与 core 推送并行不互斥；
//    支持 BURST_BYTES=32/64/128/256 且 FF 占用与 BURST_BYTES 基本无关
//  · 读侧 2-in-flight 预取 + LUTRAM 读 FIFO：AR 队列与 core 请求发射、R 通道回收完全解耦，
//    充分利用 psram_ctrl_core 双读槽，消除跨 chunk / 跨 AR 的 PHY 空窗
//  · AW/B 流水 + 保守写响应：允许连续接收多笔 AW/W 并流式推入 core，同时每笔 BVALID
//    仍严格在对应 AW 全部写段经 PHY 完成后给出，准确传播 PHY txn_err 至 BRESP
//  · 无死锁跨层 RAW/WAR 保序（EN_HAZARD_BARRIER=1）：基于单调接受序号仅阻挡年轻重叠事务，
//    WAR 仅等待更老 AR 完成 core 登记（不依赖 RREADY 排空），消除 RREADY 反压死锁
//  · 严格遵循 AXI4 字节车道语义（含非对齐首拍低位 lane 屏蔽）与 WREADY/WVALID 解耦规则
//=============================================================================================

module psram_axi4_wrap #(
    parameter integer DATA_WIDTH        = 32,                       // 当前实现锁定 32-bit
    parameter integer ADDR_WIDTH        = 23,                       // PSRAM 字节地址宽度（默认 8 MiB）
    parameter integer USER_ADDR_LIMIT   = (1 << ADDR_WIDTH) - 1024, // 用户可访问上限（默认留末尾 1 KB 保留区）
    parameter integer ID_WIDTH          = 4,
    parameter integer BURST_BYTES       = 32,                       // core 单笔最大字节数（4 的倍数，支持至 256）
    parameter integer CLK_FREQ_MHZ      = 50,
    parameter integer CLK_FREQ_HZ       = 0,
    parameter integer INIT_US           = 150,
    parameter integer INIT_RETRY        = 3,
    parameter integer EN_HAZARD_BARRIER = 1                         // 1=启用跨层 RAW/WAR 重叠区间保序
)(
    input  wire                        clk,
    input  wire                        rst_n,

    // ---- 写地址通道 ----
    input  wire [ID_WIDTH-1:0]         awid,
    input  wire [ADDR_WIDTH-1:0]       awaddr,
    input  wire [7:0]                  awlen,        // 拍数-1
    input  wire [2:0]                  awsize,       // 0=1B, 1=2B, 2=4B
    input  wire [1:0]                  awburst,
    input  wire                        awvalid,
    output wire                        awready,
    // ---- 写数据通道 ----
    input  wire [DATA_WIDTH-1:0]       wdata,
    input  wire [DATA_WIDTH/8-1:0]     wstrb,
    input  wire                        wlast,
    input  wire                        wvalid,
    output wire                        wready,
    // ---- 写响应通道 ----
    output reg  [ID_WIDTH-1:0]         bid,
    output reg  [1:0]                  bresp,
    output reg                         bvalid,
    input  wire                        bready,

    // ---- 读地址通道 ----
    input  wire [ID_WIDTH-1:0]         arid,
    input  wire [ADDR_WIDTH-1:0]       araddr,
    input  wire [7:0]                  arlen,        // 拍数-1
    input  wire [2:0]                  arsize,       // 0=1B, 1=2B, 2=4B
    input  wire [1:0]                  arburst,
    input  wire                        arvalid,
    output wire                        arready,
    // ---- 读数据通道 ----
    output wire [ID_WIDTH-1:0]         rid,
    output wire [DATA_WIDTH-1:0]       rdata,
    output wire [1:0]                  rresp,
    output wire                        rlast,
    output wire                        rvalid,
    input  wire                        rready,

    // ---- 状态 ----
    output wire                        init_done,
    output wire                        cal_pass,
    output wire [7:0]                  dbg_info,

    // ---- QSPI PHY 事务接口（同 native 封装）----
    output wire                        txn_req,
    output wire                        txn_wr,
    output wire [7:0]                  txn_cmd,
    output wire [23:0]                 txn_addr,
    output wire [15:0]                 txn_len,
    input  wire                        txn_gnt,
    input  wire                        txn_done,
    input  wire                        txn_err,
    output wire                        txn_qcmd,
    output wire [7:0]                  wbyte,
    output wire                        wbyte_valid,
    input  wire                        wbyte_ready,
    input  wire [7:0]                  rbyte,
    input  wire                        rbyte_valid,
    output wire                        rbyte_ready,
    output wire                        qpi_mode
);

    localparam integer BPB         = DATA_WIDTH / 8;       // 4
    localparam integer BPS         = 2;                    // log2(4)
    localparam integer WPW         = BURST_BYTES / BPB;
    localparam integer LEN_W       = $clog2(BURST_BYTES + 1);
    localparam [LEN_W-1:0] BB_W    = BURST_BYTES[LEN_W-1:0];
    localparam [ADDR_WIDTH:0] USER_LIMIT_W = USER_ADDR_LIMIT[ADDR_WIDTH:0];

    // 分布式 RAM 深度（2 的幂）：写侧 >= 2 个完整 burst，读侧 >= 4 个完整 burst
    localparam integer WDATA_DEPTH = (WPW * 2 < 32) ? 32 : (WPW * 2);
    localparam integer WDP_W       = $clog2(WDATA_DEPTH);
    localparam integer RFIFO_DEPTH = (WPW * 4 < 32) ? 32 : (WPW * 4);
    localparam integer RFP_W       = $clog2(RFIFO_DEPTH);

    localparam integer AWQ_DEPTH   = 4;
    localparam integer ARQ_DEPTH   = 4;
    localparam integer SEG_DEPTH   = 16;
    localparam integer RRET_DEPTH  = 8;

    localparam [1:0] RESP_OKAY   = 2'b00;
    localparam [1:0] RESP_SLVERR = 2'b10;
    localparam [1:0] BURST_INCR  = 2'b01;
    localparam [1:0] BURST_WRAP  = 2'b10;

    initial begin
        if (DATA_WIDTH != 32) begin
            $display("FATAL: psram_axi4_wrap v3 currently requires DATA_WIDTH=32 (got %0d)", DATA_WIDTH);
            $finish;
        end
    end

    //================================================================-- AXI4 地址与车道辅助函数
    function [ADDR_WIDTH-1:0] f_align_addr(input [ADDR_WIDTH-1:0] a, input [2:0] sz);
        begin
            case (sz)
                3'd0:    f_align_addr = a;
                3'd1:    f_align_addr = {a[ADDR_WIDTH-1:1], 1'b0};
                default: f_align_addr = {a[ADDR_WIDTH-1:2], 2'b00};
            endcase
        end
    endfunction

    function f_is_wrap_len(input [7:0] l);
        begin
            f_is_wrap_len = (l == 8'd1) || (l == 8'd3) || (l == 8'd7) || (l == 8'd15);
        end
    endfunction

    function f_is_aligned(input [ADDR_WIDTH-1:0] a, input [2:0] sz);
        begin
            case (sz)
                3'd0:    f_is_aligned = 1'b1;
                3'd1:    f_is_aligned = (a[0] == 1'b0);
                3'd2:    f_is_aligned = (a[1:0] == 2'b00);
                default: f_is_aligned = 1'b0;
            endcase
        end
    endfunction

    function [ADDR_WIDTH:0] f_wrap_bytes(input [7:0] l, input [2:0] sz);
        reg [ADDR_WIDTH:0] beats_ext;
        begin
            beats_ext = {{(ADDR_WIDTH-7){1'b0}}, l} + {{ADDR_WIDTH{1'b0}}, 1'b1};
            case (sz)
                3'd0:    f_wrap_bytes = beats_ext;
                3'd1:    f_wrap_bytes = {beats_ext[ADDR_WIDTH-1:0], 1'b0};
                default: f_wrap_bytes = {beats_ext[ADDR_WIDTH-2:0], 2'b00};
            endcase
        end
    endfunction

    function [ADDR_WIDTH-1:0] f_wrap_base(input [ADDR_WIDTH-1:0] a, input [7:0] l, input [2:0] sz);
        reg [ADDR_WIDTH:0]   wb;
        reg [ADDR_WIDTH-1:0] mask;
        begin
            wb          = f_wrap_bytes(l, sz);
            mask        = ~(wb[ADDR_WIDTH-1:0] - {{(ADDR_WIDTH-1){1'b0}}, 1'b1});
            f_wrap_base = a & mask;
        end
    endfunction

    function [ADDR_WIDTH:0] f_wrap_end(input [ADDR_WIDTH-1:0] a, input [7:0] l, input [2:0] sz);
        begin
            f_wrap_end = {1'b0, f_wrap_base(a, l, sz)} + f_wrap_bytes(l, sz);
        end
    endfunction

    function [ADDR_WIDTH-1:0] f_next_addr(
        input [ADDR_WIDTH-1:0] a,
        input [2:0]            sz,
        input                  is_wrap,
        input [ADDR_WIDTH-1:0] wbase,
        input [ADDR_WIDTH:0]   wend
    );
        reg [ADDR_WIDTH:0] step_ext;
        reg [ADDR_WIDTH:0] next_ext;
        begin
            case (sz)
                3'd0:    step_ext = {{ADDR_WIDTH{1'b0}}, 1'b1};
                3'd1:    step_ext = {{(ADDR_WIDTH-1){1'b0}}, 2'd2};
                default: step_ext = {{(ADDR_WIDTH-2){1'b0}}, 3'd4};
            endcase
            next_ext = {1'b0, f_align_addr(a, sz)} + step_ext;
            if (is_wrap && (next_ext == wend))
                f_next_addr = wbase;
            else
                f_next_addr = next_ext[ADDR_WIDTH-1:0];
        end
    endfunction

    // 严格 AXI4 字节车道掩码：对非对齐首拍屏蔽低于 addr[1:0] 的车道
    function [3:0] f_lane_mask(input [1:0] lane, input [2:0] sz);
        reg [3:0] base_mask;
        reg [3:0] unalign_mask;
        begin
            case (sz)
                3'd0:    base_mask = 4'b0001 << lane;
                3'd1:    base_mask = lane[1] ? 4'b1100 : 4'b0011;
                default: base_mask = 4'b1111;
            endcase
            unalign_mask = 4'b1111 << lane;
            f_lane_mask  = base_mask & unalign_mask;
        end
    endfunction

    function [ADDR_WIDTH:0] f_burst_end_addr(input [ADDR_WIDTH-1:0] a, input [7:0] l, input [2:0] sz);
        reg [ADDR_WIDTH:0] base_ext;
        reg [ADDR_WIDTH:0] beats_ext;
        begin
            base_ext  = {1'b0, f_align_addr(a, sz)};
            beats_ext = {{(ADDR_WIDTH-7){1'b0}}, l} + {{ADDR_WIDTH{1'b0}}, 1'b1};
            case (sz)
                3'd0:    f_burst_end_addr = base_ext + beats_ext;
                3'd1:    f_burst_end_addr = base_ext + {beats_ext[ADDR_WIDTH-1:0], 1'b0};
                default: f_burst_end_addr = base_ext + {beats_ext[ADDR_WIDTH-2:0], 2'b00};
            endcase
        end
    endfunction

    function [ADDR_WIDTH:0] f_ceil_word(input [ADDR_WIDTH:0] a);
        reg [ADDR_WIDTH:0] tmp;
        begin
            tmp         = a + {{(ADDR_WIDTH-1){1'b0}}, 2'd3};
            f_ceil_word = {tmp[ADDR_WIDTH:2], 2'b00};
        end
    endfunction

    function f_is_older(input [4:0] seq_a, input [4:0] seq_b);
        reg [4:0] diff;
        begin
            diff       = seq_b - seq_a;
            f_is_older = (diff != 5'd0) && !diff[4];
        end
    endfunction

    function f_iv_overlap(
        input [ADDR_WIDTH:0] s1, input [ADDR_WIDTH:0] e1,
        input [ADDR_WIDTH:0] s2, input [ADDR_WIDTH:0] e2
    );
        begin
            f_iv_overlap = (s1 < e2) && (s2 < e1);
        end
    endfunction

    // 将 4-bit wstrb 解码为最多 2 个连续有效字节段，并把数据右对齐到低字节
    // 返回打包向量：{has_r1(1), s1(2), l1(3), d1(32), has_r0(1), s0(2), l0(3), d0(32)} = 76 bit
    function [75:0] f_split_strb(input [3:0] strb, input [31:0] din);
        reg        h0, h1;
        reg [1:0]  s0, s1;
        reg [2:0]  l0, l1;
        reg [31:0] d0, d1;
        integer    idx;
        reg        in_run;
        reg [1:0]  run_idx;
        reg [1:0]  cur_s;
        reg [2:0]  cur_l;
        reg [31:0] cur_d;
        begin
            h0 = 1'b0; s0 = 2'd0; l0 = 3'd0; d0 = 32'd0;
            h1 = 1'b0; s1 = 2'd0; l1 = 3'd0; d1 = 32'd0;
            in_run  = 1'b0;
            run_idx = 2'd0;
            cur_s   = 2'd0;
            cur_l   = 3'd0;
            cur_d   = 32'd0;
            for (idx = 0; idx < 4; idx = idx + 1) begin
                if (strb[idx]) begin
                    if (!in_run) begin
                        in_run = 1'b1;
                        cur_s  = idx[1:0];
                        cur_l  = 3'd1;
                        cur_d  = {24'd0, din[8*idx +: 8]};
                    end else begin
                        cur_d[8*cur_l[1:0] +: 8] = din[8*idx +: 8];
                        cur_l = cur_l + 3'd1;
                    end
                    if ((idx == 3) || !strb[idx + 1]) begin
                        if (run_idx == 2'd0) begin
                            h0 = 1'b1; s0 = cur_s; l0 = cur_l; d0 = cur_d;
                        end else begin
                            h1 = 1'b1; s1 = cur_s; l1 = cur_l; d1 = cur_d;
                        end
                        run_idx = run_idx + 2'd1;
                        in_run  = 1'b0;
                    end
                end
            end
            f_split_strb = {h1, s1, l1, d1, h0, s0, l0, d0};
        end
    endfunction

    //================================================================-- core 例化
    wire [DATA_WIDTH-1:0] c_rd_data;
    wire                  c_wr_ready;
    wire                  c_wr_done, c_wr_err, c_rd_err;
    wire                  c_rd_accept_, c_rd_valid_, c_rd_ready;
    reg  [ADDR_WIDTH-1:0] c_wr_addr, c_rd_addr_r;
    reg  [LEN_W-1:0]      c_wr_len,  c_rd_len_r;
    reg  [DATA_WIDTH-1:0] c_wr_data;
    reg                   c_wr_valid, c_rd_req;

    psram_ctrl_core #(
        .DW              (DATA_WIDTH),
        .AW              (ADDR_WIDTH),
        .BURST_BYTES     (BURST_BYTES),
        .CLK_FREQ_MHZ    (CLK_FREQ_MHZ),
        .CLK_FREQ_HZ     (CLK_FREQ_HZ),
        .INIT_US         (INIT_US),
        .INIT_RETRY      (INIT_RETRY),
        .EN_ACCEPT_ORDER (EN_HAZARD_BARRIER)
    ) u_core (
        .clk(clk), .rst_n(rst_n),
        .wr_addr (c_wr_addr), .wr_len (c_wr_len), .wr_data (c_wr_data),
        .wr_valid(c_wr_valid), .wr_ready(c_wr_ready),
        .rd_addr (c_rd_addr_r), .rd_len (c_rd_len_r),
        .rd_req  (c_rd_req),  .rd_accept(c_rd_accept_),
        .rd_data (c_rd_data), .rd_valid(c_rd_valid_), .rd_ready(c_rd_ready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_full (), .rd_busy (),
        .wr_done (c_wr_done), .wr_err(c_wr_err), .rd_err(c_rd_err),
        .o_txn_req(txn_req), .o_txn_wr(txn_wr), .o_txn_cmd(txn_cmd),
        .o_txn_addr(txn_addr), .o_txn_len(txn_len),
        .i_txn_gnt(txn_gnt), .i_txn_done(txn_done), .i_txn_err(txn_err),
        .o_txn_qcmd(txn_qcmd),
        .o_wbyte(wbyte), .o_wbyte_valid(wbyte_valid), .i_wbyte_ready(wbyte_ready),
        .i_rbyte(rbyte), .i_rbyte_valid(rbyte_valid), .o_rbyte_ready(rbyte_ready),
        .o_qpi_mode(qpi_mode)
    );

    //================================================================-- 全局事务接受顺序号
    reg [4:0] tx_seq;
    wire      aw_fire = awvalid && awready;
    wire      ar_fire = arvalid && arready;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_seq <= 5'd0;
        end else if (aw_fire && ar_fire) begin
            tx_seq <= tx_seq + 5'd2;
        end else if (aw_fire || ar_fire) begin
            tx_seq <= tx_seq + 5'd1;
        end
    end

    //================================================================-- 写通道：AWQ + W 流式收集 + LUTRAM + Core 推送 + B 流水
    reg [2:0]            aw_wr_ptr;   // AXI AW 写入指针
    reg [2:0]            aw_col_ptr;  // W 收集器当前处理指针
    reg [2:0]            aw_ret_ptr;  // PHY 完成回收指针（b_valid 界限）
    reg [2:0]            aw_out_ptr;  // AXI B 输出指针

    reg [ID_WIDTH-1:0]   awq_id            [0:AWQ_DEPTH-1];
    reg [ADDR_WIDTH-1:0] awq_addr          [0:AWQ_DEPTH-1];
    reg [7:0]            awq_len           [0:AWQ_DEPTH-1];
    reg [2:0]            awq_size          [0:AWQ_DEPTH-1];
    reg                  awq_is_wrap       [0:AWQ_DEPTH-1];
    reg [ADDR_WIDTH-1:0] awq_wbase         [0:AWQ_DEPTH-1];
    reg [ADDR_WIDTH:0]   awq_wend          [0:AWQ_DEPTH-1];
    reg [ADDR_WIDTH:0]   awq_iv_s          [0:AWQ_DEPTH-1];
    reg [ADDR_WIDTH:0]   awq_iv_e          [0:AWQ_DEPTH-1];
    reg [4:0]            awq_seq           [0:AWQ_DEPTH-1];
    reg                  awq_bad           [0:AWQ_DEPTH-1];
    reg                  awq_err           [0:AWQ_DEPTH-1];
    reg                  awq_col_done      [0:AWQ_DEPTH-1];
    reg [9:0]            awq_segs_rem      [0:AWQ_DEPTH-1];
    reg [9:0]            awq_segs_unpushed [0:AWQ_DEPTH-1];

    wire [2:0]           aw_used = aw_wr_ptr - aw_out_ptr;
    assign awready = init_done && (aw_used < 3'd4);

    wire                  aw_is_wrap_w   = (awburst == BURST_WRAP);
    wire [ADDR_WIDTH-1:0] aw_wrap_base_w = f_wrap_base(awaddr, awlen, awsize);
    wire [ADDR_WIDTH:0]   aw_wrap_end_w  = f_wrap_end(awaddr, awlen, awsize);
    wire [ADDR_WIDTH:0]   aw_end_w       = aw_is_wrap_w ? aw_wrap_end_w : f_burst_end_addr(awaddr, awlen, awsize);
    wire                  aw_ok_w        = (awsize <= 3'd2) && (aw_end_w <= USER_LIMIT_W) &&
                                           ((awburst == BURST_INCR) ||
                                            (aw_is_wrap_w && f_is_wrap_len(awlen) && f_is_aligned(awaddr, awsize)));

    // ---- 写数据 LUTRAM（单写单读）----
    (* ram_style = "distributed" *) reg [DATA_WIDTH-1:0] wdata_ram [0:WDATA_DEPTH-1];
    reg [WDP_W:0]        wd_wr_ptr, wd_rd_ptr;
    wire [WDP_W:0]       wd_occ  = wd_wr_ptr - wd_rd_ptr;
    wire                 wd_full = (wd_occ == WDATA_DEPTH[WDP_W:0]);

    reg                  wd_ram_we;
    reg [DATA_WIDTH-1:0] wd_ram_din;

    always @(posedge clk) begin
        if (wd_ram_we)
            wdata_ram[wd_wr_ptr[WDP_W-1:0]] <= wd_ram_din;
    end
    wire [DATA_WIDTH-1:0] wdata_ram_rd = wdata_ram[wd_rd_ptr[WDP_W-1:0]];

    // ---- 写段描述符 FIFO ----
    reg [ADDR_WIDTH-1:0] seg_addr    [0:SEG_DEPTH-1];
    reg [LEN_W-1:0]      seg_len     [0:SEG_DEPTH-1];
    reg [1:0]            seg_aw_slot [0:SEG_DEPTH-1];
    reg [4:0]            seg_wr_ptr, seg_rd_ptr;
    wire                 seg_empty = (seg_wr_ptr == seg_rd_ptr);
    wire                 seg_full  = ((seg_wr_ptr - seg_rd_ptr) == SEG_DEPTH[4:0]);

    // ---- 在飞写段归属 FIFO（对齐 core 2 写槽，精确归属每拍 c_wr_done）----
    reg [1:0]            inf_aw_slot [0:3];
    reg [2:0]            inf_wr_ptr, inf_rd_ptr;
    wire [1:0]           done_aw_slot = inf_aw_slot[inf_rd_ptr[1:0]];

    // ---- W 收集器寄存器 ----
    reg                  col_loaded;
    reg [ADDR_WIDTH-1:0] col_addr;
    reg [2:0]            col_size;
    reg                  col_is_wrap;
    reg [ADDR_WIDTH-1:0] col_wbase;
    reg [ADDR_WIDTH:0]   col_wend;
    reg [8:0]            col_beats_left;
    reg                  col_bad;

    reg [ADDR_WIDTH-1:0] run_addr;
    reg [LEN_W-1:0]      run_len;

    // 1-beat 挂起缓存（run_len 非空遇非快路径拍时先 flush run 再拆此拍，保证 wready 不依赖 wvalid）
    reg                  pend_valid;
    reg [DATA_WIDTH-1:0] pend_data;
    reg [3:0]            pend_strb;
    reg [ADDR_WIDTH-1:0] pend_wbase;
    reg                  pend_last;

    // 2-run 拆分第二段挂起缓存
    reg                  split_pend;
    reg [ADDR_WIDTH-1:0] split_addr;
    reg [LEN_W-1:0]      split_len;
    reg [DATA_WIDTH-1:0] split_data;
    reg                  split_last;

    wire [1:0]            col_slot    = aw_col_ptr[1:0];
    wire [ADDR_WIDTH-1:0] col_wbase_w = {col_addr[ADDR_WIDTH-1:2], 2'b00};
    wire [3:0]            wstrb_eff   = wstrb & f_lane_mask(col_addr[1:0], col_size);
    wire                  is_fast_w   = (&wstrb_eff) && (col_size == 3'd2) && (col_addr[1:0] == 2'b00);

    // 严格 AXI4：wready 仅依赖寄存状态，不组合依赖 wvalid
    assign wready = col_loaded && (
                        col_bad ||
                        (!pend_valid && !split_pend && !seg_full && !wd_full)
                    );

    // 组合预计算收集器单拍动作（保证 wdata_ram / seg_fifo 每拍至多 1 次写入）
    reg                  seg_enq_v;
    reg [ADDR_WIDTH-1:0] seg_enq_addr;
    reg [LEN_W-1:0]      seg_enq_len;
    reg [WDP_W:0]        wd_wr_next;
    reg                  col_finish_now;
    reg                  col_set_bad;

    // 辅助展开变量
    reg [75:0]           sp_res;
    reg                  sp_h0, sp_h1;
    reg [1:0]            sp_s0, sp_s1;
    reg [2:0]            sp_l0, sp_l1;
    reg [31:0]           sp_d0, sp_d1;
    reg [LEN_W-1:0]      fast_nlen;
    reg [ADDR_WIDTH-1:0] fast_naddr;
    reg                  fast_close;

    always @(*) begin
        wd_ram_we      = 1'b0;
        wd_ram_din     = {DATA_WIDTH{1'b0}};
        wd_wr_next     = wd_wr_ptr;
        seg_enq_v      = 1'b0;
        seg_enq_addr   = {ADDR_WIDTH{1'b0}};
        seg_enq_len    = {LEN_W{1'b0}};
        col_finish_now = 1'b0;
        col_set_bad    = 1'b0;

        sp_res = 76'd0;
        sp_h0 = 1'b0; sp_s0 = 2'd0; sp_l0 = 3'd0; sp_d0 = 32'd0;
        sp_h1 = 1'b0; sp_s1 = 2'd0; sp_l1 = 3'd0; sp_d1 = 32'd0;
        fast_nlen  = {LEN_W{1'b0}};
        fast_naddr = {ADDR_WIDTH{1'b0}};
        fast_close = 1'b0;

        if (col_loaded) begin
            if (col_bad) begin
                if (wvalid && wready && (wlast || (col_beats_left == 9'd1)))
                    col_finish_now = 1'b1;
            end else if (split_pend) begin
                if (!seg_full && !wd_full) begin
                    wd_ram_we      = 1'b1;
                    wd_ram_din     = split_data;
                    wd_wr_next     = wd_wr_ptr + {{WDP_W{1'b0}}, 1'b1};
                    seg_enq_v      = 1'b1;
                    seg_enq_addr   = split_addr;
                    seg_enq_len    = split_len;
                    col_finish_now = split_last;
                end
            end else if (pend_valid) begin
                sp_res = f_split_strb(pend_strb, pend_data);
                {sp_h1, sp_s1, sp_l1, sp_d1, sp_h0, sp_s0, sp_l0, sp_d0} = sp_res;
                if (!sp_h0) begin
                    col_finish_now = pend_last;
                end else if (!seg_full && !wd_full) begin
                    wd_ram_we      = 1'b1;
                    wd_ram_din     = sp_d0;
                    wd_wr_next     = wd_wr_ptr + {{WDP_W{1'b0}}, 1'b1};
                    seg_enq_v      = 1'b1;
                    seg_enq_addr   = pend_wbase + {{(ADDR_WIDTH-2){1'b0}}, sp_s0};
                    seg_enq_len    = {{(LEN_W-3){1'b0}}, sp_l0};
                    col_finish_now = pend_last && !sp_h1;
                end
            end else if (wvalid && wready) begin
                if (((col_beats_left > 9'd1) && wlast) || ((col_beats_left == 9'd1) && !wlast)) begin
                    // WLAST 提前或末拍缺失：回退未提交 run 的 RAM 指针，标记 SLVERR 并结束收集
                    wd_wr_next     = wd_wr_ptr - {{(WDP_W+1-(LEN_W-2)){1'b0}}, run_len[LEN_W-1:2]};
                    col_set_bad    = 1'b1;
                    col_finish_now = 1'b1;
                end else if (is_fast_w) begin
                    wd_ram_we  = 1'b1;
                    wd_ram_din = wdata;
                    wd_wr_next = wd_wr_ptr + {{WDP_W{1'b0}}, 1'b1};
                    fast_naddr = (run_len == {LEN_W{1'b0}}) ? col_wbase_w : run_addr;
                    fast_nlen  = run_len + BPB[LEN_W-1:0];
                    fast_close = (fast_nlen == BB_W) ||
                                 (col_beats_left == 9'd1) ||
                                 (col_is_wrap && (({1'b0, col_wbase_w} + {{(ADDR_WIDTH-2){1'b0}}, 3'd4}) == col_wend));
                    if (fast_close) begin
                        seg_enq_v    = 1'b1;
                        seg_enq_addr = fast_naddr;
                        seg_enq_len  = fast_nlen;
                    end
                    col_finish_now = (col_beats_left == 9'd1);
                end else if (run_len != {LEN_W{1'b0}}) begin
                    // 已有未提交连续段且遇非快路径拍：本拍先 flush run，把新拍存入 pend 下一拍拆
                    seg_enq_v    = 1'b1;
                    seg_enq_addr = run_addr;
                    seg_enq_len  = run_len;
                end else begin
                    // run_len == 0 且非快路径拍：直接按 wstrb_eff 拆分
                    sp_res = f_split_strb(wstrb_eff, wdata);
                    {sp_h1, sp_s1, sp_l1, sp_d1, sp_h0, sp_s0, sp_l0, sp_d0} = sp_res;
                    if (!sp_h0) begin
                        col_finish_now = (col_beats_left == 9'd1);
                    end else begin
                        wd_ram_we      = 1'b1;
                        wd_ram_din     = sp_d0;
                        wd_wr_next     = wd_wr_ptr + {{WDP_W{1'b0}}, 1'b1};
                        seg_enq_v      = 1'b1;
                        seg_enq_addr   = col_wbase_w + {{(ADDR_WIDTH-2){1'b0}}, sp_s0};
                        seg_enq_len    = {{(LEN_W-3){1'b0}}, sp_l0};
                        col_finish_now = (col_beats_left == 9'd1) && !sp_h1;
                    end
                end
            end
        end
    end

    // ---- Core 写推送器（与 W 收集器完全并行）----
    reg                  push_active;
    reg [LEN_W-1:0]      push_cur_len;
    reg [1:0]            push_aw_slot;
    reg [7:0]            push_cnt;

    wire [1:0]           seg_head_aw = seg_aw_slot[seg_rd_ptr[3:0]];
    wire                 w_push_fin  = push_active && c_wr_ready && (({1'b0, push_cnt} * BPB) >= {1'b0, push_cur_len});

    //================================================================-- 读通道：ARQ + 2-in-flight 发射 + LUTRAM RFIFO + R 回收
    reg [2:0]            ar_wr_ptr;   // AXI AR 写入指针
    reg [2:0]            ar_iss_ptr;  // Core 读发射指针

    reg [ID_WIDTH-1:0]   arq_id      [0:ARQ_DEPTH-1];
    reg [ADDR_WIDTH-1:0] arq_addr    [0:ARQ_DEPTH-1];
    reg [7:0]            arq_len     [0:ARQ_DEPTH-1];
    reg [2:0]            arq_size    [0:ARQ_DEPTH-1];
    reg                  arq_is_wrap [0:ARQ_DEPTH-1];
    reg [ADDR_WIDTH-1:0] arq_wbase   [0:ARQ_DEPTH-1];
    reg [ADDR_WIDTH:0]   arq_wend    [0:ARQ_DEPTH-1];
    reg [ADDR_WIDTH:0]   arq_iv_s    [0:ARQ_DEPTH-1];
    reg [ADDR_WIDTH:0]   arq_iv_e    [0:ARQ_DEPTH-1];
    reg [4:0]            arq_seq     [0:ARQ_DEPTH-1];
    reg                  arq_ok      [0:ARQ_DEPTH-1];

    wire [2:0]           ar_used = ar_wr_ptr - ar_iss_ptr;
    assign arready = init_done && (ar_used < 3'd4);

    wire                  ar_is_wrap_w   = (arburst == BURST_WRAP);
    wire [ADDR_WIDTH-1:0] ar_wrap_base_w = f_wrap_base(araddr, arlen, arsize);
    wire [ADDR_WIDTH:0]   ar_wrap_end_w  = f_wrap_end(araddr, arlen, arsize);
    wire [ADDR_WIDTH:0]   ar_end_w       = ar_is_wrap_w ? ar_wrap_end_w : f_burst_end_addr(araddr, arlen, arsize);
    wire                  ar_ok_w        = (arsize <= 3'd2) && (ar_end_w <= USER_LIMIT_W) &&
                                           ((arburst == BURST_INCR) ||
                                            (ar_is_wrap_w && f_is_wrap_len(arlen) && f_is_aligned(araddr, arsize)));

    // ---- 读数据 LUTRAM FIFO（core 流出 -> AXI R）----
    (* ram_style = "distributed" *) reg [DATA_WIDTH-1:0] rfifo_data [0:RFIFO_DEPTH-1];
    (* ram_style = "distributed" *) reg                  rfifo_err  [0:RFIFO_DEPTH-1];
    reg [RFP_W:0]        rf_wr_ptr, rf_rd_ptr;
    wire                 rfifo_empty = (rf_wr_ptr == rf_rd_ptr);
    wire                 rfifo_full  = ((rf_wr_ptr - rf_rd_ptr) == RFIFO_DEPTH[RFP_W:0]);

    assign c_rd_ready = !rfifo_full;
    wire rfifo_we     = c_rd_valid_ && !rfifo_full;

    always @(posedge clk) begin
        if (rfifo_we) begin
            rfifo_data[rf_wr_ptr[RFP_W-1:0]] <= c_rd_data;
            rfifo_err [rf_wr_ptr[RFP_W-1:0]] <= c_rd_err;
        end
    end
    wire [DATA_WIDTH-1:0] rfifo_rd_data = rfifo_data[rf_rd_ptr[RFP_W-1:0]];
    wire                  rfifo_rd_err  = rfifo_err [rf_rd_ptr[RFP_W-1:0]];

    // ---- R 回收描述符 FIFO（按发射顺序携带 RID/拍数/RLAST/SLVERR）----
    reg [ID_WIDTH-1:0]   rr_id       [0:RRET_DEPTH-1];
    reg [8:0]            rr_beats    [0:RRET_DEPTH-1];
    reg                  rr_last_chk [0:RRET_DEPTH-1];
    reg                  rr_bad      [0:RRET_DEPTH-1];
    reg [3:0]            rr_wr_ptr, rr_rd_ptr;
    wire                 rret_empty = (rr_wr_ptr == rr_rd_ptr);
    wire                 rret_full  = ((rr_wr_ptr - rr_rd_ptr) == RRET_DEPTH[3:0]);

    reg [8:0]            ret_cnt;
    wire [2:0]           rr_head_idx = rr_rd_ptr[2:0];
    wire                 rr_head_bad = rr_bad[rr_head_idx];
    wire [8:0]           rr_head_bts = rr_beats[rr_head_idx];
    wire                 rr_head_lst = rr_last_chk[rr_head_idx];

    assign rvalid = !rret_empty && (rr_head_bad || !rfifo_empty);
    assign rid    = rr_id[rr_head_idx];
    assign rdata  = rr_head_bad ? {DATA_WIDTH{1'b0}} : rfifo_rd_data;
    assign rresp  = rr_head_bad ? RESP_SLVERR : (rfifo_rd_err ? RESP_SLVERR : RESP_OKAY);
    assign rlast  = rvalid && rr_head_lst && (ret_cnt == (rr_head_bts - 9'd1));

    // ---- 跨层 RAW / WAR 无死锁保序判定（基于接受顺序号）----
    reg [3:0] awq_active_mask;
    reg [3:0] arq_active_mask;
    integer   hi;
    reg       raw_hold;
    reg       war_hold;

    wire [1:0] iss_ar_slot = ar_iss_ptr[1:0];

    always @(*) begin
        awq_active_mask = 4'b0000;
        for (hi = 0; hi < AWQ_DEPTH; hi = hi + 1) begin
            if (hi[2:0] < aw_used)
                awq_active_mask[(aw_out_ptr[1:0] + hi[1:0]) & 2'd3] = 1'b1;
        end
        arq_active_mask = 4'b0000;
        for (hi = 0; hi < ARQ_DEPTH; hi = hi + 1) begin
            if (hi[2:0] < ar_used)
                arq_active_mask[(ar_iss_ptr[1:0] + hi[1:0]) & 2'd3] = 1'b1;
        end

        // RAW：当前待发 AR 若比某个仍有未推入 core 写段的 AW 更年轻且区间重叠，则等待写段推入 core
        raw_hold = 1'b0;
        if ((EN_HAZARD_BARRIER != 0) && (ar_used != 3'd0)) begin
            for (hi = 0; hi < AWQ_DEPTH; hi = hi + 1) begin
                if (awq_active_mask[hi] && !awq_bad[hi] &&
                    (!awq_col_done[hi] || (awq_segs_unpushed[hi] != 10'd0)) &&
                    f_is_older(awq_seq[hi], arq_seq[iss_ar_slot]) &&
                    f_iv_overlap(awq_iv_s[hi], awq_iv_e[hi], arq_iv_s[iss_ar_slot], arq_iv_e[iss_ar_slot])) begin
                    raw_hold = 1'b1;
                end
            end
        end

        // WAR：当前待推写段若比某个尚未全部登记进 core 的 AR 更年轻且区间重叠，则等待 AR 登记完成
        // （不依赖 RREADY 排空，彻底消除 RREADY 反压引发的跨通道死锁）
        war_hold = 1'b0;
        if ((EN_HAZARD_BARRIER != 0) && !seg_empty) begin
            for (hi = 0; hi < ARQ_DEPTH; hi = hi + 1) begin
                if (arq_active_mask[hi] && arq_ok[hi] &&
                    f_is_older(arq_seq[hi], awq_seq[seg_head_aw]) &&
                    f_iv_overlap(arq_iv_s[hi], arq_iv_e[hi], awq_iv_s[seg_head_aw], awq_iv_e[seg_head_aw])) begin
                    war_hold = 1'b1;
                end
            end
        end
    end

    //================================================================-- 写通道时序逻辑
    integer wi;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_wr_ptr      <= 3'd0;
            aw_col_ptr     <= 3'd0;
            aw_ret_ptr     <= 3'd0;
            aw_out_ptr     <= 3'd0;
            bid            <= {ID_WIDTH{1'b0}};
            bresp          <= RESP_OKAY;
            bvalid         <= 1'b0;
            wd_wr_ptr      <= {(WDP_W+1){1'b0}};
            wd_rd_ptr      <= {(WDP_W+1){1'b0}};
            seg_wr_ptr     <= 5'd0;
            seg_rd_ptr     <= 5'd0;
            inf_wr_ptr     <= 3'd0;
            inf_rd_ptr     <= 3'd0;
            col_loaded     <= 1'b0;
            col_addr       <= {ADDR_WIDTH{1'b0}};
            col_size       <= 3'd2;
            col_is_wrap    <= 1'b0;
            col_wbase      <= {ADDR_WIDTH{1'b0}};
            col_wend       <= {(ADDR_WIDTH+1){1'b0}};
            col_beats_left <= 9'd0;
            col_bad        <= 1'b0;
            run_addr       <= {ADDR_WIDTH{1'b0}};
            run_len        <= {LEN_W{1'b0}};
            pend_valid     <= 1'b0;
            pend_data      <= {DATA_WIDTH{1'b0}};
            pend_strb      <= 4'd0;
            pend_wbase     <= {ADDR_WIDTH{1'b0}};
            pend_last      <= 1'b0;
            split_pend     <= 1'b0;
            split_addr     <= {ADDR_WIDTH{1'b0}};
            split_len      <= {LEN_W{1'b0}};
            split_data     <= {DATA_WIDTH{1'b0}};
            split_last     <= 1'b0;
            push_active    <= 1'b0;
            push_cur_len   <= {LEN_W{1'b0}};
            push_aw_slot   <= 2'd0;
            push_cnt       <= 8'd0;
            c_wr_valid     <= 1'b0;
            c_wr_addr      <= {ADDR_WIDTH{1'b0}};
            c_wr_len       <= {LEN_W{1'b0}};
            c_wr_data      <= {DATA_WIDTH{1'b0}};
            for (wi = 0; wi < AWQ_DEPTH; wi = wi + 1) begin
                awq_id[wi]            <= {ID_WIDTH{1'b0}};
                awq_addr[wi]          <= {ADDR_WIDTH{1'b0}};
                awq_len[wi]           <= 8'd0;
                awq_size[wi]          <= 3'd2;
                awq_is_wrap[wi]       <= 1'b0;
                awq_wbase[wi]         <= {ADDR_WIDTH{1'b0}};
                awq_wend[wi]          <= {(ADDR_WIDTH+1){1'b0}};
                awq_iv_s[wi]          <= {(ADDR_WIDTH+1){1'b0}};
                awq_iv_e[wi]          <= {(ADDR_WIDTH+1){1'b0}};
                awq_seq[wi]           <= 5'd0;
                awq_bad[wi]           <= 1'b0;
                awq_err[wi]           <= 1'b0;
                awq_col_done[wi]      <= 1'b0;
                awq_segs_rem[wi]      <= 10'd0;
                awq_segs_unpushed[wi] <= 10'd0;
            end
        end else begin
            // ---- 1. 接受新 AW ----
            if (aw_fire) begin
                awq_id[aw_wr_ptr[1:0]]            <= awid;
                awq_addr[aw_wr_ptr[1:0]]          <= awaddr;
                awq_len[aw_wr_ptr[1:0]]           <= awlen;
                awq_size[aw_wr_ptr[1:0]]          <= awsize;
                awq_is_wrap[aw_wr_ptr[1:0]]       <= aw_is_wrap_w;
                awq_wbase[aw_wr_ptr[1:0]]         <= aw_wrap_base_w;
                awq_wend[aw_wr_ptr[1:0]]          <= aw_wrap_end_w;
                awq_iv_s[aw_wr_ptr[1:0]]          <= aw_is_wrap_w
                                                     ? {1'b0, {aw_wrap_base_w[ADDR_WIDTH-1:2], 2'b00}}
                                                     : {1'b0, {awaddr[ADDR_WIDTH-1:2], 2'b00}};
                awq_iv_e[aw_wr_ptr[1:0]]          <= f_ceil_word(aw_end_w);
                awq_seq[aw_wr_ptr[1:0]]           <= tx_seq;
                awq_bad[aw_wr_ptr[1:0]]           <= !aw_ok_w;
                awq_err[aw_wr_ptr[1:0]]           <= 1'b0;
                awq_col_done[aw_wr_ptr[1:0]]      <= 1'b0;
                awq_segs_rem[aw_wr_ptr[1:0]]      <= 10'd0;
                awq_segs_unpushed[aw_wr_ptr[1:0]] <= 10'd0;
                aw_wr_ptr                         <= aw_wr_ptr + 3'd1;
            end

            // ---- 2. W 收集器：加载 / 收集 / 拆段 ----
            wd_wr_ptr <= wd_wr_next;

            if (seg_enq_v) begin
                seg_addr[seg_wr_ptr[3:0]]    <= seg_enq_addr;
                seg_len[seg_wr_ptr[3:0]]     <= seg_enq_len;
                seg_aw_slot[seg_wr_ptr[3:0]] <= col_slot;
                seg_wr_ptr                   <= seg_wr_ptr + 5'd1;
            end

            if (!col_loaded) begin
                if (aw_col_ptr != aw_wr_ptr) begin
                    col_loaded     <= 1'b1;
                    col_addr       <= awq_addr[col_slot];
                    col_size       <= awq_size[col_slot];
                    col_is_wrap    <= awq_is_wrap[col_slot];
                    col_wbase      <= awq_wbase[col_slot];
                    col_wend       <= awq_wend[col_slot];
                    col_beats_left <= {1'b0, awq_len[col_slot]} + 9'd1;
                    col_bad        <= awq_bad[col_slot];
                    run_len        <= {LEN_W{1'b0}};
                end
            end else begin
                if (col_set_bad)
                    awq_bad[col_slot] <= 1'b1;

                if (col_bad) begin
                    if (wvalid && wready) begin
                        col_beats_left <= col_beats_left - 9'd1;
                    end
                end else if (split_pend) begin
                    if (!seg_full && !wd_full)
                        split_pend <= 1'b0;
                end else if (pend_valid) begin
                    if (!sp_h0) begin
                        pend_valid <= 1'b0;
                    end else if (!seg_full && !wd_full) begin
                        pend_valid <= 1'b0;
                        if (sp_h1) begin
                            split_pend <= 1'b1;
                            split_addr <= pend_wbase + {{(ADDR_WIDTH-2){1'b0}}, sp_s1};
                            split_len  <= {{(LEN_W-3){1'b0}}, sp_l1};
                            split_data <= sp_d1;
                            split_last <= pend_last;
                        end
                    end
                end else if (wvalid && wready) begin
                    if (((col_beats_left > 9'd1) && wlast) || ((col_beats_left == 9'd1) && !wlast)) begin
                        run_len <= {LEN_W{1'b0}};
                    end else if (is_fast_w) begin
                        if (fast_close) begin
                            run_len <= {LEN_W{1'b0}};
                        end else begin
                            run_addr <= fast_naddr;
                            run_len  <= fast_nlen;
                        end
                        col_addr       <= f_next_addr(col_addr, col_size, col_is_wrap, col_wbase, col_wend);
                        col_beats_left <= col_beats_left - 9'd1;
                    end else if (run_len != {LEN_W{1'b0}}) begin
                        run_len        <= {LEN_W{1'b0}};
                        pend_valid     <= 1'b1;
                        pend_data      <= wdata;
                        pend_strb      <= wstrb_eff;
                        pend_wbase     <= col_wbase_w;
                        pend_last      <= (col_beats_left == 9'd1);
                        col_addr       <= f_next_addr(col_addr, col_size, col_is_wrap, col_wbase, col_wend);
                        col_beats_left <= col_beats_left - 9'd1;
                    end else begin
                        if (sp_h0 && sp_h1) begin
                            split_pend <= 1'b1;
                            split_addr <= col_wbase_w + {{(ADDR_WIDTH-2){1'b0}}, sp_s1};
                            split_len  <= {{(LEN_W-3){1'b0}}, sp_l1};
                            split_data <= sp_d1;
                            split_last <= (col_beats_left == 9'd1);
                        end
                        col_addr       <= f_next_addr(col_addr, col_size, col_is_wrap, col_wbase, col_wend);
                        col_beats_left <= col_beats_left - 9'd1;
                    end
                end

                if (col_finish_now) begin
                    awq_col_done[col_slot] <= 1'b1;
                    col_loaded             <= 1'b0;
                    aw_col_ptr             <= aw_col_ptr + 3'd1;
                end
            end

            // ---- 3. Core 写推送器 ----
            if (!push_active) begin
                if (!seg_empty && c_wr_ready && !war_hold) begin
                    c_wr_addr    <= seg_addr[seg_rd_ptr[3:0]];
                    c_wr_len     <= seg_len[seg_rd_ptr[3:0]];
                    c_wr_data    <= wdata_ram_rd;
                    c_wr_valid   <= 1'b1;
                    wd_rd_ptr    <= wd_rd_ptr + {{WDP_W{1'b0}}, 1'b1};
                    push_cur_len <= seg_len[seg_rd_ptr[3:0]];
                    push_aw_slot <= seg_head_aw;
                    push_cnt     <= 8'd1;
                    push_active  <= 1'b1;
                end
            end else if (c_wr_ready) begin
                if (({1'b0, push_cnt} * BPB) >= {1'b0, push_cur_len}) begin
                    c_wr_valid               <= 1'b0;
                    seg_rd_ptr               <= seg_rd_ptr + 5'd1;
                    push_active              <= 1'b0;
                    inf_aw_slot[inf_wr_ptr[1:0]] <= push_aw_slot;
                    inf_wr_ptr               <= inf_wr_ptr + 3'd1;
                end else begin
                    c_wr_data  <= wdata_ram_rd;
                    wd_rd_ptr  <= wd_rd_ptr + {{WDP_W{1'b0}}, 1'b1};
                    c_wr_valid <= 1'b1;
                    push_cnt   <= push_cnt + 8'd1;
                end
            end

            // ---- 4. 每 AW 写段计数（入队 / 推完 / PHY 完成）无竞争同步更新 ----
            if (c_wr_done) begin
                inf_rd_ptr <= inf_rd_ptr + 3'd1;
                if (c_wr_err)
                    awq_err[done_aw_slot] <= 1'b1;
            end

            for (wi = 0; wi < AWQ_DEPTH; wi = wi + 1) begin
                if (!(aw_fire && (aw_wr_ptr[1:0] == wi[1:0]))) begin
                    awq_segs_rem[wi] <= awq_segs_rem[wi]
                                        + ((seg_enq_v && (col_slot == wi[1:0])) ? 10'd1 : 10'd0)
                                        - ((c_wr_done && (done_aw_slot == wi[1:0])) ? 10'd1 : 10'd0);
                    awq_segs_unpushed[wi] <= awq_segs_unpushed[wi]
                                             + ((seg_enq_v && (col_slot == wi[1:0])) ? 10'd1 : 10'd0)
                                             - ((w_push_fin && (push_aw_slot == wi[1:0])) ? 10'd1 : 10'd0);
                end
            end

            // ---- 5. 保守 B 回收与寄存输出（保持 bresp/bid 稳定）----
            if ((aw_ret_ptr != aw_wr_ptr) &&
                awq_col_done[aw_ret_ptr[1:0]] &&
                (awq_segs_rem[aw_ret_ptr[1:0]] == 10'd0)) begin
                aw_ret_ptr <= aw_ret_ptr + 3'd1;
            end

            if (!bvalid) begin
                if (aw_out_ptr != aw_ret_ptr) begin
                    bvalid <= 1'b1;
                    bid    <= awq_id[aw_out_ptr[1:0]];
                    bresp  <= (awq_bad[aw_out_ptr[1:0]] || awq_err[aw_out_ptr[1:0]]) ? RESP_SLVERR : RESP_OKAY;
                end
            end else if (bready) begin
                aw_out_ptr <= aw_out_ptr + 3'd1;
                if ((aw_out_ptr + 3'd1) != aw_ret_ptr) begin
                    bvalid <= 1'b1;
                    bid    <= awq_id[aw_out_ptr[1:0] + 2'd1];
                    bresp  <= (awq_bad[aw_out_ptr[1:0] + 2'd1] || awq_err[aw_out_ptr[1:0] + 2'd1]) ? RESP_SLVERR : RESP_OKAY;
                end else begin
                    bvalid <= 1'b0;
                end
            end
        end
    end

    //================================================================-- 读通道时序逻辑
    reg                  iss_loaded;
    reg [ID_WIDTH-1:0]   iss_id;
    reg [ADDR_WIDTH-1:0] iss_addr;
    reg [2:0]            iss_size;
    reg                  iss_is_wrap;
    reg [ADDR_WIDTH-1:0] iss_wbase;
    reg [ADDR_WIDTH:0]   iss_wend;
    reg [8:0]            iss_rem;
    reg [8:0]            iss_chunk_beats;
    reg                  iss_chunk_fast;

    wire                  iss_fast_now    = (iss_size == 3'd2) && (iss_addr[1:0] == 2'b00);
    wire [ADDR_WIDTH:0]   r_bytes_to_wrap = iss_wend - {1'b0, iss_addr};
    wire [8:0]            r_beats_to_wrap = (r_bytes_to_wrap[ADDR_WIDTH:2] > {{(ADDR_WIDTH-10){1'b0}}, 9'd256})
                                            ? 9'd256 : r_bytes_to_wrap[10:2];
    wire [8:0]            fast_chunk_lim1 = (iss_rem > WPW[8:0]) ? WPW[8:0] : iss_rem;
    wire [8:0]            fast_chunk_bts  = (iss_is_wrap && (fast_chunk_lim1 > r_beats_to_wrap))
                                            ? r_beats_to_wrap : fast_chunk_lim1;
    wire [ADDR_WIDTH:0]   r_next_fast_ext = {1'b0, iss_addr} + {{(ADDR_WIDTH-10){1'b0}}, iss_chunk_beats, 2'b00};

    integer ri;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ar_wr_ptr       <= 3'd0;
            ar_iss_ptr      <= 3'd0;
            rf_wr_ptr       <= {(RFP_W+1){1'b0}};
            rf_rd_ptr       <= {(RFP_W+1){1'b0}};
            rr_wr_ptr       <= 4'd0;
            rr_rd_ptr       <= 4'd0;
            ret_cnt         <= 9'd0;
            iss_loaded      <= 1'b0;
            iss_id          <= {ID_WIDTH{1'b0}};
            iss_addr        <= {ADDR_WIDTH{1'b0}};
            iss_size        <= 3'd2;
            iss_is_wrap     <= 1'b0;
            iss_wbase       <= {ADDR_WIDTH{1'b0}};
            iss_wend        <= {(ADDR_WIDTH+1){1'b0}};
            iss_rem         <= 9'd0;
            iss_chunk_beats <= 9'd0;
            iss_chunk_fast  <= 1'b1;
            c_rd_req        <= 1'b0;
            c_rd_addr_r     <= {ADDR_WIDTH{1'b0}};
            c_rd_len_r      <= {LEN_W{1'b0}};
            for (ri = 0; ri < ARQ_DEPTH; ri = ri + 1) begin
                arq_id[ri]      <= {ID_WIDTH{1'b0}};
                arq_addr[ri]    <= {ADDR_WIDTH{1'b0}};
                arq_len[ri]     <= 8'd0;
                arq_size[ri]    <= 3'd2;
                arq_is_wrap[ri] <= 1'b0;
                arq_wbase[ri]   <= {ADDR_WIDTH{1'b0}};
                arq_wend[ri]    <= {(ADDR_WIDTH+1){1'b0}};
                arq_iv_s[ri]    <= {(ADDR_WIDTH+1){1'b0}};
                arq_iv_e[ri]    <= {(ADDR_WIDTH+1){1'b0}};
                arq_seq[ri]     <= 5'd0;
                arq_ok[ri]      <= 1'b0;
            end
            for (ri = 0; ri < RRET_DEPTH; ri = ri + 1) begin
                rr_id[ri]       <= {ID_WIDTH{1'b0}};
                rr_beats[ri]    <= 9'd0;
                rr_last_chk[ri] <= 1'b0;
                rr_bad[ri]      <= 1'b0;
            end
        end else begin
            // ---- 1. 接受新 AR（支持多笔 AR 流水，不等待前笔 RFIFO 排空）----
            if (ar_fire) begin
                arq_id[ar_wr_ptr[1:0]]      <= arid;
                arq_addr[ar_wr_ptr[1:0]]    <= araddr;
                arq_len[ar_wr_ptr[1:0]]     <= arlen;
                arq_size[ar_wr_ptr[1:0]]    <= arsize;
                arq_is_wrap[ar_wr_ptr[1:0]] <= ar_is_wrap_w;
                arq_wbase[ar_wr_ptr[1:0]]   <= ar_wrap_base_w;
                arq_wend[ar_wr_ptr[1:0]]    <= ar_wrap_end_w;
                arq_iv_s[ar_wr_ptr[1:0]]    <= ar_is_wrap_w
                                               ? {1'b0, {ar_wrap_base_w[ADDR_WIDTH-1:2], 2'b00}}
                                               : {1'b0, {araddr[ADDR_WIDTH-1:2], 2'b00}};
                arq_iv_e[ar_wr_ptr[1:0]]    <= f_ceil_word(ar_end_w);
                arq_seq[ar_wr_ptr[1:0]]     <= aw_fire ? (tx_seq + 5'd1) : tx_seq;
                arq_ok[ar_wr_ptr[1:0]]      <= ar_ok_w;
                ar_wr_ptr                   <= ar_wr_ptr + 3'd1;
            end

            // ---- 2. RFIFO 写入（core 流出）----
            if (rfifo_we) begin
                rf_wr_ptr <= rf_wr_ptr + {{RFP_W{1'b0}}, 1'b1};
            end

            // ---- 3. 读请求发射器（rd_accept 后立即发射下一段，喂满 core 双读槽）----
            if (c_rd_req) begin
                if (c_rd_accept_) begin
                    c_rd_req                     <= 1'b0;
                    rr_id[rr_wr_ptr[2:0]]        <= iss_id;
                    rr_beats[rr_wr_ptr[2:0]]     <= iss_chunk_beats;
                    rr_last_chk[rr_wr_ptr[2:0]]  <= (iss_rem == iss_chunk_beats);
                    rr_bad[rr_wr_ptr[2:0]]       <= 1'b0;
                    rr_wr_ptr                    <= rr_wr_ptr + 4'd1;

                    if (iss_rem == iss_chunk_beats) begin
                        iss_loaded <= 1'b0;
                        ar_iss_ptr <= ar_iss_ptr + 3'd1;
                    end else begin
                        if (iss_chunk_fast)
                            iss_addr <= (iss_is_wrap && (r_next_fast_ext == iss_wend))
                                        ? iss_wbase : r_next_fast_ext[ADDR_WIDTH-1:0];
                        else
                            iss_addr <= f_next_addr(iss_addr, iss_size, iss_is_wrap, iss_wbase, iss_wend);
                        iss_rem <= iss_rem - iss_chunk_beats;
                    end
                end
            end else if (!iss_loaded) begin
                if (ar_iss_ptr != ar_wr_ptr) begin
                    if (!arq_ok[iss_ar_slot]) begin
                        if (!rret_full) begin
                            rr_id[rr_wr_ptr[2:0]]       <= arq_id[iss_ar_slot];
                            rr_beats[rr_wr_ptr[2:0]]    <= {1'b0, arq_len[iss_ar_slot]} + 9'd1;
                            rr_last_chk[rr_wr_ptr[2:0]] <= 1'b1;
                            rr_bad[rr_wr_ptr[2:0]]      <= 1'b1;
                            rr_wr_ptr                   <= rr_wr_ptr + 4'd1;
                            ar_iss_ptr                  <= ar_iss_ptr + 3'd1;
                        end
                    end else begin
                        iss_loaded  <= 1'b1;
                        iss_id      <= arq_id[iss_ar_slot];
                        iss_addr    <= arq_addr[iss_ar_slot];
                        iss_size    <= arq_size[iss_ar_slot];
                        iss_is_wrap <= arq_is_wrap[iss_ar_slot];
                        iss_wbase   <= arq_wbase[iss_ar_slot];
                        iss_wend    <= arq_wend[iss_ar_slot];
                        iss_rem     <= {1'b0, arq_len[iss_ar_slot]} + 9'd1;
                    end
                end
            end else begin
                if (!raw_hold && !rret_full) begin
                    if (iss_fast_now) begin
                        iss_chunk_beats <= fast_chunk_bts;
                        iss_chunk_fast  <= 1'b1;
                        c_rd_addr_r     <= iss_addr;
                        c_rd_len_r      <= fast_chunk_bts[LEN_W-1:0] << BPS;
                    end else begin
                        iss_chunk_beats <= 9'd1;
                        iss_chunk_fast  <= 1'b0;
                        c_rd_addr_r     <= {iss_addr[ADDR_WIDTH-1:2], 2'b00};
                        c_rd_len_r      <= BPB[LEN_W-1:0];
                    end
                    c_rd_req <= 1'b1;
                end
            end

            // ---- 4. AXI R 通道按序回收输出 ----
            if (rvalid && rready) begin
                if (!rr_head_bad)
                    rf_rd_ptr <= rf_rd_ptr + {{RFP_W{1'b0}}, 1'b1};
                if (ret_cnt == (rr_head_bts - 9'd1)) begin
                    ret_cnt   <= 9'd0;
                    rr_rd_ptr <= rr_rd_ptr + 4'd1;
                end else begin
                    ret_cnt   <= ret_cnt + 9'd1;
                end
            end
        end
    end

endmodule
