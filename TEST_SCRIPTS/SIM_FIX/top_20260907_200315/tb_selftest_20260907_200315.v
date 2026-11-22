`timescale 1ns/1ps
module tb_selftest;
  reg clock=0;
  always #5 clock=~clock;
  wire csn,sclk;
  wire [3:0] io;
  wire [1:0] led;
  wire [7:0] errors;
  integer writes=0,reads=0,returned=0;
  psram_selftest_top dut(.sys_clk(clock),.psram_csn(csn),.psram_sclk(sclk),.psram_io(io),.led(led));
  psram_qspi_model #(.MEM_BYTES(4096),.VERBOSE(0),.TPU_US(1)) memory_model(
    .csn(csn),.clk(sclk),.io(io),.dbg_cmd(),.dbg_cmd_valid(),.protocol_errs(errors));
  always @(posedge clock) if(dut.rst_n) begin
    if(dut.wr_valid && dut.wr_ready) writes=writes+1;
    if(dut.rd_accept) reads=reads+1;
    if(dut.rd_valid && dut.rd_ready) returned=returned+1;
  end
  initial begin
    // Functional clock stub receives 100 MHz. Skip POR delay only.
    repeat(10) @(negedge clock);
    force dut.por=20'd500000;
    @(negedge clock); release dut.por;
    wait(dut.st==6 || dut.st==7);
    @(negedge clock);
    if(dut.st!==6 || writes!=64 || reads!=8 || returned!=64 || errors!==0 || dut.dbg_info!==0)
      $fatal(1,"SELFTEST_FAIL state=%0d writes=%0d reads=%0d returned=%0d errors=%0d dbg=%h",dut.st,writes,reads,returned,errors,dut.dbg_info);
    $display("SELFTEST_REGRESSION_PASS writes=%0d requests=%0d returned=%0d protocol_errors=%0d",writes,reads,returned,errors);
    $finish;
  end
  initial begin #2000000; $fatal(1,"SELFTEST_TIMEOUT state=%0d",dut.st); end
endmodule
