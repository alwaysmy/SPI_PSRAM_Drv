module usb3_ep0 #(
    parameter [16*2-1:0]  IN_EP_TYPE_P      = {26'd0, 2'b10, 2'b10, 2'b00},
    parameter [16*2-1:0]  OUT_EP_TYPE_P     = {24'd0, 2'b10, 2'b00, 2'b10, 2'b00},
    parameter [16*5-1:0]  IN_EP_BURST_P     = {65'd0, 5'd16, 5'd16, 5'd1},
    parameter [16*5-1:0]  OUT_EP_BURST_P    = {60'd0, 5'd16, 5'd0, 5'd16, 5'd1},
    parameter [16*16-1:0] IN_EP_MAX_SIZE_P  = {208'd0, 16'd1024, 16'd1024, 16'd1024},
    parameter [16*16-1:0] OUT_EP_MAX_SIZE_P = {192'd0, 16'd1024, 16'd0, 16'd2048, 16'd1024},
    parameter [16*8-1:0]  IN_EP_PP_NUM_P    = {104'd0, 8'd8, 8'd8, 8'd1},
    parameter [16*8-1:0]  OUT_EP_PP_NUM_P   = {96'd0, 8'd8, 8'd0, 8'd8, 8'd1}
)
(

 input	wire			slow_clk
,input	wire			local_clk
,input	wire			reset_n

,input wire	[4:0]	ltssm_state

,input	wire	[31:0]	buf_in_data
,input	wire			   buf_in_wren
,input   wire           buf_in_lpf
,output	wire			   buf_in_ready
,input	wire			   buf_in_commit
,input	wire	[10:0]	buf_in_commit_len
,input   wire           rx_dpp_crcgood
// The header that owns the packet being committed. The setup latch below only
// accepts a payload whose header is a SETUP (setup bit, length 8, endpoint 0);
// without this a committed DP carrying anything else overwrote the latch --
// pass_data_to_user starts at 0 after reset and an unparsable latch keeps it at
// 0, so every later DP was taken for a SETUP and the host's SET_ADDRESS was
// never answered.
,input   wire           rx_dph_setup
,input   wire  [15:0]   rx_dph_len
,input   wire  [3:0]    rx_dph_endp

,output	wire	[31:0]	buf_out_q
,output	wire	[10:0]	buf_out_len
,output	wire	      	buf_out_last
,output	wire			   buf_out_hasdata
,input	wire			   buf_out_arm
,input  wire 			   buf_out_rden



,input wire 			buf_out_dp_acked
,input wire				in_ep_rty				

,output	reg				err_setup_pkt

,output reg				set_device_low_power_state
,input wire				set_device_low_power_state_ack  


// external interface 
,input  wire        transfer_in_mem_wr            
,input  wire [3:0]  transfer_in_mem_wr_mask       
,input  wire [13:0] transfer_in_mem_wr_addr       	
,input  wire [31:0] transfer_in_mem_wr_data       		 	
,input  wire        transfer_in_mem_commit        		
,input  wire [15:0] transfer_in_mem_commit_len    	
,output wire        transfer_in_mem_ready         
,output wire        transfer_in_done  
,output wire        transfer_in_mem_empty           	

,output wire        transfer_out_mem_has_data     
,output wire [15:0] transfer_out_mem_len         
,input  wire [13:0] transfer_out_mem_rd_addr     
,output wire [31:0] transfer_out_mem_rd_data     
,input  wire        transfer_out_mem_clr   
      
// requests

,output reg			request_active 	
,output reg	[7:0]	bmRequestType	
,output reg	[7:0]	bRequest		
,output reg	[15:0]	wValue			
,output reg	[15:0]	wIndex			
,output reg	[15:0]	wLength		
,input  wire        request_commit
,output reg         wait_user_commit_request
,input  wire		send_stall 
 			
								
,output reg				set_address 
,output reg		[6:0]	dev_address 
,input wire				set_address_ack 

,input wire	enter_status_stage 
,input wire	ep0_stall 
											

);

`include "usb3_const.vh"


localparam [7:0]REQ_GET_STATUS		= 8'h0,
				REQ_CLEAR_FEAT		      = 8'h1,
				REQ_SET_FEAT		      = 8'h3,
				REQ_SET_ADDR		      = 8'h5,
				REQ_GET_DESCR		      = 8'h6,
				REQ_SET_DESCR		      = 8'h7,
				REQ_GET_CONFIG		      = 8'h8,
				REQ_SET_CONFIG		      = 8'h9,
				REQ_SET_INTERFACE	      = 8'hB,
				REQ_SYNCH_FRAME         = 8'h12,
				REQ_SET_SEL			      = 8'd48,
				REQ_GET_INTERFACE	      = 8'd10,
				REQ_GET_CONFIGURATION   = 8'd8,
				REQ_SET_IOSDELAY 	      = 8'd49;

localparam HOST_TO_DEVICE =  0 ;
localparam DEVICE_TO_HOST =  1 ;
localparam [1:0] SETUP_TYPE_STANDARD	= 2'h0 ;

reg parse_setup_pkt ;
reg setup_in_ready ;
reg buf_in_commit_d ;
reg pass_data_to_user ;
wire out_buf_ready ;
reg [63:0] packet_setup ;
reg packet_setup_latch_act; 
reg [63:0] packet_setup_latch ; 
reg setup_pkt_parsed  ; 
reg need_data_from_user  ; 
reg [6:0] descrip_addr_offset  ; 
reg [6:0] descrip_total_len ;
reg pass_request_to_user ;
reg [6:0 ] descrip_len ;
wire [31:0] ep0_in_buf_out_q ;
wire [10:0] ep0_in_buf_out_len ;
wire		ep0_in_buf_out_hasdata ;
wire [31:0] desc_dat ;
reg set_address_act ;
reg [7:0] buf_in_addr ;
reg set_device_suspend ;
reg set_device_suspend_act ;
reg set_device_suspend_act_delay ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		buf_in_addr <= 0 ;
	end
	else if ( buf_in_commit ) begin
		buf_in_addr <= 0 ;
	end
	else if ( buf_in_wren ) begin
		buf_in_addr <= buf_in_addr + 1 ;
	end
end	


//managing  setup stage  
always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		parse_setup_pkt <= 0 ;
	end
	else begin
		setup_in_ready <= 1 ;
		buf_in_commit_d <= buf_in_commit ;
		if ( buf_in_commit && !buf_in_commit_d && !pass_data_to_user  && ltssm_state == LT_U0 ) begin
			if ( rx_dpp_crcgood && rx_dph_setup && ( rx_dph_len == 16'd8 ) && ( rx_dph_endp == 4'd0 ) ) begin
            parse_setup_pkt <= 1 ;
         end
         else begin
            parse_setup_pkt <= 0 ;            
         end
		end
		else begin
			parse_setup_pkt <=  0 ;
		end
	end
end

// mux setup data , user data 
wire [7:0] 	setup_wr_addr =  (pass_data_to_user) ? 0 : buf_in_addr 	;
wire [31:0] setup_wr_data =  (pass_data_to_user) ? 0 : buf_in_data 	;
wire 		   setup_wr_en   =  (pass_data_to_user) ? 0 : buf_in_wren 	;

wire [7:0] 	datapkt_wr_addr 	   = ( pass_data_to_user ) ? buf_in_addr : 0 ;
wire 		   datapkt_wr_en   	   = ( pass_data_to_user && !wait_user_commit_request ) ? buf_in_wren : 0 ;
wire [31:0] datapkt_wr_data 	   = ( pass_data_to_user ) ? buf_in_data : 0 ;
wire 		   datapkt_commit  	   = ( pass_data_to_user && !wait_user_commit_request ) ? buf_in_commit : 0 ;
wire [10:0] datapkt_commit_len 	= ( pass_data_to_user ) ? buf_in_commit_len : 0 ;
wire        datapkt_lpf          = ( pass_data_to_user ) ? buf_in_lpf : 0 ;
 

assign buf_in_ready  =  (pass_data_to_user) ? out_buf_ready : setup_in_ready  ;


generate if (OUT_EP_PP_NUM_P[0 +: 8] != 0) begin : gen_ep0_out_ping_pong
usb3_out_buf 
#(
    .TRANSFER_MAX_SIZE           (OUT_EP_MAX_SIZE_P[0 +: 16])
   ,.TRANSFER_EDNPT_TYPE         (OUT_EP_TYPE_P[0 +: 2])
   ,.TRANSFER_MEM_PP_NUM         (OUT_EP_PP_NUM_P[0 +: 8])
)
ep0_transfer_out_mem_ping_pong
(
    .clk                   (local_clk  ) //input    
   ,.rst_n                 (reset_n    ) //input  

   ,.transfer_out_mem_wr          (datapkt_wr_en) //input          
   ,.transfer_out_mem_wr_data     (datapkt_wr_data) //input  [31:0]  
   ,.transfer_out_mem_commit      (datapkt_commit) //input          
   ,.transfer_out_mem_commit_len  (datapkt_commit_len) //input  [10:0]  
   ,.transfer_out_mem_lpf         (datapkt_lpf) //input          
   ,.transfer_out_mem_restart     (1'b0) //input: EP0 data stages commit or are retried by a new SETUP
   ,.transfer_out_mem_ready       (out_buf_ready) //output         
   
   
   ,.transfer_out_mem_has_data     (transfer_out_mem_has_data) //output          
   ,.transfer_out_mem_len          (transfer_out_mem_len     ) //output [15:0]  
   ,.transfer_out_mem_rd_addr      (transfer_out_mem_rd_addr ) //input  [13:0]  
   ,.transfer_out_mem_rd_data      (transfer_out_mem_rd_data ) //output [31:0]  
   ,.transfer_out_mem_clr          (transfer_out_mem_clr     ) //input          
   
);
end else begin : gen_ep0_out_disabled
    assign out_buf_ready = 1'b0;
    assign transfer_out_mem_has_data = 1'b0;
    assign transfer_out_mem_len = 16'd0;
    assign transfer_out_mem_rd_data = 32'd0;
end endgenerate
// SETUP capture. The 8-byte SETUP DPP arrives as two words at buf_in_addr 0
// and 1; they are taken straight off the write port into packet_setup. When
// the DPP commits with a good CRC the request is latched into
// packet_setup_latch, which holds it for the user while later packets arrive.
// (The vendor design stored the words in a 2-word RAM, read them back one at
// a time into a shift register and then latched that: two extra 32/64-bit
// copies and a readback sequencer for the same result.)
always @ ( posedge local_clk ) begin
	if ( setup_wr_en && setup_wr_addr == 8'd0 ) packet_setup[63:32] <= setup_wr_data ;
	if ( setup_wr_en && setup_wr_addr == 8'd1 ) packet_setup[31:0]  <= setup_wr_data ;
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		packet_setup_latch_act <= 0 ;
	end
	else if ( parse_setup_pkt ) begin
		packet_setup_latch <= packet_setup ;
		packet_setup_latch_act <= 1 ;
	end
	else begin
		packet_setup_latch_act <= 0 ;
	end
end

wire	[7:0]	   packet_setup_reqtype = packet_setup_latch[63:56];	
wire			   packet_setup_dir	   = packet_setup_reqtype[7];
wire	[1:0]	   packet_setup_type	   = packet_setup_reqtype[6:5];
wire	[4:0]	   packet_setup_recpt   = packet_setup_reqtype[4:0];
wire	[7:0]	   packet_setup_req	   = packet_setup_latch[55:48];
wire	[15:0]	packet_setup_wval	   = {packet_setup_latch[39:32], packet_setup_latch[47:40]};
wire	[15:0]	packet_setup_widx	   = {packet_setup_latch[23:16], packet_setup_latch[31:24]};
wire	[15:0]	packet_setup_wlen	   = {packet_setup_latch[7:0], packet_setup_latch[15:8]};

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		pass_data_to_user <= 0 ;
		need_data_from_user <= 0 ;
		setup_pkt_parsed <= 0 ;
		dev_address <= 0 ;
		set_device_suspend <= 0 ;
	end	
	else if ( packet_setup_latch_act ) begin
		setup_pkt_parsed <= 1 ;
		if ( packet_setup_type == SETUP_TYPE_STANDARD && packet_setup_req == REQ_SET_ADDR ) begin
			set_address_act <= 1 ;
			dev_address <= packet_setup_wval[6:0] ;	
			need_data_from_user <= 0 ;
			pass_request_to_user <= 0 ;
		end
		else if ( packet_setup_dir == DEVICE_TO_HOST && packet_setup_wlen > 0 ) begin
			pass_request_to_user <= 1 ;
			need_data_from_user <= 1 ; 
			pass_data_to_user <= 0 ;
		end
		else if ( packet_setup_dir == HOST_TO_DEVICE && packet_setup_wlen > 0 ) begin
			pass_request_to_user <= 1 ; 
			need_data_from_user <= 0 ; 
			pass_data_to_user <= 1 ;
		end
		else begin
			pass_request_to_user <= 1 ;
			need_data_from_user <= 0 ; 
			pass_data_to_user <= 0 ; 			
		end		
	end
	else if ( enter_status_stage || send_stall ) begin
		need_data_from_user <= 0 ; 
		pass_data_to_user <= 0 ; 		
	end
	else begin
		setup_pkt_parsed <= 0 ;
		pass_request_to_user <= 0 ;
		set_address_act <= 0 ;
		set_device_suspend <= 0 ;
	end
end

reg [7:0] clk_cnt ;

always @ ( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) begin
		clk_cnt <= 0 ;
	end
	else if ( set_device_suspend_act_delay ) begin
		clk_cnt <= clk_cnt + 1 ;
	end
	else begin
		clk_cnt <= 0 ;
	end
end
always @ ( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) begin
		set_device_suspend_act <= 0 ;
		set_device_suspend_act_delay <= 0 ;
	end
	else if ( enter_status_stage ) begin
		set_device_suspend_act <= 0 ;
		set_device_suspend_act_delay <= 1 ;
	end
	else if ( set_device_suspend ) begin
		set_device_suspend_act <= 1 ;
	end
	else if ( set_device_suspend_act_delay && clk_cnt == 8'hff ) begin
		set_device_suspend_act_delay <= 0 ;
	end	
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if (!reset_n) begin
		set_device_low_power_state <= 0 ;
	end
	else if ( set_device_low_power_state_ack ) begin
		set_device_low_power_state <= 0 ;
	end
	else if ( set_device_suspend_act_delay && clk_cnt == 8'hff  ) begin
		set_device_low_power_state <= 1 ;
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		request_active 	<= 0 ;
	end
	else if ( pass_request_to_user ) begin
		request_active 	<= 1 ;
	end
	else begin
		request_active 	<= 0 ;	
	end
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		wait_user_commit_request <= 0 ;
	end
	else if ( !wait_user_commit_request && request_active ) begin
		wait_user_commit_request <= 1 ; 
	end
	else if ( wait_user_commit_request && ( request_commit | send_stall )  ) begin
		wait_user_commit_request <= 0 ;
	end
end

always @ ( * ) begin
	bmRequestType	<= packet_setup_reqtype ;
	bRequest		<= packet_setup_req  ;
	wValue			<= packet_setup_wval ;
	wIndex			<= packet_setup_widx ;
	wLength			<= packet_setup_wlen ;	
end

always @ ( posedge local_clk or negedge reset_n ) begin
	if ( !reset_n ) begin
		set_address <= 0 ;
	end
	else if ( set_address_act ) begin
		set_address <= 1 ;
	end
	else if ( set_address_ack ) begin
		set_address <= 0 ;
	end
end


generate if (IN_EP_PP_NUM_P[0 +: 8] != 0) begin : gen_ep0_in_ping_pong
usb3_in_buf 
#(
    .TRANSFER_MAX_SIZE           (IN_EP_MAX_SIZE_P[0 +: 16])
   ,.TRANSFER_EDNPT_TYPE         (IN_EP_TYPE_P[0 +: 2])
   ,.TRANSFER_MEM_PP_NUM         (IN_EP_PP_NUM_P[0 +: 8])
)ep0_transfer_in_mem_ping_pong
(
    .clk               (local_clk) //input  
   ,.rst_n             (reset_n  ) //input  

   ,.transfer_in_mem_wr            (transfer_in_mem_wr        ) //input           
   ,.transfer_in_mem_wr_mask       (transfer_in_mem_wr_mask   ) //input  [3:0]   
   ,.transfer_in_mem_wr_addr       (transfer_in_mem_wr_addr   ) //input  [13:0]  
   ,.transfer_in_mem_wr_data       (transfer_in_mem_wr_data   ) //input  [31:0]  
   ,.transfer_in_mem_commit        (transfer_in_mem_commit && !wait_user_commit_request   ) //input          
   ,.transfer_in_mem_commit_len    (transfer_in_mem_commit_len) //input  [15:0]  
   ,.transfer_in_mem_ready         (transfer_in_mem_ready     ) //output          
   ,.transfer_in_done              (transfer_in_done          ) //output          
   ,.transfer_in_mem_empty         (transfer_in_mem_empty     )
     
   ,.transfer_in_pkt_ready          (buf_out_hasdata) //output           
   ,.transfer_in_pkt_len            (buf_out_len    ) //output   [10:0]  
   ,.transfer_in_pkt_last           (buf_out_last   ) //output           
   ,.transfer_in_pkt_rd_en          (buf_out_rden   ) //input           
   ,.transfer_in_pkt_sent           (buf_out_arm    ) //input           
   ,.transfer_in_pkt_rd_data        (buf_out_q      ) //output   [31:0]  
   
   ,.transfer_in_pkt_acked          (buf_out_dp_acked)   //input          
   ,.transfer_in_pkt_rty            (in_ep_rty       )   //input          
   
);
end else begin : gen_ep0_in_disabled
    assign transfer_in_mem_ready = 1'b0;
    assign transfer_in_done = 1'b0;
    assign transfer_in_mem_empty = 1'b1;
    assign buf_out_hasdata = 1'b0;
    assign buf_out_len = 11'd0;
    assign buf_out_last = 1'b0;
    assign buf_out_q = 32'd0;
end endgenerate


endmodule