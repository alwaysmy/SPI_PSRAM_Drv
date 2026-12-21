module usb3_g1_ltssm #(
    // A port that has never completed the Polling.LFPS handshake must not park
    // in Polling.Compliance: Compliance stops transmitting LFPS and waits to be
    // driven by the partner, and a host that has never seen this device has no
    // reason to drive the port, so the first attempt would be the only one.
    // 1 = retrain from Rx.Detect, 0 = the specification's default behaviour.
    parameter COMPLIANCE_RETRAIN = 1'b1
)(

input	wire			slow_clk,
input	wire			local_clk,
input	wire			reset_n,

input	wire			vbus_present,
input	wire			port_rx_valid,
input	wire			port_rx_elecidle,
input	wire	[1:0]	port_power_state,
output	reg				port_rx_term,
output	reg				port_tx_detrx_lpbk,
output	reg				port_tx_elecidle,
output	wire	[4:0]	ltssm_state,

input	wire			partner_looking,
input	wire			partner_detected,
output	reg				partner_detect,

input	wire			port_power_ack,
input	wire			port_power_err,
output	reg		[1:0]	port_power_down,
output	reg				port_power_go,

output	reg				training,
output	reg				train_hot_reset,
output	reg				train_rxeq,
input	wire			train_rxeq_pass,
output	reg				train_active,
input	wire			train_ts1,
input	wire			train_ts2,
output	reg				train_config,
output	reg				train_idle,
input	wire			train_idle_pass,
output	reg				train_compliance,

input	wire			hot_reset,
input	wire			go_disabled,
input	wire			go_recovery,
input	wire	[2:0]	go_u,
input	wire			loopback,
input	wire			local_loopback,

output	reg				lfps_send_ack,
input	wire			lfps_send_poll,
input	wire			lfps_send_ping,
input	wire			lfps_send_u1,
input	wire			lfps_send_u2lb,
input	wire			lfps_send_u3,

output	reg				lfps_recv_active,
output	reg				lfps_recv_poll_u1,
output	reg				lfps_recv_ping,
output	reg				lfps_recv_reset,
output	reg				lfps_recv_u2lb,
output	reg				lfps_recv_u3,

output	reg				warm_reset,
output wire [4:0]       dbg_state,
output wire [127:0]     dbg_lfps

);
	
`include "usb3_const.vh"

	reg				vbus_present_1, vbus_present_2;
	reg				port_rx_elecidle_1, port_rx_elecidle_2;
	reg				port_rx_valid_1, port_rx_valid_2;

	reg		[4:0]	state;
	assign dbg_state = state;
	reg		[4:0]	lfps_send_state;
	reg		[4:0]	lfps_recv_state;
	reg		[3:0]	CP_X;
	
	reg				hot_reset_latch = 0;

	reg		[25:0]	dc;							// delay count
	reg		[7:0]	tc = 0;							// train count
	reg		[7:0]	tsc = 0;							// train send count
	//reg		[24:0]	ic;							// interval count
	reg		[25:0]	sc;							// send FSM count
	reg		[25:0]	sic;						// send internal count
	reg		[25:0]	rc;							// receive FSM count
	reg		[25:0]	ric;						// receive interval count

	reg				lfps_send_ping_ack;

	reg				lfps_send_local;			// compliance need
	reg				lfps_send_poll_local;		// OR'd with external LFPS request
	reg				lfps_send_ping_local;		// inputs, so either source may invoke
	reg				lfps_send_u1_local;			// an LFPS transmission
	reg				lfps_send_u2lb_local;
	reg				lfps_send_u3_local;
	reg				lfps_send_reset_local;
	reg		[3:0]	lfps_type = 0;

	reg				lfps_recv_poll_u1_prev;		// used to detect these specific two LFPS
	reg				lfps_recv_ping_prev;		// patterns that dictate repeat lengths

	reg		[3:0]	rx_detect_attempts;
	reg		[5:0]	polling_lfps_sent;
	reg		[3:0]	polling_lfps_received;
	reg		[3:0]	polling_lfps_sent_after_recv;
	reg				has_trained;
	reg				go_recovery_latch;
	// States where the receiver sees LFPS rather than 8b/10b data: only there
	// can a long RX activity burst be a Warm Reset (LFPS.WarmReset, tReset
	// 80-120 ms). While data flows RX electrical idle stays deasserted, so the
	// burst counter below would otherwise reach tResetDelay after 30 ms of
	// normal U0 traffic.
	wire			lfps_warm_reset_window = (state == LT_SS_INACTIVE) ||
						(state == LT_SS_INACTIVE_QUIET) || (state == LT_SS_INACTIVE_DETECT_0) ||
						(state == LT_SS_INACTIVE_DETECT_1) || (state == LT_RX_DETECT_RESET) ||
						(state == LT_RX_DETECT_ACTIVE_0) || (state == LT_RX_DETECT_ACTIVE_1) ||
						(state == LT_RX_DETECT_QUIET) || (state == LT_POLLING_LFPS) ||
						(state == LT_U1) || (state == LT_U2) || (state == LT_U3);

assign	ltssm_state = state;
reg [4:0] state_d ;
reg partner_looking_d ;
reg u3_detect ;
reg [31:0] recovery_cnt;
reg [15:0] Disabled_cnt ;

always @(posedge slow_clk) begin

	state_d <= state ;
	
	partner_looking_d <= partner_looking ;
	if ( !reset_n ) begin
		partner_looking_d <= 0 ;
		u3_detect <= 0 ;
		CP_X <= 0;
	end

	// synchronizers
	{vbus_present_2, vbus_present_1} <= {vbus_present_1, vbus_present};
	{port_rx_elecidle_2, port_rx_elecidle_1} <= {port_rx_elecidle_1, port_rx_elecidle};
	{port_rx_valid_2, port_rx_valid_1} <= {port_rx_valid_1, port_rx_valid};

	// default levels for outputs
	port_rx_term <= 1;
	port_tx_detrx_lpbk <= 0;
	port_tx_elecidle <= 1;
	partner_detect <= 0;
	port_power_go <= 0;

	training <= 0;
	train_rxeq <= 0;
	train_active <= 0;
	train_config <= 0;
	train_idle <= 0;
	train_hot_reset <= 0;
	train_compliance <= 0;

	lfps_send_ping_ack <= 0;
	lfps_send_ack <= 0;
	lfps_send_local <= 0;
	lfps_send_poll_local <= 0;
	lfps_send_ping_local <= 0;
	lfps_send_u1_local <= 0;
	lfps_send_u2lb_local <= 0;
	lfps_send_u3_local <= 0;
	lfps_send_reset_local <= 0;

	lfps_recv_active <= 0;
	lfps_recv_poll_u1 <= 0;
	lfps_recv_ping <= 0;
	lfps_recv_reset <= 0;
	lfps_recv_u2lb <= 0;
	lfps_recv_u3 <= 0;

	warm_reset <= 0;
	go_recovery_latch <= go_recovery;
	


	// counters
	if(!reset_n)
	begin
		dc <= 0;
		sc <= 0;
		sic <= 0;
		rc <= 0;
		ric <= 0;
		recovery_cnt <= 0;
	end
	else
	begin
		`INC(dc);
		`INC(sc);
		`INC(sic);
		`INC(rc);
		`INC(ric);
		`INC(recovery_cnt);
	end

	Disabled_cnt <= 0 ;

	///////////////////////////////////////
	// LTSSM FSM
	///////////////////////////////////////
	case(state)
	LT_SS_DISABLED: begin
		port_power_down <= POWERDOWN_2;
		port_power_go <= 1;
		//port_rx_term <= 0;

		Disabled_cnt <= Disabled_cnt + 1 ;

		if (&Disabled_cnt) begin
			state <= LT_RX_DETECT_RESET ;
		end


		if(lfps_recv_reset) state <= LT_RX_DETECT_RESET;
	end
	LT_SS_INACTIVE: begin
		// reset timeout counter and drop to P2 if not already
		dc <= 0;
		port_power_down <= POWERDOWN_2;
		port_power_go <= 1;
		if(port_power_ack) state <= LT_SS_INACTIVE_QUIET;
	end
	LT_SS_INACTIVE_QUIET: begin
		if(dc == T_SS_INACTIVE_QUIET) begin
			state <= LT_SS_INACTIVE_DETECT_0;
		end
	end
	LT_SS_INACTIVE_DETECT_0: begin
		partner_detect <= 1;
		if(partner_looking) state <= LT_SS_INACTIVE_DETECT_1;
	end
	LT_SS_INACTIVE_DETECT_1: begin
		dc <= 0;
		if(~partner_looking) begin
			if(partner_detected) begin
				// we're still connected to the host, continue waiting for unplug
				state <= LT_SS_INACTIVE_QUIET;
			end else begin
				// disconnect, start looking for new host
				state <= LT_RX_DETECT_RESET;
			end
		end
	end

	LT_RX_DETECT_RESET: begin
		// IF WARM RESET:
		// finish transmitting LFPS.Reset until the duration
		// is reached. (TODO)
		rx_detect_attempts <= 0;
		// Ensure PHY is in P2 before Rx.Detect / Polling.LFPS (covers entry
		// from P0 via warm reset or LT_LOOPBACK_EXIT). Leave port_power_go=0
		// on the first cycle (state != state_d) so PD_IDLE always sees a
		// rising edge even when arriving from LT_RESET or LT_SS_DISABLED.
		port_power_down <= POWERDOWN_2;
		if(state == state_d) begin
			port_power_go <= 1;
			if(port_power_go && port_power_ack) state <= LT_RX_DETECT_ACTIVE_0;
		end
	end
	LT_RX_DETECT_ACTIVE_0: begin
		partner_detect <= 1;
		if(partner_looking) state <= LT_RX_DETECT_ACTIVE_1;
	end
	LT_RX_DETECT_ACTIVE_1: begin
		// polling_lfps_sent <= 0;
		// polling_lfps_received <= 0;
		// polling_lfps_sent_after_recv <= 0;
		// state <= LT_POLLING_LFPS;
		if(~partner_looking) begin
			dc <= 0;
			if(partner_detected) begin
				// far-end termination detected
				if ( u3_detect ) begin
					state <= LT_U3 ;
					u3_detect <= 0 ;
				end
				else begin 
					polling_lfps_sent <= 0;
					polling_lfps_received <= 0;
					polling_lfps_sent_after_recv <= 0;
					state <= LT_POLLING_LFPS;
				end
			end else begin
				// not found
				`INC(rx_detect_attempts);
				// if(rx_detect_attempts == 7) begin
				// 	state <= LT_SS_DISABLED;
				// end else begin
					state <= LT_RX_DETECT_QUIET;
				// end
			end
		end
	end
	LT_RX_DETECT_QUIET: begin
		// wait a bit, then run the farend detection again
		if(dc == T_RX_DETECT_QUIET) begin
			state <= LT_RX_DETECT_ACTIVE_0;
		end
	end
	LT_POLLING_LFPS: begin
		// Send Polling.LFPS on entry. A listen-before-send gate here was tried
		// (2026-12-06) and made the link sit silent in Polling.LFPS: the host
		// never sent, because our RX_DETECT_ASSUME_PRESENT only convinces OUR
		// LTSSM -- the host still needs to hear OUR LFPS to know a device is
		// attached. The reference listen-first fix (ku3p_aliyun §161) works only
		// when the host has already detected the device and will drive first.
		lfps_send_poll_local <= 1;

		// receiving Polling.LFPS from link partner
		if(lfps_recv_poll_u1 ) begin
			if(polling_lfps_received < 15)
				`INC(polling_lfps_received);
		end

		// confirmed LFPS fsm sent
		if(lfps_send_ack) begin
			if(polling_lfps_sent_after_recv < 15 && polling_lfps_received > 0)
				`INC(polling_lfps_sent_after_recv);
			if(polling_lfps_sent < 27) //20
				`INC(polling_lfps_sent);
		end

		// exit conditions
		//if(	polling_lfps_sent_after_recv >= 10 &&
		//	polling_lfps_sent >= 27 && //16
		//	polling_lfps_received >= 2) begin
		if(	polling_lfps_sent_after_recv >= 4 &&
			polling_lfps_sent >= 16 && //16
			polling_lfps_received >= 2) begin
			// done
			lfps_send_poll_local <= 0;
			state <= LT_POLLING_RXEQ_0;
		end
		
		//if(dc == T_POLLING_LFPS) begin
		//	// timed out
		//	// state <= LT_RX_DETECT_RESET;
		//	state <= LT_POLLING_LFPS;
		//	dc <= 0;
		//end

		if(dc == T_POLLING_LFPS) begin
			// timed out. USB 3.1 ECN Polling.LFPS / USB 3.2 6.4.2: a peripheral
			// device that has trained once since PowerOn Reset goes to SS.Disabled;
			// a port that never completed training goes to Compliance (a passive
			// test load may be present). The old code always entered Compliance.
			CP_X <= 0;
			state <= has_trained ? LT_SS_DISABLED :
			         (COMPLIANCE_RETRAIN ? LT_RX_DETECT_RESET : LT_COMPLIANCE);
			dc <= 0;
			// Only LT_COMPLIANCE transmits 8b/10b patterns in P0. Requesting P0
			// when returning to LT_RX_DETECT_RESET or LT_SS_DISABLED leaves the
			// PHY in P0 during subsequent Polling.LFPS bursts, which breaks LFPS
			// generation and triggers spurious RX re-captures on every burst edge.
			if(!has_trained && !COMPLIANCE_RETRAIN) begin
				port_power_down <= POWERDOWN_0;
				port_power_go <= 1;
			end
		end
	end
	LT_POLLING_RXEQ_0: begin
		// wait for any straggling LFPS sends to clear
		dc <= 0;
		if(lfps_send_state == LFPS_IDLE) state <= LT_POLLING_RXEQ_1;
	end
	LT_POLLING_RXEQ_1: begin
		port_power_down <= POWERDOWN_0;
		port_power_go <= 1;

		// maintain values, unless overridden below
		training <= 1;
		train_rxeq <= train_rxeq;

		// wait until P0 powerdown is entered so that
		// the transceiver proper is ready
		if(port_power_ack) begin
			// signal to PIPE module, TSEQ 65536 send
			train_rxeq <= 1;
		end
		if(train_rxeq_pass) begin
			// reset timeout count and proceed
			dc <= 0;
			tc <= 0;
			state <= LT_POLLING_ACTIVE;
		end
		// P1-3: safety timeout — if P0 entry or TSEQ never completes, fall back
		// to SS.Disabled instead of stalling forever (USB 3.2 Polling.RxEQ).
		if(dc == T_POLLING_RXEQ) state <= LT_SS_DISABLED;
	end
	LT_POLLING_ACTIVE: begin
		// send TS1 until 8 consecutive TS are received
		training <= 1;
		train_active <= 1;

		if(train_ts1 | train_ts2) `INC(tc);
		// if(train_ts2) `INC(tc);

		if(tc == 8) begin
			// received 8 consecutive(TODO?) TS1/TS2
			// reset timeout count and proceed
			dc <= 0;
			tc <= 0;
			tsc <= 0;
			state <= LT_POLLING_CONFIG;
		end

		// timeout
		if(dc == T_POLLING_ACTIVE) state <= LT_SS_DISABLED;
	end
	LT_POLLING_CONFIG: begin
		training <= 1;
		train_config <= 1;
		// train_active <= 1;
		
		if(hot_reset) begin
			hot_reset_latch <= 1;
		end

		// increment TS2 receive count up to 8
		if(train_ts2) begin
			if(tc < 8) `INC(tc);
		end
		// increment TS2 send count, sequence is 2 cycles long
		if(tc > 0) if(tsc < 16*4) `INC(tsc);

		// exit criteria
		// received 8 and sent 16
		if(tc == 8 && tsc == 16*4) begin
			// reset timeout count and proceed
			dc <= 0;
			tc <= 0;
			tsc <= 0;
			state <= LT_POLLING_IDLE;
		end

		// timeout
		if(dc == T_POLLING_CONFIG) state <= LT_SS_DISABLED;
	end
	LT_POLLING_IDLE: begin
		training <= 1;
		train_idle <= 1;

		if(train_idle_pass) begin
			// exit conditions:
			// 16 IDLE symbol sent after receiving
			// first of at least 8 symbols.
			dc <= 0;
			state <= LT_U0;
		end
		if(hot_reset) begin
			hot_reset_latch <= 1;
		end
		if(hot_reset_latch)
			state <= LT_HOTRESET;
		if(loopback) //local_loopback
			state <= LT_LOOPBACK;

		// timeout
		if(dc == T_POLLING_IDLE)  state <= LT_SS_DISABLED;
	end
	LT_U0: begin
		// N.B. relevant LTSSM timeouts were moved to the Link Layer
		// module since it is more practical to have them there, and not here

		// Reached U0 => link has trained once since PowerOn Reset (USB 3.1 ECN
		// Polling.LFPS: a peripheral goes to SS.Disabled, not Compliance, on a
		// subsequent tPollingLFPSTimeout). Cleared only by reset.
		has_trained <= 1;

		if(train_ts1) begin
			// TS1 detected, go to Recovery
			state <= LT_RECOVERY;
		end else
		if(go_recovery_latch) begin
			// link layer had a problem, Recovery
			state <= LT_RECOVERY;
		end else
		if(go_u == 3'b101) begin
			// link layer requests U1
			port_power_down <= POWERDOWN_1;
			port_power_go <= 1;
			if(port_power_ack) begin
				dc <= 0;
				state <= LT_U1;
			end
		end else
		if(go_u == 3'b110) begin
			// link layer requests U2
			port_power_down <= POWERDOWN_2;
			port_power_go <= 1;
			if(port_power_ack) state <= LT_U2;
		end
		if(go_u == 3'b111) begin
			// link layer requests U3
			port_power_down <= POWERDOWN_2; // our clock depends on PHY so don't suicide
			port_power_go <= 1;
			if(port_power_ack) begin 
				state <= LT_U3;
				dc <= 0 ;
			end
		end
		if(hot_reset)
			state <= LT_HOTRESET;
	end
	LT_U1: begin
		// U1 power saving state
		// PIPE module should turn off its bus and only use LFPS to resume

		if(lfps_recv_poll_u1) begin
			lfps_send_u1_local <= 1;
		end else
		//if(lfps_recv_u2lb ) begin
		//	lfps_send_u2lb_local <= 1;
		//end else
		if(lfps_send_ack) begin
			state <= LT_RECOVERY;
		end else
		if(go_u == 3'b110) begin
			// link layer requests U2
			port_power_down <= POWERDOWN_2;
			port_power_go <= 1;
			if(port_power_ack) state <= LT_U2;
		end else
		if(dc == LFPS_BURST_PING_NOM + 10) begin
			// send Ping.LFPS every 200ms
			dc <= 0;
			lfps_send_ping_local <= 1;
		end
	end
	LT_U2: begin
		// U2 power saving state

		if(lfps_recv_u2lb) begin
			lfps_send_u2lb_local <= 1;
		end
		if(lfps_send_ack) begin
			state <= LT_RECOVERY;
		end
	end
	LT_U3: begin
		// U3 power saving state

		if(lfps_recv_u3) begin
			lfps_send_u3_local <= 1;
		end
		if(lfps_send_ack) begin
			state <= LT_RECOVERY;
		end
		
		if ( dc == 26'd6250000 )
			partner_detect <= 1;
		else
			partner_detect <= 0;
		
		if(~partner_looking && partner_looking_d) begin
			dc <= 0;
			if(!partner_detected) begin
				if(tc == 10) begin
					tc <= 0;
					state <= LT_RX_DETECT_QUIET; 
				end
				else begin
					`INC(tc);
				end
			end
			else begin
				tc <= 0 ;
			end
		end
		
		//if ( dc == 26'h3_ff_ff_ff ) begin
		//	u3_detect <= 1 ;
		//	dc <= 0 ;
		//	state  <= LT_RX_DETECT_ACTIVE_0 ;
		//end
		
		
	
		
	end

	LT_RECOVERY: begin
		dc <= -10;
		state <= LT_RECOVERY_WAIT;
	end
	LT_RECOVERY_WAIT: begin
		if(dc == 0) begin
			dc <= 0;
			tc <= 0;
			tsc <= 0;
			recovery_cnt <= 0;

			port_power_down <= POWERDOWN_0;
			port_power_go <= 1;

			if(port_power_ack) state <= LT_RECOVERY_ACTIVE;
		end
	end
	LT_RECOVERY_ACTIVE: begin
		// send TS1 until 8 consecutive TS are received
		if(train_ts1 | train_ts2)
		begin
			//training <= 1;
			//train_active <= 1;
			`INC(tc);
		end
		//else if(recovery_cnt == 500000) //4ms
		//else if(1) //4ms
		//begin
			training <= 1;
			train_active <= 1;
		//end


		// if(train_ts1 | train_ts2) `INC(tc);

		if( tc == 8 ) begin
			// received 8 consecutive(TODO?) TS1/TS2
			// reset timeout count and proceed
			dc <= 0;
			tc <= 0;
			tsc <= 0;
			state <= LT_RECOVERY_CONFIG;
		end

		if(dc == T_RECOV_ACTIVE) state <= LT_SS_INACTIVE;
	end
	LT_RECOVERY_CONFIG: begin
		// USB 3.2 §7.5.10.4.2: transmit TS2 immediately upon entering
		// Recovery.Configuration; exit to Recovery.Idle after receiving 8
		// consecutive TS2s and transmitting 16 TS2s after the first received.
		training <= 1;
		train_config <= 1;

		// increment TS2 receive count up to 8
		if(train_ts2) begin
			if(tc < 8) `INC(tc);
		end
		// increment TS2 send count (4 cycles per 16-symbol TS2)
		if(tc > 0) if(tsc < 16*4) `INC(tsc);

		// exit criteria: received 8 and sent 16
		if(tc >= 8 && tsc >= 16*4) begin
			// reset timeout count and proceed
			dc <= 0;
			tc <= 0;
			tsc <= 0;
			state <= LT_RECOVERY_IDLE;
		end

		if(dc == T_RECOV_CONFIG) state <= LT_SS_INACTIVE;
	end
	LT_RECOVERY_IDLE: begin
		training <= 1;
		train_idle <= 1;

		if(hot_reset)
			state <= LT_HOTRESET;

		if(train_idle_pass) begin
			// exit conditions:
			// 16 IDLE symbol sent after receiving
			// first of at least 8 symbols.
			dc <= 0;
			// if(hot_reset)
			// 	state <= LT_HOTRESET;
			// else
				state <= LT_U0;
		end

		if(dc == T_RECOV_IDLE) 
		begin
			state <= LT_SS_INACTIVE;
		end
	end

	LT_COMPLIANCE: begin
		training <= 0;
		train_compliance <= 1'b0;
		// state <= LT_RX_DETECT_ACTIVE_0;
		if(lfps_recv_ping && CP_X < 9)
			CP_X <= CP_X + 1'b1;
        else if(lfps_recv_ping && CP_X >= 9)
			CP_X <= 0;
//		if(CP_X == 9)
//			state <= LT_RX_DETECT_ACTIVE_0;
		
		case(CP_X)
			4'd4 : begin
				lfps_send_local <= 1'b1;
			end
			4'd7 : begin
				lfps_send_local <= 1'b1;
			end
			4'd8 : begin
				lfps_send_local <= 1'b1;
			end
			default : begin
				lfps_send_local <= 1'b0;
				training <= 1;
				train_compliance <= 1'b1;
			end
		endcase
	end
	LT_LOOPBACK: begin
		dc <= 0;
		state <= LT_LOOPBACK_ACTIVE;
	end
	LT_LOOPBACK_ACTIVE: begin
		if(lfps_recv_u2lb) begin
			lfps_send_u2lb_local <= 1;
		end
		if(lfps_send_ack) begin
			state <= LT_LOOPBACK_EXIT;
		end
		// Safety net: if the exit handshake never completes (the partner set
		// the Loopback bit but sends no Loopback.Exit, or the LFPS was
		// missed), leave through Rx.Detect after the loopback dwell instead of
		// parking here forever. LFPS_LOOPBACK has no path to LFPS_SEND_2, so
		// without this the state is a one-way trap.
		if(dc == T_LOOPBACK_ACTIVE) begin
			dc <= 0;
			state <= LT_LOOPBACK_EXIT;
		end
	end
	LT_LOOPBACK_EXIT: begin
		state <= LT_RX_DETECT_RESET;
	end
	LT_HOTRESET: begin
		// reset Link Error Count is done by Link Layer
		//if(dc == 3)	
		state <= LT_HOTRESET_ACTIVE;
	end
	LT_HOTRESET_ACTIVE: begin
		training <= 1;
		train_config <= 1;
		if(hot_reset && train_ts2) begin
			hot_reset_latch <= 1;
		end
		else if(!hot_reset && train_ts2) begin
			hot_reset_latch <= 0;
		end
		if(tsc < 18*4) begin
			train_hot_reset <= 1;
		end
		// else if(hot_reset && train_ts2) begin
			// train_hot_reset <= 1;
		// end
		else if(!hot_reset_latch) begin
			train_hot_reset <= 0;
		end
		// increment TS2 receive count up to 8
		if(train_ts2 && !hot_reset) begin
			if(tc < 2) `INC(tc);
		end
		// increment TS2 hot_reset de_assert send count, sequence is 2 cycles long
		if(tsc < 18*4) 
		begin
			`INC(tsc);
		end
		else if(tsc >= 18*4 && tsc < 23*4 && !train_hot_reset)
		begin
			if(tc > 1)
			begin
				`INC(tsc);
			end
		end

		// exit criteria
		// received 8 and sent 16
		if(tc == 2 && tsc == 23*4) begin
			// reset timeout count and proceed
			dc <= 0;
			tc <= 0;
			tsc <= 0;
			state <= LT_HOTRESET_EXIT;
		end
		
		if(dc == T_HOTRESET_ACTIVE) 
		begin
			train_hot_reset <= 0;
			state <= LT_SS_INACTIVE;
		end
	end
	LT_HOTRESET_EXIT: begin
		training <= 1;
		train_idle <= 1;

		if(train_idle_pass) begin
			// exit conditions:
			// 16 IDLE symbol sent after receiving
			// first of at least 8 symbols.
			dc <= 0;
			state <= LT_U0;
		end

		if(dc == T_HOTRESET_EXIT) 
		begin
			state <= LT_SS_INACTIVE;
		end
	end
	LT_RESET: begin
		port_rx_term <= 0;
		port_power_down <= POWERDOWN_2;
		port_power_go <= 1;
		has_trained <= 0;
		state <= LT_RX_DETECT_RESET;
	end
	default: state <= LT_RESET;
	endcase



	///////////////////////////////////////
	// LFPS SEND FSM
	///////////////////////////////////////
	case(lfps_send_state)
	LFPS_RESET: begin
		lfps_send_state <= LFPS_IDLE;
	end
	LFPS_IDLE: begin
		if(!training) begin // port_rx_elecidle_2 &&
			// clear to go
			if(lfps_send_poll | lfps_send_poll_local) begin
				// Polling.LFPS
				lfps_type <= 0;
				sc <= LFPS_POLLING_NOM;
				sic <= LFPS_BURST_POLL_NOM;//
				lfps_send_state <= LFPS_SEND_1;
			end else if(lfps_send_ping | lfps_send_ping_local) begin
				// Ping.LFPS
				lfps_type <= 1;
				sc <= LFPS_PING_NOM;
				sic <= LFPS_PING_NOM;//LFPS_BURST_PING_NOM
				lfps_send_state <= LFPS_SEND_1;
			end else if(lfps_send_u1 | lfps_send_u1_local) begin
				// U1 Exit
				lfps_type <= 2;
				sc <= LFPS_U1EXIT_NOM;
				sic <= LFPS_U1EXIT_NOM;
				lfps_send_state <= LFPS_SEND_1;
			end else if(lfps_send_u2lb | lfps_send_u2lb_local) begin
				// U2 Exit
				lfps_type <= 3;
				sc <= LFPS_U2LBEXIT_NOM;
				sic <= LFPS_U2LBEXIT_NOM;
				lfps_send_state <= LFPS_SEND_1;
			end else if(lfps_send_u3 | lfps_send_u3_local) begin
				// U3 Exit
				lfps_type <= 4;
				sc <= LFPS_U3WAKEUP_NOM;
				sic <= LFPS_U3WAKEUP_NOM;
				lfps_send_state <= LFPS_SEND_1;
			end else if(lfps_send_local) begin
				lfps_send_state <= LFPS_SEND_3;
			end
		end
		if(lfps_send_reset_local) begin
			// WarmReset
			lfps_send_state <= LFPS_SEND_1;
		end
		if(state == LT_LOOPBACK_ACTIVE) begin
			lfps_send_state <= LFPS_LOOPBACK;
		end
	end
	LFPS_SEND_1: begin
		// decide how to send LFPS based on power state
		if(port_power_state == POWERDOWN_0) begin
			port_tx_elecidle <= 1;
			port_tx_detrx_lpbk <= 1;
		end else begin
			port_tx_elecidle <= 0;
		end
		// decrement pulse width and repeat interval
		 `DEC(sc);
		 `DEC(sic);
		 
		if ( sc == 1 ) begin
			lfps_send_state <= LFPS_SEND_2; 
		end
		 
		//if(ltssm_state == LT_U1 || ltssm_state == LT_U2 || ltssm_state == LT_U3)
		//begin
		//	if(sc == 1) 
		//	begin
		//		if(port_rx_elecidle_2)
		//			lfps_send_state <= LFPS_SEND_2;
		//		else
		//			lfps_send_state <= LFPS_SEND_1;
		//	end
		//	else
		//	begin
		//		`DEC(sc);
		//		`DEC(sic);
		//	end
		//end
		//else
		//begin
		//	if(sc == 1) 
		//	begin
		//		lfps_send_state <= LFPS_SEND_2;
		//	end
		//	else
		//	begin
		//		`DEC(sc);
		//		`DEC(sic);
		//	end
		//end

		if(lfps_send_reset_local) begin
			// special case here -- WarmReset must be ack'd
			// and in response send LFPS until it's deasserted by host
			lfps_send_state <= lfps_send_state;
			// catch the rising edge
			if(port_rx_elecidle_2) begin
				lfps_send_state <= LFPS_IDLE;
			end
		end
	end
	LFPS_SEND_2: begin
		// decrement repeat interval
		`DEC(sic);
		if(sic == 0) begin
			if(lfps_type == 1)
				lfps_send_ping_ack <= 1;
			else
				lfps_send_ack <= 1;
			lfps_send_state <= LFPS_IDLE;
		end
	end
	LFPS_SEND_3: begin
		// keep
		if(!lfps_send_local)
			lfps_send_state <= LFPS_IDLE;
			
		if(port_power_state == POWERDOWN_0) begin
			port_tx_elecidle <= 1;
			port_tx_detrx_lpbk <= 1;
		end else begin
			port_tx_elecidle <= 0;
		end
	end
	LFPS_LOOPBACK: begin
		port_tx_elecidle <= 0;
		port_tx_detrx_lpbk <= 1;
		if(state == LT_LOOPBACK_EXIT)
			lfps_send_state <= LFPS_IDLE;
	end
	default: lfps_send_state <= LFPS_RESET;
	endcase



	///////////////////////////////////////
	// LFPS RECEIVE FSM
	///////////////////////////////////////
	case(lfps_recv_state)
	LFPS_RESET: begin
		lfps_recv_state <= LFPS_IDLE;
		lfps_recv_poll_u1_prev <= 0;
		lfps_recv_ping_prev <= 0;
	end
	LFPS_IDLE: begin
		lfps_recv_poll_u1 <= 0;
		lfps_recv_u2lb <= 0;
		lfps_recv_u3 <= 0;
		lfps_recv_active <= 0;
		// lfps burst begin
		if(~port_rx_elecidle_2 ) begin
			rc <= 0;
			lfps_recv_state <= LFPS_RECV_1;
		end
	end
	LFPS_RECV_1: begin 
		// lfps burst end

		// detect WarmReset by seeing if LFPS continues past tResetDelay.
		// RX electrical idle is never asserted while 8b/10b data flows, so in
		// any state where the link carries data (U0, Recovery, Polling after
		// LFPS, Hot Reset, Loopback, Compliance) this counter would reach
		// tResetDelay after 30 ms of normal traffic and drive the transmitter
		// into LFPS in the middle of U0 (board evidence 2026-10-29: the link
		// left U0 at exactly 29.99 ms on every load). Warm Reset is only
		// acknowledged where the receiver is in an LFPS-signalling state.
		if(rc > LFPS_RESET_DELAY && lfps_warm_reset_window) begin
			// want to send LFPS to signal we acknowledge the WarmReset
			// N.B. per spec this is not acceptable during SS.Disabled
			if(~port_rx_elecidle_2) lfps_send_reset_local <= 1;
		end

		if(rc == LFPS_U1EXIT_MIN && ltssm_state == LT_U1 ) begin
			// link partner is sending U1Exit handshake, reciprocate
			lfps_recv_active <= 1;
			lfps_recv_poll_u1 <= 1;
		end

		if(rc == LFPS_U2LBEXIT_MIN &&
		   (ltssm_state == LT_U2 || ltssm_state == LT_LOOPBACK_ACTIVE)) begin
			// link partner is sending U2/LBExit handshake, reciprocate.
			// LOOPBACK_ACTIVE must also see it: the partner ends a loopback
			// test with Loopback.Exit LFPS, and gating this on LT_U2 alone
			// meant the exit could never be observed.
			lfps_recv_active <= 1;
			lfps_recv_u2lb <= 1;
		end

		if(rc == LFPS_U3WAKEUP_MIN && ltssm_state == LT_U3 ) begin
			// link partner is sending U3 wakeup, reciprocate
			lfps_recv_active <= 1;
			lfps_recv_u3 <= 1;
		end

		// wait for rising edge
		if(port_rx_elecidle_2) begin
			lfps_recv_state <= LFPS_IDLE;
			lfps_recv_active <= 1;

			// reset these by default
			lfps_recv_poll_u1_prev <= 0;
			// lfps_recv_ping_prev <= 0;

			ric <= 0;

			if(rc >= LFPS_POLLING_MIN && rc < LFPS_POLLING_MAX) begin
				// Polling.LFPS (or U1.Exit)
				if(lfps_recv_poll_u1_prev) begin
					// we've received this once already
					// now check burst length parameters
					if(ric >= LFPS_BURST_POLL_MIN && ric < LFPS_BURST_POLL_MAX)
						lfps_recv_poll_u1 <= 1;
				end else
					lfps_recv_active <= 0;

				lfps_recv_poll_u1_prev <= 1;
				ric <= 0;
			end else if(rc >= LFPS_PING_MIN && rc < LFPS_PING_MAX) begin
				// Ping.LFPS
				if(lfps_recv_ping_prev) begin
					// we've received this once already
					// now check burst length parameters
					// if(ric >= LFPS_BURST_PING_MIN && ric < LFPS_BURST_PING_MAX)
						lfps_recv_ping <= 1;
						lfps_recv_ping_prev <= 0;
				end else begin
					lfps_recv_active <= 0;
					lfps_recv_ping_prev <= 1;
				end
                
                // lfps_recv_ping <= 1;
				// lfps_recv_ping_prev <= 1;
				ric <= 0;
			end else if(rc >= LFPS_RESET_MIN && rc < LFPS_RESET_MAX && lfps_warm_reset_window) begin
				// WarmReset (a data burst ending with electrical idle after
				// 80-120 ms of traffic is not an LFPS.WarmReset)
				lfps_recv_reset <= 1;
			//end else if(rc >= LFPS_U1EXIT_MIN && rc < LFPS_U1EXIT_MAX) begin
				// U1.Exit
			//	lfps_recv_poll_u1 <= 1;
			//end else if(rc >= LFPS_U2LBEXIT_MIN && rc < LFPS_U2LBEXIT_MAX) begin
				// U2/Loopback.Exit
			//	lfps_recv_u2lb <= 1;
			//end else if(rc >= LFPS_U3WAKEUP_MIN && rc < LFPS_U3WAKEUP_MAX) begin
				// U3.Wakeup
			//	lfps_recv_u3 <= 1;
			end else begin
				// invalid burst
				//lfps_recv_state <= LFPS_IDLE;
				lfps_recv_active <= 0;
			end
		end
	end
	LFPS_RECV_2: begin
		// just wait for end of host LFPS to squelch generation of erroneous transfers
		if(port_rx_elecidle_2) begin
			ric <= 0;
			lfps_recv_state <= LFPS_IDLE;
		end
	end
	LFPS_RECV_3: begin
	end
	default: lfps_recv_state <= LFPS_RESET;
	endcase

	if(go_disabled) begin
		// SS.Disabled
		state <= LT_SS_DISABLED;
	end

	//if(hot_reset && state != LT_SS_DISABLED) begin
		// Hot Reset (TS2 Reset bit)
	//	dc <= 0;
	//	state <= LT_HOTRESET;
	//end

	if(lfps_recv_reset && state != LT_SS_DISABLED && state != LT_RX_DETECT_RESET) begin
		// Warm Reset (LFPS)
		warm_reset <= 1;
		state <= LT_RX_DETECT_RESET;
	end

	if(~reset_n | ~vbus_present_2) begin
		// reset
		state <= LT_RESET;
		lfps_send_state <= LFPS_RESET;
		lfps_recv_state <= LFPS_RESET;
	end
end

`ifdef USB3_LFPS_TRACE_INLINE
	// ------------------------------------------------------------------
	// Read-only LFPS trace window. This block never drives LTSSM state,
	// power, electrical idle, or LFPS outputs. It records the first
	// Polling.LFPS window and freezes the record on its exit.
	// ------------------------------------------------------------------
	always @(posedge local_clk or negedge reset_n) begin
		if (!reset_n) begin
			lfps_window_d <= 0;
			lfps_dbg_freeze_valid <= 0;
			lfps_dbg_exit_reason <= 0;
			lfps_dbg_cmd_seen <= 0;
			lfps_dbg_raw_activity_seen <= 0;
			lfps_dbg_raw_edge_sat <= 0;
			lfps_dbg_2ff_edge_sat <= 0;
			lfps_dbg_rc_sat <= 0;
			lfps_dbg_ric_sat <= 0;
			lfps_dbg_ack_sat <= 0;
			lfps_dbg_recv_poll_sat <= 0;
			lfps_dbg_ack_cnt <= 0;
			lfps_dbg_recv_poll_cnt <= 0;
			lfps_dbg_ctrl_edges <= 0;
			lfps_dbg_2ff_edges <= 0;
			lfps_dbg_last_rc <= 0;
			lfps_dbg_last_ric <= 0;
			lfps_dbg_raw_prev <= 0;
			lfps_dbg_2ff_prev <= 0;
			hold_exit_reason <= 0;
			hold_sent <= 0;
			hold_received <= 0;
			hold_sent_after <= 0;
			hold_ack_cnt <= 0;
			hold_recv_poll_cnt <= 0;
			hold_ctrl_edges <= 0;
			hold_2ff_edges <= 0;
			hold_last_rc <= 0;
			hold_last_ric <= 0;
			hold_ltssm <= 0;
			hold_power_down <= 0;
			hold_tx_elec <= 0;
			hold_ctrl_port_elec <= 0;
			hold_ctrl_2ff_elec <= 0;
			hold_recv_state <= 0;
			hold_send_state <= 0;
			hold_cmd_seen <= 0;
			hold_raw_activity_seen <= 0;
			hold_raw_edge_sat <= 0;
			hold_2ff_edge_sat <= 0;
			hold_rc_sat <= 0;
			hold_ric_sat <= 0;
			hold_ack_sat <= 0;
			hold_recv_poll_sat <= 0;
		end else begin
			lfps_window_d <= (state == LT_POLLING_LFPS);

			if ((state == LT_POLLING_LFPS) && !lfps_window_d) begin
				// arm a new Polling.LFPS window
				lfps_dbg_freeze_valid <= 0;
				lfps_dbg_exit_reason <= 0;
				lfps_dbg_cmd_seen <= 0;
				lfps_dbg_raw_activity_seen <= 0;
				lfps_dbg_raw_edge_sat <= 0;
				lfps_dbg_2ff_edge_sat <= 0;
				lfps_dbg_rc_sat <= 0;
				lfps_dbg_ric_sat <= 0;
				lfps_dbg_ack_sat <= 0;
				lfps_dbg_recv_poll_sat <= 0;
				lfps_dbg_ack_cnt <= 0;
				lfps_dbg_recv_poll_cnt <= 0;
				lfps_dbg_ctrl_edges <= 0;
				lfps_dbg_2ff_edges <= 0;
				lfps_dbg_last_rc <= 0;
				lfps_dbg_last_ric <= 0;
				lfps_dbg_raw_prev <= port_rx_elecidle;
				lfps_dbg_2ff_prev <= port_rx_elecidle_2;
			end else if (state == LT_POLLING_LFPS) begin
				if (lfps_send_ack) begin
					if (lfps_dbg_ack_cnt == 12'hFFF)
						lfps_dbg_ack_sat <= 1;
					else
						lfps_dbg_ack_cnt <= lfps_dbg_ack_cnt + 1'b1;
				end
				if (lfps_recv_poll_u1) begin
					if (lfps_dbg_recv_poll_cnt == 12'hFFF)
						lfps_dbg_recv_poll_sat <= 1;
					else
						lfps_dbg_recv_poll_cnt <= lfps_dbg_recv_poll_cnt + 1'b1;
				end
				if (lfps_send_poll | lfps_send_poll_local)
					lfps_dbg_cmd_seen <= 1;
				if (port_rx_elecidle != lfps_dbg_raw_prev) begin
					lfps_dbg_raw_activity_seen <= 1;
					if (lfps_dbg_ctrl_edges == 12'hFFF)
						lfps_dbg_raw_edge_sat <= 1;
					else
						lfps_dbg_ctrl_edges <= lfps_dbg_ctrl_edges + 1'b1;
				end
				if (port_rx_elecidle_2 != lfps_dbg_2ff_prev) begin
					if (lfps_dbg_2ff_edges == 12'hFFF)
						lfps_dbg_2ff_edge_sat <= 1;
					else
						lfps_dbg_2ff_edges <= lfps_dbg_2ff_edges + 1'b1;
				end
				lfps_dbg_raw_prev <= port_rx_elecidle;
				lfps_dbg_2ff_prev <= port_rx_elecidle_2;
				if (lfps_recv_state == LFPS_RECV_1 && port_rx_elecidle_2) begin
					if (rc > 12'hFFF) begin
						lfps_dbg_last_rc <= 12'hFFF;
						lfps_dbg_rc_sat <= 1;
					end else
						lfps_dbg_last_rc <= rc[11:0];
					if (ric > 12'hFFF) begin
						lfps_dbg_last_ric <= 12'hFFF;
						lfps_dbg_ric_sat <= 1;
					end else
						lfps_dbg_last_ric <= ric[11:0];
				end
			end else if (lfps_window_d && (state != LT_POLLING_LFPS)) begin
				// freeze the completed Polling.LFPS window
				hold_exit_reason <= (state == LT_COMPLIANCE) ? 2'd1 :
					((state == LT_POLLING_RXEQ_0 || state == LT_POLLING_RXEQ_1) ? 2'd2 : 2'd3);
				hold_sent <= polling_lfps_sent;
				hold_received <= polling_lfps_received;
				hold_sent_after <= polling_lfps_sent_after_recv;
				hold_ack_cnt <= lfps_dbg_ack_cnt;
				hold_recv_poll_cnt <= lfps_dbg_recv_poll_cnt;
				hold_ctrl_edges <= lfps_dbg_ctrl_edges;
				hold_2ff_edges <= lfps_dbg_2ff_edges;
				hold_last_rc <= lfps_dbg_last_rc;
				hold_last_ric <= lfps_dbg_last_ric;
				hold_ltssm <= state;
				hold_power_down <= port_power_down;
				hold_tx_elec <= port_tx_elecidle;
				hold_ctrl_port_elec <= port_rx_elecidle;
				hold_ctrl_2ff_elec <= port_rx_elecidle_2;
				hold_recv_state <= lfps_recv_state;
				hold_send_state <= lfps_send_state;
				hold_cmd_seen <= lfps_dbg_cmd_seen;
				hold_raw_activity_seen <= lfps_dbg_raw_activity_seen;
				hold_raw_edge_sat <= lfps_dbg_raw_edge_sat;
				hold_2ff_edge_sat <= lfps_dbg_2ff_edge_sat;
				hold_rc_sat <= lfps_dbg_rc_sat;
				hold_ric_sat <= lfps_dbg_ric_sat;
				hold_ack_sat <= lfps_dbg_ack_sat;
				hold_recv_poll_sat <= lfps_dbg_recv_poll_sat;
				lfps_dbg_freeze_valid <= 1;
			end
		end
	end

	// Fixed-width read-only LFPS trace. Bit positions are bound to
	// usb3_lfps_trace_v1_schema.json (128 bits, magic 0xA7). Bit 26 is
	// intentionally 0 here and is overridden by the real GTP primitive
	// RXELECIDLE at the top level.
	wire [11:0] trace_recv_poll_cnt = lfps_dbg_freeze_valid ? hold_recv_poll_cnt : lfps_dbg_recv_poll_cnt;
	wire [4:0]  trace_recv_state    = lfps_dbg_freeze_valid ? hold_recv_state : lfps_recv_state;
	wire [4:0]  trace_send_state    = lfps_dbg_freeze_valid ? hold_send_state : lfps_send_state;
	assign dbg_lfps[7:0]   = 8'hA7;
	assign dbg_lfps[8]     = lfps_dbg_freeze_valid;
	assign dbg_lfps[9]     = lfps_dbg_freeze_valid ? (hold_exit_reason == 2'd1) : (state == LT_COMPLIANCE);
	assign dbg_lfps[10]    = lfps_dbg_freeze_valid ? hold_cmd_seen : lfps_dbg_cmd_seen;
	assign dbg_lfps[11]    = lfps_dbg_freeze_valid ? hold_raw_activity_seen : lfps_dbg_raw_activity_seen;
	assign dbg_lfps[12]    = lfps_dbg_freeze_valid ? hold_raw_edge_sat : lfps_dbg_raw_edge_sat;
	assign dbg_lfps[13]    = lfps_dbg_freeze_valid ? hold_2ff_edge_sat : lfps_dbg_2ff_edge_sat;
	assign dbg_lfps[14]    = lfps_dbg_freeze_valid ? hold_rc_sat : lfps_dbg_rc_sat;
	assign dbg_lfps[15]    = lfps_dbg_freeze_valid ? hold_ric_sat : lfps_dbg_ric_sat;
	assign dbg_lfps[20:16] = lfps_dbg_freeze_valid ? hold_ltssm : state;
	assign dbg_lfps[22:21] = lfps_dbg_freeze_valid ? hold_power_down : port_power_down;
	assign dbg_lfps[23]    = lfps_dbg_freeze_valid ? hold_tx_elec : port_tx_elecidle;
	assign dbg_lfps[24]    = lfps_dbg_freeze_valid ? hold_ctrl_port_elec : port_rx_elecidle;
	assign dbg_lfps[25]    = lfps_dbg_freeze_valid ? hold_ctrl_2ff_elec : port_rx_elecidle_2;
	assign dbg_lfps[26]    = 1'b0; // top overrides with raw GTP RXELECIDLE
	assign dbg_lfps[28:27] = lfps_dbg_freeze_valid ? hold_exit_reason : 2'd0;
	assign dbg_lfps[29]    = lfps_send_ack;
	assign dbg_lfps[30]    = lfps_recv_poll_u1;
	assign dbg_lfps[31]    = lfps_dbg_freeze_valid ? hold_ack_sat : lfps_dbg_ack_sat;

	assign dbg_lfps[37:32] = lfps_dbg_freeze_valid ? hold_sent : polling_lfps_sent;
	assign dbg_lfps[41:38] = lfps_dbg_freeze_valid ? hold_received : polling_lfps_received;
	assign dbg_lfps[45:42] = lfps_dbg_freeze_valid ? hold_sent_after : polling_lfps_sent_after_recv;
	assign dbg_lfps[57:46] = lfps_dbg_freeze_valid ? hold_ack_cnt : lfps_dbg_ack_cnt;
	assign dbg_lfps[63:58] = trace_recv_poll_cnt[5:0];
	assign dbg_lfps[69:64] = trace_recv_poll_cnt[11:6];
	assign dbg_lfps[81:70] = lfps_dbg_freeze_valid ? hold_ctrl_edges : lfps_dbg_ctrl_edges; // top override = raw GTP edges
	assign dbg_lfps[93:82] = lfps_dbg_freeze_valid ? hold_2ff_edges : lfps_dbg_2ff_edges;
	assign dbg_lfps[95:94] = 2'b00;
	assign dbg_lfps[98:96] = trace_recv_state[2:0];
	assign dbg_lfps[102:99] = trace_send_state[3:0];
	assign dbg_lfps[114:103] = lfps_dbg_freeze_valid ? hold_last_rc : lfps_dbg_last_rc;
	assign dbg_lfps[126:115] = lfps_dbg_freeze_valid ? hold_last_ric : lfps_dbg_last_ric;
	assign dbg_lfps[127] = lfps_dbg_freeze_valid ? hold_recv_poll_sat : lfps_dbg_recv_poll_sat;
`endif

	usb3_lfps_trace u_lfps_trace (
		.clk                        (local_clk),
		.reset_n                    (reset_n),
		.state                      (state),
		.lfps_recv_state            (lfps_recv_state),
		.lfps_send_state            (lfps_send_state),
		.polling_lfps_sent          (polling_lfps_sent),
		.polling_lfps_received      (polling_lfps_received),
		.polling_lfps_sent_after_recv(polling_lfps_sent_after_recv),
		.lfps_send_ack              (lfps_send_ack),
		.lfps_recv_poll_u1          (lfps_recv_poll_u1),
		.lfps_send_poll             (lfps_send_poll),
		.lfps_send_poll_local       (lfps_send_poll_local),
		.port_rx_elecidle           (port_rx_elecidle),
		.port_rx_elecidle_2         (port_rx_elecidle_2),
		.rc                         (rc),
		.ric                        (ric),
		.port_power_down            (port_power_down),
		.port_tx_elecidle           (port_tx_elecidle),
		.dbg_lfps                   (dbg_lfps)
	);

endmodule
