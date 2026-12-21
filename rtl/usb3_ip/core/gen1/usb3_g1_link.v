module usb3_g1_link(
input	wire			local_clk,
input	wire			reset_n,

input	wire	[4:0]	ltssm_state,
input	wire			ltssm_hot_reset,
output	reg				ltssm_go_disabled,
output	reg		[2:0]	ltssm_go_u,
output	reg				ltssm_go_recovery,

output reg 			itp_received, 

// pipe interface
input	wire	[31:0]	in_data,
input	wire	[3:0]	in_datak,
input	wire			in_active,

output	reg		[31:0]	outp_data,
output	reg		[3:0]	outp_datak,
output	reg				outp_active,
input	wire			out_stall,

// protocol interface
input 	wire    [6:0]   dev_address,
input 	wire 			set_device_low_power_state ,
output	reg				set_device_low_power_state_ack,

output	reg				prot_rx_tp,
output	reg				prot_rx_tp_hosterr,
output	reg				prot_rx_tp_retry,
output	reg				prot_rx_tp_d,
output	reg				prot_rx_tp_pktpend,
output	reg		[3:0]	prot_rx_tp_subtype,
output	reg		[3:0]	prot_rx_tp_endp,
output	reg		[4:0]	prot_rx_tp_nump,
output	reg		[4:0]	prot_rx_tp_seq,
output	reg		[15:0]	prot_rx_tp_stream,

output	reg				prot_rx_dph,
output	reg				prot_rx_dph_eob,
output	reg				prot_rx_dph_setup,
output	reg				prot_rx_dph_pktpend,
output	reg		[3:0]	prot_rx_dph_endp,
output	reg		[4:0]	prot_rx_dph_seq,
output	reg		[15:0]	prot_rx_dph_len,
output	reg				prot_rx_dpp_start,
output	reg				prot_rx_dpp_done,
output	reg				prot_rx_dpp_crcgood,
output  reg				prot_in_dpp_wasready,

input	wire			prot_tx_tp_a,
input	wire			prot_tx_tp_a_retry,
input	wire			prot_tx_tp_a_dir,
input	wire	[3:0]	prot_tx_tp_a_subtype,
input	wire	[3:0]	prot_tx_tp_a_endp,
input	wire	[4:0]	prot_tx_tp_a_nump,
input	wire	[4:0]	prot_tx_tp_a_seq,
input	wire	[15:0]	prot_tx_tp_a_stream,
output	reg				prot_tx_tp_a_ack,

input	wire			prot_tx_tp_b,
input	wire			prot_tx_tp_b_retry,
input	wire			prot_tx_tp_b_dir,
input	wire	[3:0]	prot_tx_tp_b_subtype,
input	wire	[3:0]	prot_tx_tp_b_endp,
input	wire	[4:0]	prot_tx_tp_b_nump,
input	wire	[4:0]	prot_tx_tp_b_seq,
input	wire	[15:0]	prot_tx_tp_b_stream,
output	reg				prot_tx_tp_b_ack,

input	wire			prot_tx_tp_c,
input	wire			prot_tx_tp_c_retry,
input	wire			prot_tx_tp_c_dir,
input	wire	[3:0]	prot_tx_tp_c_subtype,
input	wire	[3:0]	prot_tx_tp_c_endp,
input	wire	[4:0]	prot_tx_tp_c_nump,
input	wire	[4:0]	prot_tx_tp_c_seq,
input	wire	[15:0]	prot_tx_tp_c_stream,
output	reg				prot_tx_tp_c_ack,


input	wire			prot_tx_tp_d,
input	wire			prot_tx_tp_d_retry,
input	wire			prot_tx_tp_d_dir,
input	wire	[3:0]	prot_tx_tp_d_subtype,
input	wire	[3:0]	prot_tx_tp_d_endp,
input	wire	[4:0]	prot_tx_tp_d_nump,
input	wire	[4:0]	prot_tx_tp_d_seq,
input	wire	[15:0]prot_tx_tp_d_stream,
output	reg		prot_tx_tp_d_ack,



input	wire			prot_tx_dph,
input	wire			prot_tx_dph_eob,
input	wire			prot_tx_dph_dir,
input	wire	[3:0]	prot_tx_dph_endp,
input	wire	[4:0]	prot_tx_dph_seq,
input	wire	[15:0]	prot_tx_dph_len,
output	reg				prot_tx_dpp_ack,
output	reg				prot_tx_dpp_done,
input   wire			prot_tx_dph_iso_0,


output	reg		[9:0]	buf_in_addr,
output	reg		[31:0]	buf_in_data,
output	reg				buf_in_wren,
input	wire			buf_in_ready,
output	reg				buf_in_commit,
output	reg		[10:0]	buf_in_commit_len,


input	   wire	[31:0]	buf_out_q,
output	reg			   buf_out_arm,
output   wire				buf_out_rden,

// Read-only U0 epoch observation (no control path). Captures the first U0
// epoch after reset: received link commands / header packets / LBAD
// detections, the first go-Recovery cause and the LTSSM state that ended the
// epoch. Layout in test/usb3_rx256_schema.json "u0_epoch_obs".
output   wire	[55:0]	dbg_u0_epoch,
// Live link/protocol-side observation (no freeze): link queue and send FSMs,
// header credit and sequence state, retry/busy flags. Layout in
// test/usb3_rx256_schema.json "link_live_obs_layout" (bits 0..27).
output   wire	[27:0]	dbg_link_live,
// Live link event levels for the IN event recorder (no control path):
// {go_recovery, resend_hp, LRTY received, LBAD received, received header bad}.
output   wire	[4:0]	dbg_link_evt,
// Link-level event strobe for the USER2 event recorder (observation only):
// one cycle per received/sent link command or header, U0 entry/exit and
// Recovery request. Layout in tools_local/decode_user2_ring.py.
output   wire	[31:0]	dbg_lk_evt,
	// First link error that triggered a Recovery, latched until reset.
	// {err_hp_seq, err_lgood_order, err_lcrd_mismatch, err_lbad_recv}; 0 = none.
	output   wire	[3:0]	dbg_first_cause,
// First transmitted header packet of the first U0 epoch, four words as they
// enter the PIPE layer (registered, pre-scramble), plus a valid marker. Used to
// compare the wire bytes against what the partner acknowledges.
output   reg	[127:0]	dbg_hp_tx_words,
output   reg			dbg_hp_tx_vld

);

`include "usb3_const.vh"	
`include "usb3_g1_framing.vh"

reg [4:0] ltssm_state_d ;
reg [4:0] ltssm_state_d1 ;
reg  local_rx_cred_count_dec ;
reg [4:0] ltssm_current_state ;
reg [4:0] ltssm_last_state ;
reg	ltssm_state_change ;
reg	[7:0]	qc ;
reg	tx_lgood_act ;
reg	queue_send_u0_adv ;
reg	do_not_send_credit ;
reg	queue_send_u0_portcap ;
reg	tx_lcrd_act ;
reg [10:0] tx_lcrd ;
reg tx_lcrd_on_parsed_header ;
reg [1:0] rx_cred_idx_latch ;
reg [10:0] tx_lgood ;
reg [2:0] rx_hdr_seq_num ;
wire [2:0] rx_hdr_seq_num_dec = rx_hdr_seq_num - 1 ;
reg tx_lgood_on_rx_valid_header ;
reg send_port_cfg_resp ;
reg send_port_cfg_resp_ack ;
reg[31:0] tx_hp_word_0 ;
reg[31:0] tx_hp_word_1 ;
reg[31:0] tx_hp_word_2 ;
reg tx_hp_act ;
reg tx_hp_act_d ;
reg tx_hp_dph ;
reg [15:0] out_dpp_length ;
reg [31:0] out_data_1 ;
reg [31:0] out_data_1_d ;
reg [3:0] out_datak_1 ;
reg [3:0] out_datak_1_d ;
reg  out_active_1 ;
reg  out_active_1_d ;
reg [31:0] out_data_2 ;
reg [31:0] out_data_2_d ;
reg [3:0] out_datak_2 ;
reg [3:0] out_datak_2_d ;
reg  out_active_2 ;
reg  out_active_2_d ;
reg [31:0] out_data_3 ;
reg [31:0] out_data_3_d ;
reg [3:0] out_datak_3 ;
reg [3:0] out_datak_3_d ;
reg  out_active_3 ;
reg  out_active_3_d ;
reg	tx_link_busy ;
reg	tx_link_busy_d ;
reg	tx_link_busy_d2 ;
reg	tx_lcmd_req ;
reg	tx_lcmd_req_ack ;
reg	[10:0] tx_lcmd_latch ;
reg [10:0] crc_lcmd_in ;
wire [4:0] crc_lcmd_out ;
reg [2:0] remote_rx_cred_count ;
reg tx_hp_req ;
reg tx_hp_req_ack ;
reg tx_res_req_ack ;
reg [1:0] out_header_pkt_sel ;
reg [1:0] out_header_pkt_sel_latch ;
reg [95:0] out_header_pkt_a ;
reg [95:0] out_header_pkt_b ;
reg [95:0] out_header_pkt_c ;
reg [95:0] out_header_pkt_d ;
reg [95:0] in_header_pkt_latch ;
reg remote_rx_cred_count_dec ;
reg res_cred_dec ;
reg crc_hptx_rst ;
reg [31:0] crc_hptx_in ;
reg [10:0] crc_cw4_in ;
reg [10:0] out_header_cw ;
reg  tx_hp_retry ;
reg  [2:0] tx_hdr_seq_num ;
reg crc_dpptx_rst ;
reg [15:0] out_dpp_length_remain ;
wire [31:0] crc_dpptx32_out ;
wire [31:0] crc_dpptx24_out ;
wire [31:0] crc_dpptx16_out ;
wire [31:0] crc_dpptx8_out ;
wire	[31:0]	crc_dpptx_out = (out_dpp_length[1:0] == 0) ? (swap32(crc_dpptx32_out)) :
								(out_dpp_length[1:0] == 3) ? (swap32(crc_dpptx24_out)) :
								(out_dpp_length[1:0] == 2) ? (swap32(crc_dpptx16_out)) :
								(out_dpp_length[1:0] == 1) ? (swap32(crc_dpptx8_out)) : (swap32(crc_dpptx32_out));
reg [2:0] tx_sel ;								
reg [2:0] tx_sel_d ;								
reg [2:0] tx_sel_d_2 ;								
reg in_link_command_act ;
reg in_header_act ;
reg link_cmd_det ;
reg [31:0] in_link_command ;
reg u0_recovery_timeout_reset_on_rx_lcmd ;
reg u0_recovery_timeout_reset_on_rx_hp ;
reg hp_det ;
reg crc_hprx_rst ;
reg crc_hprx_en ;
reg [1:0] rx_cred_idx ;
reg [31:0] in_header_pkt_a0 ;
reg [31:0] in_header_pkt_a1 ;
reg [31:0] in_header_pkt_a2 ;
reg [31:0] in_header_pkt_b0 ;
reg [31:0] in_header_pkt_b1 ;
reg [31:0] in_header_pkt_b2 ;
reg [31:0] in_header_pkt_c0 ;
reg [31:0] in_header_pkt_c1 ;
reg [31:0] in_header_pkt_c2 ;
reg [31:0] in_header_pkt_d0 ;
reg [31:0] in_header_pkt_d1 ;
reg [31:0] in_header_pkt_d2 ;
reg [31:0] crc_hprx_in ;
reg hp1_det ;
reg hp2_det ;
reg hp3_det ;
reg [15:0] in_header_crc ;
reg [15:0] in_header_cw ;
wire [15:0] crc_hprx_out ;
wire dpp_act ;
reg in_dpp_wasready ;
reg buf_in_addr_rst ;
reg [15:0] in_dpp_length ;
reg [15:0] in_dpp_length_expect ;
reg dpp_act_mask ;
reg [31:0] crc_dpprx_in ;
wire [31:0] crc_dpprx32_out ;
reg dpp_crc_good ;
wire [31:0] crc_dpprx8_out ;
wire [31:0] crc_dpprx16_out ;
wire [31:0] crc_dpprx24_out ;
reg recv_u0_adv ;
reg u0_adv_got_lgood ;
reg [1:0] u0_adv_lcrd_idx ;
reg [2:0]local_rx_cred_count ;
wire [4:0] crc_cw1_out ;
wire [4:0] crc_cw2_out ;
reg [10:0] in_link_command_latch ;
reg in_link_command_latch_act ;
reg [2:0] ack_tx_hdr_seq_num ;
reg pending_hp_timer_reset_on_rx_lgood ;
reg [1:0] tx_cred_idx ;
reg remote_rx_cred_count_inc ;
reg [1:0] lgo_latch ;
reg local_rx_cred_count_inc ;
reg hp_crc_good ;
reg in_header_pkt_latch_act ;
reg [1:0] recv_port_cmdcfg ;
reg [26:0] itp_value ;
reg pending_hp_timer_rst ;
reg credit_hp_timer_act ;
reg credit_hp_timer_rst ;
reg u0_recovery_timeout_act ;
reg u0_recovery_timeout_rst ;
reg port_config_timeout_act ;
reg port_config_timeout_rst ;
reg u0l_timeout_act ;
reg u0l_timeout_rst ;
// Each timer is only as wide as its limit needs (the vendor code used 25 bits
// for all of them). The limits come from usb3_const.vh at the configured PIPE
// clock, so the widths follow USB3_PIPE_CLK_KHZ.
localparam integer W_PENDING_HP  = $clog2(T_PENDING_HP  + 1) ;
localparam integer W_PM_ENTRY    = $clog2(T_PM_ENTRY    + 1) ;
localparam integer W_U0L         = $clog2(T_U0L_TIMEOUT + 1) ;
localparam integer W_U0_RECOVERY = $clog2(T_U0_RECOVERY + 1) ;
localparam integer W_CREDIT_HP   = $clog2(T_CREDIT_HP   + 1) ;
localparam integer W_PORT_CONFIG = $clog2(T_PORT_CONFIG + 1) ;
reg	[W_PENDING_HP-1:0]	pending_hp_timer;
reg	[W_PM_ENTRY-1:0]	pm_entry_timer;
reg			pm_entry_timer_expires ;
reg			pm_entry_timer_act ;
reg			pm_entry_timer_rst ;
reg	[W_U0L-1:0]	u0l_timeout;
reg	[W_U0_RECOVERY-1:0]	u0_recovery_timeout;
reg	[24:0]	u2_timeout;
reg	[W_CREDIT_HP-1:0]	credit_hp_timer;
reg	[24:0]	T_PORT_U2_TIMEOUT;
reg	[W_PORT_CONFIG-1:0]	port_config_timeout;
reg	[31:0]	crc_dpptx_out_1;
reg pending_hp_timer_act ;
reg credit_hp_timer_reset_on_rx_lcrd ;
reg u2_timeout_act ;
reg u2_timeout_rst ;
reg ltssm_go_u2 ;
reg ltssm_go_u2_d ;
reg tx_lgood_pop ;
reg tx_lcrd_pop ;
reg tx_lup_pop ;
reg tx_lau_pop ;
reg tx_lgo_pop ;
reg tx_lpma_pop ;
reg tx_lbad_pop ;
reg tx_ltry_pop ;
reg tx_lpma_act ;
reg tx_lup_act ;
wire [4:0] crc_cw3_out ;
wire [31:0] crc_dpprx_q ;
wire [15:0] crc_hptx_out ;
wire [10:0]	tx_lgood_q ;
wire 		tx_lgood_empty ;
wire [10:0]	tx_lcrd_q ;
wire 		tx_lcrd_empty ;
wire 		tx_lau_empty ;
wire 		tx_lgo_empty ;
wire 		tx_lpma_empty ;
wire 		tx_lbad_empty ;
wire 		tx_ltry_empty ;
wire [10:0]	tx_lup_q ;
wire [10:0]	tx_lau_q ;
wire [10:0]	tx_lgo_q ;
wire [10:0]	tx_lpma_q ;
wire [10:0]	tx_lbad_q ;
wire [10:0]	tx_ltry_q ;
wire 		tx_lup_empty ;
wire [4:0]  crc_cw4_out ;
wire [31:0] crc_dpptx_q ;
reg [31:0] in_data_1 ;
reg [31:0] in_data_2 ;
reg [31:0] in_data_3 ;
reg [31:0] in_data_4 ;
reg [3:0] in_datak_1 ;
reg [3:0] in_datak_2 ;
reg [3:0] in_datak_3 ;
reg [3:0] in_datak_4 ;
reg  in_active_1 ;
reg  in_active_2 ;
reg  in_active_3 ;
reg  in_active_4 ;
reg crc_dpprx_en ;
reg crc_dpprx_rst ; 
reg dpp_act_d2 ; 
reg dpp_act_d3 ; 
reg rx_dpp_done ;
reg [31:0] swap32_in  ; 
reg in_link_command_good ;
reg in_link_command_crc_good ;
reg dpp_det ;
reg tx_lau_act; 
reg tx_lxu_act; 
wire tx_lgo_act; 
reg rx_lpma_act ;
reg force_LinkPM_accept ;
reg u2_inact_timeout_set ;
reg tx_hdr_seq_num_adv ;
reg rx_lau_act ;
reg out_data_3_val_0 ;
reg out_data_3_val_1 ;
reg out_data_3_val_2 ;
reg out_data_3_val_3 ;
reg out_data_3_val_4 ;
reg out_active_4 ;
reg [3:0] out_datak_4 ;
reg [31:0] buf_out_q_d ;
reg [31:0] swap32_crc_dpptx32_out_d ;
reg [31:0] crc_dpptx_out_d ;
reg [23:0] crc_dpptx_out_1_d ;
reg [31:0] out_data_4;
reg  out_data_3_val;
reg wait_for_in_active ;
reg wait_for_in_active_d ;
reg wait_for_in_active_d2 ;
wire			hp_empty 	;
reg				hp_rd       ;
wire	[31:0]	hp_word_0_q ;
wire	[31:0]	hp_word_1_q ;
wire	[31:0]	hp_word_2_q ;
reg hp_wr ;
reg [31:0] hp_word_0 ;
reg [31:0] hp_word_1 ;
reg [31:0] hp_word_2 ;
reg tx_dph_iso_0_latch ;
reg tx_lbad_act ;
reg wait_retry ;
reg rx_retry ;
reg tx_ltry_act ;
reg res_mem_rd_dat_val ;
reg [32+4-1:0] res_mem_rd_dat ;
reg [31:0] out_data_5 ;
reg [3:0]  out_datak_5 ;
reg out_active_5 ;
reg tx_res_req ;
reg buf_out_rden_unmask;
reg buf_out_rden_mask;




reg				err_lbad					;
reg	[1:0]		err_lbad_cnt				;
reg				err_lbad_recv               ;
reg				err_stuck_hpseq             ;
reg				err_lcmd_undefined          ;
reg				err_lcrd_mismatch           ;
reg				err_lgood_order             ;
reg				err_lgood_missed            ;
reg				err_pending_hp              ;
reg				err_credit_hp               ;
reg				err_hp_crc                  ;
reg				err_hp_seq                  ;
reg				err_hp_type                 ;
reg				err_dpp_len_mismatch        ;

reg [1:0] bad_hp_recv_cnt ;
reg bad_hp_recv_3_times ;
reg bad_hp_recv_2_times ;

wire res_mem_wr_en = ( ( tx_sel_d_2 == 1 || tx_sel_d_2 == 2 ) && outp_active ) ;
reg res_mem_rd_en  ;
wire [32+4-1:0] res_mem_wr_dat = {outp_data,outp_datak} ;
reg [10:0] res_mem_wr_addr; 
reg [10:0] res_mem_rd_addr; 
reg [10:0] res_mem_wr_cnt [0:3] ;
reg [1:0] res_mem_wr_pt ;
reg [1:0] res_mem_rd_pt ;
// Header-packet resend store: 4 slots x 512 words in one block RAM, address
// {slot, word}. Write slot = res_mem_wr_pt, read slot = res_mem_rd_pt.
(* ram_style = "block" *) reg [32 + 4 - 1 : 0 ] res_mem [0:4*512-1] ;
reg resend_hp_act ; 
	
localparam ST_LINK_QUEUE_W 			= 3 ;
localparam LINK_QUEUE_IDLE 			= 3'd0 ;
localparam LINK_QUEUE_PORTCAP 		= 3'd1 ;
localparam LINK_QUEUE_PORTRESP 		= 3'd2 ;
localparam LINK_QUEUE_DP 			= 3'd3 ;
localparam LINK_QUEUE_TP 			= 3'd4 ;
localparam LINK_QUEUE_WT_RECOVERY 	= 3'd5 ;
reg [ST_LINK_QUEUE_W-1:0] queue_state ;

localparam ST_SEND_LCMD_W 	= 4 ;
localparam SEND_LCMD_IDLE 	= 4'd0 ;
localparam SEND_CMDW_0 		= 4'd1 ;
localparam SEND_CMDW_1 		= 4'd2 ;
localparam SEND_LCMD_DONE 	= 4'd3 ;
localparam SEND_LGOOD_REQ 	= 4'd4 ;
localparam SEND_LCRD_REQ 	= 4'd5 ;
localparam SEND_LUP_REQ 	= 4'd6 ;
localparam SEND_LAU_REQ 	= 4'd7 ;
localparam SEND_LGO_REQ 	= 4'd8 ;
localparam SEND_LPMA_REQ 	= 4'd9 ;
localparam SEND_LBAD_REQ 	= 4'd10 ;
localparam SEND_LTRY_REQ 	= 4'd11 ;
reg [ST_SEND_LCMD_W-1:0] send_lcmd_state ;

localparam ST_SEND_HP_W = 3 ;
localparam SEND_HP_IDLE = 3'd0 ;
localparam SEND_HP_0 	= 3'd1 ;
localparam SEND_HP_1 	= 3'd2 ;
localparam SEND_HP_2 	= 3'd3 ;
localparam SEND_HP_3 	= 3'd4 ;
localparam SEND_HP_4 	= 3'd5 ;
localparam SEND_HP_DONE = 3'd6 ;
reg [ST_SEND_HP_W-1:0] send_hp_state ;


localparam ST_SEND_DPP_W 	= 4 ;
localparam SEND_DPP_IDLE 	= 4'd0 ;
localparam SEND_DPP_1 		= 4'd1 ;
localparam SEND_DPP_6 		= 4'd2 ;
localparam SEND_DPP_7 		= 4'd3 ;
localparam SEND_DPP_8 		= 4'd4 ;
localparam SEND_DPP_10 		= 4'd5 ;
localparam SEND_DPP_11 		= 4'd6 ;
localparam SEND_DPP_12 		= 4'd7 ;
localparam SEND_DPP_13 		= 4'd8 ;
localparam SEND_DPP_DONE 	= 4'd9 ;
reg [ST_SEND_DPP_W-1:0] send_dpp_state ;
reg [ST_SEND_DPP_W-1:0] send_dpp_state_d ;


localparam ST_RES_IDLE = 3'd0;
localparam ST_RES_REQ  = 3'd1;
localparam ST_RES_SEND = 3'd2;
localparam ST_RES_DONE = 3'd3;
localparam ST_RES_ACK = 3'd4;
localparam ST_RES_WT_RECOVERY = 3'd5;
reg [2:0] res_state ;

// monitor change of ltssm state 
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		ltssm_state_d <= 0 ;
		ltssm_state_change <= 0 ;
		ltssm_current_state <= 0 ;
		ltssm_last_state <= 0 ;
	end
	else begin
		ltssm_state_d <= ltssm_state ;
		
		if ( ltssm_state_d != ltssm_state ) begin
			ltssm_state_change <= 1 ;
			ltssm_current_state <= ltssm_state ;
			ltssm_last_state <= ltssm_state_d ;
		end
		else begin
			ltssm_state_change <= 0 ;
		end
	end
end

reg ltssm_enter_u0 ;
always @ ( * ) begin
	if ( ltssm_state_change && ltssm_current_state == LT_U0 ) begin
		ltssm_enter_u0 <= 1 ;
	end
	else begin
		ltssm_enter_u0 <= 0 ;
	end
end

reg ltssm_exit_u0 ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		ltssm_exit_u0 <= 0 ;
	end
	else if ( ltssm_state_change && ltssm_current_state != LT_U0 && ltssm_last_state == LT_U0 ) begin
		ltssm_exit_u0 <= 1 ;
	end
	else begin
		ltssm_exit_u0 <= 0 ;
	end
end

// managing tx link cmd  , tx hp 

// tx lcrd 
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		tx_lcrd_act <= 0 ;
		local_rx_cred_count_inc <= 0 ;
		queue_send_u0_adv <= 1 ;
		do_not_send_credit <= 0 ;
	end
	//else if ( ltssm_enter_u0 ) begin
	//	if ( ltssm_last_state == LT_RECOVERY_IDLE ) begin
	//		queue_send_u0_adv <= 0 ;
	//		qc <= 0 ;
	//	end
	//	else begin
	//		queue_send_u0_adv <= 0 ;
	//		qc <= 0 ;
	//	end
	//end	
	else if ( ltssm_current_state != LT_U0 ) begin
		queue_send_u0_adv <= 0 ;
		qc <= 0 ;		
		tx_lcrd_act <= 0 ;
		local_rx_cred_count_inc <= 0 ;
	end
	else if ( !queue_send_u0_adv && ltssm_current_state == LT_U0) begin
		qc <= qc + 1 ;
		local_rx_cred_count_inc <= 0 ;
			
		if ( qc == 11 ) begin
			tx_lcrd <= LCMD_LCRD_A ;
			tx_lcrd_act <= 1'b1 ;		
		end
		else if ( qc == 12 ) begin
			tx_lcrd <= LCMD_LCRD_B ;
			tx_lcrd_act <= 1'b1 ;		
		end	
		else if ( qc == 13 ) begin
			tx_lcrd <= LCMD_LCRD_C ;
			tx_lcrd_act <= 1'b1 ;			
		end			
		else if ( qc == 14 ) begin
			tx_lcrd <= LCMD_LCRD_D ;
			tx_lcrd_act <= 1'b1 ;			
		end
		else if ( qc == 15 ) begin
			tx_lcrd_act <= 0 ;
			qc <= qc ;
			if ( tx_lgood_empty && tx_lcrd_empty ) begin
				queue_send_u0_adv <= 1 ;
			end				
		end
		else begin
			tx_lcrd_act <= 0 ;
		end
	end
	else if ( tx_lcrd_on_parsed_header ) begin
		tx_lcrd <= {LCMD_LCRD_A[10:2],rx_cred_idx_latch[1:0]} ;
		tx_lcrd_act <= 1 ;
		local_rx_cred_count_inc <= 1 ;
	end
	else begin
		tx_lcrd_act <= 0 ; 
		local_rx_cred_count_inc <= 0 ; 
	end
end

// TX lgood
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		tx_lgood_act <= 0 ;
		tx_lgood <= 0 ;
	end
	else if ( !queue_send_u0_adv ) begin
		if ( qc == 1 ) begin
			tx_lgood <= {LCMD_LGOOD_0[10:3], rx_hdr_seq_num_dec[2:0] };
			tx_lgood_act <= 1;			
		end
		else begin
			tx_lgood_act <= 0 ;
		end
	end
	else if ( tx_lgood_on_rx_valid_header ) begin
			tx_lgood <= {LCMD_LGOOD_0[10:3], rx_hdr_seq_num_dec[2:0]};
			tx_lgood_act <= 1;	
	end
	else begin
		tx_lgood_act <= 0 ;
	end
end

// TX hp
reg ltssm_enter_u0_by_polling ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		ltssm_enter_u0_by_polling <= 0 ;
	end
	else if ( ltssm_enter_u0 ) begin
		ltssm_enter_u0_by_polling <= 0 ;
	end
	else if ( ltssm_current_state == LT_POLLING_LFPS ) begin
		ltssm_enter_u0_by_polling <= 1 ;
	end
end


wire hp_full ;
usb3_link_hp_queue
usb3_TxHp_inst	
(
	.clk (local_clk) 
	,.rst_n ( reset_n )

	,.hp_wr				(hp_wr	   )
	,.hp_word_0         (hp_word_0 )
	,.hp_word_1         (hp_word_1 )
	,.hp_word_2         (hp_word_2 )
	
	,.hp_full			(hp_full	  )
	,.hp_empty 			(hp_empty 	  )
	,.hp_rd             (hp_rd        )
	,.hp_word_0_q       (hp_word_0_q  )
	,.hp_word_1_q       (hp_word_1_q  )
	,.hp_word_2_q       (hp_word_2_q  )
	

);

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		prot_tx_tp_a_ack <= 0 ;
		prot_tx_tp_b_ack <= 0 ;
		prot_tx_tp_c_ack <= 0 ;
      prot_tx_tp_d_ack <= 0 ;
		hp_wr <= 0 ;
	end
	else if ( ltssm_current_state == LT_U0 ) begin
		if ( prot_tx_tp_a_ack | prot_tx_tp_b_ack | prot_tx_tp_c_ack | prot_tx_tp_d_ack ) begin
			hp_wr <= 0 ;	
			prot_tx_tp_a_ack <= 0 ;
			prot_tx_tp_b_ack <= 0 ;
			prot_tx_tp_c_ack <= 0 ;	
         prot_tx_tp_d_ack <= 0 ;
		end
		else if ( !hp_full && prot_tx_tp_a ) begin
			hp_wr <= 1 ;
			hp_word_0 <= {	dev_address, LP_TP_ROUTE0, LP_TYPE_TP};
			hp_word_1 <= {	6'h0, prot_tx_tp_a_seq, prot_tx_tp_a_nump, 
							1'b0, 3'h0, prot_tx_tp_a_endp, prot_tx_tp_a_dir, prot_tx_tp_a_retry, 2'h0, prot_tx_tp_a_subtype};
			hp_word_2 <= {	LP_TP_NBI_0, LP_TP_PPEND_NO, LP_TP_DBI_NO, LP_TP_WPA_NO, LP_TP_SSI_NO, 8'h0, prot_tx_tp_a_stream};
			
			prot_tx_tp_a_ack <= 1 ;
		end
		else if ( !hp_full && prot_tx_tp_b ) begin
			hp_wr <= 1 ;
			hp_word_0 <= {	dev_address, LP_TP_ROUTE0, LP_TYPE_TP};
			hp_word_1 <= {	6'h0, prot_tx_tp_b_seq, prot_tx_tp_b_nump, 
							1'b0, 3'h0, prot_tx_tp_b_endp, prot_tx_tp_b_dir, prot_tx_tp_b_retry, 2'h0, prot_tx_tp_b_subtype};
			hp_word_2 <= {	LP_TP_NBI_0, LP_TP_PPEND_NO, LP_TP_DBI_NO, LP_TP_WPA_NO, LP_TP_SSI_NO, 8'h0, prot_tx_tp_b_stream};
			
			prot_tx_tp_b_ack <= 1 ;	
		end
		else if ( !hp_full && prot_tx_tp_c ) begin
			hp_wr <= 1 ;
			hp_word_0 <= {	dev_address, LP_TP_ROUTE0, LP_TYPE_TP};
			hp_word_1 <= {	6'h0, prot_tx_tp_c_seq, prot_tx_tp_c_nump, 
							1'b0, 3'h0, prot_tx_tp_c_endp, prot_tx_tp_c_dir, prot_tx_tp_c_retry, 2'h0, prot_tx_tp_c_subtype};
			hp_word_2 <= {	LP_TP_NBI_0, LP_TP_PPEND_NO, LP_TP_DBI_NO, LP_TP_WPA_NO, LP_TP_SSI_NO, 8'h0, prot_tx_tp_c_stream};
			
			prot_tx_tp_c_ack <= 1 ;	
		end
		else if ( !hp_full && prot_tx_tp_d ) begin
			hp_wr <= 1 ;
			hp_word_0 <= {	dev_address, LP_TP_ROUTE0, LP_TYPE_TP};
			hp_word_1 <= {	6'h0, prot_tx_tp_d_seq, prot_tx_tp_d_nump, 
							1'b0, 3'h0, prot_tx_tp_d_endp, prot_tx_tp_d_dir, prot_tx_tp_d_retry, 2'h0, prot_tx_tp_d_subtype};
			hp_word_2 <= {	LP_TP_NBI_0, LP_TP_PPEND_NO, LP_TP_DBI_NO, LP_TP_WPA_NO, LP_TP_SSI_NO, 8'h0, prot_tx_tp_d_stream};
			
			prot_tx_tp_d_ack <= 1 ;	
		end      
	end
	else begin
		hp_wr <= 0 ;
		prot_tx_tp_a_ack <= 0 ;
		prot_tx_tp_b_ack <= 0 ;
		prot_tx_tp_c_ack <= 0 ;
		prot_tx_tp_d_ack <= 0 ;
	end
end




// One-shot capture of the first header packet the link RECEIVES, taken from the
// link layer's own four-stage RX pipeline so the words are guaranteed to belong
// to the same packet (rx_cred_idx selects the credit slot the packet landed in;
// reading slot a unconditionally mixed words from different packets):
//   [95:0]    3 payload words: word0 [31:0], word1 [63:32], word2 [95:64]
//   [111:96]  in_header_crc  the CRC-16 the partner sent
//   [127:112] crc_hprx_out   the CRC-16 the link computed over words 0..2
// Each word is stored exactly as the link layer holds it (swap32 as on RX), so
// the decoder can rebuild both byte orders. The link's verdict is
// err_lbad = (crc_hprx_out != in_header_crc), so one readout separates "good
// packet rejected later" from "payload reordered by the datapath" (a byte
// permutation reproduces the sent CRC) from "payload corrupted" (no
// permutation does).
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		dbg_hp_tx_words <= 128'd0 ;
		dbg_hp_tx_vld   <= 1'b0 ;
	end else if ( !dbg_hp_tx_vld && in_header_act ) begin
		case ( rx_cred_idx )
		2'd0: dbg_hp_tx_words[95:0] <= { in_header_pkt_a2, in_header_pkt_a1,
		                                in_header_pkt_a0 } ;
		2'd1: dbg_hp_tx_words[95:0] <= { in_header_pkt_b2, in_header_pkt_b1,
		                                in_header_pkt_b0 } ;
		2'd2: dbg_hp_tx_words[95:0] <= { in_header_pkt_c2, in_header_pkt_c1,
		                                in_header_pkt_c0 } ;
		default: dbg_hp_tx_words[95:0] <= { in_header_pkt_d2, in_header_pkt_d1,
		                                    in_header_pkt_d0 } ;
		endcase
		dbg_hp_tx_words[111:96]  <= in_header_crc ;
		dbg_hp_tx_words[127:112] <= crc_hprx_out ;
		dbg_hp_tx_vld            <= 1'b1 ;
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		queue_state <= LINK_QUEUE_IDLE ;
		send_port_cfg_resp_ack <= 0 ;
		tx_hp_act <= 0 ;
		tx_hp_dph <= 0 ;
		hp_rd <= 0 ;
		//prot_tx_tp_a_ack <= 0 ;
		//prot_tx_tp_b_ack <= 0 ;
		//prot_tx_tp_c_ack <= 0 ;
		prot_tx_dpp_ack <= 0 ;
      buf_out_arm <= 0 ;
	end
	else if ( ltssm_enter_u0 && ltssm_enter_u0_by_polling ) begin
		queue_send_u0_portcap <= 0 ;
		send_port_cfg_resp_ack <= 0 ;
	end	
	else begin
		case ( queue_state ) 
		LINK_QUEUE_IDLE: begin
			if ( ltssm_current_state == LT_U0 ) begin
				// A header packet may only be sent when the partner has
				// advertised at least one receive-buffer credit (USB 3.2 7.2.4:
				// LCRD_x is that advertisement). Sending the Port Capability LMP
				// before the partner's credits arrive makes the partner drop it,
				// the packet is never acknowledged and tPENDING_HP drives the
				// link into Recovery about 8 us after U0 (measured: first U0
				// epoch, cause=pending_hp_timer, LBAD seen).
				if ( queue_send_u0_adv && recv_u0_adv && !queue_send_u0_portcap &&
				     remote_rx_cred_count != 3'd0 ) begin
					queue_state <= LINK_QUEUE_PORTCAP ;
				end
				else if ( send_port_cfg_resp && !send_port_cfg_resp_ack &&
				          recv_u0_adv && queue_send_u0_adv && remote_rx_cred_count != 3'd0 ) begin
					queue_state <= LINK_QUEUE_PORTRESP ;
				end
				else if ( 	recv_u0_adv && queue_send_u0_adv &&
							tx_lbad_empty && !wait_retry &&
							!err_lgood_order && !err_lcrd_mismatch && !err_hp_seq &&
							res_state == ST_RES_IDLE && tx_ltry_empty && !tx_ltry_act && !resend_hp_act
							) begin
					// Pending LGOOD/LCRD do not hold back header packets here: the
					// TX arbiter grants tx_lcmd_req before tx_hp_req, so a queued
					// link command still goes out first, while the header is
					// prepared and requested in parallel instead of after it
					// (measured: 4 of the ~21 idle cycles between IN DPs).
					if ( !hp_empty && remote_rx_cred_count != 3'd0 ) begin
						// same credit rule as the Port Capability LMP above
						queue_state <= LINK_QUEUE_TP ;
						hp_rd <= 1 ;
					end
					else if ( !hp_empty ) begin
						// TP queued behind a link command: keep the original order
					end
					else if ( prot_tx_dph && remote_rx_cred_count != 3'd0 ) begin
						queue_state <= LINK_QUEUE_DP;
					end
				end
			end
		end
		LINK_QUEUE_WT_RECOVERY: begin
			if ( ltssm_current_state != LT_U0 ) begin
				queue_state <= LINK_QUEUE_IDLE ;
			end
		end
		LINK_QUEUE_PORTCAP: begin
			tx_hp_word_0 <= {16'h0, LP_LMP_SPEED_5GBPS, LP_LMP_SUB_PORTCAP, LP_TYPE_LMP};
			tx_hp_word_1 <= {8'h0, LP_LMP_TIEBREAK, 1'b0, LP_LMP_OTG_INCAPABLE, LP_LMP_DIR_UP, 8'b0, LP_LMP_NUM_HP_4};
			tx_hp_word_2 <= {32'h0};
			tx_hp_act <= 1;
			if ( send_hp_state == SEND_HP_DONE ) begin
				queue_send_u0_portcap <= 1 ;
				tx_hp_act <= 0 ; 
				queue_state <= LINK_QUEUE_IDLE ;
			end
		end	
		LINK_QUEUE_PORTRESP: begin
			tx_hp_word_0 <= {16'h0, LP_LMP_SPEED_ACCEPT, LP_LMP_SUB_PORTCFGRSP, LP_TYPE_LMP};
			tx_hp_word_1 <= {32'h0};
			tx_hp_word_2 <= {32'h0};
			tx_hp_act <= 1;		
			if ( send_hp_state == SEND_HP_DONE ) begin
				send_port_cfg_resp_ack <= 1 ;
				tx_hp_act <= 0 ;	 
				queue_state <= LINK_QUEUE_IDLE ;
			end
		end
		LINK_QUEUE_TP: begin
			hp_rd <= 0 ;
			tx_hp_word_0 <= hp_word_0_q ;
			tx_hp_word_1 <= hp_word_1_q ;
			tx_hp_word_2 <= hp_word_2_q	;	
			
			tx_hp_act <= 1;
			if ( tx_hp_act ) begin
				if ( send_hp_state == SEND_HP_DONE ) begin
					queue_state <= LINK_QUEUE_IDLE ;
					tx_hp_act <= 0 ;		
				end
			end			
		
		end
		LINK_QUEUE_DP:begin
			tx_hp_word_0 <= {	dev_address, LP_TP_ROUTE0, LP_TYPE_DP};
			tx_hp_word_1 <= {	prot_tx_dph_len, 1'b0, 3'b0, prot_tx_dph_endp, prot_tx_dph_dir, prot_tx_dph_eob, 1'b0, prot_tx_dph_seq};
			tx_hp_word_2 <= {	32'h0};
			tx_hp_act <= 1;
			tx_hp_dph <= 1;
			tx_dph_iso_0_latch <= prot_tx_dph_iso_0 ; 
	
			out_dpp_length <= prot_tx_dph_len;
			
	
			if ( send_dpp_state == SEND_DPP_DONE ) begin
				tx_hp_act <= 0 ;
				prot_tx_dpp_ack <= 1 ; 
				if ( !tx_dph_iso_0_latch ) begin
					buf_out_arm <= 1 ;
				end
			end
			else if ( prot_tx_dpp_ack ) begin 
				tx_hp_act <= 0 ;
				buf_out_arm <= 0 ;
				if (!prot_tx_dph ) begin
					queue_state <= LINK_QUEUE_IDLE ;
					prot_tx_dpp_ack <= 0 ;
					buf_out_arm <= 0 ;
					tx_hp_dph <= 0 ;
				end
			end
			else begin
				buf_out_arm <= 0 ;
			end
		
		end
		default:begin
		end
		endcase	
	end
end

usb3_link_lcmd_queue
usb3_TXLgood_cache(
	 .clk 		(local_clk 	)
	,.rst_n		(reset_n & !ltssm_enter_u0 )
	
	,.tx_lcmd_act (tx_lgood_act)
	,.tx_lcmd     (tx_lgood)
	
	,.tx_lcmd_pop	(tx_lgood_pop)
	,.tx_lcmd_q	   (tx_lgood_q)
	
	,.tx_lcmd_empty	(tx_lgood_empty)
	
);


usb3_link_lcmd_queue
usb3_TXLcrd_cache(
	 .clk 		(local_clk 	)
	,.rst_n		(reset_n	& !ltssm_enter_u0 )
	
	,.tx_lcmd_act (tx_lcrd_act)
	,.tx_lcmd     (tx_lcrd)
	
	,.tx_lcmd_pop  (tx_lcrd_pop )
	,.tx_lcmd_q		(tx_lcrd_q)
	
	,.tx_lcmd_empty (tx_lcrd_empty)
	
);

reg clear_lup_after_lau ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		clear_lup_after_lau <= 0 ;
	end
	else if ( tx_lau_pop ) begin
		clear_lup_after_lau <= 1 ;
	end
	else if ( ltssm_exit_u0 ) begin
		clear_lup_after_lau <= 0 ;
	end
end

usb3_link_lcmd_queue
usb3_TXLup_cache(
	 .clk 		(local_clk 	)
	,.rst_n		(reset_n	& !ltssm_enter_u0 && !clear_lup_after_lau )
	
	,.tx_lcmd_act (tx_lup_act)
	,.tx_lcmd     (LCMD_LUP)
	
	,.tx_lcmd_pop  (tx_lup_pop )
	,.tx_lcmd_q		(tx_lup_q)
	
	,.tx_lcmd_empty (tx_lup_empty)
	
);

usb3_link_lcmd_queue
usb3_TXLau_cache(
	 .clk 		(local_clk 	)
	,.rst_n		(reset_n	& !ltssm_enter_u0 )
	
	,.tx_lcmd_act (tx_lau_act|tx_lxu_act)
	//,.tx_lcmd     (LCMD_LAU)
	//,.tx_lcmd     (LCMD_LXU)
	,.tx_lcmd     ( ( tx_lau_act  ) ? LCMD_LAU : LCMD_LXU )
	
	,.tx_lcmd_pop  (tx_lau_pop )
	,.tx_lcmd_q		(tx_lau_q)
	
	,.tx_lcmd_empty (tx_lau_empty)
	
);

usb3_link_lcmd_queue
usb3_TXLgo_cache(
	 .clk 		(local_clk 	)
	,.rst_n		(reset_n	& !ltssm_enter_u0 )
	
	,.tx_lcmd_act (tx_lgo_act)
	,.tx_lcmd     (LCMD_LGO_U3)
	
	,.tx_lcmd_pop  (tx_lgo_pop )
	,.tx_lcmd_q		(tx_lgo_q)
	
	,.tx_lcmd_empty (tx_lgo_empty)
	
);

usb3_link_lcmd_queue
usb3_TXLpma_cache(
	 .clk 		(local_clk 	)
	,.rst_n		(reset_n	 & !ltssm_enter_u0 )
	
	,.tx_lcmd_act (rx_lau_act)
	,.tx_lcmd     (LCMD_LPMA)
	
	,.tx_lcmd_pop  (tx_lpma_pop )
	,.tx_lcmd_q		(tx_lpma_q)
	
	,.tx_lcmd_empty (tx_lpma_empty)
	
);

usb3_link_lcmd_queue
usb3_TXLbad_cache(
	 .clk 		(local_clk 	)
	,.rst_n		(reset_n	& !ltssm_enter_u0 )
	
	,.tx_lcmd_act (err_lbad & tx_lbad_empty & !bad_hp_recv_2_times )
	,.tx_lcmd     (LCMD_LBAD)
	
	,.tx_lcmd_pop  (tx_lbad_pop )
	,.tx_lcmd_q		(tx_lbad_q)
	
	,.tx_lcmd_empty (tx_lbad_empty)
	
);

usb3_link_lcmd_queue
usb3_TXLtry_cache(
	 .clk 		(local_clk 	)
	,.rst_n		(reset_n	 & !ltssm_enter_u0 )
	
	,.tx_lcmd_act ( err_lbad_recv )
	//,.tx_lcmd_act ( 1'b0 )
	,.tx_lcmd     (LCMD_LRTY)
	
	,.tx_lcmd_pop  (tx_ltry_pop )
	,.tx_lcmd_q		(tx_ltry_q)
	
	,.tx_lcmd_empty (tx_ltry_empty)
	
);


// managing tx pipe interface  
// pipe send lcmd
reg lcmd_empty ;
reg [3:0] lcmd_empty_mask ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		lcmd_empty_mask <= 0 ;
	end
	else begin
		if ( tx_lgood_empty & tx_lcrd_empty & tx_lup_empty & tx_lau_empty & tx_lgo_empty & tx_lpma_empty & tx_lbad_empty & tx_ltry_empty ) begin
			lcmd_empty_mask  <= ( &lcmd_empty_mask ) ? lcmd_empty_mask : lcmd_empty_mask + 1 ;
		end
		else begin
			lcmd_empty_mask <= 0 ;
		end
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		lcmd_empty <= 0 ;
	end
	else if ( &lcmd_empty_mask ) begin
		lcmd_empty <= 1 ;
	end
	else begin
		lcmd_empty <= 0 ;
	end
end

reg lcmd_chain_ok ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		send_lcmd_state <= SEND_LCMD_IDLE;									
		tx_lcmd_req <= 0 ;
		tx_lgood_pop <= 0 ;
		tx_lcrd_pop <= 0 ;
		tx_lup_pop <= 0 ;
		tx_lau_pop <= 0 ;
		tx_lgo_pop <= 0 ;
		tx_lpma_pop <= 0 ;
		tx_lpma_act <= 0 ;
		tx_lbad_pop <= 0 ;
		tx_lbad_act <= 0 ;
		tx_ltry_pop <= 0 ;
		tx_ltry_act <= 0 ;
		lcmd_chain_ok <= 0 ;
	end
	else begin
		case ( send_lcmd_state ) 
		SEND_LCMD_IDLE:begin	
			if ( !tx_lgood_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LGOOD_REQ ;
			end
			else if ( !tx_lcrd_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LCRD_REQ ;		
			end
			else if ( !tx_lup_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LUP_REQ;
			end
			else if ( !tx_lau_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LAU_REQ	;			
			end
			else if ( !tx_lgo_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LGO_REQ	;
			end
			else if ( !tx_lpma_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LPMA_REQ	;
			end	
			else if ( !tx_lbad_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LBAD_REQ	;
			end
			else if ( !tx_ltry_empty && ( res_state == ST_RES_IDLE || res_state == ST_RES_WT_RECOVERY ) && ltssm_current_state == LT_U0 && queue_send_u0_adv && recv_u0_adv ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LTRY_REQ	;				
			end			
			{out_data_1, out_datak_1} <= 0 ;
			out_active_1 <= 0 ;
			tx_lpma_act <= 0 ; 
			lcmd_chain_ok <= 0 ;
		end
		SEND_LGOOD_REQ:begin	
			if ( tx_lcmd_req_ack ) begin
				tx_lcmd_latch <= tx_lgood_q ;
				tx_lgood_pop <= 1 ;
				tx_lcmd_req <= 0 ;
				lcmd_chain_ok <= 1 ;
				send_lcmd_state <= SEND_CMDW_0;
			end
		end
		SEND_LCRD_REQ:begin		
			if ( tx_lcmd_req_ack ) begin
				tx_lcmd_latch <= tx_lcrd_q ;				
				tx_lcrd_pop <= 1 ;
				tx_lcmd_req <= 0 ;
				lcmd_chain_ok <= 1 ;
				send_lcmd_state <= SEND_CMDW_0;
			end	
		end
		SEND_LUP_REQ:begin
			if ( tx_lcmd_req_ack ) begin
				tx_lcmd_latch <= tx_lup_q ;				
				tx_lup_pop <= 1 ;
				tx_lcmd_req <= 0 ;
				lcmd_chain_ok <= 0 ;
				send_lcmd_state <= SEND_CMDW_0;
			end
		end			
		SEND_LAU_REQ:begin
			if ( tx_lcmd_req_ack ) begin
				tx_lcmd_latch <= tx_lau_q ;
				tx_lau_pop <= 1 ;
				tx_lcmd_req <= 0 ;
				lcmd_chain_ok <= 0 ;
				send_lcmd_state <= SEND_CMDW_0;
			end
		end			
		SEND_LGO_REQ:begin
			if ( tx_lcmd_req_ack ) begin
				tx_lcmd_latch <= tx_lgo_q ; 
				tx_lgo_pop <= 1 ;
				tx_lcmd_req <= 0 ;
				lcmd_chain_ok <= 0 ;
				send_lcmd_state <= SEND_CMDW_0 ;
			end
		end			
		SEND_LPMA_REQ:begin
			if ( tx_lcmd_req_ack ) begin
				tx_lcmd_latch <= tx_lpma_q ;
				tx_lpma_pop <= 1 ;
				tx_lcmd_req <= 0 ;
				lcmd_chain_ok <= 0 ;
				send_lcmd_state <= SEND_CMDW_0 ;
				tx_lpma_act <= 1 ;
			end
		end			
		SEND_LBAD_REQ:begin
			if ( tx_lcmd_req_ack ) begin
				tx_lcmd_latch <= tx_lbad_q ;
				tx_lbad_pop <= 1 ;
				tx_lcmd_req <= 0 ;
				lcmd_chain_ok <= 0 ;
				send_lcmd_state <= SEND_CMDW_0 ;
				tx_lbad_act <= 1 ; 
			end
		end		
		SEND_LTRY_REQ:begin
			if ( tx_lcmd_req_ack ) begin
				tx_lcmd_latch <= tx_ltry_q ;
				tx_ltry_pop <= 1 ;
				tx_lcmd_req <= 0 ;
				lcmd_chain_ok <= 0 ;
				send_lcmd_state <= SEND_CMDW_0; 
				tx_ltry_act <= 1 ;
			end	
		end		
		SEND_CMDW_0:begin
			{out_data_1, out_datak_1} <= {G1_LCMD_SOP, 4'b1111};
			out_active_1 <= 1;
			crc_lcmd_in   <= tx_lcmd_latch ;			
			send_lcmd_state <= SEND_CMDW_1;
			
			tx_lgood_pop <= 0 ;
			tx_lcrd_pop <= 0 ;
			tx_lup_pop <= 0 ;
			tx_lau_pop <= 0 ;
			tx_lgo_pop <= 0 ;
			tx_lpma_pop <= 0 ;
			tx_lbad_pop <= 0 ;
			tx_ltry_pop <= 0 ;
			
			tx_lbad_act <= 0 ;
			tx_ltry_act <= 0 ;
		end
		SEND_CMDW_1: begin
			{out_data_1, out_datak_1} <= {{2{tx_lcmd_latch[7:0], crc_lcmd_out[4:0], tx_lcmd_latch[10:8]}}, 4'b00};
			out_active_1 <= 1; 
			if ( lcmd_chain_ok && !tx_lgood_empty ) begin
				tx_lcmd_latch <= tx_lgood_q ;
				tx_lgood_pop <= 1 ;
				send_lcmd_state <= SEND_CMDW_0 ;
			end
			else if ( lcmd_chain_ok && !tx_lcrd_empty ) begin
				tx_lcmd_latch <= tx_lcrd_q ;
				tx_lcrd_pop <= 1 ;
				send_lcmd_state <= SEND_CMDW_0 ;
			end
			else begin
				send_lcmd_state <= SEND_LCMD_DONE ;
			end
		end
		SEND_LCMD_DONE: begin
			{out_data_1, out_datak_1} <= {32'h0, 4'b0000};
			out_active_1 <= 0 ;
			tx_lpma_act <= 0 ;
			// Chain the next LGOOD/LCRD straight from DONE (same priority as
			// SEND_LCMD_IDLE). Other commands still start from IDLE.
			if ( !tx_lgood_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LGOOD_REQ ;
			end
			else if ( !tx_lcrd_empty ) begin
				tx_lcmd_req <= 1 ;
				send_lcmd_state <= SEND_LCRD_REQ ;
			end
			else begin
				send_lcmd_state <= SEND_LCMD_IDLE ;
			end
		end
		endcase 
	end
end

// pipe send hp 
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		tx_hdr_seq_num <= 0 ;
	end
	//else if ( tx_hdr_seq_num_adv ) begin
	//	tx_hdr_seq_num <=  in_link_command_latch[2:0] + 1  ;
	//end
	else if ( ltssm_enter_u0 && ( ltssm_last_state == LT_POLLING_IDLE || ltssm_last_state == LT_HOTRESET_EXIT ) ) begin
		tx_hdr_seq_num <= 0 ;
	end
	else if ( send_hp_state == SEND_HP_3 ) begin
		tx_hdr_seq_num <= tx_hdr_seq_num + 1  ;	
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		send_hp_state <= SEND_HP_IDLE ;				
		tx_hp_req <= 0 ;
		out_header_pkt_sel <= 0 ;
		remote_rx_cred_count_dec <= 0 ;
		crc_hptx_rst <= 0 ;
		crc_hptx_in <= 0 ;
		tx_hp_act_d <= 0 ;
	end	
	else begin
		//tx_hp_act_d <= tx_hp_act ;	
		case ( send_hp_state )
		SEND_HP_IDLE : begin
			//if ( !tx_hp_act_d && tx_hp_act && remote_rx_cred_count > 0 ) begin
			if ( !tx_hp_req && tx_hp_act && remote_rx_cred_count > 0 ) begin
				tx_hp_req <= 1 ;
			end
			else if ( tx_hp_req_ack ) begin
				if ( out_header_pkt_sel == 0 ) begin
					out_header_pkt_a <= {tx_hp_word_0, tx_hp_word_1, tx_hp_word_2};
				end
				else if ( out_header_pkt_sel == 1 ) begin
					out_header_pkt_b <= {tx_hp_word_0, tx_hp_word_1, tx_hp_word_2};
				end
				else if ( out_header_pkt_sel == 2 ) begin
					out_header_pkt_c <= {tx_hp_word_0, tx_hp_word_1, tx_hp_word_2};
				end
				else if ( out_header_pkt_sel == 3 ) begin
					out_header_pkt_d <= {tx_hp_word_0, tx_hp_word_1, tx_hp_word_2};
				end
				
				//out_header_pkt_sel <= out_header_pkt_sel + 1 ;
				out_header_pkt_sel <= 0 ;
				out_header_pkt_sel_latch <= out_header_pkt_sel ;
				
				send_hp_state <= SEND_HP_0 ;
				
				tx_hp_req <= 0 ;
				
				crc_hptx_rst <= 1 ;
			end	
			{out_data_2, out_datak_2} <= 0 ;
			out_active_2 <= 0 ;			
		end
		SEND_HP_0: begin
			remote_rx_cred_count_dec <= 1 ;
			
			{out_data_2, out_datak_2} <= {G1_HP_SOP, 4'b1111};
			out_active_2 <= 1 ;
			
			crc_hptx_rst <= 0 ;
			
			if ( out_header_pkt_sel_latch == 0 ) begin
				crc_hptx_in  <= out_header_pkt_a[95:64] ;				
			end
			else if ( out_header_pkt_sel_latch == 1 ) begin
				crc_hptx_in  <= out_header_pkt_b[95:64] ;				
			end		
			else if ( out_header_pkt_sel_latch == 2 ) begin
				crc_hptx_in  <= out_header_pkt_c[95:64] ;				
			end
			else if ( out_header_pkt_sel_latch == 3 ) begin
				crc_hptx_in  <= out_header_pkt_d[95:64] ;				
			end			
			
			send_hp_state <= SEND_HP_1 ;
		end
		SEND_HP_1: begin
			remote_rx_cred_count_dec <= 0 ;
			out_active_2 <= 1 ;
			if ( out_header_pkt_sel_latch == 0 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_a[95:64]), 4'b0000} ;
				crc_hptx_in  <= out_header_pkt_a[63:32] ;				
			end
			else if ( out_header_pkt_sel_latch == 1 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_b[95:64]), 4'b0000} ;
				crc_hptx_in  <= out_header_pkt_b[63:32] ;				
			end		
			else if ( out_header_pkt_sel_latch == 2 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_c[95:64]), 4'b0000} ;
				crc_hptx_in  <= out_header_pkt_c[63:32] ;				
			end
			else if ( out_header_pkt_sel_latch == 3 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_d[95:64]), 4'b0000} ;
				crc_hptx_in  <= out_header_pkt_d[63:32] ;				
			end		
			
			crc_hptx_rst <= 0 ;
			
			send_hp_state <= SEND_HP_2 ; 
		
		end
		SEND_HP_2:begin
		
			out_active_2 <= 1 ;
			if ( out_header_pkt_sel_latch == 0 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_a[63:32]), 4'b0000} ;
				crc_hptx_in  <= out_header_pkt_a[31:0] ;
			end
			else if ( out_header_pkt_sel_latch == 1 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_b[63:32]), 4'b0000} ;
				crc_hptx_in  <= out_header_pkt_b[31:0] ;				
			end		
			else if ( out_header_pkt_sel_latch == 2 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_c[63:32]), 4'b0000} ;
				crc_hptx_in  <= out_header_pkt_c[31:0] ;				
			end
			else if ( out_header_pkt_sel_latch == 3 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_d[63:32]), 4'b0000} ;
				crc_hptx_in  <= out_header_pkt_d[31:0] ;				
				
			end	
			
			send_hp_state <= SEND_HP_3 ;
			
		end
		SEND_HP_3:begin
		
			out_active_2 <= 1 ;
			if ( out_header_pkt_sel_latch == 0 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_a[31:0]), 4'b0000} ;					
			end
			else if ( out_header_pkt_sel_latch == 1 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_b[31:0]), 4'b0000} ;				
			end		
			else if ( out_header_pkt_sel_latch == 2 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_c[31:0]), 4'b0000} ;				
			end
			else if ( out_header_pkt_sel_latch == 3 ) begin
				{out_data_2, out_datak_2} <= {swap32(out_header_pkt_d[31:0]), 4'b0000} ;			
			end	
			
			//crc_cw4_in <=  {1'b0, tx_hp_retry, 6'b0, tx_hdr_seq_num} ;
			//out_header_cw <= {1'b0, tx_hp_retry, 6'b0, tx_hdr_seq_num} ;
			
			crc_cw4_in <=  {1'b0, 1'b0, 6'b0, tx_hdr_seq_num} ;
			out_header_cw <= {1'b0, 1'b0 , 6'b0, tx_hdr_seq_num} ;			
			
			send_hp_state <= SEND_HP_4 ;
			
		end
		SEND_HP_4: begin

			out_active_2 <= 1 ;
			{out_data_2, out_datak_2} <= {swap32({crc_cw4_out , out_header_cw ,crc_hptx_out}),4'b0000}; 
		
			crc_hptx_rst <= 1 ;
			
			send_hp_state <= SEND_HP_DONE ;
		end
		SEND_HP_DONE: begin
			if ( tx_hp_dph ) begin
				if ( send_dpp_state == SEND_DPP_DONE ) begin
					send_hp_state <= SEND_HP_IDLE ;
				end
			end
			else begin
				send_hp_state <= SEND_HP_IDLE ;
			end
			
			out_active_2 <= 0 ; 
			{out_data_2, out_datak_2} <= 0 ;			
			 
		end
		
		default:begin
		end
		endcase 
	end
end		


// pipe send dpp 
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		send_dpp_state <= SEND_DPP_IDLE ;		
		crc_dpptx_rst <= 0 ;
		prot_tx_dpp_done <= 0 ;
		buf_out_rden_unmask <= 0 ;
	end
	else begin
		case ( send_dpp_state ) 
		SEND_DPP_IDLE:begin
			if ( send_hp_state == SEND_HP_3 && tx_hp_dph )  begin
				buf_out_rden_unmask <= (!tx_dph_iso_0_latch) ? 1 : 0 ;
			end
         else if ( send_hp_state == SEND_HP_4 && tx_hp_dph ) begin
				buf_out_rden_unmask <= (!tx_dph_iso_0_latch) ? 1 : 0 ;
			end
			else if ( send_hp_state == SEND_HP_DONE && tx_hp_dph ) begin
				out_active_3 <= 1 ;
				//{out_data_3, out_datak_3} <= {32'h5C5C5CF7, 4'b1111} ;
				out_datak_3 <=  4'b1111 ;
				out_data_3_val <= 1 ;

				buf_out_rden_unmask <= (!tx_dph_iso_0_latch) ? 1 : 0  ;
				crc_dpptx_rst <= 0 ;
				
				out_dpp_length_remain <= out_dpp_length ;
				
				send_dpp_state <= SEND_DPP_1 ;
				
				prot_tx_dpp_done <= 0 ; 
								
			end
			else begin
				buf_out_rden_unmask <= 0 ;
				crc_dpptx_rst <= 1 ;
			end
		end
		SEND_DPP_1:begin
		
			out_data_3_val <= 0 ;
			
			buf_out_rden_unmask <= (!tx_dph_iso_0_latch) ? 1 : 0  ;
			
			
			out_dpp_length_remain <= ( out_dpp_length_remain >= 4 ) ?  out_dpp_length_remain - 4 : out_dpp_length_remain ;
			
			out_active_3 <= 1 ;
			
			out_datak_3 <= 4'b0000 ;
			
			if ( out_dpp_length_remain[15:2] != 0 ) begin
				//out_data_3 <= { buf_out_q[31:0]  } ;
				out_data_3_val_0 <= 1 ;
				out_data_3_val_1 <= 0 ;
				out_data_3_val_2 <= 0 ;
				out_data_3_val_3 <= 0 ;
				out_data_3_val_4 <= 0 ;
				send_dpp_state <= SEND_DPP_1 ;			
			end
			else if ( out_dpp_length_remain[1:0] == 0 ) begin
				//out_data_3  <=  swap32(crc_dpptx32_out)  ;
				out_data_3_val_0 <= 0 ;
				out_data_3_val_1 <= 1 ;
				out_data_3_val_2 <= 0 ;
				out_data_3_val_3 <= 0 ;
				out_data_3_val_4 <= 0 ;
				send_dpp_state <= SEND_DPP_10 ;
			end
			else if ( out_dpp_length_remain[1:0] == 1 ) begin
				// 1 , 3
				//out_data_3 <= { buf_out_q[31:24], crc_dpptx_out [31:8]  } ;
				out_data_3_val_0 <= 0 ;
				out_data_3_val_1 <= 0 ;
				out_data_3_val_2 <= 1 ;
				out_data_3_val_3 <= 0 ;
				out_data_3_val_4 <= 0 ;
				send_dpp_state <= SEND_DPP_8 ;	
				crc_dpptx_out_1 <= crc_dpptx_out ;
			end
			else if ( out_dpp_length_remain[1:0] == 2 ) begin
				// 2 , 2		
				//out_data_3 <= { buf_out_q[31:16], crc_dpptx_out [31:16]  } ;
				out_data_3_val_0 <= 0 ;
				out_data_3_val_1 <= 0 ;
				out_data_3_val_2 <= 0 ;
				out_data_3_val_3 <= 1 ;
				out_data_3_val_4 <= 0 ;
				send_dpp_state <= SEND_DPP_7 ;	
				crc_dpptx_out_1 <= crc_dpptx_out ;		
			end		
			else if ( out_dpp_length_remain[1:0] == 3 ) begin
				// 3 , 1
				//out_data_3 <= { buf_out_q[31:8], crc_dpptx_out [31:24]  } ;
				out_data_3_val_0 <= 0 ;
				out_data_3_val_1 <= 0 ;
				out_data_3_val_2 <= 0 ;
				out_data_3_val_3 <= 0 ;
				out_data_3_val_4 <= 1 ;
				send_dpp_state <= SEND_DPP_6 ;	
				crc_dpptx_out_1 <= crc_dpptx_out ;				
			end	
			
		end
		SEND_DPP_6: begin
			// 3 , 1	
			//{out_data_3, out_datak_3 , out_active_3 } <= {crc_dpptx_out_1[23:0], 8'hFD, 4'b0001, 1'b1}; 
			{ out_datak_3 , out_active_3 } <= {4'b0001, 1'b1}; 
			send_dpp_state <= SEND_DPP_11;
			
			out_data_3_val_0 <= 0 ;
			out_data_3_val_1 <= 0 ;
			out_data_3_val_2 <= 0 ;
			out_data_3_val_3 <= 0 ;
			out_data_3_val_4 <= 0 ;			
		end
		SEND_DPP_7: begin 
			// 2 , 2	
			//{out_data_3, out_datak_3 , out_active_3 } <= {crc_dpptx_out_1[15:0], 16'hFDFD, 4'b0011, 1'b1}; 
			{ out_datak_3 , out_active_3 } <= {4'b0011, 1'b1}; 
			send_dpp_state <= SEND_DPP_12;
			
			out_data_3_val_0 <= 0 ;
			out_data_3_val_1 <= 0 ;
			out_data_3_val_2 <= 0 ;
			out_data_3_val_3 <= 0 ;
			out_data_3_val_4 <= 0 ;	
			
		end
		SEND_DPP_8: begin
			// 1 , 3	
			//{out_data_3, out_datak_3 , out_active_3 } <= {crc_dpptx_out_1[7:0], 24'hFDFDFD, 4'b0111, 1'b1}; 
			{ out_datak_3 , out_active_3 } <= { 4'b0111, 1'b1}; 
			send_dpp_state <= SEND_DPP_13;
			
			out_data_3_val_0 <= 0 ;
			out_data_3_val_1 <= 0 ;
			out_data_3_val_2 <= 0 ;
			out_data_3_val_3 <= 0 ;
			out_data_3_val_4 <= 0 ;	
			
		end			
		SEND_DPP_10: begin
			//{out_data_3, out_datak_3 , out_active_3 } <= {32'hFDFDFDF7, 4'b1111, 1'b1} ; 
			{out_datak_3 , out_active_3 } <= { 4'b1111, 1'b1} ; 
			send_dpp_state <= SEND_DPP_DONE;
			
			out_data_3_val_0 <= 0 ;
			out_data_3_val_1 <= 0 ;
			out_data_3_val_2 <= 0 ;
			out_data_3_val_3 <= 0 ;
			out_data_3_val_4 <= 0 ;	
			
		end		
		SEND_DPP_11: begin
			//{out_data_3, out_datak_3 , out_active_3 } <= {32'hFDFDF700, 4'b1110, 1'b1}; 
			{ out_datak_3 , out_active_3 } <= {4'b1110, 1'b1}; 
			send_dpp_state <= SEND_DPP_DONE;

			out_data_3_val_0 <= 0 ;
			out_data_3_val_1 <= 0 ;
			out_data_3_val_2 <= 0 ;
			out_data_3_val_3 <= 0 ;
			out_data_3_val_4 <= 0 ;				
			
		end	
		SEND_DPP_12: begin 
			//{out_data_3, out_datak_3 , out_active_3 } <= {32'hFDF70000, 4'b1100, 1'b1}; 
			{out_datak_3 , out_active_3 } <= { 4'b1100, 1'b1}; 
			send_dpp_state <= SEND_DPP_DONE;
			
			out_data_3_val_0 <= 0 ;
			out_data_3_val_1 <= 0 ;
			out_data_3_val_2 <= 0 ;
			out_data_3_val_3 <= 0 ;
			out_data_3_val_4 <= 0 ;				
			
		end 
		SEND_DPP_13: begin
			//{out_data_3, out_datak_3 , out_active_3 } <= {32'hF7000000, 4'b1000, 1'b1}; 
			{out_datak_3 , out_active_3 } <= { 4'b1000, 1'b1}; 
			send_dpp_state <= SEND_DPP_DONE;

			out_data_3_val_0 <= 0 ;
			out_data_3_val_1 <= 0 ;
			out_data_3_val_2 <= 0 ;
			out_data_3_val_3 <= 0 ;
			out_data_3_val_4 <= 0 ;	
			
		end
		SEND_DPP_DONE: begin
			// done
			send_dpp_state <= SEND_DPP_IDLE;
			prot_tx_dpp_done <= 1 ;
		end	
		default:begin
		end
		endcase 
	end
end

reg [10:0] buf_out_rden_cnt ;
always @ ( posedge local_clk or negedge reset_n ) begin
   if (!reset_n) begin
      buf_out_rden_cnt <= 0 ; 
   end
   else begin
      if ( buf_out_rden_unmask ) begin
         buf_out_rden_cnt <= ( buf_out_rden_cnt + 4 >= out_dpp_length ) ? out_dpp_length : buf_out_rden_cnt + 4   ;
      end
      else begin
         buf_out_rden_cnt <= 0 ;
      end
   end
end

always @ ( posedge local_clk or negedge reset_n ) begin
   if (!reset_n) begin
      buf_out_rden_mask <= 0 ;
   end 
   else if ( out_dpp_length == 0 ) begin
      buf_out_rden_mask <= 1 ;
   end
   else if ( buf_out_rden_unmask && buf_out_rden_cnt + 4 >= out_dpp_length ) begin
      buf_out_rden_mask <= 1 ;
   end
   else begin
      buf_out_rden_mask <= 0 ;
   end
end

assign buf_out_rden = buf_out_rden_unmask & !buf_out_rden_mask ;

always @ ( posedge local_clk ) begin
	send_dpp_state_d <= send_dpp_state ; 
	out_active_4 <= out_active_3 ; 
	out_datak_4 <= out_datak_3 ;

	buf_out_q_d <= buf_out_q ;
	swap32_crc_dpptx32_out_d <= swap32(crc_dpptx32_out) ;
	crc_dpptx_out_d <= crc_dpptx_out ;
	crc_dpptx_out_1_d <= crc_dpptx_out_1[23:0] ;
	{ out_data_1_d , out_datak_1_d , out_active_1_d }  <= { out_data_1 , out_datak_1 , out_active_1 } ;
	{ out_data_2_d , out_datak_2_d , out_active_2_d }  <= { out_data_2 , out_datak_2 , out_active_2 } ;			
	
	tx_link_busy_d <= tx_link_busy ;
	tx_link_busy_d2 <= tx_link_busy_d ;
	tx_sel_d <= tx_sel ;
	tx_sel_d_2 <= tx_sel_d ;
	
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		out_data_4 <= 0 ;
	end
	else begin
		if ( out_data_3_val ) begin
			out_data_4 <= G1_DPP_SOP ;
		end
		else if ( out_data_3_val_0 ) begin
			out_data_4 <= buf_out_q_d ;
		end
		else if ( out_data_3_val_1 ) begin
			out_data_4 <= swap32_crc_dpptx32_out_d ;
		end	
		else if ( out_data_3_val_2 ) begin
			out_data_4 <= { buf_out_q_d[31:24], crc_dpptx_out_d[31:8] } ;
		end
		else if ( out_data_3_val_3 ) begin
			out_data_4 <= { buf_out_q_d[31:16], crc_dpptx_out_d[31:16] } ;
		end
		else if ( out_data_3_val_4 ) begin
			out_data_4 <= { buf_out_q_d[31:8], crc_dpptx_out_d[31:24] } ;
		end
		else if ( send_dpp_state_d == SEND_DPP_6 ) begin
			out_data_4 <= { crc_dpptx_out_1_d[23:0], G1_K_END } ;
		end
		else if ( send_dpp_state_d == SEND_DPP_7 ) begin
			out_data_4 <= { crc_dpptx_out_1_d[15:0], G1_K_END, G1_K_END } ;
		end
		else if ( send_dpp_state_d == SEND_DPP_8 ) begin
			out_data_4 <= { crc_dpptx_out_1_d[7:0], G1_K_END, G1_K_END, G1_K_END } ;
		end		
		else if ( send_dpp_state_d == SEND_DPP_10 ) begin
			out_data_4 <= { G1_K_END, G1_K_END, G1_K_END, G1_K_EPF } ;
		end
		else if ( send_dpp_state_d == SEND_DPP_11 ) begin
			out_data_4 <= { G1_K_END, G1_K_END, G1_K_EPF, 8'h00 } ;
		end	
		else if ( send_dpp_state_d == SEND_DPP_12 ) begin
			out_data_4 <= { G1_K_END, G1_K_EPF, 16'h0000 } ;
		end		
		else if ( send_dpp_state_d == SEND_DPP_13 ) begin
			out_data_4 <= { G1_K_EPF, 24'h000000 } ;
		end	
		else begin
			out_data_4 <= 0 ;
		end
	end
end



// pipe send link cmd or hp  or dpp arbit 	
wire all_lcmd_empty = tx_lgood_empty && tx_lcrd_empty &&
                      tx_lup_empty && tx_lau_empty &&
                      tx_lgo_empty && tx_lpma_empty &&
                      tx_lbad_empty && tx_ltry_empty ;
wire hp_grant_ok = tx_hp_req && all_lcmd_empty &&
                   res_state == ST_RES_IDLE && !err_lbad_recv &&
                   ltssm_current_state == LT_U0 && !ltssm_enter_u0 &&
                   queue_send_u0_adv && recv_u0_adv &&
                   remote_rx_cred_count != 3'd0 ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin							
		tx_link_busy <= 0 ;		
		tx_hp_req_ack <= 0 ;
		tx_res_req_ack <= 0 ;
		tx_lcmd_req_ack <= 0 ;
		tx_sel <= 0 ;
	end
	else if ( !tx_link_busy ) begin
		if ( tx_lcmd_req  ) begin
			tx_lcmd_req_ack <= 1 ;
			tx_link_busy <= 1 ;
			tx_sel <= 0 ;
		end
		// no new header while a resend is pending, a link command is queued,
		// LTSSM is out of U0, or remote header credits are exhausted
		else if ( hp_grant_ok ) begin
			tx_hp_req_ack <= 1 ;
			tx_link_busy <= 1 ;
			tx_sel <= 1 ;
		end
		else if ( tx_res_req ) begin
			tx_res_req_ack <= 1 ;
			tx_link_busy <= 1 ;
			tx_sel <= 3 ;
		end
	end 
	else begin
		tx_lcmd_req_ack <= 0 ;
		tx_hp_req_ack <= 0 ;
		tx_res_req_ack <= 0 ;
		if ( tx_sel == 0 && send_lcmd_state == SEND_LCMD_DONE ) begin
			tx_link_busy <= 0 ;
			tx_sel <= 0 ;
			// Back-to-back hand-over: a header already waiting is granted in
			// the cycle the link command ends instead of after an idle cycle.
			// A link command still waiting keeps priority: the header is only
			// granted here when every link command queue is empty.
			if ( hp_grant_ok && !tx_hp_req_ack ) begin
				tx_hp_req_ack <= 1 ;
				tx_link_busy <= 1 ;
				tx_sel <= 1 ;
			end
		end
		else if ( tx_sel == 1 && send_hp_state == SEND_HP_DONE ) begin
			tx_link_busy <= 0 ;
			tx_sel <= 0 ; 
			if ( tx_hp_dph ) begin
				tx_sel <= 2 ;
				tx_link_busy <= 1 ;
			end
		end	
		else if ( tx_sel == 2 && send_dpp_state == SEND_DPP_DONE ) begin
			tx_link_busy <= 0  ;
			tx_sel <= 0 ;
		end	
		else if ( tx_sel == 3 && ( res_state == ST_RES_DONE || res_state == ST_RES_IDLE ) ) begin
			tx_link_busy <= 0  ;
			tx_sel <= 0 ;		
		end
	end
end

reg [31:0] out_data_4_d ;
reg [3:0] out_datak_4_d ;
reg  out_active_4_d ;


always @ ( posedge local_clk  or negedge reset_n ) begin
	if ( !reset_n ) begin
		{ outp_data , outp_datak , outp_active }  <= 0 ;
	end
	else if ( !tx_link_busy_d ) begin
		{  outp_datak , outp_active }  <= 0 ;
		outp_data <= 0 ;
	end
	else if ( tx_sel_d == 0 ) begin
		{ outp_data , outp_datak , outp_active }  <= { out_data_1_d , out_datak_1_d , out_active_1_d } ;
	end
	else if ( tx_sel_d == 1 ) begin			
		{ outp_data , outp_datak , outp_active }  <= { out_data_2_d , out_datak_2_d , out_active_2_d } ;			
	end
	else if ( tx_sel_d == 2 ) begin	
		{ outp_data , outp_datak , outp_active }  <= { out_data_4 , out_datak_4 , out_active_4 } ;		
	end
	else if ( tx_sel_d == 3 ) begin
		{ outp_data , outp_datak , outp_active }  <= { out_data_5 , out_datak_5 , out_active_5 } ;
	end
	else begin
		{  outp_datak , outp_active }  <= 0 ;
		outp_data <= 0 ;
	end
end



reg [31:0] outp_data_d ;
reg [3:0] outp_datak_d ;
reg  outp_active_d ;

always @ ( posedge local_clk   ) begin
	begin
		outp_data_d <= outp_data ;
		outp_datak_d <= outp_datak ;
		outp_active_d <= outp_active ;
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) begin
	end
	else begin
		if ( outp_data_d != out_data_4_d || outp_datak_d != out_datak_4_d || out_active_4_d != outp_active_d ) begin
			//$finish();
		end
	end

end


usb3_crc_cw
iu3ccw5 (
	.di			( crc_cw4_in ),
	.crc_out	( crc_cw4_out )
);

usb3_crc_cw
iu3ccw4 (
	.di			( crc_lcmd_in ),
	.crc_out	( crc_lcmd_out )
);

usb3_crc_hp
iu3chptx (
	.clk		( local_clk ),
	.rst		( crc_hptx_rst ),
	.crc_en		( 1'b1 ),
	.di			( crc_hptx_in ),
	.crc_out	( crc_hptx_out )
);



wire [31:0] crc_dpptx_in = swap32(buf_out_q);


	
usb3_crc_dpp32_tx
iu3cdptx32 (
	.clk		( local_clk ),
	.rst		( crc_dpptx_rst ),
	.crc_en		( 1'b1 ),
	.di			( crc_dpptx_in ),
	.lfsr_q		( crc_dpptx_q ),
	.crc_out	( crc_dpptx32_out )
);

usb3_crc_dpp24
iu3cdptx24 (
    .rst		(1'b0) ,
	.clk		(1'b0) ,
	.di			( crc_dpptx_in[23:0] ),
	.q			( crc_dpptx_q ),
	.crc_out	( crc_dpptx24_out )
);
usb3_crc_dpp16
iu3cdptx16 (
    .rst		(1'b0) ,
	.clk		(1'b0) ,
	.di			( crc_dpptx_in[15:0] ),
	.q			( crc_dpptx_q ),
	.crc_out	( crc_dpptx16_out )
);
usb3_crc_dpp8
iu3cdptx8 (
    .rst		(1'b0) ,
	.clk		(1'b0) ,
	.di			( crc_dpptx_in[7:0] ),
	.q			( crc_dpptx_q ),
	.crc_out	( crc_dpptx8_out )
);

// managing rx pipe integer
// monitor lcmd K 
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		link_cmd_det <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		link_cmd_det <= 0 ;
	end
	else if ( link_cmd_det && in_active ) begin
		link_cmd_det <= 0 ;
	end	
	else if (  ltssm_current_state == LT_U0 ) begin
		if ( g1_lcmd_sop(in_data, in_datak, in_active) ) begin
			link_cmd_det <= 1 ;
		end
	end
end
// rx lcmd
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		in_link_command_act <= 0 ;
		u0_recovery_timeout_reset_on_rx_lcmd <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		in_link_command_act <= 0 ;
		u0_recovery_timeout_reset_on_rx_lcmd <= 0 ;
	end
	else if ( link_cmd_det && in_active ) begin
		in_link_command <= {in_data[23:16], in_data[31:24], in_data[7:0], in_data[15:8]} ;
		in_link_command_act <= 1 ;
		u0_recovery_timeout_reset_on_rx_lcmd <= 1 ;
	end
	else begin
		in_link_command_act <= 0 ;
		u0_recovery_timeout_reset_on_rx_lcmd <= 0 ;
	end
end
// monitor hp k 
wire [2:0] hp_valid_k_cnt = g1_sop_count(in_data, in_datak, in_active, G1_K_SHP) ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		hp_det <= 0 ;
		crc_hprx_rst <= 0 ;
		u0_recovery_timeout_reset_on_rx_hp <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		hp_det <= 0 ;
		crc_hprx_rst <= 0 ;
		u0_recovery_timeout_reset_on_rx_hp <= 0 ;
	end
	//else if ( {in_data, in_datak,in_active} == {32'hFBFBFBF7, 4'b1111,1'b1} && ltssm_current_state == LT_U0 && !wait_retry ) begin
	else if (  hp_valid_k_cnt >= 3 && ltssm_current_state == LT_U0  && !wait_retry ) begin 
		hp_det <= 1 ;
		crc_hprx_rst <= 1 ;
		u0_recovery_timeout_reset_on_rx_hp <= 1 ; 
	end	
	else if ( hp_det && in_active )begin
		hp_det <= 0 ;		
		crc_hprx_rst <= 0 ;
		u0_recovery_timeout_reset_on_rx_hp <= 0 ;
	end
	else begin
		u0_recovery_timeout_reset_on_rx_hp <= 0 ;  
	end
end
// rx hp
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		hp1_det <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		hp1_det <= 0 ;
	end
	else if  ( hp_det && in_active && !wait_retry ) begin
		case ( rx_cred_idx ) 
		0: in_header_pkt_a0 <= swap32(in_data);
		1: in_header_pkt_b0 <= swap32(in_data);
		2: in_header_pkt_c0 <= swap32(in_data);
		3: in_header_pkt_d0 <= swap32(in_data);
		default:begin
		end
		endcase 	
		hp1_det <= 1 ;
	end
	else if (hp1_det && in_active ) begin
		hp1_det <= 0 ;
	end
end
always @ ( posedge local_clk  or negedge reset_n ) begin
	if ( !reset_n ) begin
		hp2_det <= 0 ;
	end	
	else if ( ltssm_current_state != LT_U0 ) begin
		hp2_det <= 0 ;
	end
	else if ( hp1_det && in_active && !wait_retry) begin
		case ( rx_cred_idx ) 
		0: in_header_pkt_a1 <= swap32(in_data) ;
		1: in_header_pkt_b1 <= swap32(in_data) ;
		2: in_header_pkt_c1 <= swap32(in_data) ;
		3: in_header_pkt_d1 <= swap32(in_data) ;
		default:begin
		end
		endcase 
		hp2_det <= 1 ;
	end
	else if ( hp2_det && in_active ) begin
		hp2_det <= 0 ;
	end
end
always @ ( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) begin
		hp3_det <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		hp3_det <= 0 ;
	end
	else if ( hp2_det && in_active && !wait_retry ) begin
		case ( rx_cred_idx ) 
		0: in_header_pkt_a2 <= swap32(in_data);
		1: in_header_pkt_b2 <= swap32(in_data);
		2: in_header_pkt_c2 <= swap32(in_data);
		3: in_header_pkt_d2 <= swap32(in_data);
		default:begin
		end
		endcase 
		hp3_det <= 1 ;
	end
	else if ( hp3_det && in_active )begin
		hp3_det <= 0 ;
	end
end
always @ ( posedge local_clk  or negedge reset_n ) begin
	if ( !reset_n ) begin
		in_header_act <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		in_header_act <= 0 ;
	end
	else if ( hp3_det && in_active && !wait_retry) begin
		in_header_crc <= {in_data[23:16], in_data[31:24]} ;
		in_header_cw <= {in_data[7:0], in_data[15:8]} ;
		in_header_act <= 1 ;
	end
	else begin
		in_header_act <= 0 ;
	end
end	
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		crc_hprx_in <= 0 ;
		crc_hprx_en <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		crc_hprx_en <= 0 ;
	end
	else if ( (hp_det | hp1_det | hp2_det) && in_active ) begin
		crc_hprx_in <= swap32(in_data) ;
		crc_hprx_en <= 1 ;
	end
	else begin
		crc_hprx_en <= 0 ;
	end
end

// monitor dpp k  , counting rx dpp length 
always @ ( posedge local_clk ) begin 
	{in_data_1, in_datak_1,in_active_1} <= {in_data, in_datak,in_active};
	{in_data_2, in_datak_2,in_active_2} <= {in_data_1, in_datak_1,in_active_1};
	{in_data_3, in_datak_3,in_active_3} <= {in_data_2, in_datak_2,in_active_2};
	{in_data_4, in_datak_4,in_active_4} <= {in_data_3, in_datak_3,in_active_3};
end
// monitor dpp k  , counting rx dpp length 
wire [2:0] dpp_valid_k_cnt = g1_sop_count(in_data_3, in_datak_3, in_active_3, G1_K_SDP) ;

// USB 3.2 §7.2.1.2.3 / §7.2.4.1.5 / §7.2.4.1.9 / §7.3.4.1:
// Symbol-stream DPP receiver FSM (zero fallback timeouts, zero orphan starts).
//   DPP_IDLE       : wait for accepted LP_TYPE_DP header (in_header_pkt_latch_act)
//   DPP_WAIT_START : first active word on in_data_3 must be 3-of-4 DPPSTART;
//                    any other active symbol closes the DP immediately as bad-CRC
//   DPP_START      : 1-cycle alignment bridge while dpp_det==1 (in_data_4==DPPSTART)
//   DPP_PAYLOAD    : consume payload + aligned CRC; reject EDB or any illegal K-symbol
//   DPP_WAIT_TAIL  : len[1:0]!=0 tail word holding remaining CRC bytes + first END symbols
//   DPP_WAIT_END   : validate 3-of-4 DPPEND across the 4-symbol sliding window (all len[1:0]=0..3)
localparam [2:0] DPP_IDLE       = 3'd0 ;
localparam [2:0] DPP_WAIT_START = 3'd1 ;
localparam [2:0] DPP_START      = 3'd2 ;
localparam [2:0] DPP_PAYLOAD    = 3'd3 ;
localparam [2:0] DPP_WAIT_TAIL  = 3'd4 ;
localparam [2:0] DPP_WAIT_END   = 3'd5 ;

reg [2:0]  dpp_rx_state ;
reg [15:0] dpp_cur_len_expect ;
reg [31:0] dpp_tail_data ;
reg [3:0]  dpp_tail_datak ;
reg        dpp_end_check_valid ;
reg        dpp_fail_evt ;
reg        dpp_fail_from_wait ;
reg [3:0]  dpp_fail_cause ;
reg [3:0]  dpp_fail_datak ;
reg [15:0] dpp_fail_data16 ;
reg        dpp_crc_fail_evt ;

assign dpp_act = ( dpp_rx_state == DPP_PAYLOAD ) ;

wire [2:0] edb_in4_k_cnt = g1_sop_count(in_data_4, in_datak_4, in_active_4, G1_K_EDB) ;
wire       dpp_payload_unexp_k = ( dpp_rx_state == DPP_PAYLOAD ) && in_active_4 && ( in_datak_4 != 4'b0000 ) ;
wire       dpp_tail_crc_k_err  = ( dpp_cur_len_expect[1:0] == 2'd1 ) ? in_datak_4[3] :
                                 ( dpp_cur_len_expect[1:0] == 2'd2 ) ? ( |in_datak_4[3:2] ) :
                                                                       ( |in_datak_4[3:1] ) ;

wire [31:0] dpp_end_sym_d = ( dpp_cur_len_expect[1:0] == 2'd0 ) ? in_data_4 :
                            ( dpp_cur_len_expect[1:0] == 2'd1 ) ? { dpp_tail_data[23:0], in_data_4[31:24] } :
                            ( dpp_cur_len_expect[1:0] == 2'd2 ) ? { dpp_tail_data[15:0], in_data_4[31:16] } :
                                                                  { dpp_tail_data[7:0],  in_data_4[31:8]  } ;
wire [3:0]  dpp_end_sym_k = ( dpp_cur_len_expect[1:0] == 2'd0 ) ? in_datak_4 :
                            ( dpp_cur_len_expect[1:0] == 2'd1 ) ? { dpp_tail_datak[2:0], in_datak_4[3]   } :
                            ( dpp_cur_len_expect[1:0] == 2'd2 ) ? { dpp_tail_datak[1:0], in_datak_4[3:2] } :
                                                                  { dpp_tail_datak[0],   in_datak_4[3:1] } ;
wire [2:0]  dpp_end_win_cnt = g1_sop_count(dpp_end_sym_d, dpp_end_sym_k, 1'b1, G1_K_END) ;
wire [16:0] dpp_len_next     = { 1'b0, in_dpp_length } + 17'd4 ;
wire [16:0] dpp_expect_plus4 = { 1'b0, dpp_cur_len_expect } + 17'd4 ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		dpp_rx_state        <= DPP_IDLE ;
		dpp_det             <= 0 ;
		dpp_act_mask        <= 0 ;
		prot_rx_dpp_start   <= 0 ;
		buf_in_addr_rst     <= 0 ;
		in_dpp_wasready     <= 0 ;
		in_dpp_length       <= 16'd0 ;
		dpp_cur_len_expect  <= 16'd0 ;
		dpp_tail_data       <= 32'd0 ;
		dpp_tail_datak      <= 4'd0 ;
		dpp_end_check_valid <= 0 ;
		dpp_fail_evt        <= 0 ;
		dpp_fail_from_wait  <= 0 ;
		dpp_fail_cause      <= 4'd0 ;
		dpp_fail_datak      <= 4'd0 ;
		dpp_fail_data16     <= 16'd0 ;
		err_dpp_len_mismatch <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		dpp_rx_state        <= DPP_IDLE ;
		dpp_det             <= 0 ;
		dpp_act_mask        <= 0 ;
		prot_rx_dpp_start   <= 0 ;
		buf_in_addr_rst     <= 0 ;
		dpp_end_check_valid <= 0 ;
		dpp_fail_evt        <= 0 ;
		dpp_fail_from_wait  <= 0 ;
		err_dpp_len_mismatch <= 0 ;
	end
	else begin
		dpp_det             <= 0 ;
		prot_rx_dpp_start   <= 0 ;
		buf_in_addr_rst     <= 0 ;
		dpp_end_check_valid <= 0 ;
		dpp_fail_evt        <= 0 ;
		dpp_fail_from_wait  <= 0 ;
		err_dpp_len_mismatch <= 0 ;

		case ( dpp_rx_state )
		DPP_IDLE: begin
			dpp_act_mask <= 0 ;
			if ( in_header_pkt_latch_act && ( in_header_pkt_latch[4:0] == LP_TYPE_DP ) ) begin
				dpp_rx_state <= DPP_WAIT_START ;
			end
		end

		DPP_WAIT_START: begin
			dpp_act_mask <= 0 ;
			if ( in_active_3 ) begin
				if ( dpp_valid_k_cnt >= 3 && !wait_retry ) begin
					dpp_det      <= 1 ;
					dpp_rx_state <= DPP_START ;
				end
				else begin
					dpp_rx_state         <= DPP_IDLE ;
					dpp_fail_evt         <= 1 ;
					dpp_fail_from_wait   <= 1 ;
					dpp_fail_cause       <= 4'd1 ;
					dpp_fail_datak       <= in_datak_3 ;
					dpp_fail_data16      <= in_data_3[31:16] ;
					err_dpp_len_mismatch <= 1 ;
				end
			end
		end

		DPP_START: begin
			in_dpp_wasready    <= buf_in_ready ;
			buf_in_addr_rst    <= 1 ;
			in_dpp_length      <= 16'd0 ;
			dpp_cur_len_expect <= in_dpp_length_expect ;
			// A zero-length DPP's first data-cycle word is its CRC word, not payload.
			dpp_act_mask       <= ( in_dpp_length_expect == 16'd0 ) ? 1'b1 : 1'b0 ;
			prot_rx_dpp_start  <= 1 ;
			dpp_rx_state       <= DPP_PAYLOAD ;
		end

		DPP_PAYLOAD: begin
			if ( in_active_4 ) begin
				if ( edb_in4_k_cnt >= 3 ) begin
					dpp_rx_state         <= DPP_IDLE ;
					dpp_act_mask         <= 0 ;
					dpp_fail_evt         <= 1 ;
					dpp_fail_cause       <= 4'd2 ;
					dpp_fail_datak       <= in_datak_4 ;
					dpp_fail_data16      <= in_data_4[31:16] ;
					err_dpp_len_mismatch <= 1 ;
				end
				else if ( in_datak_4 != 4'b0000 ) begin
					dpp_rx_state         <= DPP_IDLE ;
					dpp_act_mask         <= 0 ;
					dpp_fail_evt         <= 1 ;
					dpp_fail_cause       <= 4'd3 ;
					dpp_fail_datak       <= in_datak_4 ;
					dpp_fail_data16      <= in_data_4[31:16] ;
					err_dpp_len_mismatch <= 1 ;
				end
				else if ( ( in_dpp_length >= 16'd1024 && dpp_cur_len_expect > 16'd1024 ) || ( in_dpp_length >= 16'd1028 ) ) begin
					// USB 3.2 Table 10-19 sDataSymbolsBabble (1024 B max payload + 4 B CRC-32 = 1028 sym)
					dpp_rx_state         <= DPP_IDLE ;
					dpp_act_mask         <= 0 ;
					dpp_fail_evt         <= 1 ;
					dpp_fail_cause       <= 4'd6 ;
					dpp_fail_datak       <= in_datak_4 ;
					dpp_fail_data16      <= in_data_4[31:16] ;
					err_dpp_len_mismatch <= 1 ;
				end
				else begin
					in_dpp_length <= in_dpp_length + 16'd4 ;
					if ( dpp_len_next >= { 1'b0, dpp_cur_len_expect } )
						dpp_act_mask <= 1 ;
					else
						dpp_act_mask <= 0 ;

					if ( dpp_cur_len_expect == 16'd0 ) begin
						dpp_rx_state <= DPP_WAIT_END ;
					end
					else if ( dpp_cur_len_expect[1:0] != 2'b00 && ( dpp_len_next >= { 1'b0, dpp_cur_len_expect } ) ) begin
						dpp_rx_state <= DPP_WAIT_TAIL ;
					end
					else if ( dpp_cur_len_expect[1:0] == 2'b00 && ( dpp_len_next >= dpp_expect_plus4 ) ) begin
						dpp_rx_state <= DPP_WAIT_END ;
					end
				end
			end
		end

		DPP_WAIT_TAIL: begin
			dpp_act_mask <= 0 ;
			if ( in_active_4 ) begin
				if ( edb_in4_k_cnt >= 3 || dpp_tail_crc_k_err ) begin
					dpp_rx_state         <= DPP_IDLE ;
					dpp_fail_evt         <= 1 ;
					dpp_fail_cause       <= 4'd4 ;
					dpp_fail_datak       <= in_datak_4 ;
					dpp_fail_data16      <= in_data_4[31:16] ;
					err_dpp_len_mismatch <= 1 ;
				end
				else begin
					dpp_tail_data  <= in_data_4 ;
					dpp_tail_datak <= in_datak_4 ;
					dpp_rx_state   <= DPP_WAIT_END ;
				end
			end
		end

		DPP_WAIT_END: begin
			dpp_act_mask <= 0 ;
			if ( in_active_4 ) begin
				if ( dpp_end_win_cnt >= 3 ) begin
					dpp_end_check_valid <= 1 ;
					dpp_rx_state        <= DPP_IDLE ;
				end
				else begin
					dpp_rx_state         <= DPP_IDLE ;
					dpp_fail_evt         <= 1 ;
					dpp_fail_cause       <= 4'd5 ;
					dpp_fail_datak       <= in_datak_4 ;
					dpp_fail_data16      <= in_data_4[31:16] ;
					err_dpp_len_mismatch <= 1 ;
				end
			end
		end

		default: begin
			dpp_rx_state <= DPP_IDLE ;
			dpp_act_mask <= 0 ;
		end
		endcase
	end
end

// rx dpp payload & CRC-32 feed
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		buf_in_wren <= 0 ;
		crc_dpprx_en <= 0 ;
		buf_in_addr <= -1 ;
	end
	else if ( ltssm_current_state == LT_U0 && dpp_rx_state == DPP_START ) begin
		// Preset buf_in_addr to -1 on DPP_START so the first active payload word
		// increments to 0 even across arbitrary SKP bubbles (in_active_4 == 0).
		buf_in_addr  <= 10'h3FF ;
		buf_in_wren  <= 0 ;
		crc_dpprx_en <= 0 ;
	end
	else if ( ltssm_current_state == LT_U0 && dpp_act && in_active_4 && !dpp_payload_unexp_k ) begin
		if ( !dpp_act_mask && ( in_dpp_length < 16'd1024 ) ) begin
			buf_in_data <= in_data_4 ;
			buf_in_wren <= in_dpp_wasready ;
			buf_in_addr <= buf_in_addr + 1 ;
		end
		else begin
			buf_in_wren <= 0 ;
		end

		crc_dpprx_in <= swap32(in_data_4) ;
		crc_dpprx_en <= 1 ;
	end
	else begin
		crc_dpprx_en <= 0 ;
		buf_in_wren <= 0 ;
	end
end

always @ ( posedge local_clk ) begin
	if ( dpp_rx_state == DPP_WAIT_TAIL && in_active_4 ) begin
		// leftover crc bytes for non-DWORD-aligned DPP
		swap32_in <= swap32(in_data_4) ;
	end
end

// evaluate rx dpp CRC-32 on verified DPPEND or abort immediately on framing/K error
wire dpp_crc_match = ( dpp_cur_len_expect[1:0] == 2'd0 ) ? ( crc_dpprx32_out == 32'h2144DF1C ) :
                     ( dpp_cur_len_expect[1:0] == 2'd1 ) ? ( crc_dpprx8_out  == 32'h2144DF1C ) :
                     ( dpp_cur_len_expect[1:0] == 2'd2 ) ? ( crc_dpprx16_out == 32'h2144DF1C ) :
                                                           ( crc_dpprx24_out == 32'h2144DF1C ) ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		rx_dpp_done          <= 0 ;
		dpp_crc_good         <= 0 ;
		prot_in_dpp_wasready <= 0 ;
		dpp_crc_fail_evt     <= 0 ;
	end
	else if ( ltssm_current_state != LT_U0 ) begin
		rx_dpp_done      <= 0 ;
		dpp_crc_good     <= 0 ;
		dpp_crc_fail_evt <= 0 ;
	end
	else if ( dpp_fail_evt ) begin
		rx_dpp_done          <= 1 ;
		dpp_crc_good         <= 0 ;
		prot_in_dpp_wasready <= dpp_fail_from_wait ? buf_in_ready : in_dpp_wasready ;
		dpp_crc_fail_evt     <= 0 ;
	end
	else if ( dpp_end_check_valid ) begin
		rx_dpp_done          <= 1 ;
		dpp_crc_good         <= dpp_crc_match ;
		prot_in_dpp_wasready <= in_dpp_wasready ;
		dpp_crc_fail_evt     <= !dpp_crc_match ;
	end
	else begin
		rx_dpp_done      <= 0 ;
		dpp_crc_fail_evt <= 0 ;
	end
end
// commit rx dpp
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		prot_rx_dpp_done <= 0 ;
		prot_rx_dpp_crcgood <= 0 ;
		buf_in_commit <= 0 ;
		crc_dpprx_rst <= 1 ;
	end
	else if ( ltssm_state != LT_U0 || ltssm_current_state != LT_U0 ) begin
		prot_rx_dpp_done <= 0 ;
		prot_rx_dpp_crcgood <= 0 ;
		buf_in_commit <= 0 ;
		crc_dpprx_rst <= 1 ;
	end
	else if ( rx_dpp_done ) begin
		prot_rx_dpp_done <= 1 ;
		if ( dpp_crc_good ) begin
			prot_rx_dpp_crcgood <= 1 ;
		end
		else begin
			prot_rx_dpp_crcgood <= 0 ;
		end
		
		buf_in_commit <= in_dpp_wasready && dpp_crc_good ;
		buf_in_commit_len <= dpp_cur_len_expect ;		

		crc_dpprx_rst <= 1 ;
	end
	else begin	
		buf_in_commit <= 0 ;
		prot_rx_dpp_done <= 0 ;
		crc_dpprx_rst <= 0 ;
	end	
end
usb3_crc_hp
iu3chprx (
	.clk		( local_clk ),
	.rst		( crc_hprx_rst ),
	.crc_en		( crc_hprx_en ),
	.di			( crc_hprx_in ),
	.crc_out	( crc_hprx_out )
);

usb3_crc_cw
iu3ccw3 (
	.di			( in_header_cw[10:0] ),
	.crc_out	( crc_cw3_out )
);

usb3_crc_dpp32_rx
iu3cdprx32 (
	.clk		( local_clk ),
	.rst		( crc_dpprx_rst ),
	.crc_en		( crc_dpprx_en ),
	.di			( crc_dpprx_in ),
	.lfsr_q		( crc_dpprx_q ),
	.crc_out	( crc_dpprx32_out )
);

usb3_crc_dpp24
iu3cdprx24 (
	.rst(1'b0),
	.clk(1'b0),
	.di			( swap32_in[23:0] ),
	.q			( crc_dpprx_q ),
	.crc_out	( crc_dpprx24_out )
);

usb3_crc_dpp16
iu3cdprx16 (
	.rst(1'b0),
	.clk(1'b0),
	.di			( swap32_in[15:0] ),
	.q			( crc_dpprx_q ),
	.crc_out	( crc_dpprx16_out )
);

usb3_crc_dpp8
iu3cdprx8 (
	.rst(1'b0),
	.clk(1'b0),
	.di			( swap32_in[7:0] ),
	.q			( crc_dpprx_q ),
	.crc_out	( crc_dpprx8_out )
);

// managing rx link cmd , rx header 
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		in_link_command_good <= 0 ;
		in_link_command_crc_good <= 0 ;
	end
	else if ( in_link_command_act ) begin
		if(	in_link_command[10:0] == in_link_command[26:16] ) begin		
			in_link_command_good <= 1 ; 
		end			
		if ( crc_cw1_out == in_link_command[31:27] && crc_cw2_out == in_link_command[15:11] ) begin
			in_link_command_crc_good <= 1 ;
		end
	end
	else begin
		in_link_command_good <= 0 ;
		in_link_command_crc_good <= 0 ;
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		in_link_command_latch_act <= 0 ;
	end
	else if ( in_link_command_good && in_link_command_crc_good ) begin
		in_link_command_latch <= in_link_command[10:0] ;
		in_link_command_latch_act <= 1 ;		
	end
	else begin
		in_link_command_latch_act <= 0 ;
	end
end		
always @ ( posedge local_clk  or negedge reset_n ) begin
	if ( !reset_n ) begin
		rx_lpma_act <= 0 ;
		tx_lau_act <= 0 ;
		tx_lxu_act <= 0 ;
		tx_hdr_seq_num_adv <= 0 ;
		rx_lau_act <= 0 ;
		rx_retry <= 0 ;
	end
	else if ( ltssm_enter_u0 ) begin
		recv_u0_adv <= 0 ;
		u0_adv_got_lgood <= 0 ;
		u0_adv_lcrd_idx <= 2'd0 ;
		err_lgood_order <= 0 ;
		err_lcrd_mismatch <= 0 ;
		if ( ltssm_last_state == LT_POLLING_IDLE || ltssm_last_state == LT_HOTRESET_EXIT ) begin
			ack_tx_hdr_seq_num <= 0 ;
		end
		tx_cred_idx <= 0 ;
		tx_lau_act <= 0 ; 
		tx_lxu_act <= 0 ;
		err_lbad_recv <= 0 ;
		rx_lpma_act <= 0 ;
	end
	else if ( ltssm_exit_u0 ) begin
		err_lgood_order <= 0 ;
		err_lcrd_mismatch <= 0 ;
	end
	else if ( in_link_command_latch_act ) begin 
		if ( recv_u0_adv ) begin
			if (in_link_command_latch[10:3] == LCMD_LGOOD_0[10:3]  ) begin
				if(ack_tx_hdr_seq_num != in_link_command_latch[2:0]) begin
					// out of order
					err_lgood_order <= 1;
				end
				else begin
					ack_tx_hdr_seq_num <= ack_tx_hdr_seq_num + 1 ;
					pending_hp_timer_reset_on_rx_lgood <= 1 ;
				end
			end
			else if( in_link_command_latch[10:2] == LCMD_LCRD_A[10:2] ) begin
				// USB 3.2 §7.2.4.1.2 / §7.2.4.1.11 / §7.3.5: LCRD_x shall be
				// received in strict A->B->C->D rotating order (tx_cred_idx)
				// and never exceed 4 remote credits; mismatch triggers Recovery.
				if ( remote_rx_cred_count > 3 || in_link_command_latch[1:0] != tx_cred_idx ) begin
					err_lcrd_mismatch <= 1 ;
				end
				else begin
					tx_cred_idx <= tx_cred_idx + 1 ;
					remote_rx_cred_count_inc <= 1 ;
					credit_hp_timer_reset_on_rx_lcrd <= 1 ;
				end
			end
			else if ( in_link_command_latch [10:2] == LCMD_LGO_U1[10:2] ) begin
				if ( tx_lgood_empty && tx_lcrd_empty && in_link_command_latch[1:0] == 2'b11 ) begin
					tx_lau_act <= 1 ;
				end 
				else begin
					tx_lxu_act <= 1 ;
				end
				lgo_latch <= in_link_command_latch[1:0] ;				
			end
			else if ( in_link_command_latch[10:0] == LCMD_LPMA ) begin
				rx_lpma_act <= 1 ;
			end
			else if ( in_link_command_latch[10:0] == LCMD_LAU ) begin
				rx_lau_act <= 1 ;
			end
			else if ( in_link_command_latch [10:0] == LCMD_LBAD ) begin
				err_lbad_recv <= 1 ;
			end
			else if ( in_link_command_latch [10:0] == LCMD_LRTY ) begin
				rx_retry <= 1 ;
			end
		end
		else begin
			// USB 3.2 §7.2.4.1.2 / §7.3.5: Link Initialization completes on the
			// receive side once LGOOD_n and at least LCRD_A are received in
			// order (regardless of local TX queue_send_u0_adv); subsequent
			// LCRD_B/C/D and normal link commands are handled in recv_u0_adv=1.
			case ( in_link_command_latch[10:0] ) 
			LCMD_LGOOD_0: begin if ( u0_adv_got_lgood ) err_lgood_order <= 1 ; else begin tx_hdr_seq_num_adv <= 1; ack_tx_hdr_seq_num <= 1 ; u0_adv_got_lgood <= 1 ; pending_hp_timer_reset_on_rx_lgood <= 1 ; end end
			LCMD_LGOOD_1: begin if ( u0_adv_got_lgood ) err_lgood_order <= 1 ; else begin tx_hdr_seq_num_adv <= 1; ack_tx_hdr_seq_num <= 2 ; u0_adv_got_lgood <= 1 ; pending_hp_timer_reset_on_rx_lgood <= 1 ; end end
			LCMD_LGOOD_2: begin if ( u0_adv_got_lgood ) err_lgood_order <= 1 ; else begin tx_hdr_seq_num_adv <= 1; ack_tx_hdr_seq_num <= 3 ; u0_adv_got_lgood <= 1 ; pending_hp_timer_reset_on_rx_lgood <= 1 ; end end
			LCMD_LGOOD_3: begin if ( u0_adv_got_lgood ) err_lgood_order <= 1 ; else begin tx_hdr_seq_num_adv <= 1; ack_tx_hdr_seq_num <= 4 ; u0_adv_got_lgood <= 1 ; pending_hp_timer_reset_on_rx_lgood <= 1 ; end end
			LCMD_LGOOD_4: begin if ( u0_adv_got_lgood ) err_lgood_order <= 1 ; else begin tx_hdr_seq_num_adv <= 1; ack_tx_hdr_seq_num <= 5 ; u0_adv_got_lgood <= 1 ; pending_hp_timer_reset_on_rx_lgood <= 1 ; end end
			LCMD_LGOOD_5: begin if ( u0_adv_got_lgood ) err_lgood_order <= 1 ; else begin tx_hdr_seq_num_adv <= 1; ack_tx_hdr_seq_num <= 6 ; u0_adv_got_lgood <= 1 ; pending_hp_timer_reset_on_rx_lgood <= 1 ; end end
			LCMD_LGOOD_6: begin if ( u0_adv_got_lgood ) err_lgood_order <= 1 ; else begin tx_hdr_seq_num_adv <= 1; ack_tx_hdr_seq_num <= 7 ; u0_adv_got_lgood <= 1 ; pending_hp_timer_reset_on_rx_lgood <= 1 ; end end
			LCMD_LGOOD_7: begin if ( u0_adv_got_lgood ) err_lgood_order <= 1 ; else begin tx_hdr_seq_num_adv <= 1; ack_tx_hdr_seq_num <= 0 ; u0_adv_got_lgood <= 1 ; pending_hp_timer_reset_on_rx_lgood <= 1 ; end end
			
			LCMD_LCRD_A : begin
				if ( u0_adv_got_lgood ) begin
					remote_rx_cred_count_inc <= 1 ;
					tx_cred_idx <= 2'd1 ;
					credit_hp_timer_reset_on_rx_lcrd <= 1 ;
					recv_u0_adv <= 1 ;
				end
				else begin
					err_lcrd_mismatch <= 1 ;
				end
			end
			LCMD_LCRD_B,
			LCMD_LCRD_C,
			LCMD_LCRD_D : begin
				err_lcrd_mismatch <= 1 ;
			end
			default:begin
			end
			endcase 
		end			
	end
	else begin
		remote_rx_cred_count_inc <= 0 ;
		tx_lau_act <= 0 ;
		tx_lxu_act <= 0 ;
		pending_hp_timer_reset_on_rx_lgood <= 0 ;
		credit_hp_timer_reset_on_rx_lcrd <= 0 ;
		rx_lpma_act <= 0 ;
		tx_hdr_seq_num_adv <= 0 ;
		rx_lau_act <= 0 ;
		rx_retry <= 0 ;
		err_lbad_recv <= 0 ;
		err_lgood_order <= 0 ;
		err_lcrd_mismatch <= 0 ;
	end
end
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		hp_crc_good <= 0 ;
		tx_lgood_on_rx_valid_header <= 0 ;
		local_rx_cred_count_dec <= 0 ;
		err_lbad <= 0 ;
		rx_hdr_seq_num <= 0 ;
	end
	else if ( ltssm_enter_u0 ) begin
		rx_cred_idx <= 0 ;
		err_hp_seq <= 0 ;
		hp_crc_good <= 0 ;
		tx_lgood_on_rx_valid_header <= 0 ;
		local_rx_cred_count_dec <= 0 ;
		err_lbad <= 0 ;
		if ( ltssm_last_state == LT_POLLING_IDLE || ltssm_last_state == LT_HOTRESET_EXIT ) begin
			rx_hdr_seq_num <= 0 ;
		end
	end
	else if ( ltssm_exit_u0 ) begin
		err_hp_seq <= 0 ;
		err_lbad <= 0 ;
		hp_crc_good <= 0 ;
		tx_lgood_on_rx_valid_header <= 0 ;
		local_rx_cred_count_dec <= 0 ;
	end
	else if ( in_header_act && !wait_retry && ltssm_current_state == LT_U0 ) begin
		if ( crc_hprx_out == in_header_crc && crc_cw3_out == in_header_cw[15:11] ) begin
			if( in_header_cw[2:0] == rx_hdr_seq_num && local_rx_cred_count > 0) begin
				// header seq num matches what we expect
				hp_crc_good <= 1 ;

				tx_lgood_on_rx_valid_header <= 1 ;

				rx_cred_idx <= rx_cred_idx + 1 ;
				rx_cred_idx_latch <= rx_cred_idx ;

				local_rx_cred_count_dec <= 1 ;

				rx_hdr_seq_num <= rx_hdr_seq_num + 1 ;

			end
			else begin
				// USB 3.2 §7.2.4.1.5 / §7.3.4.3: any CRC-valid Header Packet
				// with HSeq != rx_hdr_seq_num (regardless of DL bit) is a
				// Header Sequence Number Error and transitions to Recovery.
				err_hp_seq <= 1;
			end
		end
		else begin
			err_lbad <= 1;
		end
	end
	else begin
		hp_crc_good <= 0 ;
		tx_lgood_on_rx_valid_header <= 0 ;
		local_rx_cred_count_dec <= 0 ;
		err_lbad <= 0 ;
		err_hp_seq <= 0 ;
	end
end



always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		bad_hp_recv_cnt <= 0 ;
	end
	else if ( ltssm_enter_u0 )begin
		bad_hp_recv_cnt <= 0 ;
	end
	else if ( err_lbad ) begin
		bad_hp_recv_cnt <= bad_hp_recv_cnt + 1 ;
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		bad_hp_recv_3_times <= 0 ;
		bad_hp_recv_2_times <= 0 ;
	end
	else if ( ltssm_exit_u0 )begin
		bad_hp_recv_3_times <= 0 ;
		bad_hp_recv_2_times <= 0 ;
	end
	else if ( err_lbad ) begin
		if ( bad_hp_recv_cnt + 1 == 2 ) begin
			bad_hp_recv_2_times <= 1 ;
		end
		else if ( bad_hp_recv_cnt + 1 == 3 ) begin
			bad_hp_recv_3_times <= 1 ;
		end
	end
end
	



always @ ( posedge local_clk  ) begin
	if ( hp_crc_good ) begin
		in_header_pkt_latch_act <= 1 ;
		if ( rx_cred_idx_latch == 0 ) begin
			in_header_pkt_latch <= {in_header_pkt_a2,in_header_pkt_a1,in_header_pkt_a0}; 
		end
		else if ( rx_cred_idx_latch == 1 ) begin
			in_header_pkt_latch <= {in_header_pkt_b2,in_header_pkt_b1,in_header_pkt_b0};
		end
		else if ( rx_cred_idx_latch == 2 ) begin
			in_header_pkt_latch <= {in_header_pkt_c2,in_header_pkt_c1,in_header_pkt_c0};
		end					
		else if ( rx_cred_idx_latch == 3 ) begin
			in_header_pkt_latch <= {in_header_pkt_d2,in_header_pkt_d1,in_header_pkt_d0};
		end		
	end
	else begin
		in_header_pkt_latch_act <= 0 ;
	end
end

// Shift-add replacement for U2 inactivity timeout (125 MHz: 256 us = 32000 = 125*256),
// avoiding a dedicated DSP48 slice.
wire [7:0] u2_inact_cnt = in_header_pkt_latch[16:9];
wire [14:0] u2_inact_x125 = {u2_inact_cnt, 7'd0} - {5'd0, u2_inact_cnt, 2'd0} + {7'd0, u2_inact_cnt};
(* use_dsp = "no" *) wire [25:0] u2_inact_timeout_calc =
    (T_U2INACT_UNIT == 26'd32000) ? {3'd0, u2_inact_x125, 8'd0}
                                  : (u2_inact_cnt * T_U2INACT_UNIT);

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		tx_lcrd_on_parsed_header <= 0 ;
		prot_rx_tp <= 0 ;
		prot_rx_dph <= 0 ;
		force_LinkPM_accept <= 0 ;
		u2_inact_timeout_set <= 0 ;
		itp_received <= 0 ;
	end
	//else if ( ltssm_enter_u0 ) begin
	else if ( ltssm_enter_u0 && ltssm_enter_u0_by_polling) begin
		send_port_cfg_resp <= 0 ;
		recv_port_cmdcfg <= 0 ;
	end
	else if ( in_header_pkt_latch_act  ) begin		
		tx_lcrd_on_parsed_header <= 1 ;			
		if ( in_header_pkt_latch[4:0] == LP_TYPE_LMP ) begin
			if ( in_header_pkt_latch [8:5] == LP_LMP_SUB_SETLINK ) begin
				force_LinkPM_accept <= in_header_pkt_latch[10] ;
			end
			else if ( in_header_pkt_latch [8:5] == LP_LMP_SUB_U2INACT ) begin
				T_PORT_U2_TIMEOUT <= u2_inact_timeout_calc ;
				u2_inact_timeout_set <= 1 ;
			end
			else if ( in_header_pkt_latch [8:5] == LP_LMP_SUB_VENDTEST) begin
			end
			else if ( in_header_pkt_latch [8:5] == LP_LMP_SUB_PORTCAP ) begin
				recv_port_cmdcfg[1] <= 1'b1; 
			end
			else if ( in_header_pkt_latch [8:5] == LP_LMP_SUB_PORTCFG ) begin
				//send_port_cfg_resp <= 1;
				send_port_cfg_resp <= (recv_port_cmdcfg[1]) ? 1 : 0 ;
				recv_port_cmdcfg[0] <= 1'b1;					
			end	
			else if ( in_header_pkt_latch [8:5] == LP_LMP_SUB_PORTCFGRSP ) begin					
			end						
		end
		else if ( in_header_pkt_latch[4:0] == LP_TYPE_TP ) begin
			prot_rx_tp <= 1;
			prot_rx_tp_hosterr	<= in_header_pkt_latch[(15+32)];
			prot_rx_tp_retry	<= in_header_pkt_latch[( 6+32)];
			prot_rx_tp_d   	<= in_header_pkt_latch[( 7+32)];
			prot_rx_tp_pktpend	<= in_header_pkt_latch[(27+64)];
			prot_rx_tp_subtype	<= in_header_pkt_latch[( 3+32):( 0+32)];
			prot_rx_tp_endp		<= in_header_pkt_latch[(11+32):( 8+32)];
			prot_rx_tp_nump		<= in_header_pkt_latch[(20+32):(16+32)];
			prot_rx_tp_seq		<= in_header_pkt_latch[(25+32):(21+32)];
			prot_rx_tp_stream	<= in_header_pkt_latch[79:64];						
		end
		else if ( in_header_pkt_latch[4:0] == LP_TYPE_DP  ) begin
			in_dpp_length_expect	<= in_header_pkt_latch[(31+32):(16+32)];
			// pass the Data Packet Header info onto protocol layer
			prot_rx_dph <= 1;
			prot_rx_dph_eob		<= in_header_pkt_latch[( 6+32)];
			prot_rx_dph_setup	<= in_header_pkt_latch[(15+32)];
			prot_rx_dph_pktpend	<= in_header_pkt_latch[(27+64)];
			prot_rx_dph_endp	<= in_header_pkt_latch[(11+32):( 8+32)];
			prot_rx_dph_seq		<= in_header_pkt_latch[( 4+32):( 0+32)];
			prot_rx_dph_len		<= in_header_pkt_latch[(31+32):(16+32)];			
		end
		else if ( in_header_pkt_latch[4:0]  == LP_TYPE_ITP ) begin
			itp_value <= in_header_pkt_latch[31:5];	
			itp_received <= 1 ;
		end
	end
	else begin
		prot_rx_tp <= 0 ;
		prot_rx_dph <= 0 ;
		tx_lcrd_on_parsed_header <= 0 ;	
		itp_received <= 0 ;
		u2_inact_timeout_set <= 0 ;
	end
end	

usb3_crc_cw iu3ccw1 (
	.di			( in_link_command[26:16] ),
	.crc_out	( crc_cw1_out )
);

usb3_crc_cw
iu3ccw2 (
	.di			( in_link_command[10:0] ),
	.crc_out	( crc_cw2_out )
);
// managing local / remote rx credit count 
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		remote_rx_cred_count <= 0 ;
	end
	else begin
		if ( ltssm_enter_u0 ) begin
			remote_rx_cred_count <= 0 ;
		end
		else if ( remote_rx_cred_count_inc && (remote_rx_cred_count_dec || res_cred_dec) )begin
			remote_rx_cred_count <= remote_rx_cred_count ;
		end
		else if ( remote_rx_cred_count_inc && !(remote_rx_cred_count_dec || res_cred_dec) ) begin
			remote_rx_cred_count <= remote_rx_cred_count + 1  ;
		end
		else if ( !remote_rx_cred_count_inc && (remote_rx_cred_count_dec || res_cred_dec) ) begin
			remote_rx_cred_count <= remote_rx_cred_count - 1  ; 
		end
	
	end

end
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		local_rx_cred_count <= 4 ;
	end
	else begin
		if ( ltssm_enter_u0 ) begin
			local_rx_cred_count <= 4 ;
		end
		else if ( local_rx_cred_count_inc && local_rx_cred_count_dec ) begin
			local_rx_cred_count <= local_rx_cred_count ;
		end	
		else if ( local_rx_cred_count_inc && !local_rx_cred_count_dec ) begin
			local_rx_cred_count <= local_rx_cred_count + 1 ;
		end
		else if ( !local_rx_cred_count_inc && local_rx_cred_count_dec ) begin
			local_rx_cred_count <= local_rx_cred_count - 1  ;
		end
		
	end
end
// USB 3.2 §7.2.4.1.13: stop PENDING_HP_TIMER on LBAD until the oldest unacked
// Header Packet has been retransmitted (ST_RES_DONE of an LBAD-triggered resend)
// or the resend path finds unacked_hp==0, then restart PENDING_HP_TIMER from 0.
// (Driven alongside the resend FSM below once res_wait_ltry / unacked_hp are declared.)
reg res_from_recovery ;
reg res_restart_pending ;
reg lbad_timer_stop ;

//  managing timers 
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		pending_hp_timer_act <= 0 ;
		pending_hp_timer_rst <= 1 ;
		
		credit_hp_timer_act <= 0 ;
		credit_hp_timer_rst <= 1 ;
		
		u0_recovery_timeout_act <= 0 ;
		u0_recovery_timeout_rst <= 1 ;
		
		port_config_timeout_act <= 0 ;
		port_config_timeout_rst <= 1 ;

		pm_entry_timer_act <= 0 ;
		pm_entry_timer_rst <= 1 ;
		
		u0l_timeout_act <= 0 ;
		u0l_timeout_rst <= 1 ;

		u2_timeout_act <= 0 ;
		u2_timeout_rst <= 1 ;
		
	end
	else begin

		//PENDING_HP_TIMER
		//active in u0 (runs during U0 entry until partner LGOOD_n adv per §7.5.6.2,
		//and whenever unacked HPs exist; stopped on LBAD until oldest HP retransmitted)
		if ( ltssm_current_state != LT_U0 ) begin
			pending_hp_timer_act <= 0 ;
			pending_hp_timer_rst <= 1 ;
		end
		else begin
			pending_hp_timer_act <= 1 ;
			if ( pending_hp_timer_reset_on_rx_lgood ) begin
				pending_hp_timer_rst <= 1 ;
			end
			else if ( err_lbad_recv || lbad_timer_stop ) begin
				pending_hp_timer_rst <= 1 ;
			end
			else if ( u0_adv_got_lgood && ( tx_hdr_seq_num == ack_tx_hdr_seq_num ) ) begin
				pending_hp_timer_rst <= 1 ;
			end
			else begin
				pending_hp_timer_rst <= 0 ;
			end
		end

		// CREDIT_HP_TIMER
		// active when in U0 and remote_rx_cred_count < 4 ;
		// reset when remote_rx_cred_count = 4 ;
		// reset when LCRD_x received ;
		if ( ltssm_current_state != LT_U0 ) begin
			credit_hp_timer_act <= 0 ;
			credit_hp_timer_rst <= 1 ;
		end
		else begin
			credit_hp_timer_act <= 1 ;
			if ( remote_rx_cred_count == 4 ) begin
				credit_hp_timer_rst <= 1 ;
			end
			else if ( credit_hp_timer_reset_on_rx_lcrd ) begin
				credit_hp_timer_rst <= 1; 
			end
			else begin
				credit_hp_timer_rst <= 0 ;
			end
		end

		// PM_ENTRY_TIMER
		// active when LAU sent
		if ( ltssm_current_state != LT_U0 ) begin
			pm_entry_timer_act <= 0 ;
			pm_entry_timer_rst <= 1 ;
		end
		else begin
			if ( tx_lau_act ) begin
				pm_entry_timer_act <= 1 ;
				pm_entry_timer_rst <= 0 ;
			end
		end


		if ( ltssm_current_state != LT_U0 ) begin
			u0_recovery_timeout_act <= 0 ;
			u0_recovery_timeout_rst <= 1 ;
		end
		else begin
			u0_recovery_timeout_act <= 1 ;
			if ( u0_recovery_timeout_reset_on_rx_lcmd ||
				 u0_recovery_timeout_reset_on_rx_hp
				) begin
				u0_recovery_timeout_rst <= 1 ;
			end
			else begin
				u0_recovery_timeout_rst <= 0 ;
			end
		end
		
		if ( ltssm_current_state == LT_U1 && T_PORT_U2_TIMEOUT!= 0 ) begin
			u2_timeout_act <= 1 ;
		end
		else begin
			u2_timeout_act <= 0 ;
		end
 	
		if ( ltssm_current_state != LT_U0 ) begin
			port_config_timeout_act <= 0 ;
		end
		else begin
			port_config_timeout_act <= 1 ; 
			if ( recv_port_cmdcfg == 2'b11  ) begin
				port_config_timeout_rst <= 1 ;
			end
			else begin
				port_config_timeout_rst <= 0 ;
			end
		end
	
		if ( ltssm_current_state != LT_U0 ) begin
			u0l_timeout_act <= 0 ;
			u0l_timeout_rst <= 1 ;
		end
		else begin
			u0l_timeout_act <= 1 ;
			if ( tx_link_busy ) begin
				u0l_timeout_rst <= 1 ;
			end
			else begin
				u0l_timeout_rst <= 0 ;
			end
		end
		
		
	
	end
end

reg u0_recovery_timeout_flag ;
reg credit_hp_timer_flag ;
reg pending_hp_timer_flag ;

always @ ( posedge local_clk or negedge reset_n  ) begin
	if ( !reset_n ) begin
		pending_hp_timer <= 0 ;
		credit_hp_timer <= 0 ;
		u0_recovery_timeout <= 0 ;
		port_config_timeout <= 0 ;
		ltssm_go_disabled <= 0 ;
		pm_entry_timer_expires <= 0 ;
	end
	else begin
		if ( pending_hp_timer_act ) begin
			if ( pending_hp_timer_rst || err_lbad_recv || lbad_timer_stop || pending_hp_timer_reset_on_rx_lgood ) begin
				pending_hp_timer <= 0 ;
				pending_hp_timer_flag <= 0 ;
			end
			else if ( pending_hp_timer == T_PENDING_HP ) begin
				pending_hp_timer <= T_PENDING_HP ;
				pending_hp_timer_flag <= 1 ;
			end
			else begin
				pending_hp_timer <= pending_hp_timer + 1 ;
			end
		end
		else begin
			pending_hp_timer <= 0 ;
			pending_hp_timer_flag <= 0 ;
		end

		if ( credit_hp_timer_act ) begin
			credit_hp_timer <= credit_hp_timer + 1 ;
			if ( credit_hp_timer_rst ) begin
				credit_hp_timer <= 0 ;
			end
			else if ( credit_hp_timer == T_CREDIT_HP ) begin
				credit_hp_timer <= T_CREDIT_HP ;
				credit_hp_timer_flag <= 1 ;
			end
		end
		else begin
			credit_hp_timer <= 0 ;
			credit_hp_timer_flag <= 0 ;
		end
		
		if ( u0_recovery_timeout_act ) begin
			u0_recovery_timeout <= u0_recovery_timeout + 1 ;
			if ( u0_recovery_timeout_rst ) begin
				u0_recovery_timeout <= 0 ;
			end
			else if ( u0_recovery_timeout == T_U0_RECOVERY ) begin
				u0_recovery_timeout <= T_U0_RECOVERY ;
				u0_recovery_timeout_flag <= 1 ;
			end
		end
		else begin
			u0_recovery_timeout <= 0 ;
			u0_recovery_timeout_flag <= 0 ;
		end

		if ( pm_entry_timer_act ) begin
			pm_entry_timer <= pm_entry_timer + 1 ;
			if ( pm_entry_timer_rst ) begin
				pm_entry_timer <= 0 ;
				pm_entry_timer_expires <= 0 ; 
			end
			else if ( pm_entry_timer == T_PM_ENTRY ) begin
				pm_entry_timer <= T_PM_ENTRY ;
				pm_entry_timer_expires <= 1 ;
			end
		end
      else begin
         pm_entry_timer <= 0 ;
         pm_entry_timer_expires <= 0 ;
      end
		
		if ( u2_timeout_act ) begin
			u2_timeout <= u2_timeout + 1 ;
			if ( u2_timeout == T_PORT_U2_TIMEOUT ) begin
				u2_timeout <= T_PORT_U2_TIMEOUT ;
				ltssm_go_u2 <= 1 ;
			end
			else begin
				ltssm_go_u2 <=  0 ;		
			end
		end
		else begin
			u2_timeout <= 0 ;
			ltssm_go_u2 <= 0 ;
		end
		

		
		if ( port_config_timeout_act ) begin
			port_config_timeout <= port_config_timeout + 1 ;
			if ( port_config_timeout_rst ) begin
				port_config_timeout <= 0 ;
			end
			else if ( port_config_timeout == T_PORT_CONFIG ) begin
				port_config_timeout <= T_PORT_CONFIG ;
				ltssm_go_disabled <= 1 ;
			end
		end	
		else begin
			port_config_timeout <= 0 ;
			ltssm_go_disabled <= 0 ;
		end
	end
end



always @ ( posedge local_clk or negedge reset_n  ) begin
	if ( !reset_n ) begin
		tx_lup_act <= 0 ;
	end
	else begin	
		if ( u0l_timeout_act ) begin
			u0l_timeout <= u0l_timeout + 1 ;
			if ( u0l_timeout_rst ) begin
				u0l_timeout <= 0 ;
			end
			else if ( u0l_timeout == T_U0L_TIMEOUT ) begin
				u0l_timeout <= 0 ;
				tx_lup_act <= 1 ;
			end
			else begin
				tx_lup_act <=  0;				
			end
		end
		else begin
			u0l_timeout <= 0 ;
		end
	end
end



always @ ( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) begin
		ltssm_go_u2_d <= 0 ;
	end
	else begin
		ltssm_go_u2_d <= ltssm_go_u2 ;
	end
end


// managing go recovery

reg err_hp_seq_latch 			 ;
reg err_lgood_order_latch 		 ; 
reg err_lcrd_mismatch_latch  ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		err_hp_seq_latch <= 0 ;
		err_lgood_order_latch <= 0 ; 
		err_lcrd_mismatch_latch <= 0 ;
	end
	else if ( ltssm_go_recovery ) begin
		err_hp_seq_latch <= 0 ;
		err_lgood_order_latch <= 0 ; 
		err_lcrd_mismatch_latch <= 0 ;
	end
	else begin
		err_hp_seq_latch 				<= ( err_hp_seq ) ? 1 : err_hp_seq_latch ;
		err_lgood_order_latch 			<= ( err_lgood_order ) ? 1 : err_lgood_order_latch ; 
		err_lcrd_mismatch_latch 		<= ( err_lcrd_mismatch ) ? 1 : err_lcrd_mismatch_latch ;				
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		ltssm_go_recovery <= 0 ;
	end
	else if ( ltssm_enter_u0 ) begin
		ltssm_go_recovery <= 0 ; 
	end
	else if ( ltssm_exit_u0 ) begin
		ltssm_go_recovery <= 0 ;
	end
	else begin
		ltssm_go_recovery <= 0 ;
		if ( u0_recovery_timeout == T_U0_RECOVERY ) begin
			ltssm_go_recovery <= 1 ;
		end
		else if ( credit_hp_timer == T_CREDIT_HP &&  !tx_link_busy ) begin
			ltssm_go_recovery <= 1 ;
		end
		else if ( pending_hp_timer == T_PENDING_HP && !pending_hp_timer_rst &&
		          !err_lbad_recv && !lbad_timer_stop && !pending_hp_timer_reset_on_rx_lgood && !tx_link_busy ) begin
			ltssm_go_recovery <= 1 ;
		end	

		else if ( bad_hp_recv_3_times ) begin
			ltssm_go_recovery <= 1 ; 
		end
		else if ( (err_hp_seq_latch | err_lgood_order_latch | err_lcrd_mismatch_latch  ) && !tx_link_busy && !tx_lcmd_req && !tx_hp_req ) begin
			ltssm_go_recovery <= 1 ; 
		end
	end 

end 

// ---------------------------------------------------------------------------
// U0 epoch observer (read-only). Arms on the first U0 entry after reset and
// freezes on the first exit from U0. Cause code (first go-Recovery request in
// the epoch, same priority as the request logic above):
//   1 u0_recovery_timeout  2 credit_hp_timer  3 pending_hp_timer
//   4 three bad header packets  5 hp_seq/lgood_order/lcrd_mismatch error
//   0 none (epoch left U0 without a link-layer request, e.g. TS1 from the
//     host, hot reset, or electrical idle handled by the LTSSM).
// ---------------------------------------------------------------------------
reg        u0e_armed, u0e_done;
reg [2:0]  u0e_cause;
reg [4:0]  u0e_exit_state;
reg [7:0]  u0e_lcmd_cnt, u0e_hp_cnt, u0e_lbad_cnt, u0e_lgood_tx_cnt;
reg [11:0] u0e_cycles_k;          // U0 duration in units of 1024 cycles, saturating
reg [9:0]  u0e_div;
reg [2:0]  u0e_err_flags;         // {lcrd_mismatch, lgood_order, hp_seq} seen
wire [2:0] u0e_req_cause = (u0_recovery_timeout == T_U0_RECOVERY)                 ? 3'd1 :
                           (credit_hp_timer == T_CREDIT_HP && !tx_link_busy)       ? 3'd2 :
                           (pending_hp_timer == T_PENDING_HP && !tx_link_busy)     ? 3'd3 :
                           bad_hp_recv_3_times                                     ? 3'd4 : 3'd5;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		u0e_armed <= 0; u0e_done <= 0; u0e_cause <= 0; u0e_exit_state <= 0;
		u0e_lcmd_cnt <= 0; u0e_hp_cnt <= 0; u0e_lbad_cnt <= 0; u0e_lgood_tx_cnt <= 0;
		u0e_cycles_k <= 0; u0e_div <= 0; u0e_err_flags <= 0;
	end
	else if ( !u0e_done ) begin
		if ( !u0e_armed ) begin
			if ( ltssm_enter_u0 ) u0e_armed <= 1;
		end
		else if ( ltssm_exit_u0 ) begin
			u0e_done       <= 1;
			u0e_exit_state <= ltssm_current_state;
		end
		else begin
			u0e_div <= u0e_div + 1;
			if ( &u0e_div && u0e_cycles_k != 12'hFFF ) u0e_cycles_k <= u0e_cycles_k + 1;
			if ( in_link_command_act && u0e_lcmd_cnt != 8'hFF ) u0e_lcmd_cnt <= u0e_lcmd_cnt + 1;
			if ( in_header_act && u0e_hp_cnt != 8'hFF )         u0e_hp_cnt   <= u0e_hp_cnt + 1;
			if ( err_lbad && u0e_lbad_cnt != 8'hFF )            u0e_lbad_cnt <= u0e_lbad_cnt + 1;
			if ( tx_lgood_pop && u0e_lgood_tx_cnt != 8'hFF )    u0e_lgood_tx_cnt <= u0e_lgood_tx_cnt + 1;
			u0e_err_flags <= u0e_err_flags | {err_lcrd_mismatch, err_lgood_order, err_hp_seq};
			if ( ltssm_go_recovery && u0e_cause == 0 ) u0e_cause <= u0e_req_cause;
		end
	end
end
assign dbg_u0_epoch = { u0e_armed, u0e_done, u0e_err_flags, u0e_cause, u0e_exit_state,   // [55:43]
                        u0e_cycles_k[11:0],                                          // [42:31]
                        u0e_lgood_tx_cnt[6:0], u0e_lbad_cnt, u0e_hp_cnt, u0e_lcmd_cnt };// [30:0]
assign dbg_link_live = { tx_link_busy, tx_hp_act, tx_hp_dph,                  // [27:25]
                         remote_rx_cred_count, local_rx_cred_count,           // [24:19]
                         tx_hdr_seq_num, rx_hdr_seq_num,                      // [18:13]
                         tx_sel, queue_state, send_hp_state,                  // [12:4]
                         send_dpp_state };                                    // [3:0]
assign dbg_link_evt = { ltssm_go_recovery, resend_hp_act, rx_retry, err_lbad_recv, err_lbad };

reg [3:0] first_cause_q;
wire     any_link_err = err_hp_seq | err_lgood_order | err_lcrd_mismatch | err_lbad_recv;
always @( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) first_cause_q <= 4'd0;
	else if (first_cause_q == 4'd0 && any_link_err)
		first_cause_q <= {err_hp_seq, err_lgood_order, err_lcrd_mismatch, err_lbad_recv};
end
assign dbg_first_cause = first_cause_q;

// ---------------------------------------------------------------------------
// Link-level event strobe for the USER2 event recorder (observation only): one
// cycle per received/sent link command or header, U0 entry/exit and Recovery
// request; one event per cycle, received before sent. Layout:
// tools_local/decode_user2_ring.py.
//   [31] valid   [30] 0 received / 1 sent   [29:28] class: 0 link command,
//   1 header, 2 note
//   link command : [27] CRC-5 good (received)   [26:16] command [10:0]
//   header       : [27:23] packet type (word 0 [4:0]: 0 LMP, 4 TP, 8 DP, 12
//                  ITP)   [22:19] endpoint (word 1 [11:8])   [18] direction
//                  (word 1 [7])   [17:14] LMP subtype (word 0 [8:5])   [13]
//                  word 1 [6] (TP retry / DPH EOB)   [12] control word
//                  bit 9 (Retry/Delayed)   [11:9] header sequence number
//                  [8] packet pending (word 2 [27])   [7:4] TP subtype (word 1
//                  [3:0])
//                  received [1:0]: 0 accepted, 1 duplicate re-ACK,
//                  2 sequence error, 3 bad CRC
//   note [7:0]   : 01 enter U0   02 leave U0   (cause << 4) | 1 Recovery
//                  requested, cause n
//                  (1 tU0RecoveryTimeout, 2 tCreditHP, 3 tPendingHP, 4 third
//                  bad header, 5 sequence/order/LCRD mismatch)
// ---------------------------------------------------------------------------
// the header just received sits in the Rx buffer rx_cred_idx still selects
wire [95:0] lk_rx_hdr = (rx_cred_idx == 2'd0) ? {in_header_pkt_a2, in_header_pkt_a1, in_header_pkt_a0} :
                        (rx_cred_idx == 2'd1) ? {in_header_pkt_b2, in_header_pkt_b1, in_header_pkt_b0} :
                        (rx_cred_idx == 2'd2) ? {in_header_pkt_c2, in_header_pkt_c1, in_header_pkt_c0} :
                                                {in_header_pkt_d2, in_header_pkt_d1, in_header_pkt_d0};
// (word 0 is the high word of a Tx buffer, sent first; the low word of the
// Rx latch)
wire [95:0] lk_tx_hdr = (out_header_pkt_sel_latch == 2'd0) ? out_header_pkt_a :
                        (out_header_pkt_sel_latch == 2'd1) ? out_header_pkt_b :
                        (out_header_pkt_sel_latch == 2'd2) ? out_header_pkt_c : out_header_pkt_d;
wire lk_rx_hdr_crc = (crc_hprx_out == in_header_crc) && (crc_cw3_out == in_header_cw[15:11]);
wire [1:0] lk_rx_hdr_res = !lk_rx_hdr_crc ? 2'd3 :
                           (in_header_cw[2:0] == rx_hdr_seq_num && local_rx_cred_count > 0) ? 2'd0 : 2'd2;
wire lk_rx_lcmd_crc = (crc_cw1_out == in_link_command[31:27]) && (crc_cw2_out == in_link_command[15:11]);
reg        lk_rx_lcmd_q_vld, lk_rx_lcmd_q_ok;
reg [10:0] lk_rx_lcmd_q;
reg        lk_go_rec_q;
reg [31:0] lk_evt;
always @( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		lk_evt <= 0 ;
		lk_rx_lcmd_q_vld <= 0 ; lk_rx_lcmd_q_ok <= 0 ; lk_rx_lcmd_q <= 0 ;
		lk_go_rec_q <= 0 ;
	end
	else begin
		lk_evt <= 0 ;
		lk_go_rec_q <= ltssm_go_recovery ;
		lk_rx_lcmd_q_vld <= in_link_command_act ;
		if ( in_link_command_act ) begin
			lk_rx_lcmd_q <= in_link_command[10:0] ;
			lk_rx_lcmd_q_ok <= lk_rx_lcmd_crc ;
		end
		if ( ltssm_enter_u0 )
			lk_evt <= {2'b10, 2'd2, 24'd0, 8'h01} ;
		else if ( ltssm_exit_u0 )
			lk_evt <= {2'b10, 2'd2, 24'd0, 8'h02} ;
		else if ( in_header_act && !wait_retry && ltssm_current_state == LT_U0 )
			lk_evt <= {2'b10, 2'd1, lk_rx_hdr[4:0], lk_rx_hdr[43:40], lk_rx_hdr[39],
			           lk_rx_hdr[8:5], lk_rx_hdr[38], in_header_cw[9],
			           in_header_cw[2:0], lk_rx_hdr[91], lk_rx_hdr[35:32], 2'd0, lk_rx_hdr_res} ;
		else if ( lk_rx_lcmd_q_vld )
			lk_evt <= {2'b10, 2'd0, lk_rx_lcmd_q_ok, lk_rx_lcmd_q, 16'd0} ;
		else if ( send_hp_state == SEND_HP_3 )
			lk_evt <= {2'b11, 2'd1, lk_tx_hdr[68:64], lk_tx_hdr[43:40], lk_tx_hdr[39],
			           lk_tx_hdr[72:69], lk_tx_hdr[38], tx_hp_retry,
			           tx_hdr_seq_num[2:0], lk_tx_hdr[27], lk_tx_hdr[35:32], 2'd0, 2'd0} ;
		else if ( send_lcmd_state == SEND_CMDW_0 )
			lk_evt <= {2'b11, 2'd0, 1'b1, tx_lcmd_latch, 16'd0} ;
		else if ( ltssm_go_recovery && !lk_go_rec_q )
			lk_evt <= {2'b10, 2'd2, 21'd0, u0e_req_cause, 4'h1} ;
		else if ( dpp_fail_evt )
			lk_evt <= {2'b10, 2'd2, dpp_fail_datak, dpp_fail_data16, dpp_fail_cause, 4'h4} ;
		else if ( dpp_crc_fail_evt )
			lk_evt <= {2'b10, 2'd2, 4'd0, dpp_cur_len_expect, 4'd6, 4'h4} ;
	end
end
assign dbg_lk_evt = lk_evt;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		err_lbad_cnt <= 0 ;	
	end
	else if (ltssm_current_state != LT_U0) begin
		err_lbad_cnt <= 0 ;
	end
	else if ( err_lbad ) begin
		err_lbad_cnt <=  err_lbad_cnt + 1 ;
	end
end







//managing link error
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		wait_retry <= 0 ;
	end
	//else if ( !wait_retry & tx_lbad_act ) begin
	else if ( !wait_retry & err_lbad ) begin
		wait_retry <= 1 ;
	end
	else if ( wait_retry & rx_retry ) begin
		wait_retry <= 0 ;
	end
	else if ( wait_retry & ltssm_current_state != LT_U0 ) begin
		wait_retry <= 0 ;
	end
end
	

// managing low power state  
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		ltssm_go_u[2:0] <= 0 ;
		set_device_low_power_state_ack <= 0 ;
	end
	else if ( ltssm_go_u[2:0] == 3'b101 && ltssm_current_state == LT_U1 ) begin
		ltssm_go_u[2:0] <= 0 ; 
	end	
	else if ( ltssm_go_u[2:0] == 3'b110 && ltssm_current_state == LT_U2 ) begin
		ltssm_go_u[2:0] <= 0 ; 
	end
	else if ( ltssm_go_u[2:0] == 3'b111 && ltssm_current_state == LT_U3 ) begin
		ltssm_go_u[2:0] <= 0 ; 
	end
	else begin
		set_device_low_power_state_ack <= 0 ;
		if (  tx_lau_act ) begin
			ltssm_go_u[2:0]  <= {1'b0,lgo_latch[1:0]};
		end
		else if ( rx_lpma_act ) begin
			ltssm_go_u[2] <= 1 ;
			//ltssm_go_u[2] <= 0 ;
		end
		else if ( tx_lpma_act && send_lcmd_state == SEND_LCMD_DONE ) begin
			ltssm_go_u[2] <= 1 ; 
		end
		else if ( pm_entry_timer_expires ) begin
			ltssm_go_u[2] <= 1 ;
		end
		else if ( ltssm_go_u2 && !ltssm_go_u2_d  ) begin
			ltssm_go_u[2:0]  <= {1'b1,2'b10} ;		
		end
		else if ( set_device_low_power_state ) begin
			ltssm_go_u[2:0] <= {1'b0,2'b11} ;
			set_device_low_power_state_ack <= 1 ;
		end
	end
end

assign tx_lgo_act = set_device_low_power_state && set_device_low_power_state_ack ;


//managing resending HPs
wire res_mem_wr_close = res_mem_wr_en && tx_sel_d == 0 && ( tx_sel_d_2 == 1 || tx_sel_d_2 == 2 ) ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		res_mem_wr_addr  <= 0 ;
	end
	else if ( res_mem_wr_en ) begin
		res_mem_wr_addr <= res_mem_wr_close ? 0 : res_mem_wr_addr + 1 ;
	end
end

// Packet length table: plain storage without reset (written before it is read).
always @ ( posedge local_clk ) begin
	if ( res_mem_wr_close ) begin
		res_mem_wr_cnt[res_mem_wr_pt] <= res_mem_wr_addr + 1 ;
	end
end


always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		res_mem_wr_pt <= 0 ;
	end	
	else if ( ltssm_enter_u0 && ( ltssm_last_state == LT_POLLING_IDLE || ltssm_last_state == LT_HOTRESET_EXIT ) ) begin
		res_mem_wr_pt <= 0 ;
	end
	else if ( tx_sel_d_2 == 1 && tx_sel_d == 0 ) begin
		res_mem_wr_pt <= res_mem_wr_pt + 1 ;
	end
	else if ( tx_sel_d_2 == 2 && tx_sel_d == 0 ) begin
		res_mem_wr_pt <= res_mem_wr_pt + 1 ; 
	end
end
	


always @ ( posedge local_clk ) begin
	if ( res_mem_wr_en ) begin
		res_mem[{res_mem_wr_pt, res_mem_wr_addr[8:0]}] <= res_mem_wr_dat ;
	end
end


always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n  ) begin
		resend_hp_act <= 0 ;
	end
	else if (  tx_hdr_seq_num_adv && tx_hdr_seq_num != ack_tx_hdr_seq_num  ) begin
		resend_hp_act <= 1 ;	
	end
	else begin
		resend_hp_act <= 0 ;
	end
end

// Header resend (USB 3.2 7.2.4.1): after LBAD the device sends LRTY and then
// every header not yet acknowledged by LGOOD, oldest first; after Recovery the
// same headers are resent following the header sequence advertisement (no
// LRTY). Slots of res_mem are written one per header packet (with its DPP), so
// the unacknowledged count tx_hdr_seq_num - ack_tx_hdr_seq_num (mod 8, at most
// 4 with 4 credits) is also the number of slots to resend.
// The vendor FSM computed the count only on the Recovery path (after LBAD it
// resent one stale slot), resent before its own LRTY (the receiver ignores
// headers until LRTY), and let new headers through between LRTY and the resend.
wire [2:0] unacked_hp = tx_hdr_seq_num - ack_tx_hdr_seq_num ;
reg  [2:0] res_left ;
reg        res_wait_ltry ;
wire       res_link_settled = !tx_link_busy && !tx_link_busy_d && !tx_link_busy_d2 ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n )
		lbad_timer_stop <= 0 ;
	else if ( ltssm_current_state != LT_U0 )
		lbad_timer_stop <= 0 ;
	else if ( err_lbad_recv )
		lbad_timer_stop <= 1 ;
	else if ( ( res_state == ST_RES_DONE && !res_from_recovery && !res_restart_pending ) ||
	          ( res_state == ST_RES_WT_RECOVERY && !res_wait_ltry && res_link_settled && unacked_hp == 0 ) )
		lbad_timer_stop <= 0 ;
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n  ) begin
		res_state <= ST_RES_IDLE ;
		res_wait_ltry <= 0 ;
		res_from_recovery <= 0 ;
		res_cred_dec <= 0 ;
		res_restart_pending <= 0 ;
		res_left <= 0 ;
		res_mem_rd_pt <= 0 ;
		res_mem_rd_addr <= 0 ;
		res_mem_rd_en <= 0 ;
		tx_res_req <= 0 ;
	end
	else if ( ltssm_enter_u0 ) begin
		// Entering U0 flushes usb3_TXLtry_cache; clear any pending LRTY wait or
		// prior-session resend state so ST_RES_WT_RECOVERY cannot deadlock.
		res_state <= ST_RES_IDLE ;
		res_wait_ltry <= 0 ;
		res_from_recovery <= 0 ;
		res_cred_dec <= 0 ;
		res_restart_pending <= 0 ;
		res_left <= 0 ;
		if ( ltssm_last_state == LT_POLLING_IDLE || ltssm_last_state == LT_HOTRESET_EXIT ) begin
			res_mem_rd_pt <= 0 ;
		end
		res_mem_rd_addr <= 0 ;
		res_mem_rd_en <= 0 ;
		tx_res_req <= 0 ;
	end
	else begin
		res_cred_dec <= 0 ;
		if ( send_lcmd_state == SEND_LCMD_DONE && tx_lcmd_latch == LCMD_LRTY ) begin
			res_wait_ltry <= 0 ;
		end
		if ( err_lbad_recv && res_state != ST_RES_IDLE && res_state != ST_RES_WT_RECOVERY ) begin
			res_restart_pending <= 1 ;
		end
		case ( res_state )
		ST_RES_IDLE: begin
			res_restart_pending <= 0 ;
			if ( err_lbad_recv ) begin
				res_wait_ltry <= 1 ;
				res_from_recovery <= 0 ;
				res_state <= ST_RES_WT_RECOVERY ;
			end
			else if ( resend_hp_act ) begin
				res_from_recovery <= 1 ;
				res_state <= ST_RES_WT_RECOVERY ;
			end
			res_mem_rd_addr <= 0 ;
			res_mem_rd_en <= 0 ;
			tx_res_req <= 0 ;
		end
		ST_RES_WT_RECOVERY: begin
			// LRTY on the wire first, and the last header packet fully written to
			// its slot (res_mem_wr_pt advances two cycles after the link frees).
			// A fresh LBAD arriving here queues a new LRTY; wait for it in-place
			// instead of exiting to ST_RES_IDLE (which would strand lbad_timer_stop)
			// or arming a stale res_restart_pending.
			if ( err_lbad_recv ) begin
				res_wait_ltry <= 1 ;
				res_from_recovery <= 0 ;
				res_restart_pending <= 0 ;
			end
			else if ( !res_wait_ltry && res_link_settled ) begin
				res_mem_rd_pt <= res_mem_wr_pt - unacked_hp[1:0] ;
				res_left      <= unacked_hp ;
				res_state     <= ( unacked_hp == 0 ) ? ST_RES_IDLE : ST_RES_REQ ;
			end
		end
		ST_RES_REQ: begin
			// Per USB 3.2 §7.2.4.1.3, post-Recovery replay consumes fresh remote
			// credits advertised after U0 entry; same-U0 LBAD replay does not.
			if ( tx_lgood_empty && tx_lcrd_empty && recv_u0_adv && queue_send_u0_adv &&
			     ( !res_from_recovery || remote_rx_cred_count != 3'd0 ) ) begin
				tx_res_req <= 1 ;
				res_state <= ST_RES_ACK;
			end
		end
		ST_RES_ACK: begin
			if ( tx_res_req_ack ) begin
				tx_res_req <= 0 ;
				res_mem_rd_en <= 1 ;
				res_mem_rd_addr <= 0 ;
				if ( res_from_recovery )
					res_cred_dec <= 1 ;
				res_state <= ST_RES_SEND ;
			end
		end
		ST_RES_SEND: begin
			res_mem_rd_addr <= res_mem_rd_addr + 1 ;
			if ( res_mem_rd_addr + 1 >= res_mem_wr_cnt[res_mem_rd_pt] ) begin
				res_mem_rd_addr <= 0 ;
				res_mem_rd_en <= 0 ;
				res_state <= ST_RES_DONE ;
			end
		end
		ST_RES_DONE: begin
			res_mem_rd_pt <= res_mem_rd_pt + 1 ;
			res_left <= res_left - 1 ;
			if ( res_restart_pending || err_lbad_recv ) begin
				res_restart_pending <= 0 ;
				res_wait_ltry <= 1 ;
				res_from_recovery <= 0 ;
				res_state <= ST_RES_WT_RECOVERY ;
			end
			else begin
				res_state <= ( res_left == 1 ) ? ST_RES_IDLE : ST_RES_REQ ;
			end
		end
		default:;
		endcase
	end
end



reg res_mem_rd_is_lcw ;
wire [31:0] res_word_unswap = swap32(res_mem_rd_dat[35:4]) ;
// USB 3.2 §7.2.4.1.3: prior to resending a Header Packet, set DL=1 in the
// Link Control Word and recalculate CRC-5 while keeping Header CRC-16 intact.
wire [10:0] res_cw_dl1 = { res_word_unswap[26], 1'b1, res_word_unswap[24:16] } ;
wire [4:0]  res_cw_crc5 ;
usb3_crc_cw iu3ccw_res (
	.di      ( res_cw_dl1 ),
	.crc_out ( res_cw_crc5 )
);
wire [35:0] res_mem_tx_word = res_mem_rd_is_lcw
	? { swap32({ res_cw_crc5, res_cw_dl1, res_word_unswap[15:0] }), res_mem_rd_dat[3:0] }
	: res_mem_rd_dat ;

always @ ( posedge local_clk  ) begin
	res_mem_rd_dat_val <= res_mem_rd_en ;
	res_mem_rd_is_lcw  <= res_mem_rd_en && ( res_mem_rd_addr == 11'd4 ) ;
	if ( res_mem_rd_dat_val ) begin
		{ out_data_5 , out_datak_5 , out_active_5 } <=  { res_mem_tx_word , res_mem_rd_dat_val } ;
	end
	else begin
		{ out_data_5 , out_datak_5 , out_active_5 } <=  0 ;
	end
end


always @ ( posedge local_clk  ) begin
	res_mem_rd_dat <= res_mem[{res_mem_rd_pt, res_mem_rd_addr[8:0]}] ;
end




//debug
reg [3:0] in_active_low_cnt ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n  ) begin
		in_active_low_cnt <= 0 ;
	end
	else if ( ltssm_current_state == 16 && in_active == 0 ) begin
		in_active_low_cnt <= in_active_low_cnt + 1 ;
		if ( in_active_low_cnt[2] == 1 ) begin
			in_active_low_cnt <= in_active_low_cnt ;
		end
	end
	else if ( ltssm_current_state == 16 && in_active == 1 ) begin
		in_active_low_cnt <= 0 ;
	end
end	

wire in_active_too_many_low = in_active_low_cnt[2] ;

reg[7:0] enter_u0_cnt ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n  ) begin
		enter_u0_cnt <= 0 ;
	end
	else if ( ltssm_enter_u0 ) begin
		enter_u0_cnt <= enter_u0_cnt + 1 ;
		if( enter_u0_cnt[7] == 1 ) begin
			enter_u0_cnt <= enter_u0_cnt ;
		end
	end
end


reg [7:0] in_data_err_cnt ;
reg in_data_err ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n  ) begin
		in_data_err_cnt <= 0 ;
		in_data_err <= 0 ;
	end
	else if ( ltssm_current_state == 16  && !dpp_act ) begin
		if ( in_active && in_data == 0 ) begin
			in_data_err_cnt <= 0 ;
		end
		else if ( in_active && in_data != 0 ) begin
			in_data_err_cnt <= in_data_err_cnt + 1 ;
			if ( in_data_err_cnt > 100 ) begin
				in_data_err <= 1 ;
				in_data_err_cnt <= in_data_err_cnt ;
			end
		end
	end
end
	
	
reg link_err ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n  ) begin
		link_err <= 0 ;
	end
	else if ( rx_dpp_done && !dpp_crc_good ) begin
		link_err <= 1 ; 
	end
	else if ( err_lgood_order ) begin
		link_err <= 1 ; 
	end
	else if ( err_lcrd_mismatch ) begin
		link_err <= 1 ; 
	end
	else if ( err_lbad_recv ) begin
		link_err <= 1 ; 
	end
	else if ( err_hp_seq ) begin
		link_err <= 1 ; 
	end
	else if ( err_lbad ) begin
		link_err <= 1 ; 
	end
	else begin
		link_err <= 0 ;
	end
end			

reg err_lbad_reg ;
reg [2:0] rx_hdr_seq_num_reg ;
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n  ) begin
		err_lbad_reg <= 0 ;
	end
	else if ( err_lbad ) begin
		err_lbad_reg <= 1 ;
		rx_hdr_seq_num_reg <= rx_hdr_seq_num ;
	end
end
	
	

`ifdef USB3_ILA_DEBUG
// OUT-STALL diagnostic nets (ILA build only; no functional fan-out).
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_dup_hp    = 1'b0;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_dup_skip  = 1'b0;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_err_seq   = err_hp_seq;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_dpp_det   = dpp_det;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_hp_crc    = hp_crc_good;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_lgood_hdr = tx_lgood_on_rx_valid_header;
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_hdr_seq   = rx_hdr_seq_num;
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_loc_cred  = local_rx_cred_count;
(* mark_debug = "true", dont_touch = "true" *) wire [4:0]  dbgol_ltssm     = ltssm_current_state;
(* mark_debug = "true", dont_touch = "true" *) wire [15:0] dbgol_hdr_cw    = in_header_cw;

// Round 2: link leave-U0 flag and LGOOD/LCRD bookkeeping errors.
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_notu0     = ( ltssm_current_state != LT_U0 );
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_lcrd_err  = err_lcrd_mismatch;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_lgood_err = err_lgood_order;
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_rem_cred  = remote_rx_cred_count;

// Round 3 (2026-11-21): Recovery-entry cause. dbg_link_evt = {go_recovery,
// resend_hp, LRTY received, LBAD received, received header bad}.
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_gorec      = dbg_link_evt[4];
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_resend_hp  = dbg_link_evt[3];
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_ltry_rx    = dbg_link_evt[2];
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_lbad_rx    = dbg_link_evt[1];
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_hdr_bad    = dbg_link_evt[0];
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_tx_busy    = dbg_link_live[27];
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_queue      = dbg_link_live[9:7];
(* mark_debug = "true", dont_touch = "true" *) wire [3:0]  dbgol_dpp_state  = dbg_link_live[3:0];
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_hp_state   = dbg_link_live[6:4];
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_tx_hseq    = dbg_link_live[18:16];
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_rx_hseq    = dbg_link_live[15:13];

// Round 5 (2026-11-21): DPP symbol-stream FSM diagnostics.
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_dpp_act    = dpp_act;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_wfia       = ( dpp_rx_state == DPP_WAIT_TAIL || dpp_rx_state == DPP_WAIT_END );
(* mark_debug = "true", dont_touch = "true" *) wire [15:0] dbgol_len        = in_dpp_length;
(* mark_debug = "true", dont_touch = "true" *) wire [15:0] dbgol_len_exp    = in_dpp_length_expect;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_inact4     = in_active_4;

// Round 6 (2026-11-21): why the link left U0. dbg_u0_epoch[50:48] is the first
// go-Recovery cause of the epoch (1 u0_recovery_timeout, 2 credit_hp_timer,
// 3 pending_hp_timer, 4 three bad headers, 5 hp_seq/lgood/lcrd latch, 0 = host
// initiated). hp/lbad counters are the epoch's HP and LBAD tallies.
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_cause      = dbg_u0_epoch[50:48];
(* mark_debug = "true", dont_touch = "true" *) wire [2:0]  dbgol_eflags     = dbg_u0_epoch[53:51];
(* mark_debug = "true", dont_touch = "true" *) wire [4:0]  dbgol_exit       = dbg_u0_epoch[47:43];
(* mark_debug = "true", dont_touch = "true" *) wire [7:0]  dbgol_hpcnt      = dbg_u0_epoch[15:8];
(* mark_debug = "true", dont_touch = "true" *) wire [7:0]  dbgol_lbadcnt    = dbg_u0_epoch[23:16];
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_ph_act     = pending_hp_timer_act;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_ch_act     = credit_hp_timer_act;

// Round 8 (2026-11-21): is the pending HP starved of transmit credits?
// tx_lgood / tx_lcrd are the credit FIFO heads (11-bit values), *_empty their
// valids; tx_hp_act / send_hp_state say whether an HP is queued and stuck.
(* mark_debug = "true", dont_touch = "true" *) wire [10:0] dbgol_lgood      = tx_lgood_q;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_lgood_e    = tx_lgood_empty;
(* mark_debug = "true", dont_touch = "true" *) wire [10:0] dbgol_lcrd       = tx_lcrd_q;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_lcrd_e     = tx_lcrd_empty;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_hp_act2    = tx_hp_act;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_hp_dph2    = tx_hp_dph;

// Round 9 (2026-11-21): DPH length field vs counted payload. in_header_pkt_latch
// [63:48] is the DP length field of the latched header; in_header_cw is the first
// header word (framing/type/seq). hp_crc_good says whether that header passed CRC.
(* mark_debug = "true", dont_touch = "true" *) wire [15:0] dbgol_dph_len    = in_header_pkt_latch[63:48];
(* mark_debug = "true", dont_touch = "true" *) wire [15:0] dbgol_dph_cw     = in_header_cw;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_hdr_act    = in_header_pkt_latch_act;
(* mark_debug = "true", dont_touch = "true" *) wire [3:0]  dbgol_datak4     = in_datak_4;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_lenerr     = err_dpp_len_mismatch;
(* mark_debug = "true", dont_touch = "true" *) wire        dbgol_hp_act3    = tx_hp_act;
`endif

endmodule
