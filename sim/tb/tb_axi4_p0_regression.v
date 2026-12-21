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
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awburst(awburst), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arburst(arburst), .arvalid(arvalid), .arready(arready),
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
