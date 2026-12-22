`timescale 1ns / 1ps
//=============================================================================================
// tb_vexriscv_psram_soc : VexRiscv RV32IMAC + AXI4 Crossbar + BootROM + simple_uart
//                         + psram_axi4_async_wrap + psram_phy_ddr + psram_qspi_model 全栈联合仿真
//
// 时钟：sys_clk = 100.00 MHz (10.000 ns) <-> ram_clk = 131.25 MHz (7.619 ns)
// 串口：仿真使用 5 Mbps 波特率（100MHz / 20）实时解码 simple_uart_tx 波形并打印到终端
//=============================================================================================

module tb_vexriscv_psram_soc;
    localparam integer SYS_CLK_HZ = 100_000_000;
    localparam integer UART_BAUD  = 5_000_000;   // 20 sys_clk/bit，真实波形验证且快速出结果

    reg sys_clk = 1'b0;
    reg ram_clk = 1'b0;
    always #5.000 sys_clk = ~sys_clk; // 100.00 MHz
    always #3.810 ram_clk = ~ram_clk; // 131.25 MHz

    reg por_rst_n = 1'b0;
    reg [2:0] sys_rst_sync = 3'b000;
    reg [2:0] ram_rst_sync = 3'b000;
    always @(posedge sys_clk or negedge por_rst_n) begin
        if (!por_rst_n) sys_rst_sync <= 3'b000;
        else            sys_rst_sync <= {sys_rst_sync[1:0], 1'b1};
    end
    always @(posedge ram_clk or negedge por_rst_n) begin
        if (!por_rst_n) ram_rst_sync <= 3'b000;
        else            ram_rst_sync <= {ram_rst_sync[1:0], 1'b1};
    end
    wire sys_rst_n = sys_rst_sync[2];
    wire ram_rst_n = ram_rst_sync[2];

    wire        uart_tx;
    wire [1:0]  led;
    wire        init_done_sys, ram_init_done, cal_pass;
    wire [7:0]  dbg_info;

    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire        csn, sclk;
    wire [3:0]  io;
    wire [7:0]  err_proto;

    wire        sim_ctrl_wr;
    wire [31:0] sim_ctrl_data;

    vexriscv_psram_soc #(
        .SYS_CLK_HZ      (SYS_CLK_HZ),
        .UART_BAUD       (UART_BAUD),
        .RAM_CLK_MHZ     (131),
        .RAM_CLK_HZ      (131_250_000),
        .BURST_BYTES     (256),
        .INIT_US         (3),
        .USER_ADDR_LIMIT ((1 << 23) - 1024),
        .ROM_HEX         ("bootrom.hex")
    ) u_soc (
        .sys_clk       (sys_clk),
        .sys_rst_n     (sys_rst_n),
        .ram_clk       (ram_clk),
        .ram_rst_n     (ram_rst_n),
        .uart_rx       (1'b1),
        .uart_tx       (uart_tx),
        .led           (led),
        .init_done_sys (init_done_sys),
        .ram_init_done (ram_init_done),
        .cal_pass      (cal_pass),
        .dbg_info      (dbg_info),
        .txn_req       (txn_req),
        .txn_wr        (txn_wr),
        .txn_cmd       (txn_cmd),
        .txn_addr      (txn_addr),
        .txn_len       (txn_len),
        .txn_gnt       (txn_gnt),
        .txn_done      (txn_done),
        .txn_err       (txn_err),
        .txn_qcmd      (txn_qcmd),
        .wbyte         (wbyte),
        .wbyte_valid   (wbyte_valid),
        .wbyte_ready   (wbyte_ready),
        .rbyte         (rbyte),
        .rbyte_valid   (rbyte_valid),
        .rbyte_ready   (rbyte_ready),
        .qpi_mode      (qpi_mode),
        .sim_ctrl_wr   (sim_ctrl_wr),
        .sim_ctrl_data (sim_ctrl_data)
    );

    psram_phy_ddr #(
        .CLK_FREQ_MHZ(131), .CLK_FREQ_HZ(131_250_000),
        .TCEM_US(5), .TCPH_NS(50), .TCHD_NS(20), .PAGE_BYTES(1024)
    ) u_phy (
        .clk(ram_clk), .rx_clk(ram_clk), .rst_n(ram_rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(csn), .sclk(sclk), .io(io)
    );

    psram_qspi_model #(.MEM_BYTES(65536), .VERBOSE(0), .TPU_US(2)) u_psram (
        .csn(csn), .clk(sclk), .io(io),
        .dbg_cmd(), .dbg_cmd_valid(), .protocol_errs(err_proto)
    );

    // ---- 真实 UART 波形接收器（复用 simple_uart_rx 解码 CPU 打印日志）----
    wire [7:0] mon_rx_data;
    wire       mon_rx_done, mon_rx_ferr;
    simple_uart_rx #(
        .BAUD_RATE(UART_BAUD), .CLK_FREQ(SYS_CLK_HZ),
        .DATA_BITS(8), .PARITY_MODE(0), .STOP_MODE(0), .MAJ3_EN(1)
    ) u_uart_mon (
        .clk(sys_clk), .rst_n(sys_rst_n),
        .rx(uart_tx), .rx_data(mon_rx_data), .rx_done(mon_rx_done),
        .frame_error(mon_rx_ferr), .parity_error()
    );

    integer uart_chars = 0;
    integer uart_ferrs = 0;
    always @(posedge sys_clk) begin
        if (sys_rst_n && mon_rx_done) begin
            $write("%c", mon_rx_data);
            uart_chars = uart_chars + 1;
            if (mon_rx_ferr) uart_ferrs = uart_ferrs + 1;
        end
    end

    // ---- 监控 SIM_CTRL 退出与超时 ----
    always @(posedge sys_clk) begin
        if (sys_rst_n && sim_ctrl_wr) begin
            if (sim_ctrl_data == 32'hCAFE_0001) begin
                repeat (200) @(posedge sys_clk);
                $display("\n[SIM] uart_chars=%0d uart_ferrs=%0d proto_errs=%0d led=%b",
                         uart_chars, uart_ferrs, err_proto, led);
                if (uart_ferrs == 0 && err_proto == 8'd0 && uart_chars > 20)
                    $display("==== VEXRISCV_PSRAM_SOC ALL PASS ====");
                else
                    $display("==== VEXRISCV_PSRAM_SOC FAIL (ferr=%0d proto=%0d chars=%0d) ====",
                             uart_ferrs, err_proto, uart_chars);
                $finish;
            end else begin
                $display("\n==== VEXRISCV_PSRAM_SOC FAIL (SIM_CTRL=0x%08h) ====", sim_ctrl_data);
                $finish;
            end
        end
    end

    initial begin
        #100;
        por_rst_n = 1'b1;
        #20_000_000; // 20 ms 超时保护
        $display("\nTIMEOUT in tb_vexriscv_psram_soc (init_done=%b uart_chars=%0d)",
                 init_done_sys, uart_chars);
        $finish;
    end

endmodule
