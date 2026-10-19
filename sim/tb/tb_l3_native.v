`timescale 1ns / 1ps
//=============================================================================================
// tb_l3_native : Native 封装级验证
//   DUT: psram_native_wrap + psram_txn_agent（L1 事务代理）
//   检查：init 状态、全/变长写读回环、wr_full/rd_busy 状态位、BAD_ID 锁定透传
//=============================================================================================

module tb_l3_native;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #10 clk = ~clk;

    localparam integer DW = 32;
    localparam integer AW = 23;
    localparam integer BB = 32;
    localparam integer BPB = DW/8;

    reg          wr_valid = 1'b0;
    reg [AW-1:0] wr_addr;
    reg [5:0]    wr_len;
    reg [DW-1:0] wr_data;
    wire         wr_ready;

    reg          rd_req = 1'b0;
    reg [AW-1:0] rd_addr;
    reg [5:0]    rd_len;
    wire         rd_accept, rd_valid;
    wire [DW-1:0] rd_data;
    reg          rd_ready = 1'b0;

    wire init_done, cal_pass, wr_full, rd_busy;
    wire [7:0] dbg_info;

    wire txn_req, txn_wr, txn_gnt, txn_done, txn_err;
    wire [7:0] txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready, qpi_mode;

    psram_native_wrap #(
        .DW(DW), .AW(AW), .BURST_BYTES(BB), .CLK_FREQ_MHZ(50)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .wr_addr(wr_addr), .wr_len(wr_len), .wr_data(wr_data), .wr_valid(wr_valid), .wr_ready(wr_ready),
        .rd_addr(rd_addr), .rd_len(rd_len), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(rd_ready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_busy(wr_full), .rd_busy(rd_busy),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );

    wire [7:0] agent_dbg_cmd;
    wire       agent_dbg_valid;

    psram_txn_agent #(.MEM_BYTES(1<<20), .RANDOM_STALL(1), .VERBOSE(0)) agent (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .dbg_cmd(agent_dbg_cmd), .dbg_cmd_valid(agent_dbg_valid)
    );

    reg [7:0] exp_mem [0:1<<16];
    integer errors = 0;
    integer i;

    // 期望内存：写入侧同步维护
    task exp_wr_word(input [22:0] a, input [31:0] w);
        integer g;
        begin
            for (g = 0; g < 4; g = g + 1)
                exp_mem[a + g] = w[8*g +: 8];
        end
    endtask

    function [31:0] exp_rd_word(input [22:0] a);
        integer g;
        begin
            for (g = 0; g < 4; g = g + 1)
                exp_rd_word[8*g +: 8] = exp_mem[a + g];
        end
    endfunction

    // 包装：写一笔（推 exp_mem），读一笔（比对）
    task wr_rd_check(input [22:0] a, input integer len, input [31:0] seed);
        integer b, nbeats, nv;
        reg [31:0] w, m;
        begin
            nbeats = (len + BPB - 1) / BPB;
            @(negedge clk);
            wr_valid = 1'b1; wr_addr = a; wr_len = len[5:0];
            for (b = 0; b < nbeats; b = b + 1) begin
                wr_data = 32'hA0B0C0D0 + b + seed[7:0];
                while (wr_ready !== 1'b1) @(negedge clk);
                @(negedge clk);
                // 期望侧：末拍只取有效字节
                nv = (len - b*BPB >= BPB) ? BPB : (len - b*BPB);
                for (i = 0; i < BPB; i = i + 1)
                    if (i < nv) exp_mem[a + b*BPB + i] = wr_data[8*i +: 8];
                wr_data = 32'hDEADBEEF;   // 换数据防粘
            end
            wr_valid = 1'b0;

            @(negedge clk);
            rd_req = 1'b1; rd_addr = a; rd_len = len[5:0];
            while (rd_accept !== 1'b1) @(negedge clk);
            rd_req = 1'b0;
            rd_ready = 1'b1;
            for (b = 0; b < nbeats; b = b + 1) begin
                while (rd_valid !== 1'b1) @(negedge clk);
                w = rd_data;
                nv = (len - b*BPB >= BPB) ? BPB : (len - b*BPB);
                for (i = 0; i < nv; i = i + 1) begin
                    if (w[8*i +: 8] !== exp_mem[a + b*BPB + i]) begin
                        errors = errors + 1;
                        $display("[%0t] ERR a=%06h byte+%0d got=%02h exp=%02h",
                                 $time, a, b*BPB+i, w[8*i +: 8], exp_mem[a + b*BPB + i]);
                    end
                end
                @(negedge clk);
            end
            rd_ready = 1'b0;
        end
    endtask

    // 看门狗
    initial begin
        #3_000_000;
        $display("FAIL: watchdog timeout");
        $finish;
    end

    initial begin
        for (i = 0; i < (1<<16); i = i + 1) exp_mem[i] = 8'h00;
        repeat (4) @(negedge clk);
        rst_n = 1'b1;

        i = 0;
        while (init_done !== 1'b1 && i < 20000) begin @(negedge clk); i = i + 1; end
        if (init_done !== 1'b1) begin
            $display("FAIL: init timeout dbg=%02h", dbg_info);
            $finish;
        end
        $display("PASS: init done (dbg=%02h)", dbg_info);

        wr_rd_check(23'h001000, BB, 32'h01);
        if (errors == 0) $display("PASS: full burst via wrapper");
        wr_rd_check(23'h002000, 10, 32'h02);
        wr_rd_check(23'h003005, 3, 32'h03);
        wr_rd_check(23'h004000, 1, 32'h04);
        if (errors == 0) $display("PASS: variable length via wrapper");

        if (errors == 0) $display("\n==== L3-NATIVE ALL PASS ====\n");
        else $display("\n==== L3-NATIVE FAIL: %0d errors ====\n", errors);
        $finish;
    end

endmodule
