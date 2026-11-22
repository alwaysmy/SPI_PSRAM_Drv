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

    //================================================================-- 写路径：8 字累积 -> 32B burst
    reg [31:0]  wacc [0:7];
    reg [2:0]   wcnt;
    reg         wissue;
    reg [23:0]  wptr;
    reg [2:0]   wsend;
    reg [1:0]   wopen_d;
    reg         wrestart;
    reg         wissue_d;                  // wissue 拖 1 拍：堵"末拍接受->wfill_done->wbuf_full 置位"的空窗
    reg [31:0]  wskid0, wskid1;            // [P10b] 2 字暂存：IP full 采样滞后 1 拍 + 呈现节拍，
    reg [1:0]   wskid_n;                    // 推块期间最多 2 个字漏网（板上实测），1 深装不下第 2 个

    // [P10] w_full=wissue 有拒收窗口：桥在 wcnt==7 那拍升 wissue（非阻塞），主机在该拍采样
    // full 仍为 0、下一拍呈现第 9 字——旧代码在 wissue 分支丢弃它（每 burst 边界丢 1 字，
    // 且 wacc[0] 从此不再被覆盖=stale）。改为发送期间到达的字一律暂存，推块尾并入下一组首字。
    assign w_full = wissue || (wskid_n != 2'd0);   // 发送中或持有暂存字即拒收
    // 写→读顺序屏障（P1）：任何写未提交到芯片前，禁止读预取发起。
    // wr_busy=core wbuf_full，S_WDONE（QSPI 写完成+tCPH 守卫）才清零；关闭后的尾部
    // 部分块下一拍即被丢弃，wissue_d 覆盖提交登记的 1 拍空窗。
    wire write_pending = wissue || wissue_d || wr_busy || (wcnt != 3'd0) || (wskid_n != 2'd0);
    wire wlast = wissue && wr_ready && (wsend == 3'd7);   // [P10b] 推块结束拍（并入分支专用）

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            wcnt <= 3'd0; wissue <= 1'b0; wptr <= 24'd0; wsend <= 3'd0;
            wopen_d <= 2'b00;
            wrestart <= 1'b0;
            wissue_d <= 1'b0;
            wskid0 <= 32'd0; wskid1 <= 32'd0; wskid_n <= 2'd0;
            wr_valid <= 1'b0; wr_addr <= 24'd0; wr_data <= 32'd0;
        end else begin
            wopen_d <= {wopen_d[0], w_open};
            wissue_d <= wissue;
            if (!w_open) wrestart <= 1'b1;
            if (!wissue && !w_open) begin            // 仅未满整块的尾部可以丢弃
                wcnt     <= 3'd0;
                wissue   <= 1'b0;
                wr_valid <= 1'b0;
                wskid_n  <= 2'd0;
                wptr     <= 24'd0;
            end else if (wissue) begin
                //------------------------------------------------ 向 core 推 32B burst（8 拍）
                if (wr_ready) begin
                    if (wsend == 3'd7) begin
                        wr_valid <= 1'b0;
                        wissue   <= 1'b0;
                        // [P10b] 暂存字 + 结束拍当拍到达的字（wlast，与捕获分支互斥）一并按序并入
                        case ({wskid_n, w_wren & w_open})
                            3'b000: wcnt <= 3'd0;
                            3'b001: begin wacc[0] <= w_data;                            wcnt <= 3'd1; end
                            3'b010: begin wacc[0] <= wskid0;                            wcnt <= 3'd1; end
                            3'b011: begin wacc[0] <= wskid0; wacc[1] <= w_data;         wcnt <= 3'd2; end
                            3'b100: begin wacc[0] <= wskid0; wacc[1] <= wskid1;         wcnt <= 3'd2; end
                            default:begin wacc[0] <= wskid0; wacc[1] <= wskid1;
                                          wacc[2] <= w_data;                            wcnt <= 3'd3; end
                        endcase
                        wskid_n  <= 2'd0;
                        wptr     <= (wrestart || !w_open) ? 24'd0 : wptr + 24'd32;
                        wrestart <= 1'b0;
                    end else begin
                        wsend   <= wsend + 1'b1;
                        wr_data <= wacc[wsend + 1'b1];
                    end
                end
            end else if (w_wren && w_open && wskid_n == 2'd0) begin
                wrestart <= 1'b0;
                wacc[wcnt] <= w_data;
                if (wcnt == 3'd7) begin
                    // 第 8 字收齐 -> 发起 32B burst（首拍 {addr,len,word0}）
                    wr_addr  <= wptr;
                    wr_valid <= 1'b1;
                    wr_data  <= wacc[0];
                    wsend    <= 3'd0;
                    wissue   <= 1'b1;
                end else
                    wcnt <= wcnt + 1'b1;
            end
            // [P10b] 发送期间到达的字（full 滞后漏网）进 2 字队列；结束拍（wlast）由并入
            // 分支统一处理，避免 wskid_n 双驱动——与捕获分支互斥
            if (wissue && w_wren && w_open && wskid_n != 2'd2 && !wlast) begin
                case (wskid_n)
                    2'd0: wskid0 <= w_data;
                    2'd1: wskid1 <= w_data;
                endcase
                wskid_n <= wskid_n + 2'd1;
            end
        end
    end

    //================================================================-- 读路径：读前取 -> 32 字缓冲 -> PC（FWFT）
    reg [31:0] rbuf [0:31];
    reg [5:0]  rwc, rrc;
    reg        rinflight;                  // 读事务已登记（含在途回流）
    reg [2:0]  rinflight_beats;            // 32B burst 的 8 个 32bit 返回拍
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
            rwc <= 6'd0; rrc <= 6'd0; rinflight <= 1'b0; rptr <= 24'd0;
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
                if (r_open && !rinflight && !write_pending && rbuf_occ <= 6'd16) begin
                    rd_addr <= rptr;
                    rd_req  <= 1'b1;
                    rinflight <= 1'b1;
                    rinflight_beats <= 3'd0;
                    raccepted <= 1'b0;
                    rdiscard <= 1'b0;
                end
                //------------------------------------------------ PC 取数（[P11] 延迟一拍弹：IP 次拍采样 r_data 正中头字）
                // [P11b] avail==0 时的 rden_d 是幽灵在途（数据已耗尽），不得推进 rrc（防 rrc>rwc 负占用）
                if (rden_d && occ6 != 6'd0)
                    rrc <= rrc + 1'b1;
            end
            if (rd_accept && rinflight) begin
                rd_req <= 1'b0;
                raccepted <= 1'b1;
            end
            // rd_accept is registered: after withdrawing req, retain one cycle
            // for an acceptance generated on the same edge as channel close.
            if (rinflight && (rdiscard || !r_open) && !rd_req &&
                !raccepted && !rd_accept) rinflight <= 1'b0;
            // Accepted transfers must drain even while closed or reopened.
            if (rinflight && rd_valid && rd_ready) begin
                if (r_open && !rdiscard) begin
                    rbuf[rwc[4:0]] <= rd_data;
                    rwc <= rwc + 1'b1;
                end
                rinflight_beats <= rinflight_beats + 1'b1;
                if (rinflight_beats == 3'd7) begin
                    rinflight <= 1'b0;
                    raccepted <= 1'b0;
                    rptr <= (rdiscard || !r_open) ? 24'd0 : rptr + 24'd32;
                end
            end
        end
    end

endmodule
