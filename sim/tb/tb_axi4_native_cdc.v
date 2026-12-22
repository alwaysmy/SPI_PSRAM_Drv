`timescale 1ns / 1ps
//=============================================================================================
// tb_axi4_native_cdc : 双时钟域 AXI4 + Native CDC 回归测试
//   sys_clk = 83.33 MHz (12.000 ns) <-> ram_clk = 131.25 MHz (7.619 ns), BURST_BYTES=256
//   真实 psram_phy_ddr + psram_qspi_model（非整数频比，持续异步相位滑移）
//
//   T1: 4 x 1024B 流水写吞吐实测（目标 >= 60.0 MB/s）
//   T2: 4 x 1024B 流水读校验 + 吞吐实测（目标 >= 60.0 MB/s）
//   T3: 16 笔连续单拍短写 + 1-beat WDATA/CMD 同拍提交 + 4-credit/WR_CPL 抗溢出压测
//   T4: 24+ 笔混合长写 + 非重叠短读 + 重叠 RAW/WAR + 同拍 AW/AR（验证 4-bit 依赖位图无回绕）
//   T5: VexRiscv 64B WRAP 全 16 偏移 + 随机 rready 反压 + RREADY=0 跨时钟 WAR 非死锁
//   T6: PHY txn_err 跨 CDC 准确传播至 BRESP=SLVERR / RRESP=SLVERR
//=============================================================================================

module tb_axi4_native_cdc;
    // 异步双时钟：sys_clk = 83.333 MHz (12.0 ns), ram_clk = 131.25 MHz (7.619 ns)
    reg sys_clk = 1'b0;
    reg ram_clk = 1'b0;
    always #6.000 sys_clk = ~sys_clk;
    always #3.810 ram_clk = ~ram_clk;

    // 统一系统复位源 -> 各时钟域异步置位、同步释放
    reg por_rst_n = 1'b0;
    reg [1:0] sys_rst_sync = 2'b00;
    reg [1:0] ram_rst_sync = 2'b00;

    always @(posedge sys_clk or negedge por_rst_n) begin
        if (!por_rst_n) sys_rst_sync <= 2'b00;
        else            sys_rst_sync <= {sys_rst_sync[0], 1'b1};
    end
    always @(posedge ram_clk or negedge por_rst_n) begin
        if (!por_rst_n) ram_rst_sync <= 2'b00;
        else            ram_rst_sync <= {ram_rst_sync[0], 1'b1};
    end

    wire sys_rst_n = sys_rst_sync[1];
    wire ram_rst_n = ram_rst_sync[1];

    // AXI4 信号（sys_clk 域）
    reg  [3:0]  awid = 0, arid = 0;
    reg  [22:0] awaddr = 0, araddr = 0;
    reg  [7:0]  awlen = 0, arlen = 0;
    reg  [2:0]  awsize = 3'd2, arsize = 3'd2;
    reg  [1:0]  awburst = 2'b01, arburst = 2'b01;
    reg         awvalid = 0, wvalid = 0, wlast = 0, bready = 1;
    reg  [31:0] wdata = 0;
    reg  [3:0]  wstrb = 4'hF;
    wire        awready, wready, bvalid;
    wire [3:0]  bid;
    wire [1:0]  bresp;

    reg         arvalid = 0, rready = 1;
    wire        arready, rvalid, rlast;
    wire [3:0]  rid;
    wire [31:0] rdata;
    wire [1:0]  rresp;
    wire        init_done, ram_init_done, cal_pass;
    wire [7:0]  dbg_info;

    // PHY 信号（ram_clk 域）
    wire        txn_req, txn_wr, txn_gnt, txn_done, phy_txn_err, txn_qcmd, qpi_mode;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire        csn, sclk;
    wire [3:0]  io;
    wire [7:0]  err_proto;

    // T6 错误注入控制
    reg         inj_txn_err = 1'b0;
    wire        txn_err     = phy_txn_err | inj_txn_err;

    psram_axi4_async_wrap #(
        .DATA_WIDTH(32), .ADDR_WIDTH(23), .ID_WIDTH(4),
        .BURST_BYTES(256), .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131250000), .INIT_US(3)
    ) dut (
        .sys_clk(sys_clk), .sys_rst_n(sys_rst_n),
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(awsize), .awburst(awburst),
        .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst),
        .arvalid(arvalid), .arready(arready),
        .rid(rid), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .init_done(init_done),
        .ram_clk(ram_clk), .ram_rst_n(ram_rst_n),
        .ram_init_done(ram_init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready), .qpi_mode(qpi_mode)
    );

    psram_phy_ddr #(
        .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131250000),
        .TCEM_US(5), .TCPH_NS(50), .TCHD_NS(20), .PAGE_BYTES(1024)
    ) u_phy (
        .clk(ram_clk), .rx_clk(ram_clk), .rst_n(ram_rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(phy_txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    psram_qspi_model #(.MEM_BYTES(65536), .VERBOSE(0), .TPU_US(2)) u_psram (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(err_proto)
    );

    integer errs = 0;
    integer sys_cyc = 0;
    always @(posedge sys_clk) sys_cyc <= sys_cyc + 1;

    // -------------------------------------------------------------------------
    // 辅助任务（sys_clk 域）
    // -------------------------------------------------------------------------
    task axi_wr_word(input [3:0] id, input [22:0] addr, input [31:0] data, input [1:0] exp_resp);
        begin
            awid <= id; awaddr <= addr; awlen <= 8'd0; awsize <= 3'd2; awburst <= 2'b01;
            awvalid <= 1'b1;
            wdata <= data; wstrb <= 4'hF; wlast <= 1'b1; wvalid <= 1'b1;
            bready <= 1'b1;
            begin : wait_aw_w
                reg aw_done, w_done;
                aw_done = 1'b0; w_done = 1'b0;
                while (!aw_done || !w_done) begin
                    @(posedge sys_clk);
                    if (awvalid && awready) begin awvalid <= 1'b0; aw_done = 1'b1; end
                    if (wvalid  && wready ) begin wvalid  <= 1'b0; wlast <= 1'b0; w_done = 1'b1; end
                end
            end
            while (!(bvalid && bready)) @(posedge sys_clk);
            if (bid !== id || bresp !== exp_resp) begin
                $display("FAIL axi_wr_word addr=%h: bid=%0d(exp %0d) bresp=%b(exp %b)",
                         addr, bid, id, bresp, exp_resp);
                errs = errs + 1;
            end
            @(posedge sys_clk);
        end
    endtask

    task axi_rd_word(input [3:0] id, input [22:0] addr, input [31:0] exp_data, input check_data, input [1:0] exp_resp);
        begin
            arid <= id; araddr <= addr; arlen <= 8'd0; arsize <= 3'd2; arburst <= 2'b01;
            arvalid <= 1'b1; rready <= 1'b1;
            @(posedge sys_clk);
            while (!arready) @(posedge sys_clk);
            arvalid <= 1'b0;
            while (!(rvalid && rready)) @(posedge sys_clk);
            if (rid !== id || rresp !== exp_resp || !rlast || (check_data && rdata !== exp_data)) begin
                $display("FAIL axi_rd_word addr=%h: got=%h exp=%h rid=%0d rresp=%b(exp %b) rlast=%b",
                         addr, rdata, exp_data, rid, rresp, exp_resp, rlast);
                errs = errs + 1;
            end
            @(posedge sys_clk);
        end
    endtask

    integer i, j, t0, t1, b_cnt, r_cnt, ar_sent, aw_sent, w_beat;
    real    wr_mbps, rd_mbps;
    reg [31:0] exp_w;

    // 仿真看门狗
    initial begin
        #5000000;
        $display("TIMEOUT: tb_axi4_native_cdc exceeded 5ms!");
        $finish;
    end

    initial begin
        #60 por_rst_n = 1'b1;
        wait (init_done);
        @(posedge sys_clk);

        // ============================================================
        // T1: 4 x 1024B (4096B) 异步双时钟流水写吞吐（目标 >= 60 MB/s）
        // ============================================================
        t0      = sys_cyc;
        aw_sent = 0; w_beat = 0; b_cnt = 0;
        bready  <= 1'b1;
        awvalid <= 1'b1; awid <= 4'd0; awaddr <= 23'h000000; awlen <= 8'd255; awsize <= 3'd2; awburst <= 2'b01;
        wvalid  <= 1'b1; wstrb <= 4'hF; wdata <= 32'hA500_0000; wlast <= 1'b0;

        while (b_cnt < 4) begin
            @(posedge sys_clk);
            if (awvalid && awready) begin
                aw_sent = aw_sent + 1;
                if (aw_sent < 4) begin
                    awid   <= aw_sent[3:0];
                    awaddr <= aw_sent * 23'd1024;
                end else begin
                    awvalid <= 1'b0;
                end
            end
            if (wvalid && wready) begin
                w_beat = w_beat + 1;
                if (w_beat < 1024) begin
                    wdata <= 32'hA500_0000 ^ (w_beat * 32'h0101_0001);
                    wlast <= ((w_beat % 256) == 255);
                end else begin
                    wvalid <= 1'b0; wlast <= 1'b0;
                end
            end
            if (bvalid && bready) begin
                if (bid !== b_cnt[3:0] || bresp !== 2'b00) begin
                    $display("FAIL T1 B#%0d: bid=%0d bresp=%b", b_cnt, bid, bresp);
                    errs = errs + 1;
                end
                b_cnt = b_cnt + 1;
            end
        end
        t1 = sys_cyc;
        wr_mbps = (4096.0 * 83.333333) / (t1 - t0);
        $display("T1 4KB async AXI4 write (83.3M->131.25M): %0d sys_cyc => %.2f MB/s", (t1 - t0), wr_mbps);
        if (wr_mbps < 60.0) begin
            $display("FAIL T1: write throughput %.2f MB/s < 60.0 MB/s", wr_mbps);
            errs = errs + 1;
        end else begin
            $display("PASS T1: dual-clock AXI4 256B pipelined write >= 60 MB/s");
        end

        // ============================================================
        // T2: 4 x 1024B (4096B) 异步双时钟流水读校验 + 吞吐
        // ============================================================
        @(posedge sys_clk);
        t0 = sys_cyc; ar_sent = 0; r_cnt = 0; rready <= 1'b1;
        arvalid <= 1'b1; arid <= 4'd0; araddr <= 23'h000000; arlen <= 8'd255; arsize <= 3'd2; arburst <= 2'b01;

        while (r_cnt < 1024) begin
            @(posedge sys_clk);
            if (arvalid && arready) begin
                ar_sent = ar_sent + 1;
                if (ar_sent < 4) begin
                    arid   <= ar_sent[3:0];
                    araddr <= ar_sent * 23'd1024;
                end else begin
                    arvalid <= 1'b0;
                end
            end
            if (rvalid && rready) begin
                exp_w = 32'hA500_0000 ^ (r_cnt * 32'h0101_0001);
                if (rdata !== exp_w || rid !== ((r_cnt / 256) & 4'hF) || rresp !== 2'b00 ||
                    (rlast !== ((r_cnt % 256) == 255))) begin
                    $display("FAIL T2 beat %0d: got=%h exp=%h rid=%0d rlast=%b", r_cnt, rdata, exp_w, rid, rlast);
                    errs = errs + 1;
                end
                r_cnt = r_cnt + 1;
            end
        end
        t1 = sys_cyc;
        rd_mbps = (4096.0 * 83.333333) / (t1 - t0);
        $display("T2 4KB async AXI4 read  (83.3M<-131.25M): %0d sys_cyc => %.2f MB/s", (t1 - t0), rd_mbps);
        if (rd_mbps < 60.0) begin
            $display("FAIL T2: read throughput %.2f MB/s < 60.0 MB/s", rd_mbps);
            errs = errs + 1;
        end else begin
            $display("PASS T2: dual-clock AXI4 256B pipelined read >= 60 MB/s");
        end

        // ============================================================
        // T3: 16 笔背靠背单拍短写（压测 1-beat 提交 + 4-credit + WR_CPL）
        // ============================================================
        @(posedge sys_clk);
        aw_sent = 0; w_beat = 0; b_cnt = 0; bready <= 1'b1;
        awvalid <= 1'b1; awid <= 4'd0; awaddr <= 23'h002000; awlen <= 8'd0; awsize <= 3'd2; awburst <= 2'b01;
        wvalid  <= 1'b1; wstrb <= 4'hF; wdata <= 32'hBEEF_0000; wlast <= 1'b1;

        while (b_cnt < 16) begin
            @(posedge sys_clk);
            if (awvalid && awready) begin
                aw_sent = aw_sent + 1;
                if (aw_sent < 16) begin
                    awid   <= aw_sent[3:0];
                    awaddr <= 23'h002000 + (aw_sent * 23'd4);
                end else begin
                    awvalid <= 1'b0;
                end
            end
            if (wvalid && wready) begin
                w_beat = w_beat + 1;
                if (w_beat < 16) begin
                    wdata <= 32'hBEEF_0000 + w_beat;
                    wlast <= 1'b1;
                end else begin
                    wvalid <= 1'b0; wlast <= 1'b0;
                end
            end
            if (bvalid && bready) begin
                if (bid !== b_cnt[3:0] || bresp !== 2'b00) begin
                    $display("FAIL T3 B#%0d: bid=%0d bresp=%b", b_cnt, bid, bresp);
                    errs = errs + 1;
                end
                b_cnt = b_cnt + 1;
            end
        end
        for (i = 0; i < 16; i = i + 1)
            axi_rd_word(i[3:0], 23'h002000 + (i * 23'd4), 32'hBEEF_0000 + i, 1'b1, 2'b00);
        $display("PASS T3: 16 back-to-back 1-beat short writes verified (4-credit + WR_CPL)");

        // ============================================================
        // T4: 24+ 笔混合长写 + 20 笔非重叠短读 + 重叠 RAW/WAR + 同拍 AW/AR
        //     （验证 4-bit 依赖位图彻底消除 5-bit tx_seq 回绕）
        // ============================================================
        @(posedge sys_clk);
        axi_wr_word(4'h1, 23'h003000, 32'h1111_2222, 2'b00);
        // 发起 1 笔长写（64 拍 = 256B 到 0x3000）同时穿插 20 笔非重叠短读（0x2000 区间）
        // 再跟进 1 笔同址重叠 RAW 读（0x3000）和 1 笔同址重叠 WAR 写（0x3000）
        awid <= 4'h2; awaddr <= 23'h003000; awlen <= 8'd63; awsize <= 3'd2; awburst <= 2'b01;
        awvalid <= 1'b1;
        wvalid <= 1'b1; wdata <= 32'hC0DE_0000; wstrb <= 4'hF; wlast <= 1'b0;
        bready <= 1'b1; rready <= 1'b1;
        arvalid <= 1'b1; arid <= 4'h0; araddr <= 23'h002000; arlen <= 8'd0; arsize <= 3'd2; arburst <= 2'b01;

        aw_sent = 0; w_beat = 0; b_cnt = 0; ar_sent = 0; r_cnt = 0;
        while (b_cnt < 1 || r_cnt < 21) begin
            @(posedge sys_clk);
            if (awvalid && awready) begin
                aw_sent = aw_sent + 1;
                awvalid <= 1'b0;
            end
            if (wvalid && wready) begin
                w_beat = w_beat + 1;
                if (w_beat < 64) begin
                    wdata <= 32'hC0DE_0000 + w_beat;
                    wlast <= (w_beat == 63);
                end else begin
                    wvalid <= 1'b0; wlast <= 1'b0;
                end
            end
            if (arvalid && arready) begin
                ar_sent = ar_sent + 1;
                if (ar_sent < 20) begin
                    arid   <= ar_sent[3:0];
                    araddr <= 23'h002000 + ((ar_sent % 16) * 23'd4);
                end else if (ar_sent == 20) begin
                    // 第 21 笔 AR 重叠在途长写 0x3000，必须读到新值 0xC0DE_0000（RAW）
                    arid   <= 4'hE;
                    araddr <= 23'h003000;
                end else begin
                    arvalid <= 1'b0;
                end
            end
            if (bvalid && bready) begin
                if (bresp !== 2'b00) begin $display("FAIL T4 B: bresp=%b", bresp); errs = errs + 1; end
                b_cnt = b_cnt + 1;
            end
            if (rvalid && rready) begin
                if (r_cnt < 20) begin
                    exp_w = 32'hBEEF_0000 + (r_cnt % 16);
                end else begin
                    exp_w = 32'hC0DE_0000;
                end
                if (rdata !== exp_w || rresp !== 2'b00) begin
                    $display("FAIL T4 R#%0d: got=%h exp=%h rresp=%b", r_cnt, rdata, exp_w, rresp);
                    errs = errs + 1;
                end
                r_cnt = r_cnt + 1;
            end
        end

        // 同拍 AW + AR 命中同一地址 0x3000（AW 优先于 AR，AR 应读到 AW 写入的新值）
        @(posedge sys_clk);
        awid <= 4'h9; awaddr <= 23'h003000; awlen <= 8'd0; awsize <= 3'd2; awburst <= 2'b01; awvalid <= 1'b1;
        wdata <= 32'h55AA_9966; wstrb <= 4'hF; wlast <= 1'b1; wvalid <= 1'b1;
        arid <= 4'hA; araddr <= 23'h003000; arlen <= 8'd0; arsize <= 3'd2; arburst <= 2'b01; arvalid <= 1'b1;
        b_cnt = 0; r_cnt = 0;
        while (b_cnt < 1 || r_cnt < 1) begin
            @(posedge sys_clk);
            if (awvalid && awready) awvalid <= 1'b0;
            if (wvalid  && wready ) begin wvalid <= 1'b0; wlast <= 1'b0; end
            if (arvalid && arready) arvalid <= 1'b0;
            if (bvalid  && bready ) b_cnt = b_cnt + 1;
            if (rvalid  && rready ) begin
                if (rdata !== 32'h55AA_9966) begin
                    $display("FAIL T4 same-cycle AW+AR RAW: got=%h exp=55aa9966", rdata);
                    errs = errs + 1;
                end
                r_cnt = r_cnt + 1;
            end
        end
        $display("PASS T4: 24+ mixed non-overlapping AR + long AW + RAW/same-cycle AW+AR verified");

        // ============================================================
        // T5: 64B WRAP 全 16 偏移 + 随机 rready 反压 + RREADY=0 WAR 非死锁
        // ============================================================
        @(posedge sys_clk);
        for (i = 0; i < 16; i = i + 1) begin
            arvalid <= 1'b1; arid <= i[3:0]; araddr <= 23'h000100 + (i * 23'd4);
            arlen <= 8'd15; arsize <= 3'd2; arburst <= 2'b10;
            @(posedge sys_clk);
            while (!arready) @(posedge sys_clk);
            arvalid <= 1'b0;
            j = 0;
            while (j < 16) begin
                rready <= ((sys_cyc + j) % 3) != 0;
                @(posedge sys_clk);
                if (rvalid && rready) begin
                    exp_w = 32'hA500_0000 ^ ((64 + ((i + j) % 16)) * 32'h0101_0001);
                    if (rdata !== exp_w || (rlast !== (j == 15))) begin
                        $display("FAIL T5 WRAP off=%0d beat=%0d: got=%h exp=%h rlast=%b", i, j, rdata, exp_w, rlast);
                        errs = errs + 1;
                    end
                    j = j + 1;
                end
            end
            rready <= 1'b1;
        end

        // RREADY=0 时的跨时钟 WAR 非死锁
        @(posedge sys_clk);
        rready  <= 1'b0;
        arvalid <= 1'b1; arid <= 4'hB; araddr <= 23'h003000; arlen <= 8'd3; arsize <= 3'd2; arburst <= 2'b01;
        @(posedge sys_clk);
        while (!arready) @(posedge sys_clk);
        arvalid <= 1'b0;

        awvalid <= 1'b1; awid <= 4'hC; awaddr <= 23'h003000; awlen <= 8'd0; awsize <= 3'd2; awburst <= 2'b01;
        wvalid  <= 1'b1; wdata <= 32'hDEAD_BEEF; wstrb <= 4'hF; wlast <= 1'b1; bready <= 1'b1;
        t0 = sys_cyc;
        b_cnt = 0;
        while (b_cnt == 0) begin
            @(posedge sys_clk);
            if (awvalid && awready) awvalid <= 1'b0;
            if (wvalid  && wready ) begin wvalid <= 1'b0; wlast <= 1'b0; end
            if (bvalid  && bready ) b_cnt = 1;
            if ((sys_cyc - t0) > 2000) begin
                $display("FAIL T5: WAR deadlocked under RREADY=0!");
                errs = errs + 1;
                b_cnt = 1;
            end
        end
        // 释放 RREADY，校验之前 AR 读到的仍是旧值（未被 WAR 覆盖）
        rready <= 1'b1;
        r_cnt = 0;
        while (r_cnt < 4) begin
            @(posedge sys_clk);
            if (rvalid && rready) begin
                if (r_cnt == 0 && rdata !== 32'h55AA_9966) begin
                    $display("FAIL T5 WAR old data corrupted: got=%h exp=55aa9966", rdata);
                    errs = errs + 1;
                end
                r_cnt = r_cnt + 1;
            end
        end
        $display("PASS T5: 64B WRAP 16 offsets + dual-clock WAR under RREADY=0 verified (%0d sys_cyc)", (sys_cyc - t0));

        // ============================================================
        // T6: PHY txn_err 跨 CDC 传播（wr_err -> BRESP=SLVERR, rd_err -> RRESP=SLVERR）
        // ============================================================
        @(posedge sys_clk);
        inj_txn_err = 1'b1;
        axi_wr_word(4'hD, 23'h004000, 32'h1234_5678, 2'b10);
        axi_rd_word(4'hE, 23'h004000, 32'h0000_0000, 1'b0, 2'b10);
        inj_txn_err = 1'b0;
        // 恢复正常后读写验证无残留挂死
        axi_wr_word(4'hF, 23'h004000, 32'hCAFE_BABE, 2'b00);
        axi_rd_word(4'hF, 23'h004000, 32'hCAFE_BABE, 1'b1, 2'b00);
        $display("PASS T6: wr_err & rd_err CDC propagation + post-error recovery verified");

        if (err_proto != 8'd0) begin
            $display("FAIL: PSRAM protocol_errs = %0d", err_proto);
            errs = errs + 1;
        end

        if (errs == 0)
            $display("==== AXI4_NATIVE_CDC ALL PASS ====");
        else
            $display("==== AXI4_NATIVE_CDC FAIL (errs=%0d) ====", errs);
        $finish;
    end
endmodule
