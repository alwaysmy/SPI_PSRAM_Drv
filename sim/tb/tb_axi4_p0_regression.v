`timescale 1ns / 1ps
//=============================================================================================
// tb_axi4_p0_regression : 针对 AXI4 审计 P0 修复的专项回归测试
//   T1: 256-beat (awlen=255, 1024B) 连续写 —— 覆盖 8-bit awbeats_left 溢出 + QDEPTH-2 长写死锁
//   T2: 256-beat (arlen=255, 1024B) 连续读 + 强 rready 反压 —— 覆盖 8-bit arlen+1 溢出 + R_COLLECT 缺 c_rd_ready
//   T3: 背靠背 arvalid 在前笔 FIFO 未排空时提前拉高 —— 覆盖 R_ACCEPT arready 握手门控
//=============================================================================================

module tb_axi4_p0_regression;
    reg clk = 0;
    always #5 clk = ~clk;

    reg rst_n = 0;
    reg  [3:0]  awid = 0, arid = 0;
    reg  [22:0] awaddr = 0, araddr = 0;
    reg  [7:0]  awlen = 0, arlen = 0;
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

    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready, qpi_mode;

    psram_axi4_wrap #(
        .DATA_WIDTH(32), .ADDR_WIDTH(23), .ID_WIDTH(4),
        .BURST_BYTES(32), .CLK_FREQ_MHZ(50), .INIT_US(1)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(3'd2), .awburst(awburst), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(3'd2), .arburst(arburst), .arvalid(arvalid), .arready(arready),
        .rid(rid), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready), .qpi_mode(qpi_mode)
    );

    psram_txn_agent #(.MEM_BYTES(8192)) u_agent (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready)
    );

    integer i, errs, stall_cyc;
    reg [31:0] exp_word;

    initial begin
        errs = 0;
        #40 rst_n = 1;
        wait (init_done);
        @(posedge clk);

        // T1: 256-beat (1024B) full burst write
        awid    <= 4'h5;
        awaddr  <= 23'h000100;
        awlen   <= 8'd255;
        awburst <= 2'b01;
        awvalid <= 1'b1;
        @(posedge clk);
        while (!awready) @(posedge clk);
        awvalid <= 1'b0;

        for (i = 0; i < 256; i = i + 1) begin
            wvalid <= 1'b1;
            wstrb  <= 4'hF;
            wdata  <= 32'hA500_0000 ^ (i * 32'h0101_0001);
            wlast  <= (i == 255);
            @(posedge clk);
            while (!wready) @(posedge clk);
        end
        wvalid <= 1'b0;
        wlast  <= 1'b0;

        while (!bvalid) @(posedge clk);
        if (bid !== 4'h5 || bresp !== 2'b00) begin
            $display("FAIL T1: bid=%h bresp=%b", bid, bresp);
            errs = errs + 1;
        end else begin
            $display("PASS T1: 256-beat (1024B) write completed with bresp=OKAY");
        end
        @(posedge clk);

        // T2: 256-beat (1024B) read with aggressive rready backpressure (1 ready every 4 cycles)
        arid    <= 4'h9;
        araddr  <= 23'h000100;
        arlen   <= 8'd255;
        arburst <= 2'b01;
        arvalid <= 1'b1;
        rready  <= 1'b0;
        @(posedge clk);
        while (!arready) @(posedge clk);
        arvalid <= 1'b0;

        i = 0;
        stall_cyc = 0;
        while (i < 256) begin
            stall_cyc = stall_cyc + 1;
            rready <= ((stall_cyc % 4) == 0);
            @(posedge clk);
            if (rvalid && rready) begin
                exp_word = 32'hA500_0000 ^ (i * 32'h0101_0001);
                if (rdata !== exp_word || rid !== 4'h9 || rresp !== 2'b00 || (rlast !== (i == 255))) begin
                    $display("FAIL T2 beat %0d: got=%h exp=%h rlast=%b", i, rdata, exp_word, rlast);
                    errs = errs + 1;
                end
                i = i + 1;
            end
        end
        rready <= 1'b1;
        $display("PASS T2: 256-beat read under 25%% rready backpressure (errs=%0d)", errs);

        // T3: Issue AR while previous burst FIFO still draining (assert arvalid early)
        arid    <= 4'hA;
        araddr  <= 23'h000100;
        arlen   <= 8'd7;
        arvalid <= 1'b1;
        rready  <= 1'b0;
        @(posedge clk);
        while (!arready) @(posedge clk);
        // Immediately assert next AR while rready=0 so FIFO fills and stays non-empty
        arid    <= 4'hB;
        araddr  <= 23'h000120;
        arlen   <= 8'd3;
        arvalid <= 1'b1;
        repeat (40) @(posedge clk);
        if (arready) begin
            $display("FAIL T3: arready asserted while previous FIFO not drained!");
            errs = errs + 1;
        end
        // Drain first burst (id A, 8 beats), keeping arvalid=1 for id B
        rready <= 1'b1;
        i = 0;
        while (i < 8) begin
            @(posedge clk);
            if (rvalid && rready) begin
                exp_word = 32'hA500_0000 ^ (i * 32'h0101_0001);
                if (rdata !== exp_word || rid !== 4'hA || (rlast !== (i == 7))) begin
                    $display("FAIL T3A beat %0d: got=%h exp=%h rid=%h", i, rdata, exp_word, rid);
                    errs = errs + 1;
                end
                i = i + 1;
            end
        end
        // Now second burst (id B) should handshake and return 4 beats from 0x120 (word 8..11)
        while (!arready) @(posedge clk);
        @(posedge clk);
        arvalid <= 1'b0;
        i = 0;
        while (i < 4) begin
            @(posedge clk);
            if (rvalid && rready) begin
                exp_word = 32'hA500_0000 ^ ((i + 8) * 32'h0101_0001);
                if (rdata !== exp_word || rid !== 4'hB || (rlast !== (i == 3))) begin
                    $display("FAIL T3B beat %0d: got=%h exp=%h rid=%h", i, rdata, exp_word, rid);
                    errs = errs + 1;
                end
                i = i + 1;
            end
        end
        $display("PASS T3: back-to-back AR gated cleanly by arready (errs=%0d)", errs);

        // T4: Concurrent RAW (write 16 beats to 0x200; issue AR to 0x200 BEFORE bvalid returns)
        awid    <= 4'hC;
        awaddr  <= 23'h000200;
        awlen   <= 8'd15;
        awburst <= 2'b01;
        awvalid <= 1'b1;
        @(posedge clk);
        while (!awready) @(posedge clk);
        awvalid <= 1'b0;

        for (i = 0; i < 16; i = i + 1) begin
            wvalid <= 1'b1;
            wstrb  <= 4'hF;
            wdata  <= 32'hC300_0000 ^ (i * 32'h0011_0001);
            wlast  <= (i == 15);
            if (i == 8) begin
                // Assert overlapping AR mid-write!
                arid    <= 4'hC;
                araddr  <= 23'h000200;
                arlen   <= 8'd15;
                arburst <= 2'b01;
                arvalid <= 1'b1;
            end
            @(posedge clk);
            while (!wready) @(posedge clk);
            if (arvalid && arready) arvalid <= 1'b0;
        end
        wvalid <= 1'b0;
        wlast  <= 1'b0;

        // Wait for both B and all 16 R beats (whichever order)
        begin : t4_join
            integer r_got, b_got;
            r_got = 0; b_got = 0;
            rready <= 1'b1;
            while (r_got < 16 || b_got == 0) begin
                @(posedge clk);
                if (arvalid && arready) arvalid <= 1'b0;
                if (bvalid && bready) begin
                    if (bresp !== 2'b00 || bid !== 4'hC) begin
                        $display("FAIL T4 B: bid=%h bresp=%b", bid, bresp);
                        errs = errs + 1;
                    end
                    b_got = 1;
                end
                if (rvalid && rready) begin
                    exp_word = 32'hC300_0000 ^ (r_got * 32'h0011_0001);
                    if (rdata !== exp_word || rid !== 4'hC || rresp !== 2'b00) begin
                        $display("FAIL T4 RAW beat %0d: got=%h exp=%h rresp=%b", r_got, rdata, exp_word, rresp);
                        errs = errs + 1;
                    end
                    r_got = r_got + 1;
                end
            end
        end
        $display("PASS T4: concurrent RAW ordering verified (errs=%0d)", errs);

        // T5: Concurrent WAR (issue 16-beat read from 0x200 with backpressure, then issue AW+W to 0x200)
        arid    <= 4'hD;
        araddr  <= 23'h000200;
        arlen   <= 8'd15;
        arburst <= 2'b01;
        arvalid <= 1'b1;
        rready  <= 1'b0;
        @(posedge clk);
        while (!arready) @(posedge clk);
        arvalid <= 1'b0;

        // Wait a few cycles so read is actively in-flight in core, then start overlapping write
        repeat (5) @(posedge clk);
        awid    <= 4'hD;
        awaddr  <= 23'h000200;
        awlen   <= 8'd15;
        awburst <= 2'b01;
        awvalid <= 1'b1;
        begin : t5_join
            integer r_got, w_sent, b_got;
            r_got = 0; w_sent = 0; b_got = 0;
            stall_cyc = 0;
            while (r_got < 16 || b_got == 0) begin
                stall_cyc = stall_cyc + 1;
                rready <= ((stall_cyc % 3) == 0);
                if (awvalid && awready) begin
                    awvalid <= 1'b0;
                    wvalid  <= 1'b1;
                    wstrb   <= 4'hF;
                    wdata   <= 32'hD400_0000 ^ (w_sent * 32'h0001_0010);
                    wlast   <= (w_sent == 15);
                end else if (wvalid && wready) begin
                    w_sent = w_sent + 1;
                    if (w_sent == 16) begin
                        wvalid <= 1'b0;
                        wlast  <= 1'b0;
                    end else begin
                        wdata <= 32'hD400_0000 ^ (w_sent * 32'h0001_0010);
                        wlast <= (w_sent == 15);
                    end
                end
                @(posedge clk);
                if (bvalid && bready) begin
                    if (bresp !== 2'b00 || bid !== 4'hD) begin
                        $display("FAIL T5 B: bid=%h bresp=%b", bid, bresp);
                        errs = errs + 1;
                    end
                    b_got = 1;
                end
                if (rvalid && rready) begin
                    exp_word = 32'hC300_0000 ^ (r_got * 32'h0011_0001);
                    if (rdata !== exp_word || rid !== 4'hD || rresp !== 2'b00) begin
                        $display("FAIL T5 WAR beat %0d: got=%h exp=%h (corrupted by new write!)", r_got, rdata, exp_word);
                        errs = errs + 1;
                    end
                    r_got = r_got + 1;
                end
            end
        end
        rready <= 1'b1;
        // Read back 0x200 to confirm new data landed
        arid    <= 4'hE;
        araddr  <= 23'h000200;
        arlen   <= 8'd15;
        arvalid <= 1'b1;
        @(posedge clk);
        while (!arready) @(posedge clk);
        arvalid <= 1'b0;
        i = 0;
        while (i < 16) begin
            @(posedge clk);
            if (rvalid && rready) begin
                exp_word = 32'hD400_0000 ^ (i * 32'h0001_0010);
                if (rdata !== exp_word) begin
                    $display("FAIL T5 post-WAR read beat %0d: got=%h exp=%h", i, rdata, exp_word);
                    errs = errs + 1;
                end
                i = i + 1;
            end
        end
        $display("PASS T5: concurrent WAR ordering verified (errs=%0d)", errs);

        // T6a: Early WLAST (awlen=3, wlast asserted on beat 1) -> SLVERR, no hang
        awid    <= 4'h1;
        awaddr  <= 23'h000300;
        awlen   <= 8'd3;
        awburst <= 2'b01;
        awvalid <= 1'b1;
        @(posedge clk);
        while (!awready) @(posedge clk);
        awvalid <= 1'b0;
        for (i = 0; i < 2; i = i + 1) begin
            wvalid <= 1'b1; wstrb <= 4'hF; wdata <= 32'hBAD0_0000 + i;
            wlast  <= (i == 1);
            @(posedge clk);
            while (!wready) @(posedge clk);
        end
        wvalid <= 1'b0; wlast <= 1'b0;
        while (!bvalid) @(posedge clk);
        if (bresp !== 2'b10 || bid !== 4'h1) begin
            $display("FAIL T6a early WLAST: bid=%h bresp=%b (exp SLVERR)", bid, bresp);
            errs = errs + 1;
        end
        @(posedge clk);

        // T6b: Missing WLAST (awlen=1, wlast=0 on beat 1) -> SLVERR, no hang
        awid    <= 4'h2;
        awaddr  <= 23'h000310;
        awlen   <= 8'd1;
        awburst <= 2'b01;
        awvalid <= 1'b1;
        @(posedge clk);
        while (!awready) @(posedge clk);
        awvalid <= 1'b0;
        for (i = 0; i < 2; i = i + 1) begin
            wvalid <= 1'b1; wstrb <= 4'hF; wdata <= 32'hBAD1_0000 + i;
            wlast  <= 1'b0;
            @(posedge clk);
            while (!wready) @(posedge clk);
        end
        wvalid <= 1'b0;
        while (!bvalid) @(posedge clk);
        if (bresp !== 2'b10 || bid !== 4'h2) begin
            $display("FAIL T6b missing WLAST: bid=%h bresp=%b (exp SLVERR)", bid, bresp);
            errs = errs + 1;
        end
        @(posedge clk);
        $display("PASS T6: early/missing WLAST cleanly flagged SLVERR (errs=%0d)", errs);

        // T7: Concurrent WRAP + INCR RAW/WAR ordering (WRAP starts at 0x23C, wraps to 0x200..0x23B)
        // First: WRAP write 16 beats from 0x23C (covers [0x200, 0x240)), then INCR read 0x200 mid-write
        awid    <= 4'h3;
        awaddr  <= 23'h00023C;
        awlen   <= 8'd15;
        awburst <= 2'b10; // WRAP
        awvalid <= 1'b1;
        @(posedge clk);
        while (!awready) @(posedge clk);
        awvalid <= 1'b0;

        for (i = 0; i < 16; i = i + 1) begin
            wvalid <= 1'b1;
            wstrb  <= 4'hF;
            // beat 0 -> 0x23C (word 15), beat 1 -> 0x200 (word 0), ..., beat 15 -> 0x238 (word 14)
            wdata  <= 32'hE700_0000 ^ (((i + 15) % 16) * 32'h0001_0001);
            wlast  <= (i == 15);
            if (i == 4) begin
                // Issue INCR read to wrapped-down address 0x200 while WRAP write is still in flight!
                arid    <= 4'h3;
                araddr  <= 23'h000200;
                arlen   <= 8'd15;
                arburst <= 2'b01; // INCR
                arvalid <= 1'b1;
            end
            @(posedge clk);
            while (!wready) @(posedge clk);
            if (arvalid && arready) arvalid <= 1'b0;
        end
        wvalid <= 1'b0;
        wlast  <= 1'b0;

        begin : t7_raw_join
            integer r_got, b_got;
            r_got = 0; b_got = 0;
            rready <= 1'b1;
            while (r_got < 16 || b_got == 0) begin
                @(posedge clk);
                if (arvalid && arready) arvalid <= 1'b0;
                if (bvalid && bready) begin
                    if (bresp !== 2'b00 || bid !== 4'h3) begin
                        $display("FAIL T7 RAW B: bid=%h bresp=%b", bid, bresp);
                        errs = errs + 1;
                    end
                    b_got = 1;
                end
                if (rvalid && rready) begin
                    exp_word = 32'hE700_0000 ^ (r_got * 32'h0001_0001);
                    if (rdata !== exp_word || rid !== 4'h3 || rresp !== 2'b00) begin
                        $display("FAIL T7 WRAP-RAW beat %0d: got=%h exp=%h rresp=%b", r_got, rdata, exp_word, rresp);
                        errs = errs + 1;
                    end
                    r_got = r_got + 1;
                end
            end
        end

        // Second: WRAP read 16 beats from 0x23C with backpressure, concurrent INCR write to 0x200 (WAR)
        arid    <= 4'h4;
        araddr  <= 23'h00023C;
        arlen   <= 8'd15;
        arburst <= 2'b10; // WRAP
        arvalid <= 1'b1;
        rready  <= 1'b0;
        @(posedge clk);
        while (!arready) @(posedge clk);
        arvalid <= 1'b0;

        repeat (5) @(posedge clk);
        awid    <= 4'h4;
        awaddr  <= 23'h000200;
        awlen   <= 8'd15;
        awburst <= 2'b01; // INCR
        awvalid <= 1'b1;
        begin : t7_war_join
            integer r_got, w_sent, b_got;
            r_got = 0; w_sent = 0; b_got = 0;
            stall_cyc = 0;
            while (r_got < 16 || b_got == 0) begin
                stall_cyc = stall_cyc + 1;
                rready <= ((stall_cyc % 3) == 0);
                if (awvalid && awready) begin
                    awvalid <= 1'b0;
                    wvalid  <= 1'b1;
                    wstrb   <= 4'hF;
                    wdata   <= 32'hF800_0000 ^ (w_sent * 32'h0010_0001);
                    wlast   <= (w_sent == 15);
                end else if (wvalid && wready) begin
                    w_sent = w_sent + 1;
                    if (w_sent == 16) begin
                        wvalid <= 1'b0;
                        wlast  <= 1'b0;
                    end else begin
                        wdata <= 32'hF800_0000 ^ (w_sent * 32'h0010_0001);
                        wlast <= (w_sent == 15);
                    end
                end
                @(posedge clk);
                if (bvalid && bready) begin
                    if (bresp !== 2'b00 || bid !== 4'h4) begin
                        $display("FAIL T7 WAR B: bid=%h bresp=%b", bid, bresp);
                        errs = errs + 1;
                    end
                    b_got = 1;
                end
                if (rvalid && rready) begin
                    exp_word = 32'hE700_0000 ^ (((r_got + 15) % 16) * 32'h0001_0001);
                    if (rdata !== exp_word || rid !== 4'h4 || rresp !== 2'b00) begin
                        $display("FAIL T7 WRAP-WAR beat %0d: got=%h exp=%h", r_got, rdata, exp_word);
                        errs = errs + 1;
                    end
                    r_got = r_got + 1;
                end
            end
        end
        rready <= 1'b1;
        $display("PASS T7: concurrent WRAP+INCR RAW/WAR ordering verified (errs=%0d)", errs);

        if (errs == 0)
            $display("==== AXI4 P0 REGRESSION ALL PASS ====");
        else
            $display("==== AXI4 P0 REGRESSION FAILED (errs=%0d) ====", errs);
        $finish;
    end

    initial begin
        #5000000;
        $display("TIMEOUT: AXI4 P0 REGRESSION");
        $finish;
    end
endmodule
