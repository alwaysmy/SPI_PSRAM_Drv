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
    reg  [2:0]        awsize = 3'd2;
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
    reg  [2:0]        arsize = 3'd2;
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
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(awsize), .awburst(awburst),
        .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst),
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

    //------------------------------------------------------------------ 期望模型（字节粒度，严格 AXI4 车道）
    reg [7:0] exp_mem [0:1<<17];
    integer errors = 0;
    integer i, b;

    reg [DW-1:0]   bfm_wdata [0:255];
    reg [BPB-1:0]  bfm_wstrb [0:255];

    task beat_set(input integer idx, input [31:0] v, input [3:0] s);
        begin
            bfm_wdata[idx] = v;
            bfm_wstrb[idx] = s;
        end
    endtask

    function [22:0] f_next_addr(input [22:0] a, input [2:0] sz, input [1:0] burst, input integer nbeats);
        reg [22:0] nxt;
        reg [22:0] wbytes;
        reg [22:0] wmask;
        begin
            case (sz)
                3'd0:    nxt = a + 23'd1;
                3'd1:    nxt = {a[22:1], 1'b0} + 23'd2;
                default: nxt = {a[22:2], 2'b00} + 23'd4;
            endcase
            if (burst == 2'b10) begin
                wbytes = nbeats << sz;
                wmask  = wbytes - 23'd1;
                f_next_addr = (a & ~wmask) | (nxt & wmask);
            end else begin
                f_next_addr = nxt;
            end
        end
    endfunction

    //------------------------------------------------------------------ AXI BFM
    task axi_write_sz(input [22:0] addr, input integer nbeats, input [2:0] sz, input [1:0] burst, input [1:0] exp_resp);
        integer k;
        begin
            @(negedge clk);
            awvalid = 1'b1; awaddr = addr; awlen = nbeats-1; awsize = sz; awburst = burst;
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
            if (bresp !== exp_resp) begin
                errors = errors + 1;
                $display("[%0t] ERR bresp=%b (exp %b)", $time, bresp, exp_resp);
            end
            @(negedge clk);
            bready = 1'b0;
        end
    endtask

    task axi_write(input [22:0] addr, input integer nbeats, input [1:0] burst);
        begin
            axi_write_sz(addr, nbeats, 3'd2, burst, (burst == 2'b01) ? 2'b00 : 2'b10);
        end
    endtask

    task axi_read_sz(input [22:0] addr, input integer nbeats, input [2:0] sz, input [1:0] burst, input [1:0] exp_resp);
        integer k, g;
        reg [22:0] cur_a, word_base;
        reg [7:0] eb;
        integer nbytes, lane_lo, lane_hi;
        begin
            @(negedge clk);
            arvalid = 1'b1; araddr = addr; arlen = nbeats-1; arsize = sz; arburst = burst;
            while (arready !== 1'b1) @(negedge clk);
            @(negedge clk);
            arvalid = 1'b0;

            cur_a  = addr;
            nbytes = (1 << sz);
            rready = 1'b1;
            for (k = 0; k < nbeats; k = k + 1) begin
                while (rvalid !== 1'b1) @(negedge clk);
                if (rid !== 4'h6) begin
                    errors = errors + 1;
                    $display("[%0t] ERR rid=%0h (exp 6)", $time, rid);
                end
                if (rresp !== exp_resp) begin
                    errors = errors + 1;
                    $display("[%0t] ERR rresp=%b (exp %b)", $time, rresp, exp_resp);
                end
                if (exp_resp == 2'b00) begin
                    word_base = {cur_a[22:2], 2'b00};
                    lane_lo   = cur_a[1:0];
                    lane_hi   = ((cur_a & ~(nbytes - 1)) + nbytes - 1) & 3;
                    for (g = lane_lo; g <= lane_hi; g = g + 1) begin
                        eb = exp_mem[word_base + g];
                        if (rdata[8*g +: 8] !== eb) begin
                            errors = errors + 1;
                            $display("[%0t] ERR rd a=%06h beat=%0d lane=%0d got=%02h exp=%02h",
                                     $time, word_base + g, k, g, rdata[8*g +: 8], eb);
                        end
                    end
                    cur_a = f_next_addr(cur_a, sz, burst, nbeats);
                end else begin
                    if (rdata !== 32'd0) begin
                        errors = errors + 1;
                        $display("[%0t] ERR bad-rd rdata=%08h (exp 0)", $time, rdata);
                    end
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

    task axi_read(input [22:0] addr, input integer nbeats, input [1:0] burst);
        begin
            axi_read_sz(addr, nbeats, 3'd2, burst, (burst == 2'b01) ? 2'b00 : 2'b10);
        end
    endtask

    // 期望侧：严格按 AXI4 总线对齐基址 + WSTRB 应用写（支持 INCR / WRAP）
    task exp_apply_burst(input [22:0] addr, input integer nbeats, input [2:0] sz, input [1:0] burst);
        integer k, g;
        reg [22:0] cur_a, word_base;
        begin
            cur_a = addr;
            for (k = 0; k < nbeats; k = k + 1) begin
                word_base = {cur_a[22:2], 2'b00};
                for (g = 0; g < BPB; g = g + 1)
                    if (bfm_wstrb[k][g])
                        exp_mem[word_base + g] = bfm_wdata[k][8*g +: 8];
                cur_a = f_next_addr(cur_a, sz, burst, nbeats);
            end
        end
    endtask

    task exp_apply_sz(input [22:0] addr, input integer nbeats, input [2:0] sz);
        begin
            exp_apply_burst(addr, nbeats, sz, 2'b01);
        end
    endtask

    task exp_apply(input [22:0] addr, input integer nbeats);
        begin
            exp_apply_sz(addr, nbeats, 3'd2);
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

        //---------------- 背景预填 0x000000-0x000FFF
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

        //---------------- T2 16 拍 64B（跨 core 字节段）写读
        beats_fill(16, 8'h40, 4'b1111);
        exp_apply(23'h000400, 16);
        axi_write(23'h000400, 16, 2'b01);
        axi_read(23'h000400, 16, 2'b01);
        if (errors == 0) $display("PASS: T2 64B burst across segments");

        //---------------- T3 strb 空洞部分写（免读改写）
        beat_set(0, 32'h11223344, 4'b1111);
        beat_set(1, 32'h55667788, 4'b0101);
        beat_set(2, 32'h99AABBCC, 4'b0011);
        exp_apply(23'h000600, 3);
        axi_write(23'h000600, 3, 2'b01);
        axi_read(23'h000600, 3, 2'b01);
        axi_read(23'h0005F0, 8, 2'b01);
        if (errors == 0) $display("PASS: T3 strobe gap partial write");

        //---------------- T4 合法非对齐首拍（Arm IHI0022H: addr=0x7, SIZE=2 -> 仅 lane3 有效; beat1 -> 0x8..0xB）
        beat_set(0, 32'hDE000000, 4'b1000);
        beat_set(1, 32'hCAFEBABE, 4'b1111);
        exp_apply_sz(23'h000007, 2, 3'd2);
        axi_write_sz(23'h000007, 2, 3'd2, 2'b01, 2'b00);
        axi_read_sz(23'h000007, 2, 3'd2, 2'b01, 2'b00);
        axi_read(23'h000004, 2, 2'b01);
        if (errors == 0) $display("PASS: T4 legal unaligned INCR write/read");

        //---------------- T5 读跨 chunk（48B > 32B）
        beats_fill(8, 8'h80, 4'b1111);
        exp_apply(23'h000900, 8);
        axi_write(23'h000900, 8, 2'b01);
        axi_read(23'h0008F0, 12, 2'b01);
        if (errors == 0) $display("PASS: T5 read across chunks");

        //---------------- T6 非法 WRAP（len=2 非 2/4/8/16、非对齐地址）与 FIXED/RESERVED -> SLVERR 且不污染
        beats_fill(3, 8'hF0, 4'b1111);
        axi_write_sz(23'h000A00, 3, 3'd2, 2'b10, 2'b10); // illegal WRAP len=2 (3 beats)
        axi_read_sz (23'h000A00, 3, 3'd2, 2'b10, 2'b10);
        beats_fill(4, 8'hF1, 4'b1111);
        axi_write_sz(23'h000A02, 4, 3'd2, 2'b10, 2'b10); // unaligned WRAP addr for size=2
        axi_read_sz (23'h000A02, 4, 3'd2, 2'b10, 2'b10);
        axi_write_sz(23'h000A00, 2, 3'd2, 2'b00, 2'b10); // FIXED
        axi_read_sz (23'h000A00, 2, 3'd2, 2'b00, 2'b10);
        axi_write_sz(23'h000A00, 2, 3'd2, 2'b11, 2'b10); // RESERVED
        axi_read_sz (23'h000A00, 2, 3'd2, 2'b11, 2'b10);
        axi_read(23'h000A00, 4, 2'b01);                  // 确认原数据未受非法突发污染
        if (errors == 0) $display("PASS: T6 illegal WRAP / FIXED / RESERVED return SLVERR cleanly");

        //---------------- T7 四车道单字节写读（AWSIZE/ARSIZE=0，防 0x1001 写到 0x1002 的静默损坏）
        beat_set(0, 32'h00000011, 4'b0001); exp_apply_sz(23'h000B00, 1, 3'd0); axi_write_sz(23'h000B00, 1, 3'd0, 2'b01, 2'b00);
        beat_set(0, 32'h00002200, 4'b0010); exp_apply_sz(23'h000B01, 1, 3'd0); axi_write_sz(23'h000B01, 1, 3'd0, 2'b01, 2'b00);
        beat_set(0, 32'h00330000, 4'b0100); exp_apply_sz(23'h000B02, 1, 3'd0); axi_write_sz(23'h000B02, 1, 3'd0, 2'b01, 2'b00);
        beat_set(0, 32'h44000000, 4'b1000); exp_apply_sz(23'h000B03, 1, 3'd0); axi_write_sz(23'h000B03, 1, 3'd0, 2'b01, 2'b00);
        axi_read_sz(23'h000B00, 1, 3'd0, 2'b01, 2'b00);
        axi_read_sz(23'h000B01, 1, 3'd0, 2'b01, 2'b00);
        axi_read_sz(23'h000B02, 1, 3'd0, 2'b01, 2'b00);
        axi_read_sz(23'h000B03, 1, 3'd0, 2'b01, 2'b00);
        axi_read(23'h000B00, 1, 2'b01);
        if (errors == 0) $display("PASS: T7 4-lane single-byte narrow write/read");

        //---------------- T8 多拍 16-bit 窄 INCR 突发（AWSIZE/ARSIZE=1, 4 beats = 8B）
        beat_set(0, 32'h0000A1B1, 4'b0011);
        beat_set(1, 32'hC2D20000, 4'b1100);
        beat_set(2, 32'h0000E3F3, 4'b0011);
        beat_set(3, 32'h14240000, 4'b1100);
        exp_apply_sz(23'h000C00, 4, 3'd1);
        axi_write_sz(23'h000C00, 4, 3'd1, 2'b01, 2'b00);
        axi_read_sz(23'h000C00, 4, 3'd1, 2'b01, 2'b00);
        axi_read(23'h000C00, 2, 2'b01);
        if (errors == 0) $display("PASS: T8 multi-beat 16-bit narrow INCR write/read");

        //---------------- T9 保留区 [0x7FFC00, 0x800000) 与非法 SIZE 拦截
        beat_set(0, 32'hBAD0_BAD0, 4'b1111);
        axi_write_sz(23'h7FFC00, 1, 3'd2, 2'b01, 2'b10);
        axi_read_sz (23'h7FFC00, 1, 3'd2, 2'b01, 2'b10);
        axi_write_sz(23'h7FFBF8, 4, 3'd2, 2'b01, 2'b10);  // 跨入保留区边界
        axi_write_sz(23'h000100, 1, 3'd3, 2'b01, 2'b10);  // SIZE=3 (>4B) 非法
        axi_write_sz(23'h7FFC04, 4, 3'd2, 2'b10, 2'b10);  // WRAP 落在保留区内
        axi_read_sz (23'h7FFC04, 4, 3'd2, 2'b10, 2'b10);
        if (errors == 0) $display("PASS: T9 reserved-region & illegal-size guard");

        //---------------- T10 原生 WRAP 突发（2/4/8/16 拍 × size=0/1/2 + 3-chunk 64B 回绕 + 部分 WSTRB）
        // T10a: 2-beat x 4B WRAP from 0xD04 (0xD04 -> 0xD00)
        beats_fill(2, 8'h21, 4'b1111);
        exp_apply_burst(23'h000D04, 2, 3'd2, 2'b10);
        axi_write_sz(23'h000D04, 2, 3'd2, 2'b10, 2'b00);
        axi_read_sz (23'h000D04, 2, 3'd2, 2'b10, 2'b00);
        axi_read    (23'h000D00, 2, 2'b01);

        // T10b: 4-beat x 4B WRAP from 0xD1C (0xD1C -> 0xD10 -> 0xD14 -> 0xD18) with partial WSTRB
        beat_set(0, 32'hA1A2A3A4, 4'b1101);
        beat_set(1, 32'hB1B2B3B4, 4'b0000);
        beat_set(2, 32'hC1C2C3C4, 4'b1010);
        beat_set(3, 32'hD1D2D3D4, 4'b1111);
        exp_apply_burst(23'h000D1C, 4, 3'd2, 2'b10);
        axi_write_sz(23'h000D1C, 4, 3'd2, 2'b10, 2'b00);
        axi_read_sz (23'h000D1C, 4, 3'd2, 2'b10, 2'b00);
        axi_read    (23'h000D10, 4, 2'b01);

        // T10c: 8-beat x 4B (32B) WRAP from 0xD34 (0xD34..0xD3C -> 0xD20..0xD30)
        beats_fill(8, 8'h51, 4'b1111);
        exp_apply_burst(23'h000D34, 8, 3'd2, 2'b10);
        axi_write_sz(23'h000D34, 8, 3'd2, 2'b10, 2'b00);
        axi_read_sz (23'h000D34, 8, 3'd2, 2'b10, 2'b00);
        axi_read    (23'h000D20, 8, 2'b01);

        // T10d: 16-beat x 4B (64B) WRAP from 0xE04 (3 core chunks under BURST_BYTES=32: 0xE04..0xE20, 0xE24..0xE3C, 0xE00)
        beats_fill(16, 8'h71, 4'b1111);
        exp_apply_burst(23'h000E04, 16, 3'd2, 2'b10);
        axi_write_sz(23'h000E04, 16, 3'd2, 2'b10, 2'b00);
        axi_read_sz (23'h000E04, 16, 3'd2, 2'b10, 2'b00);
        axi_read_sz (23'h000E28, 16, 3'd2, 2'b10, 2'b00);
        axi_read    (23'h000E00, 16, 2'b01);

        // T10e: 4-beat x 2B narrow WRAP from 0xE46 (0xE46 -> 0xE40 -> 0xE42 -> 0xE44)
        beat_set(0, 32'h11220000, 4'b1100);
        beat_set(1, 32'h00003344, 4'b0011);
        beat_set(2, 32'h55660000, 4'b1100);
        beat_set(3, 32'h00007788, 4'b0011);
        exp_apply_burst(23'h000E46, 4, 3'd1, 2'b10);
        axi_write_sz(23'h000E46, 4, 3'd1, 2'b10, 2'b00);
        axi_read_sz (23'h000E46, 4, 3'd1, 2'b10, 2'b00);
        axi_read    (23'h000E40, 2, 2'b01);

        // T10f: 8-beat x 1B narrow WRAP from 0xE55 (0xE55..0xE57 -> 0xE50..0xE54)
        beat_set(0, 32'h00009100, 4'b0010); // 0xE55 -> lane 1
        beat_set(1, 32'h00920000, 4'b0100); // 0xE56 -> lane 2
        beat_set(2, 32'h93000000, 4'b1000); // 0xE57 -> lane 3
        beat_set(3, 32'h00000094, 4'b0001); // 0xE50 -> lane 0
        beat_set(4, 32'h00009500, 4'b0010); // 0xE51 -> lane 1
        beat_set(5, 32'h00960000, 4'b0100); // 0xE52 -> lane 2
        beat_set(6, 32'h97000000, 4'b1000); // 0xE53 -> lane 3
        beat_set(7, 32'h00000098, 4'b0001); // 0xE54 -> lane 0
        exp_apply_burst(23'h000E55, 8, 3'd0, 2'b10);
        axi_write_sz(23'h000E55, 8, 3'd0, 2'b10, 2'b00);
        axi_read_sz (23'h000E55, 8, 3'd0, 2'b10, 2'b00);
        axi_read    (23'h000E50, 2, 2'b01);
        if (errors == 0) $display("PASS: T10 native WRAP 2/4/8/16-beat (32b/16b/8b + 3-chunk + partial strb)");

        if (errors == 0) $display("\n==== L3-AXI4 ALL PASS ====\n");
        else $display("\n==== L3-AXI4 FAIL: %0d errors ====\n", errors);
        $finish;
    end

endmodule
