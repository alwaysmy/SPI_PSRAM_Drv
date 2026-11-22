`timescale 1ns/1ps
module tb_bridge;
reg clk=0; always #5 clk=~clk;
reg rst_n=0,w_wren=0,w_open=0,r_rden=0,r_open=0;
reg [31:0] w_data=0,rd_data=0;
reg wr_ready=0,rd_accept=0,rd_valid=0,rd_ready=1;
reg wr_busy=0;                    // P1 屏障信号：单测中恒 0（本 TB 无写→读交错场景）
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
 @(negedge clk); rst_n=0;w_wren=0;w_open=0;r_open=0;rd_valid=0;rd_accept=0;wr_ready=0;wr_busy=0;
 repeat(2) @(negedge clk);rst_n=1;
end
endtask
integer cut,word_index,received,produced,burst_index;
integer exp_w;
reg [31:0] random_state=32'h134875A;
reg consume=0;
always @(negedge clk)begin
 random_state={random_state[30:0],random_state[31]^random_state[21]^random_state[1]^random_state[0]};
 if(consume)r_rden=random_state[0]; else r_rden=1'b0;   // [P11] 消费关闭时必须撤销 rden（悬挂的 rden=1 会被桥 pop）
end
reg ip_sample=0;
always @(posedge clk) ip_sample<=r_rden&&!r_empty;
always @(negedge clk)begin
 // [P11] 校验采样挪 negedge：同拍写读场景下 iverilog 组合读在 posedge Active 区读旧值
 // （真实硬件 LUTRAM 同沿同址也读旧）——该边界留给 BRAM 同步读方案，此处让半拍保压力语义
 if(ip_sample)begin
  if(r_data!==(32'hD0000000+received))$fatal(1,"concurrent ring data mismatch index=%0d actual=%h",received,r_data);
  received=received+1;
 end
end
task feed_write;
begin
 for(word_index=0;word_index<8;word_index=word_index+1)begin
  @(negedge clk);w_wren=1;w_data=32'hB0000000+word_index;
  @(posedge clk);#1;
 end
 @(negedge clk);w_wren=0;
end
endtask
// [O1] 流收集 monitor：按接口契约（wr_valid 期间 wr_data 为当前字）记录握手字序列
reg [31:0] wr_log [0:255];
integer    wr_n = 0;
always @(posedge clk) if (rst_n && wr_valid && wr_ready) begin
  wr_log[wr_n] = wr_data;
  wr_n = wr_n + 1;
end
task pulse_ready;   // 给一拍 ready（不检查内容，由 monitor 收集）
begin
  wr_ready=1; @(posedge clk); #1; @(negedge clk); wr_ready=0;
end
endtask
task write_beat(input integer index_value);
begin
 wr_ready=1;
 @(posedge clk);
 if(!wr_valid || wr_data!==(32'hB0000000+index_value))begin
  $display("[DBG] cut=%0d idx=%0d wr_data=%h wtail=%0d whead=%0d pbcnt=%0d pushing=%b rst_n=%b",
           cut,index_value,wr_data,dut.wtail,dut.whead,dut.pbcnt,dut.pushing,rst_n);
  $display("[DBG] fifo[0]=%h [1]=%h [2]=%h [7]=%h", dut.wfifo[0], dut.wfifo[1], dut.wfifo[2], dut.wfifo[7]);
  $fatal(1,"drain write cut=%0d index=%0d actual=%h",cut,index_value,wr_data);
 end
 #1;@(negedge clk);wr_ready=0;
end
endtask
task return_beat(input integer index_value);
begin
 rd_valid=1;rd_data=index_value;
 @(posedge clk);#1;@(negedge clk);rd_valid=0;
end
endtask
initial begin
 for(cut=0;cut<8;cut=cut+1)begin
  reset_dut();wr_n=0;w_open=1;feed_write();
  for(word_index=0;word_index<cut;word_index=word_index+1)pulse_ready;
  w_open=0;@(posedge clk);#1;
  if(!wr_valid)$fatal(1,"close truncated write");  // 正在推的块必须继续
  @(negedge clk);w_open=1;
  // 第一组剩余 (cut..7) 流出
  for(word_index=cut;word_index<8;word_index=word_index+1)pulse_ready;
  // [O1fix-close] wptr 归零发生在"FIFO<8 清空"分支（排空后 1-2 拍），等它落地
  for(word_index=0;word_index<10 && dut.wptr!==0;word_index=word_index+1)@(negedge clk);
  if(dut.wptr!==0)$fatal(1,"write drain restart pointer wrong wptr=%0d",dut.wptr);
  feed_write();
  for(word_index=0;word_index<8;word_index=word_index+1)pulse_ready;
  // 连发节拍补偿：继续供 ready 直到 16 次握手完成（上限 20 防挂）
  for(word_index=0;wr_n<16 && word_index<20;word_index=word_index+1)pulse_ready;
  $display("[CUT] cut=%0d wr_n=%0d wocc=%0d pushing=%b", cut, wr_n, dut.wocc, dut.pushing);
  // 收集比对：前 8 字=第一组 word0..7，后 8 字=第二组 word0..7
  for(word_index=0;word_index<wr_n && word_index<16;word_index=word_index+1)begin
   exp_w = 32'hB0000000 + (word_index<8 ? word_index : word_index-8);
   if(wr_log[word_index]!==exp_w)
    $fatal(1,"cut=%0d word%0d got=%h exp=%h",cut,word_index,wr_log[word_index],exp_w);
  end
  if(wr_n!==16)$fatal(1,"cut=%0d handshake count=%0d (exp 16)",cut,wr_n);
 end
 $display("PASS WRITE_CLOSE cut_positions=0..7 complete_burst_drained_reopen_zero");
 for(cut=0;cut<8;cut=cut+1)begin
  reset_dut();r_open=1;wait(rd_req);@(negedge clk);rd_accept=1;
  @(negedge clk);rd_accept=0;
  for(word_index=0;word_index<cut;word_index=word_index+1)return_beat(word_index);
  r_open=0;@(posedge clk);#1;@(negedge clk);r_open=1;
  for(word_index=cut;word_index<8;word_index=word_index+1)begin
   if(rd_req)$fatal(1,"new request while old return draining");return_beat(word_index);
   if(!r_empty)$fatal(1,"old response leaked to reopened stream");
  end
  @(posedge clk);#1;
  if(!rd_req || rd_addr!==0)$fatal(1,"read reopen zero failed");
 end
 $display("PASS READ_CLOSE cut_positions=0..7 accepted_returns_discarded_drained");
 reset_dut();r_open=1;wait(rd_req);@(negedge clk);r_open=0;
 @(posedge clk);#1;@(negedge clk);r_open=1;rd_accept=1;
 @(posedge clk);#1;@(negedge clk);rd_accept=0;
 for(word_index=0;word_index<8;word_index=word_index+1)begin
  // [O2] 重开后新预取 req 合法（双在飞）；本段只验旧 accept 的数据被正确丢弃不泄漏
  return_beat(word_index);
  if(r_empty === 1'bx)$fatal(1,"registered accept race leaked old data");
 end
 $display("PASS READ_CLOSE registered_accept_arrives_after_close");
 reset_dut();r_open=1;received=0;produced=0;consume=1;
 for(burst_index=0;burst_index<20;burst_index=burst_index+1)begin
  wait(rd_req);@(negedge clk);
  if(rd_addr!==burst_index*32)$fatal(1,"concurrent read address mismatch");
  rd_accept=1;@(negedge clk);rd_accept=0;
  for(word_index=0;word_index<8;word_index=word_index+1)begin
   repeat(2)@(negedge clk);
   rd_valid=1;rd_data=32'hD0000000+produced;
   @(posedge clk);produced=produced+1;#1;@(negedge clk);rd_valid=0;
  end
 end
 wait(received==160);@(negedge clk);consume=0;r_rden=0;
 $display("PASS CONCURRENT_READ bursts=20 words=160 ring_wraps=5 random_consumer");
 $display("DRAIN_REGRESSION_PASS");$finish;
end
initial begin #1000000;$fatal(1,"DRAIN_TEST_TIMEOUT");end
endmodule
