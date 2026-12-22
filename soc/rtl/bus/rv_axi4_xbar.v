`timescale 1ns / 1ps
//=============================================================================================
// rv_axi4_xbar : 轻量级 2-Master (IBus RO + DBus RW) x 3-Slave AXI4 互连
//
// 地址解码（addr[31:28]）：
//   4'h0 -> S0: BootROM (0x0000_0000)
//   4'h8 -> S1: PSRAM   (0x8000_0000, 低 23-bit 直达 8 MiB PSRAM)
//   4'hF -> S2: MMIO    (0xF000_0000)
//   其他 -> 默认错误从机（干净返回 SLVERR，绝不挂死总线）
//
// 特性：
//   · 写通路（仅 DBus）与读通路（IBus/DBus 轮询仲裁）完全解耦并发
//   · 严格遵守 AXI4 VALID/READY 独立规则（无组合环，W 等待 AW 锁定从机防跨从机错路由）
//=============================================================================================

`default_nettype none

module rv_axi4_xbar #(
    parameter integer ID_WIDTH = 4
)(
    input  wire                clk,
    input  wire                rst_n,

    // ---- M0: IBus (Read-Only) ----
    input  wire [0:0]          m0_arid,
    input  wire [31:0]         m0_araddr,
    input  wire [7:0]          m0_arlen,
    input  wire [2:0]          m0_arsize,
    input  wire [1:0]          m0_arburst,
    input  wire                m0_arvalid,
    output wire                m0_arready,
    output wire [0:0]          m0_rid,
    output wire [31:0]         m0_rdata,
    output wire [1:0]          m0_rresp,
    output wire                m0_rlast,
    output wire                m0_rvalid,
    input  wire                m0_rready,

    // ---- M1: DBus (Read/Write) ----
    input  wire [0:0]          m1_awid,
    input  wire [31:0]         m1_awaddr,
    input  wire [7:0]          m1_awlen,
    input  wire [2:0]          m1_awsize,
    input  wire [1:0]          m1_awburst,
    input  wire                m1_awvalid,
    output wire                m1_awready,
    input  wire [31:0]         m1_wdata,
    input  wire [3:0]          m1_wstrb,
    input  wire                m1_wlast,
    input  wire                m1_wvalid,
    output wire                m1_wready,
    output wire [0:0]          m1_bid,
    output wire [1:0]          m1_bresp,
    output wire                m1_bvalid,
    input  wire                m1_bready,

    input  wire [0:0]          m1_arid,
    input  wire [31:0]         m1_araddr,
    input  wire [7:0]          m1_arlen,
    input  wire [2:0]          m1_arsize,
    input  wire [1:0]          m1_arburst,
    input  wire                m1_arvalid,
    output wire                m1_arready,
    output wire [0:0]          m1_rid,
    output wire [31:0]         m1_rdata,
    output wire [1:0]          m1_rresp,
    output wire                m1_rlast,
    output wire                m1_rvalid,
    input  wire                m1_rready,

    // ---- S0: BootROM ----
    output wire [ID_WIDTH-1:0] s0_awid,    output wire [31:0] s0_awaddr,
    output wire [7:0]          s0_awlen,   output wire [2:0]  s0_awsize,
    output wire [1:0]          s0_awburst, output wire        s0_awvalid, input  wire s0_awready,
    output wire [31:0]         s0_wdata,   output wire [3:0]  s0_wstrb,
    output wire                s0_wlast,   output wire        s0_wvalid,  input  wire s0_wready,
    input  wire [ID_WIDTH-1:0] s0_bid,     input  wire [1:0]  s0_bresp,
    input  wire                s0_bvalid,  output wire        s0_bready,
    output wire [ID_WIDTH-1:0] s0_arid,    output wire [31:0] s0_araddr,
    output wire [7:0]          s0_arlen,   output wire [2:0]  s0_arsize,
    output wire [1:0]          s0_arburst, output wire        s0_arvalid, input  wire s0_arready,
    input  wire [ID_WIDTH-1:0] s0_rid,     input  wire [31:0] s0_rdata,
    input  wire [1:0]          s0_rresp,   input  wire        s0_rlast,
    input  wire                s0_rvalid,  output wire        s0_rready,

    // ---- S1: PSRAM ----
    output wire [ID_WIDTH-1:0] s1_awid,    output wire [31:0] s1_awaddr,
    output wire [7:0]          s1_awlen,   output wire [2:0]  s1_awsize,
    output wire [1:0]          s1_awburst, output wire        s1_awvalid, input  wire s1_awready,
    output wire [31:0]         s1_wdata,   output wire [3:0]  s1_wstrb,
    output wire                s1_wlast,   output wire        s1_wvalid,  input  wire s1_wready,
    input  wire [ID_WIDTH-1:0] s1_bid,     input  wire [1:0]  s1_bresp,
    input  wire                s1_bvalid,  output wire        s1_bready,
    output wire [ID_WIDTH-1:0] s1_arid,    output wire [31:0] s1_araddr,
    output wire [7:0]          s1_arlen,   output wire [2:0]  s1_arsize,
    output wire [1:0]          s1_arburst, output wire        s1_arvalid, input  wire s1_arready,
    input  wire [ID_WIDTH-1:0] s1_rid,     input  wire [31:0] s1_rdata,
    input  wire [1:0]          s1_rresp,   input  wire        s1_rlast,
    input  wire                s1_rvalid,  output wire        s1_rready,

    // ---- S2: MMIO ----
    output wire [ID_WIDTH-1:0] s2_awid,    output wire [31:0] s2_awaddr,
    output wire [7:0]          s2_awlen,   output wire [2:0]  s2_awsize,
    output wire [1:0]          s2_awburst, output wire        s2_awvalid, input  wire s2_awready,
    output wire [31:0]         s2_wdata,   output wire [3:0]  s2_wstrb,
    output wire                s2_wlast,   output wire        s2_wvalid,  input  wire s2_wready,
    input  wire [ID_WIDTH-1:0] s2_bid,     input  wire [1:0]  s2_bresp,
    input  wire                s2_bvalid,  output wire        s2_bready,
    output wire [ID_WIDTH-1:0] s2_arid,    output wire [31:0] s2_araddr,
    output wire [7:0]          s2_arlen,   output wire [2:0]  s2_arsize,
    output wire [1:0]          s2_arburst, output wire        s2_arvalid, input  wire s2_arready,
    input  wire [ID_WIDTH-1:0] s2_rid,     input  wire [31:0] s2_rdata,
    input  wire [1:0]          s2_rresp,   input  wire        s2_rlast,
    input  wire                s2_rvalid,  output wire        s2_rready
);

    localparam [1:0] SLV_ROM   = 2'd0;
    localparam [1:0] SLV_PSRAM = 2'd1;
    localparam [1:0] SLV_MMIO  = 2'd2;
    localparam [1:0] SLV_ERR   = 2'd3;

    function [1:0] f_dec(input [31:0] addr);
        begin
            case (addr[31:28])
                4'h0:    f_dec = SLV_ROM;
                4'h8:    f_dec = SLV_PSRAM;
                4'hF:    f_dec = SLV_MMIO;
                default: f_dec = SLV_ERR;
            endcase
        end
    endfunction

    //================================================================-- 写通道（M1 -> S0/S1/S2/ERR）
    reg [1:0] wr_state; // 0=IDLE(AW), 1=DATA(W), 2=RESP(B)
    reg [1:0] wr_slv;
    reg [0:0] wr_id_r;

    wire [1:0] aw_dec = f_dec(m1_awaddr);

    assign s0_awid    = {{(ID_WIDTH-1){1'b0}}, m1_awid};
    assign s0_awaddr  = m1_awaddr; assign s0_awlen = m1_awlen; assign s0_awsize = m1_awsize; assign s0_awburst = m1_awburst;
    assign s1_awid    = {{(ID_WIDTH-1){1'b0}}, m1_awid};
    assign s1_awaddr  = m1_awaddr; assign s1_awlen = m1_awlen; assign s1_awsize = m1_awsize; assign s1_awburst = m1_awburst;
    assign s2_awid    = {{(ID_WIDTH-1){1'b0}}, m1_awid};
    assign s2_awaddr  = m1_awaddr; assign s2_awlen = m1_awlen; assign s2_awsize = m1_awsize; assign s2_awburst = m1_awburst;

    assign s0_awvalid = (wr_state == 2'd0) && m1_awvalid && (aw_dec == SLV_ROM);
    assign s1_awvalid = (wr_state == 2'd0) && m1_awvalid && (aw_dec == SLV_PSRAM);
    assign s2_awvalid = (wr_state == 2'd0) && m1_awvalid && (aw_dec == SLV_MMIO);

    assign m1_awready = (wr_state == 2'd0) && (
                            (aw_dec == SLV_ROM)   ? s0_awready :
                            (aw_dec == SLV_PSRAM) ? s1_awready :
                            (aw_dec == SLV_MMIO)  ? s2_awready : 1'b1
                        );

    assign s0_wdata = m1_wdata; assign s0_wstrb = m1_wstrb; assign s0_wlast = m1_wlast;
    assign s1_wdata = m1_wdata; assign s1_wstrb = m1_wstrb; assign s1_wlast = m1_wlast;
    assign s2_wdata = m1_wdata; assign s2_wstrb = m1_wstrb; assign s2_wlast = m1_wlast;

    // S1 (L2 Cache) 支持 AW+W 同拍直通，将单字写延迟从 4 拍降至 3 拍
    wire s1_aw_w_same = (wr_state == 2'd0) && m1_awvalid && (aw_dec == SLV_PSRAM) && s1_awready;

    assign s0_wvalid = (wr_state == 2'd1) && m1_wvalid && (wr_slv == SLV_ROM);
    assign s1_wvalid = (s1_aw_w_same && m1_wvalid) ||
                       ((wr_state == 2'd1) && m1_wvalid && (wr_slv == SLV_PSRAM));
    assign s2_wvalid = (wr_state == 2'd1) && m1_wvalid && (wr_slv == SLV_MMIO);

    assign m1_wready = (s1_aw_w_same && s1_wready) ||
                       ((wr_state == 2'd1) && (
                           (wr_slv == SLV_ROM)   ? s0_wready :
                           (wr_slv == SLV_PSRAM) ? s1_wready :
                           (wr_slv == SLV_MMIO)  ? s2_wready : 1'b1
                       ));

    assign s0_bready = (wr_state == 2'd2) && (wr_slv == SLV_ROM)   && m1_bready;
    assign s1_bready = (wr_state == 2'd2) && (wr_slv == SLV_PSRAM) && m1_bready;
    assign s2_bready = (wr_state == 2'd2) && (wr_slv == SLV_MMIO)  && m1_bready;

    assign m1_bvalid = (wr_state == 2'd2) && (
                           (wr_slv == SLV_ROM)   ? s0_bvalid :
                           (wr_slv == SLV_PSRAM) ? s1_bvalid :
                           (wr_slv == SLV_MMIO)  ? s2_bvalid : 1'b1
                       );
    assign m1_bid    = (wr_slv == SLV_ROM)   ? s0_bid[0]   :
                       (wr_slv == SLV_PSRAM) ? s1_bid[0]   :
                       (wr_slv == SLV_MMIO)  ? s2_bid[0]   : wr_id_r;
    assign m1_bresp  = (wr_slv == SLV_ROM)   ? s0_bresp    :
                       (wr_slv == SLV_PSRAM) ? s1_bresp    :
                       (wr_slv == SLV_MMIO)  ? s2_bresp    : 2'b10;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_state <= 2'd0;
            wr_slv   <= SLV_ROM;
            wr_id_r  <= 1'b0;
        end else begin
            case (wr_state)
                2'd0: if (m1_awvalid && m1_awready) begin
                    wr_slv   <= aw_dec;
                    wr_id_r  <= m1_awid;
                    if (s1_aw_w_same && m1_wvalid && s1_wready && m1_wlast)
                        wr_state <= 2'd2;
                    else
                        wr_state <= 2'd1;
                end
                2'd1: if (m1_wvalid && m1_wready && m1_wlast) begin
                    wr_state <= 2'd2;
                end
                2'd2: if (m1_bvalid && m1_bready) begin
                    wr_state <= 2'd0;
                end
                default: wr_state <= 2'd0;
            endcase
        end
    end

    //================================================================-- 读通道（M0/M1 轮询 -> S0/S1/S2/ERR）
    reg       rd_active;
    reg       rd_mst;        // 0=M0(IBus), 1=M1(DBus)
    reg [1:0] rd_slv;
    reg       rd_prio;       // 轮询优先级（0=M0 优先, 1=M1 优先）
    reg [0:0] rd_err_id;
    reg [7:0] rd_err_rem;

    wire pick_m1 = m1_arvalid && (!m0_arvalid || rd_prio);
    wire pick_v  = m0_arvalid || m1_arvalid;

    wire [0:0]  sel_arid    = pick_m1 ? m1_arid    : m0_arid;
    wire [31:0] sel_araddr  = pick_m1 ? m1_araddr  : m0_araddr;
    wire [7:0]  sel_arlen   = pick_m1 ? m1_arlen   : m0_arlen;
    wire [2:0]  sel_arsize  = pick_m1 ? m1_arsize  : m0_arsize;
    wire [1:0]  sel_arburst = pick_m1 ? m1_arburst : m0_arburst;
    wire [1:0]  ar_dec      = f_dec(sel_araddr);

    wire [ID_WIDTH-1:0] sel_arid_ext = {{(ID_WIDTH-2){1'b0}}, pick_m1, sel_arid};

    // S1 (PSRAM) AR 通道 1 级寄存器切片：彻底切断 VexRiscv -> Xbar -> psram_axi4_to_native 组合环
    reg                s1_ar_v;
    reg [ID_WIDTH-1:0] s1_arid_r;
    reg [31:0]         s1_araddr_r;
    reg [7:0]          s1_arlen_r;
    reg [2:0]          s1_arsize_r;
    reg [1:0]          s1_arburst_r;

    assign s0_arid = sel_arid_ext; assign s0_araddr = sel_araddr; assign s0_arlen = sel_arlen; assign s0_arsize = sel_arsize; assign s0_arburst = sel_arburst;
    assign s1_arid = s1_arid_r;    assign s1_araddr = s1_araddr_r; assign s1_arlen = s1_arlen_r; assign s1_arsize = s1_arsize_r; assign s1_arburst = s1_arburst_r;
    assign s2_arid = sel_arid_ext; assign s2_araddr = sel_araddr; assign s2_arlen = sel_arlen; assign s2_arsize = sel_arsize; assign s2_arburst = sel_arburst;

    assign s0_arvalid = !rd_active && pick_v && (ar_dec == SLV_ROM);
    assign s1_arvalid = s1_ar_v;
    assign s2_arvalid = !rd_active && pick_v && (ar_dec == SLV_MMIO);

    wire sel_arready = (ar_dec == SLV_ROM)   ? s0_arready :
                       (ar_dec == SLV_PSRAM) ? !s1_ar_v   :
                       (ar_dec == SLV_MMIO)  ? s2_arready : 1'b1;

    assign m0_arready = !rd_active && !pick_m1 && m0_arvalid && sel_arready;
    assign m1_arready = !rd_active &&  pick_m1 && m1_arvalid && sel_arready;

    wire active_rready = rd_mst ? m1_rready : m0_rready;
    assign s0_rready   = rd_active && (rd_slv == SLV_ROM)   && active_rready;
    assign s1_rready   = rd_active && (rd_slv == SLV_PSRAM) && active_rready;
    assign s2_rready   = rd_active && (rd_slv == SLV_MMIO)  && active_rready;

    wire        slv_rvalid = (rd_slv == SLV_ROM)   ? s0_rvalid :
                             (rd_slv == SLV_PSRAM) ? s1_rvalid :
                             (rd_slv == SLV_MMIO)  ? s2_rvalid : 1'b1;
    wire [0:0]  slv_rid    = (rd_slv == SLV_ROM)   ? s0_rid[0] :
                             (rd_slv == SLV_PSRAM) ? s1_rid[0] :
                             (rd_slv == SLV_MMIO)  ? s2_rid[0] : rd_err_id;
    wire [31:0] slv_rdata  = (rd_slv == SLV_ROM)   ? s0_rdata  :
                             (rd_slv == SLV_PSRAM) ? s1_rdata  :
                             (rd_slv == SLV_MMIO)  ? s2_rdata  : 32'd0;
    wire [1:0]  slv_rresp  = (rd_slv == SLV_ROM)   ? s0_rresp  :
                             (rd_slv == SLV_PSRAM) ? s1_rresp  :
                             (rd_slv == SLV_MMIO)  ? s2_rresp  : 2'b10;
    wire        slv_rlast  = (rd_slv == SLV_ROM)   ? s0_rlast  :
                             (rd_slv == SLV_PSRAM) ? s1_rlast  :
                             (rd_slv == SLV_MMIO)  ? s2_rlast  : (rd_err_rem == 8'd0);

    assign m0_rvalid = rd_active && !rd_mst && slv_rvalid;
    assign m0_rid    = slv_rid;
    assign m0_rdata  = slv_rdata;
    assign m0_rresp  = slv_rresp;
    assign m0_rlast  = slv_rlast;

    assign m1_rvalid = rd_active &&  rd_mst && slv_rvalid;
    assign m1_rid    = slv_rid;
    assign m1_rdata  = slv_rdata;
    assign m1_rresp  = slv_rresp;
    assign m1_rlast  = slv_rlast;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_active    <= 1'b0;
            rd_mst       <= 1'b0;
            rd_slv       <= SLV_ROM;
            rd_prio      <= 1'b0;
            rd_err_id    <= 1'b0;
            rd_err_rem   <= 8'd0;
            s1_ar_v      <= 1'b0;
            s1_arid_r    <= {ID_WIDTH{1'b0}};
            s1_araddr_r  <= 32'd0;
            s1_arlen_r   <= 8'd0;
            s1_arsize_r  <= 3'd2;
            s1_arburst_r <= 2'b01;
        end else begin
            if (s1_ar_v && s1_arready)
                s1_ar_v <= 1'b0;

            if (!rd_active) begin
                if (pick_v && sel_arready) begin
                    rd_active  <= 1'b1;
                    rd_mst     <= pick_m1;
                    rd_slv     <= ar_dec;
                    rd_prio    <= ~pick_m1;
                    rd_err_id  <= sel_arid;
                    rd_err_rem <= sel_arlen;
                    if (ar_dec == SLV_PSRAM) begin
                        s1_ar_v      <= 1'b1;
                        s1_arid_r    <= sel_arid_ext;
                        s1_araddr_r  <= sel_araddr;
                        s1_arlen_r   <= sel_arlen;
                        s1_arsize_r  <= sel_arsize;
                        s1_arburst_r <= sel_arburst;
                    end
                end
            end else begin
                if (slv_rvalid && active_rready) begin
                    if (slv_rlast) begin
                        rd_active <= 1'b0;
                    end else if (rd_slv == SLV_ERR) begin
                        rd_err_rem <= rd_err_rem - 8'd1;
                    end
                end
            end
        end
    end

endmodule

`default_nettype wire
