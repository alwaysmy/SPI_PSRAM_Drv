`timescale 1ns / 1ps
//=============================================================================================
// tb_axi4_psram_dma : iverilog 独立自检测试台（125 MHz soc_clk <-> 131.25 MHz psram_clk）
// 验证：
//   1. MODE_FILL (inc=1) 16 KB -> 校验速度与耗时
//   2. MODE_READ_SUM 16 KB -> 校验硬件 XOR 与预期软件 XOR 完全一致 + 读带宽
//   3. MODE_COPY 16 KB (0x0000 -> 0x4000) + 非 256B 对齐尾块 (260 B) -> 校验目的区 XOR 一致 + 拷贝带宽
//=============================================================================================

module tb_axi4_psram_dma;
    reg soc_clk = 1'b0;
    reg ram_clk = 1'b0;
    reg rst_n   = 1'b0;

    always #4.000 soc_clk = ~soc_clk; // 125.00 MHz
    always #3.810 ram_clk = ~ram_clk; // 131.23 MHz

    // DMA 配置口
    reg         cfg_start    = 1'b0;
    reg  [1:0]  cfg_mode     = 2'd0;
    reg         cfg_fill_inc = 1'b0;
    reg  [22:0] cfg_src      = 23'd0;
    reg  [22:0] cfg_dst      = 23'd0;
    reg  [23:0] cfg_len      = 24'd0;
    reg  [31:0] cfg_fill_val = 32'd0;

    wire        dma_busy, dma_done, dma_err;
    wire [31:0] dma_cycles, dma_result;

    // DMA AXI4 -> Arbiter M1
    wire [3:0]  d_awid, d_bid, d_arid, d_rid;
    wire [22:0] d_awaddr, d_araddr;
    wire [7:0]  d_awlen, d_arlen;
    wire [2:0]  d_awsize, d_arsize;
    wire [1:0]  d_awburst, d_bresp, d_arburst, d_rresp;
    wire [31:0] d_wdata, d_rdata;
    wire [3:0]  d_wstrb;
    wire        d_awvalid, d_awready, d_wvalid, d_wready, d_wlast, d_bvalid, d_bready;
    wire        d_arvalid, d_arready, d_rvalid, d_rready, d_rlast;

    axi4_psram_dma #(
        .ADDR_WIDTH (23),
        .ID_WIDTH   (4)
    ) u_dma (
        .clk           (soc_clk),
        .rst_n         (rst_n),
        .cfg_start     (cfg_start),
        .cfg_mode      (cfg_mode),
        .cfg_fill_inc  (cfg_fill_inc),
        .cfg_src       (cfg_src),
        .cfg_dst       (cfg_dst),
        .cfg_len_bytes (cfg_len),
        .cfg_fill_val  (cfg_fill_val),
        .dma_busy      (dma_busy),
        .dma_done      (dma_done),
        .dma_err       (dma_err),
        .dma_cycles    (dma_cycles),
        .dma_result    (dma_result),
        .m_axi_awid    (d_awid), .m_axi_awaddr(d_awaddr), .m_axi_awlen(d_awlen), .m_axi_awsize(d_awsize), .m_axi_awburst(d_awburst), .m_axi_awvalid(d_awvalid), .m_axi_awready(d_awready),
        .m_axi_wdata   (d_wdata), .m_axi_wstrb(d_wstrb), .m_axi_wlast(d_wlast), .m_axi_wvalid(d_wvalid), .m_axi_wready(d_wready),
        .m_axi_bid     (d_bid), .m_axi_bresp(d_bresp), .m_axi_bvalid(d_bvalid), .m_axi_bready(d_bready),
        .m_axi_arid    (d_arid), .m_axi_araddr(d_araddr), .m_axi_arlen(d_arlen), .m_axi_arsize(d_arsize), .m_axi_arburst(d_arburst), .m_axi_arvalid(d_arvalid), .m_axi_arready(d_arready),
        .m_axi_rid     (d_rid), .m_axi_rdata(d_rdata), .m_axi_rresp(d_rresp), .m_axi_rlast(d_rlast), .m_axi_rvalid(d_rvalid), .m_axi_rready(d_rready)
    );

    // Arbiter -> PSRAM AXI4 Async Wrap
    wire [3:0]  p_awid, p_bid, p_arid, p_rid;
    wire [22:0] p_awaddr, p_araddr;
    wire [7:0]  p_awlen, p_arlen;
    wire [2:0]  p_awsize, p_arsize;
    wire [1:0]  p_awburst, p_bresp, p_arburst, p_rresp;
    wire [31:0] p_wdata, p_rdata;
    wire [3:0]  p_wstrb;
    wire        p_awvalid, p_awready, p_wvalid, p_wready, p_wlast, p_bvalid, p_bready;
    wire        p_arvalid, p_arready, p_rvalid, p_rready, p_rlast;

    axi4_psram_arb #(.ADDR_WIDTH(23), .ID_WIDTH(4)) u_arb (
        .clk(soc_clk), .rst_n(rst_n),
        .m0_awid(4'd0), .m0_awaddr(23'd0), .m0_awlen(8'd0), .m0_awsize(3'd2), .m0_awburst(2'b01), .m0_awvalid(1'b0), .m0_awready(),
        .m0_wdata(32'd0), .m0_wstrb(4'hF), .m0_wlast(1'b0), .m0_wvalid(1'b0), .m0_wready(),
        .m0_bid(), .m0_bresp(), .m0_bvalid(), .m0_bready(1'b1),
        .m0_arid(4'd0), .m0_araddr(23'd0), .m0_arlen(8'd0), .m0_arsize(3'd2), .m0_arburst(2'b01), .m0_arvalid(1'b0), .m0_arready(),
        .m0_rid(), .m0_rdata(), .m0_rresp(), .m0_rlast(), .m0_rvalid(), .m0_rready(1'b1),
        .m1_awid(d_awid), .m1_awaddr(d_awaddr), .m1_awlen(d_awlen), .m1_awsize(d_awsize), .m1_awburst(d_awburst), .m1_awvalid(d_awvalid), .m1_awready(d_awready),
        .m1_wdata(d_wdata), .m1_wstrb(d_wstrb), .m1_wlast(d_wlast), .m1_wvalid(d_wvalid), .m1_wready(d_wready),
        .m1_bid(d_bid), .m1_bresp(d_bresp), .m1_bvalid(d_bvalid), .m1_bready(d_bready),
        .m1_arid(d_arid), .m1_araddr(d_araddr), .m1_arlen(d_arlen), .m1_arsize(d_arsize), .m1_arburst(d_arburst), .m1_arvalid(d_arvalid), .m1_arready(d_arready),
        .m1_rid(d_rid), .m1_rdata(d_rdata), .m1_rresp(d_rresp), .m1_rlast(d_rlast), .m1_rvalid(d_rvalid), .m1_rready(d_rready),
        .s_awid(p_awid), .s_awaddr(p_awaddr), .s_awlen(p_awlen), .s_awsize(p_awsize), .s_awburst(p_awburst), .s_awvalid(p_awvalid), .s_awready(p_awready),
        .s_wdata(p_wdata), .s_wstrb(p_wstrb), .s_wlast(p_wlast), .s_wvalid(p_wvalid), .s_wready(p_wready),
        .s_bid(p_bid), .s_bresp(p_bresp), .s_bvalid(p_bvalid), .s_bready(p_bready),
        .s_arid(p_arid), .s_araddr(p_araddr), .s_arlen(p_arlen), .s_arsize(p_arsize), .s_arburst(p_arburst), .s_arvalid(p_arvalid), .s_arready(p_arready),
        .s_rid(p_rid), .s_rdata(p_rdata), .s_rresp(p_rresp), .s_rlast(p_rlast), .s_rvalid(p_rvalid), .s_rready(p_rready)
    );

    wire        init_done_sys, ram_init_done, cal_pass, qpi_mode;
    wire [7:0]  dbg_info;
    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;

    psram_axi4_async_wrap #(
        .DATA_WIDTH(32), .ADDR_WIDTH(23), .USER_ADDR_LIMIT(8387584), .ID_WIDTH(4),
        .BURST_BYTES(256), .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131_250_000), .INIT_US(2)
    ) u_psram (
        .sys_clk(soc_clk), .sys_rst_n(rst_n),
        .awid(p_awid), .awaddr(p_awaddr), .awlen(p_awlen), .awsize(p_awsize), .awburst(p_awburst), .awvalid(p_awvalid), .awready(p_awready),
        .wdata(p_wdata), .wstrb(p_wstrb), .wlast(p_wlast), .wvalid(p_wvalid), .wready(p_wready),
        .bid(p_bid), .bresp(p_bresp), .bvalid(p_bvalid), .bready(p_bready),
        .arid(p_arid), .araddr(p_araddr), .arlen(p_arlen), .arsize(p_arsize), .arburst(p_arburst), .arvalid(p_arvalid), .arready(p_arready),
        .rid(p_rid), .rdata(p_rdata), .rresp(p_rresp), .rlast(p_rlast), .rvalid(p_rvalid), .rready(p_rready),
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
    psram_qspi_model #(.MEM_BYTES(65536), .VERBOSE(0), .TPU_US(2)) u_model (
        .csn(psram_csn), .clk(psram_sclk), .io(psram_io), .protocol_errs(proto_errs)
    );

    task run_dma;
        input [1:0]  m;
        input        inc;
        input [22:0] s;
        input [22:0] d;
        input [23:0] l;
        input [31:0] fv;
        begin
            @(posedge soc_clk);
            cfg_mode     <= m;
            cfg_fill_inc <= inc;
            cfg_src      <= s;
            cfg_dst      <= d;
            cfg_len      <= l;
            cfg_fill_val <= fv;
            cfg_start    <= 1'b1;
            @(posedge soc_clk);
            cfg_start    <= 1'b0;
            @(posedge soc_clk);
            while (dma_busy) @(posedge soc_clk);
            if (!dma_done || dma_err) begin
                $display("FAIL: dma_done=%b dma_err=%b", dma_done, dma_err);
                $finish;
            end
        end
    endtask

    integer k;
    reg [31:0] exp_xor;
    real mbs;

    initial begin
        rst_n = 1'b0;
        #100;
        rst_n = 1'b1;
        wait (init_done_sys === 1'b1);
        repeat (10) @(posedge soc_clk);

        // 1. FILL 16 KB (4096 words, inc=1) @ 0x0000
        exp_xor = 32'd0;
        for (k = 0; k < 4096; k = k + 1)
            exp_xor = exp_xor ^ (32'hA5000000 + k);
        run_dma(2'b00, 1'b1, 23'd0, 23'h000000, 24'd16384, 32'hA5000000);
        mbs = (16384.0 * 125.0) / dma_cycles;
        $display("[T1] DMA FILL  16KB : cyc=%0d  rate=%.2f MB/s", dma_cycles, mbs);

        // 2. READ_SUM 16 KB @ 0x0000
        run_dma(2'b01, 1'b0, 23'h000000, 23'd0, 24'd16384, 32'd0);
        mbs = (16384.0 * 125.0) / dma_cycles;
        $display("[T2] DMA READ  16KB : cyc=%0d  rate=%.2f MB/s  xor=0x%08X (exp=0x%08X)", dma_cycles, mbs, dma_result, exp_xor);
        if (dma_result !== exp_xor) begin $display("FAIL T2 XOR MISMATCH"); $finish; end

        // 3. COPY 16 KB (0x0000 -> 0x4000)
        run_dma(2'b10, 1'b0, 23'h000000, 23'h004000, 24'd16384, 32'd0);
        mbs = (16384.0 * 125.0) / dma_cycles;
        $display("[T3] DMA COPY  16KB : cyc=%0d  copy=%.2f MB/s (bus=%.2f MB/s)  xor=0x%08X", dma_cycles, mbs, mbs * 2.0, dma_result);
        if (dma_result !== exp_xor) begin $display("FAIL T3 COPY XOR MISMATCH"); $finish; end

        // 4. READ_SUM 16 KB @ 0x4000 (verify copy destination)
        run_dma(2'b01, 1'b0, 23'h004000, 23'd0, 24'd16384, 32'd0);
        $display("[T4] VERIFY DST16KB : xor=0x%08X (exp=0x%08X)", dma_result, exp_xor);
        if (dma_result !== exp_xor) begin $display("FAIL T4 VERIFY MISMATCH"); $finish; end

        // 5. Tail unaligned (260 B = 256 + 4 B) FILL + COPY + VERIFY
        exp_xor = 32'd0;
        for (k = 0; k < 65; k = k + 1) exp_xor = exp_xor ^ (32'h5A001000 + k);
        run_dma(2'b00, 1'b1, 23'd0, 23'h008000, 24'd260, 32'h5A001000);
        run_dma(2'b10, 1'b0, 23'h008000, 23'h009000, 24'd260, 32'd0);
        run_dma(2'b01, 1'b0, 23'h009000, 23'd0, 24'd260, 32'd0);
        if (dma_result !== exp_xor) begin $display("FAIL T5 TAIL MISMATCH got=0x%08X exp=0x%08X", dma_result, exp_xor); $finish; end
        $display("[T5] TAIL 260B PASS : xor=0x%08X proto_errs=%0d", dma_result, proto_errs);

        if (proto_errs != 0) begin $display("FAIL PROTO_ERRS=%0d", proto_errs); $finish; end
        $display("==== TB_AXI4_PSRAM_DMA ALL PASS ====");
        $finish;
    end
endmodule
