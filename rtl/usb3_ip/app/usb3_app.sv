// USB3 production user layer: EP0 standard + vendor requests, EP1 32-bit stream,
// EP2 IN / EP3 OUT 8-bit stream, standard (non-FWFT) user FIFO adaptation.
//
// Endpoint map (single source: docs/usb3_ip_port_contract.md):
//   EP1 IN  0x81 32-bit FPGA->host bulk bMaxBurst 15
//   EP1 OUT 0x01 32-bit host->FPGA bulk bMaxBurst 15
//   EP2 IN  0x82 8-bit  FPGA->host bulk bMaxBurst 15
//   EP3 OUT 0x03 8-bit  host->FPGA bulk bMaxBurst 15
//
// EP0 control transfers are handled in three explicit phases:
//   accept  : request_commit pulse only (SETUP accepted, no endpoint-buffer commit)
//   data    : endpoint-buffer writes/reads, committed once with the immutable total
//   status  : handled by the controller after the data phase
// The vendor request length is latched once (vnd_total) and never recomputed from
// a countdown, so B1 always reports the original byte length.
//
// Byte order: the vendor endpoint memories byte-swap once on the packet read path
// (usb3_in_buf.v / usb3_out_buf.v) and the link transmits the word
// most-significant byte first; a user word W written as-is therefore appears on
// the wire as b0 = W[7:0] (little-endian byte stream). The OUT read path applies
// the inverse, so the word read here is the little-endian host byte-stream word.

`timescale 1ns / 1ps

module usb3_app #(
    parameter USB3_VBUS_SENSE = 0,
    parameter integer IDLE_LIMIT = 16,
    parameter integer EP1_IN_IDLE_LIMIT = IDLE_LIMIT,
    parameter [15:0] USB_VID       = 16'h33AA,
    parameter [15:0] USB_PID       = 16'h0000,
    parameter [15:0] USB_BCDDEVICE = 16'h0000
) (
    input  wire        clk,
    input  wire        rst_n,

    // EP0 request channel
    input  wire        request_active,
    input  wire [7:0]  bmRequestType,
    input  wire [7:0]  bRequest,
    input  wire [15:0] wValue,
    input  wire [15:0] wIndex,
    input  wire [15:0] wLength,
    output wire        request_commit,
    input  wire        wait_user_commit_request,
    output wire [15:0] in_ep_halt,
    output wire [15:0] out_ep_halt,
    output wire        ep0_stall_req,

    // EP0 endpoint memory
    output wire        ep0_in_wr,
    output wire [3:0]  ep0_in_mask,
    output wire [13:0] ep0_in_addr,
    output wire [31:0] ep0_in_data,
    output wire        ep0_in_commit,
    output wire [15:0] ep0_in_len,
    input  wire        ep0_in_ready,
    input  wire        ep0_in_done,
    input  wire        ep0_in_empty,
    input  wire        ep0_out_has_data,
    input  wire [15:0] ep0_out_len,
    output wire [13:0] ep0_out_addr,
    input  wire [31:0] ep0_out_data,
    output wire        ep0_out_clr,

    // EP1 IN / EP1 OUT
    output wire        ep1in_wr,
    output wire [3:0]  ep1in_mask,
    output wire [13:0] ep1in_addr,
    output wire [31:0] ep1in_data,
    output wire        ep1in_commit,
    output wire [15:0] ep1in_len,
    input  wire        ep1in_ready,
    input  wire        ep1in_done,
    input  wire        ep1in_empty,
    input  wire        ep1out_has_data,
    input  wire [15:0] ep1out_len,
    output wire [13:0] ep1out_addr,
    input  wire [31:0] ep1out_data,
    output wire        ep1out_clr,

    // EP2 IN / EP3 OUT
    output wire        ep2in_wr,
    output wire [3:0]  ep2in_mask,
    output wire [13:0] ep2in_addr,
    output wire [31:0] ep2in_data,
    output wire        ep2in_commit,
    output wire [15:0] ep2in_len,
    input  wire        ep2in_ready,
    input  wire        ep2in_done,
    input  wire        ep2in_empty,
    input  wire        ep3out_has_data,
    input  wire [15:0] ep3out_len,
    output wire [13:0] ep3out_addr,
    input  wire [31:0] ep3out_data,
    output wire        ep3out_clr,

    // user FIFOs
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
    input  wire        user_r_read_8_empty,

    // status
    input  wire        attached,
    input  wire        warm_or_hot_reset,
    input  wire [2:0]  phy_rx_status,
    output wire [3:0]  user_stream_active,
    output wire        usb_configured,
    output wire [7:0]  debug_status
);

    localparam [7:0] VND_RAM_WR = 8'hB0;
    localparam [7:0] VND_RAM_RD = 8'hB1;
    localparam [7:0] VND_STREAM = 8'hB2;

    localparam [7:0] RT_VENDOR_OUT = 8'h40;
    localparam [7:0] RT_VENDOR_IN  = 8'hC0;
    // Microsoft WCID compatible-ID request: served by usb3_app_ctrl_xfer (GET_COM_ID in
    // usb3_app_ctrl_xfer.v), not by this vendor engine. It must pass through to the
    // controller instead of being classified as an unsupported vendor request.
    localparam [7:0] WCID_GET_COM_ID = 8'hEE;

    // ------------------------------------------------------------------
    // usb3_app_ctrl_xfer (standard requests)
    // ------------------------------------------------------------------
    wire        ctl_commit;
    wire [7:0]  current_config_value;
    wire        ctl_in_wr;
    wire [3:0]  ctl_in_mask;
    wire [13:0] ctl_in_addr;
    wire [31:0] ctl_in_data;
    wire        ctl_in_commit;
    wire [15:0] ctl_in_len;
    wire [13:0] ctl_out_addr;
    wire        ctl_out_clr;
    wire [15:0] ctl_in_halt;
    wire [15:0] ctl_out_halt;

    // Dispatch by the full request type, not only by bRequest code:
    //   standard (00) -> usb3_app_ctrl_xfer, the single WCID request -> usb3_app_ctrl_xfer
    //   the three contract vendor requests -> this vendor engine
    //   anything else (class, reserved, unknown vendor) -> real STALL TP
    wire is_std_type    = (bmRequestType[6:5] == 2'b00);
    wire is_vendor_type = (bmRequestType[6:5] == 2'b10);
    wire is_vnd_known   = is_vendor_type && ((bRequest == VND_RAM_WR) || (bRequest == VND_RAM_RD) ||
                                             (bRequest == VND_STREAM));
    // Microsoft compatible-ID request is exactly this one shape (MS OS 1.0):
    // bmRequestType C0, bRequest EE, wValue 0, wIndex 4. Any other EE request is
    // not a licence to bypass the unknown-request STALL.
    wire is_vnd_ctl     = (bmRequestType == RT_VENDOR_IN) && (bRequest == WCID_GET_COM_ID) &&
                          (wValue == 16'd0) && (wIndex == 16'd4);
    wire vnd_seen       = request_active & is_vnd_known;
    wire req_unsup      = request_active & ~(is_std_type | is_vnd_known | is_vnd_ctl);
    // SET_CONFIGURATION with a value other than 0/1 is not a legal configuration
    // (one configuration exists); it must be refused, and usb3_app_ctrl_xfer must
    // not see it (otherwise it would commit configuration_value=2).
    wire is_bad_std_cfg = is_std_type && (bRequest == 8'h09) && (wValue > 16'd1);
    wire ctl_request_active = request_active & ((is_std_type & ~is_bad_std_cfg) | is_vnd_ctl);

    // ------------------------------------------------------------------
    // Vendor request engine
    // ------------------------------------------------------------------
    localparam [3:0] V_IDLE   = 4'd0;
    localparam [3:0] V_ACCEPT = 4'd1;
    localparam [3:0] V_IN     = 4'd2;
    localparam [3:0] V_INCMT  = 4'd3;
    localparam [3:0] V_OUTWT  = 4'd4;
    localparam [3:0] V_OUTRD  = 4'd5;
    localparam [3:0] V_OUTCAP = 4'd6;
    localparam [3:0] V_OUTBYT = 4'd7;
    localparam [3:0] V_OUTCLR = 4'd8;
    localparam [3:0] V_STALL  = 4'd9;
    localparam [3:0] V_RLS    = 4'd10;   // release EP0 ownership one cycle after the last pulse
    localparam [3:0] V_OUTADR = 4'd11;   // drive the registered read address

    reg [7:0]  ram32 [0:31];
    reg [3:0]  v_state;
    reg [7:0]  v_req;
    reg [7:0]  v_rt;          // bmRequestType latched
    reg [15:0] v_off;         // wIndex (0..31)
    reg [5:0]  v_total;       // immutable byte count for this request
    reg [5:0]  v_done;        // bytes already moved
    reg [13:0] v_addr;        // EP0 memory word address
    reg        v_owner;       // vendor engine owns the EP0 buffers
    reg        v_req_cmt;     // accept-phase request_commit
    reg        v_in_cmt;      // data-phase endpoint commit
    reg        v_in_wr;
    reg [31:0] v_in_data;
    reg [13:0] v_out_addr;
    reg        v_out_clr;
    reg [31:0] v_cap;         // captured OUT word
    reg [2:0]  v_byte;        // byte index within v_cap
    reg [2:0]  v_byte_n;      // bytes valid in v_cap
    reg        v_stall;
    reg [3:0]  v_stream_val;
    reg        v_stream_set;
    reg [15:0] v_wvalue;      // wValue latched with the setup request
    reg [3:0]  stream_en;     // stream enable bits (single driver)

    wire [3:0] v_stream_value = v_wvalue[3:0];

    // Byte assembly for B1: 4 consecutive bytes starting at wIndex + v_done.
    wire [5:0]  b_base = {1'b0, v_off[4:0]} + v_done;
    wire [5:0]  b_i0 = b_base;
    wire [5:0]  b_i1 = b_base + 6'd1;
    wire [5:0]  b_i2 = b_base + 6'd2;
    wire [5:0]  b_i3 = b_base + 6'd3;
    wire [31:0] b_word = { (b_i3 < 6'd32) ? ram32[b_i3[4:0]] : 8'd0,
                           (b_i2 < 6'd32) ? ram32[b_i2[4:0]] : 8'd0,
                           (b_i1 < 6'd32) ? ram32[b_i1[4:0]] : 8'd0,
                           (b_i0 < 6'd32) ? ram32[b_i0[4:0]] : 8'd0 };

    // Request validation (strict: out-of-window requests are refused, not truncated)
    wire req_off_ok  = (wIndex <= 16'd31) && (wLength != 16'd0) && (wLength <= 16'd32) &&
                       (({1'b0, wIndex[5:0]} + {1'b0, wLength[5:0]}) <= 17'd32);
    wire v_ok_wr     = (bRequest == VND_RAM_WR) && (bmRequestType == RT_VENDOR_OUT) && req_off_ok;
    wire v_ok_rd     = (bRequest == VND_RAM_RD) && (bmRequestType == RT_VENDOR_IN)  && req_off_ok;
    wire v_ok_stream = (bRequest == VND_STREAM) && (bmRequestType == RT_VENDOR_OUT) && (wLength == 16'd0);
    // Refused request: an unknown/class/reserved request, or a known vendor
    // request with illegal parameters. request_active is only a one-cycle pulse
    // (usb3_ep0.v), so the refusal must be held until the EP0 releases the
    // request (wait_user_commit_request falls when the protocol sends the STALL).
    // Dropping it with request_active left the later data/status stage to ACK --
    // observed on the wire for B0 off=30 len=8.
    wire req_refused_now = request_active &
         ( is_bad_std_cfg |
           (~(is_std_type | is_vnd_known | is_vnd_ctl)) |
           ( is_vendor_type & is_vnd_known &
             !((bRequest == VND_RAM_WR && v_ok_wr) ||
               (bRequest == VND_RAM_RD && v_ok_rd) ||
               (bRequest == VND_STREAM && v_ok_stream)) ) );

    reg v_stall_hold;
    reg v_stall_seen_wait;
    always @ (posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            v_stall_hold      <= 1'b0;
            v_stall_seen_wait <= 1'b0;
        end
        else if (request_active) begin
            v_stall_hold      <= req_refused_now;
            v_stall_seen_wait <= 1'b0;
        end
        else if (wait_user_commit_request) begin
            v_stall_seen_wait <= 1'b1;
        end
        else if (v_stall_seen_wait) begin
            // the EP0 released the request (protocol sent the STALL TP)
            v_stall_hold      <= 1'b0;
            v_stall_seen_wait <= 1'b0;
        end
    end
    // OUT packet byte count for B0 (immutable once the data packet is seen)
    wire [5:0] out_pkt_bytes = (ep0_out_len[5:0] > v_total) ? v_total : ep0_out_len[5:0];

    // ram32 is plain storage (no reset) so it maps to distributed RAM.
    always @ (posedge clk) begin
        if (rst_n && v_state == V_OUTBYT)
            ram32[v_off[4:0] + v_done[4:0]] <= v_cap[{v_byte, 3'b000} +: 8];
    end

    always @ (posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            v_state      <= V_IDLE;
            v_req        <= 8'h00;
            v_rt         <= 8'h00;
            v_off        <= 16'd0;
            v_total      <= 6'd0;
            v_done       <= 6'd0;
            v_addr       <= 14'd0;
            v_owner      <= 1'b0;
            v_req_cmt    <= 1'b0;
            v_in_cmt     <= 1'b0;
            v_in_wr      <= 1'b0;
            v_in_data    <= 32'd0;
            v_out_addr   <= 14'd0;
            v_out_clr    <= 1'b0;
            v_cap        <= 32'd0;
            v_byte       <= 3'd0;
            v_byte_n     <= 3'd0;
            v_stall      <= 1'b0;
            v_stream_val <= 4'd0;
            v_stream_set <= 1'b0;
            v_wvalue     <= 16'd0;
        end
        else begin
            v_req_cmt    <= 1'b0;
            v_in_cmt     <= 1'b0;
            v_in_wr      <= 1'b0;
            v_out_clr    <= 1'b0;
            v_stream_set <= 1'b0;

            case (v_state)
            V_IDLE: begin
                v_done  <= 6'd0;
                v_addr  <= 14'd0;
                v_byte  <= 3'd0;
                if (vnd_seen) begin
                    v_wvalue <= wValue;
                    v_req <= bRequest;
                    v_rt  <= bmRequestType;
                    v_off <= wIndex;
                    v_owner <= 1'b1;
                    if ((bRequest == VND_RAM_WR && v_ok_wr) ||
                        (bRequest == VND_RAM_RD && v_ok_rd) ||
                        (bRequest == VND_STREAM && v_ok_stream)) begin
                        v_total <= (bRequest == VND_STREAM) ? 6'd0 : wLength[5:0];
                        v_state <= V_ACCEPT;
                    end
                    else begin
                        v_total <= 6'd0;
                        v_stall <= 1'b1;      // refused: real STALL at protocol level
                        v_state <= V_STALL;
                    end
                end
            end

            // Accept phase: request_commit only, no endpoint-buffer commit.
            V_ACCEPT: begin
                v_req_cmt <= 1'b1;
                case (v_req)
                    VND_RAM_RD: v_state <= V_IN;
                    VND_RAM_WR: v_state <= V_OUTWT;
                    default: begin
                        v_stream_val <= v_stream_value;
                        v_stream_set <= 1'b1;
                        v_owner      <= 1'b0;
                        v_state      <= V_IDLE;
                    end
                endcase
            end

            // B1 data phase: the endpoint memory writes the word present on the
            // muxed port during the cycle ep0_in_wr is high. v_addr therefore
            // advances only on the cycle after a write cycle, so the first word
            // lands at address 0. Writes also wait for ep0_in_ready.
            V_IN: begin
                if (v_done >= v_total) begin
                    v_state <= V_INCMT;
                end
                else if (ep0_in_ready) begin
                    // The word present while v_in_wr is high is the one written; the
                    // address and byte count advance only after such a cycle. The
                    // strobe is asserted unconditionally while bytes remain so that
                    // 1..4-byte transfers also produce their single write cycle.
                    v_in_wr   <= 1'b1;
                    v_in_data <= b_word;
                    if (v_in_wr) begin
                        v_addr <= v_addr + 14'd1;
                        v_done <= (v_total - v_done <= 6'd4) ? v_total : (v_done + 6'd4);
                    end
                end
            end
            V_INCMT: begin
                v_in_wr  <= 1'b0;
                v_in_cmt <= 1'b1;
                v_state  <= V_RLS;
            end
            V_RLS: begin
                v_owner <= 1'b0;
                v_state <= V_IDLE;
            end

            // B0 data phase: the endpoint OUT memory has a registered read, so the
            // address is driven for one cycle (V_OUTADR), held while the data is
            // returned (V_OUTRD), and only then captured (V_OUTCAP).
            V_OUTWT: begin
                if (ep0_out_has_data) begin
                    v_total   <= out_pkt_bytes;
                    v_byte_n  <= (out_pkt_bytes >= 6'd4) ? 3'd4 : out_pkt_bytes[2:0];
                    v_byte    <= 3'd0;
                    v_state   <= V_OUTADR;
                end
            end
            V_OUTADR: begin
                v_out_addr <= v_addr;
                v_state    <= V_OUTRD;
            end
            V_OUTRD: begin
                v_state <= V_OUTCAP;
            end
            V_OUTCAP: begin
                v_cap      <= ep0_out_data;
                v_addr     <= v_addr + 14'd1;
                v_state    <= V_OUTBYT;
            end
            V_OUTBYT: begin
                // One RAM byte per cycle: byte (v_off + v_done) of the 32-byte
                // window, written by the reset-free ram32 process above.
                v_done  <= v_done + 6'd1;
                v_byte  <= v_byte + 3'd1;
                if (v_done + 6'd1 >= v_total) begin
                    v_state <= V_OUTCLR;
                end
                else if (v_byte + 3'd1 >= v_byte_n) begin
                    v_byte   <= 3'd0;
                    v_state  <= V_OUTADR;
                end
            end
            V_OUTCLR: begin
                v_out_clr <= 1'b1;
                v_state   <= V_RLS;
            end

            V_STALL: begin
                v_stall <= 1'b1;
                if (!vnd_seen && !request_active)
                    v_state <= V_IDLE;
            end
            default: v_state <= V_IDLE;
            endcase

            // Data phases are self-timed and must not be aborted by a request
            // channel change; only a refused request tracks request_active.
            if (!request_active && v_state == V_STALL) begin
                v_stall <= 1'b0;
                v_owner <= 1'b0;   // release the EP0 mux for the next request
                v_state <= V_IDLE;
            end
        end
    end


    // ------------------------------------------------------------------
    // EP0 mux (vendor engine vs usb3_app_ctrl_xfer)
    // ------------------------------------------------------------------
    assign ep0_in_wr     = v_owner ? v_in_wr      : ctl_in_wr;
    assign ep0_in_mask   = v_owner ? 4'b0000      : ctl_in_mask;
    assign ep0_in_addr   = v_owner ? v_addr       : ctl_in_addr;
    // During the B1 data phase the word for the address currently on the port must
    // be present in the write cycle, so it is taken combinationally from the RAM
    // at the byte offset being written (b_word uses v_done, which only advances
    // after a write cycle).
    assign ep0_in_data   = v_owner ? ((v_state == V_IN) ? b_word : v_in_data) : ctl_in_data;
    assign ep0_in_commit = v_owner ? v_in_cmt     : ctl_in_commit;
    assign ep0_in_len    = v_owner ? {10'd0, v_total} : ctl_in_len;
    assign ep0_out_addr  = v_owner ? v_out_addr   : ctl_out_addr;
    assign ep0_out_clr   = v_owner ? v_out_clr    : ctl_out_clr;

    assign request_commit = v_req_cmt | ctl_commit;
    assign ep0_stall_req  = v_stall | v_stall_hold;

    usb3_app_ctrl_xfer #(.USB_VID(USB_VID), .USB_PID(USB_PID), .USB_BCDDEVICE(USB_BCDDEVICE)) u_ctrl_xfer (
        .clk                        (clk),
        .rst_n                      (rst_n),
        .request_active             (ctl_request_active),
        .bmRequestType              (bmRequestType),
        .bRequest                   (bRequest),
        .wValue                     (wValue),
        .wIndex                     (wIndex),
        .wLength                    (wLength),
        .request_commit             (ctl_commit),
        .wait_user_commit_request   (wait_user_commit_request),
        .in_ep_halt                 (ctl_in_halt),
        .out_ep_halt                (ctl_out_halt),
        .warm_or_hot_reset          (warm_or_hot_reset),
        .transfer_in_mem_wr         (ctl_in_wr),
        .transfer_in_mem_wr_mask    (ctl_in_mask),
        .transfer_in_mem_wr_addr    (ctl_in_addr),
        .transfer_in_mem_wr_data    (ctl_in_data),
        .transfer_in_mem_commit     (ctl_in_commit),
        .transfer_in_mem_commit_len (ctl_in_len),
        .transfer_in_mem_ready      (ep0_in_ready),
        .transfer_in_done           (ep0_in_done),
        .transfer_out_mem_has_data  (ep0_out_has_data),
        .transfer_out_mem_len       (ep0_out_len),
        .transfer_out_mem_rd_addr   (ctl_out_addr),
        .transfer_out_mem_rd_data   (ep0_out_data),
        .transfer_out_mem_clr       (ctl_out_clr),
        .current_config_value       (current_config_value),
        .set_interface              (),
        .set_interface_num          (),
        .set_interface_alt_setting  ()
    );

    // ------------------------------------------------------------------
    // Stream enable: single driver. Cleared by USB reset and by every
    // SET_CONFIGURATION request (not only by a value change).
    // ------------------------------------------------------------------
    wire ctl_set_config = (ctl_commit && (bRequest == 8'h09) && (bmRequestType[6:5] == 2'b00));

    always @ (posedge clk or negedge rst_n) begin
        if (!rst_n)
            stream_en <= 4'd0;
        else if (warm_or_hot_reset || ctl_set_config)
            stream_en <= 4'd0;
        else if (v_stream_set)
            stream_en <= v_stream_val;
    end

    // A stream-disabled endpoint must not ACK and drop host data: it answers with
    // a real STALL TP (halt) until B2 re-enables it. EP0 is never masked.
    wire [15:0] halt_in_mask  = (user_stream_active[0] ? 16'd0 : (16'd1 << 1)) |
                                (user_stream_active[2] ? 16'd0 : (16'd1 << 2));
    wire [15:0] halt_out_mask = (user_stream_active[1] ? 16'd0 : (16'd1 << 1)) |
                                (user_stream_active[3] ? 16'd0 : (16'd1 << 3));
    assign in_ep_halt  = ctl_in_halt  | halt_in_mask;
    assign out_ep_halt = ctl_out_halt | halt_out_mask;

    wire configured = (current_config_value != 8'd0);
    assign usb_configured = configured;
    assign user_stream_active[0] = stream_en[0] & configured;
    assign user_stream_active[1] = stream_en[1] & configured;
    assign user_stream_active[2] = stream_en[2] & configured;
    assign user_stream_active[3] = stream_en[3] & configured;

    // ------------------------------------------------------------------
    // Stream adapters
    // ------------------------------------------------------------------
    wire ep1in_flush, ep2in_flush, ep1out_resid;
    wire [31:0] ep3_wdata;

    usb3_app_ep_in #(.BYTE_MODE(0), .MAX_BYTES(1024), .IDLE_LIMIT(EP1_IN_IDLE_LIMIT)) ep1in_adapter (
        .clk(clk), .rst_n(rst_n), .enable(user_stream_active[0]),
        .rd_en(user_r_read_32_rden), .rd_data(user_r_read_32_data), .rd_empty(user_r_read_32_empty),
        .wr(ep1in_wr), .wr_mask(ep1in_mask), .wr_addr(ep1in_addr), .wr_data(ep1in_data),
        .commit(ep1in_commit), .commit_len(ep1in_len),
        .mem_ready(ep1in_ready), .mem_done(ep1in_done), .mem_empty(ep1in_empty),
        .idle_flush(ep1in_flush)
    );

    usb3_app_ep_in #(.BYTE_MODE(1), .MAX_BYTES(1024), .IDLE_LIMIT(IDLE_LIMIT)) ep2in_adapter (
        .clk(clk), .rst_n(rst_n), .enable(user_stream_active[2]),
        .rd_en(user_r_read_8_rden), .rd_data({24'd0, user_r_read_8_data}), .rd_empty(user_r_read_8_empty),
        .wr(ep2in_wr), .wr_mask(ep2in_mask), .wr_addr(ep2in_addr), .wr_data(ep2in_data),
        .commit(ep2in_commit), .commit_len(ep2in_len),
        .mem_ready(ep2in_ready), .mem_done(ep2in_done), .mem_empty(ep2in_empty),
        .idle_flush(ep2in_flush)
    );

    usb3_app_ep_out #(.BYTE_MODE(0)) ep1out_adapter (
        .clk(clk), .rst_n(rst_n), .enable(user_stream_active[1]),
        .has_data(ep1out_has_data), .len(ep1out_len),
        .rd_addr(ep1out_addr), .rd_data(ep1out_data), .clr(ep1out_clr),
        .wr_en(user_w_write_32_wren), .wr_data(user_w_write_32_data), .full(user_w_write_32_full),
        .residual(ep1out_resid)
    );

    assign user_w_write_8_data = ep3_wdata[7:0];

    usb3_app_ep_out #(.BYTE_MODE(1), .MAX_BYTES(1024)) ep3out_adapter (
        .clk(clk), .rst_n(rst_n), .enable(user_stream_active[3]),
        .has_data(ep3out_has_data), .len(ep3out_len),
        .rd_addr(ep3out_addr), .rd_data(ep3out_data), .clr(ep3out_clr),
        .wr_en(user_w_write_8_wren), .wr_data(ep3_wdata), .full(user_w_write_8_full),
        .residual()
    );

    // ------------------------------------------------------------------
    // Sticky debug status
    // ------------------------------------------------------------------
    reg [7:0] dbg;
    assign debug_status = dbg;

    always @ (posedge clk or negedge rst_n) begin
        if (!rst_n)
            dbg <= 8'd0;
        else if (warm_or_hot_reset)
            dbg <= 8'd0;
        else begin
            if (phy_rx_status == 3'b101)                              dbg[0] <= 1'b1;
            if (phy_rx_status == 3'b110)                              dbg[1] <= 1'b1;
            if (phy_rx_status == 3'b100 || phy_rx_status == 3'b111)    dbg[2] <= 1'b1;
            if (ep1out_resid)                                         dbg[3] <= 1'b1;
            if (ep1in_flush || ep2in_flush)                           dbg[4] <= 1'b1;
            if (v_stall && v_req != VND_STREAM)                       dbg[5] <= 1'b1;
            if (req_unsup)                                            dbg[6] <= 1'b1;
        end
    end

`ifdef USB3_ILA_DEBUG
    // OUT-STALL diagnostic nets (ILA build only; no functional fan-out).
    (* mark_debug = "true", dont_touch = "true" *) wire [3:0] dbgoa_stream_en  = stream_en;
    (* mark_debug = "true", dont_touch = "true" *) wire       dbgoa_configured = configured;
`endif

endmodule
