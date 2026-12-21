`timescale 1ns / 1ps
//=============================================================================================
// tb_usb_bridge_host : psram_usb_bridge + PC 侧主机模型（P0-2）
//
// 补的盲区：tb_l4_top 在 SIM_NO_USB 下把 u_w_wren/u_w_data/u_r_rden/u_w_open/u_r_open 全绑死，
//           use_bridge 永远不会被真正驱动 —— 整链路仿真里 psram_usb_bridge 从未被验证。
// 本 TB 用"PC 主机模型"（模拟 XillyUSB 文件接口：wren/full/open、rden/empty/open/FWFT）
// 驱动桥，覆盖上板时 dd 读写的真实用法：
//   T0 init 前写：桥反压（w_full）安全行为
//   T1 写 128 字(512B) -> 关写 -> 开读 -> 逐字比对（写→关→读，P1 语义）
//   T2 尾块非 32B 倍数：关闭时丢弃，已满块可读
//   T3 写关闭排空：20 字 = 2 块 + 4 字尾
//   T4 读关闭撤销 + 重开：指针归零、缓冲清空
//   T5 写后立即开读（写→关→立刻开读，读预取屏障）
//
// 判定：每项打印 PASS/FAIL；全部 PASS 输出 "USB-BRIDGE ALL PASS"。
//=============================================================================================
module tb_usb_bridge_host;

    localparam integer AW = 23;
    localparam integer DW = 32;
    localparam integer BB = 32;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #10 clk = ~clk;                 // 50MHz bus_clk 仿真

    // ---- PC -> PSRAM 写通道 ----
    reg         w_wren = 1'b0;
    reg  [31:0] w_data = 32'd0;
    wire        w_full;
    reg         w_open = 1'b0;

    // ---- PSRAM -> PC 读通道 ----
    reg         r_rden = 1'b0;
    wire [31:0] r_data;
    wire        r_empty;
    wire        r_eof;
    reg         r_open = 1'b0;

    // ---- native 写口 ----
    wire [AW-1:0] wr_addr;
    wire [31:0]   wr_data;
    wire          wr_valid;
    wire          wr_ready;
    wire          wr_busy;

    // ---- native 读口 ----
    wire [AW-1:0] rd_addr;
    wire          rd_req;
    wire          rd_accept;
    wire [31:0]   rd_data;
    wire          rd_valid;
    reg           rd_ready = 1'b1;         // 桥读缓冲恒收（与 psram_top 的 mux 一致）

    reg  [5:0]    wr_len = 6'd32;          // 顶层 mux 固定 32B
    reg  [5:0]    rd_len = 6'd32;
    wire          init_done, cal_pass;
    wire [7:0]    dbg_info;
    wire          wr_busy_native, rd_busy_native;
    wire          txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]    txn_cmd;
    wire [23:0]   txn_addr;
    wire [15:0]   txn_len;
    wire [7:0]    wbyte, rbyte;
    wire          wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire          csn, sclk;
    wire [3:0]    io;

    psram_usb_bridge #(.AW(AW), .BURST_BYTES(BB)) u_bridge (
        .bus_clk(clk), .rst_n(rst_n),
        .w_wren(w_wren), .w_data(w_data), .w_full(w_full), .w_open(w_open),
        .r_rden(r_rden), .r_data(r_data), .r_empty(r_empty), .r_eof(r_eof), .r_open(r_open),
        .wr_addr(wr_addr), .wr_data(wr_data), .wr_valid(wr_valid), .wr_ready(wr_ready),
        .wr_busy(wr_busy),
        .rd_addr(rd_addr), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(rd_ready)
    );

    psram_native_wrap #(
        .DW(DW), .AW(AW), .BURST_BYTES(BB), .CLK_FREQ_MHZ(50), .INIT_US(10)
    ) u_native (
        .clk(clk), .rst_n(rst_n),
        .wr_addr(wr_addr), .wr_len(wr_len), .wr_data(wr_data), .wr_valid(wr_valid), .wr_ready(wr_ready),
        .rd_addr(rd_addr), .rd_len(rd_len), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(rd_ready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_busy(wr_busy_native), .rd_busy(rd_busy_native),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );
    // 桥的 wr_busy 用 native 的 wr_busy（=core wbuf_full），与 psram_top 接线一致
    assign wr_busy = wr_busy_native;

    psram_phy_ef #(.DATA_BYTES(BB), .CLK_FREQ_MHZ(50), .TCEM_US(8)) u_phy (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    wire [7:0] mdl_errs;
    psram_qspi_model #(.MEM_BYTES(1<<16), .VERBOSE(0), .TPU_US(10)) mdl (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(mdl_errs)
    );

    //------------------------------------------------------------------ PC 主机模型（XillyUSB 32bit 文件接口语义）
    integer errors = 0;
    integer ebase = 0;                 // 每项用例的局部错误基线（避免级联 FAIL）
    reg [31:0] expq [0:511];

    task pc_w_open_on;  begin @(negedge clk); w_open = 1'b1; @(negedge clk); end endtask
    task pc_w_close;    begin @(negedge clk); w_open = 1'b0; @(negedge clk); @(negedge clk); end endtask
    task pc_r_open_on;  begin @(negedge clk); r_open = 1'b1; @(negedge clk); end endtask
    task pc_r_close;    begin @(negedge clk); r_open = 1'b0; @(negedge clk); @(negedge clk); end endtask

    task pc_write_word(input [31:0] d);
        begin
            @(negedge clk);
            while (w_full === 1'b1) @(negedge clk);      // full 背压：PC 侧阻塞
            w_wren = 1'b1; w_data = d;
            @(negedge clk);
            w_wren = 1'b0;
        end
    endtask

    task pc_read_word(output [31:0] d);
        begin
            @(negedge clk);
            while (r_empty === 1'b1) @(negedge clk);     // empty：PC 侧等待
            d = r_data;                                  // FWFT：队头直接可见
            r_rden = 1'b1;
            @(negedge clk);
            r_rden = 1'b0;
        end
    endtask

    task check(input [8*40-1:0] name, input integer cond, input [8*80-1:0] detail);
        begin
            if (cond) $display("BRIDGE %0s: PASS  %0s", name, detail);
            else begin
                errors = errors + 1;
                $display("BRIDGE %0s: FAIL  %0s", name, detail);
            end
        end
    endtask

    task check_word(input integer idx, input [31:0] got);
        begin
            if (got !== expq[idx]) begin
                errors = errors + 1;
                $display("BRIDGE DATA MISMATCH idx=%0d got=%08h exp=%08h", idx, got, expq[idx]);
            end
        end
    endtask

    //------------------------------------------------------------------ 主流程
    integer i, n;
    reg [31:0] d;
    reg        wfull_before_init;
    integer    t0;

    initial begin
        errors = 0;
        repeat (4) @(negedge clk);
        rst_n = 1'b1;

        //================ T0 init 前写：桥必须反压（w_full），不得丢字 ============
        pc_w_open_on;
        for (i = 0; i < 8; i = i + 1) begin
            expq[i] = 32'hB000_0000 + i;
            pc_write_word(expq[i]);
        end
        // 第 8 字触发整块发送；init 未完成时 wr_ready=0 -> w_full=1
        repeat (4) @(negedge clk);
        wfull_before_init = (w_full === 1'b1);
        t0 = 0;
        while ((init_done !== 1'b1) && (t0 < 200000)) begin @(negedge clk); t0 = t0 + 1; end
        check("T0_init_backpressure", (wfull_before_init == 1) && (init_done === 1'b1),
              "PC write blocked by w_full before init, then init completes");
        // 写通道关闭 -> 排空 -> 读回这 8 字
        pc_w_close;
        repeat (20) @(negedge clk);
        pc_r_open_on;
        for (i = 0; i < 8; i = i + 1) begin pc_read_word(d); check_word(i, d); end
        pc_r_close;
        check("T0_preinit_burst_readback", (errors == 0), "8 words written before init read back correctly");

        //================ T1 写 128 字 -> 关写 -> 开读 -> 比对 ============
        pc_w_open_on;
        for (i = 0; i < 128; i = i + 1) begin
            expq[i] = 32'hA500_0000 + i;
            pc_write_word(expq[i]);
        end
        pc_w_close;
        repeat (20) @(negedge clk);
        pc_r_open_on;
        for (i = 0; i < 128; i = i + 1) begin pc_read_word(d); check_word(i, d); end
        pc_r_close;
        check("T1_write_close_read_4KB", (errors == 0), "128 words written then read back, write->close->read");

        //================ T2 尾块非 32B 倍数：关闭时丢弃 ============
        ebase = errors;
        pc_w_open_on;
        for (i = 0; i < 10; i = i + 1) begin
            expq[i] = 32'hC300_0000 + i;
            pc_write_word(expq[i]);
        end
        pc_w_close;                            // 后 2 字未成块 -> 丢弃
        repeat (20) @(negedge clk);
        pc_r_open_on;
        for (i = 0; i < 8; i = i + 1) begin pc_read_word(d); check_word(i, d); end
        pc_read_word(d);                       // 下一块首字：尾块若被错误写入会出现 C300_0008/C300_0009
        if (d === 32'hC300_0008 || d === 32'hC300_0009) begin
            errors = errors + 1;
            $display("BRIDGE T2 tail: dropped tail word appears in next block: %08h", d);
        end
        pc_r_close;
        check("T2_tail_partial_dropped", (errors - ebase == 0), "10-word write: first 8 words stored, 2-word tail dropped");

        //================ T3 写关闭排空：20 字 = 2 块 + 4 字尾 ============
        ebase = errors;
        pc_w_open_on;
        for (i = 0; i < 20; i = i + 1) begin
            expq[i] = 32'hD700_0000 + i;
            pc_write_word(expq[i]);
        end
        pc_w_close;
        repeat (20) @(negedge clk);
        pc_r_open_on;
        for (i = 0; i < 16; i = i + 1) begin pc_read_word(d); check_word(i, d); end
        pc_r_close;
        check("T3_close_drain", (errors - ebase == 0), "20-word write drains 2 full bursts, 4-word tail dropped");

        //================ T4 读关闭撤销 + 重开：指针归零 ============
        ebase = errors;
        pc_r_open_on;
        for (i = 0; i < 4; i = i + 1) begin pc_read_word(d); check_word(i, d); end
        pc_r_close;                            // 撤销剩余预取
        repeat (10) @(negedge clk);
        pc_r_open_on;                          // 重开：从地址 0 重新预取
        for (i = 0; i < 8; i = i + 1) begin pc_read_word(d); check_word(i, d); end
        pc_r_close;
        check("T4_read_close_reopen", (errors - ebase == 0), "read close/reopen resets pointer to 0");

        //================ T5 写后立即开读（P1 屏障） ============
        ebase = errors;
        pc_w_open_on;
        for (i = 0; i < 8; i = i + 1) begin
            expq[i] = 32'hE900_0000 + i;
            pc_write_word(expq[i]);
        end
        pc_w_close;
        pc_r_open_on;                          // 关闭写后立刻开读，不得读到旧数据
        for (i = 0; i < 8; i = i + 1) begin pc_read_word(d); check_word(i, d); end
        pc_r_close;
        check("T5_write_then_immediate_read", (errors - ebase == 0), "write->close->immediate read returns just-written data");

        //================ 汇总 ============
        repeat (50) @(negedge clk);
        if (mdl_errs != 0) begin
            errors = errors + 1;
            $display("BRIDGE model protocol_errs = %0d", mdl_errs);
        end
        $display("\n==== USB-BRIDGE SUMMARY: %0d errors ====", errors);
        if (errors == 0) $display("\n==== USB-BRIDGE ALL PASS ====\n");
        else             $display("==== USB-BRIDGE FAIL ====\n");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("BRIDGE FAIL: watchdog timeout (init_done=%b w_full=%b r_empty=%b)", init_done, w_full, r_empty);
        $finish;
    end

endmodule
