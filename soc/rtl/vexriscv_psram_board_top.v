`timescale 1ns / 1ps
//=============================================================================================
// vexriscv_psram_board_top : xc7a35tcsg325-2 VexRiscv RV32IMAC + 131.25MHz PSRAM 上板顶层
//
// 时钟与复位：
//   · sys_clk (50 MHz, E15) -> PLLE2_BASE  -> soc_clk (100.00 MHz)：VexRiscv + Xbar + BootROM + UART + AXI4 前端
//   · sys_clk (50 MHz, E15) -> MMCME2_ADV  -> psram_clk (131.25 MHz) + psram_rx_clk (动态 360° 细相移)
//   · 跨时钟桥：psram_native_cdc（4 路分布式 LUTRAM async_fifo，0 BRAM），双锁相环统一复位协同
//
// 引脚映射（Artix-7 GTP USB3 WCH MCU 载板，SCH RevB.1）：
//   · uart_rx = N4 (IO_L10N_T1_34 <- CH32V305 PC2/UART7TX)
//   · uart_tx = N3 (IO_L11P_T1_SRCC_34 -> CH32V305 PC3/UART7RX)
//   · psram   = U7(csn), T3(sclk), R3/V6/U6/T4(io[3:0])
//   · led     = U10(led[0] 心跳/PASS), K18(led[1] 校准或测试 FAIL)
//=============================================================================================

`default_nettype none

module vexriscv_psram_board_top #(
    parameter integer SOC_PLL_DIV      = 10,          // 1000 MHz / 10 = 100.00 MHz (8=125MHz, 12=83.33MHz)
    parameter integer SOC_CLK_HZ       = 100_000_000,
    parameter integer UART_BAUD        = 115200,
    parameter integer INIT_US          = 150,
    parameter integer BURST_BYTES      = 256,
    parameter integer TCEM_US          = 5,
    parameter integer TCPH_NS          = 50,
    parameter integer TCHD_NS          = 20,
    parameter integer PAGE_BYTES       = 1024,
    parameter integer PSRAM_CLK_MHZ    = 131,
    parameter integer PSRAM_CLK_HZ     = 131_250_000,
    parameter integer MMCM_MULT_F      = 21,
    parameter integer MMCM_DIV_F       = 8,
    parameter integer RX_CLK_PHASE     = 135,
    parameter integer ENABLE_PHASE_CAL = 1,
    parameter integer ENABLE_SELFTEST  = 1,
    parameter integer USER_ADDR_LIMIT  = 8387584,     // 23'h7FFC00：保留顶 1 KB 给动态调相与自测
    parameter         ROM_HEX          = "bootrom.hex"
)(
    input  wire        sys_clk,       // 50 MHz (E15, LVCMOS25)

    // ---- CH32V305 板上串口（Bank 34, LVCMOS33）----
    input  wire        uart_rx,       // N4
    output wire        uart_tx,       // N3

    // ---- PSRAM 引脚（Bank 34, LVCMOS33）----
    output wire        psram_csn,
    output wire        psram_sclk,
    inout  wire [3:0]  psram_io,

    // ---- LED（U10 / K18）----
    output wire [1:0]  led
);

    localparam integer LEN_W         = $clog2(BURST_BYTES + 1);
    localparam integer USE_DYN_CAL   = (ENABLE_PHASE_CAL != 0) ? 1 : 0;
    localparam [22:0]  RESV_ST_BASE  = 23'h7FFC00;
    localparam [22:0]  RESV_CAL_BASE = 23'h7FFD00;

    //================== 1. 50MHz 缓冲 + 256 拍上电 POR ==================
    wire sys_clk_ibuf, sys_clk_50m;
    IBUF u_sys_clk_ibuf (.I(sys_clk), .O(sys_clk_ibuf));
    BUFG u_sys_clk_bufg (.I(sys_clk_ibuf), .O(sys_clk_50m));

    reg [7:0] por_cnt     = 8'h00;
    reg       por_rst_n_r = 1'b0;
    always @(posedge sys_clk_50m) begin
        if (por_cnt != 8'hFF)
            por_cnt <= por_cnt + 8'h01;
        por_rst_n_r <= (por_cnt == 8'hFF);
    end
    wire por_rst_n = por_rst_n_r;

    //================== 2. SoC PLL (50 MHz -> 100.00 MHz soc_clk) ==================
    wire soc_pll_fb, soc_clk_unbuf, soc_clk, soc_pll_locked;

    PLLE2_BASE #(
        .BANDWIDTH          ("OPTIMIZED"),
        .CLKFBOUT_MULT      (20),           // VCO = 50 * 20 = 1000 MHz
        .CLKFBOUT_PHASE     (0.000),
        .CLKIN1_PERIOD      (20.000),
        .CLKOUT0_DIVIDE     (SOC_PLL_DIV),  // 1000 / 10 = 100.00 MHz
        .CLKOUT0_DUTY_CYCLE (0.500),
        .CLKOUT0_PHASE      (0.000),
        .DIVCLK_DIVIDE      (1),
        .REF_JITTER1        (0.010),
        .STARTUP_WAIT       ("FALSE")
    ) u_soc_pll (
        .CLKIN1   (sys_clk_50m),
        .CLKFBIN  (soc_pll_fb),
        .CLKFBOUT (soc_pll_fb),
        .CLKOUT0  (soc_clk_unbuf),
        .CLKOUT1  (), .CLKOUT2 (), .CLKOUT3 (), .CLKOUT4 (), .CLKOUT5 (),
        .LOCKED   (soc_pll_locked),
        .PWRDWN   (1'b0),
        .RST      (~por_rst_n)
    );
    BUFG u_soc_clk_bufg (.I(soc_clk_unbuf), .O(soc_clk));

    //================== 3. PSRAM 黄金 MMCM (131.25 MHz + 动态细相移 RX 时钟) ==================
    wire mmcm_fb_out, mmcm_fb_bufg;
    wire psram_clk_unbuf, psram_clk;
    wire psram_rx_clk_unbuf, psram_rx_clk;
    wire psram_mmcm_locked;
    wire ps_done;
    reg  ps_en_r, ps_incdec_r;

    MMCME2_ADV #(
        .BANDWIDTH            ("OPTIMIZED"),
        .COMPENSATION         ("ZHOLD"),
        .STARTUP_WAIT         ("FALSE"),
        .DIVCLK_DIVIDE        (1),
        .CLKFBOUT_MULT_F      (MMCM_MULT_F * 1.000),
        .CLKFBOUT_PHASE       (0.000),
        .CLKFBOUT_USE_FINE_PS ("FALSE"),
        .CLKIN1_PERIOD        (20.000),
        .CLKOUT0_DIVIDE_F     (MMCM_DIV_F * 1.000),
        .CLKOUT0_DUTY_CYCLE   (0.500),
        .CLKOUT0_PHASE        (0.000),
        .CLKOUT0_USE_FINE_PS  ("FALSE"),
        .CLKOUT1_DIVIDE       (MMCM_DIV_F),
        .CLKOUT1_DUTY_CYCLE   (0.500),
        .CLKOUT1_PHASE        (RX_CLK_PHASE * 1.000),
        .CLKOUT1_USE_FINE_PS  ((USE_DYN_CAL != 0) ? "TRUE" : "FALSE"),
        .REF_JITTER1          (0.010)
    ) u_psram_mmcm (
        .CLKIN1   (sys_clk_50m), .CLKIN2 (1'b0), .CLKINSEL (1'b1),
        .CLKFBIN  (mmcm_fb_bufg), .CLKFBOUT (mmcm_fb_out), .CLKFBOUTB (),
        .CLKOUT0  (psram_clk_unbuf), .CLKOUT0B (),
        .CLKOUT1  (psram_rx_clk_unbuf), .CLKOUT1B (),
        .CLKOUT2  (), .CLKOUT2B (), .CLKOUT3 (), .CLKOUT3B (),
        .CLKOUT4  (), .CLKOUT5  (), .CLKOUT6 (),
        .LOCKED   (psram_mmcm_locked),
        .PWRDWN   (1'b0),
        .RST      (~por_rst_n),
        .DADDR    (7'd0), .DCLK (1'b0), .DEN (1'b0), .DI (16'd0), .DO (), .DRDY (), .DWE (1'b0),
        .PSCLK    ((USE_DYN_CAL != 0) ? psram_clk   : 1'b0),
        .PSEN     ((USE_DYN_CAL != 0) ? ps_en_r     : 1'b0),
        .PSINCDEC ((USE_DYN_CAL != 0) ? ps_incdec_r : 1'b0),
        .PSDONE   (ps_done),
        .CLKINSTOPPED (), .CLKFBSTOPPED ()
    );

    BUFG u_mmcm_fb_bufg       (.I(mmcm_fb_out),        .O(mmcm_fb_bufg));
    BUFG u_psram_clk_bufg     (.I(psram_clk_unbuf),    .O(psram_clk));
    BUFG u_psram_rx_clk_bufg  (.I(psram_rx_clk_unbuf), .O(psram_rx_clk));

    // 统一双锁相环异步置位、同步释放复位树
    wire both_locked = psram_mmcm_locked && soc_pll_locked;

    (* ASYNC_REG = "TRUE" *) reg [4:0] psram_rst_sync;
    (* ASYNC_REG = "TRUE" *) reg [4:0] soc_rst_sync;
    always @(posedge psram_clk or negedge both_locked) begin
        if (!both_locked) psram_rst_sync <= 5'b00000;
        else              psram_rst_sync <= {psram_rst_sync[3:0], 1'b1};
    end
    always @(posedge soc_clk or negedge both_locked) begin
        if (!both_locked) soc_rst_sync <= 5'b00000;
        else              soc_rst_sync <= {soc_rst_sync[3:0], 1'b1};
    end
    wire psram_rst_n = psram_rst_sync[4];
    wire soc_rst_n   = soc_rst_sync[4];

    //================== 3.5 Xilinx BSCANE2 (USER4) RISC-V JTAG 调试隧道 ==================
    wire bscan_tck, bscan_tck_bufg, bscan_tdi, bscan_tdo;
    wire bscan_sel, bscan_capture, bscan_shift, bscan_update, bscan_reset;
    BSCANE2 #(.JTAG_CHAIN(4)) u_bscan (
        .CAPTURE (bscan_capture),
        .DRCK    (),
        .RESET   (bscan_reset),
        .RUNTEST (),
        .SEL     (bscan_sel),
        .SHIFT   (bscan_shift),
        .TCK     (bscan_tck),
        .TDI     (bscan_tdi),
        .TMS     (),
        .UPDATE  (bscan_update),
        .TDO     (bscan_tdo)
    );
    BUFG u_bscan_tck_bufg (.I(bscan_tck), .O(bscan_tck_bufg));

    wire cpu_ndmreset;
    reg  cpu_ndmreset_r;
    always @(posedge soc_clk or negedge soc_rst_n) begin
        if (!soc_rst_n) cpu_ndmreset_r <= 1'b0;
        else            cpu_ndmreset_r <= cpu_ndmreset;
    end
    wire cpu_rst_n = soc_rst_n && !cpu_ndmreset_r;

    //================== 4. soc_clk 域：VexRiscv + Xbar + BootROM + 64KB L2 WB Cache + MMIO ==================
    wire        ib_arvalid, ib_arready, ib_rvalid, ib_rready, ib_rlast;
    wire [31:0] ib_araddr, ib_rdata;
    wire [0:0]  ib_arid, ib_rid;
    wire [7:0]  ib_arlen;
    wire [2:0]  ib_arsize;
    wire [1:0]  ib_arburst, ib_rresp;

    wire        db_awvalid, db_awready, db_wvalid, db_wready, db_wlast, db_bvalid, db_bready;
    wire [31:0] db_awaddr, db_wdata;
    wire [0:0]  db_awid, db_bid;
    wire [7:0]  db_awlen;
    wire [2:0]  db_awsize;
    wire [1:0]  db_awburst, db_bresp;
    wire [3:0]  db_wstrb;

    wire        db_arvalid, db_arready, db_rvalid, db_rready, db_rlast;
    wire [31:0] db_araddr, db_rdata;
    wire [0:0]  db_arid, db_rid;
    wire [7:0]  db_arlen;
    wire [2:0]  db_arsize;
    wire [1:0]  db_arburst, db_rresp;

    wire        io_awvalid, io_awready, io_wvalid, io_wready, io_wlast, io_bvalid, io_bready;
    wire [31:0] io_awaddr, io_wdata;
    wire [7:0]  io_awlen;
    wire [2:0]  io_awsize;
    wire [1:0]  io_awburst, io_bresp;
    wire [3:0]  io_wstrb;

    wire        io_arvalid, io_arready, io_rvalid, io_rready, io_rlast;
    wire [31:0] io_araddr, io_rdata;
    wire [7:0]  io_arlen;
    wire [2:0]  io_arsize;
    wire [1:0]  io_arburst, io_rresp;

    assign ib_arid = 1'b0;
    assign db_awid = 1'b0;
    assign db_arid = 1'b0;

    wire [63:0] clint_rdtime;
    wire        clint_mtip, clint_msip;
    wire        plic_meip, plic_seip;
    wire        uart16550_irq;

    VexiiRiscvLinux32Axi4 u_cpu (
        .clk                         (soc_clk),
        .resetn                      (cpu_rst_n),
        .debugResetn                 (soc_rst_n),
        .jtag_clk                    (bscan_tck_bufg),
        .jtagInstruction_tdi         (bscan_tdi),
        .jtagInstruction_enable      (bscan_sel),
        .jtagInstruction_capture     (bscan_capture),
        .jtagInstruction_shift       (bscan_shift),
        .jtagInstruction_update      (bscan_update),
        .jtagInstruction_reset       (bscan_reset),
        .jtagInstruction_tdo         (bscan_tdo),
        .ndmreset                    (cpu_ndmreset),
        .rdtime                      (clint_rdtime),
        .timerInterrupt              (clint_mtip),
        .softwareInterrupt           (clint_msip),
        .externalInterrupt           (plic_meip),
        .supervisorExternalInterrupt (plic_seip),
        .iBusAxi_arvalid   (ib_arvalid), .iBusAxi_arready (ib_arready),
        .iBusAxi_araddr    (ib_araddr),
        .iBusAxi_arregion  (),           .iBusAxi_arlen   (ib_arlen),
        .iBusAxi_arsize    (ib_arsize),  .iBusAxi_arburst (ib_arburst),
        .iBusAxi_arlock    (),           .iBusAxi_arcache (),
        .iBusAxi_arqos     (),           .iBusAxi_arprot  (),
        .iBusAxi_rvalid    (ib_rvalid),  .iBusAxi_rready  (ib_rready),
        .iBusAxi_rdata     (ib_rdata),
        .iBusAxi_rresp     (ib_rresp),   .iBusAxi_rlast   (ib_rlast),
        .dBusAxi_awvalid   (db_awvalid), .dBusAxi_awready (db_awready),
        .dBusAxi_awaddr    (db_awaddr),
        .dBusAxi_awregion  (),           .dBusAxi_awlen   (db_awlen),
        .dBusAxi_awsize    (db_awsize),  .dBusAxi_awburst (db_awburst),
        .dBusAxi_awlock    (),           .dBusAxi_awcache (),
        .dBusAxi_awqos     (),           .dBusAxi_awprot  (),
        .dBusAxi_wvalid    (db_wvalid),  .dBusAxi_wready  (db_wready),
        .dBusAxi_wdata     (db_wdata),   .dBusAxi_wstrb   (db_wstrb),
        .dBusAxi_wlast     (db_wlast),
        .dBusAxi_bvalid    (db_bvalid),  .dBusAxi_bready  (db_bready),
        .dBusAxi_bresp     (db_bresp),
        .dBusAxi_arvalid   (db_arvalid), .dBusAxi_arready (db_arready),
        .dBusAxi_araddr    (db_araddr),
        .dBusAxi_arregion  (),           .dBusAxi_arlen   (db_arlen),
        .dBusAxi_arsize    (db_arsize),  .dBusAxi_arburst (db_arburst),
        .dBusAxi_arlock    (),           .dBusAxi_arcache (),
        .dBusAxi_arqos     (),           .dBusAxi_arprot  (),
        .dBusAxi_rvalid    (db_rvalid),  .dBusAxi_rready  (db_rready),
        .dBusAxi_rdata     (db_rdata),
        .dBusAxi_rresp     (db_rresp),   .dBusAxi_rlast   (db_rlast),
        .ioBusAxi_awvalid  (io_awvalid), .ioBusAxi_awready(io_awready),
        .ioBusAxi_awaddr   (io_awaddr),
        .ioBusAxi_awregion (),           .ioBusAxi_awlen  (io_awlen),
        .ioBusAxi_awsize   (io_awsize),  .ioBusAxi_awburst(io_awburst),
        .ioBusAxi_awlock   (),           .ioBusAxi_awcache(),
        .ioBusAxi_awqos    (),           .ioBusAxi_awprot (),
        .ioBusAxi_wvalid   (io_wvalid),  .ioBusAxi_wready (io_wready),
        .ioBusAxi_wdata    (io_wdata),   .ioBusAxi_wstrb  (io_wstrb),
        .ioBusAxi_wlast    (io_wlast),
        .ioBusAxi_bvalid   (io_bvalid),  .ioBusAxi_bready (io_bready),
        .ioBusAxi_bresp    (io_bresp),
        .ioBusAxi_arvalid  (io_arvalid), .ioBusAxi_arready(io_arready),
        .ioBusAxi_araddr   (io_araddr),
        .ioBusAxi_arregion (),           .ioBusAxi_arlen  (io_arlen),
        .ioBusAxi_arsize   (io_arsize),  .ioBusAxi_arburst(io_arburst),
        .ioBusAxi_arlock   (),           .ioBusAxi_arcache(),
        .ioBusAxi_arqos    (),           .ioBusAxi_arprot (),
        .ioBusAxi_rvalid   (io_rvalid),  .ioBusAxi_rready (io_rready),
        .ioBusAxi_rdata    (io_rdata),
        .ioBusAxi_rresp    (io_rresp),   .ioBusAxi_rlast  (io_rlast)
    );

    wire [3:0]  s0_awid, s0_bid, s0_arid, s0_rid;
    wire [31:0] s0_awaddr, s0_wdata, s0_araddr, s0_rdata;
    wire [7:0]  s0_awlen, s0_arlen; wire [2:0] s0_awsize, s0_arsize;
    wire [1:0]  s0_awburst, s0_bresp, s0_arburst, s0_rresp; wire [3:0] s0_wstrb;
    wire        s0_awvalid, s0_awready, s0_wvalid, s0_wready, s0_wlast, s0_bvalid, s0_bready;
    wire        s0_arvalid, s0_arready, s0_rvalid, s0_rready, s0_rlast;

    wire [3:0]  s1_awid, s1_bid, s1_arid, s1_rid;
    wire [31:0] s1_awaddr, s1_wdata, s1_araddr, s1_rdata;
    wire [7:0]  s1_awlen, s1_arlen; wire [2:0] s1_awsize, s1_arsize;
    wire [1:0]  s1_awburst, s1_bresp, s1_arburst, s1_rresp; wire [3:0] s1_wstrb;
    wire        s1_awvalid, s1_awready, s1_wvalid, s1_wready, s1_wlast, s1_bvalid, s1_bready;
    wire        s1_arvalid, s1_arready, s1_rvalid, s1_rready, s1_rlast;

    wire [3:0]  s2_awid, s2_bid, s2_arid, s2_rid;
    wire [31:0] s2_awaddr, s2_wdata, s2_araddr, s2_rdata;
    wire [7:0]  s2_awlen, s2_arlen; wire [2:0] s2_awsize, s2_arsize;
    wire [1:0]  s2_awburst, s2_bresp, s2_arburst, s2_rresp; wire [3:0] s2_wstrb;
    wire        s2_awvalid, s2_awready, s2_wvalid, s2_wready, s2_wlast, s2_bvalid, s2_bready;
    wire        s2_arvalid, s2_arready, s2_rvalid, s2_rready, s2_rlast;

    rv_axi4_xbar #(.ID_WIDTH(4)) u_xbar (
        .clk(soc_clk), .rst_n(soc_rst_n),
        .m0_arid(ib_arid), .m0_araddr(ib_araddr), .m0_arlen(ib_arlen), .m0_arsize(ib_arsize), .m0_arburst(ib_arburst),
        .m0_arvalid(ib_arvalid), .m0_arready(ib_arready),
        .m0_rid(ib_rid), .m0_rdata(ib_rdata), .m0_rresp(ib_rresp), .m0_rlast(ib_rlast), .m0_rvalid(ib_rvalid), .m0_rready(ib_rready),
        .m1_awid(db_awid), .m1_awaddr(db_awaddr), .m1_awlen(db_awlen), .m1_awsize(db_awsize), .m1_awburst(db_awburst),
        .m1_awvalid(db_awvalid), .m1_awready(db_awready),
        .m1_wdata(db_wdata), .m1_wstrb(db_wstrb), .m1_wlast(db_wlast), .m1_wvalid(db_wvalid), .m1_wready(db_wready),
        .m1_bid(db_bid), .m1_bresp(db_bresp), .m1_bvalid(db_bvalid), .m1_bready(db_bready),
        .m1_arid(db_arid), .m1_araddr(db_araddr), .m1_arlen(db_arlen), .m1_arsize(db_arsize), .m1_arburst(db_arburst),
        .m1_arvalid(db_arvalid), .m1_arready(db_arready),
        .m1_rid(db_rid), .m1_rdata(db_rdata), .m1_rresp(db_rresp), .m1_rlast(db_rlast), .m1_rvalid(db_rvalid), .m1_rready(db_rready),
        .s0_awid(s0_awid), .s0_awaddr(s0_awaddr), .s0_awlen(s0_awlen), .s0_awsize(s0_awsize), .s0_awburst(s0_awburst), .s0_awvalid(s0_awvalid), .s0_awready(s0_awready),
        .s0_wdata(s0_wdata), .s0_wstrb(s0_wstrb), .s0_wlast(s0_wlast), .s0_wvalid(s0_wvalid), .s0_wready(s0_wready),
        .s0_bid(s0_bid), .s0_bresp(s0_bresp), .s0_bvalid(s0_bvalid), .s0_bready(s0_bready),
        .s0_arid(s0_arid), .s0_araddr(s0_araddr), .s0_arlen(s0_arlen), .s0_arsize(s0_arsize), .s0_arburst(s0_arburst), .s0_arvalid(s0_arvalid), .s0_arready(s0_arready),
        .s0_rid(s0_rid), .s0_rdata(s0_rdata), .s0_rresp(s0_rresp), .s0_rlast(s0_rlast), .s0_rvalid(s0_rvalid), .s0_rready(s0_rready),
        .s1_awid(s1_awid), .s1_awaddr(s1_awaddr), .s1_awlen(s1_awlen), .s1_awsize(s1_awsize), .s1_awburst(s1_awburst), .s1_awvalid(s1_awvalid), .s1_awready(s1_awready),
        .s1_wdata(s1_wdata), .s1_wstrb(s1_wstrb), .s1_wlast(s1_wlast), .s1_wvalid(s1_wvalid), .s1_wready(s1_wready),
        .s1_bid(s1_bid), .s1_bresp(s1_bresp), .s1_bvalid(s1_bvalid), .s1_bready(s1_bready),
        .s1_arid(s1_arid), .s1_araddr(s1_araddr), .s1_arlen(s1_arlen), .s1_arsize(s1_arsize), .s1_arburst(s1_arburst), .s1_arvalid(s1_arvalid), .s1_arready(s1_arready),
        .s1_rid(s1_rid), .s1_rdata(s1_rdata), .s1_rresp(s1_rresp), .s1_rlast(s1_rlast), .s1_rvalid(s1_rvalid), .s1_rready(s1_rready),
        .s2_awid(s2_awid), .s2_awaddr(s2_awaddr), .s2_awlen(s2_awlen), .s2_awsize(s2_awsize), .s2_awburst(s2_awburst), .s2_awvalid(s2_awvalid), .s2_awready(s2_awready),
        .s2_wdata(s2_wdata), .s2_wstrb(s2_wstrb), .s2_wlast(s2_wlast), .s2_wvalid(s2_wvalid), .s2_wready(s2_wready),
        .s2_bid(s2_bid), .s2_bresp(s2_bresp), .s2_bvalid(s2_bvalid), .s2_bready(s2_bready),
        .s2_arid(s2_arid), .s2_araddr(s2_araddr), .s2_arlen(s2_arlen), .s2_arsize(s2_arsize), .s2_arburst(s2_arburst), .s2_arvalid(s2_arvalid), .s2_arready(s2_arready),
        .s2_rid(s2_rid), .s2_rdata(s2_rdata), .s2_rresp(s2_rresp), .s2_rlast(s2_rlast), .s2_rvalid(s2_rvalid), .s2_rready(s2_rready)
    );

    axi4_bootrom #(
        .ADDR_WIDTH (15),
        .ID_WIDTH   (4),
        .INIT_HEX   (ROM_HEX)
    ) u_bootrom (
        .clk(soc_clk), .rst_n(soc_rst_n),
        .s_axi_awid(s0_awid), .s_axi_awaddr(s0_awaddr), .s_axi_awlen(s0_awlen), .s_axi_awsize(s0_awsize), .s_axi_awburst(s0_awburst), .s_axi_awvalid(s0_awvalid), .s_axi_awready(s0_awready),
        .s_axi_wdata(s0_wdata), .s_axi_wstrb(s0_wstrb), .s_axi_wlast(s0_wlast), .s_axi_wvalid(s0_wvalid), .s_axi_wready(s0_wready),
        .s_axi_bid(s0_bid), .s_axi_bresp(s0_bresp), .s_axi_bvalid(s0_bvalid), .s_axi_bready(s0_bready),
        .s_axi_arid(s0_arid), .s_axi_araddr(s0_araddr), .s_axi_arlen(s0_arlen), .s_axi_arsize(s0_arsize), .s_axi_arburst(s0_arburst), .s_axi_arvalid(s0_arvalid), .s_axi_arready(s0_arready),
        .s_axi_rid(s0_rid), .s_axi_rdata(s0_rdata), .s_axi_rresp(s0_rresp), .s_axi_rlast(s0_rlast), .s_axi_rvalid(s0_rvalid), .s_axi_rready(s0_rready)
    );

    // ---- 64 KB 统一写回式 L2 Cache (位于 Xbar S1 与 psram_axi4_to_native 之间) ----
    wire [3:0]  l2_awid, l2_bid, l2_arid, l2_rid;
    wire [22:0] l2_awaddr, l2_araddr;
    wire [31:0] l2_wdata, l2_rdata;
    wire [7:0]  l2_awlen, l2_arlen;
    wire [2:0]  l2_awsize, l2_arsize;
    wire [1:0]  l2_awburst, l2_bresp, l2_arburst, l2_rresp;
    wire [3:0]  l2_wstrb;
    wire        l2_awvalid, l2_awready, l2_wvalid, l2_wready, l2_wlast, l2_bvalid, l2_bready;
    wire        l2_arvalid, l2_arready, l2_rvalid, l2_rready, l2_rlast;
    wire        l2_flush_req, l2_flush_inv, l2_flush_busy, l2_stat_clr;
    wire [31:0] l2_stat_hits, l2_stat_misses, l2_stat_wb;

    axi4_l2_wb_cache #(
        .ADDR_WIDTH      (23),
        .ID_WIDTH        (4),
        .SET_BITS        (10),
        .USER_ADDR_LIMIT (USER_ADDR_LIMIT)
    ) u_l2_cache (
        .clk           (soc_clk),
        .rst_n         (soc_rst_n),
        .s_axi_awid    (s1_awid), .s_axi_awaddr(s1_awaddr[22:0]), .s_axi_awlen(s1_awlen), .s_axi_awsize(s1_awsize), .s_axi_awburst(s1_awburst), .s_axi_awvalid(s1_awvalid), .s_axi_awready(s1_awready),
        .s_axi_wdata   (s1_wdata), .s_axi_wstrb(s1_wstrb), .s_axi_wlast(s1_wlast), .s_axi_wvalid(s1_wvalid), .s_axi_wready(s1_wready),
        .s_axi_bid     (s1_bid), .s_axi_bresp(s1_bresp), .s_axi_bvalid(s1_bvalid), .s_axi_bready(s1_bready),
        .s_axi_arid    (s1_arid), .s_axi_araddr(s1_araddr[22:0]), .s_axi_arlen(s1_arlen), .s_axi_arsize(s1_arsize), .s_axi_arburst(s1_arburst), .s_axi_arvalid(s1_arvalid), .s_axi_arready(s1_arready),
        .s_axi_rid     (s1_rid), .s_axi_rdata(s1_rdata), .s_axi_rresp(s1_rresp), .s_axi_rlast(s1_rlast), .s_axi_rvalid(s1_rvalid), .s_axi_rready(s1_rready),
        .m_axi_awid    (l2_awid), .m_axi_awaddr(l2_awaddr), .m_axi_awlen(l2_awlen), .m_axi_awsize(l2_awsize), .m_axi_awburst(l2_awburst), .m_axi_awvalid(l2_awvalid), .m_axi_awready(l2_awready),
        .m_axi_wdata   (l2_wdata), .m_axi_wstrb(l2_wstrb), .m_axi_wlast(l2_wlast), .m_axi_wvalid(l2_wvalid), .m_axi_wready(l2_wready),
        .m_axi_bid     (l2_bid), .m_axi_bresp(l2_bresp), .m_axi_bvalid(l2_bvalid), .m_axi_bready(l2_bready),
        .m_axi_arid    (l2_arid), .m_axi_araddr(l2_araddr), .m_axi_arlen(l2_arlen), .m_axi_arsize(l2_arsize), .m_axi_arburst(l2_arburst), .m_axi_arvalid(l2_arvalid), .m_axi_arready(l2_arready),
        .m_axi_rid     (l2_rid), .m_axi_rdata(l2_rdata), .m_axi_rresp(l2_rresp), .m_axi_rlast(l2_rlast), .m_axi_rvalid(l2_rvalid), .m_axi_rready(l2_rready),
        .flush_req     (l2_flush_req),
        .flush_inv     (l2_flush_inv),
        .flush_busy    (l2_flush_busy),
        .stat_clr      (l2_stat_clr),
        .stat_hits     (l2_stat_hits),
        .stat_misses   (l2_stat_misses),
        .stat_wb       (l2_stat_wb)
    );

    // ---- 256B 突发 AXI4 DMA（旁路 L2）+ 2:1 AXI4 仲裁器 -> psram_axi4_to_native ----
    wire        dma_start, dma_fill_inc, dma_busy, dma_done, dma_err;
    wire [1:0]  dma_mode;
    wire [22:0] dma_src, dma_dst;
    wire [23:0] dma_len_bytes;
    wire [31:0] dma_fill_val, dma_cycles, dma_result;

    wire [3:0]  dm_awid, dm_bid, dm_arid, dm_rid;
    wire [22:0] dm_awaddr, dm_araddr;
    wire [31:0] dm_wdata, dm_rdata;
    wire [7:0]  dm_awlen, dm_arlen;
    wire [2:0]  dm_awsize, dm_arsize;
    wire [1:0]  dm_awburst, dm_bresp, dm_arburst, dm_rresp;
    wire [3:0]  dm_wstrb;
    wire        dm_awvalid, dm_awready, dm_wvalid, dm_wready, dm_wlast, dm_bvalid, dm_bready;
    wire        dm_arvalid, dm_arready, dm_rvalid, dm_rready, dm_rlast;

    axi4_psram_dma #(
        .ADDR_WIDTH (23),
        .ID_WIDTH   (4)
    ) u_psram_dma (
        .clk           (soc_clk),
        .rst_n         (soc_rst_n),
        .cfg_start     (dma_start),
        .cfg_mode      (dma_mode),
        .cfg_fill_inc  (dma_fill_inc),
        .cfg_src       (dma_src),
        .cfg_dst       (dma_dst),
        .cfg_len_bytes (dma_len_bytes),
        .cfg_fill_val  (dma_fill_val),
        .dma_busy      (dma_busy),
        .dma_done      (dma_done),
        .dma_err       (dma_err),
        .dma_cycles    (dma_cycles),
        .dma_result    (dma_result),
        .m_axi_awid    (dm_awid), .m_axi_awaddr(dm_awaddr), .m_axi_awlen(dm_awlen), .m_axi_awsize(dm_awsize), .m_axi_awburst(dm_awburst), .m_axi_awvalid(dm_awvalid), .m_axi_awready(dm_awready),
        .m_axi_wdata   (dm_wdata), .m_axi_wstrb(dm_wstrb), .m_axi_wlast(dm_wlast), .m_axi_wvalid(dm_wvalid), .m_axi_wready(dm_wready),
        .m_axi_bid     (dm_bid), .m_axi_bresp(dm_bresp), .m_axi_bvalid(dm_bvalid), .m_axi_bready(dm_bready),
        .m_axi_arid    (dm_arid), .m_axi_araddr(dm_araddr), .m_axi_arlen(dm_arlen), .m_axi_arsize(dm_arsize), .m_axi_arburst(dm_arburst), .m_axi_arvalid(dm_arvalid), .m_axi_arready(dm_arready),
        .m_axi_rid     (dm_rid), .m_axi_rdata(dm_rdata), .m_axi_rresp(dm_rresp), .m_axi_rlast(dm_rlast), .m_axi_rvalid(dm_rvalid), .m_axi_rready(dm_rready)
    );

    wire [3:0]  pm_awid, pm_bid, pm_arid, pm_rid;
    wire [22:0] pm_awaddr, pm_araddr;
    wire [31:0] pm_wdata, pm_rdata;
    wire [7:0]  pm_awlen, pm_arlen;
    wire [2:0]  pm_awsize, pm_arsize;
    wire [1:0]  pm_awburst, pm_bresp, pm_arburst, pm_rresp;
    wire [3:0]  pm_wstrb;
    wire        pm_awvalid, pm_awready, pm_wvalid, pm_wready, pm_wlast, pm_bvalid, pm_bready;
    wire        pm_arvalid, pm_arready, pm_rvalid, pm_rready, pm_rlast;

    axi4_psram_arb #(
        .ADDR_WIDTH (23),
        .ID_WIDTH   (4)
    ) u_psram_arb (
        .clk        (soc_clk),
        .rst_n      (soc_rst_n),
        .m0_awid    (l2_awid), .m0_awaddr(l2_awaddr), .m0_awlen(l2_awlen), .m0_awsize(l2_awsize), .m0_awburst(l2_awburst), .m0_awvalid(l2_awvalid), .m0_awready(l2_awready),
        .m0_wdata   (l2_wdata), .m0_wstrb(l2_wstrb), .m0_wlast(l2_wlast), .m0_wvalid(l2_wvalid), .m0_wready(l2_wready),
        .m0_bid     (l2_bid), .m0_bresp(l2_bresp), .m0_bvalid(l2_bvalid), .m0_bready(l2_bready),
        .m0_arid    (l2_arid), .m0_araddr(l2_araddr), .m0_arlen(l2_arlen), .m0_arsize(l2_arsize), .m0_arburst(l2_arburst), .m0_arvalid(l2_arvalid), .m0_arready(l2_arready),
        .m0_rid     (l2_rid), .m0_rdata(l2_rdata), .m0_rresp(l2_rresp), .m0_rlast(l2_rlast), .m0_rvalid(l2_rvalid), .m0_rready(l2_rready),
        .m1_awid    (dm_awid), .m1_awaddr(dm_awaddr), .m1_awlen(dm_awlen), .m1_awsize(dm_awsize), .m1_awburst(dm_awburst), .m1_awvalid(dm_awvalid), .m1_awready(dm_awready),
        .m1_wdata   (dm_wdata), .m1_wstrb(dm_wstrb), .m1_wlast(dm_wlast), .m1_wvalid(dm_wvalid), .m1_wready(dm_wready),
        .m1_bid     (dm_bid), .m1_bresp(dm_bresp), .m1_bvalid(dm_bvalid), .m1_bready(dm_bready),
        .m1_arid    (dm_arid), .m1_araddr(dm_araddr), .m1_arlen(dm_arlen), .m1_arsize(dm_arsize), .m1_arburst(dm_arburst), .m1_arvalid(dm_arvalid), .m1_arready(dm_arready),
        .m1_rid     (dm_rid), .m1_rdata(dm_rdata), .m1_rresp(dm_rresp), .m1_rlast(dm_rlast), .m1_rvalid(dm_rvalid), .m1_rready(dm_rready),
        .s_awid     (pm_awid), .s_awaddr(pm_awaddr), .s_awlen(pm_awlen), .s_awsize(pm_awsize), .s_awburst(pm_awburst), .s_awvalid(pm_awvalid), .s_awready(pm_awready),
        .s_wdata    (pm_wdata), .s_wstrb(pm_wstrb), .s_wlast(pm_wlast), .s_wvalid(pm_wvalid), .s_wready(pm_wready),
        .s_bid      (pm_bid), .s_bresp(pm_bresp), .s_bvalid(pm_bvalid), .s_bready(pm_bready),
        .s_arid     (pm_arid), .s_araddr(pm_araddr), .s_arlen(pm_arlen), .s_arsize(pm_arsize), .s_arburst(pm_arburst), .s_arvalid(pm_arvalid), .s_arready(pm_arready),
        .s_rid      (pm_rid), .s_rdata(pm_rdata), .s_rresp(pm_rresp), .s_rlast(pm_rlast), .s_rvalid(pm_rvalid), .s_rready(pm_rready)
    );

    wire             axi_init_done;
    wire [22:0]      s_wr_addr, s_rd_addr;
    wire [LEN_W-1:0] s_wr_len,  s_rd_len;
    wire [31:0]      s_wr_data, s_rd_data;
    wire             s_wr_valid, s_wr_ready, s_wr_done, s_wr_err;
    wire             s_rd_req,   s_rd_accept, s_rd_valid, s_rd_ready, s_rd_err;

    psram_axi4_to_native #(
        .DATA_WIDTH        (32),
        .ADDR_WIDTH        (23),
        .USER_ADDR_LIMIT   (USER_ADDR_LIMIT),
        .ID_WIDTH          (4),
        .BURST_BYTES       (BURST_BYTES),
        .EN_HAZARD_BARRIER (1)
    ) u_axi4_to_native (
        .clk       (soc_clk),
        .rst_n     (soc_rst_n),
        .awid      (pm_awid), .awaddr(pm_awaddr), .awlen(pm_awlen), .awsize(pm_awsize), .awburst(pm_awburst), .awvalid(pm_awvalid), .awready(pm_awready),
        .wdata     (pm_wdata), .wstrb(pm_wstrb), .wlast(pm_wlast), .wvalid(pm_wvalid), .wready(pm_wready),
        .bid       (pm_bid), .bresp(pm_bresp), .bvalid(pm_bvalid), .bready(pm_bready),
        .arid      (pm_arid), .araddr(pm_araddr), .arlen(pm_arlen), .arsize(pm_arsize), .arburst(pm_arburst), .arvalid(pm_arvalid), .arready(pm_arready),
        .rid       (pm_rid), .rdata(pm_rdata), .rresp(pm_rresp), .rlast(pm_rlast), .rvalid(pm_rvalid), .rready(pm_rready),
        .init_done (axi_init_done),
        .wr_addr   (s_wr_addr), .wr_len(s_wr_len), .wr_data(s_wr_data), .wr_valid(s_wr_valid), .wr_ready(s_wr_ready), .wr_done(s_wr_done), .wr_err(s_wr_err),
        .rd_addr   (s_rd_addr), .rd_len(s_rd_len), .rd_req(s_rd_req), .rd_accept(s_rd_accept), .rd_data(s_rd_data), .rd_valid(s_rd_valid), .rd_ready(s_rd_ready), .rd_err(s_rd_err)
    );

    wire [1:0] soc_led;
    wire       cal_pass_w;
    wire [7:0] dbg_info;

    // VexiiRiscv Non-Cacheable IO 经 axi4_io_demux 分发至 PLIC / UART16550A / CLINT / SoC MMIO
    assign s2_awready = 1'b1; assign s2_wready = 1'b1;
    assign s2_bid = 4'd0; assign s2_bresp = 2'b10; assign s2_bvalid = 1'b0;
    assign s2_arready = 1'b1;
    assign s2_rid = 4'd0; assign s2_rdata = 32'd0; assign s2_rresp = 2'b10; assign s2_rlast = 1'b1; assign s2_rvalid = 1'b0;

    wire [31:0] p0_awaddr, p0_wdata, p0_araddr, p0_rdata;
    wire [7:0]  p0_awlen, p0_arlen; wire [2:0] p0_awsize, p0_arsize;
    wire [1:0]  p0_awburst, p0_bresp, p0_arburst, p0_rresp; wire [3:0] p0_wstrb;
    wire        p0_awvalid, p0_awready, p0_wvalid, p0_wready, p0_wlast, p0_bvalid, p0_bready;
    wire        p0_arvalid, p0_arready, p0_rvalid, p0_rready, p0_rlast;

    wire [31:0] p1_awaddr, p1_wdata, p1_araddr, p1_rdata;
    wire [7:0]  p1_awlen, p1_arlen; wire [2:0] p1_awsize, p1_arsize;
    wire [1:0]  p1_awburst, p1_bresp, p1_arburst, p1_rresp; wire [3:0] p1_wstrb;
    wire        p1_awvalid, p1_awready, p1_wvalid, p1_wready, p1_wlast, p1_bvalid, p1_bready;
    wire        p1_arvalid, p1_arready, p1_rvalid, p1_rready, p1_rlast;

    wire [31:0] p2_awaddr, p2_wdata, p2_araddr, p2_rdata;
    wire [7:0]  p2_awlen, p2_arlen; wire [2:0] p2_awsize, p2_arsize;
    wire [1:0]  p2_awburst, p2_bresp, p2_arburst, p2_rresp; wire [3:0] p2_wstrb;
    wire        p2_awvalid, p2_awready, p2_wvalid, p2_wready, p2_wlast, p2_bvalid, p2_bready;
    wire        p2_arvalid, p2_arready, p2_rvalid, p2_rready, p2_rlast;

    wire [31:0] p3_awaddr, p3_wdata, p3_araddr, p3_rdata;
    wire [7:0]  p3_awlen, p3_arlen; wire [2:0] p3_awsize, p3_arsize;
    wire [1:0]  p3_awburst, p3_bresp, p3_arburst, p3_rresp; wire [3:0] p3_wstrb;
    wire        p3_awvalid, p3_awready, p3_wvalid, p3_wready, p3_wlast, p3_bvalid, p3_bready;
    wire        p3_arvalid, p3_arready, p3_rvalid, p3_rready, p3_rlast;

    axi4_io_demux u_io_demux (
        .clk(soc_clk), .rst_n(soc_rst_n),
        .m_awaddr(io_awaddr), .m_awlen(io_awlen), .m_awsize(io_awsize), .m_awburst(io_awburst), .m_awvalid(io_awvalid), .m_awready(io_awready),
        .m_wdata(io_wdata), .m_wstrb(io_wstrb), .m_wlast(io_wlast), .m_wvalid(io_wvalid), .m_wready(io_wready),
        .m_bresp(io_bresp), .m_bvalid(io_bvalid), .m_bready(io_bready),
        .m_araddr(io_araddr), .m_arlen(io_arlen), .m_arsize(io_arsize), .m_arburst(io_arburst), .m_arvalid(io_arvalid), .m_arready(io_arready),
        .m_rdata(io_rdata), .m_rresp(io_rresp), .m_rlast(io_rlast), .m_rvalid(io_rvalid), .m_rready(io_rready),

        .s0_awaddr(p0_awaddr), .s0_awlen(p0_awlen), .s0_awsize(p0_awsize), .s0_awburst(p0_awburst), .s0_awvalid(p0_awvalid), .s0_awready(p0_awready),
        .s0_wdata(p0_wdata), .s0_wstrb(p0_wstrb), .s0_wlast(p0_wlast), .s0_wvalid(p0_wvalid), .s0_wready(p0_wready),
        .s0_bresp(p0_bresp), .s0_bvalid(p0_bvalid), .s0_bready(p0_bready),
        .s0_araddr(p0_araddr), .s0_arlen(p0_arlen), .s0_arsize(p0_arsize), .s0_arburst(p0_arburst), .s0_arvalid(p0_arvalid), .s0_arready(p0_arready),
        .s0_rdata(p0_rdata), .s0_rresp(p0_rresp), .s0_rlast(p0_rlast), .s0_rvalid(p0_rvalid), .s0_rready(p0_rready),

        .s1_awaddr(p1_awaddr), .s1_awlen(p1_awlen), .s1_awsize(p1_awsize), .s1_awburst(p1_awburst), .s1_awvalid(p1_awvalid), .s1_awready(p1_awready),
        .s1_wdata(p1_wdata), .s1_wstrb(p1_wstrb), .s1_wlast(p1_wlast), .s1_wvalid(p1_wvalid), .s1_wready(p1_wready),
        .s1_bresp(p1_bresp), .s1_bvalid(p1_bvalid), .s1_bready(p1_bready),
        .s1_araddr(p1_araddr), .s1_arlen(p1_arlen), .s1_arsize(p1_arsize), .s1_arburst(p1_arburst), .s1_arvalid(p1_arvalid), .s1_arready(p1_arready),
        .s1_rdata(p1_rdata), .s1_rresp(p1_rresp), .s1_rlast(p1_rlast), .s1_rvalid(p1_rvalid), .s1_rready(p1_rready),

        .s2_awaddr(p2_awaddr), .s2_awlen(p2_awlen), .s2_awsize(p2_awsize), .s2_awburst(p2_awburst), .s2_awvalid(p2_awvalid), .s2_awready(p2_awready),
        .s2_wdata(p2_wdata), .s2_wstrb(p2_wstrb), .s2_wlast(p2_wlast), .s2_wvalid(p2_wvalid), .s2_wready(p2_wready),
        .s2_bresp(p2_bresp), .s2_bvalid(p2_bvalid), .s2_bready(p2_bready),
        .s2_araddr(p2_araddr), .s2_arlen(p2_arlen), .s2_arsize(p2_arsize), .s2_arburst(p2_arburst), .s2_arvalid(p2_arvalid), .s2_arready(p2_arready),
        .s2_rdata(p2_rdata), .s2_rresp(p2_rresp), .s2_rlast(p2_rlast), .s2_rvalid(p2_rvalid), .s2_rready(p2_rready),

        .s3_awaddr(p3_awaddr), .s3_awlen(p3_awlen), .s3_awsize(p3_awsize), .s3_awburst(p3_awburst), .s3_awvalid(p3_awvalid), .s3_awready(p3_awready),
        .s3_wdata(p3_wdata), .s3_wstrb(p3_wstrb), .s3_wlast(p3_wlast), .s3_wvalid(p3_wvalid), .s3_wready(p3_wready),
        .s3_bresp(p3_bresp), .s3_bvalid(p3_bvalid), .s3_bready(p3_bready),
        .s3_araddr(p3_araddr), .s3_arlen(p3_arlen), .s3_arsize(p3_arsize), .s3_arburst(p3_arburst), .s3_arvalid(p3_arvalid), .s3_arready(p3_arready),
        .s3_rdata(p3_rdata), .s3_rresp(p3_rresp), .s3_rlast(p3_rlast), .s3_rvalid(p3_rvalid), .s3_rready(p3_rready)
    );

    axi4_plic #(.ID_WIDTH(4)) u_plic (
        .clk(soc_clk), .rst_n(soc_rst_n),
        .s_axi_awid(4'd0), .s_axi_awaddr(p0_awaddr), .s_axi_awlen(p0_awlen), .s_axi_awsize(p0_awsize), .s_axi_awburst(p0_awburst), .s_axi_awvalid(p0_awvalid), .s_axi_awready(p0_awready),
        .s_axi_wdata(p0_wdata), .s_axi_wstrb(p0_wstrb), .s_axi_wlast(p0_wlast), .s_axi_wvalid(p0_wvalid), .s_axi_wready(p0_wready),
        .s_axi_bid(), .s_axi_bresp(p0_bresp), .s_axi_bvalid(p0_bvalid), .s_axi_bready(p0_bready),
        .s_axi_arid(4'd0), .s_axi_araddr(p0_araddr), .s_axi_arlen(p0_arlen), .s_axi_arsize(p0_arsize), .s_axi_arburst(p0_arburst), .s_axi_arvalid(p0_arvalid), .s_axi_arready(p0_arready),
        .s_axi_rid(), .s_axi_rdata(p0_rdata), .s_axi_rresp(p0_rresp), .s_axi_rlast(p0_rlast), .s_axi_rvalid(p0_rvalid), .s_axi_rready(p0_rready),
        .irq_src({3'b000, uart16550_irq}),
        .meip_o(plic_meip),
        .seip_o(plic_seip)
    );

    axi4_uart16550 #(
        .ID_WIDTH      (4),
        .CLK_FREQ      (SOC_CLK_HZ),
        .BAUD_RATE     (UART_BAUD),
        .TX_FIFO_DEPTH (64),
        .RX_FIFO_DEPTH (64)
    ) u_uart16550 (
        .clk(soc_clk), .rst_n(soc_rst_n),
        .s_axi_awid(4'd0), .s_axi_awaddr(p1_awaddr), .s_axi_awlen(p1_awlen), .s_axi_awsize(p1_awsize), .s_axi_awburst(p1_awburst), .s_axi_awvalid(p1_awvalid), .s_axi_awready(p1_awready),
        .s_axi_wdata(p1_wdata), .s_axi_wstrb(p1_wstrb), .s_axi_wlast(p1_wlast), .s_axi_wvalid(p1_wvalid), .s_axi_wready(p1_wready),
        .s_axi_bid(), .s_axi_bresp(p1_bresp), .s_axi_bvalid(p1_bvalid), .s_axi_bready(p1_bready),
        .s_axi_arid(4'd0), .s_axi_araddr(p1_araddr), .s_axi_arlen(p1_arlen), .s_axi_arsize(p1_arsize), .s_axi_arburst(p1_arburst), .s_axi_arvalid(p1_arvalid), .s_axi_arready(p1_arready),
        .s_axi_rid(), .s_axi_rdata(p1_rdata), .s_axi_rresp(p1_rresp), .s_axi_rlast(p1_rlast), .s_axi_rvalid(p1_rvalid), .s_axi_rready(p1_rready),
        .uart_rx(uart_rx),
        .uart_tx(uart_tx),
        .irq_o(uart16550_irq)
    );

    axi4_clint #(
        .ID_WIDTH    (4),
        .CLK_FREQ    (SOC_CLK_HZ),
        .TIMEBASE_HZ (1_000_000)
    ) u_clint (
        .clk(soc_clk), .rst_n(soc_rst_n),
        .s_axi_awid(4'd0), .s_axi_awaddr(p2_awaddr), .s_axi_awlen(p2_awlen), .s_axi_awsize(p2_awsize), .s_axi_awburst(p2_awburst), .s_axi_awvalid(p2_awvalid), .s_axi_awready(p2_awready),
        .s_axi_wdata(p2_wdata), .s_axi_wstrb(p2_wstrb), .s_axi_wlast(p2_wlast), .s_axi_wvalid(p2_wvalid), .s_axi_wready(p2_wready),
        .s_axi_bid(), .s_axi_bresp(p2_bresp), .s_axi_bvalid(p2_bvalid), .s_axi_bready(p2_bready),
        .s_axi_arid(4'd0), .s_axi_araddr(p2_araddr), .s_axi_arlen(p2_arlen), .s_axi_arsize(p2_arsize), .s_axi_arburst(p2_arburst), .s_axi_arvalid(p2_arvalid), .s_axi_arready(p2_arready),
        .s_axi_rid(), .s_axi_rdata(p2_rdata), .s_axi_rresp(p2_rresp), .s_axi_rlast(p2_rlast), .s_axi_rvalid(p2_rvalid), .s_axi_rready(p2_rready),
        .rdtime_o(clint_rdtime),
        .mtip_o(clint_mtip),
        .msip_o(clint_msip)
    );

    axi4_mmio_regs #(
        .ID_WIDTH  (4),
        .CLK_FREQ  (SOC_CLK_HZ),
        .BAUD_RATE (UART_BAUD)
    ) u_mmio (
        .clk               (soc_clk),
        .rst_n             (soc_rst_n),
        .s_axi_awid        (4'd0), .s_axi_awaddr(p3_awaddr), .s_axi_awlen(p3_awlen), .s_axi_awsize(p3_awsize), .s_axi_awburst(p3_awburst), .s_axi_awvalid(p3_awvalid), .s_axi_awready(p3_awready),
        .s_axi_wdata       (p3_wdata), .s_axi_wstrb(p3_wstrb), .s_axi_wlast(p3_wlast), .s_axi_wvalid(p3_wvalid), .s_axi_wready(p3_wready),
        .s_axi_bid         (), .s_axi_bresp(p3_bresp), .s_axi_bvalid(p3_bvalid), .s_axi_bready(p3_bready),
        .s_axi_arid        (4'd0), .s_axi_araddr(p3_araddr), .s_axi_arlen(p3_arlen), .s_axi_arsize(p3_arsize), .s_axi_arburst(p3_arburst), .s_axi_arvalid(p3_arvalid), .s_axi_arready(p3_arready),
        .s_axi_rid         (), .s_axi_rdata(p3_rdata), .s_axi_rresp(p3_rresp), .s_axi_rlast(p3_rlast), .s_axi_rvalid(p3_rvalid), .s_axi_rready(p3_rready),
        .psram_init_done   (axi_init_done),
        .psram_cal_pass_raw(cal_pass_w),
        .psram_dbg_info_raw(dbg_info),
        .uart_rx           (1'b1),
        .uart_tx           (),
        .led               (soc_led),
        .l2_flush_req      (l2_flush_req),
        .l2_flush_inv      (l2_flush_inv),
        .l2_flush_busy     (l2_flush_busy),
        .l2_stat_clr       (l2_stat_clr),
        .l2_stat_hits      (l2_stat_hits),
        .l2_stat_misses    (l2_stat_misses),
        .l2_stat_wb        (l2_stat_wb),
        .dma_start         (dma_start),
        .dma_mode          (dma_mode),
        .dma_fill_inc      (dma_fill_inc),
        .dma_src           (dma_src),
        .dma_dst           (dma_dst),
        .dma_len_bytes     (dma_len_bytes),
        .dma_fill_val      (dma_fill_val),
        .dma_busy          (dma_busy),
        .dma_done          (dma_done),
        .dma_err           (dma_err),
        .dma_cycles        (dma_cycles),
        .dma_result        (dma_result),
        .sim_ctrl_wr       (),
        .sim_ctrl_data     ()
    );

    //================== 5. 可插拔 Native CDC 桥 (100 MHz soc_clk <-> 131.25 MHz psram_clk) ==================
    wire             use_soc;
    wire [22:0]      cdc_wr_addr, cdc_rd_addr;
    wire [LEN_W-1:0] cdc_wr_len,  cdc_rd_len;
    wire [31:0]      cdc_wr_data;
    wire             cdc_wr_valid, cdc_rd_req, cdc_rd_ready;
    wire             core_wr_ready, core_wr_done, core_wr_err;
    wire             core_rd_accept, core_rd_valid, core_rd_err;
    wire [31:0]      core_rd_data;

    psram_native_cdc #(
        .DW          (32),
        .AW          (23),
        .BURST_BYTES (BURST_BYTES)
    ) u_native_cdc (
        .sys_clk     (soc_clk),
        .sys_rst_n   (soc_rst_n),
        .s_wr_addr   (s_wr_addr), .s_wr_len(s_wr_len), .s_wr_data(s_wr_data),
        .s_wr_valid  (s_wr_valid), .s_wr_ready(s_wr_ready), .s_wr_done(s_wr_done), .s_wr_err(s_wr_err),
        .s_rd_addr   (s_rd_addr), .s_rd_len(s_rd_len), .s_rd_req(s_rd_req), .s_rd_accept(s_rd_accept),
        .s_rd_data   (s_rd_data), .s_rd_valid(s_rd_valid), .s_rd_ready(s_rd_ready), .s_rd_err(s_rd_err),
        .s_init_done (axi_init_done),
        .ram_clk     (psram_clk),
        .ram_rst_n   (psram_rst_n),
        .m_wr_addr   (cdc_wr_addr), .m_wr_len(cdc_wr_len), .m_wr_data(cdc_wr_data),
        .m_wr_valid  (cdc_wr_valid), .m_wr_ready(core_wr_ready && use_soc),
        .m_wr_done   (core_wr_done && use_soc), .m_wr_err(core_wr_err),
        .m_rd_addr   (cdc_rd_addr), .m_rd_len(cdc_rd_len), .m_rd_req(cdc_rd_req),
        .m_rd_accept (core_rd_accept && use_soc), .m_rd_data(core_rd_data),
        .m_rd_valid  (core_rd_valid && use_soc), .m_rd_ready(cdc_rd_ready), .m_rd_err(core_rd_err),
        .m_init_done (use_soc)
    );

    //================== 6. 131.25 MHz 黄金 PSRAM Core + DDR PHY + 上电动态调相/自测 ==================
    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire        init_done, core_cal_pass, wr_full_core;

    wire [22:0]      wr_addr, rd_addr;
    wire [LEN_W-1:0] wr_len,  rd_len;
    wire [31:0]      wr_data;
    wire             wr_valid, rd_req, rd_ready;

    reg  [22:0]      st_wr_addr, st_rd_addr;
    reg  [LEN_W-1:0] st_wr_len,  st_rd_len;
    reg  [31:0]      st_wr_data;
    reg              st_wr_valid, st_rd_req, st_rd_ready;

    psram_ctrl_core #(
        .DW              (32),
        .AW              (23),
        .BURST_BYTES     (BURST_BYTES),
        .CLK_FREQ_MHZ    (PSRAM_CLK_MHZ),
        .CLK_FREQ_HZ     (PSRAM_CLK_HZ),
        .INIT_US         (INIT_US),
        .EN_ACCEPT_ORDER (1)
    ) u_core (
        .clk(psram_clk), .rst_n(psram_rst_n),
        .wr_addr(wr_addr), .wr_len(wr_len), .wr_data(wr_data), .wr_valid(wr_valid), .wr_ready(core_wr_ready),
        .rd_addr(rd_addr), .rd_len(rd_len), .rd_req(rd_req), .rd_accept(core_rd_accept),
        .rd_data(core_rd_data), .rd_valid(core_rd_valid), .rd_ready(rd_ready),
        .init_done(init_done), .cal_pass(core_cal_pass), .dbg_info(dbg_info),
        .wr_full(wr_full_core), .rd_busy(),
        .wr_done(core_wr_done), .wr_err(core_wr_err), .rd_err(core_rd_err),
        .o_txn_req(txn_req), .o_txn_wr(txn_wr), .o_txn_cmd(txn_cmd),
        .o_txn_addr(txn_addr), .o_txn_len(txn_len),
        .i_txn_gnt(txn_gnt), .i_txn_done(txn_done), .i_txn_err(txn_err),
        .o_txn_qcmd(txn_qcmd),
        .o_wbyte(wbyte), .o_wbyte_valid(wbyte_valid), .i_wbyte_ready(wbyte_ready),
        .i_rbyte(rbyte), .i_rbyte_valid(rbyte_valid), .o_rbyte_ready(rbyte_ready),
        .o_qpi_mode(qpi_mode)
    );

    psram_phy_ddr #(
        .CLK_FREQ_MHZ (PSRAM_CLK_MHZ),
        .CLK_FREQ_HZ  (PSRAM_CLK_HZ),
        .TCEM_US      (TCEM_US),
        .TCPH_NS      (TCPH_NS),
        .TCHD_NS      (TCHD_NS),
        .PAGE_BYTES   (PAGE_BYTES)
    ) u_phy (
        .clk(psram_clk), .rx_clk(psram_rx_clk), .rst_n(psram_rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(psram_csn), .sclk(psram_sclk), .io(psram_io)
    );

    localparam integer NBURST     = 8;
    localparam integer CAL_NBURST = 4;
    localparam integer CAL_PTS    = 56;
    localparam [4:0] B_IDLE=5'd0, B_CAL_WR=5'd1, B_CAL_WWAIT=5'd2, B_CAL_WDRAIN=5'd3,
                     B_CAL_RD=5'd4, B_CAL_RWAIT=5'd5, B_CAL_CHK=5'd6, B_CAL_STEP=5'd7,
                     B_CAL_PSWAIT=5'd8, B_CAL_SCAN=5'd9, B_CAL_APPLY=5'd10, B_CAL_APWAIT=5'd11,
                     B_CAL_VFY_RD=5'd12, B_CAL_VFY_RW=5'd13, B_CAL_VFY_CK=5'd14,
                     B_ST_WR=5'd15, B_ST_WWAIT=5'd16, B_ST_RD=5'd17, B_ST_RWAIT=5'd18,
                     B_ST_CHK=5'd19, B_DONE=5'd20, B_FAIL=5'd21;

    wire boot_fail;

    generate
        if ((USE_DYN_CAL != 0) || (ENABLE_SELFTEST != 0)) begin : g_boot_fsm
            reg [4:0]  bst;
            reg [2:0]  burst_r, beat_r;
            reg [5:0]  cal_pt;
            reg [55:0] cal_pass_map;
            reg        cal_pt_ok;
            reg [9:0]  ps_rem;
            reg [6:0]  scan_i;
            reg [5:0]  cur_len, cur_start, best_len, best_start, center_pt;
            reg        cal_pass_r;
            (* max_fanout = 32 *) reg use_soc_r;

            assign cal_pass_w = cal_pass_r;
            assign use_soc    = use_soc_r;
            assign boot_fail  = (bst == B_FAIL);

            assign wr_addr  = use_soc ? cdc_wr_addr  : st_wr_addr;
            assign wr_len   = use_soc ? cdc_wr_len   : st_wr_len;
            assign wr_data  = use_soc ? cdc_wr_data  : st_wr_data;
            assign wr_valid = use_soc ? cdc_wr_valid : st_wr_valid;
            assign rd_addr  = use_soc ? cdc_rd_addr  : st_rd_addr;
            assign rd_len   = use_soc ? cdc_rd_len   : st_rd_len;
            assign rd_req   = use_soc ? cdc_rd_req   : st_rd_req;
            assign rd_ready = use_soc ? cdc_rd_ready : st_rd_ready;

            function [31:0] exp_word(input [7:0] seed, input [2:0] b);
                reg [7:0] s;
                begin
                    s = seed + {5'd0, b};
                    exp_word = {s, ~s, s, ~s};
                end
            endfunction

            function [31:0] cal_word(input [2:0] br, input [2:0] bt);
                reg [7:0] t;
                begin
                    t = {br[1:0], bt, 3'b101};
                    case (bt)
                        3'd0: cal_word = 32'h55AA_33CC ^ {4{t}};
                        3'd1: cal_word = 32'hAA55_CC33 ^ {4{t}};
                        3'd2: cal_word = 32'h00FF_0F0F ^ {t, ~t, t, ~t};
                        3'd3: cal_word = 32'hFF00_F0F0 ^ {~t, t, ~t, t};
                        3'd4: cal_word = 32'hA55A_5AA5;
                        3'd5: cal_word = 32'h5AA5_A55A;
                        3'd6: cal_word = 32'h0123_4567 ^ {4{br, 5'h15}};
                        default: cal_word = 32'hFEDC_BA98 ^ {4{br, 5'h0A}};
                    endcase
                end
            endfunction

            wire [7:0] seed_i   = 8'hA0 + {5'd0, burst_r};
            wire [5:0] scan_idx = (scan_i >= 7'd56) ? (scan_i - 7'd56) : scan_i[5:0];
            wire [6:0] ctr_raw  = {1'b0, best_start} + {2'b00, best_len[5:1]};
            wire [5:0] ctr_mod  = (ctr_raw >= 7'd56) ? (ctr_raw - 7'd56) : ctr_raw[5:0];

            always @(posedge psram_clk or negedge psram_rst_n) begin
                if (!psram_rst_n) begin
                    bst <= B_IDLE; burst_r <= 3'd0; beat_r <= 3'd0;
                    st_wr_addr <= 23'd0; st_rd_addr <= 23'd0;
                    st_wr_len <= 32; st_rd_len <= 32;
                    st_wr_valid <= 1'b0; st_wr_data <= 32'd0;
                    st_rd_req <= 1'b0; st_rd_ready <= 1'b0;
                    ps_en_r <= 1'b0; ps_incdec_r <= 1'b1;
                    cal_pt <= 6'd0; cal_pass_map <= 56'd0; cal_pt_ok <= 1'b1;
                    ps_rem <= 10'd0; scan_i <= 7'd0;
                    cur_len <= 6'd0; cur_start <= 6'd0;
                    best_len <= 6'd0; best_start <= 6'd0; center_pt <= 6'd0;
                    cal_pass_r <= (USE_DYN_CAL == 0);
                    use_soc_r  <= 1'b0;
                end else begin
                    ps_en_r <= 1'b0;
                    case (bst)
                        B_IDLE: if (init_done) begin
                            burst_r <= 3'd0;
                            if (USE_DYN_CAL != 0)          bst <= B_CAL_WR;
                            else if (ENABLE_SELFTEST != 0) bst <= B_ST_WR;
                            else begin bst <= B_DONE; use_soc_r <= 1'b1; end
                        end
                        B_CAL_WR: begin
                            st_wr_addr <= RESV_CAL_BASE + {15'd0, burst_r, 5'd0};
                            st_wr_len <= 32; st_wr_valid <= 1'b1;
                            st_wr_data <= cal_word(burst_r, 3'd0);
                            beat_r <= 3'd0; bst <= B_CAL_WWAIT;
                        end
                        B_CAL_WWAIT: if (core_wr_ready) begin
                            if (beat_r == 3'd7) begin
                                st_wr_valid <= 1'b0;
                                if (burst_r == CAL_NBURST - 1) begin burst_r <= 3'd0; bst <= B_CAL_WDRAIN; end
                                else begin burst_r <= burst_r + 3'd1; bst <= B_CAL_WR; end
                            end else begin
                                beat_r <= beat_r + 3'd1;
                                st_wr_data <= cal_word(burst_r, beat_r + 3'd1);
                            end
                        end
                        B_CAL_WDRAIN: if (!wr_full_core) begin
                            cal_pt <= 6'd0; cal_pass_map <= 56'd0; cal_pt_ok <= 1'b1;
                            burst_r <= 3'd0; bst <= B_CAL_RD;
                        end
                        B_CAL_RD: begin
                            st_rd_addr <= RESV_CAL_BASE + {15'd0, burst_r, 5'd0};
                            st_rd_len <= 32; st_rd_req <= 1'b1; st_rd_ready <= 1'b1;
                            beat_r <= 3'd0; bst <= B_CAL_RWAIT;
                        end
                        B_CAL_RWAIT: if (core_rd_accept) begin st_rd_req <= 1'b0; bst <= B_CAL_CHK; end
                        B_CAL_CHK: if (core_rd_valid) begin
                            if (core_rd_data !== cal_word(burst_r, beat_r)) cal_pt_ok <= 1'b0;
                            if (beat_r == 3'd7) begin
                                if (burst_r == CAL_NBURST - 1) begin
                                    st_rd_ready <= 1'b0;
                                    cal_pass_map[cal_pt] <= cal_pt_ok && (core_rd_data === cal_word(burst_r, beat_r));
                                    ps_rem <= MMCM_DIV_F[9:0];
                                    bst <= B_CAL_STEP;
                                end else begin burst_r <= burst_r + 3'd1; bst <= B_CAL_RD; end
                            end else beat_r <= beat_r + 3'd1;
                        end
                        B_CAL_STEP: begin
                            if (ps_rem != 10'd0) begin
                                ps_en_r <= 1'b1; ps_incdec_r <= 1'b1; ps_rem <= ps_rem - 10'd1; bst <= B_CAL_PSWAIT;
                            end else if (cal_pt == CAL_PTS - 1) begin
                                scan_i <= 7'd0; cur_len <= 6'd0; cur_start <= 6'd0;
                                best_len <= 6'd0; best_start <= 6'd0; bst <= B_CAL_SCAN;
                            end else begin
                                cal_pt <= cal_pt + 6'd1; cal_pt_ok <= 1'b1; burst_r <= 3'd0; bst <= B_CAL_RD;
                            end
                        end
                        B_CAL_PSWAIT: if (ps_done) bst <= B_CAL_STEP;
                        B_CAL_SCAN: begin
                            if (cal_pass_map[scan_idx]) begin
                                if (cur_len == 6'd0) begin
                                    cur_start <= scan_idx; cur_len <= 6'd1;
                                    if (6'd1 > best_len) begin best_len <= 6'd1; best_start <= scan_idx; end
                                end else if (cur_len < 6'd56) begin
                                    cur_len <= cur_len + 6'd1;
                                    if ((cur_len + 6'd1) > best_len) begin best_len <= cur_len + 6'd1; best_start <= cur_start; end
                                end
                            end else cur_len <= 6'd0;
                            if (scan_i == 7'd111) bst <= B_CAL_APPLY;
                            else                  scan_i <= scan_i + 7'd1;
                        end
                        B_CAL_APPLY: begin
                            if (best_len < 6'd4) begin
                                cal_pass_r <= 1'b0; bst <= B_FAIL;
                            end else if (ps_rem == 10'd0 && center_pt == 6'd0 && ctr_mod != 6'd0) begin
                                center_pt <= ctr_mod; ps_rem <= ctr_mod * MMCM_DIV_F[9:0];
                            end else if (ps_rem != 10'd0) begin
                                ps_en_r <= 1'b1; ps_incdec_r <= 1'b1; ps_rem <= ps_rem - 10'd1; bst <= B_CAL_APWAIT;
                            end else begin
                                burst_r <= 3'd0; cal_pt_ok <= 1'b1; bst <= B_CAL_VFY_RD;
                            end
                        end
                        B_CAL_APWAIT: if (ps_done) bst <= B_CAL_APPLY;
                        B_CAL_VFY_RD: begin
                            st_rd_addr <= RESV_CAL_BASE + {15'd0, burst_r, 5'd0};
                            st_rd_len <= 32; st_rd_req <= 1'b1; st_rd_ready <= 1'b1;
                            beat_r <= 3'd0; bst <= B_CAL_VFY_RW;
                        end
                        B_CAL_VFY_RW: if (core_rd_accept) begin st_rd_req <= 1'b0; bst <= B_CAL_VFY_CK; end
                        B_CAL_VFY_CK: if (core_rd_valid) begin
                            if (core_rd_data !== cal_word(burst_r, beat_r)) begin
                                st_rd_ready <= 1'b0; cal_pass_r <= 1'b0; bst <= B_FAIL;
                            end else if (beat_r == 3'd7) begin
                                if (burst_r == CAL_NBURST - 1) begin
                                    st_rd_ready <= 1'b0; cal_pass_r <= 1'b1;
                                    burst_r <= 3'd0;
                                    if (ENABLE_SELFTEST != 0) bst <= B_ST_WR;
                                    else begin bst <= B_DONE; use_soc_r <= 1'b1; end
                                end else begin burst_r <= burst_r + 3'd1; bst <= B_CAL_VFY_RD; end
                            end else beat_r <= beat_r + 3'd1;
                        end
                        B_ST_WR: begin
                            st_wr_addr <= RESV_ST_BASE + {15'd0, burst_r, 5'd0};
                            st_wr_len <= 32; st_wr_valid <= 1'b1;
                            st_wr_data <= exp_word(seed_i, 3'd0);
                            beat_r <= 3'd0; bst <= B_ST_WWAIT;
                        end
                        B_ST_WWAIT: if (core_wr_ready) begin
                            if (beat_r == 3'd7) begin
                                st_wr_valid <= 1'b0;
                                if (burst_r == NBURST - 1) begin burst_r <= 3'd0; bst <= B_ST_RD; end
                                else begin burst_r <= burst_r + 3'd1; bst <= B_ST_WR; end
                            end else begin
                                beat_r <= beat_r + 3'd1;
                                st_wr_data <= exp_word(seed_i, beat_r + 3'd1);
                            end
                        end
                        B_ST_RD: begin
                            st_rd_addr <= RESV_ST_BASE + {15'd0, burst_r, 5'd0};
                            st_rd_len <= 32; st_rd_req <= 1'b1; st_rd_ready <= 1'b1;
                            beat_r <= 3'd0; bst <= B_ST_RWAIT;
                        end
                        B_ST_RWAIT: if (core_rd_accept) begin st_rd_req <= 1'b0; bst <= B_ST_CHK; end
                        B_ST_CHK: if (core_rd_valid) begin
                            if (core_rd_data !== exp_word(seed_i, beat_r)) begin
                                st_rd_ready <= 1'b0; bst <= B_FAIL;
                            end else if (beat_r == 3'd7) begin
                                if (burst_r == NBURST - 1) begin st_rd_ready <= 1'b0; bst <= B_DONE; use_soc_r <= 1'b1; end
                                else begin burst_r <= burst_r + 3'd1; bst <= B_ST_RD; end
                            end else beat_r <= beat_r + 3'd1;
                        end
                        B_DONE:  begin bst <= B_DONE; use_soc_r <= 1'b1; end
                        B_FAIL:  bst <= B_FAIL;
                        default: bst <= B_IDLE;
                    endcase
                end
            end
        end else begin : g_no_boot_fsm
            always @* begin ps_en_r = 1'b0; ps_incdec_r = 1'b0; end
            assign cal_pass_w = core_cal_pass;
            assign use_soc    = init_done;
            assign boot_fail  = 1'b0;
            assign wr_addr = cdc_wr_addr; assign wr_len = cdc_wr_len;
            assign wr_data = cdc_wr_data; assign wr_valid = cdc_wr_valid;
            assign rd_addr = cdc_rd_addr; assign rd_len = cdc_rd_len;
            assign rd_req  = cdc_rd_req;  assign rd_ready = cdc_rd_ready;
        end
    endgenerate

    //================== 7. LED 状态输出（boot_fail 同步至 soc_clk）==================
    (* ASYNC_REG = "TRUE" *) reg boot_fail_s1, boot_fail_s2;
    reg [24:0] hb_cnt;
    always @(posedge soc_clk or negedge soc_rst_n) begin
        if (!soc_rst_n) begin
            boot_fail_s1 <= 1'b0;
            boot_fail_s2 <= 1'b0;
            hb_cnt       <= 25'd0;
        end else begin
            boot_fail_s1 <= boot_fail;
            boot_fail_s2 <= boot_fail_s1;
            hb_cnt       <= hb_cnt + 25'd1;
        end
    end

    // led[0]: SoC 跑通后心跳闪烁（若软件置位 soc_led[0] 则常亮+心跳混合）；led[1]: 校准失败或软件报错
    assign led[0] = soc_led[0] ? hb_cnt[24] : (axi_init_done & hb_cnt[22]);
    assign led[1] = boot_fail_s2 || soc_led[1];

endmodule

`default_nettype wire
