`timescale 1ns/1ps
module tb_bridge;
reg clk=0; always #5 clk=~clk;
reg rst_n=0,w_wren=0,w_open=0,r_rden=0,r_open=0;
reg [31:0] w_data=0,rd_data=0;
reg wr_ready=0,rd_accept=0,rd_valid=0,rd_ready=1;
wire w_full,r_empty,r_eof,wr_valid,rd_req;
wire [31:0] r_data,wr_data;
wire [22:0] wr_addr,rd_addr;
psram_usb_bridge dut(.bus_clk(clk),.rst_n(rst_n),
 .w_wren(w_wren),.w_data(w_data),.w_full(w_full),.w_open(w_open),
 .r_rden(r_rden),.r_data(r_data),.r_empty(r_empty),.r_eof(r_eof),.r_open(r_open),
 .wr_addr(wr_addr),.wr_data(wr_data),.wr_valid(wr_valid),.wr_ready(wr_ready),
 .rd_addr(rd_addr),.rd_req(rd_req),.rd_accept(rd_accept),
 .rd_data(rd_data),.rd_valid(rd_valid),.rd_ready(rd_ready));
task reset_dut;
begin
 @(negedge clk); rst_n=0;w_wren=0;w_open=0;r_open=0;rd_valid=0;rd_accept=0;wr_ready=0;
 repeat(2) @(negedge clk);rst_n=1;
end
endtask
integer sent_count,cycle_index;
initial begin
 reset_dut();w_open=1;sent_count=0;
 for(cycle_index=0;cycle_index<32;cycle_index=cycle_index+1) begin
  @(negedge clk);w_wren=(!w_full && sent_count<8);w_data=32'hA0000000+sent_count;
  @(posedge clk);if(w_wren) sent_count=sent_count+1;#1;
 end
 $display("CASE1 compliant_sender accepted_words=%0d wcnt=%0d full=%b issue=%b (required=8)",sent_count,dut.wcnt,w_full,dut.wissue);
 if(sent_count!=1 || !w_full || dut.wissue) $fatal(1,"CASE1 defect signature not reproduced");
 $display("REPRODUCED_DUT_DEFECT CASE1 first_word_backpressure_deadlock");
 reset_dut();w_open=1;
 // Deliberately bypass full only to isolate the hidden first-word defect.
 for(cycle_index=0;cycle_index<8;cycle_index=cycle_index+1) begin
  @(negedge clk);w_wren=1;w_data=32'hB0000000+cycle_index;
  @(posedge clk);#1;
 end
 $display("CASE2 isolated_ignore_full first_word=%08h required=B0000000 valid=%b",wr_data,wr_valid);
 if(wr_data!==32'hB0000007 || !wr_valid) $fatal(1,"CASE2 defect signature not reproduced");
 $display("REPRODUCED_DUT_DEFECT CASE2 eighth_word_sent_as_first");
 reset_dut();r_open=1;
 @(posedge clk);#1;
 @(negedge clk);rd_accept=1;
 @(negedge clk);rd_accept=0;
 for(cycle_index=0;cycle_index<4;cycle_index=cycle_index+1) begin
  rd_valid=1;rd_data=cycle_index;@(posedge clk);#1;
  if(cycle_index<3) @(negedge clk);
 end
 $display("CASE3 returned_words=4 inflight=%b read_ptr=%0d buffer_words=%0d (required inflight=1 ptr=0)",dut.rinflight,dut.rptr,dut.rwc);
 if(dut.rinflight!==0 || dut.rptr!==32 || dut.rwc!==4) $fatal(1,"CASE3 defect signature not reproduced");
 $display("REPRODUCED_DUT_DEFECT CASE3 four_words_finish_eight_word_burst");
 reset_dut();r_open=1;
 @(posedge clk);#1;
 if(!rd_req) $fatal(1,"CASE4 setup did not create request");
 @(negedge clk);r_open=0;
 repeat(3) @(posedge clk);#1;
 $display("CASE4 closed_channel rd_req=%b rd_accept=%b (required req=0)",rd_req,rd_accept);
 if(rd_req!==1) $fatal(1,"CASE4 defect signature not reproduced");
 $display("REPRODUCED_DUT_DEFECT CASE4 closed_channel_request_remains");
 $display("CHECK_COMPLETE reproduced=4; this is NOT a functional PASS of the DUT");
 $finish;
end
initial begin #100000;$fatal(1,"TEST_HARNESS_TIMEOUT");end
endmodule
