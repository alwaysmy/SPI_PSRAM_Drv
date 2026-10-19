`timescale 1ns / 1ps
// psram_selftest_top：纯自测顶层（无 USB，MMCM 100MHz，LED 指示结果）
module psram_selftest_top (
    input  wire        sys_clk,
    output wire        psram_csn,
    output wire        psram_sclk,
    inout  wire [3:0]  psram_io,
    output wire [1:0]  led
);
    wire clkfb, clk100_u, clk100, mmcm_locked;
    MMCME2_BASE #(
        .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.000),
        .CLKFBOUT_MULT_F(20.000), .DIVCLK_DIVIDE(1),
        .CLKOUT0_DIVIDE_F(10.000), .STARTUP_WAIT("FALSE")
    ) u_mmcm (
        .CLKIN1(sys_clk), .CLKFBIN(clkfb), .CLKFBOUT(clkfb), .CLKFBOUTB(),
        .CLKOUT0(clk100_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(),
        .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(mmcm_locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG u_bufg (.I(clk100_u), .O(clk100));

    reg [19:0] por = 20'd0;
    wire por_done = (por >= 20'd500000);
    always @(posedge clk100) begin
        if (!mmcm_locked) por <= 20'd0;
        else if (!por_done) por <= por + 1'b1;
    end

    reg [1:0] rst_sync;
    wire rst_n = rst_sync[1];
    always @(posedge clk100) begin
        if (!por_done) rst_sync <= 2'b00;
        else           rst_sync <= {rst_sync[0], 1'b1};
    end

    wire        txn_req, txn_wr, txn_gnt, txn_done, txn_err, txn_qcmd, qpi_mode;
    wire [7:0]  txn_cmd, wbyte, rbyte;
    wire [23:0] txn_addr;
    wire [15:0] txn_len;
    wire        wbyte_valid, wbyte_ready, rbyte_valid, rbyte_ready;
    wire        init_done, cal_pass;
    wire [7:0]  dbg_info;

    reg  [22:0] wr_addr; reg [5:0] wr_len; reg [31:0] wr_data;
    reg         wr_valid;
    wire        wr_ready;
    reg  [22:0] rd_addr; reg [5:0] rd_len;
    reg         rd_req; wire rd_accept; wire [31:0] rd_data;
    wire        rd_valid; reg rd_ready;

    psram_native_wrap #(
        .DW(32), .AW(23), .BURST_BYTES(32), .CLK_FREQ_MHZ(100)
    ) u_native (
        .clk(clk100), .rst_n(rst_n),
        .wr_addr(wr_addr), .wr_len(wr_len), .wr_data(wr_data),
        .wr_valid(wr_valid), .wr_ready(wr_ready),
        .rd_addr(rd_addr), .rd_len(rd_len), .rd_req(rd_req), .rd_accept(rd_accept),
        .rd_data(rd_data), .rd_valid(rd_valid), .rd_ready(rd_ready),
        .init_done(init_done), .cal_pass(cal_pass), .dbg_info(dbg_info),
        .wr_busy(), .rd_busy(),
        .txn_req(txn_req), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len),
        .txn_gnt(txn_gnt), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .qpi_mode(qpi_mode)
    );

    psram_phy_ef #(.DATA_BYTES(32), .CLK_FREQ_MHZ(100), .TCEM_US(8)) u_phy (
        .clk(clk100), .rst_n(rst_n),
        .txn_req(txn_req), .txn_gnt(txn_gnt), .txn_wr(txn_wr), .txn_cmd(txn_cmd),
        .txn_addr(txn_addr), .txn_len(txn_len), .txn_done(txn_done), .txn_err(txn_err),
        .txn_qcmd(txn_qcmd), .qpi_mode(qpi_mode),
        .wbyte(wbyte), .wbyte_valid(wbyte_valid), .wbyte_ready(wbyte_ready),
        .rbyte(rbyte), .rbyte_valid(rbyte_valid), .rbyte_ready(rbyte_ready),
        .csn(psram_csn), .sclk(psram_sclk), .io(psram_io)
    );

    localparam integer NB = 8;
    localparam [2:0] T_IDLE=0, T_WR=1, T_WW=2, T_RD=3, T_RW=4, T_CHK=5, T_OK=6, T_FAIL=7;
    reg [2:0] st; reg [2:0] bi, bb;
    reg [22:0] wa; reg [5:0] wl; reg [31:0] wd; reg wv;
    reg [22:0] ra; reg [5:0] rl; reg rr; reg rrdy;
    function [31:0] exw(input [7:0] s, input [2:0] b);
        reg [7:0] t; begin t = s + {5'd0,b}; exw = {t,~t,t,~t}; end
    endfunction
    wire [7:0] sd = 8'hA0 + {5'd0, bi};

    always @(posedge clk100 or negedge rst_n) begin
        if (!rst_n) begin
            st<=0; bi<=0; bb<=0;
            wa<=0; wl<=0; wd<=0; wv<=0;
            ra<=0; rl<=0; rr<=0; rrdy<=0;
        end else begin
            case (st)
                T_IDLE: if (init_done) begin bi<=0; st<=T_WR; end
                T_WR: begin
                    wa <= {12'h0,bi,5'd0}; wl <= 6'd32; wv <= 1;
                    wd <= exw(sd,0); bb <= 0; st <= T_WW;
                end
                T_WW: if (wr_ready) begin
                    if (bb==NB-1) begin wv<=0;
                        if (bi==NB-1) begin bi<=0; st<=T_RD; end
                        else begin bi<=bi+1; st<=T_WR; end
                    end else begin bb<=bb+1; wd<=exw(sd,bb+1); end
                end
                T_RD: begin
                    ra <= {12'h0,bi,5'd0}; rl <= 6'd32; rr <= 1; rrdy <= 1; bb <= 0; st <= T_RW;
                end
                T_RW: if (rd_accept) begin rr <= 0; st <= T_CHK; end
                T_CHK: if (rd_valid) begin
                    if (rd_data !== exw(sd,bb)) st <= T_FAIL;
                    else if (bb == NB-1) begin
                        if (bi==NB-1) begin rrdy<=0; st<=T_OK; end
                        else begin bi<=bi+1; st<=T_RD; end
                    end else bb <= bb+1;
                end
                T_OK: st <= T_OK;
                T_FAIL: st <= T_FAIL;
            endcase
        end
    end

    reg [24:0] blink;
    always @(posedge clk100) blink <= blink + 1;
    assign led[0] = (st==T_OK) ? blink[23] : 1'b0;
    assign led[1] = (st==T_FAIL);

    //------------------------------------------------------------------ ILA：JTAG 可读内部状态
    reg [31:0] last_rd_r;
    always @(posedge clk100) begin
        if (rd_valid) last_rd_r <= rd_data;
    end

    ila_0 u_ila (
        .clk    (clk100),
        .probe0 (init_done),
        .probe1 (st),
        .probe2 (dbg_info),
        .probe3 (last_rd_r),
        .probe4 ({cal_pass, txn_err, qpi_mode, txn_req, txn_gnt, txn_done, wr_ready, rd_accept})
    );

endmodule
