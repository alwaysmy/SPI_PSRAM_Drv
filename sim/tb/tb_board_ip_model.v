`timescale 1ns/1ps
//=================================================================================================
// tb_board_ip_model : XillyUSB 读通道标准 FWFT 语义 TB（ModelSim）
//
// 版本说明（2026-11-22 v2）：撤回 v1 的"恒拉模式"假设（板测证据不足：cnt_rden 停增
// 更可能因 PC 侧停止 read 导致 IP FIFO 停拉，是测试脚本伪影）。本版按 XillyUSB 官方
// FWFT 语义建模：empty=0 时 IP 发 rden，次拍采样 r_data。
//
// 复现板上 diag 序列（数据形状对齐）：
//   T1  写 4KB（寄存器化 full 写主机——此项 ILA 已实证）-> close -> 排空
//   T2  读会话消费 64 字逐字校验
//   T3  再连续消费 512 字（压力段）+ 全量校验
//   T4  死锁探测：等待额外预取发生（racc 增长）或 200µs 超时报告卡点状态
//=================================================================================================
module tb_board_ip_model;

    reg clock = 0;
    always #4 clock = ~clock;              // 125MHz bus_clk

    reg         host_w_open = 0, host_r_open = 0;
    reg  [31:0] w_data_h = 0;
    wire [31:0] r_data_h;
    wire        w_full, r_empty;

    wire        csn, sclk;
    wire [3:0]  io;
    wire [1:0]  led;
    wire [7:0]  model_errs;

    psram_top #(.INIT_US(1), .POR_CYCLES(16)) dut (
        .sys_clk(clock), .psram_csn(csn), .psram_sclk(sclk), .psram_io(io), .led(led),
        .gtx_refclk_p(1'b0), .gtx_refclk_n(1'b0), .gtx_rxp(1'b0), .gtx_rxn(1'b0),
        .gtx_txp(), .gtx_txn()
    );

    wire [7:0] dbg_cmd;
    wire       dbg_cmd_valid;
    psram_qspi_model #(.MEM_BYTES(8192), .VERBOSE(1), .TCPH_NS(50), .TPU_US(1)) mem (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(dbg_cmd), .dbg_cmd_valid(dbg_cmd_valid), .protocol_errs(model_errs)
    );
    always @(posedge dbg_cmd_valid)
        $display("[CMD] t=%0t model decoded cmd=%02X (qpi=%b)", $time, dbg_cmd, mem.qpi);
    // T2 时段（t>400ms）首个 CS# 帧波形监视：前 20 个 sck 边沿
    reg t2_mon = 0;
    initial begin
        wait ($time > 400_000 && csn == 1'b0);
        if (!t2_mon) begin : t2w
            integer n;
            t2_mon = 1;
            $display("[T2FRM] CS low at t=%0t", $time);
            for (n = 0; n < 20; n = n + 1) begin
                @(mem.clk);
                #1;
                $display("[T2FRM] t=%0t sck=%b io=%b phase=%0d nib=%0d bitc=%0d cmd_s=%h | eng ctr=%0d",
                         $time, mem.clk, mem.io, mem.phase, mem.nib, mem.bitc, mem.cmd_s,
                         dut.u_phy.u_eng.counter);
            end
        end
    end

    // ---- force 用户口（SIM_NO_USB 分支绑 0，force 覆盖——tb_top_usb 既有手法）----
    reg force_wren = 0;
    reg ip_rden;                     // 读主机 rden（组合，声明前置供 force 使用）
    initial begin
        wait (dut.rst_n === 1'b1);
        force dut.u_w_open = host_w_open;
        force dut.u_r_open = host_r_open;
        force dut.u_w_wren = force_wren;
        force dut.u_w_data = w_data_h;
        force dut.u_r_rden = ip_rden;
    end

    //================================================================== 写主机：寄存器化 full（ILA 实证）
    reg  [31:0] txq [0:1023];
    integer     txi = 0;
    reg         pend = 0;
    reg  [31:0] host_word = 0;
    reg         full_q = 0;
    wire w_full_i = dut.w_full;
    wire r_empty_i = dut.r_empty;
    wire [31:0] r_data_i = dut.r_data;      // [接线修正] r_data_h 原为悬空 wire（Z 的来源）
    always @(posedge clock) full_q <= w_full_i;

    always @(posedge clock) begin
        if (pend) begin
            force_wren <= 1'b1;
            w_data_h   <= host_word;
            pend       <= 1'b0;
        end else begin
            force_wren <= 1'b0;
            if (host_w_open && txi < 1024 && !full_q) begin
                host_word <= txq[txi];
                pend      <= 1'b1;
                txi       <= txi + 1;
            end
        end
    end

    //================================================================== 读主机：标准 FWFT（empty=0 发 rden，次拍采样）
    reg  [31:0] rxq [0:2047];
    integer     rxc = 0;
    reg         ip_sample = 0;

    // IP 决策：empty=0 且会话开且还需要数据 -> 发 rden（组合，本拍有效）
    integer     need_words;
    always @(*) ip_rden = host_r_open && !r_empty_i && ((rxc + (ip_sample?1:0)) < need_words);  // 预扣在途采样

    always @(posedge clock) begin
        ip_sample <= ip_rden;                    // 次拍采样（寄存器化输入语义）
        if (ip_sample) begin
            rxq[rxc] <= r_data_i;
            rxc      <= rxc + 1;
            if (rxc >= 125 && rxc <= 131)
                $display("[SMP] t=%0t rxc=%0d data=%h | r_empty=%b avail=%0d rden_d=%b rwc=%0d rrc=%0d rptr=%0d",
                         $time, rxc, r_data_h, dut.r_empty, dut.u_bridge.occ6, dut.u_bridge.rden_d,
                         dut.u_bridge.rwc, dut.u_bridge.rrc, dut.u_bridge.rptr);
        end
    end

    //================================================================== 事件计数（对齐板上调试寄存器）
    integer racc_events = 0;
    always @(posedge clock) if (dut.rd_accept) racc_events <= racc_events + 1;

    //================================================================== 主序列
    integer errors = 0;
    integer k, t0racc;
    initial begin
        for (k = 0; k < 1024; k = k + 1)
            txq[k] = {8'h53 + k[7:0], 8'h52 + k[7:0], 8'h51 + k[7:0], 8'h50 + k[7:0]};

        wait (dut.rst_n === 1'b1);
        // init 监视：每 20us 报一次状态，锁定时打印 ID
        fork
            begin : mon
                forever begin
                    repeat (2500) @(negedge clock);
                    if (dut.init_done !== 1'b1)
                        $display("[MON] t=%0t state=%0d dbg=%02X idbuf=%02X %02X qpi=%b",
                                 $time, dut.u_native.u_core.state, dut.dbg_info,
                                 dut.u_native.u_core.idbuf[0], dut.u_native.u_core.idbuf[1], dut.qpi_mode);
                    else begin
                        $display("[MON] init_done=1 idbuf=%02X %02X", dut.u_native.u_core.idbuf[0], dut.u_native.u_core.idbuf[1]);
                        disable mon;
                    end
                end
            end
        join
        wait (dut.init_done === 1'b1);
        repeat (10) @(negedge clock);
        // 自测/背压状态监视
        fork
            begin : wmon
                integer n;
                for (n = 0; n < 400; n = n + 1) begin
                    repeat (1250) @(negedge clock);   // 每 10us
                    $display("[W] t=%0t tst=%0d w_full=%b full_q=%b use_bridge=%b txi=%0d core.st=%0d",
                             $time, dut.tst, w_full_i, full_q, dut.use_bridge, txi, dut.u_native.u_core.state);
                end
            end
        join_none

        //---------------- T1: 写 4KB -> close -> 排空
        $display("[T1] write 4KB");
        host_w_open = 1;
        wait (txi == 1024);
        wait (!w_full_i);
        @(negedge clock);
        host_w_open = 0;
        repeat (3000) @(negedge clock);          // 排空（覆盖 128 burst × ~350 拍）

        //---------------- T2: 读 64 字逐字校验
        $display("[T2] read 64 words");
        // core 读链时间线监视（T2 起前 3000 拍内的活动）
        fork : tl
            begin
                integer n;
                for (n = 0; n < 3000; n = n + 1) begin
                    @(posedge clock);
                    if (dut.txn_req || dut.txn_gnt || dut.txn_done || dut.u_phy.e_start
                        || dut.u_phy.st != 0 || dut.u_native.u_core.state != 10
                        || dut.rd_accept || dut.rbyte_valid)
                        $display("[TL] t=%0t core.st=%0d phy.st=%0d ctr=%0d | rbyte_val=%b rbyte=%h rcnt=%0d eng.data0=%h data1=%h rdata=%h rd_val=%b",
                                 $time, dut.u_native.u_core.state, dut.u_phy.st, dut.u_phy.u_eng.counter,
                                 dut.rbyte_valid, dut.rbyte, dut.u_native.u_core.rcnt,
                                 dut.u_phy.u_eng.data[0], dut.u_phy.u_eng.data[1], dut.rd_data, dut.rd_valid);
                end
            end
        join_none
        need_words = 64;
        host_r_open = 1;
        wait (rxc >= 64 || dut.u_bridge.rwc + dut.u_bridge.rrc > 200);
        repeat (20) @(negedge clock);
        for (k = 0; k < 64; k = k + 1)
            if (rxq[k] !== txq[k]) begin
                errors = errors + 1;
                if (errors <= 4) $display("  MISMATCH T2 word%0d got=%h exp=%h", k, rxq[k], txq[k]);
            end
        $display("[T2] rxc=%0d errors=%0d", rxc, errors);

        //---------------- T3: 压力消费 512 字
        need_words = 64 + 512;
        wait (rxc >= 576);
        for (k = 64; k < 576; k = k + 1)
            if (rxq[k] !== txq[k % 1024]) begin
                errors = errors + 1;
                if (errors <= 8) $display("  MISMATCH T3 word%0d got=%h exp=%h", k, rxq[k], txq[k%1024]);
            end
        $display("[T3] rxc=%0d errors=%0d racc=%0d", rxc, errors, racc_events);

        //---------------- T3.5: 死锁现场 dump（racc 停在 16 时）
        repeat (2500) @(negedge clock);   // 20us 无新需求窗口
        $display("[DUMP] rinflight=%b rwc=%0d rrc=%0d rden_d=%b raccepted=%b rdiscard=%b",
                 dut.u_bridge.rflight[0], dut.u_bridge.rwc, dut.u_bridge.rrc,
                 dut.u_bridge.rden_d, dut.u_bridge.raccepted, dut.u_bridge.rdiscard);
        $display("[DUMP] write_pending 分量: wissue=%b wissue_d=%b wr_busy=%b wcnt=%0d wskid_n=%0d",
                 dut.u_bridge.pushing, dut.u_bridge.wissue_d, dut.u_bridge.wr_busy,
                 dut.u_bridge.wocc[2:0], dut.u_bridge.wocc);
        $display("[DUMP] core: state=%0d wbuf_full=%b rpend=%b drain_busy=%b rd_req(core进)=%b",
                 dut.u_native.u_core.state, dut.u_native.u_core.wbuf_full,
                 dut.u_native.u_core.rpend, dut.u_native.u_core.drain_busy, dut.rd_req);
        $display("[DUMP] PHY: st=%0d l_wr=%b remaining=%0d txn_req=%b txn_gnt=%b txn_done=%b",
                 dut.u_phy.st, dut.u_phy.l_wr, dut.u_phy.remaining,
                 dut.txn_req, dut.txn_gnt, dut.txn_done);
        $display("[DUMP] wptr=%0d rptr=%0d", dut.u_bridge.wptr, dut.u_bridge.rptr);

        //---------------- T4: 死锁探测（需求再抬 64 字，等预取）
        t0racc = racc_events;
        need_words = 576 + 64;
        fork : wait_more
            begin
                wait (rxc >= 640);
                $display("[T4] got 64 more words, racc %0d -> %0d", t0racc, racc_events);
            end
            begin
                repeat (25000) @(negedge clock);   // 200us
                $display("[T4] TIMEOUT: rxc=%0d racc=%0d->%0d rinflight=%b rwc=%0d rrc=%0d rden_d=%b wbuf_full=%b core.state=%0d",
                         rxc, t0racc, racc_events, dut.u_bridge.rflight[0],
                         dut.u_bridge.rwc, dut.u_bridge.rrc, dut.u_bridge.rden_d,
                         dut.u_native.u_core.wbuf_full, dut.u_native.u_core.state);
            end
        join_any
        disable wait_more;
        host_r_open = 0;
        repeat (100) @(negedge clock);

        //---------------- 判定
        if (errors == 0 && rxc >= 640)
            $display("BOARD_IP_MODEL PASS (640 words OK, no deadlock)");
        else if (errors == 0)
            $display("BOARD_IP_MODEL DEADLOCK (data OK but stalled at rxc=%0d)", rxc);
        else
            $display("BOARD_IP_MODEL DATA_FAIL errors=%0d rxc=%0d model_errs=%0d", errors, rxc, model_errs);
        $finish;
    end

    initial begin
        #30_000_000;
        $display("GLOBAL_TIMEOUT rxc=%0d txi=%0d core.state=%0d wbuf_full=%b",
                 rxc, txi, dut.u_native.u_core.state, dut.u_native.u_core.wbuf_full);
        $finish;
    end

endmodule
