`timescale 1ns/1ps
// Functional clock substitution only: test input already runs at 100 MHz.
// Does not validate MMCM timing, FPGA IO or physical ILA acquisition.
module MMCME2_BASE #(
    parameter BANDWIDTH="OPTIMIZED", parameter real CLKIN1_PERIOD=20.0,
    parameter real CLKFBOUT_MULT_F=20.0, parameter integer DIVCLK_DIVIDE=1,
    parameter real CLKOUT0_DIVIDE_F=10.0, parameter STARTUP_WAIT="FALSE"
)(input CLKIN1,CLKFBIN,PWRDWN,RST,
  output CLKFBOUT,CLKFBOUTB,CLKOUT0,CLKOUT0B,CLKOUT1,CLKOUT1B,
  output CLKOUT2,CLKOUT2B,CLKOUT3,CLKOUT3B,CLKOUT4,CLKOUT5,CLKOUT6,
  output reg LOCKED=0);
  assign CLKOUT0=CLKIN1;
  assign CLKFBOUT=CLKIN1;
  assign CLKFBOUTB=~CLKIN1;
  assign CLKOUT0B=~CLKIN1;
  assign {CLKOUT1,CLKOUT1B,CLKOUT2,CLKOUT2B,CLKOUT3,CLKOUT3B,CLKOUT4,CLKOUT5,CLKOUT6}=9'd0;
  initial #30 LOCKED=1;
endmodule
module BUFG(input I,output O); assign O=I; endmodule
module ila_0(input clk,input probe0,input [2:0] probe1,input [7:0] probe2,
             input [31:0] probe3,input [7:0] probe4,input [63:0] probe5,input [1:0] probe6); endmodule
