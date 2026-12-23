`timescale 1ns / 1ps
//=============================================================================================
// axi4_mmio_regs : 最小 SoC MMIO 外设组（simple_uart + PSRAM 状态 + 64-bit 周期计数器 + LED + SIM_CTRL）
//
// 地址映射（偏移 [7:0]，基址 0xF000_0000）：
//   0x00 UART_TXDATA  [W] : 写低 8 位发送字节（写前轮询 UART_STATUS[0] == 0）
//   0x04 UART_STATUS  [R] : [0]=tx_busy, [1]=rx_valid, [2]=rx_frame_err
//   0x08 UART_RXDATA  [R] : 读低 8 位接收字节并清 rx_valid
//   0x10 PSRAM_STATUS [R] : [0]=init_done, [1]=cal_pass(已同步), [15:8]=dbg_info(已同步)
//   0x14 CYCLE_LO     [R] : 64-bit sys_clk 自由计数低 32 位
//   0x18 CYCLE_HI     [R] : 64-bit sys_clk 自由计数高 32 位
//   0x20 LED_REG     [RW] : [1:0]=板级 LED
//   0xF0 SIM_CTRL    [RW] : 仿真完成/状态口（0xCAFE0001=PASS，0xDEADxxxx=FAIL）
//=============================================================================================

`default_nettype none

module axi4_mmio_regs #(
    parameter integer ID_WIDTH  = 4,
    parameter integer CLK_FREQ  = 100_000_000,
    parameter integer BAUD_RATE = 115200
)(
    input  wire                clk,
    input  wire                rst_n,

    // ---- AXI4 从机口（单拍为主，支持长突发降级不死锁）----
    input  wire [ID_WIDTH-1:0] s_axi_awid,
    input  wire [31:0]         s_axi_awaddr,
    input  wire [7:0]          s_axi_awlen,
    input  wire [2:0]          s_axi_awsize,
    input  wire [1:0]          s_axi_awburst,
    input  wire                s_axi_awvalid,
    output wire                s_axi_awready,

    input  wire [31:0]         s_axi_wdata,
    input  wire [3:0]          s_axi_wstrb,
    input  wire                s_axi_wlast,
    input  wire                s_axi_wvalid,
    output wire                s_axi_wready,

    output reg  [ID_WIDTH-1:0] s_axi_bid,
    output wire [1:0]          s_axi_bresp,
    output reg                 s_axi_bvalid,
    input  wire                s_axi_bready,

    input  wire [ID_WIDTH-1:0] s_axi_arid,
    input  wire [31:0]         s_axi_araddr,
    input  wire [7:0]          s_axi_arlen,
    input  wire [2:0]          s_axi_arsize,
    input  wire [1:0]          s_axi_arburst,
    input  wire                s_axi_arvalid,
    output wire                s_axi_arready,

    output reg  [ID_WIDTH-1:0] s_axi_rid,
    output reg  [31:0]         s_axi_rdata,
    output wire [1:0]          s_axi_rresp,
    output reg                 s_axi_rlast,
    output reg                 s_axi_rvalid,
    input  wire                s_axi_rready,

    // ---- 物理外设与状态 ----
    input  wire                psram_init_done,   // 已在 sys_clk 域
    input  wire                psram_cal_pass_raw,// ram_clk 域，内部 2-FF 同步
    input  wire [7:0]          psram_dbg_info_raw,// ram_clk 域，内部 2-FF 同步
    input  wire                uart_rx,
    output wire                uart_tx,
    output reg  [1:0]          led,

    // ---- L2 Cache 控制与性能统计（soc_clk 域）----
    output reg                 l2_flush_req,
    output reg                 l2_flush_inv,
    input  wire                l2_flush_busy,
    output reg                 l2_stat_clr,
    input  wire [31:0]         l2_stat_hits,
    input  wire [31:0]         l2_stat_misses,
    input  wire [31:0]         l2_stat_wb,

    // ---- 256B 突发 PSRAM DMA 控制与状态（soc_clk 域）----
    output reg                 dma_start,
    output reg  [1:0]          dma_mode,
    output reg                 dma_fill_inc,
    output reg  [22:0]         dma_src,
    output reg  [22:0]         dma_dst,
    output reg  [23:0]         dma_len_bytes,
    output reg  [31:0]         dma_fill_val,
    input  wire                dma_busy,
    input  wire                dma_done,
    input  wire                dma_err,
    input  wire [31:0]         dma_cycles,
    input  wire [31:0]         dma_result,

    // ---- 仿真观测口 ----
    output reg                 sim_ctrl_wr,
    output reg  [31:0]         sim_ctrl_data
);

    // ---- 2-FF 同步 PSRAM 准静态状态 ----
    (* ASYNC_REG = "TRUE" *) reg       cal_pass_s1, cal_pass_s2;
    (* ASYNC_REG = "TRUE" *) reg [7:0] dbg_info_s1, dbg_info_s2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cal_pass_s1 <= 1'b0; cal_pass_s2 <= 1'b0;
            dbg_info_s1 <= 8'd0; dbg_info_s2 <= 8'd0;
        end else begin
            cal_pass_s1 <= psram_cal_pass_raw; cal_pass_s2 <= cal_pass_s1;
            dbg_info_s1 <= psram_dbg_info_raw; dbg_info_s2 <= dbg_info_s1;
        end
    end

    // ---- 64-bit 自由运行周期计数器 ----
    reg [63:0] cycle_cnt;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cycle_cnt <= 64'd0;
        else        cycle_cnt <= cycle_cnt + 64'd1;
    end

    // ---- 复用 simple_uart_tx / simple_uart_rx ----
    reg  [7:0] tx_data_r;
    reg        tx_en_r;
    reg        tx_pend;
    wire       tx_core_busy, tx_core_done;

    simple_uart_tx #(
        .BAUD_RATE   (BAUD_RATE),
        .CLK_FREQ    (CLK_FREQ),
        .DATA_BITS   (8),
        .PARITY_MODE (0),
        .STOP_MODE   (0)
    ) u_uart_tx (
        .clk     (clk),
        .rst_n   (rst_n),
        .tx_data (tx_data_r),
        .tx_en   (tx_en_r),
        .tx      (uart_tx),
        .tx_busy (tx_core_busy),
        .tx_done (tx_core_done)
    );

    wire [7:0] rx_core_data;
    wire       rx_core_done, rx_core_ferr;

    simple_uart_rx #(
        .BAUD_RATE   (BAUD_RATE),
        .CLK_FREQ    (CLK_FREQ),
        .DATA_BITS   (8),
        .PARITY_MODE (0),
        .STOP_MODE   (0),
        .MAJ3_EN     (1)
    ) u_uart_rx (
        .clk          (clk),
        .rst_n        (rst_n),
        .rx           (uart_rx),
        .rx_data      (rx_core_data),
        .rx_done      (rx_core_done),
        .frame_error  (rx_core_ferr),
        .parity_error ()
    );

    reg [7:0] rx_latch;
    reg       rx_valid;
    reg       rx_ferr_r;

    // 写通道
    reg        wr_busy;
    reg [7:0]  wr_off;
    assign s_axi_awready = !wr_busy && !s_axi_bvalid;
    assign s_axi_wready  = wr_busy;
    assign s_axi_bresp   = 2'b00;

    // 读通道
    reg [7:0]  rd_rem;
    reg        rd_active;
    reg [7:0]  rd_off;
    assign s_axi_arready = !rd_active && (!s_axi_rvalid || s_axi_rready);
    assign s_axi_rresp   = 2'b00;

    wire tx_busy_mmio = tx_pend || tx_core_busy;

    function [31:0] f_read_reg(
        input [7:0]  off,
        input        f_tx_busy,
        input        f_rx_valid,
        input        f_rx_ferr,
        input [7:0]  f_rx_byte,
        input        f_init_done,
        input        f_cal_pass,
        input [7:0]  f_dbg_info,
        input [63:0] f_cyc,
        input [1:0]  f_led,
        input [31:0] f_sim,
        input        f_l2_busy,
        input [31:0] f_l2_hits,
        input [31:0] f_l2_misses,
        input [31:0] f_l2_wb,
        input [22:0] f_dma_src,
        input [22:0] f_dma_dst,
        input [23:0] f_dma_len,
        input [31:0] f_dma_fill,
        input [2:0]  f_dma_cfg,
        input [2:0]  f_dma_stat,
        input [31:0] f_dma_cyc,
        input [31:0] f_dma_res
    );
        begin
            case (off)
                8'h04: f_read_reg = {29'd0, f_rx_ferr, f_rx_valid, f_tx_busy};
                8'h08: f_read_reg = {24'd0, f_rx_byte};
                8'h10: f_read_reg = {16'd0, f_dbg_info, 6'd0, f_cal_pass, f_init_done};
                8'h14: f_read_reg = f_cyc[31:0];
                8'h18: f_read_reg = f_cyc[63:32];
                8'h20: f_read_reg = {30'd0, f_led};
                8'h34: f_read_reg = {31'd0, f_l2_busy};
                8'h38: f_read_reg = f_l2_hits;
                8'h3C: f_read_reg = f_l2_misses;
                8'h40: f_read_reg = f_l2_wb;
                8'h50: f_read_reg = {9'd0, f_dma_src};
                8'h54: f_read_reg = {9'd0, f_dma_dst};
                8'h58: f_read_reg = {8'd0, f_dma_len};
                8'h5C: f_read_reg = f_dma_fill;
                8'h60: f_read_reg = {28'd0, f_dma_cfg, 1'b0};
                8'h64: f_read_reg = {29'd0, f_dma_stat};
                8'h68: f_read_reg = f_dma_cyc;
                8'h6C: f_read_reg = f_dma_res;
                8'hF0: f_read_reg = f_sim;
                default: f_read_reg = 32'd0;
            endcase
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_busy       <= 1'b0;
            wr_off        <= 8'd0;
            s_axi_bid     <= {ID_WIDTH{1'b0}};
            s_axi_bvalid  <= 1'b0;
            rd_active     <= 1'b0;
            rd_rem        <= 8'd0;
            rd_off        <= 8'd0;
            s_axi_rid     <= {ID_WIDTH{1'b0}};
            s_axi_rdata   <= 32'd0;
            s_axi_rlast   <= 1'b0;
            s_axi_rvalid  <= 1'b0;
            tx_data_r     <= 8'd0;
            tx_en_r       <= 1'b0;
            tx_pend       <= 1'b0;
            rx_latch      <= 8'd0;
            rx_valid      <= 1'b0;
            rx_ferr_r     <= 1'b0;
            led           <= 2'b00;
            l2_flush_req  <= 1'b0;
            l2_flush_inv  <= 1'b0;
            l2_stat_clr   <= 1'b0;
            dma_start     <= 1'b0;
            dma_mode      <= 2'b00;
            dma_fill_inc  <= 1'b0;
            dma_src       <= 23'd0;
            dma_dst       <= 23'd0;
            dma_len_bytes <= 24'd0;
            dma_fill_val  <= 32'd0;
            sim_ctrl_wr   <= 1'b0;
            sim_ctrl_data <= 32'd0;
        end else begin
            sim_ctrl_wr  <= 1'b0;
            l2_flush_req <= 1'b0;
            l2_stat_clr  <= 1'b0;
            dma_start    <= 1'b0;

            // UART TX 握手管理：保持 tx_en_r 至 tx_core_busy 置起，再清零，tx_core_done 清 tx_pend
            if (tx_core_busy)
                tx_en_r <= 1'b0;
            if (tx_core_done)
                tx_pend <= 1'b0;

            // UART RX 接收锁存
            if (rx_core_done) begin
                rx_latch  <= rx_core_data;
                rx_valid  <= 1'b1;
                rx_ferr_r <= rx_core_ferr;
            end

            // AXI 写状态机
            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            if (s_axi_awvalid && s_axi_awready) begin
                wr_busy   <= 1'b1;
                wr_off    <= s_axi_awaddr[7:0];
                s_axi_bid <= s_axi_awid;
            end else if (wr_busy && s_axi_wvalid && s_axi_wready) begin
                case (wr_off)
                    8'h00: begin
                        if (!tx_busy_mmio) begin
                            tx_data_r <= s_axi_wdata[7:0];
                            tx_en_r   <= 1'b1;
                            tx_pend   <= 1'b1;
                        end
                    end
                    8'h20: led <= s_axi_wdata[1:0];
                    8'h30: begin
                        if (s_axi_wdata[0]) begin
                            l2_flush_req <= 1'b1;
                            l2_flush_inv <= s_axi_wdata[1];
                        end
                        if (s_axi_wdata[2])
                            l2_stat_clr <= 1'b1;
                    end
                    8'h50: dma_src       <= s_axi_wdata[22:0];
                    8'h54: dma_dst       <= s_axi_wdata[22:0];
                    8'h58: dma_len_bytes <= s_axi_wdata[23:0];
                    8'h5C: dma_fill_val  <= s_axi_wdata;
                    8'h60: begin
                        dma_mode     <= s_axi_wdata[2:1];
                        dma_fill_inc <= s_axi_wdata[3];
                        if (s_axi_wdata[0])
                            dma_start <= 1'b1;
                    end
                    8'hF0: begin
                        sim_ctrl_wr   <= 1'b1;
                        sim_ctrl_data <= s_axi_wdata;
                    end
                    default: ;
                endcase
                if (s_axi_wlast) begin
                    wr_busy      <= 1'b0;
                    s_axi_bvalid <= 1'b1;
                end else begin
                    wr_off <= wr_off + 8'd4;
                end
            end

            // AXI 读状态机
            if (s_axi_rvalid && s_axi_rready) begin
                if (rd_active) begin
                    s_axi_rdata <= f_read_reg(rd_off, tx_busy_mmio, rx_valid, rx_ferr_r, rx_latch,
                                              psram_init_done, cal_pass_s2, dbg_info_s2, cycle_cnt, led, sim_ctrl_data,
                                              l2_flush_busy, l2_stat_hits, l2_stat_misses, l2_stat_wb,
                                              dma_src, dma_dst, dma_len_bytes, dma_fill_val, {dma_fill_inc, dma_mode},
                                              {dma_err, dma_done, dma_busy}, dma_cycles, dma_result);
                    s_axi_rlast <= (rd_rem == 8'd0);
                    if (rd_rem == 8'd0) rd_active <= 1'b0;
                    else begin
                        rd_rem <= rd_rem - 8'd1;
                        rd_off <= rd_off + 8'd4;
                    end
                end else begin
                    s_axi_rvalid <= 1'b0;
                    s_axi_rlast  <= 1'b0;
                end
            end

            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rid    <= s_axi_arid;
                s_axi_rdata  <= f_read_reg(s_axi_araddr[7:0], tx_busy_mmio, rx_valid, rx_ferr_r, rx_latch,
                                           psram_init_done, cal_pass_s2, dbg_info_s2, cycle_cnt, led, sim_ctrl_data,
                                           l2_flush_busy, l2_stat_hits, l2_stat_misses, l2_stat_wb,
                                           dma_src, dma_dst, dma_len_bytes, dma_fill_val, {dma_fill_inc, dma_mode},
                                           {dma_err, dma_done, dma_busy}, dma_cycles, dma_result);
                s_axi_rvalid <= 1'b1;
                s_axi_rlast  <= (s_axi_arlen == 8'd0);
                if (s_axi_araddr[7:0] == 8'h08)
                    rx_valid <= 1'b0;
                if (s_axi_arlen != 8'd0) begin
                    rd_active <= 1'b1;
                    rd_rem    <= s_axi_arlen - 8'd1;
                    rd_off    <= s_axi_araddr[7:0] + 8'd4;
                end
            end
        end
    end

endmodule

`default_nettype wire
