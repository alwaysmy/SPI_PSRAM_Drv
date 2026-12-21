`timescale 1ns / 1ps
//=============================================================================================
// psram_axi4_wrap : AXI4 全双工存储端口封装（SPI_PSRAM_AXI4 交付件）
//
// AXI4 从机 -> psram_ctrl_core（可变长度 native 端口）：
//  · 仅 INCR 突发；WRAP/FIXED：写=丢弃数据回 SLVERR，读=按 INCR 执行回 SLVERR
//  · AW/W 单笔在飞，AR 单笔在飞（合法 AXI；init_done 前不置 awready/arready）
//  · 写通道按 strb 累积"连续字节段"（跨拍合并、strb 空洞分段、段满 BURST_BYTES 分段）
//    直达 core 写——无读改写，部分写不破坏邻近字节。v1 单缓冲：段关闭时 W 短暂停等
//    推入 core（双缓冲可消除，优化项见 doc）
//  · 突发区间按最大 BURST_BYTES 切块；地址任意对齐；窄传输由 strb 自然处理
//  · 读通道经 8 深 FIFO 汇流；rid/rresp 保序回传；普通访问 OKAY
//=============================================================================================

module psram_axi4_wrap #(
    parameter integer DATA_WIDTH   = 32,             // 8 的倍数
    parameter integer ADDR_WIDTH   = 23,             // PSRAM 字节地址宽度
    parameter integer ID_WIDTH     = 4,
    parameter integer BURST_BYTES  = 32,             // core 单笔最大字节数（DATA_WIDTH/8 的倍数）
    parameter integer CLK_FREQ_MHZ = 50,
    parameter integer INIT_US      = 150,
    parameter integer INIT_RETRY   = 3
)(
    input  wire                        clk,
    input  wire                        rst_n,

    // ---- 写地址通道 ----
    input  wire [ID_WIDTH-1:0]         awid,
    input  wire [ADDR_WIDTH-1:0]       awaddr,
    input  wire [7:0]                  awlen,        // 拍数-1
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
    input  wire [1:0]                  arburst,
    input  wire                        arvalid,
    output wire                        arready,
    // ---- 读数据通道 ----
    output reg  [ID_WIDTH-1:0]         rid,
    output wire [DATA_WIDTH-1:0]       rdata,
    output reg  [1:0]                  rresp,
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

    localparam integer BPB = DATA_WIDTH/8;
    localparam integer BPS = $clog2(BPB);
    localparam LEN_W = $clog2(BURST_BYTES+1);
    localparam [LEN_W-1:0] BB_W = BURST_BYTES;       // 参数位宽安全版

    localparam [1:0] RESP_OKAY   = 2'b00;
    localparam [1:0] RESP_SLVERR = 2'b10;
    localparam [1:0] BURST_INCR  = 2'b01;

    //================================================================-- core 例化
    wire [DATA_WIDTH-1:0] c_rd_data;
    wire                  c_rd_accept_, c_rd_valid_, c_rd_ready_;
    reg  [ADDR_WIDTH-1:0] c_wr_addr, c_rd_addr_r;
    reg  [LEN_W-1:0]      c_wr_len,  c_rd_len_r;
    reg  [DATA_WIDTH-1:0] c_wr_data;
    reg                   c_wr_valid, c_rd_req;
    wire                  c_rd_ready;

    psram_ctrl_core #(
        .DW           (DATA_WIDTH),
        .AW           (ADDR_WIDTH),
        .BURST_BYTES  (BURST_BYTES),
        .CLK_FREQ_MHZ (CLK_FREQ_MHZ),
        .INIT_US      (INIT_US),
        .INIT_RETRY   (INIT_RETRY)
    ) u_core (
        .clk(clk), .rst_n(rst_n),
        .wr_addr (c_wr_addr), .wr_len (c_wr_len), .wr_data (c_wr_data),
        .wr_valid(c_wr_valid), .wr_ready(c_wr_ready),
        .rd_addr (c_rd_addr_r), .rd_len (c_rd_len_r),
        .rd_req  (c_rd_req),  .rd_accept(c_rd_accept_),
        .rd_data (c_rd_data), .rd_valid(c_rd_valid_), .rd_ready(c_rd_ready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_full (), .rd_busy (),
        .o_txn_req(txn_req), .o_txn_wr(txn_wr), .o_txn_cmd(txn_cmd),
        .o_txn_addr(txn_addr), .o_txn_len(txn_len),
        .i_txn_gnt(txn_gnt), .i_txn_done(txn_done), .i_txn_err(txn_err),
        .o_txn_qcmd(txn_qcmd),
        .o_wbyte(wbyte), .o_wbyte_valid(wbyte_valid), .i_wbyte_ready(wbyte_ready),
        .i_rbyte(rbyte), .i_rbyte_valid(rbyte_valid), .o_rbyte_ready(rbyte_ready),
        .o_qpi_mode(qpi_mode)
    );

    //================================================================-- 写通道
    // 策略：AXI 写按 strb 拆成"地址连续的字节段"逐段推入 core：
    //   · 全 strb 拍连续合并为最大 BURST_BYTES 的段（性能路径，走 run_buf）
    //   · 部分 strb 拍：先冲刷打开的 run，再把拍内每个连续组作为独立小段入队
    // 段队列 Q：W_PUSH 按序出队推 core；wready 在队列近满时反压
    localparam [2:0] W_ACCEPT = 3'd0,  // 等 AW（单笔在飞）
                     W_DATA   = 3'd1,  // 收 W 拍、入队字节段
                     W_PUSH   = 3'd2,  // 队列段推入 core
                     W_BRESP  = 3'd3,  // 等 bready
                     W_BAD    = 3'd4;  // 非法突发：排空 W
    reg [2:0] wst;

    localparam integer GMAX   = BPB/2 + 1;  // 单拍最大组数（BPB 偶数）
    localparam integer QDEPTH = 8;          // 段队列深度（2 的幂，GMAX+2 <= 8）
    localparam integer WPW    = BURST_BYTES/BPB;  // 段最多 word 数

    reg [ID_WIDTH-1:0]   awid_q;
    reg [1:0]            awresp_q;
    reg [ADDR_WIDTH-1:0] awaddr_q;          // 当前拍首字节地址
    reg [8:0]            awbeats_left;

    // 段队列
    reg [ADDR_WIDTH-1:0] q_addr  [0:QDEPTH-1];
    reg [LEN_W-1:0]      q_len   [0:QDEPTH-1];
    reg [DATA_WIDTH-1:0] q_word  [0:QDEPTH-1][0:WPW-1];
    reg [3:0]            qcnt, qh, qw;

    // 打开的 run（仅全 strb 连续拍使用）
    reg [7:0]            run_buf [0:BURST_BYTES-1];
    reg [LEN_W-1:0]      run_len;
    reg [ADDR_WIDTH-1:0] run_addr;

    // 推入 core
    reg [7:0]            push_cnt;
    reg                  push_active;
    reg [LEN_W-1:0]      cur_len;
    reg                  final_push;

    // 拍内临时量（阻塞）
    reg [LEN_W-1:0]      rl;
    reg [ADDR_WIDTH-1:0] ra;
    reg [3:0]            gn;       // 本拍组数
    reg [DATA_WIDTH-1:0] gw;       // 组内 word 拼装
    reg [2:0]            gs;       // 组起始 lane
    reg [3:0]            qi;       // 拍内入队游标（阻塞）
    integer              gi, k;

    function [DATA_WIDTH-1:0] word_of(input integer idx);
        integer g;
        begin
            for (g = 0; g < BPB; g = g + 1)
                word_of[8*g +: 8] = run_buf[idx*BPB + g];
        end
    endfunction

    assign awready = (wst == W_ACCEPT) && init_done;
    assign wready  = (wst == W_BAD) || ((wst == W_DATA) && (qcnt < QDEPTH-2));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wst          <= W_ACCEPT;
            bid          <= {ID_WIDTH{1'b0}};
            bresp        <= RESP_OKAY;
            bvalid       <= 1'b0;
            awbeats_left <= 9'd0;
            awresp_q     <= RESP_OKAY;
            qcnt         <= 4'd0; qh <= 4'd0; qw <= 4'd0;
            run_len      <= {LEN_W{1'b0}};
            run_addr     <= {ADDR_WIDTH{1'b0}};
            final_push   <= 1'b0;
            push_cnt     <= 8'd0;
            push_active  <= 1'b0;
            cur_len      <= {LEN_W{1'b0}};
            c_wr_valid   <= 1'b0;
            c_wr_data    <= {DATA_WIDTH{1'b0}};
            c_wr_addr    <= {ADDR_WIDTH{1'b0}};
            c_wr_len     <= {LEN_W{1'b0}};
        end else begin
            case (wst)
                //------------------------------------------------ 等 AW
                W_ACCEPT: begin
                    run_len <= {LEN_W{1'b0}};
                    if (awvalid && init_done) begin
                        awid_q       <= awid;
                        awaddr_q     <= awaddr;
                        awbeats_left <= {1'b0, awlen} + 9'd1;
                        awresp_q     <= (awburst == BURST_INCR) ? RESP_OKAY : RESP_SLVERR;
                        final_push   <= 1'b0;
                        wst          <= (awburst == BURST_INCR) ? W_DATA : W_BAD;
                    end
                end

                //------------------------------------------------ 收 W 拍：拆连续字节段入队
                W_DATA: begin
                    if (wvalid && qcnt < QDEPTH-2) begin
                        rl = run_len;
                        ra = run_addr;
                        qi = qw;

                        if (&wstrb) begin
                            //-------------------------------- 全 strb：并入/新建连续 run
                            if (rl == 0)
                                ra = awaddr_q;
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
                            //-------------------------------- 部分 strb：先冲 run，再拆组
                            if (rl != 0) begin
                                q_addr[qi[2:0]] <= ra;
                                q_len [qi[2:0]] <= rl;
                                for (k = 0; k < WPW; k = k + 1)
                                    q_word[qi[2:0]][k] <= word_of(k);
                                qi = qi + 1'b1;
                                rl = 0;
                            end
                            gs = 0;
                            for (gi = 0; gi < BPB; gi = gi + 1) begin
                                if (wstrb[gi]) begin
                                    if (gi == 0 || !wstrb[gi-1])
                                        gs = gi;                       // 新组起点
                                    gw[8*(gi-gs) +: 8] = wdata[8*gi +: 8];
                                    if (gi == BPB-1 || !wstrb[gi+1]) begin
                                        // 组闭合：下一 lane 空或拍末
                                        q_addr[qi[2:0]] <= awaddr_q + gi - (gi - gs);
                                        q_len [qi[2:0]] <= (gi - gs + 1);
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
                                // wlast：残余 run 入队
                                q_addr[qi[2:0]] <= ra;
                                q_len [qi[2:0]] <= rl;
                                for (k = 0; k < WPW; k = k + 1)
                                    q_word[qi[2:0]][k] <= word_of(k);
                                qi = qi + 1'b1;
                                rl = 0;
                            end
                        end

                        run_len     <= rl;
                        run_addr    <= ra;
                        awaddr_q    <= awaddr_q + BPB;
                        awbeats_left<= awbeats_left - 9'd1;
                        qw          <= qi;
                        qcnt        <= qcnt + (qi - qw);

                        if (awbeats_left == 9'd1 || (qcnt + (qi - qw) >= QDEPTH-2))
                            wst <= W_PUSH;
                    end else if (qcnt >= QDEPTH-2) begin
                        wst <= W_PUSH;
                    end
                end

                //------------------------------------------------ 队列段推入 core
                W_PUSH: begin
                    if (!push_active) begin
                        if (qcnt == 0 && final_push) begin
                            // AXI4 允许全 0 WSTRB 的空写突发（不写任何字节）：不能等队列，
                            // 直接回 B 响应，否则 wst 永远停在 W_PUSH（已由 tb_l3_axi4_zerostrb 复现挂死）
                            bid    <= awid_q;
                            bresp  <= awresp_q;
                            bvalid <= 1'b1;
                            wst    <= W_BRESP;
                        end else if (qcnt != 0 && c_wr_ready) begin
                            c_wr_addr  <= q_addr[qh[2:0]];
                            c_wr_len   <= q_len[qh[2:0]];
                            c_wr_data  <= q_word[qh[2:0]][0];
                            c_wr_valid <= 1'b1;
                            cur_len    <= q_len[qh[2:0]];
                            push_cnt   <= 8'd1;
                            push_active<= 1'b1;
                        end
                    end else if (c_wr_ready) begin
                        if (push_cnt*BPB >= cur_len) begin
                            c_wr_valid <= 1'b0;
                            qh         <= qh + 1'b1;
                            qcnt       <= qcnt - 1'b1;
                            push_active<= 1'b0;
                            if (final_push && qcnt == 4'd1) begin
                                bid    <= awid_q;
                                bresp  <= awresp_q;
                                bvalid <= 1'b1;
                                wst    <= W_BRESP;
                            end else if (qcnt != 4'd1) begin
                                wst <= W_PUSH;   // 队列还有段：继续出队
                            end else begin
                                wst <= W_DATA;   // 队列空、后续还有 W 拍
                            end
                        end else begin
                            c_wr_data  <= q_word[qh[2:0]][push_cnt];
                            c_wr_valid <= 1'b1;
                            push_cnt   <= push_cnt + 1'b1;
                        end
                    end
                end

                //------------------------------------------------ 等 bready
                W_BRESP: begin
                    if (bready) begin
                        bvalid <= 1'b0;
                        wst    <= W_ACCEPT;
                    end
                end

                //------------------------------------------------ 非法突发：排空 W
                W_BAD: begin
                    if (wvalid && wlast) begin
                        bid    <= awid_q;
                        bresp  <= RESP_SLVERR;
                        bvalid <= 1'b1;
                        wst    <= W_BRESP;
                    end
                end

                default: wst <= W_ACCEPT;
            endcase
        end
    end

    //================================================================-- 读通道
    localparam [1:0] R_ACCEPT  = 2'd0,
                     R_REQ     = 2'd1,   // 发起 core 读
                     R_WAITA   = 2'd2,   // 等 rd_accept
                     R_COLLECT = 2'd3;   // 收 chunk 数据入 FIFO
    reg [1:0] rd_st;

    reg [ID_WIDTH-1:0]   arid_q;
    reg [ADDR_WIDTH-1:0] araddr_q;
    reg [31:0]           rbytes_left;
    reg [LEN_W-1:0]      chunk_len;
    reg [8:0]            rbeats_left;    // 剩余 R 拍（支持满 256 拍）
    reg [7:0]            rchunk_beats;
    reg [7:0]            rcoll_cnt;

    // 8 深同步 FIFO（core 读流出 -> AXI R）
    reg [DATA_WIDTH-1:0] rfifo [0:7];
    reg [3:0]            fw, fr;
    wire                 f_empty = (fw == fr);
    wire                 f_full  = (fw[2:0] == fr[2:0]) && (fw[3] != fr[3]);

    // 读 ready 与 FIFO 入栈条件严格一致（core 手持 valid 期间不会被重复计数）
    assign c_rd_ready = !f_full;
    assign arready = (rd_st == R_ACCEPT) && init_done && (rbeats_left == 9'd0) && f_empty;
    assign rvalid  = !f_empty;
    assign rdata   = rfifo[fr[2:0]];
    assign rlast   = rvalid && (rbeats_left == 9'd1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_st        <= R_ACCEPT;
            rid          <= {ID_WIDTH{1'b0}};
            rresp        <= RESP_OKAY;
            rbytes_left  <= 32'd0;
            rbeats_left  <= 9'd0;
            rchunk_beats <= 8'd0;
            rcoll_cnt    <= 8'd0;
            araddr_q     <= {ADDR_WIDTH{1'b0}};
            chunk_len    <= {LEN_W{1'b0}};
            fw           <= 4'd0;
            fr           <= 4'd0;
            c_rd_req     <= 1'b0;
            c_rd_addr_r  <= {ADDR_WIDTH{1'b0}};
            c_rd_len_r   <= {LEN_W{1'b0}};
        end else begin
            c_rd_req <= 1'b0;

            // FIFO 写侧（core 流出）
            if (c_rd_valid_ && !f_full) begin
                rfifo[fw[2:0]] <= c_rd_data;
                fw <= fw + 1'b1;
            end
            // FIFO 读侧（AXI R 握手）
            if (rvalid && rready) begin
                fr <= fr + 1'b1;
                rbeats_left <= rbeats_left - 9'd1;
            end

            case (rd_st)
                R_ACCEPT: begin
                    if (arvalid && arready) begin
                        rid         <= arid;
                        arid_q      <= arid;
                        araddr_q    <= araddr;
                        rbytes_left <= ({24'd0, arlen} + 32'd1) << BPS;
                        rbeats_left <= {1'b0, arlen} + 9'd1;
                        rresp       <= (arburst == BURST_INCR) ? RESP_OKAY : RESP_SLVERR;
                        rd_st       <= R_REQ;
                    end
                end

                R_REQ: begin
                    chunk_len    <= (rbytes_left > BURST_BYTES) ? BB_W : rbytes_left[LEN_W-1:0];
                    rchunk_beats <= ((rbytes_left > BURST_BYTES) ? BURST_BYTES : rbytes_left) >> BPS;
                    rcoll_cnt    <= 8'd0;
                    c_rd_addr_r  <= araddr_q;
                    c_rd_len_r   <= (rbytes_left > BURST_BYTES) ? BB_W : rbytes_left[LEN_W-1:0];
                    c_rd_req     <= 1'b1;
                    rd_st        <= R_WAITA;
                end

                R_WAITA: begin
                    if (c_rd_accept_)
                        rd_st <= R_COLLECT;
                end

                R_COLLECT: begin
                    if (c_rd_valid_ && c_rd_ready) begin
                        rcoll_cnt <= rcoll_cnt + 1'b1;
                        if (rcoll_cnt == rchunk_beats - 1'b1) begin
                            araddr_q    <= araddr_q + chunk_len;
                            rbytes_left <= rbytes_left - chunk_len;
                            rd_st       <= (rbytes_left == chunk_len) ? R_ACCEPT : R_REQ;
                        end
                    end
                end

                default: rd_st <= R_ACCEPT;
            endcase
        end
    end

endmodule
