
module usb3_protocol #(
    parameter [16*2-1:0]  IN_EP_TYPE_P      = {26'd0, 2'b10, 2'b10, 2'b00},
    parameter [16*2-1:0]  OUT_EP_TYPE_P     = {24'd0, 2'b10, 2'b00, 2'b10, 2'b00},
    parameter [16*5-1:0]  IN_EP_BURST_P     = {65'd0, 5'd16, 5'd16, 5'd1},
    parameter [16*5-1:0]  OUT_EP_BURST_P    = {60'd0, 5'd16, 5'd0, 5'd16, 5'd1},
    parameter [16*16-1:0] IN_EP_MAX_SIZE_P  = {208'd0, 16'd1024, 16'd1024, 16'd1024},
    parameter [16*16-1:0] OUT_EP_MAX_SIZE_P = {192'd0, 16'd1024, 16'd0, 16'd2048, 16'd1024},
    parameter [16*8-1:0]  IN_EP_PP_NUM_P    = {104'd0, 8'd8, 8'd8, 8'd1},
    parameter [16*8-1:0]  OUT_EP_PP_NUM_P   = {96'd0, 8'd8, 8'd0, 8'd8, 8'd1}
) (

    input	wire			slow_clk
	,input	wire			local_clk
	,input	wire			ext_clk
	,input	wire			reset_n
	,input	wire	[4:0]	ltssm_state

	// ========================================= 		link interface
	
	// received tp 
	,input	wire			rx_tp
	,input	wire			rx_tp_hosterr
	,input	wire			rx_tp_retry
	,input	wire			rx_tp_d
	,input	wire			rx_tp_pktpend
	,input	wire	[3:0]	rx_tp_subtype
	,input	wire	[3:0]	rx_tp_endp
	,input	wire	[4:0]	rx_tp_nump
	,input	wire	[4:0]	rx_tp_seq
	,input	wire	[15:0]rx_tp_stream

	// receive dph 
	,input	wire			rx_dph
	,input	wire			rx_dph_eob
	,input	wire			rx_dph_setup
	,input	wire			rx_dph_pktpend
	,input	wire	[3:0]	rx_dph_endp
	,input	wire	[4:0]	rx_dph_seq
	,input	wire	[15:0]rx_dph_len
	,input	wire			rx_dpp_start
	,input	wire			rx_dpp_done
	,input	wire			rx_dpp_crcgood
	,input  wire			rx_in_dpp_wasready 


	// send ACK tp 
	,output	reg				tx_tp_a
	,output	reg				tx_tp_a_retry
	,output	reg				tx_tp_a_dir
	,output	reg		[3:0]	tx_tp_a_subtype
	,output	reg		[3:0]	tx_tp_a_endp
	,output	reg		[4:0]	tx_tp_a_nump
	,output	reg		[4:0]	tx_tp_a_seq
	,output	reg		[15:0]tx_tp_a_stream
	,input	wire			   tx_tp_a_ack

	// send  Control transfer tp
	,output	reg				tx_tp_b
	,output	reg				tx_tp_b_retry
	,output	reg				tx_tp_b_dir
	,output	reg		[3:0]	tx_tp_b_subtype
	,output	reg		[3:0]	tx_tp_b_endp
	,output	reg		[4:0]	tx_tp_b_nump
	,output	reg		[4:0]	tx_tp_b_seq
	,output	reg		[15:0]tx_tp_b_stream
	,input	wire			   tx_tp_b_ack

	// send  NRDY tp
	,output	reg				tx_tp_c
	,output	reg				tx_tp_c_retry
	,output	reg				tx_tp_c_dir
	,output	reg		[3:0]	tx_tp_c_subtype
	,output	reg		[3:0]	tx_tp_c_endp
	,output	reg		[4:0]	tx_tp_c_nump
	,output	reg		[4:0]	tx_tp_c_seq
	,output	reg		[15:0]tx_tp_c_stream
	,input	wire			   tx_tp_c_ack

	// send  PING_RSP tp
	,output	reg				   tx_tp_d
	,output	reg				   tx_tp_d_retry
	,output	reg				   tx_tp_d_dir
	,output	reg		[3:0]	   tx_tp_d_subtype
	,output	reg		[3:0]	   tx_tp_d_endp
	,output	reg		[4:0]	   tx_tp_d_nump
	,output	reg		[4:0]	   tx_tp_d_seq
	,output	reg		[15:0]	tx_tp_d_stream
	,input	wire			      tx_tp_d_ack
   
	// sent  dpp 
	,output	reg				tx_dph
	,output	reg				tx_dph_eob
	,output	reg				tx_dph_dir
	,output	reg		[3:0]	tx_dph_endp
	,output	reg		[4:0]	tx_dph_seq
	,output	reg		[15:0]tx_dph_len
	,input	wire			   tx_dpp_ack
	,input	wire			   tx_dpp_done
	,output reg				   tx_dph_iso_0
	
	// receive dpp 
	,input	wire	[9:0]	   buf_in_addr
	,input	wire	[31:0]   buf_in_data
	,input	wire			   buf_in_wren
	,output	reg 			   buf_in_ready
	,input	wire			   buf_in_commit
	,input	wire	[10:0]	buf_in_commit_len

	// send dpp 
	,output  reg      [31:0] buf_out_q 
	,input	wire			    buf_out_arm
	,input   wire			    buf_out_rden
	
	// protocol signals 
	,output wire 			set_device_low_power_state 
	,input	wire			set_device_low_power_state_ack 

	
	// protocol error report 
	,output	reg				err_miss_rx
	,output	reg				err_miss_tx
	,output	reg				err_tp_subtype
	,output	reg				err_missed_dpp_start
	,output	reg				err_missed_dpp_done	
	
	,output reg			[6:0]	dev_address 
	
	// ========================================== external interface
	
	,output	reg warm_or_hot_reset 
	
	,output wire  host_requests_data_from_endpt  
	,output wire  [3:0] host_requests_endpt_num
	
	// requests
	,output wire			   request_active 	
	,output wire	[7:0]	   bmRequestType	
	,output wire	[7:0]	   bRequest		
	,output wire	[15:0]	wValue			
	,output wire	[15:0]	wIndex			
	,output wire	[15:0]	wLength		
	,input  wire         request_commit
	,output wire         wait_user_commit_request
    ,input  wire [15:0]  in_ep_halt 
    ,input  wire [15:0]  out_ep_halt 
	
	// ep IN  
   ,input  wire        transfer_in_mem_wr          [0:15]    
   ,input  wire [3:0]  transfer_in_mem_wr_mask     [0:15]  
   ,input  wire [13:0] transfer_in_mem_wr_addr     [0:15]  	
   ,input  wire [31:0] transfer_in_mem_wr_data     [0:15]  		 	
   ,input  wire        transfer_in_mem_commit      [0:15]  		
   ,input  wire [15:0] transfer_in_mem_commit_len  [0:15]  	
   ,output wire        transfer_in_mem_ready       [0:15]  
   ,output wire        transfer_in_done            [0:15]
   ,output wire        transfer_in_mem_empty       [0:15]
   
   ,output wire        transfer_out_mem_has_data   [0:15]    
   ,output wire [15:0] transfer_out_mem_len        [0:15] 
   ,input  wire [13:0] transfer_out_mem_rd_addr    [0:15] 
   ,output wire [31:0] transfer_out_mem_rd_data    [0:15] 
   ,input  wire        transfer_out_mem_clr        [0:15]

   // Protocol-level STALL request from the user layer. Asserted (level) while the
   // user refuses the pending setup request; it is sampled by usb3_ep0 together
   // with wait_user_commit_request so a real STALL transaction packet is sent.
   ,input  wire        user_ep0_stall

   // Live protocol observation for EP1 (no freeze). Layout in
   // test/usb3_rx256_schema.json "link_live_obs_layout" (bits 28..55).
   ,output wire [27:0] dbg_prot_live
   ,output wire       dbg_dpp_pulse
   ,output wire       dbg_eob_pulse
   // Per-cycle protocol events for the IN event recorder (observation only):
   // [28:0]  received header {kind 2: 0 none 1 TP 2 DPH, fields 27}
   // [30:29] received DPP {done, CRC good}
   // [61:31] sent {kind 2: 0 none 1 DP header 2 TP, TP channel 2, fields 27}
   ,output wire [61:0] dbg_prot_evt
 
	
);

// Constant unpacking keeps endpoint n in the low-to-high vector entry n.
typedef int ep_table_t [0:15];
function automatic ep_table_t unpack_ep_table(
    input logic [255:0] table_bits,
    input int field_width
);
    for (int ep = 0; ep < 16; ep = ep + 1)
        unpack_ep_table[ep] = int'(table_bits >> (ep * field_width)) & ((1 << field_width) - 1);
endfunction

function automatic ep_table_t enabled_ep_table(input logic [127:0] pp_num);
    for (int ep = 0; ep < 16; ep = ep + 1)
        enabled_ep_table[ep] = (pp_num[ep*8 +: 8] != 0);
endfunction

localparam int IN_EP_TYPE [0:15] = unpack_ep_table(IN_EP_TYPE_P, 2);
localparam int OUT_EP_TYPE [0:15] = unpack_ep_table(OUT_EP_TYPE_P, 2);
localparam int IN_EP_DEF [0:15] = enabled_ep_table(IN_EP_PP_NUM_P);
localparam int OUT_EP_DEF [0:15] = enabled_ep_table(OUT_EP_PP_NUM_P);
localparam int IN_EP_BURST [0:15] = unpack_ep_table(IN_EP_BURST_P, 5);
localparam int OUT_EP_BURST [0:15] = unpack_ep_table(OUT_EP_BURST_P, 5);
localparam int IN_EP_TRANSFER_MAX_SIZE [0:15] = unpack_ep_table(IN_EP_MAX_SIZE_P, 16);
localparam int OUT_EP_TRANSFER_MAX_SIZE [0:15] = unpack_ep_table(OUT_EP_MAX_SIZE_P, 16);
localparam int IN_EP_MEM_PP_NUM [0:15] = unpack_ep_table(IN_EP_PP_NUM_P, 8);
localparam int OUT_EP_MEM_PP_NUM [0:15] = unpack_ep_table(OUT_EP_PP_NUM_P, 8);
function automatic logic [15:0] enabled_ep_mask(input logic [127:0] pp_num);
    for (int ep = 0; ep < 16; ep = ep + 1)
        enabled_ep_mask[ep] = (pp_num[ep*8 +: 8] != 0);
endfunction
localparam logic [15:0] IN_EP_EN_MASK  = enabled_ep_mask(IN_EP_PP_NUM_P);
localparam logic [15:0] OUT_EP_EN_MASK = enabled_ep_mask(OUT_EP_PP_NUM_P);

genvar i ;

reg		[3:0]	rx_endp;
reg		[3:0]	tx_endp;
reg		[3:0]	ep_rdy_num;
reg				ep_dir ;
reg [15:0] wt_in_ep_rdy ;
reg [15:0] wt_out_ep_rdy ;
reg host_requests_data ;
reg [3:0] host_requests_endpt ;
reg [10:0] buf_out_len_latch ;
reg [10:0] buf_out_len ;
reg  buf_out_has_data ;
reg [15:0] transfer_out_lpf ;
reg [3:0] stall_ep ;
reg [4:0] rty_seq_latch ;

localparam CTRL = 2'b00 ;
localparam ISO  = 2'b01 ;
localparam BULK = 2'b10 ;
localparam INT  = 2'b11 ;

assign  		host_requests_data_from_endpt  = host_requests_data ;
assign  	 	host_requests_endpt_num        = host_requests_endpt ;

					
`include "usb3_const.vh"	
	

	reg		[4:0]	rx_state;
parameter	[4:0]	RX_RESET		= 'd0,
                  RX_IDLE		= 'd1,
                  RX_0			= 'd2,
                  RX_1			= 'd3,
                  RX_2			= 'd4,
                  RX_TP_0		= 'd10,
                  RX_TP_1		= 'd11,
                  RX_TP_2		= 'd12,
                  RX_DPH_0		= 'd20,
                  RX_DPH_1		= 'd21,
                  RX_DPH_2		= 'd22;
					
	reg		[4:0]	tx_state;
parameter	[4:0]	TX_RESET		= 'd0,
					TX_IDLE			= 'd1,
					TX_DP_WAITDATA	= 'd2,
					TX_DP_0			= 'd3,
					TX_DP_1			= 'd4,
					TX_DP_2			= 'd5,
					TX_DP_3			= 'd6,
					TX_DP_NRDY		= 'd7,
					TX_DP_ERDY		= 'd8,
					TX_STALL		   = 'd9,
					TX_DP_NRDY_1	= 'd10,
					TX_DP_0_0	   = 'd11,
					TX_DP_WT	      = 'd12,
					TX_DP_FAST	   = 'd13;
					
reg		[4:0]	in_dpp_seq;
reg		[4:0]	out_dpp_seq;

// Per-endpoint OUT data sequence (USB 3.2 8.11.3 / Table 8-29). A DPH whose
// sequence number is not the expected one is invalid and must be discarded
// without changing the endpoint state; the ACK always carries the next
// expected number. Without this, a host burst that the device NRDYed in the
// middle was retransmitted from the refused packet while later packets of the
// same burst were also accepted, so OUT packets were stored twice and out of
// order (board 2026-10-29: 32-bit OUT bursts of 8+ packets returned packets
// 0,1,4,2,4,3,...). Tracked in usb3_out_seq.
wire	[4:0]	out_dph_exp_seq;
wire			in_ack_clr_all, in_ack_clr_one;
wire	[3:0]	in_ack_clr_ep;
reg				rx_seq_ok;        // latched for the DPH being processed
reg				rx_dph_valid = 1'b0; // USB 3.2 Table 8-29/8-30 DPH len/SETUP validity
reg		[4:0]	rx_exp_seq = 5'd0; // expected OUT seq latched at DPH arrival
wire	[4:0]	rx_dup_dist = rx_exp_seq - in_dpp_seq;
// Duplicate retransmission of an already-committed OUT DP (e.g. ACK lost in Recovery)
wire			rx_seq_dup_behind = ( rx_endp != 4'd0 ) && ( rx_dup_dist >= 5'd1 ) && ( rx_dup_dist <= 5'd16 );
reg				pend_in_stall = 1'b0;
reg		[3:0]	pend_in_stall_ep = 4'd0;
// 1-deep pending DPH/non-ACK TP latches for headers arriving during RX_DPH_1
// before rx_dpp_done closes the preceding OUT data packet (0-2 cycle IPG).
reg				pend_dph = 1'b0;
reg		[3:0]	pend_dph_endp = 4'd0;
reg		[4:0]	pend_dph_seq = 5'd0;
reg				pend_dph_valid = 1'b0;
reg				pend_tp = 1'b0;
reg		[3:0]	pend_tp_subtype = 4'd0;
reg		[3:0]	pend_tp_endp = 4'd0;
reg				pend_tp_d = 1'b0;

// Decouple IN ACK TP processing from rx_state so concurrent OUT DPPs
// (256-cycle RX_DPH_1) never stall or drop host IN ACK TPs in full duplex,
// and an IN ACK TP arriving between an OUT DPH and DPPSTART never aborts
// RX_DPH_0.
wire			rx_tp_ack    = rx_tp && ( rx_tp_subtype == LP_TP_SUB_ACK );
wire			rx_tp_nonack = rx_tp && ( rx_tp_subtype != LP_TP_SUB_ACK );
reg				rx_tp_ack_act = 1'b0;
reg		[3:0]	rx_tp_ack_endp = 4'd0;
reg		[4:0]	rx_tp_ack_seq = 5'd0;
reg		[4:0]	rx_tp_ack_nump = 5'd0;
reg				rx_tp_ack_retry = 1'b0;
reg				rx_tp_ack_pktpend = 1'b0;
reg				rx_tp_ack_d = 1'b0;

// USB 3.2 Gen1 DPH validity (§8.11.3 Table 8-29, §8.11.4 Table 8-30, §9.6.1):
//   - EP0 SETUP: len == 8 and seq == 0
//   - EP0 Data OUT: len <= 512 (SS control MPS)
//   - EP1..15 OUT: setup == 0 and len <= 1024 (SS bulk/int/iso single-DP MPS)
function automatic logic is_dph_valid(
	input [3:0]  ep,
	input        setup,
	input [4:0]  seq,
	input [15:0] len
);
	if ( !OUT_EP_DEF[ep] ) begin
		is_dph_valid = 1'b0;
	end
	else if ( ep == 4'd0 ) begin
		if ( setup )
			is_dph_valid = ( len == 16'd8 ) && ( seq == 5'd0 );
		else
			is_dph_valid = ( len <= 16'd512 );
	end
	else begin
		is_dph_valid = ( !setup ) && ( len <= 16'd1024 );
	end
endfunction

wire			cur_dph_valid  = is_dph_valid( rx_dph_endp, rx_dph_setup, rx_dph_seq, rx_dph_len );
wire			next_dph_valid = pend_dph ? pend_dph_valid : cur_dph_valid;

wire			out_adv_now = ( rx_state == RX_DPH_1 && rx_dpp_done && rx_seq_ok && rx_dph_valid &&
                                rx_dpp_crcgood && rx_in_dpp_wasready && !out_ep_halt[rx_endp] );
wire	[3:0]	next_dph_endp = pend_dph ? pend_dph_endp : rx_dph_endp;
wire	[4:0]	next_dph_seq  = pend_dph ? pend_dph_seq  : rx_dph_seq;
wire	[4:0]	eff_out_exp_seq = ( out_adv_now && ( next_dph_endp == rx_endp ) )
                                  ? ( out_dph_exp_seq + 5'd1 )
                                  : out_dph_exp_seq;
wire			out_seq_match = ( rx_dph_endp == 4'd0 ) || ( rx_dph_seq == out_dph_exp_seq );
wire			next_dph_seq_ok = ( next_dph_endp == 4'd0 ) || ( next_dph_seq == eff_out_exp_seq );
// IN acknowledgment (USB 3.2 8.12.1.2): an ACK TP acknowledges the DP whose
// sequence number precedes ACK.seq. A host that retransmits its request after
// an ERDY repeats the previous ACK.seq; that TP acknowledges nothing new. The
// device counted every non-request ACK as one acknowledged DP, so the repeated
// request freed an IN buffer that was never sent and the packet was lost.
reg		[4:0]	in_last_ack_seq [0:15];
reg		[15:0]	in_last_ack_vld = 16'h0;
wire			in_ack_advances = !in_last_ack_vld[rx_tp_ack_endp] || ( rx_tp_ack_seq != in_last_ack_seq[rx_tp_ack_endp] );

reg		[15:0]	out_length;
reg		[4:0]	out_nump;

reg				do_send_dpp;

reg		[10:0]	recv_count;
reg		[10:0]	dc;

wire [6:0] dev_address_q ; 


wire set_address ;
reg set_address_ack ;
reg enter_status_stage ; 
// Per-EP OUT NRDY bitmap: held across U0 <-> Recovery until TX_IDLE services
// each endpoint, preventing multi-EP clobber and Bulk IN TX_DP_FAST starvation.
reg [15:0] tx_out_nrdy_pend = 16'h0 ;
reg [3:0]  tx_out_nrdy_cur_ep = 4'd0 ;
wire       tx_out_ep_NRDY = |tx_out_nrdy_pend ;
reg        out_nrdy_vld ;
reg [3:0]  out_nrdy_ep ;
always @ ( * ) begin
    out_nrdy_vld = 1'b0 ;
    out_nrdy_ep  = 4'd0 ;
    for ( int ep = 0 ; ep < 16 ; ep = ep + 1 ) begin
        if ( !out_nrdy_vld && tx_out_nrdy_pend[ep] ) begin
            out_nrdy_vld = 1'b1 ;
            out_nrdy_ep  = ep[3:0] ;
        end
    end
end
reg        rx_is_setup = 1'b0 ;
reg        pend_dph_setup = 1'b0 ;
reg do_send_dpp_ack ;
reg [4:0] out_dpp_seq_latch ;
reg [4:0] out_dpp_seq_next ;
reg [4:0] out_dpp_seq_next_latch ;
reg [4:0] out_nump_latch ;
reg [15:0] in_ep_rty = 0 ;;
reg do_send_dpp_rty ;	
reg do_send_dpp_rty_latch ;	
reg burst_in_stop ;

reg burst_in_act ; 
wire fast_next_eligible ;
wire fast_next_dpp ;

reg do_send_dpp_eob ;

 
	
  
// receive dpp 
reg   [9:0]	   buf_in_addr_mem          [0:15]   ;  
reg   [31:0]   buf_in_data_mem          [0:15]   ;
reg 		      buf_in_wren_mem          [0:15]   ;
wire			   buf_in_ready_mem         [0:15]   ;
reg			   buf_in_commit_mem        [0:15]   ;
reg	[10:0]	buf_in_commit_len_mem    [0:15]   ;

// send dpp 
wire     [31:0] buf_out_q_mem          [15:0] ;
reg			    buf_out_arm_mem        [15:0] ;
reg			    buf_out_rden_mem       [15:0] ;
wire            buf_out_has_data_mem   [15:0] ;
reg      [10:0] buf_out_len_mem        [15:0] ;
wire            buf_out_last_mem       [15:0] ;


// Preserve the original ERDY priority: IN 1..15, then OUT 1..15.
// EP0 IN and OUT retain their higher-priority branches in TX_IDLE.
reg erdy_valid;
reg [3:0] erdy_ep;
reg erdy_dir;
always @ (*) begin
    erdy_valid = 1'b0;
    erdy_ep = 4'd0;
    erdy_dir = LP_TP_DEVICETOHOST;
    for (int ep = 1; ep < 16; ep = ep + 1) begin
        if (!erdy_valid && IN_EP_DEF[ep] && IN_EP_TYPE[ep] != ISO &&
            !burst_in_act && wt_in_ep_rdy[ep] && buf_out_has_data_mem[ep]) begin
            erdy_valid = 1'b1;
            erdy_ep = ep[3:0];
            erdy_dir = LP_TP_DEVICETOHOST;
        end
    end
    for (int ep = 1; ep < 16; ep = ep + 1) begin
        if (!erdy_valid && OUT_EP_DEF[ep] && OUT_EP_TYPE[ep] != ISO &&
            wt_out_ep_rdy[ep] && buf_in_ready_mem[ep]) begin
            erdy_valid = 1'b1;
            erdy_ep = ep[3:0];
            erdy_dir = LP_TP_HOSTTODEVICE;
        end
    end
end
//wire dpp_eob = ( IN_EP_TYPE[tx_endp] == ISO )  ? buf_out_last_mem [tx_endp] : 0 ;
wire dpp_eob =  buf_out_last_mem [tx_endp] ;

////////////////////////////////////////////////////////////
//
// mux bram signals
//
////////////////////////////////////////////////////////////
// receive dpp 
// A DPH with an unexpected sequence number is treated as not ready for the
// buffer (nothing written, nothing committed); the protocol suppresses its
// response below, so it is discarded silently as Table 8-29 requires.
always @ ( * ) begin
   buf_in_ready         <= buf_in_ready_mem     [rx_endp] && rx_seq_ok && rx_dph_valid ;
end

usb3_out_seq #( .EP_EN ( OUT_EP_EN_MASK ) ) u_out_seq (
   .clk               ( local_clk ),
   .reset_n           ( reset_n ),
   .warm_or_hot_reset ( warm_or_hot_reset ),
   .request_active    ( request_active ),
   .bmRequestType     ( bmRequestType ),
   .bRequest          ( bRequest ),
   .wValue            ( wValue ),
   .wIndex            ( wIndex ),
   .adv               ( out_adv_now ),
   .adv_ep            ( rx_endp ),
   .dph_ep            ( next_dph_endp ),
   .dph_exp_seq       ( out_dph_exp_seq ),
   .in_clr_all        ( in_ack_clr_all ),
   .in_clr_one        ( in_ack_clr_one ),
   .in_clr_ep         ( in_ack_clr_ep )
);

generate
   for ( i = 0 ; i < 16 ; i = i + 1 ) begin
      assign buf_in_addr_mem         [i] = ( rx_endp == i ) ? buf_in_addr                             : 0 ;
      assign buf_in_data_mem         [i] = ( rx_endp == i ) ? buf_in_data                             : 0 ;
      assign buf_in_wren_mem         [i] = ( rx_endp == i ) ? buf_in_wren                             : 0 ;
      if ( OUT_EP_TYPE[i] == ISO ) begin
         assign buf_in_commit_mem       [i] = ( rx_endp == i && rx_state == RX_DPH_1 && rx_dph_valid ) ? buf_in_commit  : 0 ;
      end
      else begin
         assign buf_in_commit_mem       [i] = ( rx_endp == i && rx_state == RX_DPH_1 && rx_seq_ok && rx_dph_valid ) ? ( buf_in_commit && rx_dpp_crcgood ) : 0 ;
      end
      assign buf_in_commit_len_mem   [i] = ( rx_endp == i ) ? buf_in_commit_len                       : 0 ;
   end
endgenerate



// send dpp 
always @ ( * ) begin
   buf_out_q        <= buf_out_q_mem        [tx_endp] ;
   buf_out_has_data <= buf_out_has_data_mem [tx_endp] ;
   buf_out_len      <= buf_out_len_mem      [tx_endp] ;
end

generate
   for ( i = 0 ; i < 16 ; i = i + 1 ) begin
      assign buf_out_arm_mem  [i] = ( tx_endp == i ) ? buf_out_arm  : 0 ;
      assign buf_out_rden_mem [i] = ( tx_endp == i ) ? buf_out_rden : 0 ;  
   end
endgenerate




always @ ( posedge local_clk or negedge reset_n ) begin
	if (! reset_n ) begin
		warm_or_hot_reset <= 0 ;
	end
	else if ( ltssm_state == LT_RX_DETECT_RESET || ltssm_state == LT_HOTRESET  ) begin
		warm_or_hot_reset <= 1 ;
	end
	else begin
		warm_or_hot_reset <= 0 ;
	end
end	
	
	
reg send_ack = 0 ;
reg send_ack_d = 0 ;
reg send_ack_d2 = 0 ;

reg send_stall ;
reg send_stall_d = 0 ;
reg send_stall_d2 = 0  ;
reg send_stall_d3 = 0 ;

// Snapshot ACK/STALL metadata atomically at send_ack assertion and pipeline it
// alongside send_ack -> send_ack_d -> send_ack_d2 so a back-to-back OUT DPH
// arriving in the 2-cycle window cannot clobber seq/endp/retry (KU3P win32=31).
reg [3:0] ack_endp = 4'd0, ack_endp_d = 4'd0, ack_endp_d2 = 4'd0 ;
reg [4:0] ack_seq = 5'd0, ack_seq_d = 5'd0, ack_seq_d2 = 5'd0 ;
reg       ack_retry = 1'b0, ack_retry_d = 1'b0, ack_retry_d2 = 1'b0 ;
reg       ack_dir = 1'b0, ack_dir_d = 1'b0, ack_dir_d2 = 1'b0 ;
reg [3:0] ack_stall_ep = 4'd0, ack_stall_ep_d = 4'd0, ack_stall_ep_d2 = 4'd0, ack_stall_ep_d3 = 4'd0 ;

// 16-deep FIFO so send_ack_d2 never drops an ACK/STALL across a full 16-DP
// burst under duplex TX backpressure, and preserves pending OUT ACKs across
// normal U0 <-> Recovery transitions (cleared only on reset/disconnect).
// Width 20-bit: {dir, retry, subtype[3:0], endp[3:0], seq[4:0], nump[4:0]}
// so IN-EP Halt STALL preserves LP_TP_DEVICETOHOST per USB 3.2 Table 8-17.
reg [19:0] tp_a_fifo [0:15] ;
reg [3:0]  tp_a_wr_ptr = 4'd0 ;
reg [3:0]  tp_a_rd_ptr = 4'd0 ;
reg [4:0]  tp_a_cnt    = 5'd0 ;

// A STALL is "sent" only when the protocol generated one for endpoint 0
// (send_stall_d3) and handed the STALL TP to the link. Feeding the raw user
// request back to usb3_ep0 as "stall sent" (previous wiring) cleared the EP0
// wait before any transaction could carry the STALL, so a refused setup was
// silently ACKed on the wire (observed for an unknown vendor request).
wire ep0_stall_sent = send_stall_d3 && ( ack_stall_ep_d3 == 4'd0 ) ;

wire        ep0_stall_for_ack = user_ep0_stall && ( ack_endp_d2 == 4'd0 ) ;
wire        tp_a_new_stall   = send_stall_d2 || ep0_stall_for_ack ;
wire        tp_a_new_dir     = ep0_stall_for_ack ? LP_TP_HOSTTODEVICE : ack_dir_d2 ;
wire        tp_a_new_retry   = tp_a_new_stall ? LP_TP_NORETRY : ack_retry_d2 ;
wire [3:0]  tp_a_new_subtype = tp_a_new_stall ? LP_TP_SUB_STALL : LP_TP_SUB_ACK ;
wire [3:0]  tp_a_new_endp    = tp_a_new_stall ? ( ep0_stall_for_ack ? 4'd0 : ack_stall_ep_d2 ) : ack_endp_d2 ;
wire [4:0]  tp_a_new_seq     = tp_a_new_stall ? 5'd0 : ack_seq_d2 ;
wire [4:0]  tp_a_new_nump    = tp_a_new_stall ? 5'd0 : ( ( ack_endp_d2 == 4'd0 ) ? 5'd1 : OUT_EP_BURST[ack_endp_d2] ) ;
wire [19:0] tp_a_new_entry   = { tp_a_new_dir, tp_a_new_retry, tp_a_new_subtype, tp_a_new_endp, tp_a_new_seq, tp_a_new_nump } ;
wire [19:0] tp_a_head        = tp_a_fifo[tp_a_rd_ptr] ;
wire        tp_a_slot_free   = !tx_tp_a || tx_tp_a_ack ;
wire        tp_a_keep_state  = ( ltssm_state == LT_U0 ) ||
                               ( ltssm_state == LT_U1 ) || ( ltssm_state == LT_U2 ) || ( ltssm_state == LT_U3 ) ||
                               ( ltssm_state >= LT_RECOVERY && ltssm_state <= LT_RECOVERY_IDLE ) ;

always @ ( posedge local_clk ) begin
	if ( !reset_n || warm_or_hot_reset || !tp_a_keep_state ) begin
		tx_tp_a     <= 1'b0 ;
		tp_a_wr_ptr <= 4'd0 ;
		tp_a_rd_ptr <= 4'd0 ;
		tp_a_cnt    <= 5'd0 ;
	end
	else if ( ltssm_state != LT_U0 ) begin
		// In Recovery or U1/U2/U3: consume any handshake that already completed
		// on the U0->Recovery boundary so the accepted TP is never duplicated;
		// keep FIFO intact and capture any in-flight send_ack_d2.
		if ( tx_tp_a && tx_tp_a_ack )
			tx_tp_a <= 1'b0 ;
		if ( send_ack_d2 && ( tp_a_cnt < 5'd16 ) ) begin
			tp_a_fifo[tp_a_wr_ptr] <= tp_a_new_entry ;
			tp_a_wr_ptr            <= tp_a_wr_ptr + 4'd1 ;
			tp_a_cnt               <= tp_a_cnt + 5'd1 ;
		end
	end
	else if ( !tp_a_slot_free ) begin
		// Current TP is still waiting for link-layer acceptance; hold it and
		// enqueue any incoming send_ack_d2 into the 16-deep FIFO.
		if ( send_ack_d2 && ( tp_a_cnt < 5'd16 ) ) begin
			tp_a_fifo[tp_a_wr_ptr] <= tp_a_new_entry ;
			tp_a_wr_ptr            <= tp_a_wr_ptr + 4'd1 ;
			tp_a_cnt               <= tp_a_cnt + 5'd1 ;
		end
	end
	else if ( tp_a_cnt != 5'd0 ) begin
		// Drain FIFO head in order; simultaneously enqueue a new arrival if any.
		tx_tp_a         <= 1'b1 ;
		tx_tp_a_stream  <= 16'h0 ;
		{ tx_tp_a_dir, tx_tp_a_retry, tx_tp_a_subtype, tx_tp_a_endp, tx_tp_a_seq, tx_tp_a_nump } <= tp_a_head ;
		tp_a_rd_ptr     <= tp_a_rd_ptr + 4'd1 ;
		if ( send_ack_d2 ) begin
			tp_a_fifo[tp_a_wr_ptr] <= tp_a_new_entry ;
			tp_a_wr_ptr            <= tp_a_wr_ptr + 4'd1 ;
		end
		else begin
			tp_a_cnt <= tp_a_cnt - 5'd1 ;
		end
	end
	else if ( send_ack_d2 ) begin
		tx_tp_a         <= 1'b1 ;
		tx_tp_a_stream  <= 16'h0 ;
		{ tx_tp_a_dir, tx_tp_a_retry, tx_tp_a_subtype, tx_tp_a_endp, tx_tp_a_seq, tx_tp_a_nump } <= tp_a_new_entry ;
	end
	else begin
		tx_tp_a <= 1'b0 ;
	end
end
	
	

  
 	
reg [15:0] buf_out_dp_acked ;	
reg [3:0] do_send_dpp_wt_cnt ;
	
always @(posedge local_clk  ) begin




	set_address_ack <= 0 ;
	
	send_ack <= 0 ;
	send_ack_d <= send_ack ;
	send_ack_d2 <= send_ack_d ;
	
	send_stall <= 0 ;
	send_stall_d <= send_stall ;
	send_stall_d2 <= send_stall_d ;
	send_stall_d3 <= send_stall_d2 ;

	ack_endp_d <= ack_endp ;
	ack_endp_d2 <= ack_endp_d ;
	ack_seq_d <= ack_seq ;
	ack_seq_d2 <= ack_seq_d ;
	ack_retry_d <= ack_retry ;
	ack_retry_d2 <= ack_retry_d ;
	ack_dir     <= LP_TP_HOSTTODEVICE ;
	ack_dir_d   <= ack_dir ;
	ack_dir_d2  <= ack_dir_d ;
	ack_stall_ep_d <= ack_stall_ep ;
	ack_stall_ep_d2 <= ack_stall_ep_d ;
	ack_stall_ep_d3 <= ack_stall_ep_d2 ;
	
	tx_tp_b <= 0;
	tx_tp_c <= 0;
	tx_dph <= 0;
	
	//do_send_dpp <= 0;
	
	if ( warm_or_hot_reset || !reset_n || !tp_a_keep_state ) begin
		tx_out_nrdy_pend <= 16'h0 ;
		pend_dph <= 1'b0 ;
		pend_tp  <= 1'b0 ;
		rx_tp_ack_act <= 1'b0 ;
	end
	else begin
		rx_tp_ack_act <= rx_tp_ack ;
		if ( rx_tp_ack ) begin
			rx_tp_ack_endp    <= rx_tp_endp ;
			rx_tp_ack_seq     <= rx_tp_seq ;
			rx_tp_ack_nump    <= rx_tp_nump ;
			rx_tp_ack_retry   <= rx_tp_retry ;
			rx_tp_ack_pktpend <= rx_tp_pktpend ;
			rx_tp_ack_d       <= rx_tp_d ;
		end
	end

	`INC(dc);
	`INC(recv_count);
	
	if ( warm_or_hot_reset || !reset_n ) begin
		dev_address <= 0 ;
	end
	// The IN acknowledgment history restarts with the endpoint sequence.
	if ( warm_or_hot_reset || !reset_n || in_ack_clr_all ) begin
		in_last_ack_vld <= 16'h0 ;
	end
	else if ( in_ack_clr_one ) begin
		in_last_ack_vld[in_ack_clr_ep] <= 1'b0 ;
	end
	
	buf_out_dp_acked <= 0 ;

	// Independent 1-cycle IN ACK TP handler (never blocked by OUT RX_DPH_0/1).
	// If an IN STALL coincides with an OUT RX_DPH_0/1 ACK/Retry on the same cycle,
	// defer the IN STALL by 1 cycle so neither response clobbers the other.
	if ( pend_in_stall &&
	     !(rx_state == RX_DPH_1 && (rx_dpp_done || ltssm_state != LT_U0)) &&
	     !(rx_state == RX_DPH_0 && (ltssm_state != LT_U0 || rx_dph || rx_tp_nonack || rx_dpp_done || recv_count >= 11'd20)) ) begin
		send_ack      <= 1'b1 ;
		send_stall    <= 1'b1 ;
		ack_endp      <= pend_in_stall_ep ;
		ack_seq       <= 5'd0 ;
		ack_retry     <= LP_TP_NORETRY ;
		ack_dir       <= ( pend_in_stall_ep == 4'd0 ) ? LP_TP_HOSTTODEVICE : LP_TP_DEVICETOHOST ;
		ack_stall_ep  <= pend_in_stall_ep ;
		pend_in_stall <= 1'b0 ;
	end
	if ( rx_tp_ack_act ) begin
		if ( !burst_in_act && rx_tp_ack_pktpend && rx_tp_ack_nump > 0 ) begin
			tx_endp <= rx_tp_ack_endp ;
			stall_ep <= rx_tp_ack_endp ;
			if ( ( wait_user_commit_request && rx_tp_ack_endp == 4'd0 )
			     | in_ep_halt[rx_tp_ack_endp] ) begin
				if ( (rx_state == RX_DPH_1 && (rx_dpp_done || ltssm_state != LT_U0)) ||
				     (rx_state == RX_DPH_0 && (ltssm_state != LT_U0 || rx_dph || rx_tp_nonack || rx_dpp_done || recv_count >= 11'd20)) ) begin
					pend_in_stall    <= 1'b1 ;
					pend_in_stall_ep <= rx_tp_ack_endp ;
				end
				else begin
					send_ack <= 1 ;
					send_stall <= 1 ;
					ack_endp <= rx_tp_ack_endp ;
					ack_seq <= 5'd0 ;
					ack_retry <= LP_TP_NORETRY ;
					ack_dir <= ( rx_tp_ack_endp == 4'd0 ) ? LP_TP_HOSTTODEVICE : LP_TP_DEVICETOHOST ;
					ack_stall_ep <= rx_tp_ack_endp ;
				end
			end
		end
		else begin
			if ( !rx_tp_ack_retry && in_ack_advances ) begin
				buf_out_dp_acked[rx_tp_ack_endp] <= 1 ;
			end
		end
		if ( IN_EP_EN_MASK[rx_tp_ack_endp] ) begin
			in_last_ack_seq[rx_tp_ack_endp] <= rx_tp_ack_seq ;
			in_last_ack_vld[rx_tp_ack_endp] <= 1'b1 ;
		end
	end
	 
	case(rx_state)
	RX_RESET: begin 
		rx_state <= RX_IDLE;
		tx_tp_b <= 0 ;
	end
	RX_IDLE: begin
		enter_status_stage <= 0 ;
		if(rx_dph) begin
			// receiving data packet header, link layer is stuffing payload
			// into the endpoint buffer
			in_dpp_seq <= rx_dph_seq;
			rx_endp <= rx_dph_endp;
			rx_seq_ok <= out_seq_match;
			rx_dph_valid <= cur_dph_valid;
			rx_exp_seq <= out_dph_exp_seq;
			rx_is_setup <= rx_dph_setup;
			stall_ep <= rx_dph_endp ;
			rx_state <= RX_DPH_0;
			recv_count <= 0;
		end else 
		if(rx_tp_nonack) begin
			// receiving non-ACK transaction packet (STATUS, PING, NRDY, ERDY)
			pend_tp_subtype <= rx_tp_subtype;
			pend_tp_endp    <= rx_tp_endp;
			pend_tp_d       <= rx_tp_d;
			rx_state <= RX_TP_0;
		end
	end
	RX_DPH_0: begin
		// A header, non-ACK TP, Recovery/U1-U3 exit, or 20-cycle timeout while
		// awaiting DPP start means this DPH has no DPP (USB 3.2 §8.11.3 Table
		// 8-29 / §8.11.4 Table 8-30). Queue ACK(Retry=1, seq=in_dpp_seq) into
		// the Recovery-persistent tp_a_fifo (or NRDY if buffer is full) so the
		// host retransmits instead of advancing past an LGOOD-acked header.
		if ( ltssm_state != LT_U0 ) begin
			err_missed_dpp_start <= 1;
			if ( tp_a_keep_state && ( OUT_EP_TYPE[rx_endp] != ISO ) && rx_seq_ok && rx_dph_valid ) begin
				if ( out_ep_halt[rx_endp] && !( rx_endp == 4'd0 && rx_is_setup ) ) begin
					send_ack     <= 1'b1 ;
					ack_endp     <= rx_endp ;
					ack_seq      <= 5'd0 ;
					ack_retry    <= LP_TP_NORETRY ;
					ack_stall_ep <= rx_endp ;
					send_stall   <= 1'b1 ;
				end
				else if ( ( rx_endp == 4'd0 && rx_is_setup ) || buf_in_ready_mem[rx_endp] ) begin
					send_ack     <= 1'b1 ;
					ack_endp     <= rx_endp ;
					ack_seq      <= in_dpp_seq ;
					ack_retry    <= LP_TP_RETRY ;
					ack_stall_ep <= rx_endp ;
					send_stall   <= 1'b0 ;
				end
				else begin
					tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
				end
			end
			rx_seq_ok    <= 1'b0 ;
			rx_dph_valid <= 1'b0 ;
			pend_dph     <= 1'b0 ;
			pend_tp      <= 1'b0 ;
			rx_state     <= RX_IDLE;
		end
		else if(rx_dph) begin
			err_missed_dpp_start <= 1;
			if ( OUT_EP_TYPE[rx_endp] != ISO && rx_dph_valid ) begin
				if ( rx_seq_ok && !out_ep_halt[rx_endp] ) begin
					if ( buf_in_ready_mem[rx_endp] ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= in_dpp_seq ;
						ack_retry    <= LP_TP_RETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= 1'b0 ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
				else if ( !rx_seq_ok && rx_seq_dup_behind ) begin
					if ( buf_in_ready_mem[rx_endp] || out_ep_halt[rx_endp] ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= rx_exp_seq ;
						ack_retry    <= LP_TP_NORETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= out_ep_halt[rx_endp] ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
			end
			in_dpp_seq <= rx_dph_seq;
			rx_endp <= rx_dph_endp;
			rx_seq_ok <= out_seq_match;
			rx_dph_valid <= cur_dph_valid;
			rx_exp_seq <= out_dph_exp_seq;
			rx_is_setup <= rx_dph_setup;
			stall_ep <= rx_dph_endp ;
			recv_count <= 0;
		end
		else if(rx_tp_nonack) begin
			err_missed_dpp_start <= 1;
			if ( OUT_EP_TYPE[rx_endp] != ISO && rx_dph_valid ) begin
				if ( rx_seq_ok && !out_ep_halt[rx_endp] ) begin
					if ( buf_in_ready_mem[rx_endp] ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= in_dpp_seq ;
						ack_retry    <= LP_TP_RETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= 1'b0 ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
				else if ( !rx_seq_ok && rx_seq_dup_behind ) begin
					if ( buf_in_ready_mem[rx_endp] || out_ep_halt[rx_endp] ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= rx_exp_seq ;
						ack_retry    <= LP_TP_NORETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= out_ep_halt[rx_endp] ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
			end
			rx_seq_ok       <= 1'b0 ;
			rx_dph_valid    <= 1'b0 ;
			pend_tp_subtype <= rx_tp_subtype;
			pend_tp_endp    <= rx_tp_endp;
			pend_tp_d       <= rx_tp_d;
			rx_state <= RX_TP_0;
		end
		else if(rx_dpp_start) begin
			// received DPP start ordered set (takes priority over timeout)
			rx_state <= RX_DPH_1;
		end
		else if(rx_dpp_done) begin
			// Link layer immediately terminated DPP_WAIT_START (e.g. non-SDP word
			// or wait_retry) without emitting rx_dpp_start: consume directly without
			// waiting for the 20-cycle timeout or raising err_missed_dpp_start.
			if ( OUT_EP_TYPE[rx_endp] != ISO && rx_dph_valid ) begin
				if ( rx_seq_ok ) begin
					if ( out_ep_halt[rx_endp] && !( rx_endp == 4'd0 && rx_is_setup ) ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= 5'd0 ;
						ack_retry    <= LP_TP_NORETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= 1'b1 ;
					end
					else if ( rx_in_dpp_wasready || ( rx_endp == 4'd0 && rx_is_setup ) ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= in_dpp_seq ;
						ack_retry    <= LP_TP_RETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= 1'b0 ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
				else if ( rx_seq_dup_behind ) begin
					if ( buf_in_ready_mem[rx_endp] || out_ep_halt[rx_endp] ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= rx_exp_seq ;
						ack_retry    <= LP_TP_NORETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= out_ep_halt[rx_endp] ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
			end
			rx_seq_ok    <= 1'b0 ;
			rx_dph_valid <= 1'b0 ;
			pend_dph     <= 1'b0 ;
			pend_tp      <= 1'b0 ;
			rx_state     <= RX_IDLE;
		end
		else if(recv_count >= 11'd20) begin
			// waited too long for DPP start: request Retry (or ACK dup) before
			// returning directly to RX_IDLE (avoiding any 1-cycle blind spot
			// that could drop a header arriving on the immediately following cycle).
			err_missed_dpp_start <= 1;
			if ( OUT_EP_TYPE[rx_endp] != ISO && rx_dph_valid ) begin
				if ( rx_seq_ok && !out_ep_halt[rx_endp] ) begin
					if ( buf_in_ready_mem[rx_endp] ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= in_dpp_seq ;
						ack_retry    <= LP_TP_RETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= 1'b0 ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
				else if ( !rx_seq_ok && rx_seq_dup_behind ) begin
					if ( buf_in_ready_mem[rx_endp] || out_ep_halt[rx_endp] ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= rx_exp_seq ;
						ack_retry    <= LP_TP_NORETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= out_ep_halt[rx_endp] ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
			end
			rx_seq_ok    <= 1'b0 ;
			rx_dph_valid <= 1'b0 ;
			pend_dph     <= 1'b0 ;
			pend_tp      <= 1'b0 ;
			rx_state     <= RX_IDLE;
		end
	end
	RX_DPH_1: begin
		// Prioritize rx_dpp_done over ltssm_state != LT_U0 so a packet that
		// commits to the endpoint buffer and advances usb3_out_seq on the exact
		// U0->Recovery boundary always receives the matching ACK(N+1) rather
		// than a conflicting Retry(N).
		if(rx_dpp_done) begin
			if(rx_dpp_crcgood && rx_seq_ok && rx_dph_valid) `INC(in_dpp_seq);
			err_missed_dpp_start <= 0;
			err_missed_dpp_done <= 0;
			if ( !rx_dph_valid ) begin
				// Invalid DPH (USB 3.2 §8.11.3 Table 8-29 / §8.11.4 Table 8-30):
				// silently discard DP without sending ACK/Retry/NRDY/STALL.
			end
			else if ( !rx_seq_ok ) begin
				// Duplicate retransmission of an already-committed OUT DP
				// (e.g. host retried after ACK was lost during Recovery):
				// discard duplicate payload (never commit) and reply with
				// ACK(SeqNum=rx_exp_seq, Retry=0) per USB 3.2 §8.12.1.2 so
				// the host advances instead of timing out with win32=31.
				// Packets ahead of rx_exp_seq (pipelined burst tail after an
				// earlier NRDY/Retry) remain silently discarded (Table 8-29).
				if ( rx_seq_dup_behind && ( OUT_EP_TYPE[rx_endp] != ISO ) ) begin
					if ( buf_in_ready_mem[rx_endp] || out_ep_halt[rx_endp] ) begin
						send_ack     <= 1'b1 ;
						ack_endp     <= rx_endp ;
						ack_seq      <= rx_exp_seq ;
						ack_retry    <= LP_TP_NORETRY ;
						ack_stall_ep <= rx_endp ;
						send_stall   <= out_ep_halt[rx_endp] ;
					end
					else begin
						tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
					end
				end
			end
			else if ( rx_in_dpp_wasready ) begin
				send_ack <= ( OUT_EP_TYPE[rx_endp] == ISO ) ? 0 : 1 ;
				ack_endp <= rx_endp ;
				ack_seq  <= ( rx_dpp_crcgood ) ? ( in_dpp_seq + 5'd1 ) : in_dpp_seq ;
				ack_retry <= ( rx_dpp_crcgood ) ? LP_TP_NORETRY : LP_TP_RETRY ;
				ack_stall_ep <= rx_endp ;
				// wait_user_commit_request belongs to the control pipe: while a
				// SETUP waits for the user to commit, only EP0 traffic may be
				// refused. Leaving this ungated stalled any bulk/interrupt OUT
				// endpoint that received data during a control transfer (bench
				// EP0WIN, and the random bulk-OUT STALLs seen on board B).
				send_stall <= ( wait_user_commit_request && rx_endp == 4'd0 )
				              | out_ep_halt[rx_endp] ;
			end
			else begin
				if ( OUT_EP_TYPE[rx_endp] != ISO ) begin
					tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
				end
			end
			// Forward any back-to-back DPH or non-ACK TP that arrived while
			// waiting for rx_dpp_done (0-2 cycle IPG) instead of dropping it.
			if ( pend_dph || rx_dph ) begin
				in_dpp_seq   <= next_dph_seq ;
				rx_endp      <= next_dph_endp ;
				rx_seq_ok    <= next_dph_seq_ok ;
				rx_dph_valid <= next_dph_valid ;
				rx_exp_seq   <= eff_out_exp_seq ;
				rx_is_setup  <= pend_dph ? pend_dph_setup : rx_dph_setup ;
				stall_ep     <= next_dph_endp ;
				pend_dph     <= 1'b0 ;
				recv_count   <= 0 ;
				rx_state     <= RX_DPH_0 ;
			end
			else if ( ltssm_state != LT_U0 ) begin
				rx_seq_ok    <= 1'b0 ;
				rx_dph_valid <= 1'b0 ;
				pend_tp      <= 1'b0 ;
				rx_state     <= RX_IDLE ;
			end
			else if ( pend_tp || rx_tp_nonack ) begin
				if ( !pend_tp ) begin
					pend_tp_subtype <= rx_tp_subtype ;
					pend_tp_endp    <= rx_tp_endp ;
					pend_tp_d       <= rx_tp_d ;
				end
				rx_seq_ok    <= 1'b0 ;
				rx_dph_valid <= 1'b0 ;
				pend_tp      <= 1'b0 ;
				rx_state     <= RX_TP_0 ;
			end
			else begin
				rx_seq_ok    <= 1'b0 ;
				rx_dph_valid <= 1'b0 ;
				rx_state     <= RX_IDLE ;
			end
		end
		else if ( ltssm_state != LT_U0 ) begin
			err_missed_dpp_done <= 1;
			if ( tp_a_keep_state && ( OUT_EP_TYPE[rx_endp] != ISO ) && rx_seq_ok && rx_dph_valid ) begin
				if ( out_ep_halt[rx_endp] && !( rx_endp == 4'd0 && rx_is_setup ) ) begin
					send_ack     <= 1'b1 ;
					ack_endp     <= rx_endp ;
					ack_seq      <= 5'd0 ;
					ack_retry    <= LP_TP_NORETRY ;
					ack_stall_ep <= rx_endp ;
					send_stall   <= 1'b1 ;
				end
				else if ( ( rx_endp == 4'd0 && rx_is_setup ) || buf_in_ready_mem[rx_endp] ) begin
					send_ack     <= 1'b1 ;
					ack_endp     <= rx_endp ;
					ack_seq      <= in_dpp_seq ;
					ack_retry    <= LP_TP_RETRY ;
					ack_stall_ep <= rx_endp ;
					send_stall   <= 1'b0 ;
				end
				else begin
					tx_out_nrdy_pend[rx_endp] <= 1'b1 ;
				end
			end
			// If a different OUT endpoint's already-accepted DPH was queued in
			// pend_dph (or arrived on this cycle), hand it to RX_DPH_0 so it
			// also receives its Retry/NRDY instead of being silently forgotten.
			if ( tp_a_keep_state && ( pend_dph || rx_dph ) && ( next_dph_endp != rx_endp ) ) begin
				in_dpp_seq   <= next_dph_seq ;
				rx_endp      <= next_dph_endp ;
				rx_seq_ok    <= next_dph_seq_ok ;
				rx_dph_valid <= next_dph_valid ;
				rx_exp_seq   <= eff_out_exp_seq ;
				rx_is_setup  <= pend_dph ? pend_dph_setup : rx_dph_setup ;
				stall_ep     <= next_dph_endp ;
				pend_dph     <= 1'b0 ;
				pend_tp      <= 1'b0 ;
				recv_count   <= 0 ;
				rx_state     <= RX_DPH_0 ;
			end
			else begin
				rx_seq_ok    <= 1'b0 ;
				rx_dph_valid <= 1'b0 ;
				pend_dph     <= 1'b0 ;
				pend_tp      <= 1'b0 ;
				rx_state     <= RX_IDLE;
			end
		end
		else begin
			if ( rx_dph ) begin
				pend_dph       <= 1'b1 ;
				pend_dph_endp  <= rx_dph_endp ;
				pend_dph_seq   <= rx_dph_seq ;
				pend_dph_setup <= rx_dph_setup ;
				pend_dph_valid <= cur_dph_valid ;
			end
			if ( rx_tp_nonack ) begin
				pend_tp         <= 1'b1 ;
				pend_tp_subtype <= rx_tp_subtype ;
				pend_tp_endp    <= rx_tp_endp ;
				pend_tp_d       <= rx_tp_d ;
			end
		end
	end
	// Defensive recovery state: all normal/timeout/Recovery exits now return
	// directly to RX_IDLE (eliminating the 1-cycle blind spot that dropped
	// A7 #921 seq=1 on T+22). If RX_DPH_2 is ever entered, accept incoming
	// headers identically to RX_IDLE instead of discarding them.
	RX_DPH_2: begin
		pend_dph <= 1'b0 ;
		pend_tp  <= 1'b0 ;
		if ( rx_dph ) begin
			in_dpp_seq   <= rx_dph_seq ;
			rx_endp      <= rx_dph_endp ;
			rx_seq_ok    <= out_seq_match ;
			rx_dph_valid <= cur_dph_valid ;
			rx_exp_seq   <= out_dph_exp_seq ;
			rx_is_setup  <= rx_dph_setup ;
			stall_ep     <= rx_dph_endp ;
			recv_count   <= 0 ;
			rx_state     <= RX_DPH_0 ;
		end
		else if ( rx_tp_nonack ) begin
			rx_seq_ok       <= 1'b0 ;
			rx_dph_valid    <= 1'b0 ;
			pend_tp_subtype <= rx_tp_subtype ;
			pend_tp_endp    <= rx_tp_endp ;
			pend_tp_d       <= rx_tp_d ;
			rx_state        <= RX_TP_0 ;
		end
		else begin
			rx_seq_ok    <= 1'b0 ;
			rx_dph_valid <= 1'b0 ;
			rx_state     <= RX_IDLE ;
		end
	end
	RX_TP_0: begin
		// Non-ACK TPs (ACK is handled independently via rx_tp_ack_act)
		case(pend_tp_subtype) 
		LP_TP_SUB_NRDY: begin
			rx_state <= RX_IDLE ;
		end
		LP_TP_SUB_ERDY: begin
			rx_state <= RX_IDLE ;
		end
		LP_TP_SUB_STATUS: begin
			// for control transfers
			if ( !wait_user_commit_request ) begin
				tx_tp_b			<= 1'b1;
				tx_tp_b_retry	<= LP_TP_NORETRY;
				tx_tp_b_dir		<= LP_TP_HOSTTODEVICE;
				tx_tp_b_subtype<= ( buf_in_ready_mem [0] == 1 ) ? LP_TP_SUB_ACK : LP_TP_SUB_NRDY ;
				tx_tp_b_endp	<= pend_tp_endp;
				tx_tp_b_nump	<= 5'h0;
				tx_tp_b_seq		<= in_dpp_seq;
				tx_tp_b_stream	<= 16'h0;

				if ( tx_tp_b_ack && set_address ) begin
					set_address_ack <= 1 ;
					dev_address <= dev_address_q ;
            	rx_state <= RX_IDLE ;
            	tx_tp_b <= 0 ;
				end
				else if ( tx_tp_b_ack ) begin
					rx_state <= RX_IDLE ;
					tx_tp_b <= 0 ;
					enter_status_stage <= 1 ;
				end
			end
			else begin
				send_ack <= 1 ;
				send_stall <= 1 ;
				ack_endp <= 4'd0 ;
				ack_seq <= 5'd0 ;
				ack_retry <= LP_TP_NORETRY ;
				ack_stall_ep <= 4'd0 ;
				rx_state <= RX_IDLE ;				
			end
		end
		LP_TP_SUB_PING: begin
			tx_tp_d			<= 1'b1;
			tx_tp_d_retry	<= 0 ;		
			tx_tp_d_dir		<= pend_tp_d ;
			tx_tp_d_subtype <= LP_TP_SUB_PINGRSP;
			tx_tp_d_endp	<= pend_tp_endp;
			tx_tp_d_seq		<= 0;
			tx_tp_d_stream	<= 16'h0;
			tx_tp_d_nump <=  0 ;
			if ( tx_tp_d_ack ) begin
				rx_state <= RX_IDLE ;
				tx_tp_d <= 0 ;
			end         
		end
		default: begin
			// invalid subtype
			err_tp_subtype <= 1;
			rx_state <= RX_IDLE ;
		end
		endcase
	end
	
	RX_0: begin
	
	end
	RX_1: begin
	
	end
	endcase
	
	
	
	do_send_dpp_ack <= 0 ;
	
	tx_dph_iso_0 <= 0 ;
   
   in_ep_rty [tx_endp] <= 0 ;
   
   do_send_dpp_wt_cnt <= 0 ;
		
	case(tx_state) 
	TX_RESET: begin
		tx_state <= TX_IDLE;
		tx_tp_c <= 0 ;
		tx_dph <= 0 ;
	end
	TX_IDLE: begin
		if ( out_nrdy_vld && !do_send_dpp_ack ) begin
			tx_state                      <= TX_DP_NRDY_1 ;
			tx_out_nrdy_cur_ep            <= out_nrdy_ep ;
			tx_out_nrdy_pend[out_nrdy_ep] <= 1'b0 ;
		end
		else if(do_send_dpp) begin
         // if you had multiple IN endpoints you would rewrite this part
         do_send_dpp_ack         <= 1 ;
         if ( !do_send_dpp_ack && do_send_dpp_rty_latch ) begin
            in_ep_rty [tx_endp] <= 1 ;
         end
         if ( do_send_dpp_ack ) begin
            out_dpp_seq_next_latch  <= out_dpp_seq_next ;
            do_send_dpp_ack <= 0 ;
            // Header fields are latched above; TX_DP_0 can raise tx_dph on
            // the next edge (the extra TX_DP_WT cycle is used only on retry
            // so buf_out_len/dpp_eob are sampled after rd_ptr rewinds).
            if ( do_send_dpp_rty_latch ) begin
               tx_state <= TX_DP_WT;
            end
            else begin
               do_send_dpp_eob   <= dpp_eob ;
               buf_out_len_latch <= buf_out_len ;
               if( buf_out_has_data  ) begin
                  tx_state <= TX_DP_0;
               end
               else begin
                  if ( IN_EP_TYPE[tx_endp] == ISO ) begin
                     tx_state <= TX_DP_0_0 ;
                  end
                  else begin
                     tx_state <= TX_DP_NRDY ;
                  end
               end
            end
         end
		end
		else if ( IN_EP_DEF[0] && !burst_in_act && wt_in_ep_rdy[0] && buf_out_has_data_mem[0] ) begin
			tx_state <= TX_DP_ERDY ;
			ep_rdy_num <= 0 ;
			ep_dir <= LP_TP_DEVICETOHOST ;
		end
		else if ( OUT_EP_DEF[0] && wt_out_ep_rdy[0] && buf_in_ready_mem[0] ) begin
			tx_state <= TX_DP_ERDY ;
			ep_rdy_num <= 0 ;
			ep_dir <= LP_TP_HOSTTODEVICE ;		
		end
		else if ( erdy_valid ) begin
			tx_state <= TX_DP_ERDY;
			ep_rdy_num <= erdy_ep;
			ep_dir <= erdy_dir;
		end
	end
	TX_STALL:begin
		//tx_tp_c			<= 1'b1;
		//tx_tp_c_retry	<= LP_TP_NORETRY;
		//tx_tp_c_dir		<= LP_TP_HOSTTODEVICE;
		//tx_tp_c_subtype <= LP_TP_SUB_STALL;
		//tx_tp_c_endp	<= tx_endp;
		//tx_tp_c_nump	<= 5'h0;
		//tx_tp_c_seq		<= 5'h0;
		//tx_tp_c_stream	<= 16'h0;
      //
		//
		//if( tx_tp_c && tx_tp_c_ack) begin
		//	tx_state <= TX_IDLE ;
		//	tx_tp_c <= 0 ;
		//	ep0_stall <= 1 ;
		//end
	end
	TX_DP_NRDY: begin
		tx_tp_c			<= 1'b1;
		tx_tp_c_retry	<= LP_TP_NORETRY;
		tx_tp_c_dir		<= LP_TP_DEVICETOHOST;
		tx_tp_c_subtype <= LP_TP_SUB_NRDY;
		tx_tp_c_endp	<= tx_endp;
		tx_tp_c_nump	<= 5'h0;
		tx_tp_c_seq		<= 5'h0;
		tx_tp_c_stream	<= 16'h0;
      
		
		if( tx_tp_c && tx_tp_c_ack) begin
			tx_tp_c <= 0 ;
			
			tx_state <= TX_IDLE ;
	
		end
	end
	TX_DP_NRDY_1:begin
		tx_tp_c			<= 1'b1;
		tx_tp_c_retry	<= LP_TP_NORETRY;
		tx_tp_c_dir		<= LP_TP_HOSTTODEVICE;
		tx_tp_c_subtype <= LP_TP_SUB_NRDY;
		tx_tp_c_endp	<= tx_out_nrdy_cur_ep;
		tx_tp_c_nump	<= 5'h0;
		tx_tp_c_seq		<= 5'h0;
		tx_tp_c_stream	<= 16'h0;		
      
		
		if( tx_tp_c && tx_tp_c_ack) begin
		
			tx_state <= TX_IDLE ;	
			tx_tp_c <= 0 ;
		end
	end
	TX_DP_ERDY: begin
		tx_tp_c			<= 1'b1;
		tx_tp_c_retry	<= LP_TP_NORETRY;
		tx_tp_c_dir		<= ep_dir;
		tx_tp_c_subtype <= LP_TP_SUB_ERDY;
		tx_tp_c_endp	<= ep_rdy_num;
		tx_tp_c_seq		<= 5'h0;
		tx_tp_c_stream	<= 16'h0;
	
		if( tx_tp_c && tx_tp_c_ack) begin
			tx_state <= TX_IDLE;
			tx_tp_c <= 0 ;
		end
          
		
		// ERDY NumP: an IN endpoint (device-to-host) announces packets it can
		// send, an OUT endpoint (host-to-device) packets it can accept.
		if ( ep_dir == LP_TP_DEVICETOHOST ) begin
			tx_tp_c_nump <=  ( ep_rdy_num == 0 )  ? 1 : IN_EP_BURST [ep_rdy_num]  ;
		end
		else if ( ep_dir == LP_TP_HOSTTODEVICE ) begin
			tx_tp_c_nump <= ( ep_rdy_num == 0 )  ? 1 :  OUT_EP_BURST [ep_rdy_num]  ;
		end
		
	end
	TX_DP_WT:begin
		do_send_dpp_eob   <= dpp_eob ;
		buf_out_len_latch <= buf_out_len ;
		tx_state <= TX_DP_0 ;
	end
	TX_DP_0: begin
		tx_dph			<= 1'b1;
		tx_dph_eob		<= tx_endp == 0 ? 0 : do_send_dpp_eob; // TODO
		tx_dph_dir		<= tx_endp == 0 ? 0 : LP_TP_DEVICETOHOST; // rx_tp_endp
		tx_dph_endp		<= tx_endp;
		tx_dph_seq		<= out_dpp_seq_next_latch;
		tx_dph_len		<= buf_out_len_latch; // TODO
      
		dc <= 0;
		if(tx_dph && tx_dpp_ack) begin
			tx_dph   <= 1'b0;
			tx_state <= TX_DP_1;
		end
	end
	TX_DP_0_0: begin
		tx_dph			<= 1'b1;
		tx_dph_eob		<= 1 ; // TODO
		tx_dph_dir		<= LP_TP_DEVICETOHOST; // rx_tp_endp
		tx_dph_endp		<= tx_endp;
		tx_dph_seq		<= out_dpp_seq_next_latch;
		tx_dph_len		<= 0; // TODO
		tx_dph_iso_0    <= 1;
		dc <= 0;
      
      
		if(tx_dph && tx_dpp_ack) begin
			tx_dph       <= 1'b0;
			tx_state     <= TX_DP_1;
			tx_dph_iso_0 <= 0 ;	
		end
	end	
	TX_DP_1: begin
		if (tx_dpp_done) begin
			// buf_out_arm advances usb3_in_buf.rd_ptr on this same clock edge;
			// step through TX_DP_FAST so buf_out_has_data/len/eob reflect the
			// next packet rather than the packet that just completed. Yield to
			// TX_IDLE if an OUT NRDY is waiting so Bulk IN never starves it.
			if (fast_next_eligible && !out_nrdy_vld) begin
				tx_state <= TX_DP_FAST;
			end else begin
				tx_state <= TX_IDLE;
			end
		end
	end
	TX_DP_FAST: begin
		if (fast_next_dpp) begin
			out_dpp_seq_next_latch <= out_dpp_seq_next;
			do_send_dpp_eob        <= dpp_eob;
			buf_out_len_latch      <= buf_out_len;
			tx_dph                 <= 1'b1;
			tx_dph_eob             <= dpp_eob;
			tx_dph_dir             <= LP_TP_DEVICETOHOST;
			tx_dph_endp            <= tx_endp;
			tx_dph_seq             <= out_dpp_seq_next;
			tx_dph_len             <= buf_out_len;
			dc                     <= 0;
			tx_state               <= TX_DP_0;
		end else begin
			tx_state <= TX_IDLE;
		end
	end
	endcase
	
	
	
	if(rx_state != RX_IDLE) begin
		// missed an incoming transaction!
		if(rx_dph || rx_tp) err_miss_rx <= 1;
	end
	if(tx_state != TX_IDLE) begin
		if(do_send_dpp) err_miss_tx <= 1;
	end
	
	
	if(~reset_n || warm_or_hot_reset) begin
		rx_state <= RX_RESET;
		tx_state <= TX_RESET;
	end

	if(~reset_n || warm_or_hot_reset) begin
		err_miss_rx <= 0;
		err_miss_tx <= 0;
		err_tp_subtype <= 0;
		err_missed_dpp_start <= 0;
		err_missed_dpp_done <= 0;
	end
end



//managing ep NRDY and ERDY 
always @ ( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) begin
		wt_in_ep_rdy <= 0 ;
	end
	else if ( tx_state == TX_DP_NRDY ) begin
		wt_in_ep_rdy[tx_endp] <= 1 ;
	end
	else if ( tx_state == TX_DP_1 && tx_dpp_ack && tx_dph_eob  ) begin
		if ( IN_EP_TYPE [tx_endp] == ISO ) begin
			wt_in_ep_rdy[tx_endp] <= 0 ;
		end
		else if ( IN_EP_TYPE [tx_endp] == CTRL ) begin
			wt_in_ep_rdy[tx_endp] <=  1   ;
		end
		else begin 
			wt_in_ep_rdy[tx_endp] <= 1  ;
		end
	end
   	else if ( tx_tp_b == 1 && tx_tp_b_ack == 1 && tx_tp_b_subtype == LP_TP_SUB_NRDY ) begin
		wt_in_ep_rdy[0] <= 1 ;   
   	end    
	else if ( tx_state == TX_DP_ERDY && ep_dir == LP_TP_DEVICETOHOST ) begin
		wt_in_ep_rdy[ep_rdy_num] <= 0 ;
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) begin
		wt_out_ep_rdy <= 0 ;
	end
	else if ( tx_state == TX_DP_NRDY_1  ) begin
		wt_out_ep_rdy[tx_out_nrdy_cur_ep] <= 1 ;
	end  
	else if ( tx_state == TX_DP_ERDY && ep_dir == LP_TP_HOSTTODEVICE ) begin
		wt_out_ep_rdy[ep_rdy_num] <= 0 ;
	end
end

//managing burst IN dpp
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		out_dpp_seq_latch <= 0 ;
		out_nump_latch <= 0 ;
		burst_in_act <= 0 ;
		host_requests_data <= 0 ;
	end
	else if ( burst_in_act == 0 && !burst_in_stop ) begin
		if ( rx_tp_ack_act && rx_tp_ack_pktpend && rx_tp_ack_nump > 0 ) begin
			burst_in_act <= 1 ;
			out_dpp_seq_latch <= rx_tp_ack_seq ;
			out_nump_latch <= rx_tp_ack_nump ;	
			host_requests_data <= 1 ;
			host_requests_endpt <= rx_tp_ack_endp ;
		end
	end
	else if ( burst_in_act == 1 ) begin
		host_requests_data <= 0 ;
		if ( rx_tp_ack_act && ( rx_tp_ack_endp == tx_endp ) ) begin 
			if ( rx_tp_ack_nump == 0 ) begin
				burst_in_act <= 0 ;
			end
			// The DP with EOB set is acknowledged (no retry, ACK.seq names the
			// packet after the last one sent): the endpoint is in flow control
			// and resumes only through ERDY, whatever NumP the host put in this
			// ACK (USB 3.2 8.10.1). Keeping the burst open here left
			// burst_in_stop and burst_in_act both set: no DP (stopped), no ERDY
			// (burst active), and the IN pipe and EP0 hung (board 2026-10-29).
			else if ( burst_in_stop && !rx_tp_ack_retry &&
			          rx_tp_ack_seq == out_dpp_seq_next ) begin
				burst_in_act <= 0 ;
			end
			else if ( rx_tp_ack_nump > 0 ) begin
				out_dpp_seq_latch <= rx_tp_ack_seq ;
				out_nump_latch <= rx_tp_ack_nump ;				
			end
		end
		else if ( burst_in_stop && IN_EP_TYPE [tx_endp]  == ISO ) begin
			burst_in_act <= 0 ;
		end
		else if ( tx_state == TX_DP_NRDY ) begin
			burst_in_act <= 0 ;
		end
		else if ( tx_state == TX_DP_0_0  ) begin
			burst_in_act <= 0 ;
		end
	end
end



assign fast_next_eligible = (tx_state == TX_DP_1) && tx_dpp_done &&
                            (tx_endp != 4'd0) &&
                            burst_in_act && !burst_in_stop &&
                            !do_send_dpp_rty &&
                            !rx_tp_ack &&
                            !rx_tp_ack_act &&
                            (out_dpp_seq_latch + out_nump_latch != out_dpp_seq_next) ;

assign fast_next_dpp = (tx_state == TX_DP_FAST) &&
                     (tx_endp != 4'd0) &&
                     burst_in_act && !burst_in_stop &&
                     !do_send_dpp_rty &&
                     !rx_tp_ack &&
                     !rx_tp_ack_act &&
                     (out_dpp_seq_latch + out_nump_latch != out_dpp_seq_next) &&
                     buf_out_has_data ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		out_dpp_seq_next <= 0 ;
	end
	else if ( burst_in_act == 0 && rx_tp_ack_act && rx_tp_ack_pktpend && rx_tp_ack_nump > 0 ) begin
		out_dpp_seq_next <= rx_tp_ack_seq ;
	end
	else if (  !do_send_dpp_ack && do_send_dpp_rty ) begin
		out_dpp_seq_next <= rty_seq_latch ;
	end
	else if ( (do_send_dpp && do_send_dpp_ack) || fast_next_dpp ) begin
		out_dpp_seq_next <= out_dpp_seq_next + 1 ;
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		rty_seq_latch <= 0 ;
	end
	else if ( burst_in_act == 1 && rx_tp_ack_act && rx_tp_ack_retry && ( rx_tp_ack_endp == tx_endp ) ) begin
		rty_seq_latch <= rx_tp_ack_seq ;
	end
end


always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		do_send_dpp <= 0 ;
	end
	else if ( do_send_dpp_ack ) begin
		do_send_dpp <= 0 ;
		do_send_dpp_rty_latch <= 0 ;
	end		
	else if ( tx_state == TX_IDLE && !do_send_dpp && out_dpp_seq_latch + out_nump_latch != out_dpp_seq_next  && burst_in_act && !burst_in_stop ) begin
		do_send_dpp <= 1 ;
      	do_send_dpp_rty_latch <= do_send_dpp_rty ;
	end
end


always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
      do_send_dpp_rty <= 0 ;
   end
	else if ( burst_in_act == 1 && rx_tp_ack_act && rx_tp_ack_retry && ( rx_tp_ack_endp == tx_endp ) ) begin
		do_send_dpp_rty <= 1 ;
	end
   else if ( do_send_dpp_rty_latch &&  do_send_dpp && do_send_dpp_ack ) begin
      do_send_dpp_rty <= 0 ;
   end
end


always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		burst_in_stop <= 0 ;
	end
	else if ( !burst_in_stop &&
	          ((do_send_dpp_ack && !do_send_dpp_rty_latch) || (tx_state == TX_DP_WT) || fast_next_dpp) &&
	          dpp_eob ) begin
		burst_in_stop <= 1 ;
	end
	//else if ( !burst_in_act && IN_EP_TYPE [tx_endp]  == ISO ) begin
	else if ( !burst_in_act  ) begin
		burst_in_stop <= 0 ;
	end     
	else if ( rx_tp_ack_act && rx_tp_ack_retry && ( rx_tp_ack_endp == tx_endp ) ) begin
		burst_in_stop <= 0 ;
	end
	else if ( rx_tp_ack_act && rx_tp_ack_nump == 0 && ( rx_tp_ack_endp == tx_endp ) ) begin
		burst_in_stop <= 0 ;
	end   
end

generate 
   for ( i = 0 ; i < 16 ; i ++ ) begin : gen_out_lpf
      if ( OUT_EP_DEF[i] == 1 ) begin
         always @ ( posedge local_clk or negedge reset_n ) begin
            if ( !reset_n ) begin
               transfer_out_lpf [i] <= 0 ;               
            end
            else begin
               if ( rx_dph && rx_dph_endp == i ) begin
                  if ( !rx_dph_pktpend ) begin
                     transfer_out_lpf [i] <= 1 ; 
                  end
                  else if ( OUT_EP_TYPE [i] == CTRL && rx_dph_len[15:9] == 0 ) begin
                     transfer_out_lpf [i] <= 1 ;
                  end
                  else if ( OUT_EP_TYPE[i] == ISO && rx_dph_eob ) begin
                     transfer_out_lpf [i] <= 1 ;                  
                  end
                  else if ( OUT_EP_TYPE[i] == BULK  && rx_dph_len[15:10] == 0 ) begin
                     transfer_out_lpf [i] <= 1 ;                  
                  end                  
                  else begin
                     transfer_out_lpf [i] <= 0 ;   
                  end
               end
            end
         end
      end
   end
endgenerate
           
reg ep_rst_n ;
always @ ( posedge local_clk or negedge reset_n ) begin
   if (!reset_n ) begin
      ep_rst_n <= 0 ;
   end
   else begin
      ep_rst_n <= 1 ;
   end
end

////////////////////////////////////////////////////////////
//
// ENDPOINT 0 IN/OUT
//
////////////////////////////////////////////////////////////
usb3_ep0 #(
    .IN_EP_TYPE_P      (IN_EP_TYPE_P),
    .OUT_EP_TYPE_P     (OUT_EP_TYPE_P),
    .IN_EP_BURST_P     (IN_EP_BURST_P),
    .OUT_EP_BURST_P    (OUT_EP_BURST_P),
    .IN_EP_MAX_SIZE_P  (IN_EP_MAX_SIZE_P),
    .OUT_EP_MAX_SIZE_P (OUT_EP_MAX_SIZE_P),
    .IN_EP_PP_NUM_P    (IN_EP_PP_NUM_P),
    .OUT_EP_PP_NUM_P   (OUT_EP_PP_NUM_P)
) iu3ep0
(
	.slow_clk			( slow_clk )
	,.local_clk			( local_clk )
//	,.reset_n			( reset_n & !warm_or_hot_reset )
	,.reset_n			( ep_rst_n & !warm_or_hot_reset )
	
	,.err_setup_pkt		()
	,.set_device_low_power_state ( set_device_low_power_state )
	,.set_device_low_power_state_ack ( set_device_low_power_state_ack )
	
	
	,.ltssm_state		(ltssm_state)
	
	,.buf_in_data		   ( buf_in_data_mem 		   [0])
	,.buf_in_wren		   ( buf_in_wren_mem 		   [0])
   ,.buf_in_lpf         ( transfer_out_lpf         [0])
	,.buf_in_ready		   ( buf_in_ready_mem 		   [0])
	,.buf_in_commit      ( buf_in_commit_mem 	      [0])
	,.buf_in_commit_len  ( buf_in_commit_len_mem    [0])
   ,.rx_dpp_crcgood     ( rx_dpp_crcgood              )
   ,.rx_dph_setup       ( rx_dph_setup                )
   ,.rx_dph_len         ( rx_dph_len                  )
   ,.rx_dph_endp        ( rx_dph_endp                 )
	
	,.buf_out_q			( buf_out_q_mem 		   [0] )
	,.buf_out_len		( buf_out_len_mem		   [0] )
	,.buf_out_last		( buf_out_last_mem      [0] )
	,.buf_out_hasdata	( buf_out_has_data_mem 	[0] )
	,.buf_out_arm		( buf_out_arm_mem 		[0] )
	,.buf_out_rden		( buf_out_rden_mem		[0] )
	
	
	,.buf_out_dp_acked	( buf_out_dp_acked[0] )
	,.in_ep_rty			   ( in_ep_rty [0] )
	
	
	// external interface 
   ,.transfer_in_mem_wr             (transfer_in_mem_wr        [0]) //input              
   ,.transfer_in_mem_wr_mask        (transfer_in_mem_wr_mask   [0]) //input   [3:0]  
   ,.transfer_in_mem_wr_addr        (transfer_in_mem_wr_addr   [0]) //input   [13:0] 
   ,.transfer_in_mem_wr_data        (transfer_in_mem_wr_data   [0]) //input   [31:0] 	 	
   ,.transfer_in_mem_commit         (transfer_in_mem_commit    [0]) //input          	
   ,.transfer_in_mem_commit_len     (transfer_in_mem_commit_len[0]) //input   [15:0] 
   ,.transfer_in_mem_ready          (transfer_in_mem_ready     [0]) //output         
   ,.transfer_in_done               (transfer_in_done          [0]) //output         
   ,.transfer_in_mem_empty          (transfer_in_mem_empty     [0]) //output         
	
   ,.transfer_out_mem_has_data     (transfer_out_mem_has_data[0]) // output          
   ,.transfer_out_mem_len          (transfer_out_mem_len     [0]) // output  [15:0] 
   ,.transfer_out_mem_rd_addr      (transfer_out_mem_rd_addr [0]) // input   [13:0] 
   ,.transfer_out_mem_rd_data      (transfer_out_mem_rd_data [0]) // output  [31:0] 
   ,.transfer_out_mem_clr          (transfer_out_mem_clr     [0]) // input          
	
	
	// requests

	,.request_active 			         (request_active 	)
	,.bmRequestType			         (bmRequestType  	)
	,.bRequest				            (bRequest	   	)
	,.wValue			                  (wValue		 	)
	,.wIndex			                  (wIndex		 	)
	,.wLength				            (wLength		 	)
	,.request_commit					(request_commit)
	,.wait_user_commit_request			(wait_user_commit_request)	
	,.send_stall						(ep0_stall_sent )
	
	,.set_address 					      (set_address)
	,.dev_address                    (dev_address_q)
	,.set_address_ack				      (set_address_ack)

	,.enter_status_stage			      (enter_status_stage)
);

////////////////////////////////////////////////////////////
//
// ENDPOINT 1 ~ 15  IN
//
////////////////////////////////////////////////////////////
generate 
   for ( i = 1 ; i < 16 ; i ++ ) begin : gen_in_ep_ping_pong
      if ( IN_EP_DEF[i] == 1 ) begin
         usb3_in_buf
         #(
            .TRANSFER_MAX_SIZE           (IN_EP_TRANSFER_MAX_SIZE[i])   
            ,.TRANSFER_EDNPT_TYPE        (IN_EP_TYPE[i]) 
            ,.TRANSFER_MEM_PP_NUM        (IN_EP_MEM_PP_NUM[i]) 
         )
         transfer_in_mem_ping_pong_inst
         (
             .clk          (local_clk) //input  
            ,.rst_n        (ep_rst_n & !warm_or_hot_reset  ) //input  
               
            ,.transfer_in_mem_wr          (transfer_in_mem_wr        [i] & !in_ep_halt[i] ) // input          
            ,.transfer_in_mem_wr_mask     (transfer_in_mem_wr_mask   [i]) // input  [3:0]   
            ,.transfer_in_mem_wr_addr     (transfer_in_mem_wr_addr   [i]) // input  [13:0]  
            ,.transfer_in_mem_wr_data     (transfer_in_mem_wr_data   [i]) // input  [31:0]  
            ,.transfer_in_mem_commit      (transfer_in_mem_commit    [i] & !in_ep_halt[i] ) // input          
            ,.transfer_in_mem_commit_len  (transfer_in_mem_commit_len[i]) // input  [15:0]  
            ,.transfer_in_mem_ready       (transfer_in_mem_ready     [i]) // output          
            ,.transfer_in_done            (transfer_in_done          [i]) // output    
            ,.transfer_in_mem_empty       (transfer_in_mem_empty     [i]) // output 
            
            
            
            ,.transfer_in_pkt_ready       (buf_out_has_data_mem[i]   ) //output           
            ,.transfer_in_pkt_len         (buf_out_len_mem     [i]   ) //output   [10:0]  
            ,.transfer_in_pkt_last        (buf_out_last_mem    [i]   ) //output           
            ,.transfer_in_pkt_rd_en       (buf_out_rden_mem    [i]   ) //input           
            ,.transfer_in_pkt_sent        (buf_out_arm_mem     [i]   ) //input           
            ,.transfer_in_pkt_rd_data     (buf_out_q_mem       [i]   ) //output   [31:0]  
            
            ,.transfer_in_pkt_acked       (buf_out_dp_acked[i]  ) // input          
            ,.transfer_in_pkt_rty         (in_ep_rty       [i]  ) // input          
            
         );
      end
   end
endgenerate

////////////////////////////////////////////////////////////
//
// ENDPOINT 1 ~ 15  OUT
//
////////////////////////////////////////////////////////////
generate 
   for ( i = 1 ; i < 16 ; i ++ ) begin : gen_out_ep_ping_pong
      if ( OUT_EP_DEF[i] == 1 ) begin
         usb3_out_buf
         #(
             .TRANSFER_MAX_SIZE           (OUT_EP_TRANSFER_MAX_SIZE[i])   
            ,.TRANSFER_EDNPT_TYPE         (OUT_EP_TYPE[i]) 
            ,.TRANSFER_MEM_PP_NUM         (OUT_EP_MEM_PP_NUM[i]) 
         )usb3_out_buf
         (
             .clk    (local_clk) //input  
            ,.rst_n  (ep_rst_n & !warm_or_hot_reset  ) //input  
         
            ,.transfer_out_mem_wr            (buf_in_wren_mem[i]      & !out_ep_halt[i]) //input          
            ,.transfer_out_mem_wr_data       (buf_in_data_mem[i]      ) //input  [31:0]  
            ,.transfer_out_mem_commit        (buf_in_commit_mem[i]    & !out_ep_halt[i]) //input          
            ,.transfer_out_mem_commit_len    (buf_in_commit_len_mem[i]) //input  [15:0]  
            ,.transfer_out_mem_lpf           (transfer_out_lpf[i] ) //input          
            ,.transfer_out_mem_restart       (rx_dpp_start && rx_endp == i) //input: DPP start for this endpoint
            ,.transfer_out_mem_ready         (buf_in_ready_mem[i]) //output          
            
            
            ,.transfer_out_mem_has_data      (transfer_out_mem_has_data[i]) //output          
            ,.transfer_out_mem_len           (transfer_out_mem_len     [i]) //output  [15:0]  
            ,.transfer_out_mem_rd_addr       (transfer_out_mem_rd_addr [i]) //input   [13:0]  
            ,.transfer_out_mem_rd_data       (transfer_out_mem_rd_data [i]) //output  [31:0]  
            ,.transfer_out_mem_clr           (transfer_out_mem_clr     [i]) //input           
            
         );
      end
   end
endgenerate

// Last IN-direction ACK TP seen for any endpoint (live), to diagnose a burst
// that stays open after EOB.
reg [4:0] dbg_last_in_ack_seq, dbg_last_in_ack_nump;
reg       dbg_last_in_ack_rty;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		dbg_last_in_ack_seq <= 0; dbg_last_in_ack_nump <= 0; dbg_last_in_ack_rty <= 0;
	end
	else if ( rx_tp_ack_act && rx_tp_ack_d ) begin
		dbg_last_in_ack_seq  <= rx_tp_ack_seq;
		dbg_last_in_ack_nump <= rx_tp_ack_nump;
		dbg_last_in_ack_rty  <= rx_tp_ack_retry;
	end
end
assign dbg_dpp_pulse = (do_send_dpp && do_send_dpp_ack) || fast_next_dpp;
assign dbg_eob_pulse = (do_send_dpp && do_send_dpp_ack && do_send_dpp_eob) || (fast_next_dpp && dpp_eob);
assign dbg_prot_live = { burst_in_act, burst_in_stop, do_send_dpp,            // [27:25]
                         wt_in_ep_rdy[1], buf_out_has_data_mem[1],            // [24:23]
                         dbg_last_in_ack_rty,                                 // [22]
                         dbg_last_in_ack_nump,                                // [21:17]
                         dbg_last_in_ack_seq,                                 // [16:12]
                         out_dpp_seq_next,                                    // [11:7]
                         out_dpp_seq_latch[4:0],                              // [6:2]
                         tx_state == TX_IDLE, rx_state == RX_IDLE };          // [1:0]

// Protocol events for the IN event recorder: one cycle per header the protocol
// layer receives (TP, DPH), per DPP result, and per header it hands to the link
// (DP header on tx_dpp_ack, TP on its channel ack). Observation only.
reg dbg_rx_tp_q, dbg_rx_dph_q;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		dbg_rx_tp_q <= 0; dbg_rx_dph_q <= 0;
	end
	else begin
		dbg_rx_tp_q <= rx_tp; dbg_rx_dph_q <= rx_dph;
	end
end
wire dbg_ev_rx_tp  = rx_tp  && !dbg_rx_tp_q;
wire dbg_ev_rx_dph = rx_dph && !dbg_rx_dph_q;
wire [1:0]  dbg_ev_rx_kind = dbg_ev_rx_tp ? 2'd1 : dbg_ev_rx_dph ? 2'd2 : 2'd0;
// TP:  {pad 5, hosterr, pktpend, d, retry, nump 5, seq 5, endp 4, subtype 4}
// DPH: {pad 4, pktpend, setup, eob, len 11, seq 5, endp 4}
wire [26:0] dbg_ev_rx_fields = dbg_ev_rx_tp ?
	{ 5'd0, rx_tp_hosterr, rx_tp_pktpend, rx_tp_d, rx_tp_retry, rx_tp_nump, rx_tp_seq, rx_tp_endp, rx_tp_subtype } :
	dbg_ev_rx_dph ?
	{ 4'd0, rx_dph_pktpend, rx_dph_setup, rx_dph_eob, rx_dph_len[10:0], rx_dph_seq, rx_dph_endp } : 27'd0;
wire dbg_ev_tx_dp = ( tx_state == TX_DP_0 || tx_state == TX_DP_0_0 ) && tx_dph && tx_dpp_ack;
wire dbg_ev_tx_a = tx_tp_a && tx_tp_a_ack;
wire dbg_ev_tx_b = tx_tp_b && tx_tp_b_ack;
wire dbg_ev_tx_c = tx_tp_c && tx_tp_c_ack;
wire dbg_ev_tx_d = tx_tp_d && tx_tp_d_ack;
wire dbg_ev_tx_tp = dbg_ev_tx_a | dbg_ev_tx_b | dbg_ev_tx_c | dbg_ev_tx_d;
wire [1:0] dbg_ev_tx_ch = dbg_ev_tx_a ? 2'd0 : dbg_ev_tx_b ? 2'd1 : dbg_ev_tx_c ? 2'd2 : 2'd3;
// DP:  {pad 5, dir, eob, len 11, seq 5, endp 4}
// TP:  {pad 7, dir, retry, nump 5, seq 5, endp 4, subtype 4}
wire [26:0] dbg_ev_tx_fields = dbg_ev_tx_dp ?
	{ 5'd0, tx_dph_dir, tx_dph_eob, tx_dph_len[10:0], tx_dph_seq, tx_dph_endp } :
	dbg_ev_tx_a ? { 7'd0, tx_tp_a_dir, tx_tp_a_retry, tx_tp_a_nump, tx_tp_a_seq, tx_tp_a_endp, tx_tp_a_subtype } :
	dbg_ev_tx_b ? { 7'd0, tx_tp_b_dir, tx_tp_b_retry, tx_tp_b_nump, tx_tp_b_seq, tx_tp_b_endp, tx_tp_b_subtype } :
	dbg_ev_tx_c ? { 7'd0, tx_tp_c_dir, tx_tp_c_retry, tx_tp_c_nump, tx_tp_c_seq, tx_tp_c_endp, tx_tp_c_subtype } :
	dbg_ev_tx_d ? { 7'd0, tx_tp_d_dir, tx_tp_d_retry, tx_tp_d_nump, tx_tp_d_seq, tx_tp_d_endp, tx_tp_d_subtype } : 27'd0;
wire [1:0] dbg_ev_tx_kind = dbg_ev_tx_dp ? 2'd1 : dbg_ev_tx_tp ? 2'd2 : 2'd0;
assign dbg_prot_evt = { dbg_ev_tx_fields, dbg_ev_tx_ch, dbg_ev_tx_kind,      // [61:31]
                        rx_dpp_done, rx_dpp_crcgood,                         // [30:29]
                        dbg_ev_rx_fields, dbg_ev_rx_kind };                  // [28:0]

`ifdef USB3_ILA_DEBUG
// ---------------------------------------------------------------------------
// OUT-STALL diagnostic nets (ILA build only; no functional fan-out).
// ---------------------------------------------------------------------------
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_send_stall = send_stall;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_send_ack   = send_ack;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_tx_nrdy    = tx_out_ep_NRDY;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_rx_seq_ok  = rx_seq_ok;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_dpp_done   = rx_dpp_done;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_commit_req = wait_user_commit_request;
(* mark_debug = "true", dont_touch = "true" *) wire [3:0]  dbgo_rx_endp    = rx_endp;
(* mark_debug = "true", dont_touch = "true" *) wire [3:0]  dbgo_stall_ep   = stall_ep;
(* mark_debug = "true", dont_touch = "true" *) wire [4:0]  dbgo_rx_state   = rx_state;
(* mark_debug = "true", dont_touch = "true" *) wire [15:0] dbgo_out_halt   = out_ep_halt;

// Round 2 (2026-11-21): device-sent ACK fields + protocol anomaly flags, to tell a
// silence/timeout failure apart from a STALL/NRDY one.
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_tp_a        = tx_tp_a;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_tp_a_retry  = tx_tp_a_retry;
(* mark_debug = "true", dont_touch = "true" *) wire [3:0]  dbgo_tp_a_sub    = tx_tp_a_subtype;
(* mark_debug = "true", dont_touch = "true" *) wire [3:0]  dbgo_tp_a_endp   = tx_tp_a_endp;
(* mark_debug = "true", dont_touch = "true" *) wire [4:0]  dbgo_tp_a_nump   = tx_tp_a_nump;
(* mark_debug = "true", dont_touch = "true" *) wire [4:0]  dbgo_tp_a_seq    = tx_tp_a_seq;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_dpp_ready   = rx_in_dpp_wasready;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_err_sub     = err_tp_subtype;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_err_mdpp_s  = err_missed_dpp_start;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_err_mdpp_d  = err_missed_dpp_done;

// Round 4 (2026-11-21): RX_DPH_1 deadlock forensics. The failure snapshot shows
// rx_state stuck in RX_DPH_1 waiting for rx_dpp_done; these expose whether the
// DPP end arrives and how much payload was counted.
(* mark_debug = "true", dont_touch = "true" *) wire        dbgo_dpp_done2   = rx_dpp_done;
(* mark_debug = "true", dont_touch = "true" *) wire [10:0] dbgo_recv_count  = recv_count;
(* mark_debug = "true", dont_touch = "true" *) wire [4:0]  dbgo_in_dpp_seq2  = in_dpp_seq;
`endif

endmodule
