`timescale 1ns / 1ps
//=============================================================================================
// tb_psram_model_selftest : PSRAM 器件模型（psram_qspi_model）的 datasheet 一致性自检套件
//
// 目的：模型是"仿真里的芯片"，必须能独立暴露 datasheet 违规，而不是迁就 DUT。
//       本 TB **不经过任何 RTL**，直接驱动模型引脚，逐项验证模型对合法/非法帧的响应：
//         · 合法帧必须给出正确 ID/数据且 0 错误
//         · 非法帧（tPU 内命令 / tCSP 不足 / tCHD 不足 / tCPH 不足 / tCEM 超限 /
//           9F 漏地址 / 9F 中途终止 / QPI 下用 N/A 命令 / APS 专属限制）
//           必须被模型检出（protocol_errs 增加或 ID 读错）
//       三个实例：LY68/ESP 常规档、tPU 检查档、APS1604M 档。
//
// 判定：全部 PASS 输出 "MODEL-SELFTEST ALL PASS"；否则逐项 FAIL。
//=============================================================================================
module tb_psram_model_selftest;

    reg        csn  = 1'b1;
    reg        sclk = 1'b0;
    reg  [3:0] tb_out = 4'd0;
    reg        tb_oe  = 1'b0;
    wire [3:0] io;
    assign io = tb_oe ? tb_out : 4'bzzzz;
    // 板级等效弱上拉（真实板 xdc PULLUP TRUE）：无驱动时 io[3:1] 为高，读回 FF
    pullup p1(io[1]);
    pullup p2(io[2]);
    pullup p3(io[3]);

    wire [7:0] errs_a, errs_b, errs_c;
    wire [7:0] cmd_a, cmd_b, cmd_c;
    wire       cmdv_a, cmdv_b, cmdv_c;

    // A：LY68/ESP 常规档（tPU 不检查，便于任意时刻测试帧）
    psram_qspi_model #(.MEM_BYTES(1<<12), .VERBOSE(0), .TPU_US(0)) mdl_a (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(cmd_a), .dbg_cmd_valid(cmdv_a), .protocol_errs(errs_a));
    // B：tPU 检查档（150us 上电初始化，tPU 内命令必须不响应）
    psram_qspi_model #(.MEM_BYTES(1<<12), .VERBOSE(0), .TPU_US(150)) mdl_b (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(cmd_b), .dbg_cmd_valid(cmdv_b), .protocol_errs(errs_b));
    // C：APS1604M 档（9F<=33MHz、9F 仅紧随 99 一次、tCEM 3us）
    psram_qspi_model #(.MEM_BYTES(1<<12), .VERBOSE(0), .TPU_US(0), .DEVICE(2)) mdl_c (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(cmd_c), .dbg_cmd_valid(cmdv_c), .protocol_errs(errs_c));

    integer errors = 0;
    integer ea0, eb0, ec0;
    integer i, j;
    reg [7:0] rxb [0:7];
    reg [7:0] b;
    reg       rb;
    reg [3:0] nib;
    reg [15:0] fid16;
    reg [7:0] wbuf [0:3];

    //------------------------------------------------------------------ 引脚驱动（SDR mode0，单 clk 周期 20ns）
    task spi_bit(input b);
        begin tb_oe = 1'b1; tb_out = {3'b000, b}; #10 sclk = 1'b1; #10 sclk = 1'b0; end
    endtask
    task spi_read_bit(output rb);
        begin tb_oe = 1'b0; #10 sclk = 1'b1; rb = io[1]; #10 sclk = 1'b0; end
    endtask
    task qpi_out(input [3:0] n);
        begin tb_oe = 1'b1; tb_out = n; #10 sclk = 1'b1; #10 sclk = 1'b0; end
    endtask
    task qpi_read(output [3:0] n);
        begin tb_oe = 1'b0; #10 sclk = 1'b1; n = io; #10 sclk = 1'b0; end
    endtask
    task cs_begin; begin tb_oe = 1'b0; #5 csn = 1'b0; #5; end endtask
    task cs_end;   begin #15 csn = 1'b1; #80; end endtask        // tCHD 15ns/tCPH 80ns
    task spi_cmd(input [7:0] c);
        integer k; begin for (k = 7; k >= 0; k = k - 1) spi_bit(c[k]); end
    endtask
    task spi_addr24(input [23:0] a);
        integer k;
        begin
            for (k = 23; k >= 0; k = k - 1) spi_bit(a[k]);
            tb_oe = 1'b0;                    // 地址结束释放总线，读相位交给从机驱动
        end
    endtask
    task qpi_cmd(input [7:0] c);
        begin qpi_out(c[7:4]); qpi_out(c[3:0]); end
    endtask
    task qpi_addr24(input [23:0] a);
        integer k;
        begin
            for (k = 5; k >= 0; k = k - 1) qpi_out(a[k*4 +: 4]);
            tb_oe = 1'b0;                    // 地址结束释放总线
        end
    endtask
    task force_spi;
        begin
            if (mdl_a.qpi) begin
                cs_begin; qpi_cmd(8'h66); cs_end; cs_begin; qpi_cmd(8'h99); cs_end;
            end else begin
                cs_begin; spi_cmd(8'h66); cs_end; cs_begin; spi_cmd(8'h99); cs_end;
            end
        end
    endtask
    task check(input [8*44-1:0] name, input integer cond, input [8*88-1:0] detail);
        begin
            if (cond) $display("SELFTEST %0s: PASS  %0s", name, detail);
            else begin
                errors = errors + 1;
                $display("SELFTEST %0s: FAIL  %0s", name, detail);
            end
        end
    endtask

    //------------------------------------------------------------------ 用例
    initial begin
        errors = 0;
        #50;

        //================ P1 tPU：上电 150us 内的命令必须被从机忽略（B 实例）
        ea0 = errs_a; eb0 = errs_b;
        cs_begin; spi_cmd(8'h66); cs_end;
        check("P1_tPU_command_ignored", (errs_b - eb0) != 0 && (errs_a - ea0) == 0,
              "TPU_US=150 instance flags tPU frame; TPU_US=0 instance does not");

        //================ P1b tPU 期间 SCK 翻转：datasheet 要求 CLK 保持低
        ea0 = errs_a; eb0 = errs_b;
        #10 sclk = 1'b1; #10 sclk = 1'b0;
        check("P1b_tPU_sck_toggle_flagged", ((errs_b - eb0) != 0) && ((errs_a - ea0) == 0),
              "SCK toggled inside tPU -> flagged by TPU_US=150 instance only");

        // 等所有实例过 tPU（B 是 150us）
        #160_000;

        //================ P2 合法 9F 完整帧：cmd(8)+addr(24)+8B ID
        ea0 = errs_a; eb0 = errs_b;
        cs_begin; spi_cmd(8'h9F); spi_addr24(24'h00_0000);
        for (i = 0; i < 8; i = i + 1) begin
            b = 8'h00;
            for (j = 0; j < 8; j = j + 1) begin spi_read_bit(rb); b = {b[6:0], rb}; end
            rxb[i] = b;
        end
        cs_end;
        check("P2a_9F_full_frame", (rxb[0] == 8'h0D) && (rxb[1] == 8'h5D),
              "MFID=0D KGD=5D with cmd+24bit addr+8B");
        check("P2b_9F_full_no_err", (errs_a - ea0) == 0 && (errs_b - eb0) == 0,
              "legal full-ID read -> 0 protocol errors");

        //================ P3 9F 只读 MFID+KGD 后 CE# 终止（本项目用法，合法）
        ea0 = errs_a;
        cs_begin; spi_cmd(8'h9F); spi_addr24(24'h00_0000);
        for (i = 0; i < 2; i = i + 1) begin
            b = 8'h00;
            for (j = 0; j < 8; j = j + 1) begin spi_read_bit(rb); b = {b[6:0], rb}; end
            rxb[i] = b;
        end
        cs_end;
        check("P3_9F_2byte_termination", (rxb[0] == 8'h0D) && (rxb[1] == 8'h5D) && ((errs_a - ea0) == 0),
              "CE# high after MFID+KGD is a legal read termination");

        //================ P4 漏 24bit 地址的 9F 帧：模型必须读不到正确 ID（复现原上板 bug）
        fid16 = 16'h0000;
        cs_begin; spi_cmd(8'h9F);
        for (i = 0; i < 16; i = i + 1) begin
            tb_oe = 1'b1; tb_out = 4'b0000;
            #10 sclk = 1'b1; fid16 = {fid16[14:0], io[1]}; #10 sclk = 1'b0;
        end
        cs_end;
        check("P4_9F_without_addr_cannot_read_id", (fid16 !== 16'h0D5D),
              "a 9F frame that skips the 24bit address phase must NOT return 0D5D");

        //================ P5 9F 中途终止（4bit）→ 模型报错
        ea0 = errs_a;
        cs_begin; spi_cmd(8'h9F); spi_addr24(24'h00_0000);
        for (i = 0; i < 4; i = i + 1) spi_read_bit(rb);
        cs_end;
        check("P5_9F_midbyte_abort_flagged", (errs_a - ea0) != 0,
              "9F terminated inside a byte -> flagged");

        //================ P6 tCSP：CE# 下降后 0.5ns 就到首个 SCK 上升沿 → 报错
        force_spi; #100;
        ea0 = errs_a;
        tb_oe = 1'b0; #1 csn = 1'b0; #0.5 sclk = 1'b1; #10 sclk = 1'b0;
        #20 csn = 1'b1; #80;
        check("P6_tCSP_violation_flagged", (errs_a - ea0) != 0, "tCSP=0.5ns < 3ns -> flagged");

        //================ P7 tCHD：最后时钟后 5ns 就拉高 CE# → 报错
        force_spi; #100;
        ea0 = errs_a;
        cs_begin; spi_cmd(8'h66); #15 sclk = 1'b1; #5 csn = 1'b1; #80;
        check("P7_tCHD_violation_flagged", (errs_a - ea0) != 0, "tCHD=5ns < 20ns -> flagged");

        //================ P8 tCPH：CE# 高只有 10ns → 报错（模型档位 50ns）
        force_spi; #100;
        ea0 = errs_a;
        cs_begin; spi_cmd(8'h66); #15 csn = 1'b1; #10 csn = 1'b0; #5; spi_cmd(8'h99); #15 csn = 1'b1; #80;
        check("P8_tCPH_violation_flagged", (errs_a - ea0) != 0, "tCPH=10ns < 50ns -> flagged");

        //================ P9 tCEM：CE# 低 8.5us（LY68 档 8us）→ 报错
        force_spi; #100;
        ea0 = errs_a;
        csn = 1'b0; #8500 csn = 1'b1; #80;
        check("P9_tCEM_violation_flagged", (errs_a - ea0) != 0, "CE# low 8.5us > 8us -> flagged");

        //================ P10 APS tCEM 3us 档：CE# 低 4us → C 实例报错、A 不报
        force_spi; #100;
        ea0 = errs_a; ec0 = errs_c;
        csn = 1'b0; #4000 csn = 1'b1; #80;
        check("P10_APS_tCEM_3us", ((errs_c - ec0) != 0) && ((errs_a - ea0) == 0),
              "DEVICE=2 flags 4us CE# low; LY68 instance accepts it");

        //================ P11 QPI 切换与 N/A 命令
        force_spi; #100;
        cs_begin; spi_cmd(8'h35); cs_end;                       // 进 QPI
        check("P11a_entered_qpi", mdl_a.qpi == 1'b1, "35 enters QPI");
        ea0 = errs_a;
        cs_begin; qpi_cmd(8'h03); qpi_addr24(24'h00_0010); qpi_read(nib); qpi_read(nib); cs_end;
        check("P11b_03_in_qpi_rejected", (errs_a - ea0) != 0, "0x03 is N/A in QPI -> flagged");
        ea0 = errs_a;
        cs_begin; qpi_cmd(8'h0B); qpi_addr24(24'h00_0020); qpi_read(nib); qpi_read(nib); cs_end;
        check("P11c_0B_in_qpi_rejected", (errs_a - ea0) != 0, "0x0B is N/A in QPI -> flagged");
        cs_begin; qpi_cmd(8'hF5); cs_end;                       // 退 QPI
        check("P11d_F5_exits_qpi", mdl_a.qpi == 1'b0, "F5 returns device to SPI mode");

        //================ P12 写读回环（QPI 数据通路）
        force_spi; #100;
        cs_begin; spi_cmd(8'h35); cs_end;                       // 进 QPI
        for (i = 0; i < 4; i = i + 1) wbuf[i] = 8'h5A + i;
        ea0 = errs_a;
        cs_begin; qpi_cmd(8'h38); qpi_addr24(24'h00_0100);
        for (i = 0; i < 4; i = i + 1) begin qpi_out(wbuf[i][7:4]); qpi_out(wbuf[i][3:0]); end
        cs_end;
        cs_begin; qpi_cmd(8'hEB); qpi_addr24(24'h00_0100);
        for (i = 0; i < 6; i = i + 1) begin tb_oe = 1'b0; #10 sclk = 1'b1; #10 sclk = 1'b0; end  // EB wait=6
        for (i = 0; i < 4; i = i + 1) begin
            b = 8'h00;
            qpi_read(nib); b[7:4] = nib; qpi_read(nib); b[3:0] = nib;
            rxb[i] = b;
        end
        cs_end;
        check("P12_qpi_write_read_loopback",
              (rxb[0] == 8'h5A) && (rxb[1] == 8'h5B) && (rxb[2] == 8'h5C) && (rxb[3] == 8'h5D) && ((errs_a - ea0) == 0),
              "QPI 38 write then EB read returns same 4 bytes, 0 errors");
        force_spi; #100;

        //================ P13 APS 专属：9F 必须紧跟 99 / 只能一次 / sclk<=33MHz
        ec0 = errs_c;
        // (a) 没有 99 的 9F -> 报错
        cs_begin; spi_cmd(8'h9F); spi_addr24(24'h0); spi_read_bit(rb); spi_read_bit(rb); cs_end;
        check("P13a_APS_9F_without_reset_flagged", (errs_c - ec0) != 0,
              "APS: 9F without immediately preceding 99 -> flagged");
        // (b) 正常 99 -> 9F @25MHz（周期 40ns）→ 不报错
        ec0 = errs_c;
        cs_begin; spi_cmd(8'h66); cs_end;
        cs_begin; spi_cmd(8'h99); cs_end; #60;
        b = 8'h9F;
        cs_begin; #10 sclk = 1'b0;                      // 用慢时钟发 9F：bit 周期 40ns
        for (i = 7; i >= 0; i = i - 1) begin
            tb_oe = 1'b1; tb_out = {3'b000, b[i]}; #20 sclk = 1'b1; #20 sclk = 1'b0;
        end
        for (i = 0; i < 24; i = i + 1) begin tb_oe = 1'b1; tb_out = 4'b0000; #20 sclk = 1'b1; #20 sclk = 1'b0; end
        for (i = 0; i < 2; i = i + 1) begin
            for (j = 0; j < 8; j = j + 1) begin tb_oe = 1'b0; #20 sclk = 1'b1; #20 sclk = 1'b0; end
        end
        #15 csn = 1'b1; #80;
        check("P13b_APS_9F_25MHz_ok", (errs_c - ec0) == 0,
              "APS: 9F after 99 at 25MHz -> no error");
        // (c) 第二个 9F（未再复位）→ 报错
        ec0 = errs_c;
        cs_begin; spi_cmd(8'h9F); spi_addr24(24'h0); spi_read_bit(rb); spi_read_bit(rb); cs_end;
        check("P13c_APS_second_9F_flagged", (errs_c - ec0) != 0,
              "APS: second 9F without new reset -> flagged");
        // (d) 9F @50MHz（周期 20ns）在 99 之后 → 报频率超限
        ec0 = errs_c;
        cs_begin; spi_cmd(8'h66); cs_end;
        cs_begin; spi_cmd(8'h99); cs_end; #60;
        b = 8'h9F;
        cs_begin;
        for (i = 7; i >= 0; i = i - 1) begin
            tb_oe = 1'b1; tb_out = {3'b000, b[i]}; #10 sclk = 1'b1; #10 sclk = 1'b0;
        end
        for (i = 0; i < 24; i = i + 1) begin tb_oe = 1'b1; tb_out = 4'b0000; #10 sclk = 1'b1; #10 sclk = 1'b0; end
        #15 csn = 1'b1; #80;
        check("P13d_APS_9F_50MHz_flagged", (errs_c - ec0) != 0,
              "APS: 9F at 50MHz (>33MHz limit) -> flagged");

        //================ P14 总线冲突：读数据相位主机也在驱动 SO（PHY 方向/三态错误）
        force_spi; #100;
        ea0 = errs_a;
        cs_begin; spi_cmd(8'h9F); spi_addr24(24'h00_0000);
        tb_oe = 1'b1; tb_out = 4'b0010;          // 主机驱动 io1=1（SO），模型同时输出 MFID bit7=0
        #10 sclk = 1'b1; #2;                     // 等 tACLK 后冲突成立（io=x）
        #8 sclk = 1'b0; tb_oe = 1'b0;
        #20 csn = 1'b1; #80;
        check("P14_bus_conflict_flagged", (errs_a - ea0) != 0,
              "host driving SO while slave outputs -> x bus conflict flagged");

        //================ P15 tCEM 超限后置数据可疑标志（内部刷新被阻塞 -> 数据可能丢失）
        force_spi; #100;
        csn = 1'b0; #8500 csn = 1'b1; #80;
        check("P15_tcem_marks_mem_suspect", mdl_a.mem_suspect === 1'b1,
              "tCEM violation sets mem_suspect (data integrity may be lost)");

        force_spi; #100;
        $display("\n==== MODEL-SELFTEST SUMMARY: %0d failing checks ====", errors);
        if (errors != 0) $display("==== MODEL-SELFTEST RESULT: FAIL ====");
        else             $display("\n==== MODEL-SELFTEST ALL PASS ====\n");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("SELFTEST FAIL: watchdog timeout");
        $finish;
    end

endmodule
