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

    //================================================================-- 读路径：显式单 outstanding（1-in-flight）-> 32 字缓冲 -> PC（FWFT）
    reg [31:0] rbuf [0:31];
    reg [5:0]  rwc, rrc;
    localparam [1:0] R_IDLE   = 2'd0,
                     R_REQ    = 2'd1,
                     R_DATA   = 2'd2,
                     R_CANCEL = 2'd3;
    reg [1:0]  rstate;
    wire [1:0] rflight = (rstate == R_IDLE) ? 2'd0 : 2'd1;  // 兼容顶层调试读取
    reg [2:0]  rinflight_beats;            // 当前回流事务的 8 个 32bit 返回拍
    reg [23:0] rptr;
    reg        rdiscard;                   // 本笔在飞读事务的丢弃标志（关流期间置位，排空后清零）
    reg        rden_d;                     // [P11] IP 在 rden 次拍才采样 r_data（ILA 实测）

    wire [5:0] occ6 = rwc - rrc;                      // 模 64 差 = 真实占用（0..63）
    assign r_empty = (occ6 <= {5'b0, rden_d});        // 在途请求耗尽即空
    assign r_data  = rbuf[rrc[4:0]];                  // 头字保持到 pop 落地次拍

    // 饱和扣减在途 rden_d，防止 occ6==0 && rden_d==1 时 6 位下溢为 63
    wire [5:0] rbuf_occ = (occ6 > {5'b0, rden_d}) ? (occ6 - {5'b0, rden_d}) : 6'd0;

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            rwc <= 6'd0; rrc <= 6'd0; rstate <= R_IDLE; rptr <= 24'd0;
            rd_req <= 1'b0; rd_addr <= 24'd0;
            rinflight_beats <= 3'd0;
            rdiscard <= 1'b0;
            rden_d <= 1'b0;
        end else begin
            rden_d <= r_rden && !r_empty && r_open;

            if (!r_open) begin
                rwc <= 6'd0;
                rrc <= 6'd0;
                rptr <= 24'd0;
            end else if (rden_d && occ6 != 6'd0) begin
                rrc <= rrc + 1'b1;
            end

            case (rstate)
                R_IDLE: begin
                    rd_req   <= 1'b0;
                    rdiscard <= 1'b0;
                    if (r_open && !write_pending && rbuf_occ <= 6'd24) begin
                        rd_addr         <= rptr;
                        rd_req          <= 1'b1;
                        rinflight_beats <= 3'd0;
                        rstate          <= R_REQ;
                    end
                end

                R_REQ: begin
                    if (!r_open) begin
                        rd_req   <= 1'b0;
                        rdiscard <= 1'b1;
                        if (rd_accept) begin
                            rinflight_beats <= 3'd0;
                            rstate          <= R_DATA;
                        end else begin
                            // rd_accept 为寄存输出：撤 req 后保留 1 拍观察是否同沿已被 core 接受
                            rstate          <= R_CANCEL;
                        end
                    end else if (rd_accept) begin
                        rd_req          <= 1'b0;
                        rptr            <= rptr + 24'd32;
                        rinflight_beats <= 3'd0;
                        rstate          <= R_DATA;
                    end
                end

                R_CANCEL: begin
                    rd_req <= 1'b0;
                    if (rd_accept) begin
                        rinflight_beats <= 3'd0;
                        rdiscard        <= 1'b1;
                        rstate          <= R_DATA;
                    end else begin
                        rdiscard <= 1'b0;
                        rstate   <= R_IDLE;
                    end
                end

                R_DATA: begin
                    rd_req <= 1'b0;
                    if (!r_open)
                        rdiscard <= 1'b1;
                    if (rd_valid && rd_ready) begin
                        if (r_open && !rdiscard) begin
                            rbuf[rwc[4:0]] <= rd_data;
                            rwc            <= rwc + 1'b1;
                        end
                        if (rinflight_beats == 3'd7) begin
                            rinflight_beats <= 3'd0;
                            rdiscard        <= 1'b0;
                            rstate          <= R_IDLE;
                        end else begin
                            rinflight_beats <= rinflight_beats + 1'b1;
                        end
                    end
                end

                default: rstate <= R_IDLE;
            endcase
        end
    end

endmodule
