`timescale 1ns / 1ps
//=============================================================================================
// tb_axi4_l2_wb_cache : axi4_l2_wb_cache v2 独立全功能 + 吞吐自检测试台
//
// 时钟：100.00 MHz soc_clk <-> 131.25 MHz ram_clk（对接真实 psram_axi4_async_wrap + PHY + Model）
// 覆盖项：
//   T1. 256 B 读填充 + Early-Restart 边收边吐（验证提前返回 RLAST + 后 3 个 64B 子块 100% L2 Hit）
//   T2. 16-beat 64 B 整行流式写（冷写免 RFO 0 次 PSRAM 读 + 命中 1 拍/字吸收 + 全脏 256 B 合并驱逐）
//   T3. 窄写（8-bit / 16-bit wstrb，含命中窄写与缺失 RFO 窄写）
//   T4. 部分脏（单子块 64B / 连续两子块 128B / 带空洞 sub0+sub2 拆 2 笔 64B）精准驱逐与数据校验
//   T5. flush_req（Clean 模式保留有效 & 清脏；Clean+Inv 模式全失效后从物理 PSRAM 读回校验）
//   T6. USER_ADDR_LIMIT 边界测试（0x7FFB00..0x7FFBFF 合法 OKAY；0x7FFC00 读写 & 跨界写回 SLVERR）
//   T7. 16 KB 模拟 64B-burst 顺序写（纯写 & L1 WA 读+写）与顺序读吞吐统计 + protocol_errs == 0
//=============================================================================================

module tb_axi4_l2_wb_cache;
    reg soc_clk = 1'b0;
    reg ram_clk = 1'b0;
    reg rst_n   = 1'b0;

    always #5.000 soc_clk = ~soc_clk; // 100.00 MHz
    always #3.810 ram_clk = ~ram_clk; // 131.23 MHz

    // ---- Slave 侧驱动（模拟 CPU/Xbar）----
    reg  [3:0]  s_awid    = 4'd0;
    reg  [22:0] s_awaddr  = 23'd0;
    reg  [7:0]  s_awlen   = 8'd0;
    reg  [2:0]  s_awsize  = 3'd2;
    reg  [1:0]  s_awburst = 2'b01;
    reg         s_awvalid = 1'b0;
    wire        s_awready;

    reg  [31:0] s_wdata   = 32'd0;
    reg  [3:0]  s_wstrb   = 4'hF;
    reg         s_wlast   = 1'b0;
    reg         s_wvalid  = 1'b0;
    wire        s_wready;

    wire [3:0]  s_bid;
    wire [1:0]  s_bresp;
    wire        s_bvalid;
    reg         s_bready  = 1'b1;

    reg  [3:0]  s_arid    = 4'd0;
    reg  [22:0] s_araddr  = 23'd0;
    reg  [7:0]  s_arlen   = 8'd0;
    reg  [2:0]  s_arsize  = 3'd2;
    reg  [1:0]  s_arburst = 2'b01;
    reg         s_arvalid = 1'b0;
    wire        s_arready;

    wire [3:0]  s_rid;
    wire [31:0] s_rdata;
    wire [1:0]  s_rresp;
    wire        s_rlast;
    wire        s_rvalid;
    reg         s_rready  = 1'b1;

    // ---- L2 主机口 -> psram_axi4_async_wrap ----
    wire [3:0]  m_awid, m_bid, m_arid, m_rid;
    wire [22:0] m_awaddr, m_araddr;
    wire [7:0]  m_awlen, m_arlen;
    wire [2:0]  m_awsize, m_arsize;
    wire [1:0]  m_awburst, m_bresp, m_arburst, m_rresp;
    wire [31:0] m_wdata, m_rdata;
    wire [3:0]  m_wstrb;
    wire        m_awvalid, m_awready, m_wvalid, m_wready, m_wlast, m_bvalid, m_bready;
    wire        m_arvalid, m_arready, m_rvalid, m_rready, m_rlast;

    reg         flush_req = 1'b0;
    reg         flush_inv = 1'b0;
    wire        flush_busy;
    reg         stat_clr  = 1'b0;
    wire [31:0] stat_hits, stat_misses, stat_wb;

    localparam integer USER_LIM = (1 << 23) - 1024; // 0x7FFC00

    axi4_l2_wb_cache #(
        .ADDR_WIDTH      (23),
        .ID_WIDTH        (4),
        .SET_BITS        (10),
        .USER_ADDR_LIMIT (USER_LIM)
    ) u_dut (
        .clk           (soc_clk),
        .rst_n         (rst_n),
        .s_axi_awid    (s_awid),    .s_axi_awaddr(s_awaddr), .s_axi_awlen(s_awlen),
        .s_axi_awsize  (s_awsize),  .s_axi_awburst(s_awburst), .s_axi_awvalid(s_awvalid), .s_axi_awready(s_awready),
        .s_axi_wdata   (s_wdata),   .s_axi_wstrb(s_wstrb),   .s_axi_wlast(s_wlast), .s_axi_wvalid(s_wvalid), .s_axi_wready(s_wready),
        .s_axi_bid     (s_bid),     .s_axi_bresp(s_bresp),   .s_axi_bvalid(s_bvalid), .s_axi_bready(s_bready),
        .s_axi_arid    (s_arid),    .s_axi_araddr(s_araddr), .s_axi_arlen(s_arlen),
        .s_axi_arsize  (s_arsize),  .s_axi_arburst(s_arburst), .s_axi_arvalid(s_arvalid), .s_axi_arready(s_arready),
        .s_axi_rid     (s_rid),     .s_axi_rdata(s_rdata),   .s_axi_rresp(s_rresp), .s_axi_rlast(s_rlast), .s_axi_rvalid(s_rvalid), .s_axi_rready(s_rready),
        .m_axi_awid    (m_awid),    .m_axi_awaddr(m_awaddr), .m_axi_awlen(m_awlen),
        .m_axi_awsize  (m_awsize),  .m_axi_awburst(m_awburst), .m_axi_awvalid(m_awvalid), .m_axi_awready(m_awready),
        .m_axi_wdata   (m_wdata),   .m_axi_wstrb(m_wstrb),   .m_axi_wlast(m_wlast), .m_axi_wvalid(m_wvalid), .m_axi_wready(m_wready),
        .m_axi_bid     (m_bid),     .m_axi_bresp(m_bresp),   .m_axi_bvalid(m_bvalid), .m_axi_bready(m_bready),
        .m_axi_arid    (m_arid),    .m_axi_araddr(m_araddr), .m_axi_arlen(m_arlen),
        .m_axi_arsize  (m_arsize),  .m_axi_arburst(m_arburst), .m_axi_arvalid(m_arvalid), .m_axi_arready(m_arready),
        .m_axi_rid     (m_rid),     .m_axi_rdata(m_rdata),   .m_axi_rresp(m_rresp), .m_axi_rlast(m_rlast), .m_axi_rvalid(m_rvalid), .m_axi_rready(m_rready),
        .flush_req     (flush_req), .flush_inv(flush_inv),   .flush_busy(flush_busy),
        .stat_clr      (stat_clr),  .stat_hits(stat_hits),   .stat_misses(stat_misses), .stat_wb(stat_wb)
    );

    wire        init_done_sys, ram_init_done, cal_pass, qpi_mode;
    wire [7:0]  dbg_info;
    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;

    psram_axi4_async_wrap #(
        .DATA_WIDTH(32), .ADDR_WIDTH(23), .USER_ADDR_LIMIT(USER_LIM), .ID_WIDTH(4),
        .BURST_BYTES(256), .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131_250_000), .INIT_US(2)
    ) u_psram (
        .sys_clk(soc_clk), .sys_rst_n(rst_n),
        .awid(m_awid), .awaddr(m_awaddr), .awlen(m_awlen), .awsize(m_awsize), .awburst(m_awburst), .awvalid(m_awvalid), .awready(m_awready),
        .wdata(m_wdata), .wstrb(m_wstrb), .wlast(m_wlast), .wvalid(m_wvalid), .wready(m_wready),
        .bid(m_bid), .bresp(m_bresp), .bvalid(m_bvalid), .bready(m_bready),
        .arid(m_arid), .araddr(m_araddr), .arlen(m_arlen), .arsize(m_arsize), .arburst(m_arburst), .arvalid(m_arvalid), .arready(m_arready),
        .rid(m_rid), .rdata(m_rdata), .rresp(m_rresp), .rlast(m_rlast), .rvalid(m_rvalid), .rready(m_rready),
        .init_done(init_done_sys),
        .ram_clk(ram_clk), .ram_rst_n(rst_n), .ram_init_done(ram_init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready), .qpi_mode(qpi_mode)
    );

    wire       psram_csn, psram_sclk;
    wire [3:0] psram_io;
    psram_phy_ddr #(
        .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131_250_000),
        .TCEM_US(5), .TCPH_NS(50), .TCHD_NS(20), .PAGE_BYTES(1024)
    ) u_phy (
        .clk(ram_clk), .rx_clk(ram_clk), .rst_n(rst_n),
        .qpi_mode(qpi_mode), .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(psram_csn), .sclk(psram_sclk), .io(psram_io)
    );

    wire [7:0] proto_errs;
    psram_qspi_model #(.MEM_BYTES(1 << 23), .VERBOSE(0), .TPU_US(2)) u_model (
        .csn(psram_csn), .clk(psram_sclk), .io(psram_io), .protocol_errs(proto_errs)
    );

    // ---- 主机口事务监控器 ----
    integer mon_ar_cnt, mon_aw_cnt;
    integer mon_aw_64, mon_aw_128, mon_aw_192, mon_aw_256;
    integer mon_ar_64, mon_ar_256;
    integer cyc_cnt;
    integer early_s_rlast_cyc, early_m_rlast_cyc;

    always @(posedge soc_clk or negedge rst_n) begin
        if (!rst_n) begin
            cyc_cnt           <= 0;
            mon_ar_cnt        <= 0;
            mon_aw_cnt        <= 0;
            mon_aw_64         <= 0;
            mon_aw_128        <= 0;
            mon_aw_192        <= 0;
            mon_aw_256        <= 0;
            mon_ar_64         <= 0;
            mon_ar_256        <= 0;
            early_s_rlast_cyc <= 0;
            early_m_rlast_cyc <= 0;
        end else begin
            cyc_cnt <= cyc_cnt + 1;
            if (m_arvalid && m_arready) begin
                mon_ar_cnt <= mon_ar_cnt + 1;
                if (m_arlen == 8'd15) mon_ar_64  <= mon_ar_64  + 1;
                if (m_arlen == 8'd63) mon_ar_256 <= mon_ar_256 + 1;
            end
            if (m_awvalid && m_awready) begin
                mon_aw_cnt <= mon_aw_cnt + 1;
                if (m_awlen == 8'd15) mon_aw_64  <= mon_aw_64  + 1;
                if (m_awlen == 8'd31) mon_aw_128 <= mon_aw_128 + 1;
                if (m_awlen == 8'd47) mon_aw_192 <= mon_aw_192 + 1;
                if (m_awlen == 8'd63) mon_aw_256 <= mon_aw_256 + 1;
            end
            if (s_rvalid && s_rready && s_rlast)
                early_s_rlast_cyc <= cyc_cnt;
            if (m_rvalid && m_rready && m_rlast)
                early_m_rlast_cyc <= cyc_cnt;
        end
    end

    integer err_cnt = 0;

    task reset_mon;
        begin
            mon_ar_cnt = 0; mon_aw_cnt = 0;
            mon_aw_64 = 0; mon_aw_128 = 0; mon_aw_192 = 0; mon_aw_256 = 0;
            mon_ar_64 = 0; mon_ar_256 = 0;
        end
    endtask

    task clear_stats;
        begin
            @(posedge soc_clk);
            stat_clr <= 1'b1;
            @(posedge soc_clk);
            stat_clr <= 1'b0;
        end
    endtask

    task do_flush;
        input inv;
        begin
            @(posedge soc_clk);
            flush_req <= 1'b1;
            flush_inv <= inv;
            @(posedge soc_clk);
            flush_req <= 1'b0;
            flush_inv <= 1'b0;
            @(posedge soc_clk);
            while (flush_busy) @(posedge soc_clk);
        end
    endtask

    // 单字写（支持任意 wstrb）
    task axi_wr_word;
        input  [22:0] addr;
        input  [31:0] data;
        input  [3:0]  strb;
        output [1:0]  resp;
        begin
            @(posedge soc_clk);
            s_awid    <= 4'd1;
            s_awaddr  <= addr;
            s_awlen   <= 8'd0;
            s_awsize  <= 3'd2;
            s_awburst <= 2'b01;
            s_awvalid <= 1'b1;
            s_wdata   <= data;
            s_wstrb   <= strb;
            s_wlast   <= 1'b1;
            s_wvalid  <= 1'b1;
            begin : wait_aw_w
                reg aw_d, w_d;
                aw_d = 1'b0; w_d = 1'b0;
                while (!(aw_d && w_d)) begin
                    @(posedge soc_clk);
                    if (!aw_d && s_awvalid && s_awready) begin
                        aw_d = 1'b1;
                        s_awvalid <= 1'b0;
                    end
                    if (!w_d && s_wvalid && s_wready) begin
                        w_d = 1'b1;
                        s_wvalid <= 1'b0;
                        s_wlast  <= 1'b0;
                    end
                end
            end
            while (!s_bvalid) @(posedge soc_clk);
            resp = s_bresp;
        end
    endtask

    // 16-beat (64B) 突发写，按 data_seed + i 填充
    task axi_wr_burst16;
        input  [22:0] addr;
        input  [31:0] seed;
        output [1:0]  resp;
        integer i;
        begin
            @(posedge soc_clk);
            s_awid    <= 4'd2;
            s_awaddr  <= addr;
            s_awlen   <= 8'd15;
            s_awsize  <= 3'd2;
            s_awburst <= 2'b01;
            s_awvalid <= 1'b1;
            s_wdata   <= seed;
            s_wstrb   <= 4'hF;
            s_wlast   <= 1'b0;
            s_wvalid  <= 1'b1;
            i = 0;
            begin : send_b16
                reg aw_d;
                aw_d = 1'b0;
                while (i < 16) begin
                    @(posedge soc_clk);
                    if (!aw_d && s_awvalid && s_awready) begin
                        aw_d = 1'b1;
                        s_awvalid <= 1'b0;
                    end
                    if (s_wvalid && s_wready) begin
                        i = i + 1;
                        if (i < 16) begin
                            s_wdata  <= seed + i;
                            s_wlast  <= (i == 15);
                            s_wvalid <= 1'b1;
                        end else begin
                            s_wvalid <= 1'b0;
                            s_wlast  <= 1'b0;
                        end
                    end
                end
            end
            while (!s_bvalid) @(posedge soc_clk);
            resp = s_bresp;
        end
    endtask

    // 16-beat (64B) 突发读校验（验证每个字 == exp_seed + i）
    task axi_rd_burst16_chk;
        input  [22:0] addr;
        input  [31:0] exp_seed;
        input         check_data;
        input         do_backpressure;
        output [1:0]  resp_or;
        integer i;
        begin
            resp_or = 2'b00;
            @(posedge soc_clk);
            s_arid    <= 4'd3;
            s_araddr  <= addr;
            s_arlen   <= 8'd15;
            s_arsize  <= 3'd2;
            s_arburst <= 2'b01;
            s_arvalid <= 1'b1;
            @(posedge soc_clk);
            while (!(s_arvalid && s_arready)) @(posedge soc_clk);
            s_arvalid <= 1'b0;

            i = 0;
            while (i < 16) begin
                if (do_backpressure && ((i % 3) == 1)) begin
                    s_rready <= 1'b0;
                    @(posedge soc_clk);
                    s_rready <= 1'b1;
                end
                @(posedge soc_clk);
                if (s_rvalid && s_rready) begin
                    resp_or = resp_or | s_rresp;
                    if (check_data && (s_rdata !== (exp_seed + i))) begin
                        $display("  [ERR] RD16 @ 0x%06x[%0d]: got 0x%08x exp 0x%08x",
                                 addr, i, s_rdata, exp_seed + i);
                        err_cnt = err_cnt + 1;
                    end
                    if ((i == 15) && !s_rlast) begin
                        $display("  [ERR] RD16 @ 0x%06x missing RLAST on beat 15", addr);
                        err_cnt = err_cnt + 1;
                    end
                    if ((i < 15) && s_rlast) begin
                        $display("  [ERR] RD16 @ 0x%06x premature RLAST on beat %0d", addr, i);
                        err_cnt = err_cnt + 1;
                    end
                    i = i + 1;
                end
            end
            s_rready <= 1'b1;
        end
    endtask

    // 单字读
    task axi_rd_word;
        input  [22:0] addr;
        output [31:0] data;
        output [1:0]  resp;
        begin
            @(posedge soc_clk);
            s_arid    <= 4'd4;
            s_araddr  <= addr;
            s_arlen   <= 8'd0;
            s_arsize  <= 3'd2;
            s_arburst <= 2'b01;
            s_arvalid <= 1'b1;
            @(posedge soc_clk);
            while (!(s_arvalid && s_arready)) @(posedge soc_clk);
            s_arvalid <= 1'b0;
            @(posedge soc_clk);
            while (!(s_rvalid && s_rready)) @(posedge soc_clk);
            data = s_rdata;
            resp = s_rresp;
        end
    endtask

    reg [1:0]  resp;
    reg [31:0] rdat;
    integer    k, t0, t1, cyc_wr_pure, cyc_wr_wa, cyc_rd_seq, cyc_hit_wr;
    real       bw_wr_pure, bw_wr_wa, bw_rd_seq;

    initial begin
        $display("=== tb_axi4_l2_wb_cache START ===");
        rst_n = 1'b0;
        repeat (20) @(posedge soc_clk);
        rst_n = 1'b1;
        while (!init_done_sys || flush_busy) @(posedge soc_clk);
        $display("[INFO] PSRAM & L2 init done at cycle %0d", cyc_cnt);

        //---------------------------------------------------------------------
        // T2 先写 + T1 验证 256B 读填充 & Early-Restart
        //---------------------------------------------------------------------
        $display("[T2] 64B cold write no-RFO + streaming hit + 256B merged eviction...");
        reset_mon();
        clear_stats();

        // 写满 256B 行 0x000000..0x0000FF（4 个 64B 子块冷写 -> 应触发 0 次 PSRAM 读！）
        axi_wr_burst16(23'h000000, 32'hA000_0000, resp);
        axi_wr_burst16(23'h000040, 32'hA000_0100, resp);
        axi_wr_burst16(23'h000080, 32'hA000_0200, resp);
        axi_wr_burst16(23'h0000C0, 32'hA000_0300, resp);
        if (mon_ar_cnt != 0) begin
            $display("  [ERR] T2: 64B aligned cold writes caused %0d PSRAM reads (expected 0 no-RFO)", mon_ar_cnt);
            err_cnt = err_cnt + 1;
        end else begin
            $display("  [OK] T2a: 4x64B cold writes triggered 0 PSRAM reads (no-RFO verified)");
        end

        // 测试写命中流式拍数（复写 0x000040）
        t0 = cyc_cnt;
        axi_wr_burst16(23'h000040, 32'hA100_0100, resp);
        cyc_hit_wr = cyc_cnt - t0;
        $display("  [OK] T2b: 64B write-hit streaming latency = %0d cycles", cyc_hit_wr);
        if (cyc_hit_wr > 24) begin
            $display("  [ERR] T2b: write-hit too slow (%0d cycles)", cyc_hit_wr);
            err_cnt = err_cnt + 1;
        end

        // 2-Way 组相联验证：先写 +32KB (0x008000) 应落入 Way 1（0 驱逐），再写 +64KB (0x010000) 驱逐 LRU Way 0 -> 单笔 256B (awlen=63)！
        reset_mon();
        axi_wr_burst16(23'h008000, 32'hB000_0000, resp);
        repeat (5) @(posedge soc_clk);
        if (mon_aw_cnt != 0) begin
            $display("  [ERR] T2c-way1: 2-way cache should not evict on 1st conflict (+32KB), got aw=%0d", mon_aw_cnt);
            err_cnt = err_cnt + 1;
        end
        axi_wr_burst16(23'h010000, 32'hB100_0000, resp);
        repeat (5) @(posedge soc_clk);
        if (mon_aw_256 != 1 || mon_aw_cnt != 1) begin
            $display("  [ERR] T2c: full-dirty eviction expected 1x256B AW, got cnt=%0d (256B=%0d, 64B=%0d)",
                     mon_aw_cnt, mon_aw_256, mon_aw_64);
            err_cnt = err_cnt + 1;
        end else begin
            $display("  [OK] T2c: 2-way Way1 non-evict + Way0 full-dirty 256B merged eviction (awlen=63)");
        end

        // 刷盘并清空，为 T1 读缺失 + Early-Restart 做好准备
        do_flush(1'b1);

        //---------------------------------------------------------------------
        // T1: 自适应 64B 随机读 -> 顺序流 256B 读填充 + Early-Restart + 后 3 子块 100% 命中
        //---------------------------------------------------------------------
        $display("[T1] Adaptive 64B random read + sequential 256B fill + Early-Restart + 3x64B L2 hits...");
        // 先做一次随机读 (0x000000 -> 顺序检测器 seq_streak=0 -> 应仅触发 64B 填充)
        reset_mon();
        clear_stats();
        axi_rd_burst16_chk(23'h000000, 32'hA000_0000, 1'b1, 1'b0, resp);
        // 紧接着顺序读 sub 1 (0x000040 -> seq_streak=1)，再读下一 256B 行 0x000100 (先写入再清)
        // 为直接测试 256B Early-Restart，先写好 0x000100..0x0001FF 并刷盘，再从 0x0000C0 -> 0x000100 顺序触发 256B
        axi_wr_burst16(23'h000100, 32'hC000_0000, resp);
        axi_wr_burst16(23'h000140, 32'hC000_0100, resp);
        axi_wr_burst16(23'h000180, 32'hC000_0200, resp);
        axi_wr_burst16(23'h0001C0, 32'hC000_0300, resp);
        do_flush(1'b1);
        // 触发顺序流预热：读 0x0000C0 (64B) -> 紧接读 0x000100 (顺序，触发 256B 满速填充 + Early-Restart!)
        axi_rd_burst16_chk(23'h0000C0, 32'hA000_0300, 1'b1, 1'b0, resp);
        reset_mon();
        clear_stats();
        axi_rd_burst16_chk(23'h000100, 32'hC000_0000, 1'b1, 1'b1, resp);
        // 等 256B 剩余拍填完
        repeat (400) @(posedge soc_clk);
        if (mon_ar_256 < 1) begin
            $display("  [ERR] T1: expected >=1x256B AR fill, got cnt=%0d (256B=%0d)", mon_ar_cnt, mon_ar_256);
            err_cnt = err_cnt + 1;
        end
        if (early_s_rlast_cyc >= early_m_rlast_cyc) begin
            $display("  [ERR] T1: Early-Restart did not fire early (s_rlast=%0d, m_rlast=%0d)",
                     early_s_rlast_cyc, early_m_rlast_cyc);
            err_cnt = err_cnt + 1;
        end else begin
            $display("  [OK] T1a: Early-Restart delivered s_rlast %0d cycles before 256B fill end",
                     early_m_rlast_cyc - early_s_rlast_cyc);
        end

        // 后 3 个 64B 子块应 100% L2 Hit（stat_misses 不增加，stat_hits == 3）
        axi_rd_burst16_chk(23'h000140, 32'hC000_0100, 1'b1, 1'b0, resp);
        axi_rd_burst16_chk(23'h000180, 32'hC000_0200, 1'b1, 1'b0, resp);
        axi_rd_burst16_chk(23'h0001C0, 32'hC000_0300, 1'b1, 1'b0, resp);
        if (stat_hits != 3 || stat_misses != 1) begin
            $display("  [ERR] T1b: expected hits=3 misses=1 on sub-blocks 1..3, got hits=%0d misses=%0d",
                     stat_hits, stat_misses);
            err_cnt = err_cnt + 1;
        end else begin
            $display("  [OK] T1b: sub-blocks 1..3 all hit in L2 (hits=%0d, misses=%0d, bg_pf_ar=%0d)",
                     stat_hits, stat_misses, mon_ar_cnt - 1);
        end

        //---------------------------------------------------------------------
        // T3: 窄写（8-bit / 16-bit wstrb，含命中与缺失 RFO）
        //---------------------------------------------------------------------
        $display("[T3] Narrow writes (8-bit / 16-bit wstrb, hit & miss-RFO)...");
        // 命中窄写：0x000100 原值 0xC000_0000 -> 改 byte 1 为 0x5A, byte 3 为 0xC3 -> 0xC300_5A00
        axi_wr_word(23'h000100, 32'h0000_5A00, 4'b0010, resp);
        axi_wr_word(23'h000100, 32'hC300_0000, 4'b1000, resp);
        axi_rd_word(23'h000100, rdat, resp);
        if (rdat !== 32'hC300_5A00) begin
            $display("  [ERR] T3a hit narrow wr: got 0x%08x exp 0xC3005A00", rdat);
            err_cnt = err_cnt + 1;
        end
        // 缺失窄写（RFO）：先写 0x020100 整字 0x11223344，Clean+Inv 后再半字覆盖高 16 位为 0xBEEF
        axi_wr_word(23'h020100, 32'h1122_3344, 4'b1111, resp);
        do_flush(1'b1);
        axi_wr_word(23'h020100, 32'hBEEF_0000, 4'b1100, resp);
        do_flush(1'b1);
        axi_rd_word(23'h020100, rdat, resp);
        if (rdat !== 32'hBEEF_3344) begin
            $display("  [ERR] T3b miss-RFO narrow wr: got 0x%08x exp 0xBEEF3344", rdat);
            err_cnt = err_cnt + 1;
        end else begin
            $display("  [OK] T3: narrow 8-bit/16-bit hit & miss-RFO verified");
        end

        //---------------------------------------------------------------------
        // T4: 部分脏（单子块 64B、连续两子块 128B、带空洞 sub0+sub2 拆 2 笔 64B）
        //---------------------------------------------------------------------
        $display("[T4] Partial dirty evictions (64B, 128B, hole sub0+sub2 -> 2x64B)...");
        do_flush(1'b1);
        // 4a. 单子块脏 (sub 2 at 0x000280)，填满 Way1 (+32KB) 再用 +64KB 驱逐 Way0
        axi_wr_burst16(23'h000280, 32'h4400_0200, resp);
        axi_wr_burst16(23'h008200, 32'h4480_0000, resp);
        reset_mon();
        axi_wr_burst16(23'h010200, 32'h4500_0000, resp);
        repeat (5) @(posedge soc_clk);
        if (mon_aw_cnt != 1 || mon_aw_64 != 1) begin
            $display("  [ERR] T4a single-sub dirty expected 1x64B AW, got cnt=%0d 64B=%0d", mon_aw_cnt, mon_aw_64);
            err_cnt = err_cnt + 1;
        end
        // 4b. 带空洞脏 (sub 0 + sub 2 at 0x000300, 0x000380)
        axi_wr_burst16(23'h000300, 32'h5500_0000, resp);
        axi_wr_burst16(23'h000380, 32'h5500_0200, resp);
        // 顺带验证同 Tag 读未 valid 的 sub 1（应仅补读 64B，不驱逐 sub 0/2！）
        reset_mon();
        axi_rd_burst16_chk(23'h000340, 32'h0, 1'b0, 1'b0, resp);
        if (mon_aw_cnt != 0 || mon_ar_64 != 1) begin
            $display("  [ERR] T4b same-tag sub-miss expected 0 AW + 1x64B AR, got aw=%0d ar64=%0d", mon_aw_cnt, mon_ar_64);
            err_cnt = err_cnt + 1;
        end
        // 驱逐 set 3 Way0 -> 应拆成 2 笔 64B 写回！
        axi_wr_burst16(23'h008300, 32'h5580_0000, resp);
        reset_mon();
        axi_wr_burst16(23'h010300, 32'h5600_0000, resp);
        repeat (5) @(posedge soc_clk);
        if (mon_aw_cnt != 2 || mon_aw_64 != 2) begin
            $display("  [ERR] T4c hole dirty (sub0+sub2) expected 2x64B AW, got cnt=%0d 64B=%0d", mon_aw_cnt, mon_aw_64);
            err_cnt = err_cnt + 1;
        end
        // 4c. 连续两子块脏 (sub 1 + sub 2 at 0x000440, 0x000480) -> 合并为单笔 128B (awlen=31)
        axi_wr_burst16(23'h000440, 32'h6600_0100, resp);
        axi_wr_burst16(23'h000480, 32'h6600_0200, resp);
        axi_wr_burst16(23'h008400, 32'h6680_0000, resp);
        reset_mon();
        axi_wr_burst16(23'h010400, 32'h6700_0000, resp);
        repeat (5) @(posedge soc_clk);
        if (mon_aw_cnt != 1 || mon_aw_128 != 1) begin
            $display("  [ERR] T4d contiguous 2-sub dirty expected 1x128B AW, got cnt=%0d 128B=%0d", mon_aw_cnt, mon_aw_128);
            err_cnt = err_cnt + 1;
        end
        // 读回校验已驱逐数据无损
        do_flush(1'b1);
        axi_rd_burst16_chk(23'h000280, 32'h4400_0200, 1'b1, 1'b0, resp);
        axi_rd_burst16_chk(23'h000300, 32'h5500_0000, 1'b1, 1'b0, resp);
        axi_rd_burst16_chk(23'h000380, 32'h5500_0200, 1'b1, 1'b0, resp);
        axi_rd_burst16_chk(23'h000440, 32'h6600_0100, 1'b1, 1'b0, resp);
        axi_rd_burst16_chk(23'h000480, 32'h6600_0200, 1'b1, 1'b0, resp);
        $display("  [OK] T4: 64B / 128B / 2x64B-hole evictions & data integrity verified");

        //---------------------------------------------------------------------
        // T5: flush_req Clean vs Clean+Inv
        //---------------------------------------------------------------------
        $display("[T5] flush_req Clean vs Clean+Inv...");
        do_flush(1'b1);
        axi_wr_burst16(23'h000500, 32'h7700_0000, resp);
        reset_mon();
        do_flush(1'b0); // Clean only
        if (mon_aw_cnt != 1) begin
            $display("  [ERR] T5a Clean expected 1 AW, got %0d", mon_aw_cnt);
            err_cnt = err_cnt + 1;
        end
        clear_stats();
        reset_mon();
        axi_rd_burst16_chk(23'h000500, 32'h7700_0000, 1'b1, 1'b0, resp);
        if (stat_hits != 1 || stat_misses != 0 || mon_aw_cnt != 0) begin
            $display("  [ERR] T5b after Clean expected L2 hit & 0 AW, got hits=%0d misses=%0d aw=%0d",
                     stat_hits, stat_misses, mon_aw_cnt);
            err_cnt = err_cnt + 1;
        end
        // Clean 后再次读应 100% Hit（0 AR），再次 Clean 应 0 AW
        reset_mon();
        axi_rd_burst16_chk(23'h000500, 32'h7700_0000, 1'b1, 1'b0, resp);
        do_flush(1'b0);
        if (mon_ar_cnt != 0 || mon_aw_cnt != 0) begin
            $display("  [ERR] T5b after Clean expected 0 AR & 0 AW, got ar=%0d aw=%0d", mon_ar_cnt, mon_aw_cnt);
            err_cnt = err_cnt + 1;
        end
        // Clean+Inv 后再次读应触发 PSRAM AR，且读回数据正确
        do_flush(1'b1);
        reset_mon();
        axi_rd_burst16_chk(23'h000500, 32'h7700_0000, 1'b1, 1'b0, resp);
        if (mon_ar_cnt != 1) begin
            $display("  [ERR] T5c after Clean+Inv expected 1 AR, got %0d", mon_ar_cnt);
            err_cnt = err_cnt + 1;
        end else begin
            $display("  [OK] T5: Clean & Clean+Inv semantics verified");
        end

        //---------------------------------------------------------------------
        // T6: 边界 0x7FFB00..0x7FFC00 与越界 SLVERR
        //---------------------------------------------------------------------
        $display("[T6] USER_ADDR_LIMIT boundary 0x7FFB00..0x7FFC00 & SLVERR...");
        axi_wr_burst16(23'h7FFB00, 32'hF000_0000, resp);
        if (resp != 2'b00) begin $display("  [ERR] T6a 0x7FFB00 wr resp=%b", resp); err_cnt = err_cnt + 1; end
        axi_wr_burst16(23'h7FFBC0, 32'hF000_0300, resp);
        if (resp != 2'b00) begin $display("  [ERR] T6b 0x7FFBC0 wr resp=%b", resp); err_cnt = err_cnt + 1; end
        do_flush(1'b1);
        axi_rd_burst16_chk(23'h7FFB00, 32'hF000_0000, 1'b1, 1'b0, resp);
        if (resp != 2'b00) begin $display("  [ERR] T6c 0x7FFB00 rd resp=%b", resp); err_cnt = err_cnt + 1; end
        axi_rd_burst16_chk(23'h7FFBC0, 32'hF000_0300, 1'b1, 1'b0, resp);
        if (resp != 2'b00) begin $display("  [ERR] T6d 0x7FFBC0 rd resp=%b", resp); err_cnt = err_cnt + 1; end

        // 越界测试：0x7FFC00 读/写 & 0x7FFBC4 跨界 64B 写 -> 必须 SLVERR (2'b10)
        axi_wr_word(23'h7FFC00, 32'hDEAD_BEEF, 4'hF, resp);
        if (resp != 2'b10) begin $display("  [ERR] T6e 0x7FFC00 wr expected SLVERR, got %b", resp); err_cnt = err_cnt + 1; end
        axi_rd_word(23'h7FFC00, rdat, resp);
        if (resp != 2'b10) begin $display("  [ERR] T6f 0x7FFC00 rd expected SLVERR, got %b", resp); err_cnt = err_cnt + 1; end
        axi_wr_burst16(23'h7FFBC4, 32'hDEAD_0000, resp);
        if (resp != 2'b10) begin $display("  [ERR] T6g 0x7FFBC4 cross-OOB wr expected SLVERR, got %b", resp); err_cnt = err_cnt + 1; end
        $display("  [OK] T6: boundary 0x7FFB00..0x7FFBFF OKAY & >=0x7FFC00 SLVERR verified");

        //---------------------------------------------------------------------
        // T7: 16 KB 模拟 64B-burst 顺序读写吞吐基准
        //---------------------------------------------------------------------
        $display("[T7] 16 KB sequential 64B-burst throughput benchmark (100 MHz soc_clk)...");
        // 7a. 纯 64B 顺序写 16 KB (256 x 64B) + flush（测免 RFO 写带宽）
        do_flush(1'b1);
        clear_stats();
        t0 = cyc_cnt;
        for (k = 0; k < 256; k = k + 1) begin
            axi_wr_burst16(23'h100000 + (k << 6), 32'h9000_0000 + (k << 8), resp);
        end
        do_flush(1'b1);
        t1 = cyc_cnt;
        cyc_wr_pure = t1 - t0;
        bw_wr_pure = (16384.0 * 100.0) / cyc_wr_pure;
        $display("  [BENCH] 16 KB Pure 64B-Write + Flush : %0d cycles -> %.2f MB/s (wb=%0d)",
                 cyc_wr_pure, bw_wr_pure, stat_wb);

        // 7b. 16 KB 64B 顺序读（冷盘，测 256B 填充 + Early-Restart 读带宽）
        clear_stats();
        t0 = cyc_cnt;
        for (k = 0; k < 256; k = k + 1) begin
            axi_rd_burst16_chk(23'h100000 + (k << 6), 32'h9000_0000 + (k << 8), 1'b1, 1'b0, resp);
        end
        t1 = cyc_cnt;
        cyc_rd_seq = t1 - t0;
        bw_rd_seq = (16384.0 * 100.0) / cyc_rd_seq;
        $display("  [BENCH] 16 KB Cold 64B-Read          : %0d cycles -> %.2f MB/s (hits=%0d misses=%0d)",
                 cyc_rd_seq, bw_rd_seq, stat_hits, stat_misses);

        // 7c. 16 KB 模拟 L1 Write-Allocate 顺序写（每 64B 先读再写 + flush）
        do_flush(1'b1);
        clear_stats();
        t0 = cyc_cnt;
        for (k = 0; k < 256; k = k + 1) begin
            axi_rd_burst16_chk(23'h100000 + (k << 6), 32'h9000_0000 + (k << 8), 1'b0, 1'b0, resp);
            axi_wr_burst16(23'h100000 + (k << 6), 32'h9100_0000 + (k << 8), resp);
        end
        do_flush(1'b1);
        t1 = cyc_cnt;
        cyc_wr_wa = t1 - t0;
        bw_wr_wa = (16384.0 * 100.0) / cyc_wr_wa;
        $display("  [BENCH] 16 KB L1-WA (Rd+Wr) + Flush  : %0d cycles -> %.2f MB/s (hits=%0d misses=%0d wb=%0d)",
                 cyc_wr_wa, bw_wr_wa, stat_hits, stat_misses, stat_wb);

        if (proto_errs != 0) begin
            $display("  [ERR] PSRAM protocol_errs = %0d", proto_errs);
            err_cnt = err_cnt + 1;
        end

        if (err_cnt == 0) begin
            $display("=== TB_AXI4_L2_WB_CACHE ALL PASS (protocol_errs=0) ===");
        end else begin
            $display("=== TB_AXI4_L2_WB_CACHE FAIL (err_cnt=%0d, protocol_errs=%0d) ===", err_cnt, proto_errs);
        end
        $finish;
    end

    // 超时看门狗
    initial begin
        #50_000_000;
        $display("=== TB_AXI4_L2_WB_CACHE TIMEOUT ===");
        $finish;
    end
endmodule
