`timescale 1ns / 1ps
//=============================================================================================
// psram_ref_phy : L2 验证用参考 PHY（行为级 QSPI 主机，不可综合）
//
// 作用：把 psram_ctrl_core 的事务接口翻译成 QSPI 引脚时序，对接 psram_qspi_model。
//       将来真 RTL PHY（rtl/phy/psram_phy.v）写完后，在同一 TB 里替换本模块做 L3 回归，
//       本模块即黄金参照。
//
// 时序：SDR mode0 —— 下降沿切数据、上升沿采样；TCLK = sclk 周期（ns）。
//       SPI 模式 cmd 8bit/io[0]；QPI 模式 cmd 2x4bit/io[3:0]（qpi_mode 由 core 锁存提供）。
//       EB 读：地址后 6 个 dummy（DQ 高阻）再收数；写：全 4 线（QPI）。
//=============================================================================================

module psram_ref_phy #(
    parameter integer TCLK    = 20,   // sclk 周期 ns
    parameter integer VERBOSE = 0
)(
    input  wire               clk,
    input  wire               rst_n,

    // core 事务接口
    input  wire               txn_req,
    output reg                txn_gnt,
    input  wire               txn_wr,
    input  wire [7:0]         txn_cmd,
    input  wire [23:0]        txn_addr,
    input  wire [15:0]        txn_len,
    output reg                txn_done,
    input  wire               txn_qcmd,      // 纯命令 QPI 格式（init 双格式前导）
    input  wire               qpi_mode,

    // 写字节流（core -> phy）
    input  wire [7:0]         wbyte,
    input  wire               wbyte_valid,
    output reg                wbyte_ready,

    // 读字节流（phy -> core）
    output wire [7:0]         rbyte,
    output wire               rbyte_valid,
    input  wire               rbyte_ready,

    // 引脚
    output reg                csn,
    output reg                sclk,
    inout  wire [3:0]         io
);

    reg [3:0] io_out;
    reg [3:0] io_oe;
    assign io = io_oe ? io_out : 4'bZZZZ;

    //------------------------------------------------------------------ 写字节流：clk 域小 FIFO
    reg [7:0] wfifo [0:255];
    integer   wq_wr = 0, wq_rd = 0;
    reg       wr_phase;               // 执行线程处于收数阶段（使能 ready）

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) wq_wr <= 0;
        else if (wbyte_ready && wbyte_valid) begin
            wfifo[wq_wr % 256] <= wbyte;
            wq_wr <= wq_wr + 1;
        end
    end

    //------------------------------------------------------------------ 读字节流：clk 域小 FIFO
    reg [7:0] rfifo [0:255];
    integer   rq_wr = 0, rq_rd = 0;
    reg [7:0] rdata_q;
    reg       rvalid_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rq_rd    <= 0;
            rvalid_q <= 1'b0;
            rdata_q  <= 8'd0;
        end else begin
            if (!rvalid_q || rbyte_ready) begin
                if (rq_rd < rq_wr) begin
                    rdata_q  <= rfifo[rq_rd % 256];
                    rvalid_q <= 1'b1;
                    rq_rd    <= rq_rd + 1;
                end else
                    rvalid_q <= 1'b0;
            end
        end
    end
    assign rbyte_valid = rvalid_q;
    assign rbyte       = rdata_q;

    //------------------------------------------------------------------ 事务锁存与调度
    reg        busy;
    reg        l_wr;
    reg [7:0]  l_cmd;
    reg [23:0] l_addr;
    reg [15:0] l_len;
    reg        l_qpi;
    reg        l_qcmd;   // 纯命令 QPI 格式锁存

    event exec_ev;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy    <= 1'b0;
            txn_gnt <= 1'b0;
        end else if (!busy && txn_req) begin
            l_wr   <= txn_wr;
            l_cmd  <= txn_cmd;
            l_addr <= txn_addr;
            l_len  <= txn_len;
            l_qpi  <= qpi_mode;
            l_qcmd <= txn_qcmd;
            busy   <= 1'b1;
            txn_gnt<= 1'b1;
            -> exec_ev;
        end else
            txn_gnt <= 1'b0;
    end

    //------------------------------------------------------------------ 执行线程
    task run_txn;
        integer i, nbytes;
        reg [7:0] wb;
        reg [3:0] cap, cap2;
        begin
            csn  = 1'b0;
            io_oe= 4'b0000;
            sclk = 1'b0;
            #(TCLK/2);

            //---------------- 命令（纯命令可单独指定 QPI 格式）
            if (l_qpi || (l_qcmd && l_len == 0)) begin
                io_oe  = 4'b1111;
                io_out = l_cmd[7:4];
                #(TCLK/2); sclk = 1'b1; #(TCLK/2); sclk = 1'b0;
                io_out = l_cmd[3:0];
                #(TCLK/2); sclk = 1'b1; #(TCLK/2); sclk = 1'b0;
            end else begin
                io_oe = 4'b0001;
                for (i = 7; i >= 0; i = i - 1) begin
                    io_out[0] = l_cmd[i];
                    #(TCLK/2); sclk = 1'b1; #(TCLK/2); sclk = 1'b0;
                end
            end

            //---------------- 地址（len>0 或需要地址的命令才有；纯命令 66/99/35/F5/C0 直接结束）
            if (l_len != 0 || l_cmd == 8'h9F) begin
                // 9F 无地址；其余读/写带 24bit 地址
                if (l_cmd != 8'h9F) begin
                    if (l_qpi) begin
                        for (i = 5; i >= 0; i = i - 1) begin
                            io_out = l_addr >> (i*4);
                            #(TCLK/2); sclk = 1'b1; #(TCLK/2); sclk = 1'b0;
                        end
                    end else begin
                        for (i = 23; i >= 0; i = i - 1) begin
                            io_out[0] = l_addr[i];
                            #(TCLK/2); sclk = 1'b1; #(TCLK/2); sclk = 1'b0;
                        end
                    end
                end

                if (!l_wr) begin
                    //---------------- 读：6 dummy（高阻），然后收数
                    io_oe = 4'b0000;
                    if (l_cmd != 8'h9F) begin
                        for (i = 0; i < 6; i = i + 1) begin
                            #(TCLK/2); sclk = 1'b1; #(TCLK/2); sclk = 1'b0;
                        end
                    end
                    nbytes = l_len;
                    for (i = 0; i < nbytes; i = i + 1) begin
                        if (l_qpi) begin
                            #(TCLK/2); sclk = 1'b1; cap = io; #(TCLK/2); sclk = 1'b0;
                            #(TCLK/2); sclk = 1'b1; cap2 = io; #(TCLK/2); sclk = 1'b0;
                            rfifo[(rq_wr + i) % 256] = {cap, cap2};
                        end else begin
                            wb = 8'd0;
                            for (cap2 = 0; cap2 < 8; cap2 = cap2 + 1) begin
                                #(TCLK/2); sclk = 1'b1; cap = io; #(TCLK/2); sclk = 1'b0;
                                wb = {wb[6:0], cap[1]};
                            end
                            rfifo[(rq_wr + i) % 256] = wb;
                        end
                        if (VERBOSE) $display("[%0t] PHY rd byte[%0d] = %02h", $time, i, rfifo[(rq_wr + i) % 256]);
                    end
                    rq_wr = rq_wr + nbytes;
                    if (VERBOSE) $display("[%0t] PHY read done, rq_wr=%0d", $time, rq_wr);
                end else begin
                    //---------------- 写：4 线发数（QPI；SPI 模式的写本设计不使用）
                    wr_phase = 1'b1;
                    wbyte_ready = 1'b1;
                    io_oe = 4'b1111;
                    nbytes = l_len;
                    for (i = 0; i < nbytes; i = i + 1) begin
                        wait (wq_wr > wq_rd);
                        wb = wfifo[wq_rd % 256];
                        wq_rd = wq_rd + 1;
                        io_out = wb[7:4];
                        #(TCLK/2); sclk = 1'b1; #(TCLK/2); sclk = 1'b0;
                        io_out = wb[3:0];
                        #(TCLK/2); sclk = 1'b1; #(TCLK/2); sclk = 1'b0;
                    end
                    wbyte_ready = 1'b0;
                    wr_phase    = 1'b0;
                    io_oe       = 4'b0000;
                end
            end

            //---------------- 收尾：CS# 拉高，保证 tCPH
            #(TCLK/2);
            csn = 1'b1;
            #(2*TCLK);

            busy <= 1'b0;
            @(posedge clk);
            txn_done <= 1'b1;
            @(posedge clk);
            txn_done <= 1'b0;
        end
    endtask

    always @(exec_ev) run_txn;

endmodule
