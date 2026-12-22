`timescale 1ns / 1ps
//=============================================================================================
// psram_native_cdc : 可插拔 PSRAM Native 异步跨时钟桥（sys_clk <-> ram_clk）
//
// 架构（4 路分布式 LUTRAM async_fifo，全 FWFT=1，0 BRAM）：
//  1. u_cmd_fifo   (sys -> ram): {is_write(1), addr(AW), len(LEN_W)}，统一提交写段与读请求，
//                                严格保持 sys_clk 侧接受顺序（RAW/WAR/WAW 跨时钟保序）
//  2. u_wdata_fifo (sys -> ram): 32-bit 写数据流；仅在写段末拍才向 u_cmd_fifo 提交命令，
//                                RAM 侧逐拍检查 !wdata_empty 以免疫 CMD/WDATA Gray 指针偏斜
//  3. u_rdata_fifo (ram -> sys): {rd_err(1), rd_data(DW)}，与前向通道完全解耦无死锁
//  4. u_wcpl_fifo  (ram -> sys): {wr_err(1)}，承载 m_wr_done 写落盘完成脉冲与 PHY 错误传播
//
// 复位约定：
//  · sys_rst_n / ram_rst_n 须由统一系统复位源经各时钟域“异步置位、同步释放”复位桥产生，
//    确保两端不会单独热复位导致 FIFO 指针失步。
//=============================================================================================

`default_nettype none

module psram_native_cdc #(
    parameter integer DW          = 32,
    parameter integer AW          = 23,
    parameter integer BURST_BYTES = 32,
    parameter integer CMD_AW      = 3,                                  // 深度 8
    parameter integer WCPL_AW     = 3,                                  // 深度 8（>= 上游 4-credit）
    parameter integer WDATA_AW    = (BURST_BYTES <= 32) ? 5 : 7,        // B<=32:32字; B=64..256:128字
    parameter integer RDATA_AW    = (BURST_BYTES <= 32) ? 5 : 7         // B<=32:32字; B=64..256:128字
)(
    // ---- sys_clk 域（对接 psram_axi4_to_native 或用户逻辑）----
    input  wire                                  sys_clk,
    input  wire                                  sys_rst_n,

    input  wire [AW-1:0]                         s_wr_addr,
    input  wire [$clog2(BURST_BYTES+1)-1:0]      s_wr_len,
    input  wire [DW-1:0]                         s_wr_data,
    input  wire                                  s_wr_valid,
    output wire                                  s_wr_ready,
    output wire                                  s_wr_done,
    output wire                                  s_wr_err,

    input  wire [AW-1:0]                         s_rd_addr,
    input  wire [$clog2(BURST_BYTES+1)-1:0]      s_rd_len,
    input  wire                                  s_rd_req,
    output wire                                  s_rd_accept,
    output wire [DW-1:0]                         s_rd_data,
    output wire                                  s_rd_valid,
    input  wire                                  s_rd_ready,
    output wire                                  s_rd_err,
    output wire                                  s_init_done,

    // ---- ram_clk 域（对接 psram_ctrl_core）----
    input  wire                                  ram_clk,
    input  wire                                  ram_rst_n,

    output wire [AW-1:0]                         m_wr_addr,
    output wire [$clog2(BURST_BYTES+1)-1:0]      m_wr_len,
    output wire [DW-1:0]                         m_wr_data,
    output wire                                  m_wr_valid,
    input  wire                                  m_wr_ready,
    input  wire                                  m_wr_done,
    input  wire                                  m_wr_err,

    output wire [AW-1:0]                         m_rd_addr,
    output wire [$clog2(BURST_BYTES+1)-1:0]      m_rd_len,
    output wire                                  m_rd_req,
    input  wire                                  m_rd_accept,
    input  wire [DW-1:0]                         m_rd_data,
    input  wire                                  m_rd_valid,
    output wire                                  m_rd_ready,
    input  wire                                  m_rd_err,
    input  wire                                  m_init_done
);

    localparam integer LEN_W  = $clog2(BURST_BYTES + 1);
    localparam integer CNT_W  = (LEN_W > 2) ? (LEN_W - 1) : 2;
    localparam integer CMD_DW = 1 + AW + LEN_W;

    // -------------------------------------------------------------------------
    // 1. m_init_done -> s_init_done 2-FF 同步器
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg init_done_s1, init_done_s2;

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            init_done_s1 <= 1'b0;
            init_done_s2 <= 1'b0;
        end else begin
            init_done_s1 <= m_init_done;
            init_done_s2 <= init_done_s1;
        end
    end
    assign s_init_done = init_done_s2;

    // -------------------------------------------------------------------------
    // 2. 4 路异步 FIFO 信号声明
    // -------------------------------------------------------------------------
    wire              cmd_wr_en, cmd_wr_full;
    wire [CMD_DW-1:0] cmd_wr_data;
    wire              cmd_rd_en, cmd_rd_empty;
    wire [CMD_DW-1:0] cmd_rd_data;

    wire              wdata_wr_en, wdata_wr_full;
    wire [DW-1:0]     wdata_wr_data;
    wire              wdata_rd_en, wdata_rd_empty;
    wire [DW-1:0]     wdata_rd_data;

    wire              rdata_wr_en, rdata_wr_full;
    wire [DW:0]       rdata_wr_data;
    wire              rdata_rd_en, rdata_rd_empty;
    wire [DW:0]       rdata_rd_data;

    wire              wcpl_wr_en, wcpl_wr_full;
    wire              wcpl_wr_data;
    wire              wcpl_rd_en, wcpl_rd_empty;
    wire              wcpl_rd_data;

    async_fifo #(
        .DW         (CMD_DW),
        .AW         (CMD_AW),
        .AFULL_MARG (2),
        .FWFT       (1)
    ) u_cmd_fifo (
        .wr_clk   (sys_clk),
        .wr_rst_n (sys_rst_n),
        .wr_en    (cmd_wr_en),
        .wr_data  (cmd_wr_data),
        .wr_full  (cmd_wr_full),
        .wr_afull (),
        .rd_clk   (ram_clk),
        .rd_rst_n (ram_rst_n),
        .rd_en    (cmd_rd_en),
        .rd_data  (cmd_rd_data),
        .rd_empty (cmd_rd_empty)
    );

    async_fifo #(
        .DW         (DW),
        .AW         (WDATA_AW),
        .AFULL_MARG (2),
        .FWFT       (1)
    ) u_wdata_fifo (
        .wr_clk   (sys_clk),
        .wr_rst_n (sys_rst_n),
        .wr_en    (wdata_wr_en),
        .wr_data  (wdata_wr_data),
        .wr_full  (wdata_wr_full),
        .wr_afull (),
        .rd_clk   (ram_clk),
        .rd_rst_n (ram_rst_n),
        .rd_en    (wdata_rd_en),
        .rd_data  (wdata_rd_data),
        .rd_empty (wdata_rd_empty)
    );

    async_fifo #(
        .DW         (DW + 1),
        .AW         (RDATA_AW),
        .AFULL_MARG (2),
        .FWFT       (1)
    ) u_rdata_fifo (
        .wr_clk   (ram_clk),
        .wr_rst_n (ram_rst_n),
        .wr_en    (rdata_wr_en),
        .wr_data  (rdata_wr_data),
        .wr_full  (rdata_wr_full),
        .wr_afull (),
        .rd_clk   (sys_clk),
        .rd_rst_n (sys_rst_n),
        .rd_en    (rdata_rd_en),
        .rd_data  (rdata_rd_data),
        .rd_empty (rdata_rd_empty)
    );

    async_fifo #(
        .DW         (1),
        .AW         (WCPL_AW),
        .AFULL_MARG (2),
        .FWFT       (1)
    ) u_wcpl_fifo (
        .wr_clk   (ram_clk),
        .wr_rst_n (ram_rst_n),
        .wr_en    (wcpl_wr_en),
        .wr_data  (wcpl_wr_data),
        .wr_full  (wcpl_wr_full),
        .wr_afull (),
        .rd_clk   (sys_clk),
        .rd_rst_n (sys_rst_n),
        .rd_en    (wcpl_rd_en),
        .rd_data  (wcpl_rd_data),
        .rd_empty (wcpl_rd_empty)
    );

    // -------------------------------------------------------------------------
    // 3. SYS 侧：写段逐拍入 WDATA、末拍提交 CMD；读请求经 CMD 提交
    // -------------------------------------------------------------------------
    reg               s_wr_in_seg;
    reg [AW-1:0]      s_wr_seg_addr;
    reg [LEN_W-1:0]   s_wr_seg_len;
    reg [CNT_W-1:0]   s_wr_rem_beats;

    wire [LEN_W:0]    s_wr_len_p3   = {1'b0, s_wr_len} + {{(LEN_W-1){1'b0}}, 2'd3};
    wire [CNT_W-1:0]  s_wr_words_b0 = s_wr_len_p3[LEN_W:2];
    wire              s_wr_b0_last  = (s_wr_words_b0 <= {{(CNT_W-1){1'b0}}, 1'b1});
    wire              s_wr_is_last  = s_wr_in_seg ? (s_wr_rem_beats <= {{(CNT_W-1){1'b0}}, 1'b1})
                                                  : s_wr_b0_last;

    // 严格遵守握手规则：末拍（含单拍写）同时门控 !wdata_wr_full && !cmd_wr_full，且不依赖 s_wr_valid
    assign s_wr_ready    = sys_rst_n && (s_wr_is_last ? (!wdata_wr_full && !cmd_wr_full) : !wdata_wr_full);

    wire   s_wr_fire     = sys_rst_n && s_wr_valid && s_wr_ready;
    wire   s_wr_commit   = s_wr_fire && s_wr_is_last;

    assign wdata_wr_en   = s_wr_fire;
    assign wdata_wr_data = s_wr_data;

    // 读提交在无活跃写段且非写末拍提交时直通 CMD FIFO，不与写段交错
    assign s_rd_accept   = sys_rst_n && s_init_done && s_rd_req && !s_wr_in_seg && !s_wr_commit && !cmd_wr_full;

    assign cmd_wr_en     = s_wr_commit || s_rd_accept;
    assign cmd_wr_data   = s_wr_commit
                           ? {1'b1, (s_wr_in_seg ? s_wr_seg_addr : s_wr_addr),
                                    (s_wr_in_seg ? s_wr_seg_len  : s_wr_len)}
                           : {1'b0, s_rd_addr, s_rd_len};

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            s_wr_in_seg    <= 1'b0;
            s_wr_seg_addr  <= {AW{1'b0}};
            s_wr_seg_len   <= {LEN_W{1'b0}};
            s_wr_rem_beats <= {CNT_W{1'b0}};
        end else if (s_wr_fire) begin
            if (!s_wr_in_seg) begin
                if (!s_wr_b0_last) begin
                    s_wr_in_seg    <= 1'b1;
                    s_wr_seg_addr  <= s_wr_addr;
                    s_wr_seg_len   <= s_wr_len;
                    s_wr_rem_beats <= s_wr_words_b0 - {{(CNT_W-1){1'b0}}, 1'b1};
                end
            end else begin
                if (s_wr_rem_beats <= {{(CNT_W-1){1'b0}}, 1'b1})
                    s_wr_in_seg    <= 1'b0;
                else
                    s_wr_rem_beats <= s_wr_rem_beats - {{(CNT_W-1){1'b0}}, 1'b1};
            end
        end
    end

    // SYS 侧返回通路：完全独立于前向 CMD/WDATA 满状态
    assign s_wr_done   = sys_rst_n && !wcpl_rd_empty;
    assign s_wr_err    = wcpl_rd_data;
    assign wcpl_rd_en  = sys_rst_n && !wcpl_rd_empty;

    assign s_rd_valid  = sys_rst_n && !rdata_rd_empty;
    assign s_rd_err    = rdata_rd_data[DW];
    assign s_rd_data   = rdata_rd_data[DW-1:0];
    assign rdata_rd_en = sys_rst_n && !rdata_rd_empty && s_rd_ready;

    // -------------------------------------------------------------------------
    // 4. RAM 侧：按 CMD FIFO 严格顺序驱动 psram_ctrl_core 写/读接口
    // -------------------------------------------------------------------------
    wire             cmd_is_wr = cmd_rd_data[AW + LEN_W];
    wire [AW-1:0]    cmd_addr  = cmd_rd_data[LEN_W +: AW];
    wire [LEN_W-1:0] cmd_len   = cmd_rd_data[LEN_W-1:0];

    wire [LEN_W:0]   cmd_len_p3 = {1'b0, cmd_len} + {{(LEN_W-1){1'b0}}, 2'd3};
    wire [CNT_W-1:0] cmd_words  = (cmd_len_p3[LEN_W:2] == {CNT_W{1'b0}})
                                  ? {{(CNT_W-1){1'b0}}, 1'b1}
                                  : cmd_len_p3[LEN_W:2];

    reg              m_wr_active;
    reg [AW-1:0]     m_wr_addr_r;
    reg [LEN_W-1:0]  m_wr_len_r;
    reg [CNT_W-1:0]  m_wr_rem_r;

    reg              m_rd_active;
    reg [AW-1:0]     m_rd_addr_r;
    reg [LEN_W-1:0]  m_rd_len_r;

    wire cmd_pop_wr  = ram_rst_n && !m_wr_active && !m_rd_active && !cmd_rd_empty && cmd_is_wr;
    wire cmd_pop_rd  = ram_rst_n && !m_wr_active && !m_rd_active && !cmd_rd_empty && !cmd_is_wr;
    assign cmd_rd_en = cmd_pop_wr || cmd_pop_rd;

    // 读命令经 1 级寄存打拍输出（切断 u_cmd_fifo LUTRAM -> core r_dep_w 关键路径），
    // 并门控 !m_rd_accept 杜绝 psram_ctrl_core 1 拍寄存 rd_accept 引发二次误接
    assign m_rd_req  = ram_rst_n && m_rd_active && !m_rd_accept;
    assign m_rd_addr = m_rd_addr_r;
    assign m_rd_len  = m_rd_len_r;

    // 写数据逐拍检查 !wdata_rd_empty，容忍 CMD/WDATA 独立 Gray 同步偏斜
    assign m_wr_valid  = ram_rst_n && m_wr_active && !wdata_rd_empty;
    assign m_wr_addr   = m_wr_addr_r;
    assign m_wr_len    = m_wr_len_r;
    assign m_wr_data   = wdata_rd_data;
    assign wdata_rd_en = m_wr_valid && m_wr_ready;

    always @(posedge ram_clk or negedge ram_rst_n) begin
        if (!ram_rst_n) begin
            m_wr_active <= 1'b0;
            m_wr_addr_r <= {AW{1'b0}};
            m_wr_len_r  <= {LEN_W{1'b0}};
            m_wr_rem_r  <= {CNT_W{1'b0}};
            m_rd_active <= 1'b0;
            m_rd_addr_r <= {AW{1'b0}};
            m_rd_len_r  <= {LEN_W{1'b0}};
        end else if (!m_wr_active && !m_rd_active) begin
            if (cmd_pop_wr) begin
                m_wr_active <= 1'b1;
                m_wr_addr_r <= cmd_addr;
                m_wr_len_r  <= cmd_len;
                m_wr_rem_r  <= cmd_words;
            end else if (cmd_pop_rd) begin
                m_rd_active <= 1'b1;
                m_rd_addr_r <= cmd_addr;
                m_rd_len_r  <= cmd_len;
            end
        end else if (m_wr_active) begin
            if (wdata_rd_en) begin
                if (m_wr_rem_r <= {{(CNT_W-1){1'b0}}, 1'b1})
                    m_wr_active <= 1'b0;
                else
                    m_wr_rem_r  <= m_wr_rem_r - {{(CNT_W-1){1'b0}}, 1'b1};
            end
        end else if (m_rd_active) begin
            if (m_rd_accept)
                m_rd_active <= 1'b0;
        end
    end

    // RAM 侧返回写入：WR_CPL & RDATA
    assign wcpl_wr_en    = ram_rst_n && m_wr_done;
    assign wcpl_wr_data  = m_wr_err;

    assign m_rd_ready    = ram_rst_n && !rdata_wr_full;
    assign rdata_wr_en   = ram_rst_n && m_rd_valid && !rdata_wr_full;
    assign rdata_wr_data = {m_rd_err, m_rd_data};

endmodule

`default_nettype wire
