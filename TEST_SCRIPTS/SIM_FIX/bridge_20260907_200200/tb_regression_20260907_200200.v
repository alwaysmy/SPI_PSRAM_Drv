`timescale 1ns/1ps
module tb_bridge;
reg clk=0; always #5 clk=~clk;
reg rst_n=0,w_wren=0,w_open=0,r_rden=0,r_open=0;
reg [31:0] w_data=0,rd_data=0;
reg wr_ready=0,rd_accept=0,rd_valid=0,rd_ready=1;
reg wr_busy=0;                    // 模拟 core 写事务在飞（P1 屏障信号）：整块收完拉高数拍
integer busy_timer=0;
wire w_full,r_empty,r_eof,wr_valid,rd_req;
wire [31:0] r_data,wr_data;
wire [22:0] wr_addr,rd_addr;
psram_usb_bridge dut(.bus_clk(clk),.rst_n(rst_n),
 .w_wren(w_wren),.w_data(w_data),.w_full(w_full),.w_open(w_open),
 .r_rden(r_rden),.r_data(r_data),.r_empty(r_empty),.r_eof(r_eof),.r_open(r_open),
 .wr_addr(wr_addr),.wr_data(wr_data),.wr_valid(wr_valid),.wr_ready(wr_ready),.wr_busy(wr_busy),
 .rd_addr(rd_addr),.rd_req(rd_req),.rd_accept(rd_accept),
 .rd_data(rd_data),.rd_valid(rd_valid),.rd_ready(rd_ready));
task reset_dut;
begin
 @(negedge clk); rst_n=0;w_wren=0;w_open=0;r_open=0;rd_valid=0;rd_accept=0;wr_ready=0;wr_busy=0;busy_timer=0;
 repeat(2) @(negedge clk);rst_n=1;
end
endtask
integer cycle_index,sent_count,accepted_count,burst_index,beat_index,received_count;
integer random_seed=12345;
reg [31:0] stalled_word;
reg stalled_previous=0;
reg monitor_write=0;
always @(posedge clk) begin
 if(rst_n && monitor_write) begin
  if(stalled_previous && (!wr_valid || wr_data!==stalled_word)) $fatal(1,"write changed under backpressure");
  stalled_previous = wr_valid && !wr_ready;
  stalled_word = wr_data;
  if(wr_valid && wr_ready) begin
   if(wr_data !== (32'hA0000000+accepted_count)) $fatal(1,"write order index=%0d actual=%h",accepted_count,wr_data);
   if(wr_addr !== ((accepted_count/8)*32)) begin $display("[DBG] acc=%0d wr_addr=%0d exp=%0d wocc=%0d", accepted_count, wr_addr, (accepted_count/8)*32, dut.wocc); $fatal(1,"write address mismatch"); end
   accepted_count=accepted_count+1;
   if(accepted_count%8==0) begin wr_busy=1; busy_timer=0; end
  end
 end else stalled_previous=0;
end
always @(posedge clk) begin
 if(wr_busy) begin
  busy_timer=busy_timer+1;
  if(busy_timer>=5) wr_busy=0;      // 模拟 QSPI 写事务完成
 end else busy_timer=0;
end
initial begin
 reset_dut();w_open=1;sent_count=0;accepted_count=0;monitor_write=1;
 while(accepted_count<48) begin
  @(negedge clk); wr_ready=($random(random_seed)&3)!=0;
  w_wren=(!w_full && sent_count<48);w_data=32'hA0000000+sent_count;
  @(posedge clk);if(w_wren)sent_count=sent_count+1;#1;
 end
 @(negedge clk);w_wren=0;monitor_write=0;
 $display("PASS WRITE six_bursts words=%0d accepted=%0d ordered_data_addresses_random_backpressure",sent_count,accepted_count);
 reset_dut();r_open=1;
 for(burst_index=0;burst_index<3;burst_index=burst_index+1) begin
  wait(rd_req);@(negedge clk);
  if(rd_addr!==(burst_index*32))$fatal(1,"read address mismatch");
  rd_accept=1;@(negedge clk);rd_accept=0;
  for(beat_index=0;beat_index<8;beat_index=beat_index+1) begin
   rd_data=32'hC0000000+burst_index*8+beat_index;rd_valid=1;rd_ready=0;
   @(posedge clk);#1;
   if(dut.rwc!==(burst_index*8+beat_index))$fatal(1,"counted unaccepted return");
   @(negedge clk);rd_ready=1;@(posedge clk);#1;
   if(beat_index<7 && !dut.rflight)$fatal(1,"read finished before eighth word");
   if(beat_index==3 && dut.rptr!==(burst_index*32))$fatal(1,"pointer advanced at four words");
   @(negedge clk);rd_valid=0;
  end
 end
 if(dut.rwc!==24 || dut.rptr!==96)$fatal(1,"read burst accounting incorrect");
 received_count=0;
 // [P11] 主机模型改为真实 IP 语义：拍 N 发 rden，拍 N+1 才采样 r_data
 begin : ip_consumer
  reg sampling;
  sampling=0;
  while(received_count<24) begin
   @(negedge clk);r_rden=($random(random_seed)&3)!=0;
   @(posedge clk);
   if(sampling)begin
    if(r_data!==(32'hC0000000+received_count))$fatal(1,"read data order index=%0d",received_count);
    received_count=received_count+1;
   end
   sampling<=r_rden&&!r_empty;
   #1;
  end
 end
 @(negedge clk);r_rden=0;
 $display("PASS READ three_bursts words=%0d full_eight_word_accounting_handshake_and_random_consumer",received_count);
 reset_dut();r_open=1;wait(rd_req);@(negedge clk);r_open=0;
 repeat(3)@(posedge clk);#1;
 if(rd_req!==0 || dut.rflight!==2'd0)$fatal(1,"pending request not cancelled");
 @(negedge clk);r_open=1;@(posedge clk);#1;
 if(!rd_req || rd_addr!==0)$fatal(1,"reopen did not restart at zero");
 $display("PASS CLOSE pending_unaccepted_cancelled_reopen_zero");
 $display("BRIDGE_REGRESSION_PASS");$finish;
end
initial begin #1000000;$fatal(1,"REGRESSION_TIMEOUT");end
endmodule
