`timescale 1ns/1ps
module tb_selftest_connectivity;
  reg clk100=0;
  always #5 clk100=~clk100;
  wire csn,sclk;
  wire [3:0] io;
  wire [1:0] led;
  wire [7:0] model_cmd,model_errors;
  wire model_cmd_valid;
  integer accepted_write_beats=0,accepted_read_requests=0,data_commands=0;
  reg fsm_write_seen=0;
  psram_selftest_top dut(.sys_clk(clk100),.psram_csn(csn),.psram_sclk(sclk),.psram_io(io),.led(led));
  psram_qspi_model #(.MEM_BYTES(4096),.VERBOSE(0)) memory_model(
    .csn(csn),.clk(sclk),.io(io),.dbg_cmd(model_cmd),.dbg_cmd_valid(model_cmd_valid),.protocol_errs(model_errors));
  always @(posedge clk100) begin
    if(dut.wv===1'b1) fsm_write_seen<=1;
    if(dut.wr_valid===1'b1 && dut.wr_ready===1'b1) accepted_write_beats<=accepted_write_beats+1;
    if(dut.rd_accept===1'b1) accepted_read_requests<=accepted_read_requests+1;
  end
  always @(posedge model_cmd_valid)
    if(model_cmd==8'h38 || model_cmd==8'heb) data_commands=data_commands+1;
  initial begin
    // Skip only the 5 ms POR delay after allowing real reset clocks.
    // Native/Core/PHY/model and all FSM-to-Native signals remain unmodified.
    repeat(10) @(negedge clk100);
    force dut.por=20'd500000;
    @(negedge clk100); release dut.por;
    wait(dut.init_done===1'b1);
    $display("INIT_COMPLETED time=%0t dbg_info=%h model_errors=%0d",$time,dut.dbg_info,model_errors);
    repeat(500) @(negedge clk100);
    $display("OBSERVATION state=%0d fsm_write_seen=%b native_wr_valid=%b native_rd_req=%b native_wr_len=%b native_rd_len=%b",dut.st,fsm_write_seen,dut.wr_valid,dut.rd_req,dut.wr_len,dut.rd_len);
    $display("OBSERVATION accepted_write_beats=%0d accepted_read_requests=%0d memory_data_commands=%0d",accepted_write_beats,accepted_read_requests,data_commands);
    if(fsm_write_seen && accepted_write_beats==0 && accepted_read_requests==0 && data_commands==0 && dut.wr_valid===1'bx && dut.rd_req===1'bx)
      $fatal(1,"REPRODUCED_SELFTEST_DISCONNECTED: FSM ran but Native inputs remain X and no PSRAM data transaction occurs");
    $fatal(2,"UNEXPECTED_RESULT: review observations before drawing a conclusion");
  end
  initial begin #1000000; $fatal(2,"TIMEOUT_BEFORE_EXPECTED_OBSERVATION"); end
endmodule
