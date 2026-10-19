`timescale 1ns / 1ps
//=============================================================================================
// tb_l4_top : 上板顶层全链路仿真（iverilog，SIM_BEHAVIORAL 分支）
//   DUT: psram_top（自测序列）+ psram_qspi_model（引脚上）
//   检查：init_done 后自测序列走完 T_DONE（LED0 心跳条件），全程 0 数据错、0 协议错
//   注：引擎时钟 = sys_clk 50MHz（行为分支），tPU/POR 参数调小以缩短仿真
//=============================================================================================

module tb_l4_top;

    reg sys_clk = 1'b0;
    always #10 sys_clk = ~sys_clk;      // 50MHz

    wire        psram_csn, psram_sclk;
    wire [3:0]  psram_io;
    wire [1:0]  led;

    psram_top #(
        .INIT_US    (1),                 // tPU=1us（缩短仿真）
        .POR_CYCLES (20'd16)
    ) dut (
        .sys_clk   (sys_clk),
        .psram_csn (psram_csn),
        .psram_sclk(psram_sclk),
        .psram_io  (psram_io),
        .led       (led)
    );

    wire [7:0] mdl_errs;
    // tPU 与 TB 的仿真捷径一致（psram_top INIT_US=1，按 125MHz 参数 => 实际约 2.5us）；
    // 若要验证 datasheet tPU，用 tb_psram_model_selftest 的 TPU 用例。
    psram_qspi_model #(.MEM_BYTES(1<<16), .TACP_NS(6), .VERBOSE(0), .TPU_US(1)) mdl (
        .csn(psram_csn), .clk(psram_sclk), .io(psram_io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(mdl_errs)
    );

    //------------------------------------------------------------------ 看门狗 + 结果判定
    // tCSP 检查（TB 级，不依赖模型）：CE# 下降沿到本帧第一个 SCK 上升沿 >= 2.5ns。
    // 旧版 L4 无此检查，删掉 engine sck_lead 后 L4 仍 PASS（tCSP=0 不可见）。
    realtime csp_t_fall;
    reg      csp_first;
    integer  csp_errs = 0;
    always @(negedge psram_csn) begin
        csp_t_fall = $realtime;
        csp_first  = 1'b1;
        #0.001;
        if (psram_csn === 1'b0 && psram_sclk === 1'b1 && csp_first) begin
            csp_first = 1'b0;
            csp_errs  = csp_errs + 1;
            $display("[%0t] TB ERROR: tCSP ~0 ns (<2.5ns, same-tick SCK rise)", $realtime);
        end
    end
    always @(posedge psram_sclk) if (!psram_csn && csp_first) begin
        csp_first = 1'b0;
        if (($realtime - csp_t_fall) < 2.5) begin
            csp_errs = csp_errs + 1;
            $display("[%0t] TB ERROR: tCSP=%.1f ns < 2.5ns", $realtime, $realtime - csp_t_fall);
        end
    end

    always @(posedge sys_clk)
        if (dut.u_phy.e_start)
            $display("E %0t cmd=%02h addr=%06h size=%0d di_b0=%02h",
                     $time, dut.u_phy.e_cmd, dut.u_phy.e_addr, dut.u_phy.e_size, dut.u_phy.e_data_i[7:0]);

    initial begin
        #20_000_000;                     // 20ms 上限
        $display("FAIL: watchdog timeout (led=%b)", led);
        $finish;
    end

    // 轮询自测状态（层次引用）
    reg done_seen = 0, fail_seen = 0;
    reg [2:0] beat_p = 7;
    integer t0 = 0;
    always @(posedge sys_clk) begin
        if (dut.init_done && t0 == 0) begin
            t0 = $time;
            $display("[%0t] init_done", $time);
        end
        if (dut.tst == 3'd6 && !done_seen) begin
            done_seen = 1;
            $display("[%0t] SELFTEST DONE (led0 heartbeat arm)", $time);
        end
        if (dut.tst == 3'd5 && dut.rd_valid && beat_p != dut.beat_i) begin
            $display("Q %0t beat=%0d rd_data=%08h mem0=%02h mem1=%02h mem2=%02h mem3=%02h mem4=%02h",
                     $time, dut.beat_i, dut.rd_data,
                     mdl.mem[0], mdl.mem[1], mdl.mem[2], mdl.mem[3], mdl.mem[4]);
            beat_p = dut.beat_i;
        end

        if (dut.tst == 3'd7 && !fail_seen) begin
            fail_seen = 1;
            $display("[%0t] SELFTEST FAIL burst=%0d beat=%0d rd_data=%08h exp=%08h rd_addr=%06h",
                     $time, dut.burst_i, dut.beat_i, dut.rd_data,
                     dut.exp_word(dut.seed_i, dut.beat_i), dut.rd_addr);
        end
    end

    reg [2:0] pt = 7;
    always @(posedge sys_clk)
        if (dut.tst != pt) begin
            $display("T %0t tst=%0d init=%b rstn=%b full=%b rpend=%b wrready=%b",
                     $time, dut.tst, dut.init_done, dut.rst_n, dut.u_native.u_core.wbuf_full, dut.u_native.u_core.rpend, dut.wr_ready);
            pt = dut.tst;
        end

    initial begin
        wait (done_seen || fail_seen);
        #1000;
        if (done_seen && !fail_seen && mdl_errs == 0 && csp_errs == 0)
            $display("\n==== L4-TOP ALL PASS (protocol_errs=%0d, tCSP violations=%0d) ====\n", mdl_errs, csp_errs);
        else
            $display("\n==== L4-TOP FAIL: done=%b fail=%b model_errs=%0d csp_errs=%0d ====\n",
                     done_seen, fail_seen, mdl_errs, csp_errs);
        $finish;
    end

endmodule
