module usb3_out_buf
#(
    parameter TRANSFER_MAX_SIZE           = 0   
   ,parameter TRANSFER_EDNPT_TYPE         = 0 
   ,parameter TRANSFER_MEM_PP_NUM         = 0
)
(
    input wire clk 
   ,input wire rst_n

   ,input wire         transfer_out_mem_wr
   ,input wire [31:0]  transfer_out_mem_wr_data
   ,input wire         transfer_out_mem_commit
   ,input wire [10:0]  transfer_out_mem_commit_len
   ,input wire         transfer_out_mem_lpf
   ,input wire         transfer_out_mem_restart  // start of a DPP: payload begins at word 0
   ,output reg         transfer_out_mem_ready 
   
   
   ,output reg          transfer_out_mem_has_data
   ,output reg  [15:0]  transfer_out_mem_len
   ,input  wire [13:0]  transfer_out_mem_rd_addr 
   ,output reg  [31:0]  transfer_out_mem_rd_data 
   ,input  wire         transfer_out_mem_clr 
   
);

parameter PT_W = get_c_log2 (  TRANSFER_MEM_PP_NUM ) ;
// Bank address width (words); one bank holds TRANSFER_MAX_SIZE bytes.
localparam AW    = get_c_log2 ( TRANSFER_MAX_SIZE / 4 ) ;
localparam BANKS = 1 << PT_W ;

reg [PT_W-1:0] wr_pt ;
reg [PT_W-1:0] rd_pt ;

// Bank state. Only the bank at wr_pt is ever written, and its word address is
// reset at every commit and DPP restart, so one shared write address serves
// all banks (the per-bank transfer_out_mem instances each kept a copy that was
// 0 whenever the bank was not current). Per bank only "holds a packet" and the
// packet length remain. Timing is unchanged: a commit publishes the bank one
// cycle later (has_data, length, ready=0); a clear frees the read bank.
localparam LW = 11 ;                                   // packet length <= 1024
reg  [AW-1:0]                  wr_addr ;
reg  [TRANSFER_MEM_PP_NUM-1:0] has_data ;
reg  [LW-1:0]                  len_q   [0:TRANSFER_MEM_PP_NUM-1] ;
reg                            commit_q ;
reg  [PT_W-1:0]                commit_pt_q ;
reg  [LW-1:0]                  commit_len_q ;

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      wr_pt <= 0 ;
   end
   // One bank per accepted USB packet: advance on every commit, not only on the
   // host transfer end (lpf). Waiting for lpf made a second full packet land in
   // the same 1 KB bank and wrap onto its first word.
   else if ( transfer_out_mem_commit && transfer_out_mem_ready ) begin
      wr_pt <= ( wr_pt + 1 >=  TRANSFER_MEM_PP_NUM ) ? 0 : wr_pt + 1 ;
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      rd_pt <= 0 ;
   end
   else if ( transfer_out_mem_clr ) begin
      rd_pt <= ( rd_pt + 1 >=  TRANSFER_MEM_PP_NUM ) ? 0 : rd_pt + 1 ;
   end
end

// Write address within the current bank. Reset at the start of every DPP and
// at commit: a DPP discarded after some words (bad CRC, cut short, refused)
// must not leave the retransmission starting mid-bank (board 2026-10-29).
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      wr_addr <= 0 ;
   end
   else begin
      wr_addr <= ( transfer_out_mem_restart ) ? 0 :
                 ( transfer_out_mem_wr      ) ? wr_addr + 1'b1 :
                 ( transfer_out_mem_commit  ) ? 0 : wr_addr ;
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      commit_q     <= 0 ;
      commit_pt_q  <= 0 ;
      commit_len_q <= 0 ;
   end
   else begin
      commit_q     <= transfer_out_mem_commit ;
      commit_pt_q  <= wr_pt ;
      if ( transfer_out_mem_commit ) commit_len_q <= transfer_out_mem_commit_len[LW-1:0] ;
   end
end

genvar i ;
generate
   for ( i = 0 ; i < TRANSFER_MEM_PP_NUM ; i = i + 1 ) begin : GEN_BANK
      always @ ( posedge clk or negedge rst_n ) begin
         if (!rst_n) begin
            has_data[i] <= 1'b0 ;
            len_q[i]    <= 0 ;
         end
         else if ( has_data[i] ) begin
            // holding a packet: only the reader frees it
            if ( transfer_out_mem_clr && rd_pt == i ) begin
               has_data[i] <= 1'b0 ;
               len_q[i]    <= 0 ;
            end
         end
         else if ( commit_q && commit_pt_q == i ) begin
            has_data[i] <= 1'b1 ;
            len_q[i]    <= commit_len_q ;
         end
      end
   end
endgenerate

always @ ( * ) begin

   transfer_out_mem_ready           <= !has_data [wr_pt] ;
   
   transfer_out_mem_has_data        <=  has_data [rd_pt] ;
   transfer_out_mem_len             <=  { {(16-LW){1'b0}}, len_q [rd_pt] } ;
   transfer_out_mem_rd_data         <=  swap32(mem_rd_q) ;
   
end

// One simple-dual-port RAM for all banks: bank i occupies words
// {i, 0..2^AW-1}. Registered read (one cycle, as before); maps to block RAM.
(* ram_style = "block" *) reg [31:0] mem [0:BANKS*(1<<AW)-1] ;
wire [PT_W+AW-1:0] mem_wr_addr = { wr_pt, wr_addr } ;
wire [PT_W+AW-1:0] mem_rd_addr = { rd_pt, transfer_out_mem_rd_addr[AW-1:0] } ;
reg  [31:0]        mem_rd_q ;
always @ ( posedge clk ) begin
   if ( transfer_out_mem_wr )
      mem[mem_wr_addr] <= transfer_out_mem_wr_data ;
   mem_rd_q <= mem[mem_rd_addr] ;
end

function [31:0] swap32;
    input [31:0] v;
    swap32 = {v[7:0], v[15:8], v[23:16], v[31:24]};
endfunction

// Pointer width for TRANSFER_MEM_PP_NUM banks (at least 1 bit). The vendor
// declared the result and the input as 1 bit, so PT_W was 0 for any bank count
// and the pointers were declared [-1:0] (2 bits): correct only up to 4 banks.
function integer get_c_log2 ;

input integer num ;

integer i ;
integer shifter ;

   begin
      get_c_log2 = 0 ;
      shifter = num - 1 ;
      
      for ( i = 0 ; shifter > 0 ; i = i + 1 ) begin
         shifter = shifter >> 1 ;
         get_c_log2 = get_c_log2 + 1 ;
      end
      
      if ( get_c_log2 == 0 ) get_c_log2 = 1 ;
   end

endfunction


endmodule