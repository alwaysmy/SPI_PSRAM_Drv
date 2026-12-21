`timescale 1ns / 1ps
//=============================================================================================
// tb_psram_usb3ip_bridge : dide_usb3_ip (usb3_app_ep_out/in) <-> psram_usb_bridge <-> PSRAM 仿真
//
// 验证目标：
//   T1: 4 KiB 连续大块写（4 x 1024B USB3 OUT 包，全速打满 w_full 反压）-> 关写排空 -> 立刻开读
//       -> 经真实 usb3_app_ep_in（含 Standard 1 拍读延迟与 IDLE_LIMIT=16 短包提交）收满 4 KiB 逐字比对
//   T2: 读通道关闭（0xB2 bit0=0）-> 重开（bit0=1），验证读指针归零且无旧预取残留
//   T3: 第二轮新数据写（512B）-> 关写 -> 开读，验证写指针归零覆盖写无丢字
//   T4: 8-bit 调试寄存器通道（EP3 OUT -> registered d8_rdata -> EP2 IN）验证 1 拍 Standard 时序
//=============================================================================================
module tb_psram_usb3ip_bridge #(
    parameter integer EP1_IN_IDLE_LIMIT = 1024
);

    localparam integer AW = 23;
    localparam integer DW = 32;
    localparam integer BB = 32;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #4 clk = ~clk; // 125 MHz usb_clk

    // ---- 模拟 EP0 Vendor 0xB2 stream_active[3:0] ----
    reg [3:0] stream_active = 4'b0000;

    // ---- EP1 OUT (32-bit, Host -> FPGA) ----
    reg         ep1out_has_data = 1'b0;
    reg  [15:0] ep1out_len      = 16'd0;
    wire [13:0] ep1out_rd_addr;
    reg  [31:0] ep1out_rd_data  = 32'd0;
    wire        ep1out_clr;
    wire        u_w_wren;
    wire [31:0] u_w_data;
    wire        w_full;
    wire        ep1out_resid;

    reg [31:0] out_pkt_mem [0:255];
    always @(posedge clk) ep1out_rd_data <= out_pkt_mem[ep1out_rd_addr[7:0]];

    usb3_app_ep_out #(.BYTE_MODE(0), .MAX_BYTES(2048)) u_ep1out (
        .clk(clk), .rst_n(rst_n), .enable(stream_active[1]),
        .has_data(ep1out_has_data), .len(ep1out_len),
        .rd_addr(ep1out_rd_addr), .rd_data(ep1out_rd_data), .clr(ep1out_clr),
        .wr_en(u_w_wren), .wr_data(u_w_data), .full(w_full),
        .residual(ep1out_resid)
    );

    // ---- EP1 IN (32-bit, FPGA -> Host) ----
    wire        u_r_rden;
    wire [31:0] r_data;
    wire        r_empty;
    wire        ep1in_wr;
    wire [3:0]  ep1in_mask;
    wire [13:0] ep1in_addr;
    wire [31:0] ep1in_data;
    wire        ep1in_commit;
    wire [15:0] ep1in_len;
    reg         ep1in_ready = 1'b1;
    wire        ep1in_idle_flush;

    usb3_app_ep_in #(.BYTE_MODE(0), .MAX_BYTES(1024), .IDLE_LIMIT(EP1_IN_IDLE_LIMIT)) u_ep1in (
        .clk(clk), .rst_n(rst_n), .enable(stream_active[0]),
        .rd_en(u_r_rden), .rd_data(r_data), .rd_empty(r_empty),
        .wr(ep1in_wr), .wr_mask(ep1in_mask), .wr_addr(ep1in_addr), .wr_data(ep1in_data),
        .commit(ep1in_commit), .commit_len(ep1in_len),
        .mem_ready(ep1in_ready), .mem_done(1'b0), .mem_empty(1'b1),
        .idle_flush(ep1in_idle_flush)
    );

    // IN 包接收缓存（模拟 USB3 IN bank -> 主机字节流队列）
    reg [31:0] in_bank_mem [0:255];
    reg [31:0] rx_stream_q [0:4095];
    integer    rx_wptr = 0;
    integer    rx_rptr = 0;
    integer    rx_pkt_cnt = 0;
    integer    rx_short_cnt = 0;

    always @(posedge clk) begin
        if (!rst_n) begin
            ep1in_ready <= 1'b1;
        end else begin
            if (ep1in_wr)
                in_bank_mem[ep1in_addr[7:0]] <= ep1in_data;
            if (ep1in_commit) begin : blk_commit
                integer k, nwords;
                nwords = ep1in_len / 4;
                for (k = 0; k < nwords; k = k + 1) begin
                    rx_stream_q[rx_wptr] = in_bank_mem[k];
                    rx_wptr = rx_wptr + 1;
                end
                rx_pkt_cnt = rx_pkt_cnt + 1;
                if (ep1in_len < 16'd1024) rx_short_cnt = rx_short_cnt + 1;
                ep1in_ready <= 1'b0; // 模拟 1 拍 bank 切换
            end else begin
                ep1in_ready <= 1'b1;
            end
        end
    end

    // ---- EP3 OUT / EP2 IN (8-bit 调试寄存器通道) ----
    reg         ep3out_has_data = 1'b0;
    reg  [15:0] ep3out_len      = 16'd0;
    wire [13:0] ep3out_rd_addr;
    reg  [31:0] ep3out_rd_data  = 32'd0;
    wire        ep3out_clr;
    wire        d8_wren;
    wire [31:0] d8_wdata32;
    wire [7:0]  d8_wdata = d8_wdata32[7:0];
    wire        d8_full, d8_empty, d8_rden;
    reg  [7:0]  d8_addr, d8_rdata;
    reg         d8_pend;

    reg [31:0] dbg_out_word = 32'd0;
    always @(posedge clk) ep3out_rd_data <= dbg_out_word;

    usb3_app_ep_out #(.BYTE_MODE(1), .MAX_BYTES(1024)) u_ep3out (
        .clk(clk), .rst_n(rst_n), .enable(stream_active[3]),
        .has_data(ep3out_has_data), .len(ep3out_len),
        .rd_addr(ep3out_rd_addr), .rd_data(ep3out_rd_data), .clr(ep3out_clr),
        .wr_en(d8_wren), .wr_data(d8_wdata32), .full(d8_full), .residual()
    );

    wire        ep2in_wr, ep2in_commit;
    wire [3:0]  ep2in_mask;
    wire [13:0] ep2in_addr;
    wire [31:0] ep2in_data;
    wire [15:0] ep2in_len;
    reg  [7:0]  dbg_in_val = 8'h00;
    reg         dbg_in_got = 1'b0;

    usb3_app_ep_in #(.BYTE_MODE(1), .MAX_BYTES(1024), .IDLE_LIMIT(16)) u_ep2in (
        .clk(clk), .rst_n(rst_n), .enable(stream_active[2]),
        .rd_en(d8_rden), .rd_data({24'd0, d8_rdata}), .rd_empty(d8_empty),
        .wr(ep2in_wr), .wr_mask(ep2in_mask), .wr_addr(ep2in_addr), .wr_data(ep2in_data),
        .commit(ep2in_commit), .commit_len(ep2in_len),
        .mem_ready(1'b1), .mem_done(1'b0), .mem_empty(1'b1), .idle_flush()
    );

    assign d8_full  = d8_pend;
    assign d8_empty = !d8_pend;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            d8_pend <= 1'b0; d8_addr <= 8'd0; d8_rdata <= 8'd0;
            dbg_in_got <= 1'b0; dbg_in_val <= 8'd0;
        end else begin
            if (d8_wren && !d8_pend) begin
                d8_addr <= d8_wdata;
                d8_pend <= 1'b1;
            end else if (d8_rden && d8_pend) begin
                d8_rdata <= (d8_addr == 8'h00) ? 8'hA6 :
                            (d8_addr == 8'h10) ? u_bridge.wptr[7:0] :
                            (d8_addr == 8'h20) ? u_bridge.rptr[7:0] : 8'hEE;
                d8_pend  <= 1'b0;
            end
            if (ep2in_wr)     dbg_in_val <= ep2in_data[7:0];
            if (ep2in_commit) dbg_in_got <= 1'b1;
        end
    end

    // ---- PSRAM 桥 + Native + PHY + QSPI 模型 ----
    wire [AW-1:0] wr_addr, rd_addr;
    wire [31:0]   wr_data, rd_data;
    wire          wr_valid, wr_ready, wr_busy;
    wire          rd_req, rd_accept, rd_valid;
    wire          init_done, cal_pass;
    wire [7:0]    dbg_info;
    wire          txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]    txn_cmd;
    wire [23:0]   txn_addr;
    wire [15:0]   txn_len;
    wire [7:0]    wbyte, rbyte;
    wire          wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire          csn, sclk;
    wire [3:0]    io;
    wire [7:0]    mdl_errs;

    psram_usb_bridge #(.AW(AW)) u_bridge (
        .bus_clk(clk), .rst_n(rst_n),
        .w_wren(u_w_wren), .w_data(u_w_data), .w_full(w_full), .w_open(stream_active[1]),
        .r_rden(u_r_rden), .r_data(r_data), .r_empty(r_empty), .r_eof(), .r_open(stream_active[0]),
        .wr_addr(wr_addr), .wr_data(wr_data), .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_busy(wr_busy),
        .rd_addr(rd_addr), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(1'b1)
    );

    psram_native_wrap #(
        .DW(DW), .AW(AW), .BURST_BYTES(BB), .CLK_FREQ_MHZ(125), .INIT_US(5)
    ) u_native (
        .clk(clk), .rst_n(rst_n),
        .wr_addr(wr_addr), .wr_len(6'd32), .wr_data(wr_data), .wr_valid(wr_valid), .wr_ready(wr_ready),
        .rd_addr(rd_addr), .rd_len(6'd32), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(1'b1),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_busy(wr_busy), .rd_busy(),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );

    psram_phy_ef #(.DATA_BYTES(BB), .CLK_FREQ_MHZ(125), .TCEM_US(8), .FORCE_SLOW(1)) u_phy (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    psram_qspi_model #(.MEM_BYTES(1<<16), .VERBOSE(0), .TPU_US(5)) mdl (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(mdl_errs)
    );

    // ---- 辅助任务 ----
    integer errors = 0;

    function [31:0] pattern_word(input integer seed, input integer idx);
        reg [31:0] x;
        begin
            x = (seed * 32'h0101_0101) ^ (idx * 32'h9E37_79B9) ^ 32'hA55A_3C1F;
            pattern_word = x;
        end
    endfunction

    task send_out_packet(input integer seed, input integer base_word, input integer nwords);
        integer i;
        begin
            for (i = 0; i < nwords; i = i + 1)
                out_pkt_mem[i] = pattern_word(seed, base_word + i);
            @(negedge clk);
            ep1out_len      = nwords * 4;
            ep1out_has_data = 1'b1;
            wait (ep1out_clr === 1'b1);
            @(negedge clk);
            ep1out_has_data = 1'b0;
            @(posedge clk);
        end
    endtask

    task wait_rx_words(input integer target_count, input integer max_cycles);
        integer c;
        begin
            c = 0;
            while ((rx_wptr - rx_rptr) < target_count && c < max_cycles) begin
                @(posedge clk);
                c = c + 1;
            end
            if ((rx_wptr - rx_rptr) < target_count) begin
                $display("[FAIL] wait_rx_words timeout: got %0d / %0d", (rx_wptr - rx_rptr), target_count);
                errors = errors + 1;
            end
        end
    endtask

    task check_rx_words(input integer seed, input integer base_word, input integer nwords, input [127:0] tag);
        integer i, local_err;
        reg [31:0] got, exp;
        begin
            local_err = 0;
            for (i = 0; i < nwords; i = i + 1) begin
                got = rx_stream_q[rx_rptr];
                exp = pattern_word(seed, base_word + i);
                rx_rptr = rx_rptr + 1;
                if (got !== exp) begin
                    if (local_err < 5)
                        $display("[FAIL] %0s word[%0d]: got=0x%08h exp=0x%08h", tag, i, got, exp);
                    local_err = local_err + 1;
                end
            end
            if (local_err == 0)
                $display("[PASS] %0s (%0d words verified, pkts=%0d, short_pkts=%0d)", tag, nwords, rx_pkt_cnt, rx_short_cnt);
            else
                errors = errors + local_err;
        end
    endtask

    integer p;
    initial begin
        rst_n = 1'b0;
        repeat (10) @(posedge clk);
        rst_n = 1'b1;

        wait (init_done === 1'b1);
        $display("[INFO] PSRAM init_done=1 cal_pass=%0d dbg_info=0x%02h", cal_pass, dbg_info);
        repeat (10) @(posedge clk);

        // ---- T1: 4 KiB 连续大块写 -> 关写排空 -> 立刻开读 ----
        stream_active = 4'b1110; // OUT32=1, IN32=0, DBG=11
        repeat (4) @(posedge clk);
        for (p = 0; p < 4; p = p + 1)
            send_out_packet(1, p * 256, 256);

        // 关写（触发排空+归零）-> 立刻开读（测 write_pending 屏障）
        @(negedge clk);
        stream_active = 4'b1101; // OUT32=0, IN32=1
        wait_rx_words(1024, 200000);
        check_rx_words(1, 0, 1024, "T1_4KB_WR_RD");

        // ---- T2: 关读 -> 重开读，验证指针归零且无旧预取残留 ----
        @(negedge clk);
        stream_active = 4'b1100; // IN32=0
        repeat (40) @(posedge clk);
        // 清空主机侧队列中关读瞬间可能 flush 出的旧短包（对应主机 WinUsb_ResetPipe / 重新开始读会话）
        rx_rptr = rx_wptr;
        @(negedge clk);
        stream_active = 4'b1101; // IN32=1
        wait_rx_words(64, 50000);
        check_rx_words(1, 0, 64, "T2_RD_REOPEN");

        // ---- T3: 第二轮 512B 覆盖写 -> 关写 -> 开读 ----
        @(negedge clk);
        stream_active = 4'b1100;
        repeat (40) @(posedge clk);
        rx_rptr = rx_wptr;
        @(negedge clk);
        stream_active = 4'b1110; // OUT32=1
        repeat (4) @(posedge clk);
        send_out_packet(2, 0, 128);
        @(negedge clk);
        stream_active = 4'b1101; // OUT32=0, IN32=1
        wait_rx_words(128, 80000);
        check_rx_words(2, 0, 128, "T3_512B_OVERWR");

        // ---- T4: 8-bit 调试寄存器通道（EP3 OUT -> EP2 IN）----
        @(negedge clk);
        dbg_in_got      = 1'b0;
        dbg_out_word    = 32'h0000_0000; // addr 0x00 -> magic 0xA6
        ep3out_len      = 16'd1;
        ep3out_has_data = 1'b1;
        wait (ep3out_clr === 1'b1);
        @(negedge clk);
        ep3out_has_data = 1'b0;
        repeat (60) @(posedge clk);
        if (dbg_in_got && dbg_in_val == 8'hA6)
            $display("[PASS] T4_DBG_REG (addr=0x00 -> 0x%02h)", dbg_in_val);
        else begin
            $display("[FAIL] T4_DBG_REG: got=%0d val=0x%02h exp=0xA6", dbg_in_got, dbg_in_val);
            errors = errors + 1;
        end

        if (mdl_errs != 8'd0 || ep1out_resid != 1'b0) begin
            $display("[FAIL] protocol/resid errs: mdl_errs=%0d ep1out_resid=%0d", mdl_errs, ep1out_resid);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("==== PSRAM_USB3IP_BRIDGE ALL PASS ====");
        else
            $display("==== PSRAM_USB3IP_BRIDGE FAIL (errors=%0d) ====", errors);
        $finish;
    end

endmodule
