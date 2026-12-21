// SuperSpeedPlus LFPS signaling (USB 3.2 6.9.4.2, 6.9.5.2): Polling.LFPS
// binary representation (SCD1/SCD2) and LFPS Based PWM Messaging (LBPM).
// Rewritten from usb3_pipe (enjoy-digital, BSD-2) LFPSRXFrontEnd,
// SCDGenerator, SCDChecker, LBPMGenerator, LBPMChecker; timers computed as
// round(t * CLK_HZ / TIMER_SCALE) with the reference floors (TIMER_SCALE > 1
// shortens every timer for simulation only).
//
// TX: scd_tx_lfps / lbpm_tx_lfps request LFPS (else electrical idle); the
//     caller ORs them into the LFPS transmitter.
// RX: rx_idle is the transceiver RX electrical idle (asynchronous); it is
//     resynchronized (2 FF) and deglitched (2 identical samples).
`timescale 1ns / 1ps
`default_nettype none

module usb3_g2_lfps_ssp #(
    parameter longint CLK_HZ      = 125000000,
    parameter int     TIMER_SCALE = 1
) (
    input  wire        clk,
    input  wire        rst,
    // RX front end
    input  wire        rx_idle,
    output logic       burst_start,
    output logic       burst_end,
    output logic [31:0] burst,         // last burst length (cycles)
    output logic [31:0] period,        // burst start to burst start (cycles)
    output logic [31:0] gap,           // current electrical idle length
    // SCD generator
    input  wire        scd_enable,
    input  wire [1:0]  scd_mode,       // 0 Polling.LFPS, 1 SCD1, 2 SCD2
    output wire        scd_tx_lfps,
    output logic [15:0] scd_count,
    // SCD checker
    output logic       scd1,
    output logic       scd2,
    output logic       polling,
    output logic       plain,
    // LBPM generator
    input  wire        lbpm_enable,
    input  wire [7:0]  lbpm_data,
    output wire        lbpm_tx_lfps,
    output logic       lbpm_sent,
    output logic [7:0] lbpm_current,
    // LBPM checker
    output logic       lbpm_received,
    output logic [7:0] lbpm_rx_data
);
    // SCD encodings, transmitted LSb first (Table 6-32)
    localparam logic [3:0] SCD1 = 4'b0010;
    localparam logic [3:0] SCD2 = 4'b1101;

    function automatic int cyc(input real t, input int floor_v);
        int v;
        v = int'($rtoi(t * real'(CLK_HZ) / real'(TIMER_SCALE) + 0.5));
        return (v < floor_v) ? floor_v : v;
    endfunction

    localparam int T_BURST    = cyc(1.0e-6, 2);
    localparam int T_REPEAT_0 = cyc(7.5e-6, 2);
    localparam int T_REPEAT_1 = cyc(12.5e-6, 2);
    localparam int T_REPEAT_N = cyc(10.0e-6, 2);
    localparam int T_6US      = cyc(6.0e-6, 2);
    localparam int T_9US      = cyc(9.0e-6, 2);
    localparam int T_11US     = cyc(11.0e-6, 2);
    localparam int T_14US     = cyc(14.0e-6, 2);
    localparam int T_PWM      = cyc(2.2e-6, 6);
    localparam int T_PWM_0    = T_PWM / 3;
    localparam int T_PWM_1    = (2 * T_PWM) / 3;
    localparam int LO0        = (int'(real'(T_PWM) * 0.45 / 2.2) > 1) ? int'($rtoi(real'(T_PWM) * 0.45 / 2.2)) : 1;
    localparam int HI0        = $rtoi(real'(T_PWM) * 0.85 / 2.2) + 1;
    localparam int LO1        = $rtoi(real'(T_PWM) * 1.28 / 2.2);
    localparam int HI1        = $rtoi(real'(T_PWM) * 1.85 / 2.2) + 1;
    localparam int DELIM      = $rtoi(real'(T_PWM) * 1.9 / 2.2);

    // ------------------------------------------------------------------
    // RX front end: resync, deglitch, burst/period/gap measurement
    // ------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) logic idle_m1, idle_m2;
    logic [1:0] idle_reg;
    logic       idle, idle_d;
    logic [31:0] burst_count, period_count;
    always_ff @(posedge clk) begin
        if (rst) begin
            idle_m1 <= 1'b0; idle_m2 <= 1'b0;   // MultiReg reset value 0
            idle_reg <= 2'b11; idle <= 1'b1; idle_d <= 1'b1;
            burst_count <= '0; period_count <= '0; burst <= '0; period <= '0; gap <= '0;
        end else begin
            idle_m1  <= rx_idle;
            idle_m2  <= idle_m1;
            idle_reg <= {idle_m2, idle_reg[1]};
            if (idle_reg == 2'b00)      idle <= 1'b0;
            else if (idle_reg == 2'b11) idle <= 1'b1;
            idle_d <= idle;
            if (period_count != 32'hFFFF_FFFF) period_count <= period_count + 1'b1;
            if (idle) begin
                if (gap != 32'hFFFF_FFFF) gap <= gap + 1'b1;
            end else gap <= '0;
            if (!idle) burst_count <= burst_count + 1'b1;
            if (idle_d && !idle) begin
                period       <= period_count;
                period_count <= 32'd1;
                burst_count  <= 32'd1;
            end
            if (!idle_d && idle) burst <= burst_count;
        end
    end
    assign burst_start = idle_d && !idle;
    assign burst_end   = !idle_d && idle;

    // ------------------------------------------------------------------
    // SCD generator: tBurst 1 us, tRepeat 7.5 us (0) / 12.5 us (1) / 10 us
    // ------------------------------------------------------------------
    logic [1:0]  bit_index;
    logic [31:0] scd_timer;
    wire  [3:0]  scd_sel = (scd_mode == 2'd1) ? SCD1 : SCD2;
    wire         scd_bit = (scd_mode == 2'd1 || scd_mode == 2'd2) ? scd_sel[bit_index] : 1'b0;
    wire  [31:0] repeat_c = (scd_mode == 2'd0) ? 32'(T_REPEAT_N) : scd_bit ? 32'(T_REPEAT_1) : 32'(T_REPEAT_0);
    assign scd_tx_lfps = scd_enable && (scd_timer < 32'(T_BURST));
    always_ff @(posedge clk) begin
        if (rst || !scd_enable) begin
            scd_timer <= '0; bit_index <= '0; scd_count <= '0;
        end else if (scd_timer == repeat_c - 1) begin
            scd_timer <= '0;
            bit_index <= bit_index + 1'b1;
            if (scd_mode == 2'd0 || bit_index == 2'd3) scd_count <= scd_count + 1'b1;
        end else begin
            scd_timer <= scd_timer + 1'b1;
        end
    end

    // ------------------------------------------------------------------
    // SCD checker (burst start to burst start, Table 6-32)
    // ------------------------------------------------------------------
    logic [3:0] bits;
    logic [2:0] valid;
    logic       start_d;
    wire b0 = (period >= 32'(T_6US))  && (period <= 32'(T_9US));
    wire b1 = (period >= 32'(T_11US)) && (period <= 32'(T_14US));
    wire in_win = (period >= 32'(T_6US)) && (period <= 32'(T_14US));
    always_ff @(posedge clk) begin
        if (rst) begin
            bits <= '0; valid <= '0; start_d <= 1'b0;
            scd1 <= 1'b0; scd2 <= 1'b0; polling <= 1'b0; plain <= 1'b0;
        end else begin
            start_d <= burst_start;
            scd1 <= 1'b0; scd2 <= 1'b0; polling <= 1'b0; plain <= 1'b0;
            if (start_d) begin
                polling <= in_win;
                if (b0 || b1) begin
                    bits <= {b1, bits[3:1]};
                    if (valid != 3'd4) valid <= valid + 1'b1;
                    if (valid >= 3'd3) begin
                        scd1 <= ({b1, bits[3:1]} == SCD1);
                        scd2 <= ({b1, bits[3:1]} == SCD2);
                    end
                end else begin
                    valid <= '0;
                    plain <= in_win;
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // LBPM generator: delimiter (LFPS tPWM, EI tPWM), 8 bits LSb first
    // (tPWM 2.2 us: 0 = 1/3 LFPS, 1 = 2/3 LFPS)
    // ------------------------------------------------------------------
    logic [31:0] l_timer;
    logic [3:0]  l_index;          // 0 delimiter, 1..8 bits
    logic        l_phase;
    wire         l_bit = (l_index >= 4'd1 && l_index <= 4'd8) ? lbpm_current[l_index - 4'd1] : 1'b0;
    assign lbpm_tx_lfps = !lbpm_enable ? 1'b0 :
                          (l_index == 4'd0) ? !l_phase :
                          (l_timer < (l_bit ? 32'(T_PWM_1) : 32'(T_PWM_0)));
    always_ff @(posedge clk) begin
        if (rst) begin
            l_timer <= '0; l_index <= '0; l_phase <= 1'b0; lbpm_sent <= 1'b0; lbpm_current <= '0;
        end else begin
            lbpm_sent <= 1'b0;
            if (!lbpm_enable) begin
                l_timer <= '0; l_index <= '0; l_phase <= 1'b0; lbpm_current <= lbpm_data;
            end else if (l_timer == 32'(T_PWM - 1)) begin
                l_timer <= '0;
                if (l_index == 4'd0) begin
                    l_phase <= ~l_phase;
                    if (l_phase) l_index <= 4'd1;
                end else if (l_index == 4'd8) begin
                    l_index      <= 4'd0;
                    lbpm_sent    <= 1'b1;
                    lbpm_current <= lbpm_data;
                end else begin
                    l_index <= l_index + 1'b1;
                end
            end else begin
                l_timer <= l_timer + 1'b1;
            end
        end
    end

    // ------------------------------------------------------------------
    // LBPM checker (receive windows of Table 6-33)
    // ------------------------------------------------------------------
    logic [7:0] shift;
    logic [3:0] count;
    logic       started, end_d;
    wire is0 = (burst >= 32'(LO0)) && (burst <= 32'(HI0));
    wire is1 = (burst >= 32'(LO1)) && (burst <= 32'(HI1));
    wire isd = (burst >= 32'(DELIM));
    always_ff @(posedge clk) begin
        if (rst) begin
            shift <= '0; count <= '0; started <= 1'b0; end_d <= 1'b0;
            lbpm_received <= 1'b0; lbpm_rx_data <= '0;
        end else begin
            end_d <= burst_end;
            lbpm_received <= 1'b0;
            if (gap > 32'(3 * T_PWM)) started <= 1'b0;
            if (end_d) begin
                if (isd) begin
                    if (started && count == 4'd8) begin
                        lbpm_received <= 1'b1;
                        lbpm_rx_data  <= shift;
                    end
                    started <= 1'b1;
                    count   <= '0;
                end else if (started && (is0 || is1) && count != 4'd8) begin
                    shift <= {is1, shift[7:1]};
                    count <= count + 1'b1;
                end else begin
                    started <= 1'b0;
                end
            end
        end
    end
endmodule

`default_nettype wire
