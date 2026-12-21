`timescale 1ns / 1ps
//=============================================================================================
// psram_jtag_top : 板级验证顶层 —— jtag_axi（AXI4 MASTER）直控 PSRAM
//
// 关键认知：jtag_axi IP 是 AXI4 主机（m_axi_* 端口），PC 侧 Vivado hw_manager 的 hw_axi
// 事务经 JTAG 到达该主机，直接访问 PSRAM AXI4 从机。
//=============================================================================================

module psram_jtag_top (
    input  wire        sys_clk,       // 50MHz（E15）
    output wire        psram_csn,
    output wire        psram_sclk,
    inout  wire [3:0]  psram_io,
    output wire [2:0]  led            // led0=init_done 心跳 / led1=MMCM 锁定 / led2=事务活动
);

    //------------------------------------------------------------------ MMCM：50M -> 125M
    // 注意：MULT=25/DIV=10 时 VCO=1250MHz、CLKOUT0=125MHz（不是 100MHz）。
    // 引擎/PHY 的 CLK_FREQ_MHZ 必须按真实 125MHz 传，否则 tPU=120us(<150us)、
    // tCHD=16ns(<20ns)、tCPH=40ns(<50ns) 全部不达标，该位流的板级结论不可信。
    wire clkfb, clk100_u, clk100, mmcm_locked;
    MMCME2_BASE #(
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.000),
        .CLKFBOUT_MULT_F(25.000), .DIVCLK_DIVIDE(1),
        .CLKOUT0_DIVIDE_F(10.000), .STARTUP_WAIT("FALSE")
    ) u_mmcm (
        .CLKIN1(sys_clk), .CLKFBIN(clkfb), .CLKFBOUT(clkfb), .CLKFBOUTB(),
        .CLKOUT0(clk100_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(),
        .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(mmcm_locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG u_bufg (.I(clk100_u), .O(clk100));

    reg [2:0] rst_sync;
    wire rst_n = rst_sync[2];
    always @(posedge clk100 or negedge mmcm_locked)
        if (!mmcm_locked) rst_sync <= 3'b000;
        else              rst_sync <= {rst_sync[1:0], 1'b1};

    //------------------------------------------------------------------ jtag_axi MASTER（ID 宽 1）
    wire [0:0]   m_awid, m_bid, m_arid, m_rid;
    wire [31:0]  m_awaddr, m_wdata, m_rdata;
    wire [31:0]  m_araddr;
    wire [7:0]   m_awlen, m_arlen;
    wire [2:0]   m_awsize, m_arsize;
    wire [1:0]   m_awburst, m_arburst, m_bresp, m_rresp;
    wire         m_awlock, m_awvalid, m_awready, m_wlast, m_wvalid, m_wready;
    wire         m_bvalid, m_bready, m_arvalid, m_arready, m_rlast, m_rvalid, m_rready;

    jtag_axi u_jtag_axi (
        .aclk         (clk100),
        .aresetn      (rst_n),
        .m_axi_awid   (m_awid),
        .m_axi_awaddr (m_awaddr),
        .m_axi_awlen  (m_awlen),
        .m_axi_awsize (m_awsize),
        .m_axi_awburst(m_awburst),
        .m_axi_awlock (m_awlock),
        .m_axi_awcache(),
        .m_axi_awprot (),
        .m_axi_awqos  (),
        .m_axi_awvalid(m_awvalid),
        .m_axi_awready(m_awready),
        .m_axi_wdata  (m_wdata),
        .m_axi_wstrb  (),
        .m_axi_wlast  (),
        .m_axi_wvalid (m_wvalid),
        .m_axi_wready (m_wready),
        .m_axi_bid    (m_bid),
        .m_axi_bresp  (m_bresp),
        .m_axi_bvalid (m_bvalid),
        .m_axi_bready (m_bready),
        .m_axi_arid   (m_arid),
        .m_axi_araddr (m_araddr),
        .m_axi_arlen  (m_arlen),
        .m_axi_arsize (m_arsize),
        .m_axi_arburst(m_arburst),
        .m_axi_arlock (),
        .m_axi_arcache(),
        .m_axi_arprot (),
        .m_axi_arqos  (),
        .m_axi_arvalid(m_arvalid),
        .m_axi_arready(m_arready),
        .m_axi_rid    (m_rid),
        .m_axi_rdata  (m_rdata),
        .m_axi_rresp  (m_rresp),
        .m_axi_rlast  (m_rlast),
        .m_axi_rvalid (m_rvalid),
        .m_axi_rready (m_rready)
    );

    //------------------------------------------------------------------ PSRAM AXI4 从机 + PHY
    wire         txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]   txn_cmd, wbyte, rbyte;
    wire [23:0]  txn_addr;
    wire [15:0]  txn_len;
    wire         wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;

    psram_axi4_wrap #(
        .DATA_WIDTH   (32),
        .ADDR_WIDTH   (23),
        .ID_WIDTH     (1),
        .BURST_BYTES  (32),
        .CLK_FREQ_MHZ (125)          // 真实 clk100 = 125MHz（见 MMCM 注释）
    ) u_psram (
        .clk(clk100), .rst_n(rst_n),
        .awid(m_awid), .awaddr(m_awaddr[22:0]), .awlen(m_awlen), .awsize(m_awsize), .awburst(m_awburst),
        .awvalid(m_awvalid), .awready(m_awready),
        .wdata(m_wdata), .wstrb(m_wstrb), .wlast(m_wlast), .wvalid(m_wvalid), .wready(m_wready),
        .bid(m_bid), .bresp(m_bresp), .bvalid(m_bvalid), .bready(m_bready),
        .arid(m_arid), .araddr(m_araddr[22:0]), .arlen(m_arlen), .arsize(m_arsize), .arburst(m_arburst),
        .arvalid(m_arvalid), .arready(m_arready),
        .rid(m_rid), .rdata(m_rdata), .rresp(m_rresp), .rlast(m_rlast),
        .rvalid(m_rvalid), .rready(m_rready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd), .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err), .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );

    psram_phy_ef #(
        .DATA_BYTES  (32),
        .CLK_FREQ_MHZ(125),          // 与引擎一致（tCEM 看门狗换算）
        .TCEM_US     (8)
    ) u_phy (
        .clk(clk100), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(psram_csn), .sclk(psram_sclk), .io(psram_io)
    );

endmodule
