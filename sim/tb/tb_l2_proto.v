`timescale 1ns / 1ps
//=============================================================================================
// tb_l2_proto : L2 协议级验证
//   DUT: psram_ctrl_core + psram_ref_phy（行为级 QSPI 主机） + psram_qspi_model（芯片模型）
//   检查：init 命令在引脚上的真实序列（模型观察口）、QPI 进出、EB/38 数据回环、
//         模型协议断言（tCEM/命令宽度/66-99 配对）为 0
//   本 TB 也是将来 L3（真 PHY RTL）回归的载体：替换 ref_phy 即可
//=============================================================================================

module tb_l2_proto;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #10 clk = ~clk;   // 50MHz

    localparam integer DW = 32;
    localparam integer AW = 23;
    localparam integer BB = 32;
    localparam integer BPB = DW/8;
    localparam integer BEATS = BB/BPB;

    reg          wr_valid = 1'b0;
    reg [AW-1:0] wr_addr;
    reg [5:0]    wr_len;
    reg [DW-1:0] wr_data;
    wire         wr_ready;

    reg          rd_req = 1'b0;
    reg [AW-1:0] rd_addr;
    reg [5:0]    rd_len;
    wire         rd_accept;
    wire [DW-1:0] rd_data;
    wire         rd_valid;
    reg          rd_ready = 1'b0;

    wire         init_done, cal_pass;
    wire [7:0]   dbg_info;

    wire         txn_req, txn_wr, txn_gnt, txn_done, txn_err;
    wire [7:0]   txn_cmd;
    wire [23:0]  txn_addr;
    wire [15:0]  txn_len;
    wire         wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire [7:0]   wbyte, rbyte;
    wire         qpi_mode;
    wire         txn_qcmd;

    wire         csn, sclk;
    wire [3:0]   io;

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
        .o_txn_qcmd(txn_qcmd),
        .o_wbyte(wbyte), .o_wbyte_valid(wbyte_valid), .i_wbyte_ready(wbyte_ready),
        .i_rbyte(rbyte), .i_rbyte_valid(rbyte_valid), .o_rbyte_ready(rbyte_ready),
        .o_qpi_mode(qpi_mode)
    );

    psram_ref_phy #(.TCLK(20), .VERBOSE(0)) phy (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    wire [7:0] mdl_dbg_cmd;
    wire       mdl_dbg_valid;
    wire [7:0] mdl_errs;

    psram_qspi_model #(.MEM_BYTES(1<<16), .VERBOSE(1)) mdl (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(mdl_dbg_cmd), .dbg_cmd_valid(mdl_dbg_valid),
        .protocol_errs(mdl_errs)
    );

    //------------------------------------------------------------------ 引脚上的命令日志（sclk 域采样）
    reg [7:0] cmdlog [0:31];
    integer   cmdn = 0;
    always @(negedge sclk)
        if (mdl_dbg_valid && cmdn < 32) begin
            cmdlog[cmdn] = mdl_dbg_cmd;
            cmdn = cmdn + 1;
        end

    //------------------------------------------------------------------ 期望值（与 L1 同一公式）
    function [31:0] exp_word(input [22:0] a, input integer b, input [31:0] seed);
        integer g;
        begin
            for (g = 0; g < 4; g = g + 1)
                exp_word[8*g +: 8] = seed[7:0] + a[6:0] + b*4 + g;
        end
    endfunction

    integer errors = 0;
    integer errs_base = 0;

    task wr_burst(input [22:0] a, input integer len, input [31:0] seed);
        integer b, nbeats;
        begin
            nbeats = (len + BPB - 1) / BPB;
            @(negedge clk);
            wr_valid = 1'b1;
            wr_addr  = a;
            wr_len   = len[5:0];
            wr_data  = exp_word(a, 0, seed);
            for (b = 0; b < nbeats; b = b + 1) begin
                while (wr_ready !== 1'b1) @(negedge clk);
                @(negedge clk);
                if (b < nbeats-1) wr_data = exp_word(a, b+1, seed);
            end
            wr_valid = 1'b0;
        end
    endtask

    task rd_burst(input [22:0] a, input integer len, input [31:0] seed);
        integer b, nbeats, nv;
        reg [31:0] w, e, m;
        begin
            nbeats = (len + BPB - 1) / BPB;
            @(negedge clk);
            rd_req  = 1'b1;
            rd_addr = a;
            rd_len  = len[5:0];
            while (rd_accept !== 1'b1) @(negedge clk);
            rd_req = 1'b0;
            rd_ready = 1'b1;
            for (b = 0; b < nbeats; b = b + 1) begin
                while (rd_valid !== 1'b1) @(negedge clk);
                e = exp_word(a, b, seed);
                w = rd_data;
                nv = (len - b*BPB >= BPB) ? BPB : (len - b*BPB);
                m = (nv == BPB) ? 32'hFFFFFFFF : ~(32'hFFFFFFFF << (8*nv));
                if ((w & m) !== (e & m)) begin
                    errors = errors + 1;
                    $display("[%0t] ERR rd a=%06h beat=%0d got=%08h exp=%08h mask=%08h",
                             $time, a, b, w, e, m);
                end
                @(negedge clk);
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
        if (init_done !== 1'b1) begin
            $display("FAIL: init_done timeout (dbg=%02h)", dbg_info);
            $finish;
        end
        $display("[%0t] init done", $time);
        errs_base = mdl_errs;
        // init 阶段协议错误必须为 0（旧版直接在 init 后取基线，init 错误被吸收）
        if (errs_base != 0) begin
            errors = errors + 1;
            $display("FAIL: model protocol_errs in init = %0d", errs_base);
        end else
            $display("PASS: model protocol_errs == 0 after init");

        //---------------- 引脚级 init 序列
        // 双格式前导（芯片 SPI 冷启动视角）：QPI 格式 66/99 不完整被忽略 -> 可见 66 66 99 9F 35
        if (cmdn < 5 ||
            {cmdlog[0], cmdlog[1], cmdlog[2], cmdlog[3], cmdlog[4]}
                !== {8'h66, 8'h66, 8'h99, 8'h9F, 8'h35}) begin
            errors = errors + 1;
            $display("FAIL: pin-level init seq (%0d cmds): %02h %02h %02h %02h %02h",
                     cmdn, cmdlog[0], cmdlog[1], cmdlog[2], cmdlog[3], cmdlog[4]);
        end else
            $display("PASS: pin-level init sequence (dual-format prologue; SPI-visible 66 66 99 9F 35)");

        if (mdl.qpi !== 1'b1) begin
            errors = errors + 1;
            $display("FAIL: model not in QPI mode after init");
        end else
            $display("PASS: model entered QPI mode");

        //---------------- T1 写读回环（全协议路径）
        wr_burst(23'h000100, BB, 32'hB1);
        rd_burst(23'h000100, BB, 32'hB1);
        if (errors == 0) $display("PASS: T1 protocol write/read loopback");

        //---------------- T2 不同区域两笔
        wr_burst(23'h000200, BB, 32'hB2);
        wr_burst(23'h000300, BB, 32'hB3);
        rd_burst(23'h000300, BB, 32'hB3);
        rd_burst(23'h000200, BB, 32'hB2);
        if (errors == 0) $display("PASS: T2 two-region loopback");

        //---------------- T3 连续 burst（检查事务间 tCPH/命令衔接）
        for (i = 0; i < 4; i = i + 1)
            wr_burst(23'h004000 + i*BB, BB, 32'hC0 + i);
        for (i = 0; i < 4; i = i + 1)
            rd_burst(23'h004000 + i*BB, BB, 32'hC0 + i);
        if (errors == 0) $display("PASS: T3 back-to-back bursts");

        //---------------- 协议断言（init 双格式前导在 QPI 残留场景会产生预期错误，
        //                故以 init 完成时刻为基线，只检查数据阶段 0 新增）
        if (mdl_errs == errs_base)
            $display("PASS: model protocol_errs delta = 0 (base=%0d)", errs_base);
        else begin
            errors = errors + 1;
            $display("FAIL: model protocol_errs delta = %0d (base=%0d)", mdl_errs - errs_base, errs_base);
        end

        //---------------- 结果
        if (errors == 0)
            $display("\n==== L2 ALL PASS ====\n");
        else
            $display("\n==== L2 FAIL: %0d errors ====\n", errors);
        $finish;
    end

endmodule
