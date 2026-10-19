`timescale 1ns / 1ps
//=============================================================================================
// tb_init_pin_timing : independent board-clock pin-level check of the frozen init sequence.
//   Engine clock = 125MHz (psram_top bus_clk). Measures per CS# frame:
//     SCK count, tCSP (CE# fall -> 1st SCK rise), tCHD (last SCK rise -> CE# rise),
//     tCPH (CE# rise -> next CE# fall), tCEM (CE# low duration)
//   Decodes the SPI-visible command byte(s) from io[0] and, for a 9F frame, the 16 ID bits
//   from io[1]; compares against LY68L6400 Fig.12 expectations.
//   Pull-ups on io[3:1] emulate the board (syn/xdc/psram_top.xdc PULLUP TRUE).
// Audit evidence for task-3, git 8dfcc58 snapshot; project files untouched.
//=============================================================================================

module tb_init_pin_timing;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #4 clk = ~clk;                 // 125 MHz
    localparam integer CLK_MHZ = 125;

    wire          txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]    txn_cmd;
    wire [23:0]   txn_addr;
    wire [15:0]   txn_len;
    wire [7:0]    wbyte, rbyte;
    wire          wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire          init_done, cal_pass;
    wire [7:0]    dbg_info;
    wire          csn, sclk;
    wire [3:0]    io;
    wire [7:0]    mdl_errs;

    pullup p1 (io[1]);
    pullup p2 (io[2]);
    pullup p3 (io[3]);

    psram_ctrl_core #(
        .DW(32), .AW(23), .BURST_BYTES(32), .CLK_FREQ_MHZ(CLK_MHZ),
        .INIT_US(150), .INIT_RETRY(3)
    ) u_core (
        .clk(clk), .rst_n(rst_n),
        .wr_addr(23'd0), .wr_len(6'd0), .wr_data(32'd0), .wr_valid(1'b0), .wr_ready(),
        .rd_addr(23'd0), .rd_len(6'd0), .rd_req(1'b0), .rd_accept(),
        .rd_data(), .rd_valid(), .rd_ready(1'b0),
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

    psram_phy_ef #(.DATA_BYTES(32), .CLK_FREQ_MHZ(CLK_MHZ), .TCEM_US(8)) u_phy (
        .clk(clk), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr),
        .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    psram_qspi_model #(.MEM_BYTES(1<<8), .VERBOSE(0)) mdl (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(mdl_errs)
    );

    //------------------------------------------------------------------ pin monitors
    realtime t_rst = 0, t_fall = 0, t_rise = 0, t_prev_rise = 0;
    realtime t_first_sck = 0, t_last_rise = 0;
    integer  txn_no = 0;
    integer  sck_cnt = 0, bit_idx = 0;
    reg [7:0] cmd_sr = 0, cmd_byte = 0;
    reg [15:0] id_sr = 0;
    integer  frame_is_9f = 0;
    realtime min_tcsp = 1.0e12, min_tchd = 1.0e12, min_tcph = 1.0e12, max_cem = 0;
    realtime tpu = 0, t9f_low = 0;
    integer  n9f = 0, id_ok = 0;

    always @(posedge rst_n) begin t_rst = $realtime; end

    always @(negedge csn) begin
        txn_no = txn_no + 1;
        t_fall = $realtime;
        if (txn_no > 1 && t_prev_rise != 0) begin
            if (($realtime - t_prev_rise) < min_tcph) min_tcph = $realtime - t_prev_rise;
            $display("TXN%0d CE#fall @%0.3fus  tCPH(gap)=%0.1fns", txn_no, $realtime/1000.0, $realtime - t_prev_rise);
        end else begin
            tpu = $realtime - t_rst;
            $display("TXN%0d CE#fall @%0.3fus  tPU=%0.3fus", txn_no, $realtime/1000.0, tpu/1000.0);
        end
        sck_cnt = 0; bit_idx = 0; cmd_sr = 0; cmd_byte = 0; frame_is_9f = 0;
        t_first_sck = 0; t_last_rise = 0; id_sr = 0;
    end

    always @(posedge sclk) begin
        if (!csn) begin
            if (t_first_sck == 0) begin
                t_first_sck = $realtime;
                if (($realtime - t_fall) < min_tcsp) min_tcsp = $realtime - t_fall;
            end
            t_last_rise = $realtime;
            sck_cnt = sck_cnt + 1;
            if (bit_idx < 8) begin
                cmd_sr = {cmd_sr[6:0], io[0]};
                bit_idx = bit_idx + 1;
                if (bit_idx == 8) begin
                    cmd_byte = cmd_sr;
                    frame_is_9f = (cmd_byte == 8'h9F);
                end
            end else if (frame_is_9f && sck_cnt > 32 && sck_cnt <= 48) begin
                id_sr = {id_sr[14:0], io[1]};
            end
        end
    end

    always @(posedge csn) begin
        t_prev_rise = $realtime;
        if (t_last_rise != 0) begin
            if (($realtime - t_last_rise) < min_tchd) min_tchd = $realtime - t_last_rise;
            $display("TXN%0d end  cmd(SPI)=%02h sck=%0d tCSP=%0.1fns tCHD=%0.1fns ce_low=%0.1fns errs=%0d",
                     txn_no, cmd_byte, sck_cnt,
                     (t_first_sck != 0) ? (t_first_sck - t_fall) : -1.0,
                     $realtime - t_last_rise, $realtime - t_fall, mdl_errs);
        end
        if (($realtime - t_fall) > max_cem) max_cem = $realtime - t_fall;
        if (frame_is_9f) begin
            n9f = n9f + 1;
            t9f_low = $realtime - t_fall;
            $display("9F frame: sck=%0d id=%04h (exp 0D5D) CE#low=%0.3fus", sck_cnt, id_sr, t9f_low/1000.0);
            if (id_sr == 16'h0D5D) id_ok = id_ok + 1;
        end
    end

    initial begin
        repeat (8) @(negedge clk);
        rst_n = 1'b1;
        fork
            begin
                wait (init_done === 1'b1);
                #100;
                $display("\n==== INIT TIMING SUMMARY (engine %0d MHz) ====", CLK_MHZ);
                $display("init_done=1 dbg=%02h tPU=%0.3fus n9f=%0d id_ok=%0d model_errs=%0d",
                         dbg_info, tpu/1000.0, n9f, id_ok, mdl_errs);
                $display("min_tCSP=%0.1fns min_tCHD=%0.1fns min_tCPH=%0.1fns max_tCEM=%0.1fus 9F_CE_low=%0.3fus",
                         min_tcsp, min_tchd, min_tcph, max_cem/1000.0, t9f_low/1000.0);
                $display("idbuf core = %02h %02h", u_core.idbuf[0], u_core.idbuf[1]);
                if (n9f == 1 && id_ok == 1 && mdl_errs == 0 && min_tcsp >= 2.5 && min_tchd >= 20.0 && min_tcph >= 50.0)
                    $display("==== INIT TIMING PASS ====");
                else
                    $display("==== INIT TIMING FAIL ====");
                $finish;
            end
            begin
                #2_000_000;
                $display("==== INIT TIMING FAIL: watchdog (init_done=%b dbg=%02h) ====", init_done, dbg_info);
                $finish;
            end
        join
    end

endmodule
