`timescale 1ns / 1ps
//=============================================================================================
// psram_axi4_wrap : AXI4 全双工存储端口封装（v2.0 轻量软核主存版）
//
// AXI4 从机 -> psram_ctrl_core（可变长度 native 端口）：
//  · 支持突发：INCR（2'b01），支持全宽突发、单拍 8/16/32-bit 窄访问、合法非对齐及多拍窄 INCR；
//    WRAP/FIXED、非法 AxSIZE(>2)、越界/踩入保留区：不访问 core，规范返回 SLVERR
//  · 严格遵循 AXI4 字节车道语义（bus-aligned base + lane），修复 v1 非对齐/窄传输地址错误
//  · 保守写响应：BVALID 在整笔写段全部经 PHY 完成后给出，并汇总传播 PHY txn_err 至 BRESP
//  · 跨层 RAW/WAR 一致性：EN_HAZARD_BARRIER=1 时对重叠写/读区间门控，配合 core ACCEPT_ORDER
//  · rd_req 保持至 rd_accept；WLAST 提前/缺失均检测并回 SLVERR；锁定 DATA_WIDTH=32
//=============================================================================================

module psram_axi4_wrap #(
    parameter integer DATA_WIDTH        = 32,                       // 当前实现锁定 32-bit
    parameter integer ADDR_WIDTH        = 23,                       // PSRAM 字节地址宽度（默认 8 MiB）
    parameter integer USER_ADDR_LIMIT   = (1 << ADDR_WIDTH) - 1024, // 用户可访问上限（默认留末尾 1 KB 保留区）
    parameter integer ID_WIDTH          = 4,
    parameter integer BURST_BYTES       = 32,                       // core 单笔最大字节数（4 的倍数）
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
    output reg  [ID_WIDTH-1:0]         rid,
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

    localparam integer BPB   = DATA_WIDTH / 8;       // 4
    localparam integer BPS   = 2;                    // log2(4)
    localparam integer LEN_W = $clog2(BURST_BYTES + 1);
    localparam [LEN_W-1:0] BB_W = BURST_BYTES[LEN_W-1:0];
    localparam [ADDR_WIDTH:0] USER_LIMIT_W = USER_ADDR_LIMIT[ADDR_WIDTH:0];

    localparam [1:0] RESP_OKAY   = 2'b00;
    localparam [1:0] RESP_SLVERR = 2'b10;
    localparam [1:0] BURST_INCR  = 2'b01;
    localparam [1:0] BURST_WRAP  = 2'b10;

    initial begin
        if (DATA_WIDTH != 32) begin
            $display("FATAL: psram_axi4_wrap v2 currently requires DATA_WIDTH=32 (got %0d)", DATA_WIDTH);
            $finish;
        end
    end

    // AXI4 地址对齐、WRAP 边界与下一拍地址计算（AW+1 位防回绕）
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

    function [3:0] f_lane_mask(input [1:0] lane, input [2:0] sz);
        begin
            case (sz)
                3'd0:    f_lane_mask = 4'b0001 << lane;
                3'd1:    f_lane_mask = lane[1] ? 4'b1100 : 4'b0011;
                default: f_lane_mask = 4'b1111;
            endcase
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

    //================================================================-- 跨通道状态与重叠区间判定
    localparam [2:0] W_ACCEPT    = 3'd0,
                     W_DATA      = 3'd1,
                     W_PUSH      = 3'd2,
                     W_WAIT_DONE = 3'd3,
                     W_BRESP     = 3'd4,
                     W_BAD       = 3'd5;
    reg [2:0] wst;

    localparam [2:0] R_ACCEPT  = 3'd0,
                     R_CHECK   = 3'd1,
                     R_REQ     = 3'd2,
                     R_WAITA   = 3'd3,
                     R_COLLECT = 3'd4,
                     R_BAD     = 3'd5;
    reg [2:0] rd_st;

    reg [ADDR_WIDTH:0] aw_iv_start_r, aw_iv_end_r;
    reg [ADDR_WIDTH:0] ar_iv_start_r, ar_iv_end_r;

    wire wr_rd_overlap  = (aw_iv_start_r < ar_iv_end_r) && (ar_iv_start_r < aw_iv_end_r);
    wire wr_unpushed    = (wst == W_DATA) || (wst == W_PUSH);
    wire rd_in_progress = (rd_st == R_REQ) || (rd_st == R_WAITA) || (rd_st == R_COLLECT);
    wire raw_hold       = (EN_HAZARD_BARRIER != 0) && wr_unpushed    && wr_rd_overlap;
    wire war_hold       = (EN_HAZARD_BARRIER != 0) && rd_in_progress && wr_rd_overlap;

    //================================================================-- 写通道
    localparam integer QDEPTH = 8;
    localparam integer WPW    = BURST_BYTES / BPB;

    reg [ID_WIDTH-1:0]   awid_q;
    reg [1:0]            awresp_q;
    reg [ADDR_WIDTH-1:0] awaddr_q;
    reg [2:0]            awsize_q;
    reg                  aw_is_wrap_q;
    reg [ADDR_WIDTH-1:0] aw_wrap_base_q;
    reg [ADDR_WIDTH:0]   aw_wrap_end_q;
    reg [8:0]            awbeats_left;

    reg [ADDR_WIDTH-1:0] q_addr  [0:QDEPTH-1];
    reg [LEN_W-1:0]      q_len   [0:QDEPTH-1];
    reg [DATA_WIDTH-1:0] q_word  [0:QDEPTH-1][0:WPW-1];
    reg [3:0]            qcnt, qh, qw;

    reg [7:0]            run_buf [0:BURST_BYTES-1];
    reg [LEN_W-1:0]      run_len;
    reg [ADDR_WIDTH-1:0] run_addr;

    reg [7:0]            push_cnt;
    reg                  push_active;
    reg [LEN_W-1:0]      cur_len;
    reg                  final_push;
    reg [1:0]            wr_inflight;
    reg                  wr_err_acc;

    reg [LEN_W-1:0]      rl;
    reg [ADDR_WIDTH-1:0] ra;
    reg [DATA_WIDTH-1:0] gw;
    reg [2:0]            gs;
    reg [3:0]            qi;
    integer              gi, k;

    function [DATA_WIDTH-1:0] word_of(input integer idx);
        integer g;
        begin
            for (g = 0; g < BPB; g = g + 1)
                word_of[8*g +: 8] = run_buf[idx*BPB + g];
        end
    endfunction

    wire                  aw_is_wrap_w   = (awburst == BURST_WRAP);
    wire [ADDR_WIDTH-1:0] aw_wrap_base_w = f_wrap_base(awaddr, awlen, awsize);
    wire [ADDR_WIDTH:0]   aw_wrap_end_w  = f_wrap_end(awaddr, awlen, awsize);
    wire [ADDR_WIDTH:0]   aw_end_w       = aw_is_wrap_w ? aw_wrap_end_w : f_burst_end_addr(awaddr, awlen, awsize);
    wire                  aw_ok_w        = (awsize <= 3'd2) && (aw_end_w <= USER_LIMIT_W) &&
                                           ((awburst == BURST_INCR) ||
                                            (aw_is_wrap_w && f_is_wrap_len(awlen) && f_is_aligned(awaddr, awsize)));
    wire [ADDR_WIDTH-1:0] w_word_base    = {awaddr_q[ADDR_WIDTH-1:2], 2'b00};
    wire [3:0]            wstrb_eff      = wstrb & f_lane_mask(awaddr_q[1:0], awsize_q);
    wire                  w_push_fin     = (wst == W_PUSH) && push_active && c_wr_ready && ((push_cnt * BPB) >= cur_len);

    assign awready = (wst == W_ACCEPT) && init_done;
    assign wready  = (wst == W_BAD) || ((wst == W_DATA) && (qcnt <= QDEPTH - 4));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wst            <= W_ACCEPT;
            bid            <= {ID_WIDTH{1'b0}};
            bresp          <= RESP_OKAY;
            bvalid         <= 1'b0;
            awid_q         <= {ID_WIDTH{1'b0}};
            awaddr_q       <= {ADDR_WIDTH{1'b0}};
            awsize_q       <= 3'd2;
            aw_is_wrap_q   <= 1'b0;
            aw_wrap_base_q <= {ADDR_WIDTH{1'b0}};
            aw_wrap_end_q  <= {(ADDR_WIDTH+1){1'b0}};
            awbeats_left   <= 9'd0;
            awresp_q       <= RESP_OKAY;
            aw_iv_start_r  <= {(ADDR_WIDTH+1){1'b0}};
            aw_iv_end_r    <= {(ADDR_WIDTH+1){1'b0}};
            qcnt           <= 4'd0; qh <= 4'd0; qw <= 4'd0;
            run_len        <= {LEN_W{1'b0}};
            run_addr       <= {ADDR_WIDTH{1'b0}};
            final_push     <= 1'b0;
            push_cnt       <= 8'd0;
            push_active    <= 1'b0;
            cur_len        <= {LEN_W{1'b0}};
            wr_inflight    <= 2'd0;
            wr_err_acc     <= 1'b0;
            c_wr_valid     <= 1'b0;
            c_wr_data      <= {DATA_WIDTH{1'b0}};
            c_wr_addr      <= {ADDR_WIDTH{1'b0}};
            c_wr_len       <= {LEN_W{1'b0}};
        end else begin
            // 跟踪 core 在飞写段计数与 PHY 错误累计
            if (w_push_fin && !c_wr_done)
                wr_inflight <= wr_inflight + 2'd1;
            else if (!w_push_fin && c_wr_done && (wr_inflight != 2'd0))
                wr_inflight <= wr_inflight - 2'd1;

            if (c_wr_done && c_wr_err)
                wr_err_acc <= 1'b1;

            case (wst)
                W_ACCEPT: begin
                    run_len <= {LEN_W{1'b0}};
                    if (awvalid && init_done) begin
                        awid_q         <= awid;
                        awaddr_q       <= awaddr;
                        awsize_q       <= awsize;
                        aw_is_wrap_q   <= aw_is_wrap_w;
                        aw_wrap_base_q <= aw_wrap_base_w;
                        aw_wrap_end_q  <= aw_wrap_end_w;
                        awbeats_left   <= {1'b0, awlen} + 9'd1;
                        aw_iv_start_r  <= aw_is_wrap_w
                                          ? {1'b0, {aw_wrap_base_w[ADDR_WIDTH-1:2], 2'b00}}
                                          : {1'b0, {awaddr[ADDR_WIDTH-1:2], 2'b00}};
                        aw_iv_end_r    <= f_ceil_word(aw_end_w);
                        awresp_q       <= aw_ok_w ? RESP_OKAY : RESP_SLVERR;
                        wr_err_acc     <= 1'b0;
                        final_push     <= 1'b0;
                        qcnt           <= 4'd0; qh <= 4'd0; qw <= 4'd0;
                        wst            <= aw_ok_w ? W_DATA : W_BAD;
                    end
                end

                W_DATA: begin
                    if (wvalid && (qcnt <= QDEPTH - 4)) begin
                        if ((awbeats_left > 9'd1) && wlast) begin
                            // WLAST 提前到达：协议违例，回 SLVERR 并停止继续收 W
                            awresp_q   <= RESP_SLVERR;
                            run_len    <= {LEN_W{1'b0}};
                            qcnt       <= 4'd0; qh <= 4'd0; qw <= 4'd0;
                            final_push <= 1'b1;
                            wst        <= W_WAIT_DONE;
                        end else if ((awbeats_left == 9'd1) && !wlast) begin
                            // 末拍缺失 WLAST：协议违例，直接回 SLVERR 避免挂死
                            awresp_q   <= RESP_SLVERR;
                            run_len    <= {LEN_W{1'b0}};
                            qcnt       <= 4'd0; qh <= 4'd0; qw <= 4'd0;
                            final_push <= 1'b1;
                            wst        <= W_WAIT_DONE;
                        end else begin
                            rl = run_len;
                            ra = run_addr;
                            qi = qw;

                            // 仅字对齐 + 全宽 + 全 strb 走连续合并快路径；地址不连续（含 WRAP 回绕）先 flush
                            if ((&wstrb_eff) && (awsize_q == 3'd2) && (awaddr_q[1:0] == 2'b00)) begin
                                if ((rl != 0) && ({1'b0, w_word_base} != ({1'b0, ra} + {{(ADDR_WIDTH+1-LEN_W){1'b0}}, rl}))) begin
                                    q_addr[qi[2:0]] <= ra;
                                    q_len [qi[2:0]] <= rl;
                                    for (k = 0; k < WPW; k = k + 1)
                                        q_word[qi[2:0]][k] <= word_of(k);
                                    qi = qi + 1'b1;
                                    rl = 0;
                                end
                                if (rl == 0)
                                    ra = w_word_base;
                                for (gi = 0; gi < BPB; gi = gi + 1)
                                    run_buf[rl + gi] = wdata[8*gi +: 8];
                                rl = rl + BPB;
                                if (rl == BURST_BYTES) begin
                                    q_addr[qi[2:0]] <= ra;
                                    q_len [qi[2:0]] <= BB_W;
                                    for (k = 0; k < WPW; k = k + 1)
                                        q_word[qi[2:0]][k] <= word_of(k);
                                    qi = qi + 1'b1;
                                    rl = 0;
                                    ra = ra + BURST_BYTES;
                                end
                            end else begin
                                // 部分 strb / 窄传输 / 非对齐：先冲 run，再按总线对齐基址 + lane 拆组
                                if (rl != 0) begin
                                    q_addr[qi[2:0]] <= ra;
                                    q_len [qi[2:0]] <= rl;
                                    for (k = 0; k < WPW; k = k + 1)
                                        q_word[qi[2:0]][k] <= word_of(k);
                                    qi = qi + 1'b1;
                                    rl = 0;
                                end
                                gs = 0;
                                gw = {DATA_WIDTH{1'b0}};
                                for (gi = 0; gi < BPB; gi = gi + 1) begin
                                    if (wstrb_eff[gi]) begin
                                        if (gi == 0 || !wstrb_eff[gi-1])
                                            gs = gi;
                                        gw[8*(gi-gs) +: 8] = wdata[8*gi +: 8];
                                        if (gi == BPB-1 || !wstrb_eff[gi+1]) begin
                                            q_addr[qi[2:0]]    <= w_word_base + gs;
                                            q_len [qi[2:0]]    <= (gi - gs + 1);
                                            q_word[qi[2:0]][0] <= gw;
                                            qi = qi + 1'b1;
                                            gw = {DATA_WIDTH{1'b0}};
                                        end
                                    end
                                end
                            end

                            if (awbeats_left == 9'd1) begin
                                final_push <= 1'b1;
                                if (rl != 0) begin
                                    q_addr[qi[2:0]] <= ra;
                                    q_len [qi[2:0]] <= rl;
                                    for (k = 0; k < WPW; k = k + 1)
                                        q_word[qi[2:0]][k] <= word_of(k);
                                    qi = qi + 1'b1;
                                    rl = 0;
                                end
                            end

                            run_len      <= rl;
                            run_addr     <= ra;
                            awaddr_q     <= f_next_addr(awaddr_q, awsize_q, aw_is_wrap_q, aw_wrap_base_q, aw_wrap_end_q);
                            awbeats_left <= awbeats_left - 9'd1;
                            qw           <= qi;
                            qcnt         <= qcnt + (qi - qw);

                            if ((awbeats_left == 9'd1) || ((qcnt + (qi - qw)) > QDEPTH - 4))
                                wst <= W_PUSH;
                        end
                    end else if (qcnt > QDEPTH - 4) begin
                        wst <= W_PUSH;
                    end
                end

                W_PUSH: begin
                    if (!push_active) begin
                        if ((qcnt == 4'd0) && final_push) begin
                            wst <= W_WAIT_DONE;
                        end else if ((qcnt != 4'd0) && c_wr_ready && !war_hold) begin
                            c_wr_addr   <= q_addr[qh[2:0]];
                            c_wr_len    <= q_len[qh[2:0]];
                            c_wr_data   <= q_word[qh[2:0]][0];
                            c_wr_valid  <= 1'b1;
                            cur_len     <= q_len[qh[2:0]];
                            push_cnt    <= 8'd1;
                            push_active <= 1'b1;
                        end
                    end else if (c_wr_ready) begin
                        if ((push_cnt * BPB) >= cur_len) begin
                            c_wr_valid  <= 1'b0;
                            qh          <= qh + 1'b1;
                            qcnt        <= qcnt - 1'b1;
                            push_active <= 1'b0;
                            if (final_push && (qcnt == 4'd1))
                                wst <= W_WAIT_DONE;
                            else if (qcnt != 4'd1)
                                wst <= W_PUSH;
                            else
                                wst <= W_DATA;
                        end else begin
                            c_wr_data  <= q_word[qh[2:0]][push_cnt];
                            c_wr_valid <= 1'b1;
                            push_cnt   <= push_cnt + 1'b1;
                        end
                    end
                end

                W_WAIT_DONE: begin
                    // 等所有已提交写段经 PHY 实际完成后再给保守 B 响应
                    if (wr_inflight == 2'd0) begin
                        bid    <= awid_q;
                        bresp  <= ((awresp_q != RESP_OKAY) || wr_err_acc) ? RESP_SLVERR : RESP_OKAY;
                        bvalid <= 1'b1;
                        wst    <= W_BRESP;
                    end
                end

                W_BRESP: begin
                    if (bready) begin
                        bvalid <= 1'b0;
                        wst    <= W_ACCEPT;
                    end
                end

                W_BAD: begin
                    if (wvalid && wlast) begin
                        awresp_q <= RESP_SLVERR;
                        wst      <= W_WAIT_DONE;
                    end
                end

                default: wst <= W_ACCEPT;
            endcase
        end
    end

    //================================================================-- 读通道
    reg [ID_WIDTH-1:0]   arid_q;
    reg [ADDR_WIDTH-1:0] araddr_q;
    reg [2:0]            arsize_q;
    reg                  ar_is_wrap_q;
    reg [ADDR_WIDTH-1:0] ar_wrap_base_q;
    reg [ADDR_WIDTH:0]   ar_wrap_end_q;
    reg                  r_fast_path;
    reg [8:0]            rbeats_left;    // 剩余 AXI R 拍
    reg [8:0]            rbeats_rem;     // 剩余未向 core 请求的拍数
    reg [8:0]            rchunk_beats;
    reg [8:0]            rcoll_cnt;

    // 8 深同步 FIFO（core 读流出 -> AXI R），附带每拍 PHY 错误标志
    reg [DATA_WIDTH-1:0] rfifo     [0:7];
    reg                  rfifo_err [0:7];
    reg [3:0]            fw, fr;
    wire                 f_empty = (fw == fr);
    wire                 f_full  = (fw[2:0] == fr[2:0]) && (fw[3] != fr[3]);

    wire                  ar_is_wrap_w   = (arburst == BURST_WRAP);
    wire [ADDR_WIDTH-1:0] ar_wrap_base_w = f_wrap_base(araddr, arlen, arsize);
    wire [ADDR_WIDTH:0]   ar_wrap_end_w  = f_wrap_end(araddr, arlen, arsize);
    wire [ADDR_WIDTH:0]   ar_end_w       = ar_is_wrap_w ? ar_wrap_end_w : f_burst_end_addr(araddr, arlen, arsize);
    wire                  ar_ok_w        = (arsize <= 3'd2) && (ar_end_w <= USER_LIMIT_W) &&
                                           ((arburst == BURST_INCR) ||
                                            (ar_is_wrap_w && f_is_wrap_len(arlen) && f_is_aligned(araddr, arsize)));

    wire [ADDR_WIDTH:0]   r_bytes_to_wrap  = ar_wrap_end_q - {1'b0, araddr_q};
    wire [8:0]            r_beats_to_wrap  = (r_bytes_to_wrap[ADDR_WIDTH:2] > {{(ADDR_WIDTH-10){1'b0}}, 9'd256})
                                             ? 9'd256 : r_bytes_to_wrap[10:2];
    wire [8:0]            fast_chunk_lim1  = (rbeats_rem > WPW[8:0]) ? WPW[8:0] : rbeats_rem;
    wire [8:0]            fast_chunk_beats = (ar_is_wrap_q && (fast_chunk_lim1 > r_beats_to_wrap))
                                             ? r_beats_to_wrap : fast_chunk_lim1;
    wire [ADDR_WIDTH:0]   r_next_fast_ext  = {1'b0, araddr_q} + {{(ADDR_WIDTH-10){1'b0}}, rchunk_beats, 2'b00};

    assign c_rd_ready = !f_full;
    assign arready    = (rd_st == R_ACCEPT) && init_done && (rbeats_left == 9'd0) && f_empty;
    assign rvalid     = (rd_st == R_BAD) || (!f_empty);
    assign rdata      = (rd_st == R_BAD) ? {DATA_WIDTH{1'b0}} : rfifo[fr[2:0]];
    assign rresp      = (rd_st == R_BAD) ? RESP_SLVERR :
                        (rfifo_err[fr[2:0]] ? RESP_SLVERR : RESP_OKAY);
    assign rlast      = rvalid && (rbeats_left == 9'd1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_st          <= R_ACCEPT;
            rid            <= {ID_WIDTH{1'b0}};
            arid_q         <= {ID_WIDTH{1'b0}};
            araddr_q       <= {ADDR_WIDTH{1'b0}};
            arsize_q       <= 3'd2;
            ar_is_wrap_q   <= 1'b0;
            ar_wrap_base_q <= {ADDR_WIDTH{1'b0}};
            ar_wrap_end_q  <= {(ADDR_WIDTH+1){1'b0}};
            r_fast_path    <= 1'b1;
            ar_iv_start_r  <= {(ADDR_WIDTH+1){1'b0}};
            ar_iv_end_r    <= {(ADDR_WIDTH+1){1'b0}};
            rbeats_left    <= 9'd0;
            rbeats_rem     <= 9'd0;
            rchunk_beats   <= 9'd0;
            rcoll_cnt      <= 9'd0;
            fw             <= 4'd0;
            fr             <= 4'd0;
            c_rd_req       <= 1'b0;
            c_rd_addr_r    <= {ADDR_WIDTH{1'b0}};
            c_rd_len_r     <= {LEN_W{1'b0}};
        end else begin
            // FIFO 写侧（core 流出）
            if (c_rd_valid_ && !f_full) begin
                rfifo[fw[2:0]]     <= c_rd_data;
                rfifo_err[fw[2:0]] <= c_rd_err;
                fw                 <= fw + 1'b1;
            end
            // FIFO 读侧（正常 AXI R 握手）
            if ((rd_st != R_BAD) && !f_empty && rready) begin
                fr          <= fr + 1'b1;
                rbeats_left <= rbeats_left - 9'd1;
            end

            case (rd_st)
                R_ACCEPT: begin
                    c_rd_req <= 1'b0;
                    if (arvalid && arready) begin
                        rid            <= arid;
                        arid_q         <= arid;
                        araddr_q       <= araddr;
                        arsize_q       <= arsize;
                        ar_is_wrap_q   <= ar_is_wrap_w;
                        ar_wrap_base_q <= ar_wrap_base_w;
                        ar_wrap_end_q  <= ar_wrap_end_w;
                        r_fast_path    <= (arsize == 3'd2) && (araddr[1:0] == 2'b00);
                        ar_iv_start_r  <= ar_is_wrap_w
                                          ? {1'b0, {ar_wrap_base_w[ADDR_WIDTH-1:2], 2'b00}}
                                          : {1'b0, {araddr[ADDR_WIDTH-1:2], 2'b00}};
                        ar_iv_end_r    <= f_ceil_word(ar_end_w);
                        rbeats_left    <= {1'b0, arlen} + 9'd1;
                        rbeats_rem     <= {1'b0, arlen} + 9'd1;
                        rd_st          <= ar_ok_w ? R_CHECK : R_BAD;
                    end
                end

                R_CHECK: begin
                    // RAW 门控：若存在重叠区间写段仍在 wrapper 队列未推入 core，等待其推入后再发读
                    if (!raw_hold)
                        rd_st <= R_REQ;
                end

                R_REQ: begin
                    rcoll_cnt <= 9'd0;
                    if (r_fast_path) begin
                        rchunk_beats <= fast_chunk_beats;
                        c_rd_addr_r  <= araddr_q;
                        c_rd_len_r   <= fast_chunk_beats[LEN_W-1:0] << BPS;
                    end else begin
                        // 窄传输或非对齐：读总线对齐 4B 字，自然落入 AXI 规范字节车道
                        rchunk_beats <= 9'd1;
                        c_rd_addr_r  <= {araddr_q[ADDR_WIDTH-1:2], 2'b00};
                        c_rd_len_r   <= BPB[LEN_W-1:0];
                    end
                    c_rd_req <= 1'b1;
                    rd_st    <= R_WAITA;
                end

                R_WAITA: begin
                    // 规范要求：未收到 rd_accept 前保持 rd_req 为高
                    if (c_rd_accept_) begin
                        c_rd_req <= 1'b0;
                        rd_st    <= R_COLLECT;
                    end
                end

                R_COLLECT: begin
                    if (c_rd_valid_ && c_rd_ready) begin
                        rcoll_cnt <= rcoll_cnt + 9'd1;
                        if (rcoll_cnt == (rchunk_beats - 9'd1)) begin
                            if (r_fast_path)
                                araddr_q <= (ar_is_wrap_q && (r_next_fast_ext == ar_wrap_end_q))
                                            ? ar_wrap_base_q : r_next_fast_ext[ADDR_WIDTH-1:0];
                            else
                                araddr_q <= f_next_addr(araddr_q, arsize_q, ar_is_wrap_q, ar_wrap_base_q, ar_wrap_end_q);
                            rbeats_rem <= rbeats_rem - rchunk_beats;
                            rd_st      <= (rbeats_rem == rchunk_beats) ? R_ACCEPT : R_REQ;
                        end
                    end
                end

                R_BAD: begin
                    // 非法读不访问 core，规范返回 ARLEN+1 拍全 0 + SLVERR + 末拍 RLAST
                    if (rready) begin
                        rbeats_left <= rbeats_left - 9'd1;
                        if (rbeats_left == 9'd1)
                            rd_st <= R_ACCEPT;
                    end
                end

                default: rd_st <= R_ACCEPT;
            endcase
        end
    end

endmodule
