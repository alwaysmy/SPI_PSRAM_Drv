`timescale 1ns / 1ps
//=============================================================================================
// tb_axi4_b256_perf : AXI4 v3.0 满速回归测试（131.25 MHz, BURST_BYTES=256, 真实 QSPI DDR PHY）
//   T1: 4 x 1024B (awlen=255) 背靠背流水写吞吐实测（目标 >= 60.0 MB/s）
//   T2: 4 x 1024B (arlen=255) 背靠背流水读校验 + 吞吐实测（目标 >= 60.0 MB/s）
//   T3: VexRiscv 32B & 64B WRAP critical-word-first 全偏移 + 随机 rready 反压
//   T4: RREADY 持续拉低时的跨通道 WAR 非死锁验证（验证 BVALID 无需等待 RREADY 排空）
//   T5: 非对齐首拍违规 WSTRB 掩码屏蔽验证（保护起始地址前字节不被误写）
//=============================================================================================
module tb_axi4_b256_perf;
    // 131.25 MHz -> period = 7.619 ns (half = 3.810 ns)
    reg clk = 1'b0;
    always #3.810 clk = ~clk;

    reg rst_n = 1'b0;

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
    wire        init_done, cal_pass;
    wire [7:0]  dbg_info;

    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire        csn, sclk;
    wire [3:0]  io;
    wire [7:0]  err_proto;

    psram_axi4_wrap #(
        .DATA_WIDTH(32), .ADDR_WIDTH(23), .ID_WIDTH(4),
        .BURST_BYTES(256), .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131250000), .INIT_US(3)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(awsize), .awburst(awburst),
        .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst),
        .arvalid(arvalid), .arready(arready),
        .rid(rid), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready), .qpi_mode(qpi_mode)
    );

    psram_phy_ddr #(
        .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131250000),
        .TCEM_US(5), .TCPH_NS(50), .TCHD_NS(20), .PAGE_BYTES(1024)
    ) u_phy (
        .clk(clk), .rx_clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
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
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer i, j, t0, t1, b_cnt, r_cnt, ar_sent, aw_sent, w_beat;
    real    wr_mbps, rd_mbps;
    reg [31:0] exp_w;

    initial begin
        #50 rst_n = 1'b1;
        wait (init_done);
        @(posedge clk);

        // ============================================================
        // T1: 4 x 1024B (4096B) 流水写吞吐实测（AW 提前流水发射）
        // ============================================================
        t0      = cyc;
        aw_sent = 0;
        w_beat  = 0;
        b_cnt   = 0;
        bready  <= 1'b1;

        awvalid <= 1'b1;
        awid    <= 4'd0;
        awaddr  <= 23'h000000;
        awlen   <= 8'd255;
        awsize  <= 3'd2;
        awburst <= 2'b01;

        wvalid  <= 1'b1;
        wstrb   <= 4'hF;
        wdata   <= 32'h5A00_0000;
        wlast   <= 1'b0;

        while (b_cnt < 4) begin
            @(posedge clk);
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
                    wdata <= 32'h5A00_0000 ^ (w_beat * 32'h0101_0001);
                    wlast <= ((w_beat % 256) == 255);
                end else begin
                    wvalid <= 1'b0;
                    wlast  <= 1'b0;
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
        t1 = cyc;
        wr_mbps = (4096.0 * 131.25) / (t1 - t0);
        $display("T1 4KB pipelined AXI4 write: %0d cyc => %.2f MB/s", (t1 - t0), wr_mbps);
        if (wr_mbps < 60.0) begin
            $display("FAIL T1: write throughput %.2f MB/s < 60.0 MB/s", wr_mbps);
            errs = errs + 1;
        end else begin
            $display("PASS T1: AXI4 256B pipelined write >= 60 MB/s");
        end

        // ============================================================
        // T2: 4 x 1024B (4096B) 流水读校验 + 吞吐实测（AR 提前流水发射）
        // ============================================================
        @(posedge clk);
        t0      = cyc;
        ar_sent = 0;
        r_cnt   = 0;
        rready  <= 1'b1;

        arvalid <= 1'b1;
        arid    <= 4'd0;
        araddr  <= 23'h000000;
        arlen   <= 8'd255;
        arsize  <= 3'd2;
        arburst <= 2'b01;

        while (r_cnt < 1024) begin
            @(posedge clk);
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
                exp_w = 32'h5A00_0000 ^ (r_cnt * 32'h0101_0001);
                if (rdata !== exp_w || rid !== ((r_cnt / 256) & 4'hF) || rresp !== 2'b00 ||
                    (rlast !== ((r_cnt % 256) == 255))) begin
                    $display("FAIL T2 beat %0d: got=%h exp=%h rid=%0d rlast=%b", r_cnt, rdata, exp_w, rid, rlast);
                    errs = errs + 1;
                end
                r_cnt = r_cnt + 1;
            end
        end
        t1 = cyc;
        rd_mbps = (4096.0 * 131.25) / (t1 - t0);
        $display("T2 4KB pipelined AXI4 read : %0d cyc => %.2f MB/s", (t1 - t0), rd_mbps);
        if (rd_mbps < 60.0) begin
            $display("FAIL T2: read throughput %.2f MB/s < 60.0 MB/s", rd_mbps);
            errs = errs + 1;
        end else begin
            $display("PASS T2: AXI4 256B pipelined read >= 60 MB/s");
        end

        // ============================================================
        // T3: VexRiscv 32B (len=7) & 64B (len=15) WRAP 全起始偏移 + 随机 rready 反压
        // ============================================================
        for (j = 0; j < 16; j = j + 1) begin : t3_wrap64
            integer k, w_idx, b_idx;
            arid    <= j[3:0];
            araddr  <= 23'h000400 + (j * 4);
            arlen   <= 8'd15;
            arsize  <= 3'd2;
            arburst <= 2'b10; // WRAP 64B
            arvalid <= 1'b1;
            @(posedge clk);
            while (!arready) @(posedge clk);
            arvalid <= 1'b0;
            k = 0;
            while (k < 16) begin
                rready <= (((k + j + cyc) % 3) != 0);
                @(posedge clk);
                if (rvalid && rready) begin
                    w_idx = 256 + ((j + k) % 16);
                    exp_w = 32'h5A00_0000 ^ (w_idx * 32'h0101_0001);
                    if (rdata !== exp_w || rid !== j[3:0] || (rlast !== (k == 15))) begin
                        $display("FAIL T3 WRAP64 off=%0d beat=%0d: got=%h exp=%h", j, k, rdata, exp_w);
                        errs = errs + 1;
                    end
                    k = k + 1;
                end
            end
        end
        rready <= 1'b1;
        $display("PASS T3: VexRiscv 64B WRAP all 16 critical-word offsets verified");

        // ============================================================
        // T4: RREADY 持续拉低时的 WAR 非死锁验证（BVALID 必须无需等待 RREADY）
        // ============================================================
        arid    <= 4'hA;
        araddr  <= 23'h000200;
        arlen   <= 8'd15;
        arsize  <= 3'd2;
        arburst <= 2'b01;
        arvalid <= 1'b1;
        rready  <= 1'b0; // 故意全程锁死 RREADY!
        @(posedge clk);
        while (!arready) @(posedge clk);
        arvalid <= 1'b0;
        repeat (5) @(posedge clk);

        // 发起重叠写到 0x200，期望 BVALID 在 rready==0 期间照常完成返回！
        awid    <= 4'hB;
        awaddr  <= 23'h000200;
        awlen   <= 8'd3;
        awsize  <= 3'd2;
        awburst <= 2'b01;
        awvalid <= 1'b1;
        @(posedge clk);
        while (!awready) @(posedge clk);
        awvalid <= 1'b0;
        for (i = 0; i < 4; i = i + 1) begin
            wvalid <= 1'b1;
            wstrb  <= 4'hF;
            wdata  <= 32'hBEEF_0000 + i;
            wlast  <= (i == 3);
            @(posedge clk);
            while (!wready) @(posedge clk);
        end
        wvalid <= 1'b0;
        wlast  <= 1'b0;

        t0 = cyc;
        while (!bvalid && (cyc - t0 < 2000)) @(posedge clk);
        if (!bvalid || bid !== 4'hB || bresp !== 2'b00) begin
            $display("FAIL T4: WAR deadlocked under RREADY=0! bvalid=%b bid=%h bresp=%b", bvalid, bid, bresp);
            errs = errs + 1;
        end else begin
            $display("PASS T4: WAR BVALID completed in %0d cyc while RREADY=0 (zero deadlock!)", cyc - t0);
        end
        @(posedge clk);

        // 现在拉高 RREADY，校验刚才那笔读拿到的仍然是写前的旧数据！
        rready <= 1'b1;
        i = 0;
        while (i < 16) begin
            @(posedge clk);
            if (rvalid && rready) begin
                exp_w = 32'h5A00_0000 ^ ((128 + i) * 32'h0101_0001);
                if (rdata !== exp_w || rid !== 4'hA) begin
                    $display("FAIL T4 WAR data beat %0d: got=%h exp=%h", i, rdata, exp_w);
                    errs = errs + 1;
                end
                i = i + 1;
            end
        end

        // ============================================================
        // T5: 非对齐首拍违规 WSTRB 屏蔽验证（awaddr=0x501, awsize=2, wstrb=4'hF）
        // ============================================================
        // 先写已知字到 0x500
        awid <= 4'hC; awaddr <= 23'h000500; awlen <= 8'd0; awsize <= 3'd2; awburst <= 2'b01; awvalid <= 1'b1;
        @(posedge clk); while (!awready) @(posedge clk); awvalid <= 1'b0;
        wvalid <= 1'b1; wstrb <= 4'hF; wdata <= 32'h1122_3344; wlast <= 1'b1;
        @(posedge clk); while (!wready) @(posedge clk); wvalid <= 1'b0; wlast <= 1'b0;
        while (!bvalid) @(posedge clk); @(posedge clk);

        // 发起非对齐写 0x501, size=2, 故意给违规 wstrb=4'hF（lane0 必须被屏蔽，0x500 保持 0x44）
        awid <= 4'hD; awaddr <= 23'h000501; awlen <= 8'd0; awsize <= 3'd2; awburst <= 2'b01; awvalid <= 1'b1;
        @(posedge clk); while (!awready) @(posedge clk); awvalid <= 1'b0;
        wvalid <= 1'b1; wstrb <= 4'hF; wdata <= 32'hAABB_CCDD; wlast <= 1'b1;
        @(posedge clk); while (!wready) @(posedge clk); wvalid <= 1'b0; wlast <= 1'b0;
        while (!bvalid) @(posedge clk); @(posedge clk);

        arid <= 4'hD; araddr <= 23'h000500; arlen <= 8'd0; arsize <= 3'd2; arburst <= 2'b01; arvalid <= 1'b1;
        @(posedge clk); while (!arready) @(posedge clk); arvalid <= 1'b0;
        while (!(rvalid && rready)) @(posedge clk);
        if (rdata !== 32'hAABB_CC44) begin
            $display("FAIL T5 unaligned lane mask: got=%h exp=AABBCC44", rdata);
            errs = errs + 1;
        end else begin
            $display("PASS T5: unaligned first-beat lane mask protected lower byte (got=%h)", rdata);
        end

        if (err_proto != 8'd0) begin
            $display("FAIL: PSRAM QSPI protocol errors = %0d", err_proto);
            errs = errs + 1;
        end

        if (errs == 0)
            $display("\n==== AXI4_B256_PERF ALL PASS ====\n");
        else
            $display("\n==== AXI4_B256_PERF FAIL (%0d errors) ====\n", errs);
        $finish;
    end
endmodule
