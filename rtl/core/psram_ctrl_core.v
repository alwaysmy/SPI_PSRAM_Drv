`timescale 1ns / 1ps
//=============================================================================================
// psram_ctrl_core : QSPI PSRAM 控制器核心（类FIFO接口，可变长度 burst）
//
// 分层：本模块为事务层，下层 PHY 接口见文末（PHY 暂缓，仿真用 psram_txn_agent / psram_ref_phy 对接）。
// 初始化：tPU 等待 -> 66/99 复位 -> 9F 读ID(校验 KGD=0x5D) -> 35 进 QPI -> init_done
// 访问  ：QPI 0xEB 读 / 0x38 写；每笔事务字节数 1~BURST_BYTES 可变（wr_len/rd_len），
//         一次事务一个 CE# 片段（tCEM 由参数预算保证，短事务更安全）
// 仲裁  ：写/读两通道事务级轮转（last_served_wr 交替，不饿死）；PHY 单事务在飞
// 字节序：wr_data/rd_data 的字节 g（bits[8g+:8]）对应 burst 内第 beat*BPB+g 字节（小地址在低位字节）
//
// 注意：
//  · rd_data/rd_valid 流式返回，顺序与 rd_req 一致，无固定延迟
//  · 读流出已与事务引擎解耦：用户不取读数据不会阻塞写事务
//  · 可变长度的最后一拍：有效字节为低 [..]，超出 wr_len/rd_len 的高位字节被忽略/无意义
//=============================================================================================

module psram_ctrl_core #(
    parameter integer DW              = 32,    // 用户数据位宽（8 的倍数）
    parameter integer AW              = 23,    // 字节地址位宽（8MB）
    parameter integer BURST_BYTES     = 32,    // 单笔事务最大字节数，须为 (DW/8) 的整数倍
    parameter integer CLK_FREQ_MHZ    = 50,    // ram_clk 频率（MHz，CLK_FREQ_HZ==0 时生效）
    parameter integer CLK_FREQ_HZ     = 0,     // 精确 ram_clk 频率（Hz，>0 时优先用于 tPU 向上取整）
    parameter integer INIT_US         = 150,   // 上电初始化等待（datasheet tPU>=150us）
    parameter integer INIT_RETRY      = 3,     // 读ID重试次数
    parameter integer EN_ACCEPT_ORDER = 1      // 1=重叠地址按接受顺序保序（RAW/WAR），0=纯轮转
)(
    input  wire                clk,
    input  wire                rst_n,

    // 用户写通道：第一拍 {wr_addr, wr_len, wr_data}，随后 ceil(wr_len/BPB) 拍纯数据
    input  wire [AW-1:0]       wr_addr,
    input  wire [$clog2(BURST_BYTES+1)-1:0] wr_len,  // 本笔字节数 1~BURST_BYTES
    input  wire [DW-1:0]       wr_data,
    input  wire                wr_valid,
    output wire                wr_ready,

    // 用户读通道：rd_req 置起（未 rd_accept 前保持），被接受时 rd_accept 打一拍；
    // 数据稍后按序流出 ceil(rd_len/BPB) 拍，末拍高位字节无意义，用户以 rd_ready 反压
    input  wire [AW-1:0]       rd_addr,
    input  wire [$clog2(BURST_BYTES+1)-1:0] rd_len,
    input  wire                rd_req,
    output reg                 rd_accept,
    output reg  [DW-1:0]       rd_data,
    output reg                 rd_valid,
    input  wire                rd_ready,

    // 状态与事务完成反馈
    output reg                 init_done,
    output wire                cal_pass,     // 预留（>84MHz 训练，当前恒 1）
    output reg  [7:0]          dbg_info,     // bit0=ID校验失败锁定 bit1=PHY事务错误
    output wire                wr_full,      // 写缓冲占用（用户可做流控参考）
    output wire                rd_busy,      // 读槽位占用（从登记到数据流出）
    output reg                 wr_done,      // 写事务在 PHY 实际完成脉冲（1 clk）
    output reg                 wr_err,       // 对应 wr_done 的 PHY 错误标志
    output reg                 rd_err,       // 当前流出读事务的 PHY 错误标志

    // ---- PHY 事务接口 ----
    output reg                 o_txn_req,
    output reg                 o_txn_wr,
    output reg  [7:0]          o_txn_cmd,
    output reg  [23:0]         o_txn_addr,
    output reg  [15:0]         o_txn_len,    // 字节数，0 表示纯命令
    input  wire                i_txn_gnt,
    input  wire                i_txn_done,
    input  wire                i_txn_err,
    output wire                o_txn_qcmd,   // 纯命令 QPI 格式标志（=qcmd，init 双格式前导用）

    // PHY 写字节流 (core -> phy)
    output reg  [7:0]          o_wbyte,
    output reg                 o_wbyte_valid,
    input  wire                i_wbyte_ready,

    // PHY 读字节流 (phy -> core)
    input  wire [7:0]          i_rbyte,
    input  wire                i_rbyte_valid,
    output reg                 o_rbyte_ready,

    // 芯片当前模式告知（PHY 据此决定命令/地址阶段的线宽：0=SPI 1-bit, 1=QPI 4-bit）
    output reg                 o_qpi_mode
);

    //------------------------------------------------------------------ localparam
    localparam integer BPB   = DW/8;                      // 每拍字节数
    localparam integer BEATS = BURST_BYTES/BPB;           // 单事务最大拍数
    localparam integer BPS   = f_clog2(BPB);              // BPB 的 2 的幂
    localparam integer LEN_W = f_clog2(BURST_BYTES+1);    // 长度字段宽
    localparam integer CW    = (BURST_BYTES > 1) ? f_clog2(BURST_BYTES) : 1; // 字节计数宽
    localparam integer BW    = (BEATS > 1)       ? f_clog2(BEATS)       : 1; // 拍索引宽
    localparam integer BCW   = f_clog2(BEATS+1);          // 拍数量宽（可表达 BEATS）
    localparam [LEN_W-1:0] BB_W = BURST_BYTES[LEN_W-1:0];
    // tPU 最小等待周期：按 Hz/kHz 向上取整并留 16 拍安全余量，避免整数 MHz 截断不足 150us
    localparam integer CLK_KHZ_CEIL = (CLK_FREQ_HZ > 0)
                                      ? ((CLK_FREQ_HZ + 999) / 1000)
                                      : (CLK_FREQ_MHZ * 1000);
    localparam integer INIT_CYCLES  = (INIT_US == 0)
                                      ? 0
                                      : (((INIT_US * CLK_KHZ_CEIL + 999) / 1000) + 16);
    localparam integer PWC_W = (INIT_CYCLES < 2) ? 1 : f_clog2(INIT_CYCLES + 1);

    function integer f_clog2(input integer value);
        integer v;
        begin
            v = value - 1;
            for (f_clog2 = 0; v > 0; f_clog2 = f_clog2 + 1)
                v = v >> 1;
        end
    endfunction

    // 命令集（LY68L6400 / APS1604M / ESP-PSRAM64H 兼容，不用厂商私有命令）
    localparam [7:0] CMD_RSTEN = 8'h66;
    localparam [7:0] CMD_RST   = 8'h99;
    localparam [7:0] CMD_RDID  = 8'h9F;
    localparam [7:0] CMD_EQPI  = 8'h35;
    localparam [7:0] CMD_QRD   = 8'hEB;   // Fast Read Quad，QPI 模式下 cmd/addr 4 线
    localparam [7:0] CMD_QWR   = 8'h38;   // Quad Write，    QPI 模式下同 0x02
    localparam [7:0] KGD_PASS  = 8'h5D;

    initial begin
        if ((BURST_BYTES % BPB) != 0 || (DW % 8) != 0) begin
            $display("FATAL: psram_ctrl_core parameter: BURST_BYTES=%0d must be multiple of DW/8=%0d",
                     BURST_BYTES, BPB);
            $finish;
        end
    end

    //------------------------------------------------------------------ 双槽乒乓缓冲（2W + 2R 分布式 LUTRAM）
    // wbuf: 2*BEATS x DW 单写口单读口分布式 RAM；双槽允许用户装填下一笔的同时 PHY 发送当前笔
    // rbuf: BPB 组 2*BEATS x 8 分银行分布式 RAM；双槽允许用户流出当前笔的同时 PHY 预取下一笔
    localparam integer SLOT_STRIDE = (1 << BW);
    (* ram_style = "distributed" *) reg [DW-1:0] wbuf [0:(2*SLOT_STRIDE)-1];
    reg [7:0] idbuf[0:1];                              // Read ID 专用（MFID + KGD）

    // 写双槽状态（严格 FIFO：wfill_slot 写端，wsend_slot PHY 发射端）
    reg                 wfill_slot;
    reg                 wsend_slot;
    reg [1:0]           wslot_res;                     // 首拍接受至 S_WDONE 完成全程置 1
    reg [1:0]           wslot_full;                    // 末拍收齐至 S_WDONE 完成置 1
    reg [AW-1:0]        wslot_addr [0:1];
    reg [LEN_W-1:0]     wslot_len  [0:1];
    reg [1:0]           w_dep_r    [0:1];              // w_dep_r[w][r]=1 表示写槽 w 必须等更早的读槽 r 完成
    reg [BW-1:0]        wfill_beat;
    reg [CW-1:0]        wsend_idx;

    // 读双槽状态（严格 FIFO：racc_slot 登记端，rrecv_slot PHY 接收端，rdrain_slot 用户流出端）
    reg                 racc_slot;
    reg                 rrecv_slot;
    reg                 rdrain_slot;
    reg [1:0]           rslot_busy;                    // 从 rd_accept 到 drain_done 全程置 1
    reg [1:0]           rslot_pend;                    // 从 rd_accept 到 S_RDONE 置 1
    reg [1:0]           rslot_ready;                   // 从 S_RDONE 到 drain 启动置 1（持久态，非单拍脉冲）
    reg [AW-1:0]        rslot_addr [0:1];
    reg [LEN_W-1:0]     rslot_len  [0:1];
    reg [1:0]           rslot_err;                     // 每槽独立错误标志，防下一槽覆盖
    reg [1:0]           r_dep_w    [0:1];              // r_dep_w[r][w]=1 表示读槽 r 必须等更早的写槽 w 完成
    reg [CW-1:0]        rcnt;

    // 读流出 FSM 状态
    reg                 drain_busy;
    reg [BW-1:0]        rout_beat;
    reg [BCW-1:0]       drain_beats;

    reg                 last_served_wr;                // 写/读轮转仲裁
    reg                 wr_txn_err_r;
    reg                 rd_txn_err_r;
    reg                 done_latch;
    reg                 qcmd;
    reg                 prologue_done;

    function f_overlap;
        input [AW-1:0]    a0;
        input [LEN_W-1:0] l0;
        input [AW-1:0]    a1;
        input [LEN_W-1:0] l1;
        reg [AW:0] s0, e0, s1, e1;
        begin
            s0 = {1'b0, a0};
            e0 = {1'b0, a0} + {{(AW+1-LEN_W){1'b0}}, l0};
            s1 = {1'b0, a1};
            e1 = {1'b0, a1} + {{(AW+1-LEN_W){1'b0}}, l1};
            f_overlap = (s0 < e1) && (s1 < e0);
        end
    endfunction

    //------------------------------------------------------------------ 主状态机
    localparam [4:0] S_PWRWAIT = 5'd0,  // tPU 等待
                     S_I66     = 5'd1,  // init: 复位使能（SPI 格式）
                     S_I66W    = 5'd2,
                     S_I99     = 5'd3,  // init: 复位
                     S_I99W    = 5'd4,
                     S_I66Q    = 5'd19, // init: 复位使能（QPI 格式——热复位后芯片可能仍在 QPI）
                     S_I66QW   = 5'd20,
                     S_I99Q    = 5'd21, // init: 复位（QPI 格式）
                     S_I99QW   = 5'd22,
                     S_I9F     = 5'd5,  // init: 读ID
                     S_I9FRUN  = 5'd6,  //   收 2 字节（MFID + KGD）
                     S_I9FCK   = 5'd7,  //   校验/重试
                     S_I35     = 5'd8,  // init: 进QPI
                     S_I35W    = 5'd9,
                     S_IDLE    = 5'd10,
                     S_WREQ    = 5'd11,
                     S_WSEND   = 5'd12,
                     S_WDONE   = 5'd13,
                     S_RREQ    = 5'd14,
                     S_RRECV   = 5'd15,
                     S_RDONE   = 5'd16,
                     S_FAIL    = 5'd17; // init 失败锁定

    reg [4:0]       state;
    reg [PWC_W-1:0] pwcnt;             // tPU 计数
    reg [1:0]       id_retry;
    reg             idcnt;

    wire w_phy_done = (state == S_WDONE) && (i_txn_done || done_latch);
    wire r_phy_done = (state == S_RDONE) && (i_txn_done || done_latch);

    //------------------------------------------------------------------ 分布式 RAM 读写端口（双槽拼接）
    assign wr_ready = init_done && !wslot_full[wfill_slot];
    wire          wbuf_we      = wr_valid && wr_ready;
    wire [CW-1:0] wsend_next   = wsend_idx + {{(CW-1){1'b0}}, 1'b1};
    wire [CW-1:0] wbuf_rd_idx  = (state == S_WREQ) ? {CW{1'b0}} : wsend_next;
    wire [DW-1:0] wbuf_rd_word;
    wire [7:0]    wbuf_rd_byte;

    always @(posedge clk) begin
        if (wbuf_we)
            wbuf[{wfill_slot, wfill_beat}] <= wr_data;
    end

    generate
        if (BPB == 1) begin : g_wrd1
            assign wbuf_rd_word = wbuf[{wsend_slot, wbuf_rd_idx}];
            assign wbuf_rd_byte = wbuf_rd_word[7:0];
        end else begin : g_wrdn
            assign wbuf_rd_word = wbuf[{wsend_slot, wbuf_rd_idx[CW-1:BPS]}];
            assign wbuf_rd_byte = wbuf_rd_word[{wbuf_rd_idx[BPS-1:0], 3'b000} +: 8];
        end
    endgenerate

    wire [BW-1:0] rout_next    = rout_beat + {{(BW-1){1'b0}}, 1'b1};
    wire          drain_start  = !drain_busy && rslot_ready[rdrain_slot];
    wire [BW-1:0] rbuf_rd_beat = drain_start ? {BW{1'b0}} : rout_next;
    wire          rbuf_we_any  = (state == S_RRECV) && i_rbyte_valid;
    wire [DW-1:0] rbuf_rd_word;

    genvar gl;
    generate
        for (gl = 0; gl < BPB; gl = gl + 1) begin : g_rbuf
            (* ram_style = "distributed" *) reg [7:0] mem [0:(2*SLOT_STRIDE)-1];
            if (BPB == 1) begin : g_b1
                always @(posedge clk) begin
                    if (rbuf_we_any)
                        mem[{rrecv_slot, rcnt}] <= i_rbyte;
                end
            end else begin : g_bn
                localparam [BPS-1:0] LANE_ID = gl;
                always @(posedge clk) begin
                    if (rbuf_we_any && (rcnt[BPS-1:0] == LANE_ID))
                        mem[{rrecv_slot, rcnt[CW-1:BPS]}] <= i_rbyte;
                end
            end
            assign rbuf_rd_word[gl*8 +: 8] = mem[{rdrain_slot, rbuf_rd_beat}];
        end
    endgenerate

    //------------------------------------------------------------------ 用户写通道装填（双槽零气泡切换）
    wire [LEN_W-1:0] wr_len_norm = (wr_len == {LEN_W{1'b0}}) ? {{(LEN_W-1){1'b0}}, 1'b1} :
                                   (wr_len > BB_W)           ? BB_W : wr_len;
    wire [LEN_W-1:0] cur_wlen    = (wfill_beat == {BW{1'b0}}) ? wr_len_norm : wslot_len[wfill_slot];
    wire             wfill_start = wbuf_we && (wfill_beat == {BW{1'b0}});
    wire             wfill_last  = wbuf_we && ((wfill_beat * BPB + BPB) >= cur_wlen);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wfill_slot    <= 1'b0;
            wfill_beat    <= {BW{1'b0}};
            wslot_addr[0] <= {AW{1'b0}};
            wslot_addr[1] <= {AW{1'b0}};
            wslot_len[0]  <= {LEN_W{1'b0}};
            wslot_len[1]  <= {LEN_W{1'b0}};
        end else if (wbuf_we) begin
            if (wfill_beat == {BW{1'b0}}) begin
                wslot_addr[wfill_slot] <= wr_addr;
                wslot_len[wfill_slot]  <= wr_len_norm;
            end
            if (wfill_last) begin
                wfill_beat <= {BW{1'b0}};
                wfill_slot <= ~wfill_slot;
            end else begin
                wfill_beat <= wfill_beat + 1'b1;
            end
        end
    end

    //------------------------------------------------------------------ 用户读通道登记（防双槽同拍误双接）
    // rd_accept 为寄存单拍脉冲，门控 !rd_accept 防止调用方在 rd_accept 当拍撤 rd_req 前被次槽重复接纳
    wire             rd_free     = init_done && !rslot_busy[racc_slot] && !rd_accept;
    wire             rd_accept_w = rd_req && rd_free;
    wire [LEN_W-1:0] rd_len_norm = (rd_len == {LEN_W{1'b0}}) ? {{(LEN_W-1){1'b0}}, 1'b1} :
                                   (rd_len > BB_W)           ? BB_W : rd_len;

    wire [BCW-1:0] rout_beat_ext = {{(BCW-BW){1'b0}}, rout_beat};
    wire           drain_done    = drain_busy && rd_valid && rd_ready &&
                                   (rout_beat_ext == (drain_beats - {{(BCW-1){1'b0}}, 1'b1}));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            racc_slot     <= 1'b0;
            rslot_addr[0] <= {AW{1'b0}};
            rslot_addr[1] <= {AW{1'b0}};
            rslot_len[0]  <= {LEN_W{1'b0}};
            rslot_len[1]  <= {LEN_W{1'b0}};
            rd_accept     <= 1'b0;
        end else begin
            rd_accept <= 1'b0;
            if (rd_accept_w) begin
                rslot_addr[racc_slot] <= rd_addr;
                rslot_len[racc_slot]  <= rd_len_norm;
                racc_slot             <= ~racc_slot;
                rd_accept             <= 1'b1;
            end
        end
    end

    //------------------------------------------------------------------ 槽位依赖与仲裁判定
    // 同方向严格 FIFO，跨方向通过每槽位 2-bit 依赖位图保证全槽位重叠 RAW/WAR 不乱序
    wire can_wr_issue = wslot_full[wsend_slot] && (w_dep_r[wsend_slot] == 2'b00);
    wire can_rd_issue = rslot_pend[rrecv_slot] && (r_dep_w[rrecv_slot] == 2'b00);

    // 供主 FSM 写回依赖位图用的重叠检测
    wire wnew_ov_r0 = (EN_ACCEPT_ORDER != 0) && rslot_pend[0] && !(r_phy_done && !rrecv_slot) &&
                      f_overlap(wr_addr, wr_len_norm, rslot_addr[0], rslot_len[0]);
    wire wnew_ov_r1 = (EN_ACCEPT_ORDER != 0) && rslot_pend[1] && !(r_phy_done &&  rrecv_slot) &&
                      f_overlap(wr_addr, wr_len_norm, rslot_addr[1], rslot_len[1]);

    wire rnew_ov_w0 = (EN_ACCEPT_ORDER != 0) && (
                        (wslot_res[0] && !(w_phy_done && !wsend_slot) &&
                         f_overlap(rd_addr, rd_len_norm, wslot_addr[0], wslot_len[0])) ||
                        (wfill_start && !wfill_slot &&
                         f_overlap(rd_addr, rd_len_norm, wr_addr, wr_len_norm))
                      );
    wire rnew_ov_w1 = (EN_ACCEPT_ORDER != 0) && (
                        (wslot_res[1] && !(w_phy_done &&  wsend_slot) &&
                         f_overlap(rd_addr, rd_len_norm, wslot_addr[1], wslot_len[1])) ||
                        (wfill_start &&  wfill_slot &&
                         f_overlap(rd_addr, rd_len_norm, wr_addr, wr_len_norm))
                      );

    //------------------------------------------------------------------ 主状态机（事务引擎）
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= S_PWRWAIT;
            pwcnt         <= {PWC_W{1'b0}};
            id_retry      <= 2'd0;
            idcnt         <= 1'b0;
            init_done     <= 1'b0;
            dbg_info      <= 8'd0;
            o_qpi_mode    <= 1'b0;
            o_txn_req     <= 1'b0;
            o_txn_wr      <= 1'b0;
            o_txn_cmd     <= 8'd0;
            o_txn_addr    <= 24'd0;
            o_txn_len     <= 16'd0;
            qcmd          <= 1'b0;
            prologue_done <= 1'b0;
            o_wbyte       <= 8'd0;
            o_wbyte_valid <= 1'b0;
            o_rbyte_ready <= 1'b0;
            wsend_idx     <= {CW{1'b0}};
            rcnt          <= {CW{1'b0}};
            last_served_wr<= 1'b0;
            wr_txn_err_r  <= 1'b0;
            rd_txn_err_r  <= 1'b0;
            wr_done       <= 1'b0;
            wr_err        <= 1'b0;
            done_latch    <= 1'b0;
            wsend_slot    <= 1'b0;
            wslot_res     <= 2'b00;
            wslot_full    <= 2'b00;
            rrecv_slot    <= 1'b0;
            rslot_pend    <= 2'b00;
            rslot_err     <= 2'b00;
            w_dep_r[0]    <= 2'b00;
            w_dep_r[1]    <= 2'b00;
            r_dep_w[0]    <= 2'b00;
            r_dep_w[1]    <= 2'b00;
            idbuf[0]      <= 8'd0;
            idbuf[1]      <= 8'd0;
        end else begin
            wr_done <= 1'b0;

            // ---- 独立每槽状态更新（允许同拍一槽完成、另一槽装满/登记，不用 if/else if）----
            if (w_phy_done) begin
                wslot_res[wsend_slot]  <= 1'b0;
                wslot_full[wsend_slot] <= 1'b0;
                wsend_slot             <= ~wsend_slot;
                r_dep_w[0][wsend_slot] <= 1'b0;
                r_dep_w[1][wsend_slot] <= 1'b0;
            end
            if (wfill_start) begin
                wslot_res[wfill_slot]  <= 1'b1;
                w_dep_r[wfill_slot]    <= {wnew_ov_r1, wnew_ov_r0};
            end
            if (wfill_last) begin
                wslot_full[wfill_slot] <= 1'b1;
            end

            if (r_phy_done) begin
                rslot_pend[rrecv_slot] <= 1'b0;
                rslot_err[rrecv_slot]  <= rd_txn_err_r || i_txn_err;
                rrecv_slot             <= ~rrecv_slot;
                w_dep_r[0][rrecv_slot] <= 1'b0;
                w_dep_r[1][rrecv_slot] <= 1'b0;
            end
            if (rd_accept_w) begin
                rslot_pend[racc_slot]  <= 1'b1;
                r_dep_w[racc_slot]     <= {rnew_ov_w1, rnew_ov_w0};
            end

            if (i_txn_err)
                dbg_info[1] <= 1'b1;

            case (state)
                //------------------------------------------------ 上电等待 tPU
                S_PWRWAIT: begin
                    if (pwcnt >= INIT_CYCLES[PWC_W-1:0]) begin
                        pwcnt      <= {PWC_W{1'b0}};
                        o_txn_wr   <= 1'b0;
                        o_txn_cmd  <= CMD_RSTEN;
                        qcmd       <= 1'b0;
                        o_txn_addr <= 24'd0;
                        o_txn_len  <= 16'd0;
                        o_txn_req  <= 1'b1;
                        state      <= S_I66;
                    end else
                        pwcnt <= pwcnt + 1'b1;
                end

                //------------------------------------------------ init: 66
                S_I66: if (i_txn_gnt) begin
                    o_txn_req <= 1'b0;
                    state     <= S_I66W;
                end
                S_I66W: if (i_txn_done || done_latch) begin
                    done_latch <= 1'b0;
                    if (!prologue_done) begin
                        o_txn_cmd <= CMD_RSTEN;
                        qcmd      <= 1'b1;
                        o_txn_req <= 1'b1;
                        state     <= S_I66Q;
                    end else begin
                        o_txn_cmd <= CMD_RST;
                        o_txn_req <= 1'b1;
                        state     <= S_I99;
                    end
                end

                //------------------------------------------------ init: 99
                S_I99: if (i_txn_gnt) begin
                    o_txn_req <= 1'b0;
                    state     <= S_I99W;
                end
                S_I99W: if (i_txn_done || done_latch) begin
                    done_latch <= 1'b0;
                    o_txn_cmd  <= CMD_RDID;
                    o_txn_addr <= 24'd0;
                    o_txn_len  <= 16'd2;
                    o_txn_req  <= 1'b1;
                    idcnt      <= 1'b0;
                    state      <= S_I9F;
                end

                //------------------------------------------------ init: 9F 读ID
                S_I9F: if (i_txn_gnt) begin
                    o_txn_req     <= 1'b0;
                    o_rbyte_ready <= 1'b1;
                    state         <= S_I9FRUN;
                end
                S_I9FRUN: begin
                    if (i_txn_done)
                        done_latch <= 1'b1;
                    if (i_rbyte_valid) begin
                        idbuf[idcnt] <= i_rbyte;
                        idcnt        <= ~idcnt;
                        if (idcnt)
                            state <= S_I9FCK;
                    end
                end
                S_I9FCK: begin
                    o_rbyte_ready <= 1'b0;
                    if (i_txn_done || done_latch) begin
                        done_latch <= 1'b0;
                        if (idbuf[1] == KGD_PASS) begin
                            o_txn_cmd <= CMD_EQPI;
                            o_txn_len <= 16'd0;
                            o_txn_req <= 1'b1;
                            state     <= S_I35;
                        end else if (id_retry == INIT_RETRY-1) begin
                            dbg_info[0] <= 1'b1;
                            o_txn_req   <= 1'b0;
                            state       <= S_FAIL;
                        end else begin
                            id_retry   <= id_retry + 1'b1;
                            o_txn_cmd  <= CMD_RSTEN;
                            o_txn_len  <= 16'd0;
                            o_txn_req  <= 1'b1;
                            idcnt      <= 1'b0;
                            state      <= S_I66;
                        end
                    end
                end

                //------------------------------------------------ init: 66(QPI) -> 99(QPI)
                S_I66Q: if (i_txn_gnt) begin
                    o_txn_req <= 1'b0;
                    state     <= S_I66QW;
                end
                S_I66QW: if (i_txn_done || done_latch) begin
                    done_latch <= 1'b0;
                    o_txn_cmd  <= CMD_RST;
                    o_txn_req  <= 1'b1;
                    state      <= S_I99Q;
                end
                S_I99Q: if (i_txn_gnt) begin
                    o_txn_req <= 1'b0;
                    state     <= S_I99QW;
                end
                S_I99QW: if (i_txn_done || done_latch) begin
                    done_latch   <= 1'b0;
                    qcmd         <= 1'b0;
                    prologue_done<= 1'b1;
                    o_txn_cmd    <= CMD_RSTEN;
                    o_txn_req    <= 1'b1;
                    state        <= S_I66;
                end

                //------------------------------------------------ init: 35 进 QPI
                S_I35: if (i_txn_gnt) begin
                    o_txn_req <= 1'b0;
                    state     <= S_I35W;
                end
                S_I35W: if (i_txn_done || done_latch) begin
                    done_latch <= 1'b0;
                    o_qpi_mode <= 1'b1;
                    init_done  <= 1'b1;
                    state      <= S_IDLE;
                end

                //------------------------------------------------ 空闲/仲裁（全槽位依赖保序 + 非重叠轮转）
                S_IDLE: begin
                    if (can_wr_issue && (!can_rd_issue || !last_served_wr)) begin
                        o_txn_wr       <= 1'b1;
                        o_txn_cmd      <= CMD_QWR;
                        o_txn_addr     <= {{(24-AW){1'b0}}, wslot_addr[wsend_slot]};
                        o_txn_len      <= {{(16-LEN_W){1'b0}}, wslot_len[wsend_slot]};
                        o_txn_req      <= 1'b1;
                        wsend_idx      <= {CW{1'b0}};
                        last_served_wr <= 1'b1;
                        state          <= S_WREQ;
                    end else if (can_rd_issue) begin
                        o_txn_wr       <= 1'b0;
                        o_txn_cmd      <= CMD_QRD;
                        o_txn_addr     <= {{(24-AW){1'b0}}, rslot_addr[rrecv_slot]};
                        o_txn_len      <= {{(16-LEN_W){1'b0}}, rslot_len[rrecv_slot]};
                        o_txn_req      <= 1'b1;
                        rcnt           <= {CW{1'b0}};
                        last_served_wr <= 1'b0;
                        state          <= S_RREQ;
                    end
                end

                //------------------------------------------------ 写事务
                S_WREQ: if (i_txn_gnt) begin
                    o_txn_req     <= 1'b0;
                    o_wbyte       <= wbuf_rd_byte;
                    o_wbyte_valid <= 1'b1;
                    wsend_idx     <= {CW{1'b0}};
                    wr_txn_err_r  <= 1'b0;
                    state         <= S_WSEND;
                end
                S_WSEND: begin
                    if (i_txn_done)
                        done_latch <= 1'b1;
                    if (i_txn_err)
                        wr_txn_err_r <= 1'b1;
                    if (i_txn_done && i_txn_err) begin
                        // PHY 异常提前终止：立即收口进 S_WDONE 释放槽位并上报 wr_err，防止永久挂死
                        o_wbyte_valid <= 1'b0;
                        state         <= S_WDONE;
                    end else if (i_wbyte_ready) begin
                        if (wsend_idx == (wslot_len[wsend_slot] - 1'b1)) begin
                            o_wbyte_valid <= 1'b0;
                            state         <= S_WDONE;
                        end else begin
                            wsend_idx <= wsend_idx + 1'b1;
                            o_wbyte   <= wbuf_rd_byte;
                        end
                    end
                end
                S_WDONE: begin
                    if (i_txn_err)
                        wr_txn_err_r <= 1'b1;
                    if (i_txn_done || done_latch) begin
                        done_latch <= 1'b0;
                        wr_done    <= 1'b1;
                        wr_err     <= wr_txn_err_r || i_txn_err;
                        state      <= S_IDLE;
                    end
                end

                //------------------------------------------------ 读事务
                S_RREQ: if (i_txn_gnt) begin
                    o_txn_req     <= 1'b0;
                    o_rbyte_ready <= 1'b1;
                    rd_txn_err_r  <= 1'b0;
                    state         <= S_RRECV;
                end
                S_RRECV: begin
                    if (i_txn_done)
                        done_latch <= 1'b1;
                    if (i_txn_err)
                        rd_txn_err_r <= 1'b1;
                    if (i_txn_done && i_txn_err) begin
                        // PHY 异常提前终止：立即进 S_RDONE 标记 rslot_err 并由 drain 补齐拍数，防止永久挂死
                        o_rbyte_ready <= 1'b0;
                        state         <= S_RDONE;
                    end else if (i_rbyte_valid) begin
                        rcnt <= rcnt + 1'b1;
                        if (rcnt == (rslot_len[rrecv_slot] - 1'b1)) begin
                            o_rbyte_ready <= 1'b0;
                            state         <= S_RDONE;
                        end
                    end
                end
                S_RDONE: begin
                    if (i_txn_err)
                        rd_txn_err_r <= 1'b1;
                    if (i_txn_done || done_latch) begin
                        done_latch <= 1'b0;
                        state      <= S_IDLE;
                    end
                end

                //------------------------------------------------ init 失败锁定
                S_FAIL: begin
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    //------------------------------------------------------------------ 读流出 FSM（双槽独立持久态）
    wire [LEN_W:0] rdrain_len_pad = {1'b0, rslot_len[rdrain_slot]} + BPB - 1;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_valid    <= 1'b0;
            rd_data     <= {DW{1'b0}};
            rd_err      <= 1'b0;
            rout_beat   <= {BW{1'b0}};
            drain_beats <= {BCW{1'b0}};
            drain_busy  <= 1'b0;
            rdrain_slot <= 1'b0;
            rslot_busy  <= 2'b00;
            rslot_ready <= 2'b00;
        end else begin
            // 独立置位（允许同拍一槽流出完成、另一槽登记或 PHY 就绪）
            if (rd_accept_w)
                rslot_busy[racc_slot] <= 1'b1;
            if (r_phy_done)
                rslot_ready[rrecv_slot] <= 1'b1;

            if (drain_start) begin
                drain_beats             <= rdrain_len_pad[LEN_W:BPS];
                rout_beat               <= {BW{1'b0}};
                rd_data                 <= rbuf_rd_word;
                rd_err                  <= rslot_err[rdrain_slot];
                rd_valid                <= 1'b1;
                drain_busy              <= 1'b1;
                rslot_ready[rdrain_slot]<= 1'b0;
            end else if (drain_busy && rd_valid && rd_ready) begin
                if (rout_beat_ext == (drain_beats - {{(BCW-1){1'b0}}, 1'b1})) begin
                    rd_valid               <= 1'b0;
                    drain_busy             <= 1'b0;
                    rslot_busy[rdrain_slot]<= 1'b0;
                    rdrain_slot            <= ~rdrain_slot;
                end else begin
                    rout_beat <= rout_beat + 1'b1;
                    rd_data   <= rbuf_rd_word;
                end
            end
        end
    end

    assign o_txn_qcmd = qcmd;
    assign cal_pass = 1'b1;
    assign wr_full  = (wslot_res != 2'b00);  // 任一写槽在途即置 1，保障上层写排空屏障语义
    assign rd_busy  = (rslot_busy != 2'b00);

endmodule
