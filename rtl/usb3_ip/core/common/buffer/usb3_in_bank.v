module usb3_in_bank
#(
    parameter TRANSFER_MAX_SIZE           = 0 
   ,parameter TRANSFER_MEM_ADDR_W         = clog2 ( TRANSFER_MAX_SIZE/4 )   
   ,parameter TRANSFER_EDNPT_TYPE         = 0 
)
(
    input wire clk 
   ,input wire rst_n

   // Payload words are written straight into the shared RAM of
   // usb3_in_buf; this module only tracks the bank state.
   ,input wire                            transfer_in_mem_commit
   ,input wire [15:0]                     transfer_in_mem_commit_len
   ,output reg                            transfer_in_mem_ready 
   ,output reg                            transfer_in_done 

   
   
   ,output reg         transfer_in_pkt_ready
   ,output reg [10:0]  transfer_in_pkt_len
   ,output reg         transfer_in_pkt_last   
   ,input wire          transfer_in_pkt_sent 
   ,output reg [TRANSFER_MEM_ADDR_W-1:0] transfer_in_mem_rd_offset  // word offset of the current packet in this bank; the per-packet word counter is shared in the ping-pong wrapper
   
   ,input wire         transfer_in_pkt_acked 
   ,input wire         transfer_in_pkt_rty 
   

);

localparam CTRL = 2'b00 ;
localparam ISO  = 2'b01 ;
localparam BULK = 2'b10 ;
localparam INT  = 2'b11 ;

parameter ST_W                   = 2   ; 
parameter ST_IDLE                = 'd0 ;
parameter ST_TRANSFER_TO_PKT     = 'd1 ;
parameter ST_WT_TRANSFER_DONE    = 'd2 ;
parameter ST_TRANSFER_DONE       = 'd3 ;
reg [ST_W-1:0] state ;   


localparam TRANSFER_PKT_MAX_SIZE = ( TRANSFER_EDNPT_TYPE ==  CTRL ) ? 512 : 1024 ;
localparam PKT_SHIFT = ( TRANSFER_EDNPT_TYPE ==  CTRL ) ? 9 : 10 ;

// One entry per packet that fits in this bank; the vendor sized these for 96
// packets, which put a 96:1 select on the IN path for a one-packet bank.
localparam PKT_N  = ( TRANSFER_MAX_SIZE + TRANSFER_PKT_MAX_SIZE - 1 ) / TRANSFER_PKT_MAX_SIZE ;
localparam PKT_NW = ( PKT_N < 2 ) ? 1 : $clog2(PKT_N) ;
// Counters only as wide as the bank needs (vendor: 7-bit packet counters and a
// 16-bit byte length for every bank, whatever its size).
localparam CW = $clog2(PKT_N + 2) ;                    // 0..PKT_N+1 (CTRL: full bank + ZLP)
localparam LW = $clog2(TRANSFER_MAX_SIZE + 1) ;        // 0..TRANSFER_MAX_SIZE bytes

reg [LW-1:0] transfer_in_byte_len   ;

reg [CW-1:0] pkt_num ;
reg          pkt_num_val ;

reg [PKT_N-1:0] pkt_ready          ;
reg [PKT_N-1:0] pkt_ready_last     ;
reg [10:0] pkt_len_last ;

reg [CW-1:0] pkt_send_pt ;
reg [CW-1:0] pkt_ack_pt  ;

wire [15:0] byte_len16 = transfer_in_byte_len ;

genvar i ;
integer j ;


reg payload_empty ;
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      state                   <= ST_IDLE ;
      transfer_in_byte_len    <= 0 ;
      pkt_num                 <= 0 ;
      pkt_num_val             <= 0 ;
      transfer_in_mem_ready   <= 0 ;
      transfer_in_done        <= 0 ;
      payload_empty           <= 0 ;
   end
   else begin
      case ( state ) 
      ST_IDLE:begin
         state                 <= ( transfer_in_mem_ready && transfer_in_mem_commit ) ? ST_TRANSFER_TO_PKT         : state ;    
         transfer_in_byte_len  <= ( transfer_in_mem_ready && transfer_in_mem_commit ) ? transfer_in_mem_commit_len : transfer_in_byte_len ;
         pkt_num               <= 0 ;
         pkt_num_val           <= 0 ;
         transfer_in_mem_ready <= ( transfer_in_mem_ready && transfer_in_mem_commit ) ? 0                          : 1                    ;
         transfer_in_done      <= 0 ;
         payload_empty <= transfer_in_mem_commit_len == 0 ;
      end
      ST_TRANSFER_TO_PKT:begin
         state                 <= ST_WT_TRANSFER_DONE ;
         transfer_in_byte_len  <= transfer_in_byte_len ;
         // packets in the transfer: a zero-length transfer is one ZLP; CTRL
         // always ends with a short (possibly empty) packet, the others round up
         if ( payload_empty )
            pkt_num <= 1 ;
         else if ( TRANSFER_EDNPT_TYPE == CTRL )
            pkt_num <= ( byte_len16 >> 9 ) + 1 ;
         else
            pkt_num <= ( byte_len16 >> 10 ) + ( |byte_len16[9:0] ) ;

         pkt_num_val           <= 1 ;
         transfer_in_mem_ready <= transfer_in_mem_ready ;
         transfer_in_done      <= 0 ;
      end
      ST_WT_TRANSFER_DONE:begin
         state                   <= ( TRANSFER_EDNPT_TYPE == ISO && pkt_send_pt >= pkt_num ) ? ST_TRANSFER_DONE :
                                    ( TRANSFER_EDNPT_TYPE != ISO && pkt_ack_pt  >= pkt_num ) ? ST_TRANSFER_DONE : state ;
                                    
         transfer_in_byte_len    <= transfer_in_byte_len ;
         pkt_num                 <= pkt_num ;        
         pkt_num_val             <= 0 ;
         transfer_in_mem_ready   <= transfer_in_mem_ready ;
         transfer_in_done        <= 0 ;
      end
      ST_TRANSFER_DONE: begin
         state                   <= ST_IDLE ;        
         transfer_in_byte_len    <= 0 ;
         pkt_num                 <= 0 ;
         pkt_num_val             <= 0 ;
         transfer_in_mem_ready   <= 1 ;  
         transfer_in_done        <= 1 ;
      end
      default:;
      endcase 
   end
end



generate 
   for ( i = 0 ; i < PKT_N ; i = i + 1 ) begin
      always @ ( posedge clk or negedge rst_n ) begin
         if (!rst_n) begin
            pkt_ready      [i]     <= 0 ;
            pkt_ready_last [i]     <= 0 ;
         end   
         else if ( pkt_num_val && pkt_num - 1 >= i  ) begin
            pkt_ready [i] <= 1 ;
            pkt_ready_last [i] <= ( pkt_num - 1 == i ) ? 1 : 0 ;
         end
         else if ( state == ST_TRANSFER_DONE ) begin
            pkt_ready      [i]     <= 0 ;
            pkt_ready_last [i]     <= 0 ;           
         end
      end
   end
endgenerate

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      pkt_len_last <= 0 ;
   end
   else if ( pkt_num_val ) begin
      case( TRANSFER_EDNPT_TYPE )
      CTRL : pkt_len_last <= { {2'b0} ,  {(|transfer_in_byte_len[8:0] == 0 ) ?  0   : transfer_in_byte_len[8:0] } } ;
      ISO  : pkt_len_last <= { {1'b0} ,  {(|transfer_in_byte_len[9:0] == 0 ) ? 1024 : transfer_in_byte_len[9:0] } } ;
      BULK : pkt_len_last <= { {1'b0} ,  {(|transfer_in_byte_len[9:0] == 0 ) ? 1024 : transfer_in_byte_len[9:0] } } ;
      INT  : pkt_len_last <= { {1'b0} ,  {(|transfer_in_byte_len[9:0] == 0 ) ? 1024 : transfer_in_byte_len[9:0] } } ;
      default:;
      endcase 
   end
end

wire [PKT_NW-1:0] pkt_sel = pkt_send_pt[PKT_NW-1:0] ;
wire              pkt_in_range = ( pkt_send_pt < PKT_N ) ;
always @ ( * ) begin
   transfer_in_pkt_ready <= pkt_in_range && pkt_ready      [pkt_sel] ;
   transfer_in_pkt_len   <= ( pkt_in_range && pkt_ready_last [pkt_sel] ) ? pkt_len_last : TRANSFER_PKT_MAX_SIZE ;
   transfer_in_pkt_last  <= pkt_in_range && pkt_ready_last [pkt_sel] ;
end



always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      pkt_send_pt <= 0 ;
   end
   else if ( state == ST_WT_TRANSFER_DONE ) begin
      pkt_send_pt <= ( transfer_in_pkt_rty  ) ? pkt_ack_pt      :
                     ( transfer_in_pkt_sent ) ? pkt_send_pt + 1 :  pkt_send_pt ;
   end
   else if ( state == ST_TRANSFER_DONE  )begin   
      pkt_send_pt <= 0 ;
   end
end


always @ ( * ) begin
   transfer_in_mem_rd_offset = pkt_send_pt << ( PKT_SHIFT - 2 ) ;
end


always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      pkt_ack_pt <= 0 ;
   end
   else if ( state == ST_WT_TRANSFER_DONE ) begin
      pkt_ack_pt <= ( transfer_in_pkt_acked ) ? pkt_ack_pt + 1 : pkt_ack_pt ;
   end
   else if ( state == ST_TRANSFER_DONE ) begin  
      pkt_ack_pt <= 0 ;
   end
end



function integer clog2;
    input integer value;
    integer i;
    begin
        clog2 = 0;
        for (i = value - 1; i > 0; i = i >> 1)
            clog2 = clog2 + 1;
    end
endfunction 

function integer get_mem_addr_w ;
   input integer transfer_maximun_size_byte ;

   begin
      if ( transfer_maximun_size_byte >= 32*1024 ) begin
         get_mem_addr_w = clog2(48*1024/4) ;
      end
      else begin
         get_mem_addr_w = clog2(transfer_maximun_size_byte/4);
      end     
   end

endfunction

function [15:0] get_mem_depth_kbyte_c ;

   input [15:0] transfer_size_byte ;
   
   begin     
      get_mem_depth_kbyte_c = (transfer_size_byte[15:10]) + (|transfer_size_byte[9:0]);   
   end


endfunction

endmodule