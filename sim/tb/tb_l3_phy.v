`timescale 1ns / 1ps
//=============================================================================================
// tb_l3_phy : L3 真 PHY 链路验证
//   DUT: psram_ctrl_core + psram_phy_ef(适配器+qspi_engine_ef+qspi_io) + psram_qspi_model
//   与 tb_l2_proto 相同的用例与断言，仅把行为级 ref_phy 换成可综合 PHY 链。
//   新增 T4 可变长度（10B/3B）覆盖引擎分块尾。
//=============================================================================================

module tb_l3_phy;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #10 clk = ~clk;   // 50MHz 引擎时钟 -> sclk 25MHz（功能仿真）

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
        .wr_full(), .rd_busy(),
        .o_txn_req(txn_req), .o_txn_wr(txn_wr), .o_txn_cmd(txn_cmd),
        .o_txn_addr(txn_addr), .o_txn_len(txn_len),
        .i_txn_gnt(txn_gnt), .i_txn_done(txn_done), .i_txn_err(txn_err),
        .o_txn_qcmd(txn_qcmd),
        .o_wbyte(wbyte), .o_wbyte_valid(wbyte_valid), .i_wbyte_ready(wbyte_ready),
        .i_rbyte(rbyte), .i_rbyte_valid(rbyte_valid), .o_rbyte_ready(rbyte_ready),
        .o_qpi_mode(qpi_mode)
    );

    psram_phy_ef #(.CLK_FREQ_MHZ(50), .TCEM_US(8)) u_phy (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd),
        .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    wire [7:0] mdl_dbg_cmd;
    wire       mdl_dbg_valid;
    wire [7:0] mdl_errs;

    psram_qspi_model #(.MEM_BYTES(1<<16), .VERBOSE(0)) mdl (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(mdl_dbg_cmd), .dbg_cmd_valid(mdl_dbg_valid),
        .protocol_errs(mdl_errs)
    );


    //------------------------------------------------------------------ 引脚命令日志
    reg [7:0] cmdlog [0:31];
    integer   cmdn = 0;
    always @(negedge sclk)
        if (mdl_dbg_valid && cmdn < 32) begin
            cmdlog[cmdn] = mdl_dbg_cmd;
            $display("CAP %0t cmdn=%0d cmd=%02h", $time, cmdn, mdl_dbg_cmd);
            cmdn = cmdn + 1;
        end

    //------------------------------------------------------------------ tCSP 检查（TB 级，不依赖模型）
    // datasheet: CE# 建立到第一个 SCK 上升沿 >= 2.5ns（LY68/ESP/APS 交集）。
    // 旧版 TB 无此项检查，engine 的 tCSP=0 违规无法被发现。
    realtime csp_t_fall;
    reg      csp_first;
    integer  csp_errs = 0;
    always @(negedge csn) begin
        csp_t_fall = $realtime;
        csp_first  = 1'b1;
        // 同 delta 调度下 posedge sclk 可能先于本块执行而漏检；csn 下降后极短时间
        // 若 sclk 已为高，则 tCSP≈0，直接判违规。
        #0.001;
        if (csn === 1'b0 && sclk === 1'b1 && csp_first) begin
            csp_first = 1'b0;
            csp_errs  = csp_errs + 1;
            $display("[%0t] TB ERROR: tCSP ~0 ns (<2.5ns, same-tick SCK rise)", $realtime);
        end
    end
    always @(posedge sclk) if (!csn && csp_first) begin
        csp_first = 1'b0;
        if (($realtime - csp_t_fall) < 2.5) begin
            csp_errs = csp_errs + 1;
            $display("[%0t] TB ERROR: tCSP=%.1f ns < 2.5ns", $realtime, $realtime - csp_t_fall);
        end
    end

    //------------------------------------------------------------------ 期望值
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




    // 引擎事务探针（临时）
    always @(posedge clk)
        if (u_phy.e_start && $time > 150000)
            $display("E %0t eng cmd=%02h qcmd=%b e_qpi=%b all4=%b short=%b core_st=%0d",
                     $time, u_phy.e_cmd, txn_qcmd, u_phy.e_qpi, u_phy.e_all4, u_phy.e_short, dut.state);
    always @(posedge sclk)
        if ($time > 150500 && $time < 151000)
            $display("S %0t sclk_rise mdl_valid=%b mdl_cmd=%02h mdl_phase=%0d csn=%b io=%b engcnt=%0d",
                     $time, mdl.dbg_cmd_valid, mdl.dbg_cmd, mdl.phase, csn, io, u_phy.u_eng.counter);
    always @(negedge sclk)
        if ($time > 150500 && $time < 151000)
            $display("N %0t sclk_fall mdl_valid=%b io=%b", $time, mdl.dbg_cmd_valid, io);

    //------------------------------------------------------------------ 看门狗
    initial begin
        #5_000_000;
        $display("FAIL: watchdog timeout");
        $finish;
    end

    //------------------------------------------------------------------ 主流程
    integer i;
    integer waitc;
    integer errs_init;
    initial begin
        errors = 0;
        repeat (4) @(negedge clk);
        rst_n = 1'b1;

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

        // init 阶段协议错误必须为 0（旧版 errs_base 拖到 T5 之后，init/T1..T4 错误会被吸收）
        errs_init = mdl_errs;
        if (errs_init != 0) begin
            errors = errors + 1;
            $display("FAIL: model protocol_errs in init = %0d", errs_init);
        end else
            $display("PASS: model protocol_errs == 0 after init");

        // 双格式前导：66(SPI) 66(QPI) 99(QPI) 66(SPI) 99(SPI) 9F 35
        // 芯片视角（SPI 模式冷启动）：QPI 格式的 66/99 因命令不完整被正确忽略，
        // 可见日志 = 66 66 99 9F 35（引擎侧已由 E 探针确认为 7 笔全序列）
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

        wr_burst(23'h000100, BB, 32'hB1);
        rd_burst(23'h000100, BB, 32'hB1);
        if (errors == 0) $display("PASS: T1 protocol write/read loopback");

        wr_burst(23'h000200, BB, 32'hB2);
        wr_burst(23'h000300, BB, 32'hB3);
        rd_burst(23'h000300, BB, 32'hB3);
        rd_burst(23'h000200, BB, 32'hB2);
        if (errors == 0) $display("PASS: T2 two-region loopback");

        for (i = 0; i < 4; i = i + 1)
            wr_burst(23'h004000 + i*BB, BB, 32'hC0 + i);
        for (i = 0; i < 4; i = i + 1)
            rd_burst(23'h004000 + i*BB, BB, 32'hC0 + i);
        if (errors == 0) $display("PASS: T3 back-to-back bursts");

        //---------------- T4 可变长度（引擎 4B 分块 + 尾块）
        wr_burst(23'h005000, 10, 32'hD1);
        rd_burst(23'h005000, 10, 32'hD1);
        wr_burst(23'h005100, 3, 32'hD2);
        rd_burst(23'h005100, 3, 32'hD2);
        wr_burst(23'h005200, 1, 32'hD3);
        rd_burst(23'h005200, 1, 32'hD3);
        if (errors == 0) $display("PASS: T4 variable length (10/3/1 bytes)");

        // T1..T4 数据阶段协议错误必须为 0（与 init 基线比较，不能拖到 T5 之后才建基线）
        if (mdl_errs != errs_init) begin
            errors = errors + 1;
            $display("FAIL: model protocol_errs after T1..T4 = %0d (init base=%0d)", mdl_errs, errs_init);
        end else
            $display("PASS: model protocol_errs == 0 after T1..T4");

        //---------------- T5 事务中途复位 -> 自动重 init -> 恢复访问
        begin : mid_reset_test
            reg [22:0] ra;
            ra = 23'h006000;
            @(negedge clk);
            wr_valid = 1'b1; wr_addr = ra; wr_len = 6'd32; wr_data = 32'h12345678;
            // 等引擎真正进事务（csn 拉低）
            wait (csn === 1'b0);
            @(negedge clk);
            rst_n = 1'b0; wr_valid = 1'b0;
            repeat (10) @(negedge clk);
            rst_n = 1'b1;
            waitc = 0;
            while (init_done !== 1'b1 && waitc < 20000) begin @(negedge clk); waitc = waitc + 1; end
            if (init_done !== 1'b1) begin
                errors = errors + 1; $display("FAIL: T5 re-init timeout");
            end else begin
                // 收窄基线：复位打断产生的固定伪影在重 init 完成时计入基线；
                // 之后 T5 的写/读事务若有新协议错误必须被发现（旧版把基线拖到写读之后）
                errs_base = mdl_errs;
                wr_burst(ra, BB, 32'hE5);
                rd_burst(ra, BB, 32'hE5);
                if (mdl_errs != errs_base) begin
                    errors = errors + 1;
                    $display("FAIL: model protocol_errs in T5 post-reset transactions = %0d (base=%0d)",
                             mdl_errs, errs_base);
                end else if (errors == 0)
                    $display("PASS: T5 mid-transaction reset recovery");
            end
        end

        //---------------- T6 tCEM 看门狗注入（force 计数器逼近限值 -> dbg_info[1] 锁存）
        begin : tcem_inject_test
            reg [7:0] d0;
            @(negedge clk);
            wr_valid = 1'b1; wr_addr = 23'h007000; wr_len = 6'd32; wr_data = 32'h0;
            @(negedge clk); @(negedge clk);
            wait (csn === 1'b0);
            @(negedge clk);
            force u_phy.tcem_cnt = 16'd399;        // 50MHz×8us=400，逼近限值
            @(posedge clk);
            release u_phy.tcem_cnt;
            @(posedge clk);
            if (txn_err !== 1'b1) begin
                errors = errors + 1; $display("FAIL: T6 watchdog txn_err=%b", txn_err);
            end else
                $display("PASS: T6 tCEM watchdog fires (txn_err level)");
            // 收尾：正常结束这笔写
            wr_valid = 1'b0;
            @(negedge clk); @(negedge clk); @(negedge clk); @(negedge clk);
            d0 = dbg_info;
            if (d0[1] !== 1'b1) begin
                errors = errors + 1; $display("FAIL: T6 dbg_info[1] not latched (dbg=%02h)", d0);
            end else
                $display("PASS: T6 dbg_info[1] latched");
            // 看门狗不应破坏事务：等 core 回 idle（wbuf_full 清除）
            waitc = 0;
            while (wr_ready !== 1'b1 && waitc < 10000) begin @(negedge clk); waitc = waitc + 1; end
            if (wr_ready !== 1'b1) begin
                errors = errors + 1; $display("FAIL: T6 core did not recover from injected txn");
            end
        end

        // TB 级 tCSP 检查结果（不依赖模型；旧版无此检查）
        errors = errors + csp_errs;
        if (csp_errs == 0)
            $display("PASS: tCSP >= 2.5ns on all frames");
        else
            $display("FAIL: tCSP violations = %0d", csp_errs);

        // T5 中途复位带回 1 个预期 tCHD 伪影（异步复位时序），基线后允许 <=1 新增
        if (mdl_errs <= errs_base)
            $display("PASS: model protocol_errs delta OK (base=%0d now=%0d)", errs_base, mdl_errs);
        else begin
            errors = errors + 1;
            $display("FAIL: model protocol_errs delta = %0d (base=%0d now=%0d)", mdl_errs - errs_base, errs_base, mdl_errs);
        end

        if (errors == 0)
            $display("\n==== L3-PHY ALL PASS ====\n");
        else
            $display("\n==== L3-PHY FAIL: %0d errors ====\n", errors);
        $finish;
    end

endmodule
