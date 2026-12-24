`timescale 1ns / 1ps
//=============================================================================================
// axi4_uart16550 : 标准 NS16550A 兼容 UART（基址 0x1000_0000，1 字节寄存器步进）
//
// 特性：
//   · 底层复用最新 upstream simple_uart_stream（64B TX + 64B RX LUTRAM FIFO，0 BRAM，MAJ3_EN=1）
//   · 同时兼容 8-bit (lb/sb, reg-io-width=1) 与 32-bit (lw/sw) 访问：
//       写取 wdata[8*addr[1:0] +: 8]，读将 8-bit 寄存器值广播到 4 个字节通道 {4{byte}}
//   · 支持 Linux 8250/16550A 自动识别（SCR 可读写、IIR[7:6]=11、MCR[4] Loopback -> MSR、THRE/RX 中断）
//   · 固定物理波特率 BAUD_RATE（默认 115200 @ 100 MHz），DLL/DLM 仅作镜像存储，防止内核改坏串口波特率
//=============================================================================================

`default_nettype none

module axi4_uart16550 #(
    parameter integer ID_WIDTH      = 4,
    parameter integer CLK_FREQ      = 100_000_000,
    parameter integer BAUD_RATE     = 115200,
    parameter integer TX_FIFO_DEPTH = 64,
    parameter integer RX_FIFO_DEPTH = 64
)(
    input  wire                clk,
    input  wire                rst_n,

    // AXI4 从机口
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

    // UART 引脚与中断输出
    input  wire                uart_rx,
    output wire                uart_tx,
    output wire                irq_o
);

    // ---- 底层流式 UART（64B TX/RX LUTRAM FIFO）----
    reg        tx_push_valid;
    reg  [7:0] tx_push_data;
    wire       tx_fifo_ready;
    wire       tx_busy;

    wire       rx_valid;
    reg        rx_pop_ready;
    wire [7:0] rx_data;
    wire       rx_ferr;
    wire       rx_perr;
    wire       rx_overrun_pulse;

    simple_uart_stream #(
        .CLK_FREQ      (CLK_FREQ),
        .BAUD_RATE     (BAUD_RATE),
        .DATA_BITS     (8),
        .PARITY_MODE   (0),
        .STOP_MODE     (0),
        .MAJ3_EN       (1),
        .TX_FIFO_DEPTH (TX_FIFO_DEPTH),
        .RX_FIFO_DEPTH (RX_FIFO_DEPTH)
    ) u_uart (
        .clk             (clk),
        .rst             (~rst_n),
        .s_tx_valid      (tx_push_valid),
        .s_tx_ready      (tx_fifo_ready),
        .s_tx_data       (tx_push_data),
        .m_rx_valid      (rx_valid),
        .m_rx_ready      (rx_pop_ready),
        .m_rx_data       (rx_data),
        .m_rx_frame_err  (rx_ferr),
        .m_rx_parity_err (rx_perr),
        .o_tx_busy       (tx_busy),
        .o_rx_busy       (),
        .o_rx_overrun    (rx_overrun_pulse),
        .o_tx            (uart_tx),
        .i_rx            (uart_rx)
    );

    // ---- NS16550A 寄存器 ----
    reg [7:0] reg_ier;
    reg [7:0] reg_lcr;
    reg [7:0] reg_mcr;
    reg [7:0] reg_scr;
    reg [7:0] reg_dll;
    reg [7:0] reg_dlm;
    reg       oe_sticky;
    reg       thre_ip;       // THRE 中断挂起标志（写 THR 或读 IIR 返回 THRE 时清零）

    wire dlab = reg_lcr[7];

    // LSR: [6]=TEMT, [5]=THRE, [3]=FE, [2]=PE, [1]=OE, [0]=DR
    wire [7:0] reg_lsr = {
        1'b0,
        ~tx_busy,
        tx_fifo_ready,
        1'b0,
        (rx_valid && rx_ferr),
        (rx_valid && rx_perr),
        oe_sticky,
        rx_valid
    };

    // MSR: MCR[4]=1 时按 16550A 规范回环 MCR[3:0] -> MSR[7:4]，否则常置 DCD|DSR|CTS (0xB0)
    wire [7:0] reg_msr = reg_mcr[4]
                       ? {reg_mcr[3], reg_mcr[2], reg_mcr[0], reg_mcr[1], 4'b0000}
                       : 8'hB0;

    // 中断判定：RX Data Available (0xC4) > THRE (0xC2) > None (0xC1)
    wire irq_rx   = reg_ier[0] && rx_valid;
    wire irq_thre = reg_ier[1] && thre_ip;
    wire [7:0] reg_iir = irq_rx   ? 8'hC4 :
                         irq_thre ? 8'hC2 :
                                    8'hC1;
    assign irq_o = irq_rx || irq_thre;

    // AXI 写通道
    reg        wr_busy;
    reg [2:0]  wr_addr;
    assign s_axi_awready = !wr_busy && !s_axi_bvalid;
    assign s_axi_wready  = wr_busy;
    assign s_axi_bresp   = 2'b00;

    // AXI 读通道
    reg        rd_active;
    reg [7:0]  rd_rem;
    reg [2:0]  rd_addr;
    assign s_axi_arready = !rd_active && (!s_axi_rvalid || s_axi_rready);
    assign s_axi_rresp   = 2'b00;

    // 按地址低 2 位提取有效写入字节（兼容 8-bit 与 32-bit 写）
    wire [7:0] wr_byte = (wr_addr[1:0] == 2'd0) ? s_axi_wdata[7:0]   :
                         (wr_addr[1:0] == 2'd1) ? s_axi_wdata[15:8]  :
                         (wr_addr[1:0] == 2'd2) ? s_axi_wdata[23:16] :
                                                  s_axi_wdata[31:24];

    function [7:0] read_reg_byte(
        input [2:0] idx,
        input       f_dlab,
        input [7:0] f_rx_data,
        input [7:0] f_dll,
        input [7:0] f_ier,
        input [7:0] f_dlm,
        input [7:0] f_iir,
        input [7:0] f_lcr,
        input [7:0] f_mcr,
        input [7:0] f_lsr,
        input [7:0] f_msr,
        input [7:0] f_scr
    );
        begin
            case (idx)
                3'd0: read_reg_byte = f_dlab ? f_dll : f_rx_data;
                3'd1: read_reg_byte = f_dlab ? f_dlm : f_ier;
                3'd2: read_reg_byte = f_iir;
                3'd3: read_reg_byte = f_lcr;
                3'd4: read_reg_byte = f_mcr;
                3'd5: read_reg_byte = f_lsr;
                3'd6: read_reg_byte = f_msr;
                3'd7: read_reg_byte = f_scr;
            endcase
        end
    endfunction

    reg tx_ready_d;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            reg_ier       <= 8'h00;
            reg_lcr       <= 8'h03; // 8N1
            reg_mcr       <= 8'h00;
            reg_scr       <= 8'h00;
            reg_dll       <= 8'h36; // ~115200 @ 100MHz/16
            reg_dlm       <= 8'h00;
            oe_sticky     <= 1'b0;
            thre_ip       <= 1'b1;
            tx_ready_d    <= 1'b1;
            tx_push_valid <= 1'b0;
            tx_push_data  <= 8'h00;
            rx_pop_ready  <= 1'b0;
            wr_busy       <= 1'b0;
            wr_addr       <= 3'd0;
            s_axi_bid     <= {ID_WIDTH{1'b0}};
            s_axi_bvalid  <= 1'b0;
            rd_active     <= 1'b0;
            rd_rem        <= 8'd0;
            rd_addr       <= 3'd0;
            s_axi_rid     <= {ID_WIDTH{1'b0}};
            s_axi_rdata   <= 32'd0;
            s_axi_rlast   <= 1'b0;
            s_axi_rvalid  <= 1'b0;
        end else begin
            tx_push_valid <= 1'b0;
            rx_pop_ready  <= 1'b0;
            tx_ready_d    <= tx_fifo_ready;

            if (rx_overrun_pulse)
                oe_sticky <= 1'b1;

            // 当 TX FIFO 从满变有空位或发送器变空闲时置位 THRE 中断
            if ((tx_fifo_ready && !tx_ready_d) || !tx_busy)
                thre_ip <= 1'b1;

            // AXI 写通道
            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            if (s_axi_awvalid && s_axi_awready) begin
                wr_busy   <= 1'b1;
                wr_addr   <= s_axi_awaddr[2:0];
                s_axi_bid <= s_axi_awid;
            end else if (wr_busy && s_axi_wvalid && s_axi_wready) begin
                case (wr_addr)
                    3'd0: begin
                        if (dlab) begin
                            reg_dll <= wr_byte;
                        end else begin
                            tx_push_valid <= 1'b1;
                            tx_push_data  <= wr_byte;
                            thre_ip       <= 1'b0;
                        end
                    end
                    3'd1: begin
                        if (dlab) begin
                            reg_dlm <= wr_byte;
                        end else begin
                            reg_ier <= {4'd0, wr_byte[3:0]};
                            // 使能 ETBEI 时若 TX 有空位则立即拉起 THRE 中断
                            if (wr_byte[1] && tx_fifo_ready)
                                thre_ip <= 1'b1;
                        end
                    end
                    3'd2: ; // FCR: 硬件 FIFO 始终启用
                    3'd3: reg_lcr <= wr_byte;
                    3'd4: reg_mcr <= {3'd0, wr_byte[4:0]};
                    3'd7: reg_scr <= wr_byte;
                    default: ;
                endcase
                if (s_axi_wlast) begin
                    wr_busy      <= 1'b0;
                    s_axi_bvalid <= 1'b1;
                end else begin
                    wr_addr <= wr_addr + 3'd1;
                end
            end

            // AXI 读通道
            if (s_axi_rvalid && s_axi_rready) begin
                if (rd_active) begin
                    s_axi_rdata <= {4{read_reg_byte(rd_addr, dlab, rx_data, reg_dll, reg_ier, reg_dlm,
                                                    reg_iir, reg_lcr, reg_mcr, reg_lsr, reg_msr, reg_scr)}};
                    s_axi_rlast <= (rd_rem == 8'd0);
                    if (rd_rem == 8'd0) rd_active <= 1'b0;
                    else begin
                        rd_rem  <= rd_rem - 8'd1;
                        rd_addr <= rd_addr + 3'd1;
                    end
                end else begin
                    s_axi_rvalid <= 1'b0;
                    s_axi_rlast  <= 1'b0;
                end
            end

            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rid    <= s_axi_arid;
                s_axi_rdata  <= {4{read_reg_byte(s_axi_araddr[2:0], dlab, rx_data, reg_dll, reg_ier, reg_dlm,
                                                 reg_iir, reg_lcr, reg_mcr, reg_lsr, reg_msr, reg_scr)}};
                s_axi_rvalid <= 1'b1;
                s_axi_rlast  <= (s_axi_arlen == 8'd0);

                // 读 RBR 弹出 RX FIFO
                if (s_axi_araddr[2:0] == 3'd0 && !dlab && rx_valid)
                    rx_pop_ready <= 1'b1;
                // 读 IIR 且当前报告 THRE 中断时清除 THRE 挂起
                if (s_axi_araddr[2:0] == 3'd2 && !irq_rx && irq_thre)
                    thre_ip <= 1'b0;
                // 读 LSR 清除 OE 粘滞标志
                if (s_axi_araddr[2:0] == 3'd5)
                    oe_sticky <= 1'b0;

                if (s_axi_arlen != 8'd0) begin
                    rd_active <= 1'b1;
                    rd_rem    <= s_axi_arlen - 8'd1;
                    rd_addr   <= s_axi_araddr[2:0] + 3'd1;
                end
            end
        end
    end

endmodule

`default_nettype wire
