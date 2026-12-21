// Pure-PIPE USB3 device top: Gowin USB3.0 device controller (CDC Gen1 source) +
// production user layer. No Xilinx primitives, single 125 MHz pipe clock domain.
//
// PIPE-side semantics (IPUG1187 Table 3-1 / 4-3 / 4-4):
//   phy_phy_status : one pipe_clk pulse when a requested power-state change or
//                    receiver detection completes (P0/P1/P2). P3 is a defined
//                    state (PowerDown=11, PCLK off, PhyStatus pulled down) but is
//                    not requested by this controller revision.
//   phy_rx_status  : 000 normal, 001 SKP added, 010 SKP removed, 011 receiver
//                    detected (valid with rx_valid low, alongside the PhyStatus
//                    pulse), 100..111 error codes.
//   phy_power_down : 00 P0, 01 P1, 10 P2, 11 P3.
//
// VBUS: when USB3_VBUS_SENSE==0 no VBUS pin is assumed; phy_pwrpresent is driven
// from local_power_good (explicit board fact, used by the controller as
// reset_n & pwrpresent). This is not USB-compliant VBUS detection; set
// USB3_VBUS_SENSE=1 once a real VBUS sense pin exists.

`timescale 1ns / 1ps

module usb3_pipe_device #(
    parameter USB3_VBUS_SENSE = 0,
    // Product identity reported in the device descriptor.
    parameter [15:0] USB_VID       = 16'h33AA,
    parameter [15:0] USB_PID       = 16'h0000,
    parameter [15:0] USB_BCDDEVICE = 16'h0000
    // Endpoint n occupies bits n*field_width +: field_width; PP_NUM == 0 disables it.
    ,parameter [16*2-1:0]  IN_EP_TYPE_P      = {26'd0, 2'b10, 2'b10, 2'b00}
    ,parameter [16*2-1:0]  OUT_EP_TYPE_P     = {24'd0, 2'b10, 2'b00, 2'b10, 2'b00}
    ,parameter [16*5-1:0]  IN_EP_BURST_P     = {65'd0, 5'd16, 5'd16, 5'd1}
    ,parameter [16*5-1:0]  OUT_EP_BURST_P    = {60'd0, 5'd16, 5'd0, 5'd16, 5'd1}
    ,parameter [16*16-1:0] IN_EP_MAX_SIZE_P  = {208'd0, 16'd1024, 16'd1024, 16'd1024}
    ,parameter [16*16-1:0] OUT_EP_MAX_SIZE_P = {192'd0, 16'd1024, 16'd0, 16'd2048, 16'd1024}
    ,parameter [16*8-1:0]  IN_EP_PP_NUM_P    = {104'd0, 8'd16, 8'd16, 8'd1}
    ,parameter [16*8-1:0]  OUT_EP_PP_NUM_P   = {96'd0, 8'd8, 8'd0, 8'd16, 8'd1}
    ,parameter AUTO_LGO_U3_EN = 0
    ,parameter integer EP1_IN_IDLE_LIMIT = 16
) (
    input  wire        pipe_clk,
    input  wire        reset_n,
    input  wire        local_power_good,
    input  wire        vbus_present_i,

    // PIPE RX
    input  wire [31:0] phy_pipe_rx_data,
    input  wire [3:0]  phy_pipe_rx_datak,
    input  wire        phy_pipe_rx_valid,
    input  wire        phy_rx_elecidle,
    input  wire [2:0]  phy_rx_status,
    input  wire        phy_phy_status,
    input  wire        phy_pwrpresent,

    // PIPE TX / control
    output wire [31:0] phy_pipe_tx_data,
    output wire [3:0]  phy_pipe_tx_datak,
    output wire        phy_tx_elecidle,
    output wire        phy_tx_detrx_lpbk,
    output wire        phy_det_req,
    output wire [1:0]  phy_power_down,
    output wire        phy_rx_polarity,
    output wire        phy_tx_oneszeros,
    output wire [1:0]  phy_tx_deemph,
    output wire [2:0]  phy_tx_margin,
    output wire        phy_tx_swing,
    output wire        phy_rx_termination,
    output wire        phy_rate,
    output wire        phy_elas_buf_mode,
    output wire        phy_reset_n_o,

    // status
    output wire        usb_attached,
    output wire        usb_configured,
    output wire [3:0]  user_stream_active,
    output wire [4:0]  ltssm_state_o,
    output wire [127:0] dbg_lfps,
    output wire [31:0]  dbg_train,
    output wire [5:0]   dbg_state,
    output wire [3:0]   dbg_first_cause,
    output wire [55:0]  dbg_u0_epoch,
    output wire [127:0] dbg_hp_tx,
    output wire         dbg_hp_tx_vld,
    output wire [55:0]  dbg_live_obs,
    output wire [98:0]  dbg_evt,
    output wire        dbg_dpp_pulse,
    output wire        dbg_eob_pulse,
    output wire        warm_or_hot_reset_o,
    output wire [7:0]  debug_status,
    // Bring-up observation: last committed EP0 request and its count.
    output wire [127:0] dbg_ep0_req,

    // user FIFOs (standard, non-FWFT)
    output wire        user_w_write_32_wren,
    output wire [31:0] user_w_write_32_data,
    input  wire        user_w_write_32_full,
    output wire        user_r_read_32_rden,
    input  wire [31:0] user_r_read_32_data,
    input  wire        user_r_read_32_empty,
    output wire        user_w_write_8_wren,
    output wire [7:0]  user_w_write_8_data,
    input  wire        user_w_write_8_full,
    output wire        user_r_read_8_rden,
    input  wire [7:0]  user_r_read_8_data,
    input  wire        user_r_read_8_empty
);

    // ------------------------------------------------------------------
    // EP0 request channel
    // ------------------------------------------------------------------
    wire        request_active;
    wire [7:0]  bmRequestType;
    wire [7:0]  bRequest;
    wire [15:0] wValue;
    wire [15:0] wIndex;
    wire [15:0] wLength;
    wire        request_commit;
    // Observation only: the header owning the current packet and its CRC verdict.
    wire        dbg_rx_dph_setup;
    wire [15:0] dbg_rx_dph_len;
    wire [3:0]  dbg_rx_dph_endp;
    wire [4:0]  dbg_rx_dph_seq;
    wire        dbg_rx_dpp_crcgood;
    wire        wait_user_commit_request;
    wire [15:0] in_ep_halt;
    wire [15:0] out_ep_halt;
    wire        ep0_stall_req;

    // ------------------------------------------------------------------
    // Per-endpoint user-layer <-> controller signals
    // ------------------------------------------------------------------
    wire        ep0_in_wr;
    wire [3:0]  ep0_in_mask;
    wire [13:0] ep0_in_addr;
    wire [31:0] ep0_in_data;
    wire        ep0_in_commit;
    wire [15:0] ep0_in_len;
    wire [13:0] ep0_out_addr;
    wire        ep0_out_clr;

    wire        ep1in_wr;
    wire [3:0]  ep1in_mask;
    wire [13:0] ep1in_addr;
    wire [31:0] ep1in_data;
    wire        ep1in_commit;
    wire [15:0] ep1in_len;
    wire [13:0] ep1out_addr;
    wire        ep1out_clr;

    wire        ep2in_wr;
    wire [3:0]  ep2in_mask;
    wire [13:0] ep2in_addr;
    wire [31:0] ep2in_data;
    wire        ep2in_commit;
    wire [15:0] ep2in_len;

    wire [13:0] ep3out_addr;
    wire        ep3out_clr;

    // ------------------------------------------------------------------
    // Controller endpoint arrays (unpacked, as expected by the vendor ports)
    // ------------------------------------------------------------------
    wire        tin_wr      [0:15];
    wire [3:0]  tin_mask    [0:15];
    wire [13:0] tin_addr    [0:15];
    wire [31:0] tin_data    [0:15];
    wire        tin_commit  [0:15];
    wire [15:0] tin_len     [0:15];
    wire        tin_ready   [0:15];
    wire        tin_done    [0:15];
    wire        tin_empty   [0:15];

    wire        tout_has    [0:15];
    wire [15:0] tout_len    [0:15];
    wire [13:0] tout_addr   [0:15];
    wire [31:0] tout_data   [0:15];
    wire        tout_clr    [0:15];

    genvar gi;
    generate
        for (gi = 4; gi < 16; gi = gi + 1) begin : g_unused_ep
            assign tin_wr[gi]     = 1'b0;
            assign tin_mask[gi]   = 4'b0000;
            assign tin_addr[gi]   = 14'd0;
            assign tin_data[gi]   = 32'd0;
            assign tin_commit[gi] = 1'b0;
            assign tin_len[gi]    = 16'd0;
            assign tout_addr[gi]  = 14'd0;
            assign tout_clr[gi]   = 1'b0;
        end
    endgenerate

    assign tin_wr[0]     = ep0_in_wr;
    assign tin_mask[0]   = ep0_in_mask;
    assign tin_addr[0]   = ep0_in_addr;
    assign tin_data[0]   = ep0_in_data;
    assign tin_commit[0] = ep0_in_commit;
    assign tin_len[0]    = ep0_in_len;
    assign tout_addr[0]  = ep0_out_addr;
    assign tout_clr[0]   = ep0_out_clr;

    assign tin_wr[1]     = ep1in_wr;
    assign tin_mask[1]   = ep1in_mask;
    assign tin_addr[1]   = ep1in_addr;
    assign tin_data[1]   = ep1in_data;
    assign tin_commit[1] = ep1in_commit;
    assign tin_len[1]    = ep1in_len;
    assign tout_addr[1]  = ep1out_addr;
    assign tout_clr[1]   = ep1out_clr;

    assign tin_wr[2]     = ep2in_wr;
    assign tin_mask[2]   = ep2in_mask;
    assign tin_addr[2]   = ep2in_addr;
    assign tin_data[2]   = ep2in_data;
    assign tin_commit[2] = ep2in_commit;
    assign tin_len[2]    = ep2in_len;

    assign tout_addr[3]  = ep3out_addr;
    assign tout_clr[3]   = ep3out_clr;

    // ------------------------------------------------------------------
    // Controller
    // ------------------------------------------------------------------
    wire [1:0] phy_power_down_w;
    wire [1:0] phy_tx_deemph_w;
    wire [2:0] phy_tx_margin_w;
    wire       attached;
    wire       warm_or_hot_reset;
    wire       host_requests_data_from_endpt;
    wire [3:0] host_requests_endpt_num;
    wire       itp_received;
    wire [7:0] debug_status_w;

    // VBUS handling: explicit, never floating in noVBUS mode.
    wire pwrpresent = USB3_VBUS_SENSE ? vbus_present_i : local_power_good;

    assign phy_power_down = phy_power_down_w;
    assign phy_tx_deemph  = phy_tx_deemph_w;
    assign phy_tx_margin  = phy_tx_margin_w;
    assign usb_attached   = attached;
    assign warm_or_hot_reset_o = warm_or_hot_reset;

    // Observation only: latch the last committed control request so the host's
    // wLength can be compared with the DP length the device actually returns.
    reg [63:0] ep0_req_q;
    reg [7:0]  ep0_req_cnt;
    // The header that owned the packet being committed, sampled at the same
    // edge as the request fields. A SETUP has setup=1 and len=8; anything else
    // means the EP0 latch bound this payload to a different header.
    reg [55:0] ep0_dph_q;
    wire [26:0] ep0_dph_now = {dbg_rx_dph_len, dbg_rx_dph_setup, dbg_rx_dph_endp,
                               dbg_rx_dph_seq, dbg_rx_dpp_crcgood};
    always @(posedge pipe_clk or negedge reset_n) begin
        if (!reset_n) begin
            ep0_req_q   <= 64'd0;
            ep0_req_cnt <= 8'd0;
            ep0_dph_q   <= 56'd0;
        end else if (request_commit) begin
            ep0_req_q   <= {bmRequestType, bRequest, wValue, wIndex, wLength};
            ep0_req_cnt <= ep0_req_cnt + 8'd1;
            ep0_dph_q   <= {8'hE0, 21'd0, ep0_dph_now};
        end
    end
    assign dbg_ep0_req = {ep0_req_q, ep0_dph_q, ep0_req_cnt};

    usb3_controller #(
        .IN_EP_TYPE_P      (IN_EP_TYPE_P),
        .OUT_EP_TYPE_P     (OUT_EP_TYPE_P),
        .IN_EP_BURST_P     (IN_EP_BURST_P),
        .OUT_EP_BURST_P    (OUT_EP_BURST_P),
        .IN_EP_MAX_SIZE_P  (IN_EP_MAX_SIZE_P),
        .OUT_EP_MAX_SIZE_P (OUT_EP_MAX_SIZE_P),
        .IN_EP_PP_NUM_P    (IN_EP_PP_NUM_P),
        .OUT_EP_PP_NUM_P   (OUT_EP_PP_NUM_P),
        .AUTO_LGO_U3_EN    (AUTO_LGO_U3_EN)
    ) u_controller (
        .phy_clk                (pipe_clk),
        .reset_n                (reset_n),
        .phy_pipe_rx_data       (phy_pipe_rx_data),
        .phy_pipe_rx_datak      (phy_pipe_rx_datak),
        .phy_pipe_rx_valid      (phy_pipe_rx_valid),
        .phy_pipe_tx_data       (phy_pipe_tx_data),
        .phy_pipe_tx_datak      (phy_pipe_tx_datak),
        .phy_reset_n            (phy_reset_n_o),
        .phy_tx_detrx_lpbk      (phy_tx_detrx_lpbk),
        .phy_det_req             (phy_det_req),
        .phy_tx_elecidle        (phy_tx_elecidle),
        .phy_rx_elecidle        (phy_rx_elecidle),
        .phy_rx_status          (phy_rx_status),
        .phy_power_down         (phy_power_down_w),
        .phy_phy_status         (phy_phy_status),
        .phy_pwrpresent         (pwrpresent),
        .phy_tx_oneszeros       (phy_tx_oneszeros),
        .phy_tx_deemph          (phy_tx_deemph_w),
        .phy_tx_margin          (phy_tx_margin_w),
        .phy_tx_swing           (phy_tx_swing),
        .phy_rx_polarity        (phy_rx_polarity),
        .phy_rx_termination     (phy_rx_termination),
        .phy_rate               (phy_rate),
        .phy_elas_buf_mode      (phy_elas_buf_mode),
        .warm_or_hot_reset      (warm_or_hot_reset),
        .host_requests_data_from_endpt (host_requests_data_from_endpt),
        .host_requests_endpt_num       (host_requests_endpt_num),
        .itp_received           (itp_received),
        .attached               (attached),
        .ep0_stall_req          (ep0_stall_req),
        .ltssm_state_o          (ltssm_state_o),
        .dbg_lfps_o             (dbg_lfps),
        .dbg_train_o            (dbg_train),
        .dbg_state_o             (dbg_state),
        .dbg_first_cause_o       (dbg_first_cause),
        .dbg_u0_epoch_o         (dbg_u0_epoch),
        .dbg_hp_tx_o            (dbg_hp_tx),
        .dbg_hp_tx_vld_o        (dbg_hp_tx_vld),
        .dbg_live_obs_o         (dbg_live_obs),
        .dbg_evt_o              (dbg_evt),
        .dbg_dpp_pulse          (dbg_dpp_pulse),
        .dbg_eob_pulse          (dbg_eob_pulse),

        .request_active         (request_active),
        .bmRequestType          (bmRequestType),
        .bRequest               (bRequest),
        .wValue                 (wValue),
        .wIndex                 (wIndex),
        .wLength                (wLength),
        .dbg_rx_dph_setup       (dbg_rx_dph_setup),
        .dbg_rx_dph_len         (dbg_rx_dph_len),
        .dbg_rx_dph_endp        (dbg_rx_dph_endp),
        .dbg_rx_dph_seq         (dbg_rx_dph_seq),
        .dbg_rx_dpp_crcgood     (dbg_rx_dpp_crcgood),
        .request_commit         (request_commit),
        .wait_user_commit_request (wait_user_commit_request),
        .in_ep_halt             (in_ep_halt),
        .out_ep_halt            (out_ep_halt),

        .transfer_in_mem_wr         (tin_wr),
        .transfer_in_mem_wr_mask    (tin_mask),
        .transfer_in_mem_wr_addr    (tin_addr),
        .transfer_in_mem_wr_data    (tin_data),
        .transfer_in_mem_commit     (tin_commit),
        .transfer_in_mem_commit_len (tin_len),
        .transfer_in_mem_ready      (tin_ready),
        .transfer_in_done           (tin_done),
        .transfer_in_mem_empty      (tin_empty),

        .transfer_out_mem_has_data  (tout_has),
        .transfer_out_mem_len       (tout_len),
        .transfer_out_mem_rd_addr   (tout_addr),
        .transfer_out_mem_rd_data   (tout_data),
        .transfer_out_mem_clr       (tout_clr)
    );

    // ------------------------------------------------------------------
    // Production user layer
    // ------------------------------------------------------------------
    usb3_app #(.USB3_VBUS_SENSE(USB3_VBUS_SENSE), .EP1_IN_IDLE_LIMIT(EP1_IN_IDLE_LIMIT),
                      .USB_VID(USB_VID),
                      .USB_PID(USB_PID), .USB_BCDDEVICE(USB_BCDDEVICE)) u_user (
        .clk                        (pipe_clk),
        .rst_n                      (reset_n),

        .request_active             (request_active),
        .bmRequestType              (bmRequestType),
        .bRequest                   (bRequest),
        .wValue                     (wValue),
        .wIndex                     (wIndex),
        .wLength                    (wLength),
        .request_commit             (request_commit),
        .wait_user_commit_request   (wait_user_commit_request),
        .in_ep_halt                 (in_ep_halt),
        .out_ep_halt                (out_ep_halt),
        .ep0_stall_req              (ep0_stall_req),

        .ep0_in_wr                  (ep0_in_wr),
        .ep0_in_mask                (ep0_in_mask),
        .ep0_in_addr                (ep0_in_addr),
        .ep0_in_data                (ep0_in_data),
        .ep0_in_commit              (ep0_in_commit),
        .ep0_in_len                 (ep0_in_len),
        .ep0_in_ready               (tin_ready[0]),
        .ep0_in_done                (tin_done[0]),
        .ep0_in_empty               (tin_empty[0]),
        .ep0_out_has_data           (tout_has[0]),
        .ep0_out_len                (tout_len[0]),
        .ep0_out_addr               (ep0_out_addr),
        .ep0_out_data               (tout_data[0]),
        .ep0_out_clr                (ep0_out_clr),

        .ep1in_wr                   (ep1in_wr),
        .ep1in_mask                 (ep1in_mask),
        .ep1in_addr                 (ep1in_addr),
        .ep1in_data                 (ep1in_data),
        .ep1in_commit               (ep1in_commit),
        .ep1in_len                  (ep1in_len),
        .ep1in_ready                (tin_ready[1]),
        .ep1in_done                 (tin_done[1]),
        .ep1in_empty                (tin_empty[1]),

        .ep1out_has_data            (tout_has[1]),
        .ep1out_len                 (tout_len[1]),
        .ep1out_addr                (ep1out_addr),
        .ep1out_data                (tout_data[1]),
        .ep1out_clr                 (ep1out_clr),

        .ep2in_wr                   (ep2in_wr),
        .ep2in_mask                 (ep2in_mask),
        .ep2in_addr                 (ep2in_addr),
        .ep2in_data                 (ep2in_data),
        .ep2in_commit               (ep2in_commit),
        .ep2in_len                  (ep2in_len),
        .ep2in_ready                (tin_ready[2]),
        .ep2in_done                 (tin_done[2]),
        .ep2in_empty                (tin_empty[2]),

        .ep3out_has_data            (tout_has[3]),
        .ep3out_len                 (tout_len[3]),
        .ep3out_addr                (ep3out_addr),
        .ep3out_data                (tout_data[3]),
        .ep3out_clr                 (ep3out_clr),

        .user_w_write_32_wren       (user_w_write_32_wren),
        .user_w_write_32_data       (user_w_write_32_data),
        .user_w_write_32_full       (user_w_write_32_full),
        .user_r_read_32_rden        (user_r_read_32_rden),
        .user_r_read_32_data        (user_r_read_32_data),
        .user_r_read_32_empty       (user_r_read_32_empty),
        .user_w_write_8_wren        (user_w_write_8_wren),
        .user_w_write_8_data        (user_w_write_8_data),
        .user_w_write_8_full        (user_w_write_8_full),
        .user_r_read_8_rden         (user_r_read_8_rden),
        .user_r_read_8_data         (user_r_read_8_data),
        .user_r_read_8_empty        (user_r_read_8_empty),

        .attached                   (attached),
        .warm_or_hot_reset          (warm_or_hot_reset),
        .phy_rx_status              (phy_rx_status),
        .user_stream_active         (user_stream_active),
        .usb_configured             (usb_configured),
        .debug_status               (debug_status_w)
    );

    assign debug_status = debug_status_w;

endmodule
