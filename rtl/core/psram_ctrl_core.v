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
    parameter integer DW           = 32,    // 用户数据位宽（8 的倍数）
    parameter integer AW           = 23,    // 字节地址位宽（8MB）
    parameter integer BURST_BYTES  = 32,    // 单笔事务最大字节数，须为 (DW/8) 的整数倍
    parameter integer CLK_FREQ_MHZ = 50,    // ram_clk 频率，用于 tPU 计时
    parameter integer INIT_US      = 150,   // 上电初始化等待（datasheet tPU>=150us）
    parameter integer INIT_RETRY   = 3      // 读ID重试次数
)(
    input  wire                clk,
    input  wire                rst_n,

    // 用户写通道：第一拍 {wr_addr, wr_len, wr_data}，随后 ceil(wr_len/BPB) 拍纯数据
    input  wire [AW-1:0]       wr_addr,
    input  wire [$clog2(BURST_BYTES+1)-1:0] wr_len,  // 本笔字节数 1~BURST_BYTES
    input  wire [DW-1:0]       wr_data,
    input  wire                wr_valid,
    output wire                wr_ready,

    // 用户读通道：rd_req 置起（可脉冲），被接受时 rd_accept 打一拍；
    // 数据稍后按序流出 ceil(rd_len/BPB) 拍，末拍高位字节无意义，用户以 rd_ready 反压
    input  wire [AW-1:0]       rd_addr,
    input  wire [$clog2(BURST_BYTES+1)-1:0] rd_len,
    input  wire                rd_req,
    output reg                 rd_accept,
    output reg  [DW-1:0]       rd_data,
    output reg                 rd_valid,
    input  wire                rd_ready,

    // 状态
    output reg                 init_done,
    output wire                cal_pass,     // 预留（>84MHz 训练，当前恒 1）
    output reg  [7:0]          dbg_info,     // bit0=ID校验失败锁定 bit1=PHY事务错误
    output wire                wr_full,      // 写缓冲占用（用户可做流控参考）
    output wire                rd_busy,      // 读槽位占用（从登记到数据流出）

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
    localparam integer CW    = f_clog2(BURST_BYTES);      // 字节计数宽
    localparam integer BW    = f_clog2(BEATS);            // 拍计数宽
    localparam integer INIT_CYCLES = INIT_US * CLK_FREQ_MHZ;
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

    //------------------------------------------------------------------ 缓冲（分布式 LUTRAM）
    // wbuf: BEATS x DW 单写口单读口分布式 RAM（避免 64x8 寄存器阵列与 64:1 MUX）
    // rbuf: BPB 组 BEATS x 8 分银行分布式 RAM（1B/clk 写、DW/clk 并行读）
    (* ram_style = "distributed" *) reg [DW-1:0] wbuf [0:BEATS-1];
    reg [7:0] idbuf[0:1];                              // Read ID 专用（MFID + KGD）

    reg                 wbuf_full;                     // 写缓冲已装满一整笔，等待/正在发送
    reg [BW-1:0]        wfill_beat;                    // 装填拍计数
    reg [CW-1:0]        wsend_idx;                     // 发送字节计数

    reg                 rslot_busy;                    // 读槽位被占用（从接受请求到数据流出完毕）
    reg                 rpend;                         // 读请求已登记，等待发起事务
    reg [CW-1:0]        rcnt;                          // 接收字节计数

    // 读流出（独立于事务引擎，用户不取数不阻塞写事务）
    reg                 rbuf_ready;                    // 主状态机 -> 流出FSM：数据就绪
    reg                 drain_busy;                    // 流出FSM占用 rbuf（新读事务须等待）
    reg [BW-1:0]        rout_beat;                     // 流出拍计数
    reg [BW-1:0]        drain_beats;                   // 本笔流出总拍数 = ceil(rq_len/BPB)

    reg                 last_served_wr;                // 写/读轮转仲裁
    reg                 done_latch;                    // done 可能早于最后字节到达（PHY 相关），锁存
    // 单写者方案：wbuf_full/rpend 全部由主 FSM 写；
    // 装填/登记块锁存 wreq_*/rq_*（在 wbuf_full/rslot_busy 期间保持稳定，无需二次拷贝）
    reg                 qcmd;                          // 当前纯命令的 QPI 格式标志
    reg                 prologue_done;                 // init 双格式前导完成标志
    reg                 wfill_done;                    // 装填块 -> 主FSM：写块收满
    reg  [AW-1:0]       wreq_addr;                     // 装填块锁存的写请求地址
    reg  [LEN_W-1:0]    wreq_len;                      // 装填块锁存的写请求长度
    reg                 rd_rq;                         // 登记块 -> 主FSM：读请求登记
    reg  [AW-1:0]       rq_addr;                       // 登记块锁存的读地址
    reg  [LEN_W-1:0]    rq_len;                        // 登记块锁存的读长度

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

    //------------------------------------------------------------------ 分布式 RAM 读写端口
    wire          wbuf_we      = init_done && wr_valid && !wbuf_full && !wfill_done;
    wire [CW-1:0] wsend_next   = wsend_idx + {{(CW-1){1'b0}}, 1'b1};
    wire [CW-1:0] wbuf_rd_idx  = (state == S_WREQ) ? {CW{1'b0}} : wsend_next;
    wire [DW-1:0] wbuf_rd_word;
    wire [7:0]    wbuf_rd_byte;

    always @(posedge clk) begin
        if (wbuf_we)
            wbuf[wfill_beat] <= wr_data;
    end

    generate
        if (BPB == 1) begin : g_wrd1
            assign wbuf_rd_word = wbuf[wbuf_rd_idx];
            assign wbuf_rd_byte = wbuf_rd_word[7:0];
        end else begin : g_wrdn
            assign wbuf_rd_word = wbuf[wbuf_rd_idx[CW-1:BPS]];
            assign wbuf_rd_byte = wbuf_rd_word[{wbuf_rd_idx[BPS-1:0], 3'b000} +: 8];
        end
    endgenerate

    wire [BW-1:0] rout_next    = rout_beat + {{(BW-1){1'b0}}, 1'b1};
    wire [BW-1:0] rbuf_rd_beat = (rbuf_ready && !drain_busy) ? {BW{1'b0}} : rout_next;
    wire          rbuf_we_any  = (state == S_RRECV) && i_rbyte_valid;
    wire [DW-1:0] rbuf_rd_word;

    genvar gl;
    generate
        for (gl = 0; gl < BPB; gl = gl + 1) begin : g_rbuf
            (* ram_style = "distributed" *) reg [7:0] mem [0:BEATS-1];
            if (BPB == 1) begin : g_b1
                always @(posedge clk) begin
                    if (rbuf_we_any)
                        mem[rcnt] <= i_rbyte;
                end
            end else begin : g_bn
                localparam [BPS-1:0] LANE_ID = gl;
                always @(posedge clk) begin
                    if (rbuf_we_any && (rcnt[BPS-1:0] == LANE_ID))
                        mem[rcnt[CW-1:BPS]] <= i_rbyte;
                end
            end
            assign rbuf_rd_word[gl*8 +: 8] = mem[rbuf_rd_beat];
        end
    endgenerate

    //------------------------------------------------------------------ 用户写通道装填
    // 第一拍携带 {wr_addr, wr_len}；装满 ceil(wlen/BPB) 拍后 wbuf_full，主状态机取走
    // [P1-fix] 末拍 wfill_done 置位当拍即拉低 wr_ready，消除 wbuf_full 晚一拍生效导致的 1 拍误接收窗口
    assign wr_ready = init_done && !wbuf_full && !wfill_done;
    wire [LEN_W-1:0] cur_wlen = (wfill_beat == 0)
                                ? ((wr_len == 0) ? {{(LEN_W-1){1'b0}},1'b1} : wr_len)
                                : wreq_len;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wfill_beat <= {BW{1'b0}};
            wreq_addr  <= {AW{1'b0}};
            wreq_len   <= {LEN_W{1'b0}};
            wfill_done <= 1'b0;
        end else begin
            wfill_done <= 1'b0;
            if (init_done && wr_valid && !wbuf_full && !wfill_done) begin
                if (wfill_beat == 0) begin
                    wreq_addr <= wr_addr;
                    wreq_len  <= (wr_len == 0) ? {{(LEN_W-1){1'b0}},1'b1} : wr_len;  // len>=1 防呆
                end
                // 填充字节数达到首拍锁存的 cur_wlen（末拍允许多给的字节按 wreq_len 截断）
                if ((wfill_beat*BPB + BPB) >= cur_wlen) begin
                    wfill_beat <= {BW{1'b0}};
                    wfill_done <= 1'b1;
                end else
                    wfill_beat <= wfill_beat + 1'b1;
            end
        end
    end

    //------------------------------------------------------------------ 用户读通道登记
    wire rd_free = init_done && !rslot_busy;

    wire drain_done = drain_busy && rd_valid && rd_ready && (rout_beat == drain_beats-1'b1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rslot_busy <= 1'b0;
            rq_addr    <= {AW{1'b0}};
            rq_len     <= {LEN_W{1'b0}};
            rd_accept  <= 1'b0;
            rd_rq      <= 1'b0;
        end else begin
            rd_accept <= 1'b0;
            rd_rq     <= 1'b0;
            if (rd_req && rd_free) begin
                rq_addr    <= rd_addr;
                rq_len     <= (rd_len == 0) ? {{(LEN_W-1){1'b0}},1'b1} : rd_len;
                rslot_busy <= 1'b1;
                rd_accept  <= 1'b1;
                rd_rq      <= 1'b1;            // 主FSM 登记 rpend（单写者）
            end else if (drain_done) begin
                rslot_busy <= 1'b0;            // 流出完毕释放读槽位（单写者：本块）
            end
        end
    end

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
            done_latch    <= 1'b0;
            rbuf_ready    <= 1'b0;
            wbuf_full     <= 1'b0;
            rpend         <= 1'b0;
            // wfill_done/wreq_*/rd_rq/rq_* 归装填/登记块（各自复位），此处不得重复驱动
            idbuf[0]      <= 8'd0;
            idbuf[1]      <= 8'd0;
        end else begin
            rbuf_ready  <= 1'b0;
            // 单写者：wbuf_full/rpend 只在本块翻转
            if (wfill_done)
                wbuf_full <= 1'b1;
            else if (state == S_WDONE && (i_txn_done || done_latch))
                wbuf_full <= 1'b0;
            if (rd_rq)
                rpend <= 1'b1;
            else if (state == S_RDONE && (i_txn_done || done_latch))
                rpend <= 1'b0;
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
                        qcmd      <= 1'b1;           // 双格式前导：QPI 格式再来一轮
                        o_txn_req <= 1'b1;
                        state     <= S_I66Q;
                    end else begin
                        o_txn_cmd <= CMD_RST;        // 前导已完成：正常 99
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
                    o_txn_len  <= 16'd2;      // MFID + KGD（只校验 KGD；EID 不读，缩短 tCEM）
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
                        if (idcnt)                // 2 字节（MFID+KGD）收齐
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
                            dbg_info[0] <= 1'b1;   // ID 校验失败，锁定
                            o_txn_req   <= 1'b0;
                            state       <= S_FAIL;
                        end else begin
                            id_retry   <= id_retry + 1'b1;
                            // APS1604M 要求 9F 只能"紧跟 Global Reset"使用一次；重试必须先
                            // 重发 66→99（S_I66 起走 SPI 复位，prologue_done=1 时即为 66→99→9F）。
                            // LY68/ESP 无此限制，多一轮复位无副作用。
                            o_txn_cmd  <= CMD_RSTEN;
                            o_txn_len  <= 16'd0;    // 复位是纯命令，避免沿用 9F 的读长度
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
                    qcmd         <= 1'b0;            // 前导完成，回 SPI 格式
                    prologue_done<= 1'b1;
                    o_txn_cmd    <= CMD_RSTEN;       // SPI 格式 66/99 正式复位一轮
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

                //------------------------------------------------ 空闲/仲裁（写读轮转；读须等流出完）
                S_IDLE: begin
                    if (wbuf_full && (!rpend || !last_served_wr)) begin
                        o_txn_wr   <= 1'b1;
                        o_txn_cmd  <= CMD_QWR;
                        o_txn_addr <= wreq_addr;
                        o_txn_len  <= wreq_len;
                        o_txn_req  <= 1'b1;
                        wsend_idx  <= {CW{1'b0}};
                        last_served_wr <= 1'b1;
                        state      <= S_WREQ;
                    end else if (rpend && !drain_busy) begin
                        o_txn_wr   <= 1'b0;
                        o_txn_cmd  <= CMD_QRD;
                        o_txn_addr <= rq_addr;
                        o_txn_len  <= rq_len;
                        o_txn_req  <= 1'b1;
                        rcnt       <= {CW{1'b0}};
                        last_served_wr <= 1'b0;
                        state      <= S_RREQ;
                    end
                end

                //------------------------------------------------ 写事务
                S_WREQ: if (i_txn_gnt) begin
                    o_txn_req     <= 1'b0;
                    o_wbyte       <= wbuf_rd_byte;
                    o_wbyte_valid <= 1'b1;
                    wsend_idx     <= {CW{1'b0}};
                    state         <= S_WSEND;
                end
                S_WSEND: begin
                    if (i_txn_done)
                        done_latch <= 1'b1;
                    if (i_wbyte_ready) begin
                        if (wsend_idx == wreq_len-1'b1) begin
                            o_wbyte_valid <= 1'b0;
                            state         <= S_WDONE;
                        end else begin
                            wsend_idx <= wsend_idx + 1'b1;
                            o_wbyte   <= wbuf_rd_byte;
                        end
                    end
                end
                S_WDONE: if (i_txn_done || done_latch) begin
                    done_latch <= 1'b0;    // wbuf_full 由本块顶部统一翻转
                    state      <= S_IDLE;
                end

                //------------------------------------------------ 读事务
                S_RREQ: if (i_txn_gnt) begin
                    o_txn_req     <= 1'b0;
                    o_rbyte_ready <= 1'b1;
                    state         <= S_RRECV;
                end
                S_RRECV: begin
                    if (i_txn_done)
                        done_latch <= 1'b1;
                    if (i_rbyte_valid) begin
                        rcnt <= rcnt + 1'b1;
                        if (rcnt == rq_len-1'b1) begin
                            o_rbyte_ready <= 1'b0;
                            state         <= S_RDONE;
                        end
                    end
                end
                S_RDONE: if (i_txn_done || done_latch) begin
                    done_latch  <= 1'b0;       // rpend 由本块顶部统一翻转
                    rbuf_ready  <= 1'b1;       // 交给流出 FSM；事务引擎即刻可服务下一笔
                    state      <= S_IDLE;
                end

                //------------------------------------------------ init 失败锁定
                S_FAIL: begin
                    // 停在此状态；dbg_info[0]=1。仅复位可恢复。
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    //------------------------------------------------------------------ 读流出 FSM（独立：不取数不阻塞写事务）
    // rbuf_ready 脉冲启动；rslot_busy 由本块在流出完毕时释放
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_valid    <= 1'b0;
            rd_data     <= {DW{1'b0}};
            rout_beat   <= {BW{1'b0}};
            drain_beats <= {BW{1'b0}};
            drain_busy  <= 1'b0;
        end else begin
            if (rbuf_ready && !drain_busy) begin
                drain_beats <= (rq_len + BPB - 1) >> BPS;  // ceil(rq_len/BPB)
                rout_beat   <= {BW{1'b0}};
                rd_data     <= rbuf_rd_word;
                rd_valid    <= 1'b1;
                drain_busy  <= 1'b1;
            end else if (drain_busy && rd_valid && rd_ready) begin
                if (rout_beat == drain_beats-1'b1) begin
                    rd_valid   <= 1'b0;
                    drain_busy <= 1'b0;                // 槽位释放由登记块按 drain_done 完成
                end else begin
                    rout_beat <= rout_beat + 1'b1;
                    rd_data   <= rbuf_rd_word;
                end
            end
        end
    end

    assign o_txn_qcmd = qcmd;
    assign cal_pass = 1'b1;   // 预留：>84MHz 采样训练通过标志（当前实现为固定频率，恒通过）
    assign wr_full  = wbuf_full;
    assign rd_busy  = rslot_busy;

endmodule
