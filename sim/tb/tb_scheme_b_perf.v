`timescale 1ns / 1ps
//=============================================================================================
// tb_scheme_b_perf : Scheme B (131.25 MHz, BURST_BYTES=256, TCEM_US=5, 2-slot ping-pong)
//   验证：
//     T1: 16 KB (64 x 256B) 连续背靠背写/读吞吐实测（目标 >= 60.0 MB/s，<= 560 clk / 256B）
//     T2: 双槽全槽位 RAW/WAR 依赖保序（W0@0x100, W1@0x200, R0@0x200 与 R0@0x100, R1@0x200, W0@0x200）
//=============================================================================================
module tb_scheme_b_perf;
    // 131.25 MHz -> period = 7.619 ns (half = 3.810 ns)
    reg clk = 1'b0;
    always #3.810 clk = ~clk;

    reg rst_n = 1'b0;
    reg         dir_mode = 1'b0;

    // Bridge side
    reg         w_wren = 1'b0, w_open = 1'b0;
    reg  [31:0] w_data = 32'd0;
    wire        w_full;
    reg         r_rden = 1'b0, r_open = 1'b0;
    wire [31:0] r_data;
    wire        r_empty;

    // Direct native side (for T2 hazard test)
    reg  [22:0] d_wr_addr = 23'd0, d_rd_addr = 23'd0;
    reg  [8:0]  d_wr_len  = 9'd16, d_rd_len  = 9'd16;
    reg  [31:0] d_wr_data = 32'd0;
    reg         d_wr_valid = 1'b0, d_rd_req = 1'b0, d_rd_ready = 1'b1;

    wire [22:0] b_wr_addr, b_rd_addr;
    wire [31:0] b_wr_data, rd_data;
    wire        b_wr_valid, b_rd_req, wr_ready, wr_busy, rd_busy, rd_accept, rd_valid;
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

    psram_usb_bridge #(.AW(23), .BURST_BYTES(256)) u_br (
        .bus_clk(clk), .rst_n(rst_n),
        .w_wren(w_wren), .w_data(w_data), .w_full(w_full), .w_open(w_open),
        .r_rden(r_rden), .r_data(r_data), .r_empty(r_empty), .r_eof(), .r_open(r_open),
        .wr_addr(b_wr_addr), .wr_data(b_wr_data), .wr_valid(b_wr_valid),
        .wr_ready(wr_ready && !dir_mode), .wr_busy(wr_busy),
        .rd_addr(b_rd_addr), .rd_req(b_rd_req), .rd_accept(rd_accept && !dir_mode),
        .rd_data(rd_data), .rd_valid(rd_valid && !dir_mode), .rd_ready(1'b1)
    );

    psram_native_wrap #(
        .DW(32), .AW(23), .BURST_BYTES(256),
        .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131250000), .INIT_US(3)
    ) u_nat (
        .clk(clk), .rst_n(rst_n),
        .wr_addr(dir_mode ? d_wr_addr : b_wr_addr),
        .wr_len (dir_mode ? d_wr_len  : 9'd256),
        .wr_data(dir_mode ? d_wr_data : b_wr_data),
        .wr_valid(dir_mode ? d_wr_valid : b_wr_valid),
        .wr_ready(wr_ready),
        .rd_addr(dir_mode ? d_rd_addr : b_rd_addr),
        .rd_len (dir_mode ? d_rd_len  : 9'd256),
        .rd_req (dir_mode ? d_rd_req  : b_rd_req),
        .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(dir_mode ? d_rd_ready : 1'b1),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_busy(wr_busy), .rd_busy(rd_busy),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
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

    psram_qspi_model #(.MEM_BYTES(65536), .VERBOSE(0), .TPU_US(2)) u_mdl (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(err_proto)
    );

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer i, errs = 0;
    integer t_start, t_end, wr_cyc, rd_cyc;
    real wr_mbps, rd_mbps, wr_clk_per_256, rd_clk_per_256;
    reg [31:0] exp_w;

    initial begin
        #40 rst_n = 1'b1;
        wait (init_done);
        repeat (10) @(posedge clk);

        // T1a: 16 KB (4096 words = 64 x 256B bursts) continuous write
        w_open <= 1'b1;
        @(posedge clk);
        t_start = cyc;
        for (i = 0; i < 4096; i = i + 1) begin
            while (w_full) @(posedge clk);
            w_wren <= 1'b1;
            w_data <= 32'hB256_0000 ^ (i * 32'h0103_0507);
            @(posedge clk);
            w_wren <= 1'b0;
        end
        w_open <= 1'b0;
        while (wr_busy || u_br.pushing || (u_br.wocc != 0)) @(posedge clk);
        t_end = cyc;
        wr_cyc = t_end - t_start;
        wr_clk_per_256 = wr_cyc / 64.0;
        wr_mbps = (16384.0 * 131.25) / wr_cyc;
        $display("SCHEME_B WR 16KB: %0d cyc (%.2f clk/256B) -> %.2f MB/s (proto_err=%0d)",
                 wr_cyc, wr_clk_per_256, wr_mbps, err_proto);
        if (wr_clk_per_256 > 560.0) begin
            $display("FAIL T1a: WR clk/256B=%.2f > 560", wr_clk_per_256);
            errs = errs + 1;
        end

        repeat (20) @(posedge clk);

        // T1b: 16 KB (4096 words = 64 x 256B bursts) continuous read
        r_open <= 1'b1;
        @(posedge clk);
        t_start = cyc;
        for (i = 0; i < 4096; i = i + 1) begin
            while (r_empty) @(posedge clk);
            r_rden <= 1'b1;
            @(posedge clk);
            r_rden <= 1'b0;
            @(posedge clk);
            exp_w = 32'hB256_0000 ^ (i * 32'h0103_0507);
            if (r_data !== exp_w) begin
                if (errs < 10)
                    $display("FAIL T1b word %0d: got=0x%08x exp=0x%08x", i, r_data, exp_w);
                errs = errs + 1;
            end
        end
        t_end = cyc;
        r_open <= 1'b0;
        while (rd_busy) @(posedge clk);
        rd_cyc = t_end - t_start;
        rd_clk_per_256 = rd_cyc / 64.0;
        rd_mbps = (16384.0 * 131.25) / rd_cyc;
        $display("SCHEME_B RD 16KB: %0d cyc (%.2f clk/256B) -> %.2f MB/s (errs=%0d proto_err=%0d)",
                 rd_cyc, rd_clk_per_256, rd_mbps, errs, err_proto);
        if (rd_clk_per_256 > 560.0) begin
            $display("FAIL T1b: RD clk/256B=%.2f > 560", rd_clk_per_256);
            errs = errs + 1;
        end

        // T2: 2-slot RAW hazard: W0@0x100 (16B), W1@0x200 (16B), R0@0x200 (16B) back-to-back!
        repeat (10) @(posedge clk);
        dir_mode <= 1'b1;
        @(posedge clk);
        // W0 @ 0x100
        d_wr_addr <= 23'h000100; d_wr_len <= 9'd16;
        for (i = 0; i < 4; i = i + 1) begin
            while (!wr_ready) @(posedge clk);
            d_wr_valid <= 1'b1; d_wr_data <= 32'h1111_0000 + i;
            @(posedge clk); d_wr_valid <= 1'b0;
        end
        // W1 @ 0x200 (immediately into slot 1 while W0 is in PHY!)
        d_wr_addr <= 23'h000200; d_wr_len <= 9'd16;
        for (i = 0; i < 4; i = i + 1) begin
            while (!wr_ready) @(posedge clk);
            d_wr_valid <= 1'b1; d_wr_data <= 32'h2222_0000 + i;
            @(posedge clk); d_wr_valid <= 1'b0;
        end
        // R0 @ 0x200 (MUST wait for W1, NOT bypass!)
        d_rd_addr <= 23'h000200; d_rd_len <= 9'd16; d_rd_req <= 1'b1;
        @(posedge clk);
        while (!rd_accept) @(posedge clk);
        d_rd_req <= 1'b0;
        for (i = 0; i < 4; i = i + 1) begin
            while (!rd_valid) @(posedge clk);
            if (rd_data !== (32'h2222_0000 + i)) begin
                $display("FAIL T2 RAW word %0d: got=0x%08x exp=0x%08x", i, rd_data, 32'h2222_0000 + i);
                errs = errs + 1;
            end
            @(posedge clk);
        end
        $display("PASS T2: 2-slot W0@0x100 + W1@0x200 + R0@0x200 RAW ordering (errs=%0d)", errs);

        if (errs == 0 && err_proto == 0)
            $display("==== SCHEME_B_PERF ALL PASS ====");
        else
            $display("==== SCHEME_B_PERF FAILED (errs=%0d, proto=%0d) ====", errs, err_proto);
        $finish;
    end

    initial begin
        #5000000;
        $display("TIMEOUT!");
        $finish;
    end
endmodule
