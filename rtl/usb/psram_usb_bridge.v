`timescale 1ns / 1ps
//=============================================================================================
// psram_usb_bridge : XillyUSB 32bit 通道 <-> PSRAM native 口桥（bus_clk 单时钟域）
//
// 用法（PC 侧，Git Bash）：
//   写：dd if=data.bin   of=\\\\.\\xillyusb_00_write_32 bs=32k
//   读：dd if=\\\\.\\xillyusb_00_read_32 of=out.bin bs=32k
// 语义：两通道各自独立的自动递增地址指针，通道 open 的下降沿归零。
//       写：PC 字节流按 32B 装配成 burst 写入 PSRAM（非 32B 倍数尾部在通道关闭时丢弃）
//       读：持续从 PSRAM 读出（读指针自增），PC 读多少取多少
// 无 FIFO IP：写侧 8 字累积器 + 读侧 32 字读出缓冲（BRAM），流控用 xillyusb 的 full/empty。
//=============================================================================================

module psram_usb_bridge #(
    parameter integer AW = 23
)(
    input  wire                bus_clk,
    input  wire                rst_n,

    // ---- xillyusb user_w_write_32（PC -> PSRAM）----
    input  wire                w_wren,
    input  wire [31:0]         w_data,
    output wire                w_full,
    input  wire                w_open,

    // ---- xillyusb user_r_read_32（PSRAM -> PC）----
    input  wire                r_rden,       // xillyusb 取数（对队头弹出）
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

    localparam [5:0] LEN32 = 6'd32;
    // rd_len is supplied by the top-level mux, not a bridge output.
    assign r_eof  = 1'b0;

    //================================================================-- 写路径：16 字环形 FIFO -> 32B burst
    // [O1] 重构：wacc+skid 两级组装在 IP FIFO 全空冲击（PC ~1GB/s、组流零间隙）下
    // 2 深 skid 不足（板上 16MB 实测 50% burst 交替内容错）。改为 16 字真 FIFO：
    //   · 入队无门控（物理满才拒）——IP 的 full 视角滞后在途 2 字由阈值裕量吸收
    //   · w_full = occ>=14（留 2 字吸收 IP 滞后在途）
    //   · 攒满 8 字即推 32B burst（8 拍，每拍弹一字）
    reg [31:0]  wfifo [0:31];
    reg [5:0]   whead, wtail;              // 6 位自由跑，模 64 差即占用
    wire [5:0]  wocc = whead - wtail;      // 0..32
    reg         pushing;                   // burst 推送中
    reg [2:0]   pbcnt;                     // 本 burst 已握手拍数
    reg [23:0]  wptr;
    reg         wrestart;
    reg         wissue_d;                  // 末拍接受->core wbuf_full 置位的 1 拍空窗屏蔽

    assign w_full = pushing || (wocc >= 6'd24);  // [O1fix-ip] 推块期间也拉 full：仅阈值式背压时 IP 连续 DMA 大流量会挂 stream（板上 8MB 冲击 wren 归零实锤）；推块节拍与主线版（wissue 期 full=1）一致
    // 写→读顺序屏障（P1）：任何写未提交到芯片前，禁止读预取发起。
    wire write_pending = pushing || wissue_d || wr_busy || (wocc != 6'd0);

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            whead <= 6'd0; wtail <= 6'd0; pushing <= 1'b0; pbcnt <= 3'd0;
            wptr <= 24'd0; wrestart <= 1'b0; wissue_d <= 1'b0;
            wr_valid <= 1'b0; wr_addr <= 24'd0; wr_data <= 32'd0;
        end else begin
            wissue_d <= pushing;
            // 入队：物理未满即收（IP 滞后在途由 full 阈值裕量保证不溢出）
            if (w_wren && w_open && wocc != 6'd32) begin
                wfifo[whead[4:0]] <= w_data;
                whead <= whead + 6'd1;
            end
            if (!w_open) wrestart <= 1'b1;
            // [O1fix-close2] 清零由 wrestart 驱动（不再依赖 !w_open）：close 后 FIFO 成组
            // 数据排空期间 wptr 保持递增；排空完成（wocc<8 且无在推）即清零并撤销 wrestart。
            // 若 reopen 先到也不受影响——wrestart 残留至清零完成，保证重开首组地址为 0。
            if (!pushing && wrestart && wocc < 6'd8) begin
                whead    <= 6'd0;
                wtail    <= 6'd0;
                wptr     <= 24'd0;
                wrestart <= 1'b0;
            end else if (!pushing && wocc >= 6'd8) begin
                // 发起 32B burst：首字 + addr
                wr_addr  <= wptr;
                wr_valid <= 1'b1;
                wr_data  <= wfifo[wtail[4:0]];
                wtail    <= wtail + 6'd1;
                pbcnt    <= 3'd0;          // [O1fix] 从 0 起数：完成拍恰为第 8 次握手
                pushing  <= 1'b1;
            end else if (pushing) begin
                if (wr_ready) begin
                    if (pbcnt == 3'd7) begin
                        // [O1fix-close] 排空期间 wptr 必须保持递增：close 后 FIFO 里的
                        // 后续成组数据仍要按原地址序列写（旧逻辑此刻归零 -> 后续组全写
                        // addr0 覆盖首组，集成 TB 135 笔引擎事务最后一笔 addr=0 实锤）。
                        // 归零仅由下方"FIFO<8 清空"分支执行（此时无成组数据残留）。
                        wptr     <= wptr + 24'd32;
                        wr_valid <= 1'b0;
                        pushing  <= 1'b0;
                        pbcnt    <= 3'd0;
                    end else begin
                        pbcnt    <= pbcnt + 3'd1;
                        wr_data  <= wfifo[wtail[4:0]];
                        wtail    <= wtail + 6'd1;
                    end
                end
            end
        end
    end

    //================================================================-- 读路径：读前取 -> 32 字缓冲 -> PC（FWFT）
    reg [31:0] rbuf [0:31];
    reg [5:0]  rwc, rrc;
    reg [1:0]  rflight;                    // [O2] 在飞读事务数（0..2，outstanding 预取）
    reg [2:0]  rinflight_beats;            // 当前回流事务的 8 个 32bit 返回拍
    reg [23:0] rptr;
    reg [1:0]  ropen_d;
    reg        raccepted;
    reg        rdiscard;
    reg        rden_d;                     // [P11] IP 在 rden 次拍才采样 r_data（ILA 实测）：
                                           // pop 延迟一拍，保证 IP 次拍采到的仍是队头字

    // [P11c] 占用计算：rwc/rrc 为 6 位自由跑环形计数（模 64），占用必须用同宽度
    // 减法取模差——7 位扩展减法在 rwc 回绕（63->0）瞬间产生大数假占用（实测 avail=66
    // -> empty 错 0 -> 每圈边界 IP 多读一字）。rden_d 在途扣减用比较式防第二次下溢。
    wire [5:0] occ6 = rwc - rrc;                      // 模 64 差 = 真实占用（0..63）
    assign r_empty = (occ6 <= {5'b0, rden_d});        // 在途请求耗尽即空
    assign r_data  = rbuf[rrc[4:0]];       // 头字保持到 pop 落地次拍——IP 次拍采样正中
    // rd_ready 为输入：由顶层提供（桥读缓冲足额，恒可收，见顶层 mux）

    wire [5:0] rbuf_occ = occ6 - {5'b0, rden_d};   // 预取门控视角（模差再扣在途）

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            rwc <= 6'd0; rrc <= 6'd0; rflight <= 2'd0; rptr <= 24'd0;
            ropen_d <= 2'b00;
            rd_req <= 1'b0; rd_addr <= 24'd0;
            rinflight_beats <= 3'd0;
            raccepted <= 1'b0;
            rdiscard <= 1'b0;
            rden_d <= 1'b0;
        end else begin
            ropen_d <= {ropen_d[0], r_open};
            rden_d <= r_rden && !r_empty && r_open;   // [P11] ILA 实测 IP rden 全程 empty=0：
                                                        // 组合 empty 门控成立，仅 pop 需延迟一拍
            if (!r_open) begin                     // 通道关闭：指针归零、清缓冲
                rwc <= 6'd0; rrc <= 6'd0;
                rdiscard <= 1'b1;
                rd_req <= 1'b0;
                    rptr <= 24'd0;
            end else begin
                //------------------------------------------------ 发起读前取（仅通道 open；缓冲 <=16 字且无在飞；写屏障清后）
                if (r_open && rflight != 2'd2 && !write_pending && rbuf_occ <= 6'd24) begin
                    rd_addr <= rptr;
                    rd_req  <= 1'b1;
                    rflight <= rflight + 2'd1;
                    rinflight_beats <= 3'd0;
                    raccepted <= 1'b0;
                    rdiscard <= 1'b0;
                end
                //------------------------------------------------ PC 取数（[P11] 延迟一拍弹：IP 次拍采样 r_data 正中头字）
                // [P11b] avail==0 时的 rden_d 是幽灵在途（数据已耗尽），不得推进 rrc（防 rrc>rwc 负占用）
                if (rden_d && occ6 != 6'd0)
                    rrc <= rrc + 1'b1;
            end
            if (rd_accept && rd_req) begin
                rd_req <= 1'b0;
                raccepted <= 1'b1;
            end
            // rd_accept is registered: after withdrawing req, retain one cycle
            // for an acceptance generated on the same edge as channel close.
            if (rflight != 2'd0 && (rdiscard || !r_open) && !rd_req &&
                !raccepted && !rd_accept) rflight <= rflight - 2'd1;   // 未接受的在飞撤销
            // Accepted transfers must drain even while closed or reopened.
            if (rflight != 2'd0 && rd_valid && rd_ready) begin
                if (r_open && !rdiscard) begin
                    rbuf[rwc[4:0]] <= rd_data;
                    rwc <= rwc + 1'b1;
                end
                rinflight_beats <= rinflight_beats + 1'b1;
                if (rinflight_beats == 3'd7) begin
                    rflight <= rflight - 2'd1;          // 一笔回流完成
                    raccepted <= 1'b0;
                    rptr <= (rdiscard || !r_open) ? 24'd0 : rptr + 24'd32;
                end
            end
        end
    end

endmodule
