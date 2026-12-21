`timescale 1ns / 1ps
//=============================================================================================
// tb_fast80_cdc : 125MHz usb_clk <-> async_fifo <-> 160MHz psram_clk 跨时钟全链路仿真
// 验证：连续写 4 KB -> 关流排空 -> 立即开读 -> 校验 4 KB -> 关流 -> 第二轮覆盖写/读
//=============================================================================================

module tb_fast80_cdc;

    reg usb_clk   = 1'b0;
    reg psram_clk = 1'b0;
    always #4.000 usb_clk   = ~usb_clk;    // 125 MHz
    always #3.125 psram_clk = ~psram_clk;  // 160 MHz

    reg usb_rst_n   = 1'b0;
    reg psram_rst_n = 1'b0;

    wire csn, sclk;
    wire [3:0] io;
    pullup (csn);
    pullup (io[0]); pullup (io[1]); pullup (io[2]); pullup (io[3]);

    wire [7:0] proto_errs;
    psram_qspi_model #(
        .MEM_BYTES(16384),
        .DEVICE(2),
        .TCEM_NS(3000),
        .TACP_NS(3),
        .TCHD_NS(20),
        .TCPH_NS(50),
        .TPU_US(2),
        .VERBOSE(0)
    ) u_mem (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(proto_errs)
    );

    reg         u_w_wren = 1'b0, u_w_open = 1'b0;
    reg  [31:0] u_w_data = 32'd0;
    reg         u_r_rden = 1'b0, u_r_open = 1'b0;
    wire [31:0] r_data;
    wire        w_full, r_empty;

    // 2FF sync
    reg [1:0] w_open_sync, r_open_sync;
    always @(posedge psram_clk or negedge psram_rst_n) begin
        if (!psram_rst_n) begin w_open_sync <= 2'b00; r_open_sync <= 2'b00; end
        else begin
            w_open_sync <= {w_open_sync[0], u_w_open};
            r_open_sync <= {r_open_sync[0], u_r_open};
        end
    end
    wire w_open_psram = w_open_sync[1];
    wire r_open_psram = r_open_sync[1];

    wire        wr_fifo_full, wr_fifo_afull, wr_fifo_empty;
    wire [31:0] wr_fifo_dout;
    wire        bridge_w_full;
    wire        wr_fifo_rd_en = !wr_fifo_empty && !bridge_w_full;

    async_fifo #(.DW(32), .AW(5), .AFULL_MARG(4), .FWFT(1)) u_wr_fifo (
        .wr_clk(usb_clk), .wr_rst_n(usb_rst_n),
        .wr_en(u_w_wren && u_w_open), .wr_data(u_w_data),
        .wr_full(wr_fifo_full), .wr_afull(wr_fifo_afull),
        .rd_clk(psram_clk), .rd_rst_n(psram_rst_n),
        .rd_en(wr_fifo_rd_en), .rd_data(wr_fifo_dout), .rd_empty(wr_fifo_empty)
    );

    wire        rd_fifo_full, rd_fifo_afull, rd_fifo_empty;
    wire [31:0] bridge_r_data;
    wire        bridge_r_empty;
    wire        bridge_r_open = r_open_psram && wr_fifo_empty;
    wire        bridge_r_rden = !bridge_r_empty && !rd_fifo_afull && bridge_r_open;
    reg         rd_pump_d;
    always @(posedge psram_clk or negedge psram_rst_n) begin
        if (!psram_rst_n)      rd_pump_d <= 1'b0;
        else if (!bridge_r_open) rd_pump_d <= 1'b0;
        else                   rd_pump_d <= bridge_r_rden;
    end

    async_fifo #(.DW(32), .AW(5), .AFULL_MARG(4), .FWFT(0)) u_rd_fifo (
        .wr_clk(psram_clk), .wr_rst_n(psram_rst_n && r_open_psram),
        .wr_en(rd_pump_d && r_open_psram), .wr_data(bridge_r_data),
        .wr_full(rd_fifo_full), .wr_afull(rd_fifo_afull),
        .rd_clk(usb_clk), .rd_rst_n(usb_rst_n && u_r_open),
        .rd_en(u_r_rden && u_r_open), .rd_data(r_data), .rd_empty(rd_fifo_empty)
    );

    assign w_full  = wr_fifo_afull;
    assign r_empty = rd_fifo_empty;

    wire [22:0] bw_wr_addr, bw_rd_addr;
    wire [31:0] bw_wr_data, rd_data;
    wire        bw_wr_valid, bw_rd_req, wr_ready, wr_busy, rd_accept, rd_valid;
    wire        init_done;
    wire [7:0]  dbg_info;
    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;

    wire bridge_w_open = w_open_psram || !wr_fifo_empty;

    psram_usb_bridge #(.AW(23), .BURST_BYTES(64)) u_bridge (
        .bus_clk(psram_clk), .rst_n(psram_rst_n),
        .w_wren(wr_fifo_rd_en), .w_data(wr_fifo_dout),
        .w_full(bridge_w_full), .w_open(bridge_w_open),
        .r_rden(bridge_r_rden), .r_data(bridge_r_data),
        .r_empty(bridge_r_empty), .r_eof(), .r_open(bridge_r_open),
        .wr_addr(bw_wr_addr), .wr_data(bw_wr_data), .wr_valid(bw_wr_valid),
        .wr_ready(wr_ready), .wr_busy(wr_busy),
        .rd_addr(bw_rd_addr), .rd_req(bw_rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(1'b1)
    );

    psram_native_wrap #(.DW(32), .AW(23), .BURST_BYTES(64), .CLK_FREQ_MHZ(160), .INIT_US(3)) u_nat (
        .clk(psram_clk), .rst_n(psram_rst_n),
        .wr_addr(bw_wr_addr), .wr_len(7'd64), .wr_data(bw_wr_data),
        .wr_valid(bw_wr_valid), .wr_ready(wr_ready),
        .rd_addr(bw_rd_addr), .rd_len(7'd64), .rd_req(bw_rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(1'b1),
        .init_done(init_done), .cal_pass(), .dbg_info(dbg_info),
        .wr_busy(wr_busy), .rd_busy(),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );

    psram_phy_stream #(.CLK_FREQ_MHZ(160), .TCEM_US(3), .TCPH_NS(50), .TCHD_NS(20), .PAGE_BYTES(1024)) u_phy (
        .clk(psram_clk), .rst_n(psram_rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    integer i, r, errs = 0;
    reg [31:0] exp_w;

    function [31:0] pat(input integer rnd, input integer idx);
        pat = {8'h50 + rnd[7:0], idx[7:0], (idx[15:8] ^ 8'hA5), ~(idx[7:0])};
    endfunction

    initial begin
        #80;
        usb_rst_n   = 1'b1;
        psram_rst_n = 1'b1;
        wait (init_done);
        $display("[PASS] fast80 CDC init_done=1, dbg_info=0x%02h", dbg_info);

        for (r = 0; r < 2; r = r + 1) begin
            // Write 2 KB (512 words) in usb_clk domain
            @(posedge usb_clk);
            u_w_open <= 1'b1;
            for (i = 0; i < 512; i = i + 1) begin
                @(posedge usb_clk);
                while (w_full) begin
                    u_w_wren <= 1'b0;
                    @(posedge usb_clk);
                end
                u_w_wren <= 1'b1;
                u_w_data <= pat(r, i);
            end
            @(posedge usb_clk);
            u_w_wren <= 1'b0;
            u_w_open <= 1'b0;

            // Immediately open read (tests cross-domain write drain + barrier!)
            repeat (4) @(posedge usb_clk);
            u_r_open <= 1'b1;
            for (i = 0; i < 512; i = i + 1) begin
                @(posedge usb_clk);
                while (r_empty) begin
                    u_r_rden <= 1'b0;
                    @(posedge usb_clk);
                end
                u_r_rden <= 1'b1;
                @(posedge usb_clk);
                u_r_rden <= 1'b0;
                // Wait 1 delta after posedge for Standard registered rd_data
                #1;
                exp_w = pat(r, i);
                if (r_data !== exp_w) begin
                    if (errs < 10)
                        $display("[FAIL] Round %0d word %0d: got 0x%08h exp 0x%08h", r, i, r_data, exp_w);
                    errs = errs + 1;
                end
            end
            @(posedge usb_clk);
            u_r_open <= 1'b0;
            repeat (20) @(posedge usb_clk);
            $display("[INFO] Round %0d (125MHz<->160MHz 2KB) done, errs=%0d, proto_errs=%0d", r, errs, proto_errs);
        end

        if (errs == 0 && proto_errs == 0 && dbg_info == 8'h00)
            $display("FAST80_CDC_PASSED (0 errors, 0 protocol_errs)");
        else
            $display("FAST80_CDC_FAILED (errs=%0d, proto=%0d, dbg=0x%02h)", errs, proto_errs, dbg_info);
        $finish;
    end

endmodule
