`timescale 1ns / 1ps
//=============================================================================================
// tb_l1_core : L1 核心逻辑级验证
//   DUT: psram_ctrl_core + psram_txn_agent（事务执行器，直接读写内部数组，不涉及 SPI 引脚）
//   检查：init 命令序列、写读回环数据完整性、通道并发仲裁、随机反压、init 失败路径（+BAD_ID）
//   自检：TB 用独立公式计算期望值，逐字比对；结束打印 PASS/FAIL
//=============================================================================================

module tb_l1_core;

    //------------------------------------------------------------------ 时钟复位
    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #10 clk = ~clk;   // 50MHz

    //------------------------------------------------------------------ DUT
    localparam integer DW = 32;
    localparam integer AW = 23;
    localparam integer BB = 32;
    localparam integer BPB = DW/8;      // 4
    localparam integer BEATS = BB/BPB;  // 8

    reg          wr_valid = 1'b0;
    reg [AW-1:0] wr_addr;
    reg [7:0]    wr_len;
    reg [DW-1:0] wr_data;
    wire         wr_ready;

    reg          rd_req = 1'b0;
    reg [AW-1:0] rd_addr;
    reg [7:0]    rd_len;
    wire         rd_accept;
    wire [DW-1:0] rd_data;
    wire         rd_valid;
    reg          rd_ready = 1'b0;

    wire         init_done, cal_pass;
    wire [7:0]   dbg_info;

    wire         txn_req, txn_wr, txn_gnt, txn_done, txn_err;
    wire [7:0]   txn_cmd, wbyte, rbyte;
    wire [23:0]  txn_addr;
    wire [15:0]  txn_len;
    wire         wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire         qpi_mode;

    wire [7:0]   agent_dbg_cmd;      // 显式声明：隐式网线在 xsim 下默认 1 位宽
    wire         agent_dbg_valid;

    psram_ctrl_core #(
        .DW(DW), .AW(AW), .BURST_BYTES(BB), .CLK_FREQ_MHZ(50), .INIT_US(150), .INIT_RETRY(3)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .wr_addr(wr_addr), .wr_len(wr_len), .wr_data(wr_data), .wr_valid(wr_valid), .wr_ready(wr_ready),
        .rd_addr(rd_addr), .rd_len(rd_len), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(rd_ready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .o_txn_req(txn_req), .o_txn_wr(txn_wr), .o_txn_cmd(txn_cmd),
        .o_txn_addr(txn_addr), .o_txn_len(txn_len),
        .i_txn_gnt(txn_gnt), .i_txn_done(txn_done), .i_txn_err(txn_err),
        .o_wbyte(wbyte), .o_wbyte_valid(wbyte_valid), .i_wbyte_ready(wbyte_ready),
        .i_rbyte(rbyte), .i_rbyte_valid(rbyte_valid), .o_rbyte_ready(rbyte_ready),
        .o_qpi_mode(qpi_mode)
    );

    psram_txn_agent #(.MEM_BYTES(1<<20), .RANDOM_STALL(1), .VERBOSE(0)) agent (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .dbg_cmd(agent_dbg_cmd), .dbg_cmd_valid(agent_dbg_valid)
    );

    //------------------------------------------------------------------ 命令日志（init 序列检查）
    reg [7:0] cmdlog [0:15];
    integer   cmdn = 0;
    always @(posedge clk)
        if (agent_dbg_valid && cmdn < 16) begin
            cmdlog[cmdn] = agent_dbg_cmd;
            cmdn = cmdn + 1;
        end

    //------------------------------------------------------------------ 期望值（独立公式）
    function [31:0] exp_word(input [22:0] a, input integer b, input [31:0] seed);
        integer g;
        begin
            for (g = 0; g < 4; g = g + 1)
                exp_word[8*g +: 8] = seed[7:0] + a[6:0] + b*4 + g;
        end
    endfunction

    integer errors = 0;

    //------------------------------------------------------------------ 写一笔 burst（len 字节，随机插空隙）
    task wr_burst(input [22:0] a, input integer len, input [31:0] seed, input integer gaps);
        integer b, nbeats;
        begin
            nbeats = (len + BPB - 1) / BPB;
            @(negedge clk);
            wr_valid = 1'b1;
            wr_addr  = a;
            wr_len   = len[7:0];
            wr_data  = exp_word(a, 0, seed);
            for (b = 0; b < nbeats; b = b + 1) begin
                while (wr_ready !== 1'b1) @(negedge clk);  // 本拍将在下个 posedge 被接受
                @(negedge clk);                            // 越过接受沿
                if (b < nbeats-1) begin
                    if (gaps != 0 && ({$random} % 3) == 0) begin
                        wr_valid = 1'b0;
                        @(negedge clk);
                        wr_valid = 1'b1;
                    end
                    wr_data = exp_word(a, b+1, seed);
                end
            end
            wr_valid = 1'b0;
        end
    endtask

    //------------------------------------------------------------------ 读一笔 burst 并比对（bpk: 随机反压）
    task rd_burst(input [22:0] a, input integer len, input [31:0] seed, input integer bp);
        integer b, nbeats, nv;
        reg [31:0] w, e, m;
        begin
            nbeats = (len + BPB - 1) / BPB;
            @(negedge clk);
            rd_req  = 1'b1;
            rd_addr = a;
            rd_len  = len[7:0];
            while (rd_accept !== 1'b1) @(negedge clk);
            rd_req = 1'b0;
            rd_ready = 1'b1;
            for (b = 0; b < nbeats; b = b + 1) begin
                while (rd_valid !== 1'b1) begin
                    if (bp != 0) rd_ready = (({$random} % 4) != 0);
                    @(negedge clk);
                end
                rd_ready = 1'b1;   // 保证本拍在接下来的 posedge 被消费
                e = exp_word(a, b, seed);
                w = rd_data;
                nv = (len - b*BPB >= BPB) ? BPB : (len - b*BPB);   // 末拍有效字节数
                m = (nv == BPB) ? 32'hFFFFFFFF : ~(32'hFFFFFFFF << (8*nv));
                if ((w & m) !== (e & m)) begin
                    errors = errors + 1;
                    $display("[%0t] ERR rd a=%06h beat=%0d got=%08h exp=%08h mask=%08h",
                             $time, a, b, w, e, m);
                end
                @(negedge clk);   // 越过消费沿
            end
            rd_ready = 1'b0;
        end
    endtask

    //------------------------------------------------------------------ 看门狗
    initial begin
        #3_000_000;
        $display("FAIL: watchdog timeout");
        $finish;
    end

    //------------------------------------------------------------------ 主流程
    integer i;
    integer waitc;
    reg     is_bad = 1'b0;
    reg [31:0] seed;
    initial begin
`ifdef BAD_ID
        is_bad = 1'b1;      // xsim 走编译宏（--testplusarg 经 cmd 转发会被 '=' 拆断）
`endif
    end

    initial begin
        errors = 0;
        repeat (4) @(negedge clk);
        rst_n = 1'b1;

        //---------------- init（最多等 400us）
        waitc = 0;
        while (init_done !== 1'b1 && waitc < 20000) begin
            @(negedge clk);
            waitc = waitc + 1;
        end

        if (is_bad) begin
            // init 失败路径：应锁定且 dbg_info[0]=1
            if (init_done === 1'b0 && dbg_info[0] === 1'b1)
                $display("\n==== L1(BAD_ID) PASS: init locked with dbg_info[0]=1 ====\n");
            else
                $display("\n==== L1(BAD_ID) FAIL: init_done=%b dbg_info=%02h ====\n",
                         init_done, dbg_info);
            $finish;
        end

        if (init_done !== 1'b1) begin
            $display("FAIL: init_done timeout (dbg=%02h)", dbg_info);
            $finish;
        end
        $display("[%0t] init done", $time);

        // 双格式前导：66(SPI) 66(QPI) 99(QPI) 66(SPI) 99(SPI) 9F 35（agent 事务级全可见）
        if (cmdn < 7 ||
            {cmdlog[0], cmdlog[1], cmdlog[2], cmdlog[3], cmdlog[4], cmdlog[5], cmdlog[6]}
                !== {8'h66, 8'h66, 8'h99, 8'h66, 8'h99, 8'h9F, 8'h35}) begin
            errors = errors + 1;
            $display("FAIL: init cmd seq (%0d) = %02h %02h %02h %02h %02h %02h %02h (exp 66 66 99 66 99 9F 35)",
                     cmdn, cmdlog[0], cmdlog[1], cmdlog[2], cmdlog[3], cmdlog[4], cmdlog[5], cmdlog[6]);
        end else
            $display("PASS: init cmd sequence (dual-format prologue + 9F 35)");

        //---------------- T1 单笔写读
        wr_burst(23'h001000, BB, 32'h05, 0);
        rd_burst(23'h001000, BB, 32'h05, 0);
        if (errors == 0) $display("PASS: T1 single burst write/read");

        //---------------- T2 多笔 + 随机间隙
        for (i = 0; i < 8; i = i + 1)
            wr_burst(23'h002000 + i*BB, BB, 32'h20 + i, 1);
        for (i = 0; i < 8; i = i + 1)
            rd_burst(23'h002000 + i*BB, BB, 32'h20 + i, 0);
        if (errors == 0) $display("PASS: T2 multi burst with gaps");

        //---------------- T3 读写并发 + 读反压
        seed = 32'h77;
        fork
            begin
                for (i = 0; i < 3; i = i + 1)
                    wr_burst(23'h003000 + i*BB, BB, seed + i, 1);
            end
            begin
                // 预填两笔（先写后读并发进行，读的是已写入区域）
                rd_burst(23'h001000, BB, 32'h05, 1);
                rd_burst(23'h002000, BB, 32'h20, 1);
            end
        join
        rd_burst(23'h003000, BB, seed + 0, 0);
        rd_burst(23'h003000 + BB, BB, seed + 1, 0);
        rd_burst(23'h003000 + 2*BB, BB, seed + 2, 0);
        if (errors == 0) $display("PASS: T3 concurrent + backpressure");

        //---------------- T4 可变长度（非整拍、单字节、非对齐）
        wr_burst(23'h004000, 10, 32'hAA, 0);          // 10 字节：2.5 拍
        rd_burst(23'h004000, 10, 32'hAA, 0);
        wr_burst(23'h004100, 1, 32'hBB, 0);           // 单字节
        rd_burst(23'h004100, 1, 32'hBB, 0);
        wr_burst(23'h004200 + 7, 17, 32'hCC, 0);      // 非对齐 17 字节
        rd_burst(23'h004200 + 7, 17, 32'hCC, 0);
        if (errors == 0) $display("PASS: T4 variable length (10/1/17 bytes, unaligned)");

        //---------------- 结果
        if (errors == 0)
            $display("\n==== L1 ALL PASS ====\n");
        else
            $display("\n==== L1 FAIL: %0d errors ====\n", errors);
        $finish;
    end

endmodule
