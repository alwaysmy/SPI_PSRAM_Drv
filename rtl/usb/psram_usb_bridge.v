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
    parameter integer AW              = 23,
    parameter integer BURST_BYTES     = 64,
    parameter integer USER_ADDR_LIMIT = (1 << AW) - 1024  // 顶 1KB [0x7FFC00, 0x800000) 保留给校准/自测
)(
    input  wire                bus_clk,
    input  wire                rst_n,

    // ---- xillyusb / USB3 user_w_write_32（PC -> PSRAM）----
    input  wire                w_wren,
    input  wire [31:0]         w_data,
    output wire                w_full,
    input  wire                w_open,

    // ---- xillyusb / USB3 user_r_read_32（PSRAM -> PC）----
    input  wire                r_rden,       // USB 取数（对队头弹出）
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
    localparam integer FIFO_DEPTH  = (BURST_WORDS * 2 < 32) ? 32 : (BURST_WORDS * 2);
    localparam integer PTR_W       = $clog2(FIFO_DEPTH);
    localparam integer BEAT_W      = $clog2(BURST_WORDS);
    localparam integer WFULL_TH    = FIFO_DEPTH - 8;
    localparam integer RPREF_TH    = FIFO_DEPTH - BURST_WORDS;
    localparam [23:0]  USER_LIM_24 = USER_ADDR_LIMIT[23:0];

    assign r_eof  = 1'b0;

    //================================================================-- 写路径：双缓冲 LUTRAM FIFO -> BURST_BYTES burst
    // 独立同步写块（无 async reset），使 Vivado 综合为分布式 LUTRAM (RAM32M/RAM64M)
    (* ram_style = "distributed" *) reg [31:0] wfifo [0:FIFO_DEPTH-1];
    reg [PTR_W:0]   whead, wtail;
    wire [PTR_W:0]  wocc = whead - wtail;
    reg             pushing;
    reg [BEAT_W-1:0] pbcnt;
    reg [23:0]      wptr;
    reg             wrestart;
    reg             wissue_d;

    wire wfifo_we = w_wren && w_open && (wocc != FIFO_DEPTH[PTR_W:0]);
    always @(posedge bus_clk) begin
        if (wfifo_we)
            wfifo[whead[PTR_W-1:0]] <= w_data;
    end

    assign w_full = !w_open || pushing || (wocc >= WFULL_TH[PTR_W:0]);
    // 写→读顺序屏障（P1）：任何写未提交到芯片前，禁止读预取发起。
    wire write_pending = pushing || wissue_d || wr_busy || (wocc != {(PTR_W+1){1'b0}});

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            whead <= {(PTR_W+1){1'b0}}; wtail <= {(PTR_W+1){1'b0}};
            pushing <= 1'b0; pbcnt <= {BEAT_W{1'b0}};
            wptr <= 24'd0; wrestart <= 1'b0; wissue_d <= 1'b0;
            wr_valid <= 1'b0; wr_addr <= {AW{1'b0}}; wr_data <= 32'd0;
        end else begin
            wissue_d <= pushing;
            if (wfifo_we) begin
                whead <= whead + {{PTR_W{1'b0}}, 1'b1};
            end
            if (!w_open) wrestart <= 1'b1;

            if (!pushing && wrestart && (wocc < BURST_WORDS[PTR_W:0])) begin
                whead    <= {(PTR_W+1){1'b0}};
                wtail    <= {(PTR_W+1){1'b0}};
                wptr     <= 24'd0;
                wrestart <= 1'b0;
            end else if (!pushing && (wocc >= BURST_WORDS[PTR_W:0])) begin
                wr_addr  <= wptr[AW-1:0];
                wr_valid <= 1'b1;
                wr_data  <= wfifo[wtail[PTR_W-1:0]];
                wtail    <= wtail + {{PTR_W{1'b0}}, 1'b1};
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
                        wr_data  <= wfifo[wtail[PTR_W-1:0]];
                        wtail    <= wtail + {{PTR_W{1'b0}}, 1'b1};
                    end
                end
            end
        end
    end

    //================================================================-- 读路径：显式单 outstanding（1-in-flight）-> LUTRAM 缓冲 -> PC（FWFT）
    (* ram_style = "distributed" *) reg [31:0] rbuf [0:FIFO_DEPTH-1];
    reg [PTR_W:0]  rwc, rrc;
    localparam [1:0] R_IDLE   = 2'd0,
                     R_REQ    = 2'd1,
                     R_DATA   = 2'd2,
                     R_CANCEL = 2'd3;
    reg [1:0]      rstate;
    wire [1:0]     rflight = (rstate == R_IDLE) ? 2'd0 : 2'd1;
    reg [BEAT_W-1:0] rinflight_beats;
    reg [23:0]     rptr;
    reg            rdiscard;
    reg            rden_d;

    wire [PTR_W:0] occ6 = rwc - rrc;
    assign r_empty = (occ6 <= {{PTR_W{1'b0}}, rden_d});
    assign r_data  = rbuf[rrc[PTR_W-1:0]];

    wire [PTR_W:0] rbuf_occ = (occ6 > {{PTR_W{1'b0}}, rden_d})
                              ? (occ6 - {{PTR_W{1'b0}}, rden_d})
                              : {(PTR_W+1){1'b0}};

    wire rbuf_we = (rstate == R_DATA) && rd_valid && rd_ready && r_open && !rdiscard;
    always @(posedge bus_clk) begin
        if (rbuf_we)
            rbuf[rwc[PTR_W-1:0]] <= rd_data;
    end

    always @(posedge bus_clk or negedge rst_n) begin
        if (!rst_n) begin
            rwc <= {(PTR_W+1){1'b0}}; rrc <= {(PTR_W+1){1'b0}};
            rstate <= R_IDLE; rptr <= 24'd0;
            rd_req <= 1'b0; rd_addr <= {AW{1'b0}};
            rinflight_beats <= {BEAT_W{1'b0}};
            rdiscard <= 1'b0;
            rden_d <= 1'b0;
        end else begin
            rden_d <= r_rden && !r_empty && r_open;

            if (!r_open) begin
                rwc <= {(PTR_W+1){1'b0}};
                rrc <= {(PTR_W+1){1'b0}};
                rptr <= 24'd0;
            end else if (rden_d && (occ6 != {(PTR_W+1){1'b0}})) begin
                rrc <= rrc + {{PTR_W{1'b0}}, 1'b1};
            end

            case (rstate)
                R_IDLE: begin
                    rd_req   <= 1'b0;
                    rdiscard <= 1'b0;
                    if (r_open && !write_pending && (rbuf_occ <= RPREF_TH[PTR_W:0])) begin
                        rd_addr         <= rptr[AW-1:0];
                        rd_req          <= 1'b1;
                        rinflight_beats <= {BEAT_W{1'b0}};
                        rstate          <= R_REQ;
                    end
                end

                R_REQ: begin
                    if (!r_open) begin
                        rd_req   <= 1'b0;
                        rdiscard <= 1'b1;
                        if (rd_accept) begin
                            rinflight_beats <= {BEAT_W{1'b0}};
                            rstate          <= R_DATA;
                        end else begin
                            rstate          <= R_CANCEL;
                        end
                    end else if (rd_accept) begin
                        rd_req          <= 1'b0;
                        rptr            <= ((rptr + BURST_BYTES[23:0]) >= USER_LIM_24)
                                           ? 24'd0 : (rptr + BURST_BYTES[23:0]);
                        rinflight_beats <= {BEAT_W{1'b0}};
                        rstate          <= R_DATA;
                    end
                end

                R_CANCEL: begin
                    rd_req <= 1'b0;
                    if (rd_accept) begin
                        rinflight_beats <= {BEAT_W{1'b0}};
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
                            rwc <= rwc + {{PTR_W{1'b0}}, 1'b1};
                        end
                        if (rinflight_beats == BURST_WORDS[BEAT_W-1:0] - {{(BEAT_W-1){1'b0}}, 1'b1}) begin
                            rinflight_beats <= {BEAT_W{1'b0}};
                            rdiscard        <= 1'b0;
                            rstate          <= R_IDLE;
                        end else begin
                            rinflight_beats <= rinflight_beats + {{(BEAT_W-1){1'b0}}, 1'b1};
                        end
                    end
                end

                default: rstate <= R_IDLE;
            endcase
        end
    end

endmodule
