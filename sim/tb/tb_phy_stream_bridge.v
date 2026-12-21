`timescale 1ns / 1ps
//=============================================================================================
// tb_phy_stream_bridge : Phase 3/4 流式 PHY + 参数化 64B 桥 + 跨页/tCEM 自动分段全链路仿真
//   - 用例 1 (125MHz / 62.5MHz SCLK, DEVICE=2 APS 3us): 4 KB 连续写 + 写→读切换 + 回读校验
//   - 用例 2 (125MHz / 62.5MHz SCLK): 跨 1 KB 页边界非对齐 64B 写/读（0x3E0 -> 32B+32B 自动拆段）
//   - 用例 3 (160MHz / 80MHz SCLK, DEVICE=2 APS 3us): 128B 超 tCEM 事务（104B+24B 自动拆段）+ 2 KB 桥测试
//=============================================================================================

module tb_phy_stream_bridge;

    // -------------------------------------------------------------------------
    // DUT1: 125 MHz (62.5 MHz SCLK), BURST_BYTES=64, DEVICE=2 (3us tCEM, <=33MHz 9F)
    // -------------------------------------------------------------------------
    reg clk125 = 1'b0;
    always #4.0 clk125 = ~clk125;   // 125 MHz (T=8.0ns)

    reg rst125_n = 1'b0;
    wire csn1, sclk1;
    wire [3:0] io1;
    pullup (csn1);
    pullup (io1[0]); pullup (io1[1]); pullup (io1[2]); pullup (io1[3]);

    wire [7:0] err_proto1;
    psram_qspi_model #(
        .MEM_BYTES(16384),
        .DEVICE(2),
        .TCEM_NS(3000),
        .TACP_NS(4),
        .TCHD_NS(20),
        .TCPH_NS(50),
        .TPU_US(2),
        .VERBOSE(0)
    ) u_mem1 (
        .csn(csn1), .clk(sclk1), .io(io1),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(err_proto1)
    );

    // Bridge <-> Native <-> PHY1
    reg         w_wren1 = 1'b0, w_open1 = 1'b0, r_rden1 = 1'b0, r_open1 = 1'b0;
    reg  [31:0] w_data1 = 32'd0;
    wire        w_full1, r_empty1;
    wire [31:0] r_data1;

    // Direct Native mux for unaligned cross-page test
    reg         dir_mode = 1'b0;
    reg  [22:0] d_wr_addr = 23'd0, d_rd_addr = 23'd0;
    reg  [6:0]  d_wr_len  = 7'd64, d_rd_len  = 7'd64;
    reg  [31:0] d_wr_data = 32'd0;
    reg         d_wr_valid = 1'b0, d_rd_req = 1'b0, d_rd_ready = 1'b1;

    wire [22:0] b_wr_addr1, b_rd_addr1;
    wire [31:0] b_wr_data1, rd_data1;
    wire        b_wr_valid1, b_rd_req1, wr_ready1, wr_busy1, rd_accept1, rd_valid1;
    wire        init_done1, cal_pass1;
    wire [7:0]  dbg_info1;

    wire        txn_req1, txn_wr1, txn_gnt1, txn_done1, txn_err1, txn_qcmd1, qpi_mode1;
    wire [7:0]  txn_cmd1, wbyte1, rbyte1;
    wire [23:0] txn_addr1;
    wire [15:0] txn_len1;
    wire        wbyte_valid1, wbyte_ready1, rbyte_valid1, rbyte_ready1;

    psram_usb_bridge #(.AW(23), .BURST_BYTES(64)) u_br1 (
        .bus_clk(clk125), .rst_n(rst125_n),
        .w_wren(w_wren1), .w_data(w_data1), .w_full(w_full1), .w_open(w_open1),
        .r_rden(r_rden1), .r_data(r_data1), .r_empty(r_empty1), .r_eof(), .r_open(r_open1),
        .wr_addr(b_wr_addr1), .wr_data(b_wr_data1), .wr_valid(b_wr_valid1),
        .wr_ready(wr_ready1 && !dir_mode), .wr_busy(wr_busy1),
        .rd_addr(b_rd_addr1), .rd_req(b_rd_req1), .rd_accept(rd_accept1 && !dir_mode),
        .rd_data(rd_data1), .rd_valid(rd_valid1 && !dir_mode), .rd_ready(1'b1)
    );

    psram_native_wrap #(
        .DW(32), .AW(23), .BURST_BYTES(64), .CLK_FREQ_MHZ(125), .INIT_US(3)
    ) u_nat1 (
        .clk(clk125), .rst_n(rst125_n),
        .wr_addr(dir_mode ? d_wr_addr : b_wr_addr1),
        .wr_len(dir_mode ? d_wr_len : 7'd64),
        .wr_data(dir_mode ? d_wr_data : b_wr_data1),
        .wr_valid(dir_mode ? d_wr_valid : b_wr_valid1),
        .wr_ready(wr_ready1),
        .rd_addr(dir_mode ? d_rd_addr : b_rd_addr1),
        .rd_len(dir_mode ? d_rd_len : 7'd64),
        .rd_req(dir_mode ? d_rd_req : b_rd_req1),
        .rd_accept(rd_accept1),
        .rd_data(rd_data1), .rd_valid(rd_valid1), .rd_ready(dir_mode ? d_rd_ready : 1'b1),
        .init_done(init_done1), .cal_pass(cal_pass1), .dbg_info(dbg_info1),
        .wr_busy(wr_busy1), .rd_busy(),
        .txn_req(txn_req1), .txn_wr(txn_wr1), .txn_cmd(txn_cmd1),
        .txn_addr(txn_addr1), .txn_len(txn_len1),
        .txn_gnt(txn_gnt1), .txn_done(txn_done1), .txn_err(txn_err1),
        .txn_qcmd(txn_qcmd1),
        .wbyte(wbyte1), .wbyte_valid(wbyte_valid1), .wbyte_ready(wbyte_ready1),
        .rbyte(rbyte1), .rbyte_valid(rbyte_valid1), .rbyte_ready(rbyte_ready1),
        .qpi_mode(qpi_mode1)
    );

    psram_phy_stream #(
        .CLK_FREQ_MHZ(125), .TCEM_US(3), .TCPH_NS(50), .TCHD_NS(20), .PAGE_BYTES(1024)
    ) u_phy1 (
        .clk(clk125), .rst_n(rst125_n),
        .txn_req(txn_req1), .txn_gnt(txn_gnt1), .txn_wr(txn_wr1), .txn_cmd(txn_cmd1),
        .txn_addr(txn_addr1), .txn_len(txn_len1), .txn_done(txn_done1), .txn_err(txn_err1),
        .txn_qcmd(txn_qcmd1), .qpi_mode(qpi_mode1),
        .wbyte(wbyte1), .wbyte_valid(wbyte_valid1), .wbyte_ready(wbyte_ready1),
        .rbyte(rbyte1), .rbyte_valid(rbyte_valid1), .rbyte_ready(rbyte_ready1),
        .csn(csn1), .sclk(sclk1), .io(io1)
    );

    // -------------------------------------------------------------------------
    // DUT2: 160 MHz (80 MHz SCLK), BURST_BYTES=128 (triggers tCEM auto-split 104B+24B)
    // -------------------------------------------------------------------------
    reg clk160 = 1'b0;
    always #3.125 clk160 = ~clk160; // 160 MHz (T=6.25ns)

    reg rst160_n = 1'b0;
    wire csn2, sclk2;
    wire [3:0] io2;
    pullup (csn2);
    pullup (io2[0]); pullup (io2[1]); pullup (io2[2]); pullup (io2[3]);

    wire [7:0] err_proto2;
    psram_qspi_model #(
        .MEM_BYTES(16384),
        .DEVICE(2),
        .TCEM_NS(3000),
        .TACP_NS(3),
        .TCHD_NS(20),
        .TCPH_NS(50),
        .TPU_US(2),
        .VERBOSE(0)
    ) u_mem2 (
        .csn(csn2), .clk(sclk2), .io(io2),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(err_proto2)
    );

    reg         w_wren2 = 1'b0, w_open2 = 1'b0, r_rden2 = 1'b0, r_open2 = 1'b0;
    reg  [31:0] w_data2 = 32'd0;
    wire        w_full2, r_empty2;
    wire [31:0] r_data2;
    wire [22:0] b_wr_addr2, b_rd_addr2;
    wire [31:0] b_wr_data2, rd_data2;
    wire        b_wr_valid2, b_rd_req2, wr_ready2, wr_busy2, rd_accept2, rd_valid2;
    wire        init_done2, cal_pass2;
    wire [7:0]  dbg_info2;
    wire        txn_req2, txn_wr2, txn_gnt2, txn_done2, txn_err2, txn_qcmd2, qpi_mode2;
    wire [7:0]  txn_cmd2, wbyte2, rbyte2;
    wire [23:0] txn_addr2;
    wire [15:0] txn_len2;
    wire        wbyte_valid2, wbyte_ready2, rbyte_valid2, rbyte_ready2;

    psram_usb_bridge #(.AW(23), .BURST_BYTES(128)) u_br2 (
        .bus_clk(clk160), .rst_n(rst160_n),
        .w_wren(w_wren2), .w_data(w_data2), .w_full(w_full2), .w_open(w_open2),
        .r_rden(r_rden2), .r_data(r_data2), .r_empty(r_empty2), .r_eof(), .r_open(r_open2),
        .wr_addr(b_wr_addr2), .wr_data(b_wr_data2), .wr_valid(b_wr_valid2),
        .wr_ready(wr_ready2), .wr_busy(wr_busy2),
        .rd_addr(b_rd_addr2), .rd_req(b_rd_req2), .rd_accept(rd_accept2),
        .rd_data(rd_data2), .rd_valid(rd_valid2), .rd_ready(1'b1)
    );

    psram_native_wrap #(
        .DW(32), .AW(23), .BURST_BYTES(128), .CLK_FREQ_MHZ(160), .INIT_US(3)
    ) u_nat2 (
        .clk(clk160), .rst_n(rst160_n),
        .wr_addr(b_wr_addr2), .wr_len(8'd128), .wr_data(b_wr_data2),
        .wr_valid(b_wr_valid2), .wr_ready(wr_ready2),
        .rd_addr(b_rd_addr2), .rd_len(8'd128), .rd_req(b_rd_req2), .rd_accept(rd_accept2),
        .rd_data(rd_data2), .rd_valid(rd_valid2), .rd_ready(1'b1),
        .init_done(init_done2), .cal_pass(cal_pass2), .dbg_info(dbg_info2),
        .wr_busy(wr_busy2), .rd_busy(),
        .txn_req(txn_req2), .txn_wr(txn_wr2), .txn_cmd(txn_cmd2),
        .txn_addr(txn_addr2), .txn_len(txn_len2),
        .txn_gnt(txn_gnt2), .txn_done(txn_done2), .txn_err(txn_err2),
        .txn_qcmd(txn_qcmd2),
        .wbyte(wbyte2), .wbyte_valid(wbyte_valid2), .wbyte_ready(wbyte_ready2),
        .rbyte(rbyte2), .rbyte_valid(rbyte_valid2), .rbyte_ready(rbyte_ready2),
        .qpi_mode(qpi_mode2)
    );

    psram_phy_stream #(
        .CLK_FREQ_MHZ(160), .TCEM_US(3), .TCPH_NS(50), .TCHD_NS(20), .PAGE_BYTES(1024)
    ) u_phy2 (
        .clk(clk160), .rst_n(rst160_n),
        .txn_req(txn_req2), .txn_gnt(txn_gnt2), .txn_wr(txn_wr2), .txn_cmd(txn_cmd2),
        .txn_addr(txn_addr2), .txn_len(txn_len2), .txn_done(txn_done2), .txn_err(txn_err2),
        .txn_qcmd(txn_qcmd2), .qpi_mode(qpi_mode2),
        .wbyte(wbyte2), .wbyte_valid(wbyte_valid2), .wbyte_ready(wbyte_ready2),
        .rbyte(rbyte2), .rbyte_valid(rbyte_valid2), .rbyte_ready(rbyte_ready2),
        .csn(csn2), .sclk(sclk2), .io(io2)
    );

    // Count CS# edges for split verification
    integer cs_falls1 = 0;
    always @(negedge csn1) if (init_done1) cs_falls1 = cs_falls1 + 1;
    integer cs_falls2 = 0;
    always @(negedge csn2) if (init_done2) cs_falls2 = cs_falls2 + 1;

    integer i, errs = 0;
    reg [31:0] exp_w, got_w;
    integer cs_before;

    function [31:0] pat(input integer idx, input [7:0] tag);
        pat = {tag, idx[7:0], (idx[15:8] ^ 8'h5A), ~(idx[7:0])};
    endfunction

    initial begin
        #100;
        rst125_n = 1'b1;
        rst160_n = 1'b1;

        wait (init_done1 && init_done2);
        $display("[PASS] Both DUT1 (125MHz) and DUT2 (160MHz) init_done=1, dbg1=0x%02h dbg2=0x%02h", dbg_info1, dbg_info2);
        if (dbg_info1 !== 8'h00 || dbg_info2 !== 8'h00) errs = errs + 1;

        // =====================================================================
        // TEST 1: DUT1 (62.5MHz SCLK, 64B burst) 4 KB continuous WR -> RD
        // =====================================================================
        @(posedge clk125);
        w_open1 <= 1'b1;
        for (i = 0; i < 1024; i = i + 1) begin
            @(posedge clk125);
            while (w_full1) begin
                w_wren1 <= 1'b0;
                @(posedge clk125);
            end
            w_wren1 <= 1'b1;
            w_data1 <= pat(i, 8'hA1);
        end
        @(posedge clk125);
        w_wren1 <= 1'b0;
        w_open1 <= 1'b0;

        // Open read immediately (tests P1 write-to-read barrier!)
        repeat (4) @(posedge clk125);
        r_open1 <= 1'b1;
        for (i = 0; i < 1024; i = i + 1) begin
            @(posedge clk125);
            while (r_empty1) begin
                r_rden1 <= 1'b0;
                @(posedge clk125);
            end
            // Standard 1-cycle read latency (same as usb3_app_ep_in)
            r_rden1 <= 1'b1;
            @(posedge clk125);
            r_rden1 <= 1'b0;
            got_w = r_data1;
            exp_w = pat(i, 8'hA1);
            if (got_w !== exp_w) begin
                if (errs < 10)
                    $display("[FAIL] T1 word %0d: got 0x%08h exp 0x%08h", i, got_w, exp_w);
                errs = errs + 1;
            end
        end
        @(posedge clk125);
        r_open1 <= 1'b0;
        repeat (20) @(posedge clk125);
        $display("[INFO] T1 (125MHz 4KB bridge 64B) done, errs=%0d, proto_errs1=%0d", errs, err_proto1);

        // =====================================================================
        // TEST 2: Unaligned cross-1KB-page 64B burst @ 0x0003E0 (must split into 2 CS#)
        // =====================================================================
        dir_mode = 1'b1;
        cs_before = cs_falls1;
        @(posedge clk125);
        d_wr_addr  <= 23'h0003E0;
        d_wr_len   <= 7'd64;
        for (i = 0; i < 16; i = i + 1) begin
            d_wr_data  <= pat(i, 8'hB2);
            d_wr_valid <= 1'b1;
            @(posedge clk125);
            while (!wr_ready1) @(posedge clk125);
        end
        d_wr_valid <= 1'b0;
        repeat (3) @(posedge clk125);
        wait (!wr_busy1);
        repeat (10) @(posedge clk125);
        if ((cs_falls1 - cs_before) != 2) begin
            $display("[FAIL] T2 cross-1KB write expected 2 CS# segments, got %0d", cs_falls1 - cs_before);
            errs = errs + 1;
        end else begin
            $display("[PASS] T2 cross-1KB write auto-split into 2 CS# segments!");
        end

        cs_before = cs_falls1;
        @(posedge clk125);
        d_rd_addr <= 23'h0003E0;
        d_rd_len  <= 7'd64;
        d_rd_req  <= 1'b1;
        @(posedge clk125);
        while (!rd_accept1) @(posedge clk125);
        d_rd_req  <= 1'b0;
        for (i = 0; i < 16; i = i + 1) begin
            @(posedge clk125);
            while (!rd_valid1) @(posedge clk125);
            exp_w = pat(i, 8'hB2);
            if (rd_data1 !== exp_w) begin
                $display("[FAIL] T2 cross-1KB rd word %0d: got 0x%08h exp 0x%08h", i, rd_data1, exp_w);
                errs = errs + 1;
            end
        end
        if ((cs_falls1 - cs_before) != 2) begin
            $display("[FAIL] T2 cross-1KB read expected 2 CS# segments, got %0d", cs_falls1 - cs_before);
            errs = errs + 1;
        end else begin
            $display("[PASS] T2 cross-1KB read auto-split into 2 CS# segments and data 100%% matched!");
        end
        dir_mode = 1'b0;

        // =====================================================================
        // TEST 3: DUT2 (160MHz / 80MHz SCLK, 128B burst -> tCEM 3us auto-split 104B+24B)
        // =====================================================================
        cs_before = cs_falls2;
        @(posedge clk160);
        w_open2 <= 1'b1;
        for (i = 0; i < 512; i = i + 1) begin // 2 KB = 16 bursts of 128B -> 32 CS# segments
            @(posedge clk160);
            while (w_full2) begin
                w_wren2 <= 1'b0;
                @(posedge clk160);
            end
            w_wren2 <= 1'b1;
            w_data2 <= pat(i, 8'hC3);
        end
        @(posedge clk160);
        w_wren2 <= 1'b0;
        w_open2 <= 1'b0;

        repeat (4) @(posedge clk160);
        r_open2 <= 1'b1;
        for (i = 0; i < 512; i = i + 1) begin
            @(posedge clk160);
            while (r_empty2) begin
                r_rden2 <= 1'b0;
                @(posedge clk160);
            end
            r_rden2 <= 1'b1;
            @(posedge clk160);
            r_rden2 <= 1'b0;
            got_w = r_data2;
            exp_w = pat(i, 8'hC3);
            if (got_w !== exp_w) begin
                if (errs < 20)
                    $display("[FAIL] T3 160MHz word %0d: got 0x%08h exp 0x%08h", i, got_w, exp_w);
                errs = errs + 1;
            end
        end
        @(posedge clk160);
        r_open2 <= 1'b0;
        repeat (20) @(posedge clk160);

        $display("[INFO] T3 (160MHz 2KB 128B tCEM auto-split): cs_segs=%0d, errs=%0d, proto_errs2=%0d",
                 cs_falls2 - cs_before, errs, err_proto2);
        if (err_proto1 != 0 || err_proto2 != 0 || dbg_info1 != 0 || dbg_info2 != 0)
            errs = errs + 1;

        if (errs == 0)
            $display("ALL_TESTS_PASSED (0 errors, 0 protocol_errs)");
        else
            $display("TESTS_FAILED (errs=%0d, proto1=%0d, proto2=%0d)", errs, err_proto1, err_proto2);
        $finish;
    end

endmodule
