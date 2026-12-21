module usb3_in_buf
#(
    parameter TRANSFER_MAX_SIZE           = 0   
   ,parameter TRANSFER_EDNPT_TYPE         = 0 
   ,parameter TRANSFER_MEM_PP_NUM         = 0
)
(
    input wire clk 
   ,input wire rst_n

   ,input wire         transfer_in_mem_wr
   ,input wire [3:0]   transfer_in_mem_wr_mask
   ,input wire [13:0]  transfer_in_mem_wr_addr
   ,input wire [31:0]  transfer_in_mem_wr_data
   ,input wire         transfer_in_mem_commit
   ,input wire [15:0]  transfer_in_mem_commit_len
   ,output reg         transfer_in_mem_ready 
   ,output reg         transfer_in_done   
   ,output wire        transfer_in_mem_empty 
   
   
   
   ,output reg          transfer_in_pkt_ready
   ,output reg  [10:0]  transfer_in_pkt_len
   ,output reg          transfer_in_pkt_last   
   ,input wire          transfer_in_pkt_rd_en
   ,input wire          transfer_in_pkt_sent 
   ,output reg  [31:0]  transfer_in_pkt_rd_data 
   
   ,input wire         transfer_in_pkt_acked 
   ,input wire         transfer_in_pkt_rty 
   
);

parameter PT_W = get_c_log2 (  TRANSFER_MEM_PP_NUM ) ;
// Bank address width (words); one bank holds TRANSFER_MAX_SIZE bytes.
localparam AW    = get_c_log2 ( TRANSFER_MAX_SIZE / 4 ) ;
localparam BANKS = 1 << PT_W ;

localparam CTRL = 2'b00 ;
localparam ISO  = 2'b01 ;
localparam BULK = 2'b10 ;
localparam INT  = 2'b11 ;

// Single-packet-per-bank circular queue fast path: when each bank holds at
// most one USB3 packet (non-CTRL, <=1024 B) and bank count is a power of 2
// (>=2), replace N per-bank usb3_in_bank FSMs with 3 wrap-bit pointers + a
// distributed-RAM length table. CTRL (which appends a ZLP on full-MPS
// transfers) and multi-packet banks keep the general usb3_in_bank path.
localparam FAST_1PKT = (TRANSFER_EDNPT_TYPE != CTRL) &&
                       (TRANSFER_MAX_SIZE <= 1024) &&
                       (TRANSFER_MEM_PP_NUM >= 2) &&
                       ((TRANSFER_MEM_PP_NUM & (TRANSFER_MEM_PP_NUM - 1)) == 0);

// Word counter inside the packet being sent. Only the bank at rd_pt is ever
// read, so one counter serves all banks (each bank kept its own copy before).
// It restarts at every sent packet, which also covers a bank change.
reg  [AW-1:0] pkt_rd_word ;
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n)                    pkt_rd_word <= 0 ;
   else if ( transfer_in_pkt_sent ) pkt_rd_word <= 0 ;
   else if ( transfer_in_pkt_rd_en ) pkt_rd_word <= pkt_rd_word + 1'b1 ;
end

wire [PT_W-1:0] wr_pt_w ;
wire [PT_W-1:0] rd_pt_w ;
wire [AW-1:0]   rd_off_w ;

// One simple-dual-port RAM for all banks: bank i occupies words
// {i, 0..2^AW-1}. Byte-masked write, registered read; maps to block RAM.
(* ram_style = "block" *) reg [31:0] mem [0:BANKS*(1<<AW)-1] ;
wire [PT_W+AW-1:0] mem_wr_addr = { wr_pt_w, transfer_in_mem_wr_addr[AW-1:0] } ;
wire [PT_W+AW-1:0] mem_rd_addr = { rd_pt_w, rd_off_w + pkt_rd_word } ;
reg  [31:0]        mem_rd_q ;
integer b ;
always @ ( posedge clk ) begin
   for ( b = 0 ; b < 4 ; b = b + 1 ) begin
      if ( transfer_in_mem_wr && !transfer_in_mem_wr_mask[b] )
         mem[mem_wr_addr][8*b +: 8] <= transfer_in_mem_wr_data[8*b +: 8] ;
   end
   mem_rd_q <= mem[mem_rd_addr] ;
end

genvar i ;

generate
if ( FAST_1PKT ) begin : GEN_FAST_1PKT
   reg [PT_W:0] wr_ptr ;
   reg [PT_W:0] rd_ptr ;
   reg [PT_W:0] ack_ptr ;
   reg          ready_en ;

   wire [PT_W-1:0] wr_idx  = wr_ptr[PT_W-1:0] ;
   wire [PT_W-1:0] rd_idx  = rd_ptr[PT_W-1:0] ;
   wire [PT_W-1:0] ack_idx = ack_ptr[PT_W-1:0] ;

   wire buf_full  = (wr_ptr[PT_W] != ack_ptr[PT_W]) && (wr_idx == ack_idx) ;
   wire buf_empty = (wr_ptr == ack_ptr) ;
   wire commit_fire = transfer_in_mem_commit && ready_en && !buf_full ;
   wire ack_fire    = (TRANSFER_EDNPT_TYPE == ISO)
                      ? (transfer_in_pkt_sent  && !buf_empty)
                      : (transfer_in_pkt_acked && (ack_ptr != rd_ptr)) ;

   (* ram_style = "distributed" *) reg [10:0] len_ram [0:BANKS-1] ;
   always @ ( posedge clk ) begin
      if ( commit_fire )
         len_ram[wr_idx] <= transfer_in_mem_commit_len[10:0] ;
   end

   always @ ( posedge clk or negedge rst_n ) begin
      if (!rst_n) begin
         wr_ptr           <= 0 ;
         rd_ptr           <= 0 ;
         ack_ptr          <= 0 ;
         ready_en         <= 1'b0 ;
         transfer_in_done <= 1'b0 ;
      end else begin
         ready_en <= 1'b1 ;
         if ( commit_fire )
            wr_ptr <= wr_ptr + 1'b1 ;
         if ( ack_fire )
            ack_ptr <= ack_ptr + 1'b1 ;
         transfer_in_done <= ack_fire ;

         if ( transfer_in_pkt_rty )
            rd_ptr <= ack_fire ? (ack_ptr + 1'b1) : ack_ptr ;
         else if ( transfer_in_pkt_sent && (rd_ptr != wr_ptr) )
            rd_ptr <= rd_ptr + 1'b1 ;
      end
   end

   assign wr_pt_w  = wr_idx ;
   assign rd_pt_w  = rd_idx ;
   assign rd_off_w = {AW{1'b0}} ;
   assign transfer_in_mem_empty = buf_empty ;

   always @ ( * ) begin
      transfer_in_mem_ready   = ready_en && !buf_full ;
      transfer_in_pkt_ready   = (rd_ptr != wr_ptr) ;
      transfer_in_pkt_len     = len_ram[rd_idx] ;
      transfer_in_pkt_last    = (TRANSFER_EDNPT_TYPE == ISO)
                                ? 1'b1
                                : ((rd_ptr != wr_ptr) &&
                                   ((len_ram[rd_idx] < TRANSFER_MAX_SIZE[10:0]) || ((rd_ptr + 1'b1) == wr_ptr))) ;
      transfer_in_pkt_rd_data = swap32(mem_rd_q) ;
   end
end else begin : GEN_MULTI_PKT
   reg [PT_W-1:0] wr_pt ;
   reg [PT_W-1:0] rd_pt ;
   reg [PT_W-1:0] ack_pt ;

   reg         mem_commit        [0:TRANSFER_MEM_PP_NUM-1] ;
   reg [15:0]  mem_commit_len    [0:TRANSFER_MEM_PP_NUM-1] ;
   reg         pkt_sent          [0:TRANSFER_MEM_PP_NUM-1] ;
   reg         pkt_acked         [0:TRANSFER_MEM_PP_NUM-1] ;
   reg         pkt_rty           [0:TRANSFER_MEM_PP_NUM-1] ;

   wire [TRANSFER_MEM_PP_NUM-1:0]        mem_ready      ;
   wire         done          [0:TRANSFER_MEM_PP_NUM-1] ;
   wire         pkt_ready     [0:TRANSFER_MEM_PP_NUM-1] ;
   wire [10:0]  pkt_len       [0:TRANSFER_MEM_PP_NUM-1] ;
   wire         pkt_last      [0:TRANSFER_MEM_PP_NUM-1] ;
   wire [AW-1:0] bank_rd_offset [0:TRANSFER_MEM_PP_NUM-1] ;

   assign wr_pt_w  = wr_pt ;
   assign rd_pt_w  = rd_pt ;
   assign rd_off_w = bank_rd_offset[rd_pt] ;
   assign transfer_in_mem_empty = &mem_ready ;

   always @ ( posedge clk or negedge rst_n ) begin
      if (!rst_n) begin
         wr_pt <= 0 ;
      end
      else if ( transfer_in_mem_commit && transfer_in_mem_ready  ) begin
         wr_pt <= ( wr_pt + 1 >=  TRANSFER_MEM_PP_NUM ) ? 0 : wr_pt + 1 ;
      end
   end

   always @ ( posedge clk or negedge rst_n ) begin
      if (!rst_n) begin
         rd_pt <= 0 ;
      end
      else if ( transfer_in_pkt_rty ) begin
         rd_pt <= ack_pt ;
      end
      else if ( pkt_last [rd_pt] && transfer_in_pkt_sent ) begin
         rd_pt <= ( rd_pt + 1 >=  TRANSFER_MEM_PP_NUM ) ? 0 : rd_pt + 1 ;
      end
   end

   always @ ( posedge clk or negedge rst_n ) begin
      if (!rst_n) begin
         ack_pt <= 0 ;
      end
      else if ( done [ack_pt] ) begin
         ack_pt <= ( ack_pt + 1 >= TRANSFER_MEM_PP_NUM ) ?  0 : ack_pt + 1 ;
      end
   end

   for ( i = 0 ; i < TRANSFER_MEM_PP_NUM ; i = i + 1 ) begin : GEN_BANK_DEMUX
      always @ ( * ) begin
         mem_commit     [i] =  (wr_pt == i )  ?    transfer_in_mem_commit       : 0 ;
         mem_commit_len [i] =  (wr_pt == i )  ?    transfer_in_mem_commit_len   : 0 ;
         pkt_sent       [i] =  (rd_pt == i ) ? transfer_in_pkt_sent  : 0 ;
         pkt_acked      [i] =  (ack_pt == i ) ? transfer_in_pkt_acked : 0 ;
         pkt_rty        [i] =   transfer_in_pkt_rty ;
      end
   end

   wire [TRANSFER_MEM_PP_NUM-1:0] pkt_ready_n ;

   always @ ( * ) begin
      transfer_in_mem_ready   <=  mem_ready     [wr_pt] ;
      transfer_in_done        <=  done          [ack_pt] ;
      transfer_in_pkt_ready   <=  pkt_ready     [rd_pt] ;
      transfer_in_pkt_len     <=  pkt_len       [rd_pt] ;

      if ( TRANSFER_EDNPT_TYPE == ISO ) begin
         transfer_in_pkt_last    <=  pkt_last      [rd_pt] ;
      end
      else begin
         if ( TRANSFER_MEM_PP_NUM == 1 ) begin
            transfer_in_pkt_last <= 1 ;
         end
         else begin
            if ( rd_pt + 1 == ack_pt ) begin
               transfer_in_pkt_last <= 1 ;
            end
            else begin
               transfer_in_pkt_last <= pkt_last[rd_pt] && !pkt_ready_n  [rd_pt] ;
            end
         end
      end

      transfer_in_pkt_rd_data <=  swap32(mem_rd_q) ;
   end

   for ( i = 0 ; i < TRANSFER_MEM_PP_NUM ; i = i + 1 ) begin : GEN_TRANSFER_IN_PKT_RDY_N
      if ( i == TRANSFER_MEM_PP_NUM - 1 ) begin
         assign pkt_ready_n [i] = pkt_ready [0] ;
      end
      else begin
         assign pkt_ready_n [i] = pkt_ready[i+1] ;
      end
   end

   for ( i = 0 ; i < TRANSFER_MEM_PP_NUM ; i = i + 1 ) begin : GEN_TRANSFER_IN_MEM
      usb3_in_bank
      #(
         .TRANSFER_MAX_SIZE     (TRANSFER_MAX_SIZE   )
         ,.TRANSFER_EDNPT_TYPE  (TRANSFER_EDNPT_TYPE )
      )
      transfer_in_mem_inst
      (
         .clk
         ,.rst_n
         ,.transfer_in_mem_commit         ( mem_commit    [i] )
         ,.transfer_in_mem_commit_len     ( mem_commit_len[i] )
         ,.transfer_in_mem_ready          ( mem_ready     [i] )
         ,.transfer_in_done               ( done          [i] )
         ,.transfer_in_pkt_ready          ( pkt_ready  [i] )
         ,.transfer_in_pkt_len            ( pkt_len    [i] )
         ,.transfer_in_pkt_last           ( pkt_last   [i] )
         ,.transfer_in_pkt_sent           ( pkt_sent   [i] )
         ,.transfer_in_mem_rd_offset      ( bank_rd_offset[i] )
         ,.transfer_in_pkt_acked          ( pkt_acked [i]  )
         ,.transfer_in_pkt_rty            ( pkt_rty   [i]  )
      );
   end
end
endgenerate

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