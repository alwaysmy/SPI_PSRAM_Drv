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
integer index_value,burst_value,received;
task accept_read;
begin wait(rd_req);@(negedge clk);rd_accept=1;@(negedge clk);rd_accept=0;end
endtask
task send_read(input integer value);
begin rd_valid=1;rd_data=32'hE0000000+value;@(posedge clk);#1;@(negedge clk);rd_valid=0;end
endtask
task pop_read(input integer expected);
begin r_rden=1;@(posedge clk);if(r_empty || r_data!==(32'hE0000000+expected))$fatal(1,"read mismatch %0d %h",expected,r_data);#1;@(negedge clk);r_rden=0;end
endtask
initial begin
 reset_dut();w_open=1;
 for(index_value=0;index_value<8;index_value=index_value+1)begin
  @(negedge clk);w_wren=1;w_data=index_value;@(posedge clk);#1;
 end
 @(negedge clk);w_wren=0;wr_ready=1;
 for(index_value=0;index_value<7;index_value=index_value+1)begin
  @(posedge clk);if(!wr_valid || wr_data!==index_value)$fatal(1,"write order");#1;@(negedge clk);
 end
 w_open=0;@(posedge clk);if(!wr_valid || wr_data!==7)$fatal(1,"write final edge lost");#1;
 if(dut.wptr!==0 || wr_valid || w_full)$fatal(1,"write final-close priority");
 $display("PASS WRITE close_same_edge_as_final_accept ptr_zero");
 reset_dut();r_open=1;accept_read();
 for(index_value=0;index_value<7;index_value=index_value+1)send_read(index_value);
 r_open=0;rd_valid=1;rd_data=32'hE0000007;
 @(posedge clk);#1;
 if(dut.rptr!==0 || dut.rinflight || !r_empty)$fatal(1,"read last-close priority");
 @(negedge clk);rd_valid=0;r_open=1;@(posedge clk);#1;
 if(!rd_req || rd_addr!==0)$fatal(1,"read last-close reopen");
 $display("PASS READ close_same_edge_as_final_return discard_and_reopen_zero");
 reset_dut();r_open=1;wait(rd_req);@(negedge clk);r_open=0;rd_accept=1;
 @(posedge clk);#1;if(!dut.rinflight || !dut.raccepted)$fatal(1,"same-edge accept lost");
 @(negedge clk);rd_accept=0;r_open=1;
 for(index_value=0;index_value<8;index_value=index_value+1)begin
  if(rd_req)$fatal(1,"new request while close draining");send_read(index_value);
  if(!r_empty)$fatal(1,"same-edge accept leaked response");
 end
 $display("PASS READ close_same_edge_as_accept drains_old_transaction");
 reset_dut();r_open=1;
 for(burst_value=0;burst_value<3;burst_value=burst_value+1)begin
  accept_read();for(index_value=0;index_value<8;index_value=index_value+1)send_read(burst_value*8+index_value);
 end
 repeat(6)@(posedge clk);#1;
 if(rd_req || dut.rbuf_occ!==24)$fatal(1,"prefetch exceeded safe capacity");
 @(negedge clk);for(index_value=0;index_value<8;index_value=index_value+1)pop_read(index_value);
 accept_read();
 for(index_value=0;index_value<8;index_value=index_value+1)begin
  rd_valid=1;rd_data=32'hE0000018+index_value;r_rden=1;
  @(posedge clk);if(r_empty || r_data!==(32'hE0000008+index_value))$fatal(1,"simultaneous queue order");#1;
  if(dut.rbuf_occ!==16)$fatal(1,"simultaneous queue count");
  @(negedge clk);rd_valid=0;r_rden=0;
 end
 for(index_value=16;index_value<32;index_value=index_value+1)pop_read(index_value);
 $display("PASS BUFFER saturated_prefetch_24_words concurrent_enqueue_dequeue_capacity_order");
 $display("EDGE_REVIEW_REGRESSION_PASS");$finish;
end
initial begin #1000000;$fatal(1,"EDGE_TIMEOUT");end
endmodule
