`timescale 1ns / 1ps
//=============================================================================================
// tb_phy_ddr : 1x DDR-SCLK (133.33 MHz) PHY 全链路仿真
//   - 用例 1: 慢速 init (22.2 MHz) + 133.33 MHz QPI 4 KB 连续写 + 写→读切换 + 回读校验
//   - 用例 2: 跨 1 KB 页边界非对齐 64B 写/读（0x3E0 -> 32B+32B 自动拆段）
//   - 用例 3: 192B 超 tCEM 事务（172B+20B 自动拆段）
//=============================================================================================

module tb_phy_ddr;

    reg clk133 = 1'b0;
    always #3.75 clk133 = ~clk133;   // 133.33 MHz (T = 7.50 ns)

    reg rst_n = 1'b0;
    wire csn, sclk;
    wire [3:0] io;
    pullup (csn);
    pullup (io[0]); pullup (io[1]); pullup (io[2]); pullup (io[3]);

    wire [7:0] err_proto;
    psram_qspi_model #(
        .MEM_BYTES(16384),
        .DEVICE(2),
        .TCEM_NS(3000),
        .TACP_NS(4),
        .TCHD_NS(20),
        .TCPH_NS(50),
        .TPU_US(2),
        .VERBOSE(0)
    ) u_mem (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(err_proto)
    );

    reg         w_wren = 1'b0, w_open = 1'b0, r_rden = 1'b0, r_open = 1'b0;
    reg  [31:0] w_data = 32'd0;
    wire        w_full, r_empty;
    wire [31:0] r_data;

    reg         dir_mode = 1'b0;
    reg  [22:0] d_wr_addr = 23'd0, d_rd_addr = 23'd0;
    reg  [7:0]  d_wr_len  = 8'd64, d_rd_len  = 8'd64;
    reg  [31:0] d_wr_data = 32'd0;
    reg         d_wr_valid = 1'b0, d_rd_req = 1'b0, d_rd_ready = 1'b1;

    wire [22:0] b_wr_addr, b_rd_addr;
    wire [31:0] b_wr_data, rd_data;
    wire        b_wr_valid, b_rd_req, wr_ready, wr_busy, rd_accept, rd_valid;
    wire        init_done, cal_pass;
    wire [7:0]  dbg_info;

    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;

    psram_usb_bridge #(.AW(23), .BURST_BYTES(64)) u_br (
        .bus_clk(clk133), .rst_n(rst_n),
        .w_wren(w_wren), .w_data(w_data), .w_full(w_full), .w_open(w_open),
        .r_rden(r_rden), .r_data(r_data), .r_empty(r_empty), .r_eof(), .r_open(r_open),
        .wr_addr(b_wr_addr), .wr_data(b_wr_data), .wr_valid(b_wr_valid),
        .wr_ready(wr_ready && !dir_mode), .wr_busy(wr_busy),
        .rd_addr(b_rd_addr), .rd_req(b_rd_req), .rd_accept(rd_accept && !dir_mode),
        .rd_data(rd_data), .rd_valid(rd_valid && !dir_mode), .rd_ready(1'b1)
    );

    psram_native_wrap #(
        .DW(32), .AW(23), .BURST_BYTES(192), .CLK_FREQ_MHZ(133), .INIT_US(3)
    ) u_nat (
        .clk(clk133), .rst_n(rst_n),
        .wr_addr(dir_mode ? d_wr_addr : b_wr_addr),
        .wr_len(dir_mode ? d_wr_len : 8'd64),
        .wr_data(dir_mode ? d_wr_data : b_wr_data),
        .wr_valid(dir_mode ? d_wr_valid : b_wr_valid),
        .wr_ready(wr_ready),
        .rd_addr(dir_mode ? d_rd_addr : b_rd_addr),
        .rd_len(dir_mode ? d_rd_len : 8'd64),
        .rd_req(dir_mode ? d_rd_req : b_rd_req),
        .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(dir_mode ? d_rd_ready : 1'b1),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_busy(wr_busy), .rd_busy(),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );

    psram_phy_ddr #(
        .CLK_FREQ_MHZ(133), .TCEM_US(3), .TCPH_NS(50), .TCHD_NS(20), .PAGE_BYTES(1024)
    ) u_phy (
        .clk(clk133), .rx_clk(clk133), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    integer i, errs;
    reg [31:0] exp_w;

    initial begin
        errs = 0;
        #40;
        rst_n = 1'b1;

        wait (init_done);
        $display("[%0t] T0: 133MHz DDR PHY init_done=1 dbg=0x%02x proto_err=%0d", $time, dbg_info, err_proto);

        // T1: 4 KB (1024 words) continuous bridge write + readback
        @(posedge clk133);
        w_open <= 1'b1;
        for (i = 0; i < 1024; i = i + 1) begin
            while (w_full) @(posedge clk133);
            w_wren <= 1'b1;
            w_data <= 32'hD133_0000 ^ (i * 32'h0103_0507);
            @(posedge clk133);
            w_wren <= 1'b0;
        end
        w_open <= 1'b0;
        repeat (400) @(posedge clk133);

        r_open <= 1'b1;
        for (i = 0; i < 1024; i = i + 1) begin
            while (r_empty) @(posedge clk133);
            r_rden <= 1'b1;
            @(posedge clk133);
            r_rden <= 1'b0;
            @(posedge clk133);
            exp_w = 32'hD133_0000 ^ (i * 32'h0103_0507);
            if (r_data !== exp_w) begin
                if (errs < 10)
                    $display("FAIL T1 word %0d: got=0x%08x exp=0x%08x", i, r_data, exp_w);
                errs = errs + 1;
            end
        end
        r_open <= 1'b0;
        repeat (10) @(posedge clk133);
        while (u_nat.rd_busy) @(posedge clk133);
        repeat (10) @(posedge clk133);
        $display("[%0t] T1 (4KB bridge @133MHz): errs=%0d proto_err=%0d", $time, errs, err_proto);

        // T2: Cross 1 KB page boundary (0x3E0, 64B -> 32B+32B auto-split)
        dir_mode <= 1'b1;
        @(posedge clk133);
        d_wr_addr <= 23'h0003E0;
        d_wr_len  <= 8'd64;
        for (i = 0; i < 16; i = i + 1) begin
            while (!wr_ready) @(posedge clk133);
            d_wr_valid <= 1'b1;
            d_wr_data  <= 32'h5A00_0000 + i;
            @(posedge clk133);
            d_wr_valid <= 1'b0;
        end
        while (wr_busy) @(posedge clk133);
        repeat (10) @(posedge clk133);

        d_rd_addr <= 23'h0003E0;
        d_rd_len  <= 8'd64;
        d_rd_req  <= 1'b1;
        @(posedge clk133);
        while (!rd_accept) @(posedge clk133);
        d_rd_req  <= 1'b0;
        for (i = 0; i < 16; i = i + 1) begin
            while (!rd_valid) @(posedge clk133);
            if (rd_data !== (32'h5A00_0000 + i)) begin
                $display("FAIL T2 word %0d: got=0x%08x exp=0x%08x", i, rd_data, 32'h5A00_0000 + i);
                errs = errs + 1;
            end
            @(posedge clk133);
        end
        $display("[%0t] T2 (1KB page split 0x3E0): errs=%0d proto_err=%0d", $time, errs, err_proto);

        // T3: 192B > SEG_MAX_BYTES (172B) -> tCEM auto-split
        d_wr_addr <= 23'h001000;
        d_wr_len  <= 8'd192;
        for (i = 0; i < 48; i = i + 1) begin
            while (!wr_ready) @(posedge clk133);
            d_wr_valid <= 1'b1;
            d_wr_data  <= 32'hCE00_0000 + i;
            @(posedge clk133);
            d_wr_valid <= 1'b0;
        end
        while (wr_busy) @(posedge clk133);
        repeat (10) @(posedge clk133);

        d_rd_addr <= 23'h001000;
        d_rd_len  <= 8'd192;
        d_rd_req  <= 1'b1;
        @(posedge clk133);
        while (!rd_accept) @(posedge clk133);
        d_rd_req  <= 1'b0;
        for (i = 0; i < 48; i = i + 1) begin
            while (!rd_valid) @(posedge clk133);
            if (rd_data !== (32'hCE00_0000 + i)) begin
                $display("FAIL T3 word %0d: got=0x%08x exp=0x%08x", i, rd_data, 32'hCE00_0000 + i);
                errs = errs + 1;
            end
            @(posedge clk133);
        end
        $display("[%0t] T3 (192B tCEM auto-split): errs=%0d proto_err=%0d", $time, errs, err_proto);

        if (errs == 0 && err_proto == 0)
            $display("==== PHY_DDR_133M ALL PASS (0 errors, 0 protocol_errs) ====");
        else
            $display("==== PHY_DDR_133M FAILED (errs=%0d, proto=%0d) ====", errs, err_proto);
        $finish;
    end

    initial begin
        #5000000;
        $display("TIMEOUT!");
        $finish;
    end

endmodule
