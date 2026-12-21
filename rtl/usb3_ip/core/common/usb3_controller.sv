
module usb3_controller #(
    parameter [16*2-1:0]  IN_EP_TYPE_P      = {26'd0, 2'b10, 2'b10, 2'b00},
    parameter [16*2-1:0]  OUT_EP_TYPE_P     = {24'd0, 2'b10, 2'b00, 2'b10, 2'b00},
    parameter [16*5-1:0]  IN_EP_BURST_P     = {65'd0, 5'd16, 5'd16, 5'd1},
    parameter [16*5-1:0]  OUT_EP_BURST_P    = {60'd0, 5'd16, 5'd0, 5'd16, 5'd1},
    parameter [16*16-1:0] IN_EP_MAX_SIZE_P  = {208'd0, 16'd1024, 16'd1024, 16'd1024},
    parameter [16*16-1:0] OUT_EP_MAX_SIZE_P = {192'd0, 16'd1024, 16'd0, 16'd2048, 16'd1024},
    parameter [16*8-1:0]  IN_EP_PP_NUM_P    = {104'd0, 8'd16, 8'd16, 8'd1},
    parameter [16*8-1:0]  OUT_EP_PP_NUM_P   = {96'd0, 8'd8, 8'd0, 8'd16, 8'd1},
    // P1-4: EP0 asserts set_device_low_power_state ~255 cycles after every
    // control transfer's status stage. Wired to 0 this vendor path is inert;
    // enabling it makes the device LGO_U3 after each control transfer (host
    // must then LFPS-wake the link). Default 0 = board-proven behaviour.
    parameter AUTO_LGO_U3_EN = 0
) (


input	wire			phy_clk
,input	wire			reset_n

// User-layer EP0 STALL request (level) and LTSSM state observation.
,input	wire			ep0_stall_req
,output	wire	[4:0]	ltssm_state_o
,output	wire	[127:0]	dbg_lfps_o
,output	wire	[31:0]	dbg_train_o
,output	wire	[5:0]	dbg_state_o
,output wire [55:0]  dbg_u0_epoch_o
,output wire [127:0] dbg_hp_tx_o
,output wire         dbg_hp_tx_vld_o
,output wire [55:0]  dbg_live_obs_o    // {protocol EP1 state, link queue/credit state}, live
,output wire [98:0]  dbg_evt_o         // {link events 32, link events 5, protocol events 62}, per cycle
,output wire        dbg_dpp_pulse      // one cycle per IN data packet header sent
,output wire        dbg_eob_pulse      // one cycle per DP header sent with EOB


,input	wire	[31:0]	phy_pipe_rx_data
,input	wire	[3:0]	phy_pipe_rx_datak
,input	wire			phy_pipe_rx_valid
,output	wire	[31:0]	phy_pipe_tx_data
,output	wire	[3:0]	phy_pipe_tx_datak

,output	wire			phy_reset_n
,output	wire			phy_tx_detrx_lpbk
,output	wire			phy_det_req
,output	wire	[3:0]	dbg_first_cause_o
,output	wire			phy_tx_elecidle
,input	wire			phy_rx_elecidle
,input	wire	[2:0]	phy_rx_status
,output	wire	[1:0]	phy_power_down
,input   wire			phy_phy_status
,input	wire			phy_pwrpresent

,output	wire			phy_tx_oneszeros
,output	wire	[1:0]	phy_tx_deemph
,output	wire	[2:0]	phy_tx_margin
,output	wire			phy_tx_swing
,output	wire			phy_rx_polarity
,output	wire			phy_rx_termination
,output	wire			phy_rate
,output	wire			phy_elas_buf_mode



,output wire 	warm_or_hot_reset 
,output reg 	itp_received 
,output reg		attached 

,output wire  host_requests_data_from_endpt  
,output wire  [3:0] host_requests_endpt_num

// requests
,output wire			request_active 	
,output wire	[7:0]	bmRequestType	
,output wire	[7:0]	bRequest		
,output wire	[15:0]	wValue			
,output wire	[15:0]	wIndex			
,output wire	[15:0]	wLength		
// Observation only: the received header that owns the current packet, and its
// CRC verdict. Hardware latched a SETUP whose four fields decode to
// bmRequestType=0x18 / bRequest=0x45 -- not a legal standard request -- while
// simulation passes the same path (tb_ku3p_link checks the first SETUP's bytes
// and CRC at the link boundary). Those two facts are separable only by knowing
// which header owned that payload: a DPH with setup=0 or len!=8 means the EP0
// latch bound the payload to the wrong header; setup=1 and len=8 means the
// bytes really arrived that way.
,output wire        	dbg_rx_dph_setup
,output wire	[15:0]	dbg_rx_dph_len
,output wire	[3:0]	dbg_rx_dph_endp
,output wire	[4:0]	dbg_rx_dph_seq
,output wire        	dbg_rx_dpp_crcgood
,input  wire        	request_commit
,output wire        	wait_user_commit_request
,input  wire 	[15:0]	in_ep_halt 
,input  wire 	[15:0]	out_ep_halt

// user 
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
  

);

assign phy_pipe_half_clk      		= phy_clk ;
assign phy_pipe_half_clk_phase 		= phy_clk ;
assign phy_pipe_quarter_clk    		= phy_clk ;
assign ext_clk = phy_clk ;





	wire set_device_low_power_state ;
	wire set_device_low_power_state_ack ;

	reg 			reset_1, reset_2;				// local reset
	wire			local_reset		= reset_n & phy_pwrpresent;

	

	wire	[4:0]	ltssm_state;
	wire	[127:0]	dbg_lfps;
	wire	[31:0]	dbg_train;
	wire	[5:0]	dbg_state;
	wire	[3:0]	dbg_first_cause;
	wire			port_rx_term;
	wire			port_tx_detrx_lpbk;
	wire			port_tx_elecidle;

	wire	[1:0]	port_power_down;
	wire			port_power_go;
	wire			port_power_ack;
	wire			port_power_err;
	wire			ltssm_hot_reset;

	wire			ltssm_training;
	wire			ltssm_train_hot_reset;
	wire			ltssm_train_rxeq;
	wire			ltssm_train_rxeq_pass;
	wire			ltssm_train_active;
	wire			ltssm_train_ts1;
	wire			ltssm_train_ts2;
	wire			ltssm_train_config;
	wire			ltssm_train_idle;
	wire			ltssm_train_idle_pass;
	wire			ltssm_compliance;

	wire			partner_detect;
	wire			partner_looking;
	wire			partner_detected;

	wire			lfps_recv_active;
	wire			lfps_recv_poll_u1;
	wire			lfps_recv_ping;
	wire			lfps_recv_reset;
	wire			lfps_recv_u2lb;
	wire			lfps_recv_u3;

	wire			ltssm_warm_reset;

	

	wire		[31:0]	link_in_data;
	wire		[3:0]	link_in_datak;
	wire				link_in_active;
	wire		[31:0]	link_out_data;
	wire		[3:0]	link_out_datak;
	wire				link_out_active;
	wire				link_out_stall;
	wire				ltssm_go_disabled;
	wire				ltssm_go_recovery;
	wire		[2:0]	ltssm_go_u;
	
	wire [6:0] dev_address ;

	//wire	[31:0]	prot_in_data;
	//wire	[3:0]	prot_in_datak;
	//wire			prot_in_active;

	wire	[1:0]	prot_endp_mode_rx;
	wire	[1:0]	prot_endp_mode_tx;
	wire	[6:0]	prot_dev_addr;



	wire			prot_rx_tp;
	wire			prot_rx_tp_hosterr;
	wire			prot_rx_tp_retry;
	wire			prot_rx_tp_d;
	wire			prot_rx_tp_pktpend;
	wire	[3:0]	prot_rx_tp_subtype;
	wire	[3:0]	prot_rx_tp_endp;
	wire	[4:0]	prot_rx_tp_nump;
	wire	[4:0]	prot_rx_tp_seq;
	wire	[15:0]	prot_rx_tp_stream;

	wire			prot_rx_dph;
	wire			prot_rx_dph_eob;
	wire			prot_rx_dph_setup;
	wire			prot_rx_dph_pktpend;
	wire	[3:0]	prot_rx_dph_endp;
	wire	[4:0]	prot_rx_dph_seq;
	wire	[15:0]	prot_rx_dph_len;
	wire			prot_rx_dpp_start;
	wire			prot_rx_dpp_done;
	wire			prot_rx_dpp_crcgood;

	// Observation only (no functional fan-out): see the port comment.
	assign dbg_rx_dph_setup   = prot_rx_dph_setup;
	assign dbg_rx_dph_len     = prot_rx_dph_len;
	assign dbg_rx_dph_endp    = prot_rx_dph_endp;
	assign dbg_rx_dph_seq     = prot_rx_dph_seq;
	assign dbg_rx_dpp_crcgood = prot_rx_dpp_crcgood;

	wire			prot_tx_tp_a;
	wire			prot_tx_tp_a_retry;
	wire			prot_tx_tp_a_dir;
	wire	[3:0]	prot_tx_tp_a_subtype;
	wire	[3:0]	prot_tx_tp_a_endp;
	wire	[4:0]	prot_tx_tp_a_nump;
	wire	[4:0]	prot_tx_tp_a_seq;
	wire	[15:0]	prot_tx_tp_a_stream;
	wire			prot_tx_tp_a_ack;

	wire			prot_tx_tp_b;
	wire			prot_tx_tp_b_retry;
	wire			prot_tx_tp_b_dir;
	wire	[3:0]	prot_tx_tp_b_subtype;
	wire	[3:0]	prot_tx_tp_b_endp;
	wire	[4:0]	prot_tx_tp_b_nump;
	wire	[4:0]	prot_tx_tp_b_seq;
	wire	[15:0]	prot_tx_tp_b_stream;
	wire			prot_tx_tp_b_ack;

	wire			prot_tx_tp_c;
	wire			prot_tx_tp_c_retry;
	wire			prot_tx_tp_c_dir;
	wire	[3:0]	prot_tx_tp_c_subtype;
	wire	[3:0]	prot_tx_tp_c_endp;
	wire	[4:0]	prot_tx_tp_c_nump;
	wire	[4:0]	prot_tx_tp_c_seq;
	wire	[15:0]	prot_tx_tp_c_stream;
	wire			prot_tx_tp_c_ack;
   
   
   wire			prot_tx_tp_d;
	wire			prot_tx_tp_d_retry;
	wire			prot_tx_tp_d_dir;
	wire	[3:0]	prot_tx_tp_d_subtype;
	wire	[3:0]	prot_tx_tp_d_endp;
	wire	[4:0]	prot_tx_tp_d_nump;
	wire	[4:0]	prot_tx_tp_d_seq;
	wire	[15:0]prot_tx_tp_d_stream;
	wire			prot_tx_tp_d_ack;

	wire			prot_tx_dph;
	wire			prot_tx_dph_eob;
	wire			prot_tx_dph_dir;
	wire	[3:0]	prot_tx_dph_endp;
	wire	[4:0]	prot_tx_dph_seq;
	wire	[15:0]	prot_tx_dph_len;
	wire			prot_tx_dpp_ack;
	wire			prot_tx_dpp_done;
	wire			prot_tx_dph_iso_0;


	wire	[9:0]	prot_buf_in_addr;
	wire	[31:0]	prot_buf_in_data;
	wire			prot_buf_in_wren;
	wire			prot_buf_in_ready;
	wire			prot_buf_in_commit;
	wire	[10:0]	prot_buf_in_commit_len;
	wire			prot_buf_in_commit_ack;

	wire	[9:0]	prot_buf_out_addr;
	wire	[31:0]	prot_buf_out_q;
	reg	[31:0]	prot_buf_out_q_d;
	wire	[10:0]	prot_buf_out_len;
	wire			prot_buf_out_hasdata;
	wire			prot_buf_out_arm;
	wire			prot_buf_out_arm_ack;
	wire			prot_in_dpp_wasready ;
	


always @(posedge phy_pipe_half_clk ) begin

	// synchronize external reset to local domain
	{reset_2, reset_1} <= {reset_1, local_reset};

end

	assign			phy_reset_n = reset_2;			// TUSB1310A has minimum 1uS pulse width for RESET
													// responsibility of the toplevel module to supply this reset
													// NOTE: reset entire phy will cause loss of PLL lock
													// reset the PHY along with all our core code if cable unplugged
	assign			phy_out_enable = 1'b1;

	wire	[1:0]	mux_tx_margin;

	parameter		XTAL_SEL			= 1'b0; 	// crystal input
	parameter		OSC_SEL				= 1'b1; 	// clock input
	parameter [2:0]	SSC_DIS				= 2'b11;	// spread spectrum clock disable
	parameter [2:0]	SSC_EN				= 2'b00;	// spread spectrum clock enable
	parameter		PIPE_16BIT			= 1'b0;		// sdr 16bit pipe interface
	// strap pins
//	assign			phy_rx_elecidle 	= reset_2 ? 1'bZ : XTAL_SEL;
	assign			phy_tx_margin	  	= reset_2 ? mux_tx_margin  : SSC_DIS;
	assign			phy_phy_status_o 	= reset_2 ? 1'bZ : PIPE_16BIT;

////////////////////////////////////////////////////////////
//
// USB 3.0 PIPE3 interface
//
////////////////////////////////////////////////////////////

	wire		ltssm_reset_n;
usb3_g1_pipe
iu3p (

	.slow_clk				( phy_pipe_quarter_clk ),
	.local_clk				( phy_pipe_half_clk ),
	.local_clk_capture		( phy_pipe_half_clk_phase ),
	.reset_n				( reset_2 ),
	.ltssm_reset_n			( ltssm_reset_n ),

	.phy_pipe_rx_data		( phy_pipe_rx_data ),
	.phy_pipe_rx_datak		( phy_pipe_rx_datak	 ),
	.phy_pipe_rx_valid		( {phy_pipe_rx_valid,phy_pipe_rx_valid} ),
	.phy_pipe_tx_data		( phy_pipe_tx_data ),
	.phy_pipe_tx_datak		( phy_pipe_tx_datak ),

	.phy_tx_detrx_lpbk		( phy_tx_detrx_lpbk ),
	.phy_det_req			( phy_det_req ),
	.phy_tx_elecidle		( phy_tx_elecidle ),
	.phy_rx_elecidle		( phy_rx_elecidle ),
	.phy_rx_status			( {3'b000,phy_rx_status} ),
	.phy_power_down			( phy_power_down ),
	.phy_phy_status			( {1'b0,phy_phy_status} ),
	.phy_pwrpresent			( phy_pwrpresent ),

	.phy_tx_oneszeros		( phy_tx_oneszeros ),
	.phy_tx_deemph			( phy_tx_deemph ),
	.phy_tx_margin			( mux_tx_margin ),
	.phy_tx_swing			( phy_tx_swing ),
	.phy_rx_polarity		( phy_rx_polarity ),
	.phy_rx_termination		( phy_rx_termination ),
	.phy_rate				( phy_rate ),
	.phy_elas_buf_mode		( phy_elas_buf_mode ),

	.link_in_data			( link_in_data ),
	.link_in_datak			( link_in_datak ),
	.link_in_active			( link_in_active ),
	.link_out_data			( link_out_data ),
	.link_out_datak			( link_out_datak ),
	.link_out_active		( link_out_active ),
	.link_out_stall			( link_out_stall ),

	.partner_detect			( partner_detect ),
	.partner_looking		( partner_looking ),
	.partner_detected		( partner_detected ),

	.ltssm_tx_detrx_lpbk	( port_tx_detrx_lpbk ),
	.ltssm_tx_elecidle		( port_tx_elecidle ),
	.ltssm_power_down		( port_power_down ),
	.ltssm_power_go			( port_power_go ),
	.ltssm_power_ack		( port_power_ack ),
	.ltssm_hot_reset		( ltssm_hot_reset ),
	.ltssm_loopback			( ltssm_loopback ),
	.ltssm_local_loopback	( ltssm_local_loopback ),

	.ltssm_state				( ltssm_state ),
	.ltssm_training				( ltssm_training ),
	.ltssm_train_hot_reset		(ltssm_train_hot_reset),
	.ltssm_train_rxeq			( ltssm_train_rxeq ),
	.ltssm_train_rxeq_pass		( ltssm_train_rxeq_pass ),
	.ltssm_train_active			( ltssm_train_active ),
	.ltssm_train_ts1			( ltssm_train_ts1 ),
	.ltssm_train_ts2			( ltssm_train_ts2 ),
	.ltssm_train_config			( ltssm_train_config ),
	.ltssm_train_idle			( ltssm_train_idle ),
	.ltssm_train_idle_pass		( ltssm_train_idle_pass ),
	.ltssm_compliance			( ltssm_compliance ),
	.ltssm_warm_reset			( ltssm_warm_reset ),

	.lfps_recv_active		( lfps_recv_active ),
	.lfps_recv_poll_u1		( lfps_recv_poll_u1 ),
	.lfps_recv_ping			( lfps_recv_ping ),
	.lfps_recv_reset		( lfps_recv_reset ),
	.lfps_recv_u2lb			( lfps_recv_u2lb ),
	.lfps_recv_u3			( lfps_recv_u3 ),
	.dbg_state              ( dbg_state ),
	.dbg_train              ( dbg_train ),
	.link_out_skp_inhibit	(0),
	.link_out_skp_defer     (0),
	.ltssm_power_err        ()
	
);

////////////////////////////////////////////////////////////
//
// USB 3.0 LTSSM, LFPS
//
////////////////////////////////////////////////////////////
usb3_g1_ltssm
iu3lt (

	.slow_clk				( phy_pipe_quarter_clk ),
	.local_clk				( phy_pipe_half_clk ),
	.reset_n				( ltssm_reset_n ),

	// inputs
	.vbus_present			( phy_pwrpresent ),
	.port_rx_valid			( phy_pipe_rx_valid ),	// these signals are in the 250mhz source
	.port_rx_elecidle		( phy_rx_elecidle ),	// domain, but no problem for lfps in 62.5mhz
	.partner_looking		( partner_looking ),
	.partner_detected		( partner_detected ),
	.port_power_state		( phy_power_down ),		// reflect actual value driven by PIPE pd_fsm
	.port_power_ack			( port_power_ack ),
	.port_power_err			( 0 ),

	.train_rxeq_pass		( ltssm_train_rxeq_pass ),
	.train_idle_pass		( ltssm_train_idle_pass ),
	.train_ts1				( ltssm_train_ts1 ),
	.train_ts2				( ltssm_train_ts2 ),
	.go_disabled			( ltssm_go_disabled ),
	.go_recovery			( ltssm_go_recovery ),
	.go_u					( ltssm_go_u ),
	.hot_reset				( ltssm_hot_reset ),
	.loopback				( ltssm_loopback ),
	.local_loopback			( ltssm_local_loopback ),

	// outputs
	.ltssm_state			( ltssm_state ),
	.port_rx_term			( port_rx_term ),
	.port_tx_detrx_lpbk		( port_tx_detrx_lpbk ),
	.port_tx_elecidle		( port_tx_elecidle ),
	.port_power_down		( port_power_down ),
	.port_power_go			( port_power_go ),
	.partner_detect			( partner_detect ),

	.training				( ltssm_training ),
	.train_hot_reset		(ltssm_train_hot_reset),
	.train_rxeq				( ltssm_train_rxeq ),
	.train_active			( ltssm_train_active ),
	.train_config			( ltssm_train_config ),
	.train_idle				( ltssm_train_idle ),
	.train_compliance		( ltssm_compliance ),

	.lfps_recv_active		( lfps_recv_active ),
	.lfps_recv_poll_u1		( lfps_recv_poll_u1 ),
	.lfps_recv_ping			( lfps_recv_ping ),
	.lfps_recv_reset		( lfps_recv_reset ),
	.lfps_recv_u2lb			( lfps_recv_u2lb ),
	.lfps_recv_u3			( lfps_recv_u3 ),

	.warm_reset				( ltssm_warm_reset ),
	.dbg_state              (  ),
	.dbg_lfps               ( dbg_lfps ),
	
	.lfps_send_ack			(),	
	.lfps_send_poll         (0),
	.lfps_send_ping         (0),
	.lfps_send_u1           (0),
	.lfps_send_u2lb         (0),
	.lfps_send_u3           (0)
	
);


always @ ( posedge phy_pipe_half_clk or negedge reset_2 ) begin
	if ( !reset_2 ) begin
		attached <= 0 ;
	end
	else if ( ltssm_state == 9 || ltssm_state == 8  || !phy_pwrpresent) begin
	// else if ( ltssm_state == 9 || ltssm_state == 8) begin
		attached <= 0 ;
	end	
	else begin
		attached <= 1 ;
	end
end

reg port_rst_n ;

always @ ( posedge phy_pipe_half_clk or negedge reset_2 ) begin
	if ( !reset_2 ) begin
		port_rst_n <= 0 ;
	end
   else begin
      port_rst_n <= attached ;
   end
end

wire itp_received_link ;

////////////////////////////////////////////////////////////
//
// USB 3.0 Link layer interface
//
////////////////////////////////////////////////////////////
usb3_g1_link
iu3l (

 	.local_clk				( phy_pipe_half_clk ),
 	.reset_n				(  attached ),

 	.ltssm_state			( ltssm_state ),
 	.ltssm_hot_reset		( ltssm_hot_reset ),
 	.ltssm_go_disabled		( ltssm_go_disabled ),
 	.ltssm_go_recovery		( ltssm_go_recovery ),
 	.ltssm_go_u				( ltssm_go_u),
 	.in_data				( link_in_data ),
 	.in_datak				( link_in_datak ),
 	.in_active				( link_in_active ),

 	.outp_data				( link_out_data ),
 	.outp_datak				( link_out_datak ),
 	.outp_active			( link_out_active ),
 	.out_stall				( link_out_stall ),

	.set_device_low_power_state	(AUTO_LGO_U3_EN ? set_device_low_power_state : 1'b0),
	.set_device_low_power_state_ack	( set_device_low_power_state_ack ) ,
	
	.itp_received ( itp_received_link ),


 	.prot_rx_tp				( prot_rx_tp ),
 	.prot_rx_tp_hosterr		( prot_rx_tp_hosterr ),
 	.prot_rx_tp_retry		( prot_rx_tp_retry ),
 	.prot_rx_tp_d		 ( prot_rx_tp_d ),
 	.prot_rx_tp_pktpend		( prot_rx_tp_pktpend ),
 	.prot_rx_tp_subtype		( prot_rx_tp_subtype ),
 	.prot_rx_tp_endp		( prot_rx_tp_endp ),
 	.prot_rx_tp_nump		( prot_rx_tp_nump ),
 	.prot_rx_tp_seq			( prot_rx_tp_seq ),
 	.prot_rx_tp_stream		( prot_rx_tp_stream ),

 	.prot_rx_dph			( prot_rx_dph ),
 	.prot_rx_dph_eob		( prot_rx_dph_eob ),
 	.prot_rx_dph_setup		( prot_rx_dph_setup ),
 	.prot_rx_dph_pktpend	( prot_rx_dph_pktpend ),
 	.prot_rx_dph_endp		( prot_rx_dph_endp ),
 	.prot_rx_dph_seq		( prot_rx_dph_seq ),
 	.prot_rx_dph_len		( prot_rx_dph_len ),
 	.prot_rx_dpp_start		( prot_rx_dpp_start ),
 	.prot_rx_dpp_done		( prot_rx_dpp_done ),
 	.prot_rx_dpp_crcgood	( prot_rx_dpp_crcgood ),
	.prot_in_dpp_wasready	( prot_in_dpp_wasready ),

 	.prot_tx_tp_a			( prot_tx_tp_a ),
 	.prot_tx_tp_a_retry		( prot_tx_tp_a_retry ),
 	.prot_tx_tp_a_dir		( prot_tx_tp_a_dir ),
 	.prot_tx_tp_a_subtype	( prot_tx_tp_a_subtype ),
 	.prot_tx_tp_a_endp		( prot_tx_tp_a_endp ),
 	.prot_tx_tp_a_nump		( prot_tx_tp_a_nump ),
 	.prot_tx_tp_a_seq		( prot_tx_tp_a_seq ),
 	.prot_tx_tp_a_stream	( prot_tx_tp_a_stream ),
 	.prot_tx_tp_a_ack		( prot_tx_tp_a_ack ),

 	.prot_tx_tp_b			( prot_tx_tp_b ),
 	.prot_tx_tp_b_retry		( prot_tx_tp_b_retry ),
 	.prot_tx_tp_b_dir		( prot_tx_tp_b_dir ),
 	.prot_tx_tp_b_subtype	( prot_tx_tp_b_subtype ),
 	.prot_tx_tp_b_endp		( prot_tx_tp_b_endp ),
 	.prot_tx_tp_b_nump		( prot_tx_tp_b_nump ),
 	.prot_tx_tp_b_seq		( prot_tx_tp_b_seq ),
 	.prot_tx_tp_b_stream	( prot_tx_tp_b_stream ),
 	.prot_tx_tp_b_ack		( prot_tx_tp_b_ack ),

 	.prot_tx_tp_c			( prot_tx_tp_c ),
 	.prot_tx_tp_c_retry		( prot_tx_tp_c_retry ),
 	.prot_tx_tp_c_dir		( prot_tx_tp_c_dir ),
 	.prot_tx_tp_c_subtype	( prot_tx_tp_c_subtype ),
 	.prot_tx_tp_c_endp		( prot_tx_tp_c_endp ),
 	.prot_tx_tp_c_nump		( prot_tx_tp_c_nump ),
 	.prot_tx_tp_c_seq		( prot_tx_tp_c_seq ),
 	.prot_tx_tp_c_stream	( prot_tx_tp_c_stream ),
 	.prot_tx_tp_c_ack		( prot_tx_tp_c_ack ),

 	.prot_tx_tp_d			( prot_tx_tp_d ),
 	.prot_tx_tp_d_retry	( prot_tx_tp_d_retry ),
 	.prot_tx_tp_d_dir		( prot_tx_tp_d_dir ),
 	.prot_tx_tp_d_subtype( prot_tx_tp_d_subtype ),
 	.prot_tx_tp_d_endp	( prot_tx_tp_d_endp ),
 	.prot_tx_tp_d_nump	( prot_tx_tp_d_nump ),
 	.prot_tx_tp_d_seq		( prot_tx_tp_d_seq ),
 	.prot_tx_tp_d_stream	( prot_tx_tp_d_stream ),
 	.prot_tx_tp_d_ack		( prot_tx_tp_d_ack ),
   
 	.prot_tx_dph			( prot_tx_dph ),
 	.prot_tx_dph_eob		( prot_tx_dph_eob ),
 	.prot_tx_dph_dir		( prot_tx_dph_dir ),
 	.prot_tx_dph_endp		( prot_tx_dph_endp ),
 	.prot_tx_dph_seq		( prot_tx_dph_seq ),
 	.prot_tx_dph_len		( prot_tx_dph_len ),
 	.prot_tx_dpp_ack		( prot_tx_dpp_ack ),
 	.prot_tx_dpp_done		( prot_tx_dpp_done ),
	.prot_tx_dph_iso_0		( prot_tx_dph_iso_0),
	

 	.buf_in_addr			( prot_buf_in_addr ),
 	.buf_in_data			( prot_buf_in_data ),
 	.buf_in_wren			( prot_buf_in_wren ),
 	.buf_in_ready			( prot_buf_in_ready ),
 	.buf_in_commit			( prot_buf_in_commit ),
 	.buf_in_commit_len		( prot_buf_in_commit_len ),

 	//.buf_out_q				( prot_buf_out_q ),
 	.buf_out_q				( prot_buf_out_q_d ),
 	.buf_out_arm			( prot_buf_out_arm ),
	.buf_out_rden			( prot_buf_out_rden),
	.dbg_u0_epoch			( dbg_u0_epoch_o ),
	.dbg_link_live			( dbg_live_obs_o[27:0] ),
	 .dbg_first_cause(dbg_first_cause),
	.dbg_link_evt			( dbg_evt_o[66:62] ),
	.dbg_lk_evt				( dbg_evt_o[98:67] ),
	.dbg_hp_tx_words		( dbg_hp_tx_o ),
	.dbg_hp_tx_vld			( dbg_hp_tx_vld_o ),


 	// current device address, driven by endpoint 0
 	.dev_address			( dev_address )
	
 );

always @ ( posedge phy_pipe_half_clk or negedge attached ) begin
   if ( !attached ) begin
      prot_buf_out_q_d <= 0 ;
   end
   else begin
      prot_buf_out_q_d <= prot_buf_out_q ;
   end
end

always @ ( posedge phy_pipe_half_clk or negedge attached ) begin
   if ( !attached ) begin
      itp_received <= 0 ;
   end
   else begin
      itp_received <= itp_received_link ;
   end
end
////////////////////////////////////////////////////////////
//
// USB 3.0 Protocol layer interface
//
////////////////////////////////////////////////////////////
usb3_protocol #(
    .IN_EP_TYPE_P      (IN_EP_TYPE_P),
    .OUT_EP_TYPE_P     (OUT_EP_TYPE_P),
    .IN_EP_BURST_P     (IN_EP_BURST_P),
    .OUT_EP_BURST_P    (OUT_EP_BURST_P),
    .IN_EP_MAX_SIZE_P  (IN_EP_MAX_SIZE_P),
    .OUT_EP_MAX_SIZE_P (OUT_EP_MAX_SIZE_P),
    .IN_EP_PP_NUM_P    (IN_EP_PP_NUM_P),
    .OUT_EP_PP_NUM_P   (OUT_EP_PP_NUM_P)
) iu3r (

 	.local_clk				( phy_pipe_half_clk ),
 	.slow_clk				( phy_pipe_quarter_clk ),
 	.ext_clk				   ( ext_clk ),

 	.reset_n				   (  port_rst_n ),
 	.ltssm_state			( ltssm_state ),

 	// muxed endpoint signals
	.err_miss_rx			   (),
	.err_miss_tx            (),
	.err_tp_subtype         (),
	.err_missed_dpp_start   (),
	.err_missed_dpp_done	   (),




 	.rx_tp					( prot_rx_tp ),
 	.rx_tp_hosterr			( prot_rx_tp_hosterr ),
 	.rx_tp_retry			( prot_rx_tp_retry ),
 	.rx_tp_d			      ( prot_rx_tp_d ),
 	.rx_tp_pktpend			( prot_rx_tp_pktpend ),
 	.rx_tp_subtype			( prot_rx_tp_subtype ),
 	.rx_tp_endp				( prot_rx_tp_endp ),
 	.rx_tp_nump				( prot_rx_tp_nump ),
 	.rx_tp_seq				( prot_rx_tp_seq ),
 	.rx_tp_stream			( prot_rx_tp_stream ),

 	.rx_dph					( prot_rx_dph ),
 	.rx_dph_eob				( prot_rx_dph_eob ),
 	.rx_dph_setup			( prot_rx_dph_setup ),
 	.rx_dph_pktpend			( prot_rx_dph_pktpend ),
 	.rx_dph_endp			( prot_rx_dph_endp ),
 	.rx_dph_seq				( prot_rx_dph_seq ),
 	.rx_dph_len				( prot_rx_dph_len ),
 	.rx_dpp_start			( prot_rx_dpp_start ),
 	.rx_dpp_done			( prot_rx_dpp_done ),
 	.rx_dpp_crcgood			( prot_rx_dpp_crcgood ),
	.rx_in_dpp_wasready     ( prot_in_dpp_wasready),

 	.tx_tp_a				( prot_tx_tp_a ),
 	.tx_tp_a_retry			( prot_tx_tp_a_retry ),
 	.tx_tp_a_dir			( prot_tx_tp_a_dir ),
 	.tx_tp_a_subtype		( prot_tx_tp_a_subtype ),
 	.tx_tp_a_endp			( prot_tx_tp_a_endp ),
 	.tx_tp_a_nump			( prot_tx_tp_a_nump ),
 	.tx_tp_a_seq			( prot_tx_tp_a_seq ),
 	.tx_tp_a_stream			( prot_tx_tp_a_stream ),
 	.tx_tp_a_ack			( prot_tx_tp_a_ack ),

 	.tx_tp_b				( prot_tx_tp_b ),
 	.tx_tp_b_retry			( prot_tx_tp_b_retry ),
 	.tx_tp_b_dir			( prot_tx_tp_b_dir ),
 	.tx_tp_b_subtype		( prot_tx_tp_b_subtype ),
 	.tx_tp_b_endp			( prot_tx_tp_b_endp ),
 	.tx_tp_b_nump			( prot_tx_tp_b_nump ),
 	.tx_tp_b_seq			( prot_tx_tp_b_seq ),
 	.tx_tp_b_stream			( prot_tx_tp_b_stream ),
 	.tx_tp_b_ack			( prot_tx_tp_b_ack ),

 	.tx_tp_c				( prot_tx_tp_c ),
 	.tx_tp_c_retry			( prot_tx_tp_c_retry ),
 	.tx_tp_c_dir			( prot_tx_tp_c_dir ),
 	.tx_tp_c_subtype		( prot_tx_tp_c_subtype ),
 	.tx_tp_c_endp			( prot_tx_tp_c_endp ),
 	.tx_tp_c_nump			( prot_tx_tp_c_nump ),
 	.tx_tp_c_seq			( prot_tx_tp_c_seq ),
 	.tx_tp_c_stream			( prot_tx_tp_c_stream ),
 	.tx_tp_c_ack			( prot_tx_tp_c_ack ),
   
   .tx_tp_d				   ( prot_tx_tp_d ),
 	.tx_tp_d_retry			( prot_tx_tp_d_retry ),
 	.tx_tp_d_dir			( prot_tx_tp_d_dir ),
 	.tx_tp_d_subtype		( prot_tx_tp_d_subtype ),
 	.tx_tp_d_endp			( prot_tx_tp_d_endp ),
 	.tx_tp_d_nump			( prot_tx_tp_d_nump ),
 	.tx_tp_d_seq			( prot_tx_tp_d_seq ),
 	.tx_tp_d_stream		( prot_tx_tp_d_stream ),
 	.tx_tp_d_ack			( prot_tx_tp_d_ack ),

 	.tx_dph					( prot_tx_dph ),
 	.tx_dph_eob				( prot_tx_dph_eob ),
 	.tx_dph_dir				( prot_tx_dph_dir ),
 	.tx_dph_endp			( prot_tx_dph_endp ),
 	.tx_dph_seq				( prot_tx_dph_seq ),
 	.tx_dph_len				( prot_tx_dph_len ),
 	.tx_dpp_ack				( prot_tx_dpp_ack ),
 	.tx_dpp_done			( prot_tx_dpp_done ),
	.tx_dph_iso_0			( prot_tx_dph_iso_0),
	

 	.buf_in_addr			( prot_buf_in_addr ),
 	.buf_in_data			( prot_buf_in_data ),
 	.buf_in_wren			( prot_buf_in_wren ),
 	.buf_in_ready			( prot_buf_in_ready ),
 	.buf_in_commit			( prot_buf_in_commit ),
 	.buf_in_commit_len		( prot_buf_in_commit_len ),


 	.buf_out_q				( prot_buf_out_q ),
 	.buf_out_arm			( prot_buf_out_arm ),
   .buf_out_rden 			( prot_buf_out_rden ),
 	
	.dev_address 		(dev_address),
	.set_device_low_power_state	( set_device_low_power_state ) ,
	.set_device_low_power_state_ack	( set_device_low_power_state_ack ) ,
	
 	
	// external interface
	.warm_or_hot_reset	(warm_or_hot_reset)
	
	,.host_requests_data_from_endpt (host_requests_data_from_endpt )
	,.host_requests_endpt_num	    (host_requests_endpt_num	   )

	// requests 
	,.request_active 			(request_active	)
	,.bmRequestType				(bmRequestType	)
	,.bRequest					(bRequest		)
	,.wValue					(wValue			)
	,.wIndex					(wIndex			)
	,.wLength					(wLength		)
	,.request_commit			(request_commit		) 
	,.wait_user_commit_request	(wait_user_commit_request) 
	,.in_ep_halt 				(in_ep_halt ) 
	,.out_ep_halt				(out_ep_halt) 

	//  IN 	
   ,.transfer_in_mem_wr            (transfer_in_mem_wr          ) //input            [0:15]
   ,.transfer_in_mem_wr_mask       (transfer_in_mem_wr_mask     ) //input   [3:0]    [0:15]
   ,.transfer_in_mem_wr_addr       (transfer_in_mem_wr_addr     ) //input   [13:0]   [0:15]
   ,.transfer_in_mem_wr_data       (transfer_in_mem_wr_data     ) //input   [31:0]   [0:15]	 	
   ,.transfer_in_mem_commit        (transfer_in_mem_commit      ) //input            [0:15]	
   ,.transfer_in_mem_commit_len    (transfer_in_mem_commit_len  ) //input   [15:0]   [0:15]
   ,.transfer_in_mem_ready         (transfer_in_mem_ready       ) //output           [0:15]
   ,.transfer_in_done              (transfer_in_done            ) //output           [0:15]
   ,.transfer_in_mem_empty         (transfer_in_mem_empty       )
	
	//  OUT
   ,.transfer_out_mem_has_data     (transfer_out_mem_has_data ) //output            [0:15]
   ,.transfer_out_mem_len          (transfer_out_mem_len      ) //output  [15:0]    [0:15]
   ,.transfer_out_mem_rd_addr      (transfer_out_mem_rd_addr  ) //input   [13:0]    [0:15]
   ,.transfer_out_mem_rd_data      (transfer_out_mem_rd_data  ) //output  [31:0]    [0:15]
   ,.transfer_out_mem_clr          (transfer_out_mem_clr      ) //input             [0:15]

   ,.user_ep0_stall                (ep0_stall_req             )
   ,.dbg_prot_live                 (dbg_live_obs_o[55:28]     )
   ,.dbg_dpp_pulse                 (dbg_dpp_pulse             )
   ,.dbg_eob_pulse                 (dbg_eob_pulse             )
   ,.dbg_prot_evt                  (dbg_evt_o[61:0]           )



 );

assign ltssm_state_o = ltssm_state;
assign dbg_lfps_o = dbg_lfps;
assign dbg_train_o = dbg_train;
assign dbg_state_o  = dbg_state;
assign dbg_first_cause_o = dbg_first_cause;

endmodule
