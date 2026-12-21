`timescale 1ns / 1ps
//=============================================================================================
// tb_l3_axi4 : AXI4 封装级验证
//   DUT: psram_axi4_wrap + psram_txn_agent（L1 事务代理）
//   用例：
//     T1 单拍全 strb 写读        T2 16 拍 64B（跨 core 字节段）
//     T3 strb 空洞部分写（分段）  T4 非对齐地址/单拍
//     T5 读跨 chunk（>BURST_BYTES）T6 WRAP 写/读 -> SLVERR
//   期望模型：TB 维护字节粒度 exp_mem；写按 strb 更新，读逐字节比对
//=============================================================================================

module tb_l3_axi4;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #10 clk = ~clk;

    localparam integer DW = 32;
    localparam integer AW = 23;
    localparam integer BB = 32;
    localparam integer BPB = DW/8;

    //------------------------------------------------------------------ AXI 信号
    reg  [3:0]        awid = 4'h5;
    reg  [AW-1:0]     awaddr;
    reg  [7:0]        awlen;
    reg  [1:0]        awburst = 2'b01;   // INCR
    reg               awvalid = 1'b0;
    wire              awready;
    reg  [DW-1:0]     wdata;
    reg  [BPB-1:0]    wstrb;
    reg               wlast = 1'b0;
    reg               wvalid = 1'b0;
    wire              wready;
    wire [3:0]        bid;
    wire [1:0]        bresp;
    wire              bvalid;
    reg               bready = 1'b0;

    reg  [3:0]        arid = 4'h6;
    reg  [AW-1:0]     araddr;
    reg  [7:0]        arlen;
    reg  [1:0]        arburst = 2'b01;
    reg               arvalid = 1'b0;
    wire              arready;
    wire [3:0]        rid;
    wire [DW-1:0]     rdata;
    wire [1:0]        rresp;
    wire              rlast, rvalid;
    reg               rready = 1'b0;

    wire init_done, cal_pass;
    wire [7:0] dbg_info;

    wire txn_req, txn_wr, txn_gnt, txn_done, txn_err;
    wire [7:0] txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready, qpi_mode;

    psram_axi4_wrap #(
        .DATA_WIDTH(DW), .ADDR_WIDTH(AW), .ID_WIDTH(4), .BURST_BYTES(BB), .CLK_FREQ_MHZ(50)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(3'd2), .awburst(awburst),
        .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(3'd2), .arburst(arburst),
        .arvalid(arvalid), .arready(arready),
        .rid(rid), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );

    psram_txn_agent #(.MEM_BYTES(1<<20), .RANDOM_STALL(1), .VERBOSE(0)) agent (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .dbg_cmd(), .dbg_cmd_valid()
    );

    //------------------------------------------------------------------ 期望模型（字节粒度）
    reg [7:0] exp_mem [0:1<<17];
    integer errors = 0;
    integer i, b;

    // AXI 写数据/strobe 供数数组
    reg [DW-1:0]   bfm_wdata [0:255];
    reg [BPB-1:0]  bfm_wstrb [0:255];

    task beat_set(input integer idx, input [31:0] v, input [3:0] s);
        begin
            bfm_wdata[idx] = v;
            bfm_wstrb[idx] = s;
        end
    endtask

    //------------------------------------------------------------------ AXI BFM
    task axi_write(input [22:0] addr, input integer nbeats, input [1:0] burst);
        integer k;
        begin
            @(negedge clk);
            awvalid = 1'b1; awaddr = addr; awlen = nbeats-1; awburst = burst;
            while (awready !== 1'b1) @(negedge clk);
            @(negedge clk);
            awvalid = 1'b0;

            for (k = 0; k < nbeats; k = k + 1) begin
                wvalid = 1'b1; wdata = bfm_wdata[k]; wstrb = bfm_wstrb[k];
                wlast  = (k == nbeats-1);
                while (wready !== 1'b1) @(negedge clk);
                @(negedge clk);
            end
            wvalid = 1'b0; wlast = 1'b0;

            bready = 1'b1;
            while (bvalid !== 1'b1) @(negedge clk);
            if (burst == 2'b01 && bresp !== 2'b00) begin
                errors = errors + 1;
                $display("[%0t] ERR bresp=%b (exp OKAY)", $time, bresp);
            end
            @(negedge clk);
            bready = 1'b0;
        end
    endtask

    task axi_read(input [22:0] addr, input integer nbeats, input [1:0] burst);
        integer k, g;
        reg [7:0] eb;
        reg [22:0] base_addr;
        begin
            base_addr = {addr[22:2], 2'b00};
            @(negedge clk);
            arvalid = 1'b1; araddr = addr; arlen = nbeats-1; arburst = burst;
            while (arready !== 1'b1) @(negedge clk);
            @(negedge clk);
            arvalid = 1'b0;

            rready = 1'b1;
            for (k = 0; k < nbeats; k = k + 1) begin
                while (rvalid !== 1'b1) @(negedge clk);
                if (rid !== 4'h6) begin
                    errors = errors + 1;
                    $display("[%0t] ERR rid=%0h (exp 6)", $time, rid);
                end
                if (burst == 2'b01) begin
                    for (g = 0; g < BPB; g = g + 1) begin
                        eb = exp_mem[base_addr + k*BPB + g];
                        if (rdata[8*g +: 8] !== eb) begin
                            errors = errors + 1;
                            $display("[%0t] ERR rd a=%06h+%0d got=%02h exp=%02h",
                                     $time, base_addr, k*BPB+g, rdata[8*g +: 8], eb);
                        end
                    end
                end else if (rresp !== 2'b10 || rdata !== 32'd0) begin
                    errors = errors + 1;
                    $display("[%0t] ERR bad-burst rd rresp=%b rdata=%08h", $time, rresp, rdata);
                end
                if (k == nbeats-1 && rlast !== 1'b1) begin
                    errors = errors + 1;
                    $display("[%0t] ERR rlast missing", $time);
                end
                @(negedge clk);
            end
            rready = 1'b0;
        end
    endtask

    // 期望侧：按 AXI4 字节通道对齐 + strb 应用一次写
    task exp_apply(input [22:0] addr, input integer nbeats);
        integer k, g;
        reg [22:0] base_addr;
        begin
            base_addr = {addr[22:2], 2'b00};
            for (k = 0; k < nbeats; k = k + 1)
                for (g = 0; g < BPB; g = g + 1)
                    if (bfm_wstrb[k][g] && (k > 0 || g >= addr[1:0]))
                        exp_mem[base_addr + k*BPB + g] = bfm_wdata[k][8*g +: 8];
        end
    endtask

    task beats_fill_const(input integer nbeats, input [7:0] val);
        integer k;
        reg [31:0] v;
        begin
            v = {4{val}};
            for (k = 0; k < nbeats; k = k + 1)
                beat_set(k, v, 4'b1111);
        end
    endtask

    // 载入 BFM 数组：数据=种子模式，全 strb
    task beats_fill(input integer nbeats, input [7:0] seed, input [3:0] strb);
        integer k, g;
        reg [31:0] v;
        begin
            for (k = 0; k < nbeats; k = k + 1) begin
                for (g = 0; g < BPB; g = g + 1)
                    v[8*g +: 8] = seed + k*BPB + g;
                beat_set(k, v, strb);
            end
        end
    endtask

    // 看门狗
    initial begin
        #5_000_000;
        $display("FAIL: watchdog timeout");
        $finish;
    end

    initial begin
        for (i = 0; i < (1<<17); i = i + 1) exp_mem[i] = 8'h5A;   // 背景图样
        repeat (4) @(negedge clk);
        rst_n = 1'b1;

        i = 0;
        while (init_done !== 1'b1 && i < 20000) begin @(negedge clk); i = i + 1; end
        if (init_done !== 1'b1) begin
            $display("FAIL: init timeout dbg=%02h", dbg_info);
            $finish;
        end
        $display("PASS: init done");

        //---------------- 背景预填 0x000000-0x000FFF（空洞字节读回背景而非 x）
        for (i = 0; i < 64; i = i + 1) begin
            beats_fill_const(16, 8'h5A);
            exp_apply(i*64, 16);
            axi_write(i*64, 16, 2'b01);
        end
        if (errors == 0) $display("PASS: background prefill 4KB");

        //---------------- T1 单拍全 strb 写读
        beats_fill(1, 8'h10, 4'b1111);
        exp_apply(23'h000000, 1);
        axi_write(23'h000000, 1, 2'b01);
        axi_read(23'h000000, 1, 2'b01);
        if (errors == 0) $display("PASS: T1 single beat write/read");

        //---------------- 背景铺底 256B（8 x 16 拍->直接 2 笔 16 拍）
        beats_fill(16, 8'h20, 4'b1111);
        exp_apply(23'h000100, 16);
        axi_write(23'h000100, 16, 2'b01);
        beats_fill(16, 8'h60, 4'b1111);
        exp_apply(23'h000180, 16);
        axi_write(23'h000180, 16, 2'b01);

        //---------------- T2 16 拍 64B（跨 core 字节段）写读
        beats_fill(16, 8'h40, 4'b1111);
        exp_apply(23'h000400, 16);
        axi_write(23'h000400, 16, 2'b01);
        axi_read(23'h000400, 16, 2'b01);
        if (errors == 0) $display("PASS: T2 64B burst across segments");

        //---------------- T3 strb 空洞部分写（beat1 空洞在中间 -> 字节段拆分）
        beat_set(0, 32'h11223344, 4'b1111);
        beat_set(1, 32'h55667788, 4'b0101);   // 空洞：bit1,bit3
        beat_set(2, 32'h99AABBCC, 4'b0011);   // 跨拍连续段（与 beat2 前 2 字节）
        exp_apply(23'h000600, 3);
        axi_write(23'h000600, 3, 2'b01);
        axi_read(23'h000600, 3, 2'b01);
        axi_read(23'h0005F0, 8, 2'b01);       // 连带周边背景一起校验
        if (errors == 0) $display("PASS: T3 strobe gap partial write");

        //---------------- T4 非对齐单拍写读（addr=0x7, 合法 AXI4 字节通道 wstrb=4'b1000）
        beat_set(0, 32'hDEADBEEF, 4'b1000);
        exp_apply(23'h000007, 1);
        axi_write(23'h000007, 1, 2'b01);
        axi_read(23'h000004, 2, 2'b01);       // 覆盖对齐边界
        if (errors == 0) $display("PASS: T4 unaligned single beat");

        //---------------- T5 读跨 chunk（48B > 32B：2 次 core 读）
        beats_fill(8, 8'h80, 4'b1111);
        exp_apply(23'h000900, 8);
        axi_write(23'h000900, 8, 2'b01);
        axi_read(23'h0008F0, 12, 2'b01);      // 从前面跨进来
        if (errors == 0) $display("PASS: T5 read across chunks");

        //---------------- T6 非法 WRAP (nbeats=3) 与 FIXED -> SLVERR
        beats_fill(3, 8'hF0, 4'b1111);
        axi_write(23'h000A00, 3, 2'b10);      // 非法长度 WRAP：期望 SLVERR、数据不落
        if (bresp !== 2'b10) begin
            errors = errors + 1;
            $display("[%0t] ERR illegal-wrap-write bresp=%b (exp SLVERR)", $time, bresp);
        end else
            $display("PASS: T6 illegal wrap write returns SLVERR");
        axi_read(23'h000A00, 3, 2'b10);       // 非法长度 WRAP 读：期望 SLVERR & rdata=0
        axi_write(23'h000A00, 2, 2'b00);      // FIXED 写：期望 SLVERR
        if (bresp !== 2'b10) begin
            errors = errors + 1;
            $display("[%0t] ERR fixed-write bresp=%b (exp SLVERR)", $time, bresp);
        end
        axi_read(23'h000A00, 2, 2'b00);       // FIXED 读：期望 SLVERR & rdata=0
        if (errors == 0)
            $display("PASS: T6 illegal wrap & fixed return SLVERR");

        // AUDIT (tb-audit): all-zero WSTRB burst robustness (INCR + WRAP)
        beat_set(0, 32'h0, 4'b0000);
        beat_set(1, 32'h0, 4'b0000);
        axi_write(23'h000B00, 2, 2'b01);
        beat_set(2, 32'h0, 4'b0000);
        beat_set(3, 32'h0, 4'b0000);
        axi_write(23'h000B04, 4, 2'b10);
        if (bresp !== 2'b00) begin
            errors = errors + 1;
            $display("[%0t] ERR zero-strb WRAP bresp=%b (exp OKAY)", $time, bresp);
        end
        $display("PASS: audit all-zero WSTRB INCR+WRAP bursts completed (bresp=%b)", bresp);
        if (errors == 0) $display("\n==== L3-AXI4 ALL PASS ====\n");
        else $display("\n==== L3-AXI4 FAIL: %0d errors ====\n", errors);
        $finish;
    end

endmodule
