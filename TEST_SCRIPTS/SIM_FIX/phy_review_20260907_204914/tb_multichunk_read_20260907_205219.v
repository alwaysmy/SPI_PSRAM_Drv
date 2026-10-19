`timescale 1ns/1ps
module tb;
parameter integer DB=4;
parameter integer FREQ=125;
reg clk=0;always #(500.0/FREQ)clk=~clk;
reg rst_n=0,req=0;
wire gnt,done,err,wr_ready,rd_valid,csn,sclk;
wire[7:0]rd_byte;
tri[3:0]io;
psram_phy_ef #(.DATA_BYTES(DB),.CLK_FREQ_MHZ(FREQ)) dut(
.clk(clk),.rst_n(rst_n),.txn_req(req),.txn_gnt(gnt),.txn_wr(1'b0),.txn_cmd(8'hEB),
.txn_addr(24'b0),.txn_len(DB*2),.txn_qcmd(1'b0),.txn_done(done),.txn_err(err),.qpi_mode(1'b1),
.wbyte(8'hA5),.wbyte_valid(1'b1),.wbyte_ready(wr_ready),.rbyte(rd_byte),.rbyte_valid(rd_valid),.rbyte_ready(1'b1),
.csn(csn),.sclk(sclk),.io(io));
integer falls=0,rises=0,gap_fail=0,hold_fail=0;
realtime previous_rise=0,last_sclk=0;
always @(posedge sclk)last_sclk=$realtime;
always @(negedge csn)if(rst_n)begin
 falls=falls+1;
 if(rises>0)begin
 $display("GAP ns=%0.3f",$realtime-previous_rise);
 if($realtime-previous_rise<49.999)gap_fail=gap_fail+1;
 end
end
always @(posedge csn)if(rst_n)begin
 rises=rises+1;previous_rise=$realtime;
 $display("HOLD ns=%0.3f",$realtime-last_sclk);
 if($realtime-last_sclk<19.999)hold_fail=hold_fail+1;
end
initial begin
 repeat(4)@(negedge clk);rst_n=1;
 @(negedge clk);req=1;wait(gnt);@(negedge clk);req=0;
 wait(done);@(negedge clk);
 $display("RESULT DB=%0d FREQ=%0d falls=%0d rises=%0d gap_fail=%0d hold_fail=%0d",DB,FREQ,falls,rises,gap_fail,hold_fail);
 $finish;
end
initial begin #100000;$display("TIMEOUT DB=%0d FREQ=%0d",DB,FREQ);$finish;end
endmodule

