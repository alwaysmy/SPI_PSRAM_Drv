`timescale 1ns/1ps
// tb_engine_p9 : 引擎单元定向验证——[P9] div 模式下 sck 边沿数 vs final_count
module tb_engine_p9;
    reg clk = 0;
    always #4 clk = ~clk;              // 125MHz
    reg rst_n = 0;

    reg  [23:0] addr = 0;
    reg  [255:0] data_i = 0;
    wire [255:0] data_o;
    reg  [4:0]  size = 0;
    reg         start = 0;
    wire        done, sck_o;
    wire        ce_n;
    reg  [3:0]  wait_states = 0;
    reg  [7:0]  cmd = 0;
    reg         rd_wr = 0, qpi = 0, short_cmd = 0, no_addr = 0, cmd_all4 = 0;
    reg  [1:0]  sck_div = 0;
    wire [3:0]  dout, douten, din;

    // IO 层（SIM 行为三态，无芯片——只数 sck）
    assign din = 4'bzzzz;

    qspi_engine_ef #(.DATA_BYTES(32), .CLK_FREQ_MHZ(125)) dut (
        .clk(clk), .rst_n(rst_n), .addr(addr), .data_i(data_i), .data_o(data_o),
        .size(size), .start(start), .done(done), .wait_states(wait_states), .cmd(cmd),
        .rd_wr(rd_wr), .qspi(1'b0), .qpi(qpi), .short_cmd(short_cmd), .no_addr(no_addr),
        .cmd_all4(cmd_all4), .sck_div(sck_div),
        .sck(sck_o), .ce_n(ce_n), .din(din), .dout(dout), .douten(douten)
    );

    integer sck_rises = 0;
    always @(posedge sck_o) sck_rises <= sck_rises + 1;

    task run_cmd(input [7:0] c, input shortc, input all4, input div, input [31:0] expect_edges,
                 input [127:0] tag);
        integer t;
        begin
            sck_rises = 0;
            cmd = c; short_cmd = shortc; cmd_all4 = all4; sck_div = div;
            qpi = all4; rd_wr = 0; size = 5'd1; addr = 24'd0;
            @(negedge clk); start = 1;
            @(negedge clk); start = 0;
            t = 0;
            while (done !== 1'b1 && t < 20000) begin @(posedge clk); t = t + 1; end
            repeat (30) @(posedge clk);   // 等 ce_n 抬高
            if (done !== 1'b1)
                $display("CMD %s: TIMEOUT div=%0d", tag, div);
            else
                $display("CMD %s: sck_rises=%0d (expect %0d) div=%0d %s",
                         tag, sck_rises, expect_edges, div,
                         (sck_rises == expect_edges) ? "OK" : "<<< WRONG");
        end
    endtask

    initial begin
        rst_n = 0; repeat (5) @(negedge clk); rst_n = 1;
        repeat (3) @(negedge clk);
        // 引擎内部监视（前 60 拍）
        fork
            begin
                integer n;
                for (n = 0; n < 60; n = n + 1) begin
                    @(posedge clk);
                    if (n % 2 == 0)
                        $display("  dbg t=%0d state=%b sck=%b lead=%b div_cnt=%0d counter=%0d done=%b start=%b",
                                 n, dut.state, dut.sck, dut.sck_lead, dut.div_cnt, dut.counter, done, start);
                end
            end
        join_none
        // SPI 纯命令 66：8 个 sck 上升沿
        run_cmd(8'h66, 1'b1, 1'b0, 2'd1, 32'd8,  "66-SPI-div1");
        run_cmd(8'h66, 1'b1, 1'b0, 2'd0, 32'd8,  "66-SPI-div0");
        // QPI 纯命令（cmd_all4）：2 个 sck 上升沿（4 线 1 字节）
        run_cmd(8'h66, 1'b1, 1'b1, 2'd1, 32'd2,  "66-QPI-div1");
        run_cmd(8'h66, 1'b1, 1'b1, 2'd0, 32'd2,  "66-QPI-div0");
        run_cmd(8'h99, 1'b1, 1'b1, 2'd1, 32'd2,  "99-QPI-div1");
        $finish;
    end
endmodule
