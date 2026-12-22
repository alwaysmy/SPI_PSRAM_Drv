`timescale 1ns / 1ps
//=============================================================================================
// psram_usb_bridge : USB3 32-bit 流通道 <-> PSRAM native 口桥（bus_clk 单时钟域）
//
// 适用场景：对接自研 usb3_device (EP1 32-bit 通道) 或通用 32-bit 流接口。
// 语义：两通道各自独立的自动递增地址指针（回绕上限 USER_ADDR_LIMIT），通道 open 下降沿归零。
//       写：输入 32-bit 字流按 BURST_BYTES 装配成 burst 写入 PSRAM（非整突发尾部在关流时丢弃）
//       读：2-in-flight 预取持续从 PSRAM 读出（读指针自增），上游按需取数
// 实现：全分布式 LUTRAM 双缓冲 FIFO（0 BRAM，WFIFO=2*BURST_WORDS，RFIFO=4*BURST_WORDS），
//       流控使用 full/empty（注意：本桥 r_data 为 FWFT 队头，接 usb3_device 前须经标准 1 拍 FIFO）。
//=============================================================================================

module psram_usb_bridge #(
    parameter integer AW              = 23,
    parameter integer BURST_BYTES     = 64,
    parameter integer USER_ADDR_LIMIT = (1 << AW) - 1024  // 顶 1KB [0x7FFC00, 0x800000) 保留给校准/自测
)(
    input  wire                bus_clk,
    input  wire                rst_n,

    // ---- USB3 32-bit 写流输入（PC -> PSRAM）----
    input  wire                w_wren,
    input  wire [31:0]         w_data,
    output wire                w_full,
    input  wire                w_open,

    // ---- USB3 32-bit 读流输出（PSRAM -> PC）----
    input  wire                r_rden,       // 下游取数（对队头弹出）
    output wire [31:0]         r_data,       // FWFT：队头字
    output wire                r_empty,
    output wire                r_eof,
    input  wire                r_open,

    // ---- PSRAM native 写口 ----
    output reg  [AW-1:0]       wr_addr,
    output reg  [31:0]         wr_data,
    output reg                 wr_valid,
    input  wire                wr_ready,      // wr_len/rd_len/rd_ready 由顶层 mux 提供
    input  wire                wr_busy,       // core 写事务在飞（wbuf_full，S_WDONE 完成才清零）

    // ---- PSRAM native 读口 ----
    output reg  [AW-1:0]       rd_addr,
    output reg                 rd_req,
    input  wire                rd_accept,
    input  wire [31:0]         rd_data,
    input  wire                rd_valid,
    input  wire                rd_ready
);

    localparam integer BURST_WORDS = BURST_BYTES / 4;
    localparam integer WFIFO_DEPTH = (BURST_WORDS * 2 < 32) ? 32 : (BURST_WORDS * 2);
    localparam integer RFIFO_DEPTH = (BURST_WORDS * 4 < 64) ? 64 : (BURST_WORDS * 4);
    localparam integer WPTR_W      = $clog2(WFIFO_DEPTH);
    localparam integer RPTR_W      = $clog2(RFIFO_DEPTH);
    localparam integer BEAT_W      = $clog2(BURST_WORDS);
    localparam integer WFULL_TH    = WFIFO_DEPTH - 8;
    localparam [23:0]  USER_LIM_24 = USER_ADDR_LIMIT[23:0];

    assign r_eof  = 1'b0;

    //================================================================-- 写路径：双缓冲 LUTRAM FIFO -> BURST_BYTES burst
    // 移除 pushing 对 w_full 的阻塞，允许向 core 发射的同时持续接收新字（重叠装填）
    (* ram_style = "distributed" *) reg [31:0] wfifo [0:WFIFO_DEPTH-1];
    reg [WPTR_W:0]   whead, wtail;
    wire [WPTR_W:0]  wocc = whead - wtail;
    reg              pushing;
    reg [BEAT_W-1:0] pbcnt;
    reg [23:0]       wptr;
    reg              wrestart;
    reg              wissue_d;

    wire wfifo_we = w_wren && w_open && (wocc != WFIFO_DEPTH[WPTR_W:0]);
    always @(posedge bus_clk) begin
        if (wfifo_we)
            wfifo[whead[WPTR_W-1:0]] <= w_data;
    end

    assign w_full = !w_open || (pushing && !wr_ready) || (wocc >= WFULL_TH[WPTR_W:0]);
    // 写→读顺序屏障（P1）：任何写未提交到芯片前，禁止读预取发起。
    wire write_pending = pushing || wissue_d || wr_busy || (wocc != {(WPTR_W+1){1'b0}});

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            whead <= {(WPTR_W+1){1'b0}}; wtail <= {(WPTR_W+1){1'b0}};
            pushing <= 1'b0; pbcnt <= {BEAT_W{1'b0}};
            wptr <= 24'd0; wrestart <= 1'b0; wissue_d <= 1'b0;
            wr_valid <= 1'b0; wr_addr <= {AW{1'b0}}; wr_data <= 32'd0;
        end else begin
            wissue_d <= pushing;
            if (wfifo_we) begin
                whead <= whead + {{WPTR_W{1'b0}}, 1'b1};
            end
            if (!w_open) begin
                if (pushing || (wocc != {(WPTR_W+1){1'b0}}) || (wptr != 24'd0))
                    wrestart <= 1'b1;
            end else begin
                wrestart <= 1'b0;
            end

            // 仅在 !w_open 期间清空不足一整笔的尾部并归零指针，防止重开会话同拍误清
            if (!pushing && !w_open && wrestart && (wocc < BURST_WORDS[WPTR_W:0])) begin
                whead    <= {(WPTR_W+1){1'b0}};
                wtail    <= {(WPTR_W+1){1'b0}};
                wptr     <= 24'd0;
                wrestart <= 1'b0;
            end else if (!pushing && (wocc >= BURST_WORDS[WPTR_W:0])) begin
                wr_addr  <= wptr[AW-1:0];
                wr_valid <= 1'b1;
                wr_data  <= wfifo[wtail[WPTR_W-1:0]];
                wtail    <= wtail + {{WPTR_W{1'b0}}, 1'b1};
                pbcnt    <= {BEAT_W{1'b0}};
                pushing  <= 1'b1;
            end else if (pushing) begin
                if (wr_ready) begin
                    if (pbcnt == BURST_WORDS[BEAT_W-1:0] - {{(BEAT_W-1){1'b0}}, 1'b1}) begin
                        wptr     <= ((wptr + BURST_BYTES[23:0]) >= USER_LIM_24)
                                    ? 24'd0 : (wptr + BURST_BYTES[23:0]);
                        wr_valid <= 1'b0;
                        pushing  <= 1'b0;
                        pbcnt    <= {BEAT_W{1'b0}};
                    end else begin
                        pbcnt    <= pbcnt + {{(BEAT_W-1){1'b0}}, 1'b1};
                        wr_data  <= wfifo[wtail[WPTR_W-1:0]];
                        wtail    <= wtail + {{WPTR_W{1'b0}}, 1'b1};
                    end
                end
            end
        end
    end

    //================================================================-- 读路径：2-in-flight 预取流水 -> LUTRAM 缓冲 -> PC（FWFT）
    (* ram_style = "distributed" *) reg [31:0] rbuf [0:RFIFO_DEPTH-1];
    reg [RPTR_W:0]   rwc, rrc;
    reg              r_req_pending;
    reg              r_cancel_wait;
    reg [1:0]        r_inflight;       // 已获 rd_accept 尚未收齐末拍的读突发数（0..2）
    reg [1:0]        r_discard_cnt;    // 关闭会话后仍需排空丢弃的在飞突发数（0..2）
    reg [BEAT_W-1:0] rinflight_beats;
    reg [23:0]       rptr;
    reg              rden_d;

    wire [RPTR_W:0] occ6 = rwc - rrc;
    assign r_empty = (occ6 <= {{RPTR_W{1'b0}}, rden_d});
    assign r_data  = rbuf[rrc[RPTR_W-1:0]];

    wire [RPTR_W:0] rbuf_occ = (occ6 > {{RPTR_W{1'b0}}, rden_d})
                               ? (occ6 - {{RPTR_W{1'b0}}, rden_d})
                               : {(RPTR_W+1){1'b0}};

    wire rd_beat_rx      = rd_valid && rd_ready;
    wire burst_recv_done = rd_beat_rx && (rinflight_beats == BURST_WORDS[BEAT_W-1:0] - {{(BEAT_W-1){1'b0}}, 1'b1});
    wire rbuf_we         = rd_beat_rx && r_open && (r_discard_cnt == 2'd0) && !r_cancel_wait;

    always @(posedge bus_clk) begin
        if (rbuf_we)
            rbuf[rwc[RPTR_W-1:0]] <= rd_data;
    end

    // 容量不变式：rbuf_occ + (r_inflight + 1) * BURST_WORDS <= RFIFO_DEPTH（永不溢出）
    wire [RPTR_W+2:0] inflight_plus1_words = ({ {(RPTR_W+1){1'b0}}, r_inflight } + {{(RPTR_W+2){1'b0}}, 1'b1}) * BURST_WORDS[RPTR_W+2:0];
    wire [RPTR_W+2:0] projected_occ        = {2'b00, rbuf_occ} + inflight_plus1_words;
    wire              can_issue_rd         = r_open && !write_pending && !r_req_pending && !r_cancel_wait &&
                                             (r_discard_cnt == 2'd0) && (r_inflight < 2'd2) &&
                                             (projected_occ <= RFIFO_DEPTH[RPTR_W+2:0]);

    wire [1:0] inflight_after_rx  = r_inflight    - {1'b0, burst_recv_done};
    wire [1:0] discard_after_rx   = (r_discard_cnt != 2'd0) ? (r_discard_cnt - {1'b0, burst_recv_done}) : 2'd0;

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            rwc <= {(RPTR_W+1){1'b0}}; rrc <= {(RPTR_W+1){1'b0}};
            r_req_pending   <= 1'b0;
            r_cancel_wait   <= 1'b0;
            r_inflight      <= 2'd0;
            r_discard_cnt   <= 2'd0;
            rinflight_beats <= {BEAT_W{1'b0}};
            rptr            <= 24'd0;
            rd_req          <= 1'b0;
            rd_addr         <= {AW{1'b0}};
            rden_d          <= 1'b0;
        end else begin
            rden_d <= r_rden && !r_empty && r_open;

            // ---- 接收端：每拍独立于请求发起端运行 ----
            if (rd_beat_rx) begin
                if (burst_recv_done)
                    rinflight_beats <= {BEAT_W{1'b0}};
                else
                    rinflight_beats <= rinflight_beats + {{(BEAT_W-1){1'b0}}, 1'b1};
            end

            // ---- FIFO 指针与会话重置 ----
            if (!r_open) begin
                rwc  <= {(RPTR_W+1){1'b0}};
                rrc  <= {(RPTR_W+1){1'b0}};
                rptr <= 24'd0;
            end else begin
                if (rden_d && (occ6 != {(RPTR_W+1){1'b0}}))
                    rrc <= rrc + {{RPTR_W{1'b0}}, 1'b1};
                if (rbuf_we)
                    rwc <= rwc + {{RPTR_W{1'b0}}, 1'b1};
            end

            // ---- 请求发起 / 取消排空状态机 ----
            if (!r_open) begin
                rd_req        <= 1'b0;
                r_req_pending <= 1'b0;
                if (r_req_pending) begin
                    if (rd_accept) begin
                        r_inflight    <= inflight_after_rx + 2'd1;
                        r_discard_cnt <= inflight_after_rx + 2'd1;
                        r_cancel_wait <= 1'b0;
                    end else begin
                        r_inflight    <= inflight_after_rx;
                        r_discard_cnt <= inflight_after_rx;
                        r_cancel_wait <= 1'b1; // 等待 1 拍观察可能迟到的 rd_accept
                    end
                end else if (r_cancel_wait) begin
                    r_cancel_wait <= 1'b0;
                    if (rd_accept) begin
                        r_inflight    <= inflight_after_rx + 2'd1;
                        r_discard_cnt <= inflight_after_rx + 2'd1;
                    end else begin
                        r_inflight    <= inflight_after_rx;
                        r_discard_cnt <= inflight_after_rx;
                    end
                end else begin
                    r_inflight    <= inflight_after_rx;
                    r_discard_cnt <= inflight_after_rx;
                end
            end else begin
                // r_open == 1
                if (r_cancel_wait) begin
                    rd_req        <= 1'b0;
                    r_cancel_wait <= 1'b0;
                    if (rd_accept) begin
                        r_inflight    <= inflight_after_rx + 2'd1;
                        r_discard_cnt <= discard_after_rx  + 2'd1;
                    end else begin
                        r_inflight    <= inflight_after_rx;
                        r_discard_cnt <= discard_after_rx;
                    end
                end else if (r_req_pending) begin
                    if (rd_accept) begin
                        rd_req        <= 1'b0;
                        r_req_pending <= 1'b0;
                        r_inflight    <= inflight_after_rx + 2'd1;
                        r_discard_cnt <= discard_after_rx;
                        rptr          <= ((rptr + BURST_BYTES[23:0]) >= USER_LIM_24)
                                         ? 24'd0 : (rptr + BURST_BYTES[23:0]);
                    end else begin
                        r_inflight    <= inflight_after_rx;
                        r_discard_cnt <= discard_after_rx;
                    end
                end else begin
                    r_inflight    <= inflight_after_rx;
                    r_discard_cnt <= discard_after_rx;
                    if (can_issue_rd) begin
                        rd_addr       <= rptr[AW-1:0];
                        rd_req        <= 1'b1;
                        r_req_pending <= 1'b1;
                    end
                end
            end
        end
    end

endmodule
