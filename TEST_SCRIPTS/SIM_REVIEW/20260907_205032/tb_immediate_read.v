`timescale 1ns/1ps
module tb_top_usb;
  reg clock=0;
  always #4 clock=~clock;
  wire csn,sclk;
  wire [3:0] io;
  wire [2:0] led;
  wire [7:0] errors;
  reg host_write_open=0,host_read_open=0,host_write_enable=0,host_read_enable=0;
  reg [31:0] host_write_data=0;
  integer write_index,read_index,wait_cycles;
  integer native_write_words=0,selftest_read_words=0;
  psram_top #(.INIT_US(1),.POR_CYCLES(16)) dut(
    .sys_clk(clock),.psram_csn(csn),.psram_sclk(sclk),.psram_io(io),.led(led),
    .gtx_refclk_p(1'b0),.gtx_refclk_n(1'b0),.gtx_rxp(1'b0),.gtx_rxn(1'b0),.gtx_txp(),.gtx_txn());
  psram_qspi_model #(.MEM_BYTES(4096),.VERBOSE(0),.TCPH_NS(50)) memory_model(
    .csn(csn),.clk(sclk),.io(io),.dbg_cmd(),.dbg_cmd_valid(),.protocol_errs(errors));
  function [31:0] expected_word(input integer index);
    expected_word=32'h9135A000 ^ (index*32'h01010203);
  endfunction
  always @(posedge clock) if(dut.rst_n) begin
    if(dut.wr_valid && dut.wr_ready) native_write_words=native_write_words+1;
    if(!dut.use_bridge && dut.rd_valid && dut.rd_ready) selftest_read_words=selftest_read_words+1;
    if(dut.tst==7) $fatal(1,"TOP_SELFTEST_FAIL beat=%d data=%h",dut.beat_i,dut.rd_data);
  end
  initial begin
    // Replace only the unmodelled XillyUSB user endpoint stimulus.
    // Native, Core, PHY, mux and memory model remain real RTL.
    force dut.u_w_open=host_write_open;
    force dut.u_w_wren=host_write_enable;
    force dut.u_w_data=host_write_data;
    force dut.u_r_open=host_read_open;
    force dut.u_r_rden=host_read_enable;
    wait(dut.rst_n===1'b1);
    @(negedge clock);
    host_write_open=1;
    repeat(8) begin
      @(negedge clock);
      if(dut.w_full!==1'b1) $fatal(1,"HOST_NOT_BLOCKED_DURING_SELFTEST");
    end
    wait(dut.use_bridge===1'b1);
    @(negedge clock);
    if(native_write_words!=64 || selftest_read_words!=64) $fatal(1,"TOP_SELFTEST_COUNTS");
    $display("TOP_SELFTEST_PASS write_words=64 read_words=64");
    for(write_index=0;write_index<32;write_index=write_index+1) begin
      while(dut.w_full!==0) @(negedge clock);
      host_write_data=expected_word(write_index);
      host_write_enable=1;
      @(negedge clock);
      host_write_enable=0;
      repeat(write_index%3) @(negedge clock);
    end
    // Close immediately with the last full block still being sent to Native.
    host_write_open=0;
    @(negedge clock);
    host_write_open=1;
    for(write_index=0;write_index<8;write_index=write_index+1) begin
      while(dut.w_full!==0) @(negedge clock);
      host_write_data=expected_word(write_index)^32'hFFFF0000;
      host_write_enable=1;
      @(negedge clock);
      host_write_enable=0;
    end
    host_write_open=0;
    // Host cannot see internal bridge drain state.
    // Open read immediately after write close, without hierarchical waits.
    @(negedge clock);
    host_read_open=1;
    // Consume a prefix, then close/reopen while prefetch may still be active.
    for(read_index=0;read_index<5;read_index=read_index+1) begin
      while(dut.r_empty!==0) @(negedge clock);
      if(dut.r_data!==(expected_word(read_index)^32'hFFFF0000)) $fatal(1,"PREFIX_MISMATCH index=%0d actual=%h expected=%h",read_index,dut.r_data,expected_word(read_index)^32'hFFFF0000);
      host_read_enable=1;
      @(negedge clock);
      host_read_enable=0;
    end
    host_read_open=0;
    @(negedge clock);
    host_read_open=1;
    for(read_index=0;read_index<32;read_index=read_index+1) begin
      while(dut.r_empty!==0) @(negedge clock);
      repeat(read_index%5) @(negedge clock);
      if(dut.r_data!==(expected_word(read_index)^(read_index<8 ? 32'hFFFF0000 : 32'h0)))
        $fatal(1,"USB_DATA_MISMATCH index=%0d got=%h expected=%h",read_index,dut.r_data,expected_word(read_index));
      host_read_enable=1;
      @(negedge clock);
      host_read_enable=0;
    end
    if(native_write_words!=104 || errors!==0 || dut.dbg_info!==0)
      $fatal(1,"TOP_COUNTS_OR_PROTOCOL words=%0d errors=%0d dbg=%h",native_write_words,errors,dut.dbg_info);
    $display("TOP_USB_REGRESSION_PASS host_write_words=40 host_read_words=37 native_write_words=104 close_reopen=PASS protocol_errors=0");
    $finish;
  end
  initial begin #2000000; $fatal(1,"TOP_TIMEOUT state=%0d writes=%0d read_index=%0d",dut.tst,native_write_words,read_index); end
endmodule

