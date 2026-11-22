`timescale 1ns / 1ps
// psram_selftest_top：纯自测顶层（无 USB，MMCM 50M sys_clk -> CLK_MHZ 引擎时钟，LED 指示结果）
// CLK_MHZ=100 -> sclk=50MHz（板上已验证 PASS 档）；CLK_MHZ=125 -> sclk=62.5MHz（USB3 位流同频，隔离实验用）
module psram_selftest_top #(
    parameter integer CLK_MHZ = 125
)(
    input  wire        sys_clk,
    output wire        psram_csn,
    output wire        psram_sclk,
    inout  wire [3:0]  psram_io,
    output wire [1:0]  led
);
    wire clkfb, clk_u, clk100, mmcm_locked;
    // VCO = 50MHz * 20 = 1000MHz 固定；CLKOUT0 = 1000/CLK_MHZ（100->10.0，125->8.0）
    generate
        if (CLK_MHZ == 125) begin : g_mmcm
            MMCME2_BASE #(
                .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.000),
                .CLKFBOUT_MULT_F(20.000), .DIVCLK_DIVIDE(1),
                .CLKOUT0_DIVIDE_F(8.000), .STARTUP_WAIT("FALSE")
            ) u_mmcm (
                .CLKIN1(sys_clk), .CLKFBIN(clkfb), .CLKFBOUT(clkfb), .CLKFBOUTB(),
                .CLKOUT0(clk_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(),
                .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
                .LOCKED(mmcm_locked), .PWRDWN(1'b0), .RST(1'b0)
            );
        end else begin : g_mmcm
            MMCME2_BASE #(
                .BANDWIDTH("OPTIMIZED"), .CLKIN1_PERIOD(20.000),
                .CLKFBOUT_MULT_F(20.000), .DIVCLK_DIVIDE(1),
                .CLKOUT0_DIVIDE_F(10.000), .STARTUP_WAIT("FALSE")
            ) u_mmcm (
                .CLKIN1(sys_clk), .CLKFBIN(clkfb), .CLKFBOUT(clkfb), .CLKFBOUTB(),
                .CLKOUT0(clk_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(),
                .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
                .LOCKED(mmcm_locked), .PWRDWN(1'b0), .RST(1'b0)
            );
        end
    endgenerate
    BUFG u_bufg (.I(clk_u), .O(clk100));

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

    //------------------------------------------------------------------ init 失败自动重试（示波器调试 + 子卡热插拔自愈）
    // dbg_info[0]=1（ID 校验锁死）时每 200ms 复位 core 一轮 -> init 波形周期性重现，
    // 示波器单次触发即可抓到；子卡恢复后最多 200ms 自测自动跑起来（LED 直接出结果）。
    // retry_fire 依赖自测 FSM 的 st/T_IDLE，逻辑块放在 FSM 声明之后（Vivado 要求先声明后使用）。
    reg  [24:0] retry_cnt;
    reg  [6:0]  rst_ext;
    wire core_rst_n = rst_n && (rst_ext == 7'd0);

    psram_native_wrap #(
        .DW(32), .AW(23), .BURST_BYTES(32), .CLK_FREQ_MHZ(CLK_MHZ)
    ) u_native (
        .clk(clk100), .rst_n(core_rst_n),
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

    psram_phy_ef #(.DATA_BYTES(32), .CLK_FREQ_MHZ(CLK_MHZ), .TCEM_US(8)) u_phy (
        .clk(clk100), .rst_n(core_rst_n),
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
    function [31:0] exw(input [7:0] s, input [2:0] b);
        reg [7:0] t; begin t = s + {5'd0,b}; exw = {t,~t,t,~t}; end
    endfunction
    wire [7:0] sd = 8'hA0 + {5'd0, bi};

    //------------------------------------------------------------------ init 失败自动重试（FSM 声明之后）
    // 触发条件：ID 校验锁死（dbg_info[0]，FSM 未离开 T_IDLE）或读写比对失败（T_FAIL）。
    // 每 ~200ms 复位 core+自测 FSM 重跑一轮 -> 失败波形周期性重现，逻辑分析仪单次触发即可抓到；
    // 子卡/时序恢复后最多 200ms 自测自动跑起来（LED 直接出结果）。
    wire fail_stuck = (st == T_FAIL);
    wire retry_fire = ((st == T_IDLE) && dbg_info[0] || fail_stuck)
                      && (retry_cnt == 25'd24_999_999);      // 125MHz 下 200ms
    always @(posedge clk100 or negedge rst_n) begin
        if (!rst_n) begin
            retry_cnt <= 25'd0; rst_ext <= 7'd0;
        end else begin
            if (retry_fire)                                        retry_cnt <= 25'd0;
            else if ((st == T_IDLE && dbg_info[0]) || fail_stuck)  retry_cnt <= retry_cnt + 1'b1;
            if (retry_fire)                       rst_ext <= 7'd125;   // 1µs 复位脉宽
            else if (rst_ext != 7'd0)             rst_ext <= rst_ext - 1'b1;
        end
    end

    always @(posedge clk100 or negedge rst_n) begin
        if (!rst_n) begin
            st<=0; bi<=0; bb<=0;
            wr_addr<=0; wr_len<=0; wr_data<=0; wr_valid<=0;
            rd_addr<=0; rd_len<=0; rd_req<=0; rd_ready<=0;
        end else if (retry_fire) begin          // 重跑：清自测 FSM（core 由 core_rst_n 同步复位）
            st<=T_IDLE; bi<=0; bb<=0;
            wr_addr<=0; wr_len<=0; wr_data<=0; wr_valid<=0;
            rd_addr<=0; rd_len<=0; rd_req<=0; rd_ready<=0;
        end else begin
            case (st)
                T_IDLE: if (init_done) begin bi<=0; st<=T_WR; end
                T_WR: begin
                    wr_addr <= {15'h0,bi,5'd0}; wr_len <= 6'd32; wr_valid <= 1;
                    wr_data <= exw(sd,0); bb <= 0; st <= T_WW;
                end
                T_WW: if (wr_ready) begin
                    if (bb==NB-1) begin wr_valid<=0;
                        if (bi==NB-1) begin bi<=0; st<=T_RD; end
                        else begin bi<=bi+1; st<=T_WR; end
                    end else begin bb<=bb+1; wr_data<=exw(sd,bb+1); end
                end
                T_RD: begin
                    rd_addr <= {15'h0,bi,5'd0}; rd_len <= 6'd32; rd_req <= 1; rd_ready <= 1; bb <= 0; st <= T_RW;
                end
                T_RW: if (rd_accept) begin rd_req <= 0; st <= T_CHK; end
                T_CHK: if (rd_valid) begin
                    if (rd_data !== exw(sd,bb)) st <= T_FAIL;
                    else if (bb == NB-1) begin
                        if (bi==NB-1) begin rd_ready<=0; st<=T_OK; end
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

    // init 调试探针：芯片实际返回的 ID（[0]=MFID [1]=KGD；[2..7] 未使用恒 0）+ 重试计数
    wire [63:0] dbg_idbuf = {u_native.u_core.idbuf[7], u_native.u_core.idbuf[6],
                             u_native.u_core.idbuf[5], u_native.u_core.idbuf[4],
                             u_native.u_core.idbuf[3], u_native.u_core.idbuf[2],
                             u_native.u_core.idbuf[1], u_native.u_core.idbuf[0]};
    wire [1:0]  dbg_idretry = u_native.u_core.id_retry;

    ila_0 u_ila (
        .clk    (clk100),
        .probe0 (init_done),
        .probe1 (st),
        .probe2 (dbg_info),
        .probe3 (last_rd_r),
        .probe4 ({cal_pass, txn_err, qpi_mode, txn_req, txn_gnt, txn_done, wr_ready, rd_accept}),
        .probe5 (dbg_idbuf),
        .probe6 (dbg_idretry)
    );

endmodule
