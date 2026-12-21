`timescale 1ns / 1ps
`default_nettype none
// Read-only LFPS Polling window trace. This module has diagnostic outputs only;
// it never drives state, power, electrical idle, or LFPS decisions. The held
// record freezes at Polling.LFPS exit so Compliance/noise cannot overwrite the
// first window. Bit positions are bound to usb3_lfps_trace_v1_schema.json.
module usb3_lfps_trace (
    input  wire        clk,
    input  wire        reset_n,
    input  wire [4:0]  state,
    input  wire [4:0]  lfps_recv_state,
    input  wire [4:0]  lfps_send_state,
    input  wire [5:0]  polling_lfps_sent,
    input  wire [3:0]  polling_lfps_received,
    input  wire [3:0]  polling_lfps_sent_after_recv,
    input  wire        lfps_send_ack,
    input  wire        lfps_recv_poll_u1,
    input  wire        lfps_send_poll,
    input  wire        lfps_send_poll_local,
    input  wire        port_rx_elecidle,
    input  wire        port_rx_elecidle_2,
    input  wire [25:0] rc,
    input  wire [25:0] ric,
    input  wire [1:0]  port_power_down,
    input  wire        port_tx_elecidle,
    output wire [127:0] dbg_lfps
);
    localparam [4:0] LT_POLLING_LFPS   = 5'd10;
    localparam [4:0] LT_POLLING_RXEQ_0 = 5'd11;
    localparam [4:0] LT_POLLING_RXEQ_1 = 5'd12;
    localparam [4:0] LT_COMPLIANCE     = 5'd20;
    localparam [4:0] LFPS_RECV_1       = 5'h02;

    reg        lfps_window_d;
    reg        freeze_valid;
    reg [1:0]  exit_reason;
    reg        cmd_seen;
    reg        raw_activity_seen;
    reg        raw_edge_sat;
    reg        edge2_sat;
    reg        rc_sat;
    reg        ric_sat;
    reg        ack_sat;
    reg        recv_poll_sat;
    reg [11:0] ack_cnt;
    reg [11:0] recv_poll_cnt;
    reg [11:0] ctrl_edges;
    reg [11:0] edge2;
    reg [11:0] last_rc;
    reg [11:0] last_ric;
    reg        raw_prev;
    reg        edge2_prev;

    reg [1:0]  hold_exit_reason;
    reg [5:0]  hold_sent;
    reg [3:0]  hold_received;
    reg [3:0]  hold_sent_after;
    reg [11:0] hold_ack_cnt;
    reg [11:0] hold_recv_poll_cnt;
    reg [11:0] hold_ctrl_edges;
    reg [11:0] hold_edge2;
    reg [11:0] hold_last_rc;
    reg [11:0] hold_last_ric;
    reg [4:0]  hold_ltssm;
    reg [1:0]  hold_power_down;
    reg        hold_tx_elec;
    reg        hold_ctrl_port_elec;
    reg        hold_ctrl_2ff_elec;
    reg [4:0]  hold_recv_state;
    reg [4:0]  hold_send_state;
    reg        hold_cmd_seen;
    reg        hold_raw_activity_seen;
    reg        hold_raw_edge_sat;
    reg        hold_edge2_sat;
    reg        hold_rc_sat;
    reg        hold_ric_sat;
    reg        hold_ack_sat;
    reg        hold_recv_poll_sat;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            lfps_window_d <= 0;
            freeze_valid <= 0;
            exit_reason <= 0;
            cmd_seen <= 0;
            raw_activity_seen <= 0;
            raw_edge_sat <= 0;
            edge2_sat <= 0;
            rc_sat <= 0;
            ric_sat <= 0;
            ack_sat <= 0;
            recv_poll_sat <= 0;
            ack_cnt <= 0;
            recv_poll_cnt <= 0;
            ctrl_edges <= 0;
            edge2 <= 0;
            last_rc <= 0;
            last_ric <= 0;
            raw_prev <= 0;
            edge2_prev <= 0;
        end else begin
            lfps_window_d <= (state == LT_POLLING_LFPS);

            if ((state == LT_POLLING_LFPS) && !lfps_window_d) begin
                freeze_valid <= 0;
                exit_reason <= 0;
                cmd_seen <= 0;
                raw_activity_seen <= 0;
                raw_edge_sat <= 0;
                edge2_sat <= 0;
                rc_sat <= 0;
                ric_sat <= 0;
                ack_sat <= 0;
                recv_poll_sat <= 0;
                ack_cnt <= 0;
                recv_poll_cnt <= 0;
                ctrl_edges <= 0;
                edge2 <= 0;
                last_rc <= 0;
                last_ric <= 0;
                raw_prev <= port_rx_elecidle;
                edge2_prev <= port_rx_elecidle_2;
            end else if (state == LT_POLLING_LFPS) begin
                if (lfps_send_ack) begin
                    if (ack_cnt == 12'hFFF)
                        ack_sat <= 1;
                    else
                        ack_cnt <= ack_cnt + 1'b1;
                end
                if (lfps_recv_poll_u1) begin
                    if (recv_poll_cnt == 12'hFFF)
                        recv_poll_sat <= 1;
                    else
                        recv_poll_cnt <= recv_poll_cnt + 1'b1;
                end
                if (lfps_send_poll | lfps_send_poll_local)
                    cmd_seen <= 1;
                if (port_rx_elecidle != raw_prev) begin
                    raw_activity_seen <= 1;
                    if (ctrl_edges == 12'hFFF)
                        raw_edge_sat <= 1;
                    else
                        ctrl_edges <= ctrl_edges + 1'b1;
                end
                if (port_rx_elecidle_2 != edge2_prev) begin
                    if (edge2 == 12'hFFF)
                        edge2_sat <= 1;
                    else
                        edge2 <= edge2 + 1'b1;
                end
                raw_prev <= port_rx_elecidle;
                edge2_prev <= port_rx_elecidle_2;
                if (lfps_recv_state == LFPS_RECV_1 && port_rx_elecidle_2) begin
                    if (rc > 12'hFFF) begin
                        last_rc <= 12'hFFF;
                        rc_sat <= 1;
                    end else
                        last_rc <= rc[11:0];
                    if (ric > 12'hFFF) begin
                        last_ric <= 12'hFFF;
                        ric_sat <= 1;
                    end else
                        last_ric <= ric[11:0];
                end
            end else if (lfps_window_d && (state != LT_POLLING_LFPS)) begin
                hold_exit_reason <= (state == LT_COMPLIANCE) ? 2'd1 :
                    ((state == LT_POLLING_RXEQ_0 || state == LT_POLLING_RXEQ_1) ? 2'd2 : 2'd3);
                hold_sent <= polling_lfps_sent;
                hold_received <= polling_lfps_received;
                hold_sent_after <= polling_lfps_sent_after_recv;
                hold_ack_cnt <= ack_cnt;
                hold_recv_poll_cnt <= recv_poll_cnt;
                hold_ctrl_edges <= ctrl_edges;
                hold_edge2 <= edge2;
                hold_last_rc <= last_rc;
                hold_last_ric <= last_ric;
                hold_ltssm <= state;
                hold_power_down <= port_power_down;
                hold_tx_elec <= port_tx_elecidle;
                hold_ctrl_port_elec <= port_rx_elecidle;
                hold_ctrl_2ff_elec <= port_rx_elecidle_2;
                hold_recv_state <= lfps_recv_state;
                hold_send_state <= lfps_send_state;
                hold_cmd_seen <= cmd_seen;
                hold_raw_activity_seen <= raw_activity_seen;
                hold_raw_edge_sat <= raw_edge_sat;
                hold_edge2_sat <= edge2_sat;
                hold_rc_sat <= rc_sat;
                hold_ric_sat <= ric_sat;
                hold_ack_sat <= ack_sat;
                hold_recv_poll_sat <= recv_poll_sat;
                freeze_valid <= 1;
            end
        end
    end

    wire [11:0] trace_recv_poll_cnt = freeze_valid ? hold_recv_poll_cnt : recv_poll_cnt;
    wire [4:0]  trace_recv_state    = freeze_valid ? hold_recv_state : lfps_recv_state;
    wire [4:0]  trace_send_state    = freeze_valid ? hold_send_state : lfps_send_state;

    assign dbg_lfps[7:0]    = 8'hA7;
    assign dbg_lfps[8]      = freeze_valid;
    assign dbg_lfps[9]      = freeze_valid ? (hold_exit_reason == 2'd1) : (state == LT_COMPLIANCE);
    assign dbg_lfps[10]     = freeze_valid ? hold_cmd_seen : cmd_seen;
    assign dbg_lfps[11]     = freeze_valid ? hold_raw_activity_seen : raw_activity_seen;
    assign dbg_lfps[12]     = freeze_valid ? hold_raw_edge_sat : raw_edge_sat;
    assign dbg_lfps[13]     = freeze_valid ? hold_edge2_sat : edge2_sat;
    assign dbg_lfps[14]     = freeze_valid ? hold_rc_sat : rc_sat;
    assign dbg_lfps[15]     = freeze_valid ? hold_ric_sat : ric_sat;
    assign dbg_lfps[20:16]  = freeze_valid ? hold_ltssm : state;
    assign dbg_lfps[22:21]  = freeze_valid ? hold_power_down : port_power_down;
    assign dbg_lfps[23]     = freeze_valid ? hold_tx_elec : port_tx_elecidle;
    assign dbg_lfps[24]     = freeze_valid ? hold_ctrl_port_elec : port_rx_elecidle;
    assign dbg_lfps[25]     = freeze_valid ? hold_ctrl_2ff_elec : port_rx_elecidle_2;
    assign dbg_lfps[26]     = 1'b0; // top overrides with raw GTP RXELECIDLE
    assign dbg_lfps[28:27]  = freeze_valid ? hold_exit_reason : 2'd0;
    assign dbg_lfps[29]     = lfps_send_ack;
    assign dbg_lfps[30]     = lfps_recv_poll_u1;
    assign dbg_lfps[31]     = freeze_valid ? hold_ack_sat : ack_sat;

    assign dbg_lfps[37:32]  = freeze_valid ? hold_sent : polling_lfps_sent;
    assign dbg_lfps[41:38]  = freeze_valid ? hold_received : polling_lfps_received;
    assign dbg_lfps[45:42]  = freeze_valid ? hold_sent_after : polling_lfps_sent_after_recv;
    assign dbg_lfps[57:46]  = freeze_valid ? hold_ack_cnt : ack_cnt;
    assign dbg_lfps[63:58]  = trace_recv_poll_cnt[5:0];
    assign dbg_lfps[69:64]  = trace_recv_poll_cnt[11:6];
    assign dbg_lfps[81:70]  = freeze_valid ? hold_ctrl_edges : ctrl_edges; // top override = raw GTP edges
    assign dbg_lfps[93:82]  = freeze_valid ? hold_edge2 : edge2;
    assign dbg_lfps[95:94]  = 2'b00;
    assign dbg_lfps[98:96]  = trace_recv_state[2:0];
    assign dbg_lfps[102:99] = trace_send_state[3:0];
    assign dbg_lfps[114:103]= freeze_valid ? hold_last_rc : last_rc;
    assign dbg_lfps[126:115]= freeze_valid ? hold_last_ric : last_ric;
    assign dbg_lfps[127]    = freeze_valid ? hold_recv_poll_sat : recv_poll_sat;

endmodule

`default_nettype wire
