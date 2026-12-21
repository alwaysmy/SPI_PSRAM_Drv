`timescale 1ns/1ns
`include "usb3_desc_len.vh"
module usb3_app_ctrl_xfer 
#(
   // Product identity, written over the device descriptor of usb3_desc_data.vh.
   parameter [15:0] USB_VID       = 16'h33AA,
   parameter [15:0] USB_PID       = 16'h0000,
   parameter [15:0] USB_BCDDEVICE = 16'h0000
)
(
	input wire 	clk 
	,input wire rst_n

	// requests
	,input wire			   request_active 	
	,input wire	[7:0]	   bmRequestType	
	,input wire	[7:0]	   bRequest		
	,input wire	[15:0]	wValue			
	,input wire	[15:0]	wIndex			
	,input wire	[15:0]	wLength	
   ,output reg          request_commit
   ,input  wire         wait_user_commit_request    
   ,output reg [15:0]   in_ep_halt 
   ,output reg [15:0]   out_ep_halt 
   ,input wire          warm_or_hot_reset

	// ep0 IN  
   ,output  reg        transfer_in_mem_wr              
   ,output  reg [3:0]  transfer_in_mem_wr_mask       
   ,output  reg [13:0] transfer_in_mem_wr_addr       	
   ,output  reg [31:0] transfer_in_mem_wr_data       		 	
   ,output  reg        transfer_in_mem_commit        		
   ,output  reg [15:0] transfer_in_mem_commit_len    	
   ,input   wire       transfer_in_mem_ready         
   ,input   wire       transfer_in_done            
   
	// ep0 OUT	
   ,input   wire        transfer_out_mem_has_data    
   ,input   wire [15:0] transfer_out_mem_len        
   ,output  reg  [13:0] transfer_out_mem_rd_addr    
   ,input   wire [31:0] transfer_out_mem_rd_data    
   ,output  reg         transfer_out_mem_clr        
 


	,output wire [7:0]   current_config_value
	,output reg 		   set_interface
	,output reg [15:0]	set_interface_num 
	,output reg [15:0]   set_interface_alt_setting

);


localparam ST_W                     =  4     ;
localparam ST_IDLE                  =  4'd0  ;
localparam ST_SETUP_STAGE           =  4'd1  ;
localparam ST_CMT_REQ               =  4'd2  ;
localparam ST_DATA_IN_STAGE         =  4'd3  ;
localparam ST_DATA_IN_STAGE_PREP    =  4'd4  ;
localparam ST_DATA_IN_STAGE_COMMIT  =  4'd5  ;
localparam ST_DATA_OUT_STAGE        =  4'd6  ;
localparam ST_DATA_OUT_STAGE_PREP   =  4'd7  ;
localparam ST_DATA_OUT_STAGE_COMMIT =  4'd8  ;
reg [ST_W-1:0] state ;


localparam DIR_HOST_TO_DEVICE = 1'b0 ;
localparam DIR_DEVICE_TO_HOST = 1'b1 ;

localparam TYPE_STANDARD = 2'd0 ;
localparam TYPE_CLASS    = 2'd1 ;
localparam TYPE_VENDOR   = 2'd2 ;

localparam RECIPIENT_DEVICE 	= 5'd0 ;
localparam RECIPIENT_INTF	 	= 5'd1 ;
localparam RECIPIENT_ENDPT	   = 5'd2 ;

localparam GET_STATUS            = 8'd0  ;
localparam STANDARD_STATUS       = 8'h00 ;
localparam PTM_STATUS            = 8'h01 ;

localparam CLEAR_FEATURE            = 8'd1  ;
localparam SET_FEATURE              = 8'd3  ;
localparam ENDPOINT_HALT_FS         = 16'd0 ;
localparam FUNCTION_SUSPEND_FS      = 16'd0 ; 
localparam DEVICE_REMOTE_WAKEUP_FS  = 16'd1 ;
localparam TEST_MODE_FS             = 16'd2 ;
localparam b_hnp_enable_FS          = 16'd3 ;
localparam a_hnp_support_FS         = 16'd4 ;
localparam a_alt_hnp_support_FS     = 16'd5 ;
localparam WUSB_DEVICE_FS           = 16'd6 ;
localparam U1_ENABLE_FS             = 16'd48;
localparam U2_ENABLE_FS             = 16'd49;
localparam LTM_ENABLE_FS            = 16'd50;
localparam B3_NTF_HOST_REL_FS       = 16'd51;
localparam B3_RSP_ENABLE_FS         = 16'd52;
localparam LDM_ENABLE_FS            = 16'd53;

localparam SET_ADDRESS           = 8'd5  ;

localparam GET_DESCRIPTOR                                                  = 8'd6   ;
localparam DEVICE_DESCRIPTOR_TYPE                                          = 8'd1   ;
localparam CONFIGURATION_DESCRIPTOR_TYPE                                   = 8'd2   ;
localparam STRING_DESCRIPTOR_TYPE                                          = 8'd3   ;
localparam INTERFACE_DESCRIPTOR_TYPE                                       = 8'd4   ;
localparam ENDPOINT_DESCRIPTOR_TYPE                                        = 8'd5   ;
localparam INTERFACE_POWER_DESCRIPTOR_TYPE                                 = 8'd8   ;
localparam OTG_DESCRIPTOR_TYPE                                             = 8'd9   ;
localparam DEBUG_DESCRIPTOR_TYPE                                           = 8'd10  ;
localparam INTERFACE_ASSOCIATION_DESCRIPTOR_TYPE                           = 8'd11  ;
localparam BOS_DESCRIPTOR_TYPE                                             = 8'd15  ;
localparam DEVICE_CAPABILITY_DESCRIPTOR_TYPE                               = 8'd16  ;
localparam SUPERSPEED_USB_ENDPOINT_COMPANION_DESCRIPTOR_TYPE               = 8'd48  ;
localparam SUPERSPEEDPLUS_ISOCHRONOUS_ENDPOINT_COMPANION_DESCRIPTOR_TYPE   = 8'd49  ;

localparam SET_DESCRIPTOR        = 8'd7  ;
localparam GET_CONFIGURATION     = 8'd8  ;
localparam SET_CONFIGURATION     = 8'd9  ;
localparam GET_INTERFACE         = 8'd10 ;
localparam SET_INTERFACE         = 8'd11 ;
localparam SYNCH_FRAME           = 8'd12 ;
localparam SET_ENCRYPTION        = 8'd13 ;
localparam GET_ENCRYPTION        = 8'd14 ;
localparam SET_HANDSHAKE         = 8'd15 ;
localparam GET_HANDSHAKE         = 8'd16 ;
localparam SET_CONNECTION        = 8'd17 ;
localparam SET_SECURITY_DATA     = 8'd18 ;
localparam GET_SECURITY_DATA     = 8'd19 ;
localparam SET_WUSB_DATA         = 8'd20 ;
localparam LOOPBACK_DATA_WRITE   = 8'd21 ;
localparam LOOPBACK_DATA_READ    = 8'd22 ;
localparam SET_INTERFACE_DS      = 8'd23 ;
localparam SET_SEL               = 8'd48 ;
localparam SET_ISOCH_DELAY       = 8'd49 ;


localparam [7:0] GET_COM_ID = 8'hEE ;

localparam BYTE = 8'b0 ;


reg [7:0]   bmRequestType_latch ;
reg [7:0]   bRequest_latch      ;
reg [15:0]  wValue_latch        ;
reg [15:0]  wIndex_latch        ;
reg [15:0]  wLength_latch       ;
reg [15:0] transfer_len ;
reg [15:0] transfer_in_len_cnt ;
reg [15:0] transfer_out_len_cnt ;
reg data_in_stage_end ;
reg data_out_stage_end ;
reg        transfer_out_mem_rd ;

reg [15:0] transfer_out_mem_len_latch ;

wire [15:0] transfer_len_mux_out ;

reg            transfer_out_data_val ;
reg [31:0]     transfer_out_data ;
reg [15-2:0]   transfer_out_data_pt ;

reg [7:0]  U1SEL ;
reg [7:0]  U1PEL ;
reg [15:0] U2SEL ;
reg [15:0] U2PEL ;

reg [15:0] Delay ;

reg u1_enable ;
reg u2_enable ;
reg remoke_wakeup ;
reg LTM_enable ;

reg self_powered = 1 ; 
reg function_remote_wakeup = 0 ; 
reg function_remote_wakeup_capable = 0 ;
reg [15:0] LDM_Link_Delay = 0 ;
reg LDM_enable = 0 ;
reg LDM_valid = 0 ;

reg [31:0] device_standard_status_mem [0:0] ;

reg [31:0] interface_standard_status_mem [0:0] ;

reg [31:0] endpoint_standard_status_mem [0:0] ;

reg [31:0] endpoint_PTM_status_mem [0:0] ; 

reg [31:0] device_descriptor_mem        [0:`DESCR_USB3_DEVICE_LEN /4] ;
reg [31:0] configuration_descriptor_mem [0:`DESCR_USB3_CONFIG_LEN /4] ;
reg [31:0] bos_descriptor_mem           [0:`DESCR_USB3_BOS_LEN /4] ;
reg [31:0] string0_descriptor_mem       [0:`DESCR_USB3_STR0_LEN /4] ;
reg [31:0] string1_descriptor_mem       [0:`DESCR_USB3_STR1_LEN /4] ;
reg [31:0] string2_descriptor_mem       [0:`DESCR_USB3_STR2_LEN /4] ;
reg [31:0] stringMSFT_descriptor_mem    [0:`DESCR_USB3_MSFT_LEN /4] ;
reg [31:0] compatibleID_descriptor_mem  [0:`DESCR_USB3_compatibleID_LEN /4] ;

reg [7:0] interface_alternate_setting ;

reg [31:0] interface_alternate_setting_mem [0:0] ;

reg [7:0] configuration_value ;

reg [31:0] configuration_value_mem [0:0] ;

reg [31:0] transfer_in_data_mux ;

reg [13:0] transfer_in_data_mux_rd_addr ;

reg Halt = 0 ;

reg Device_State_Configured ;

integer i ;

always @ ( posedge clk or negedge rst_n ) begin
   if ( !rst_n ) begin
      state <= ST_IDLE ;
      
      bmRequestType_latch	         <=  0 ; 
      bRequest_latch		            <=  0 ;
      wValue_latch			         <=  0 ;
      wIndex_latch			         <=  0 ;
      wLength_latch	               <=  0 ;
      request_commit                <=  0 ;
               
      transfer_len                  <= 0 ;
         
      transfer_in_mem_wr            <= 0 ;
      transfer_in_mem_wr_mask       <= 0 ;
      transfer_in_mem_wr_addr       <= 0 ;
      transfer_in_mem_wr_data       <= 0 ;
      transfer_in_mem_commit        <= 0 ;
      transfer_in_mem_commit_len    <= 0 ;
      
      transfer_out_mem_rd           <= 0 ;
      transfer_out_mem_rd_addr      <= 0 ;
      transfer_out_mem_clr          <= 0 ;        
      
            
   end
   else begin
      case ( state ) 
      ST_IDLE:begin
         state                         <= ( request_active ) ?  ST_SETUP_STAGE : state ;
                  
         bmRequestType_latch	         <= ( request_active ) ? bmRequestType  : 0 ; 
         bRequest_latch		            <= ( request_active ) ? bRequest       : 0 ;
         wValue_latch			         <= ( request_active ) ? wValue         : 0 ;
         wIndex_latch			         <= ( request_active ) ? wIndex         : 0 ;
         wLength_latch	               <= ( request_active ) ? wLength        : 0 ;

         request_commit <= 0 ;
                  
         transfer_len                  <= 0 ;
            
         transfer_in_mem_wr            <= 0 ;
         transfer_in_mem_wr_mask       <= 0 ;
         transfer_in_mem_wr_addr       <= 0 ;
         transfer_in_mem_wr_data       <= 0 ;
         transfer_in_mem_commit        <= 0 ;
         transfer_in_mem_commit_len    <= 0 ;
         
         transfer_out_mem_rd           <= 0 ;
         transfer_out_mem_rd_addr      <= 0 ;
         transfer_out_mem_clr          <= 0 ;     
       
      end               
      ST_SETUP_STAGE:begin
         //state <= ( wLength_latch != 0 && bmRequestType_latch[7] == DIR_HOST_TO_DEVICE ) ? ST_DATA_OUT_STAGE_PREP : 
         //         ( wLength_latch != 0 && bmRequestType_latch[7] == DIR_DEVICE_TO_HOST ) ? ST_DATA_IN_STAGE_PREP  : ST_IDLE ;

         state <= ST_CMT_REQ ; 

         case ( bmRequestType_latch [6:5] ) 
         TYPE_STANDARD: begin
            case ( bRequest_latch )
            GET_STATUS:begin
               transfer_len <= ( wValue_latch[7:0] ==  STANDARD_STATUS ) ? 2 : 
                               ( wValue_latch[7:0] ==  PTM_STATUS      ) ? 4 : 0 ;
               request_commit <= 1 ;

            end
            CLEAR_FEATURE:begin
               if ( bmRequestType_latch[6:0] == {TYPE_STANDARD,RECIPIENT_DEVICE} ) begin
                  if ( wValue_latch == U1_ENABLE_FS || wValue_latch == U2_ENABLE_FS || wValue_latch == LTM_ENABLE_FS || wValue_latch == FUNCTION_SUSPEND_FS ) begin
                     request_commit <= ( Device_State_Configured ) ? 1 : 0 ;
                  end
               end
               else if ( bmRequestType_latch[6:0] == {TYPE_STANDARD,RECIPIENT_ENDPT} ) begin
                  if ( wValue_latch == ENDPOINT_HALT_FS ) begin
                     request_commit <= 1 ;
                  end
               end
               else if ( bmRequestType_latch[6:0] == {TYPE_STANDARD,RECIPIENT_INTF} ) begin
                  if ( wValue_latch == FUNCTION_SUSPEND_FS ) begin
                     request_commit <= 1 ;
                  end
               end                               
            end 
            SET_FEATURE: begin
               if ( bmRequestType_latch[6:0] == {TYPE_STANDARD,RECIPIENT_DEVICE} ) begin
                  if ( wValue_latch == U1_ENABLE_FS || wValue_latch == U2_ENABLE_FS || wValue_latch == LTM_ENABLE_FS || wValue_latch == FUNCTION_SUSPEND_FS ) begin
                     request_commit <= ( Device_State_Configured ) ? 1 : 0 ;
                  end
               end
               else if ( bmRequestType_latch[6:0] == {TYPE_STANDARD,RECIPIENT_ENDPT} ) begin
                  if ( wValue_latch == ENDPOINT_HALT_FS ) begin
                     request_commit <= 1 ;
                  end
               end
               else if ( bmRequestType_latch[6:0] == {TYPE_STANDARD,RECIPIENT_INTF} ) begin
                  if ( wValue_latch == FUNCTION_SUSPEND_FS ) begin
                     request_commit <= 1 ;
                  end
               end 
            end
            GET_DESCRIPTOR: begin
               case ( wValue_latch [15:8] )  
               DEVICE_DESCRIPTOR_TYPE       : begin transfer_len <= `DESCR_USB3_DEVICE_LEN   ; request_commit <= 1 ; end 
               CONFIGURATION_DESCRIPTOR_TYPE: begin transfer_len <= `DESCR_USB3_CONFIG_LEN   ; request_commit <= 1 ; end 
               BOS_DESCRIPTOR_TYPE          : begin transfer_len <= `DESCR_USB3_BOS_LEN      ; request_commit <= 1 ; end 
               STRING_DESCRIPTOR_TYPE       : begin 
                  case ( wValue_latch[7:0] ) 
                  0  : begin transfer_len <= `DESCR_USB3_STR0_LEN ; request_commit <= 1 ; end
                  1  : begin transfer_len <= `DESCR_USB3_STR1_LEN ; request_commit <= 1 ; end
                  2  : begin transfer_len <= `DESCR_USB3_STR2_LEN ; request_commit <= 1 ; end
                  238: begin transfer_len <= `DESCR_USB3_MSFT_LEN ; request_commit <= 1 ; end
                  default:;
                  endcase 
               end
               default:;
               endcase 
            end
            SET_DESCRIPTOR:;
            GET_CONFIGURATION: begin transfer_len <= 1  ; request_commit <= 1 ; end 
            SET_CONFIGURATION: begin
                if ( wValue_latch == 0 || wValue_latch == 1 ) begin
                     request_commit <= 1 ;
                end
                else begin
                     request_commit <= 0 ;
                end
            end
            GET_INTERFACE: begin transfer_len <= 1 ; request_commit <= 1 ; end 
            SET_INTERFACE: request_commit <= 1 ;
            SYNCH_FRAME:;
            SET_ENCRYPTION:;
            GET_ENCRYPTION:;
            SET_HANDSHAKE:;
            GET_HANDSHAKE:;
            SET_CONNECTION:;
            SET_SECURITY_DATA:;
            GET_SECURITY_DATA:;
            SET_WUSB_DATA:;
            LOOPBACK_DATA_WRITE:;
            LOOPBACK_DATA_READ:;
            SET_INTERFACE_DS:;
            SET_SEL: begin transfer_len <= 6 ;request_commit <= 1 ; end 
            SET_ISOCH_DELAY: request_commit <= 1 ;
            default:;            
            endcase 
         end
         TYPE_VENDOR:begin
            case ( bRequest_latch )
            GET_COM_ID : begin transfer_len <= 40 ; request_commit <= 1 ; end               
            default:;
            endcase 
         end
         default:;
         endcase  
      end
      ST_CMT_REQ:begin
         state <= ( !request_commit                                                    ) ? ST_IDLE                :                                                            
                  ( wLength_latch != 0 && bmRequestType_latch[7] == DIR_HOST_TO_DEVICE ) ? ST_DATA_OUT_STAGE_PREP : 
                  ( wLength_latch != 0 && bmRequestType_latch[7] == DIR_DEVICE_TO_HOST ) ? ST_DATA_IN_STAGE_PREP  : ST_IDLE ;  
         
         request_commit <= 0 ;

      end    
      ST_DATA_IN_STAGE_PREP:begin
         state <= ST_DATA_IN_STAGE ;
      end
      ST_DATA_IN_STAGE:begin
         state <= ( data_in_stage_end ) ? ST_DATA_IN_STAGE_COMMIT : state ;
         
      
         transfer_in_mem_wr            <= 1 ;
         transfer_in_mem_wr_mask       <= 0 ;
         transfer_in_mem_wr_addr       <= ( transfer_in_mem_wr ) ? transfer_in_mem_wr_addr + 1 : transfer_in_mem_wr_addr ;
         transfer_in_mem_wr_data       <= transfer_in_data_mux        ;
         transfer_in_mem_commit        <= 0 ;
         transfer_in_mem_commit_len    <= 0 ;   
         
         
      
      end
      ST_DATA_IN_STAGE_COMMIT:begin
         state <= ST_IDLE ;
         
         transfer_in_mem_wr            <= 0 ;
         transfer_in_mem_wr_mask       <= 0 ;
         transfer_in_mem_wr_addr       <= 0 ;
         transfer_in_mem_wr_data       <= 0 ;
         transfer_in_mem_commit        <= 1 ;
         transfer_in_mem_commit_len    <= transfer_len_mux_out ;
         
      end
      ST_DATA_OUT_STAGE_PREP:begin
         if ( transfer_out_mem_has_data ) begin
            state <= ST_DATA_OUT_STAGE ;         
         end
      end
      ST_DATA_OUT_STAGE: begin
         state <= ( transfer_out_mem_has_data && data_out_stage_end ) ? ST_DATA_OUT_STAGE_COMMIT : state ;
         
         transfer_out_mem_rd           <= ( transfer_out_mem_has_data ) ? 1                            :  transfer_out_mem_rd ;
         transfer_out_mem_rd_addr      <= ( transfer_out_mem_has_data ) ? transfer_out_mem_rd_addr + 1 :  transfer_out_mem_rd_addr ;
         transfer_out_mem_clr          <= 0 ;           
               
      end
      ST_DATA_OUT_STAGE_COMMIT: begin
         state <= ST_IDLE ;
         
         transfer_out_mem_rd           <= 0 ;
         transfer_out_mem_rd_addr      <= 0 ;
         transfer_out_mem_clr          <= 1 ;           
     
      end
      default:;
      endcase 
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      transfer_in_len_cnt <= 0 ;
   end
   else if ( state == ST_DATA_IN_STAGE ) begin
      transfer_in_len_cnt <= transfer_in_len_cnt + 4 ;
   end
   else begin
      transfer_in_len_cnt <= 0 ;
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      transfer_out_len_cnt <= 0 ;
   end
   else if ( state == ST_DATA_OUT_STAGE  && transfer_out_mem_has_data ) begin
      transfer_out_len_cnt <= transfer_out_len_cnt + 4 ;
   end
   else begin
      transfer_out_len_cnt <= 0 ;
   end
end


always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      data_in_stage_end <= 0 ;
   end
   else if ( transfer_len_mux_out[15:2] == 0 ) begin
      data_in_stage_end <= 1 ;
   end
   else if ( transfer_in_len_cnt + 4 >= transfer_len_mux_out ) begin
      data_in_stage_end <= 1 ;
   end
   else begin
      data_in_stage_end <= 0 ;
   end
end


always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      transfer_out_mem_len_latch <= 0 ;
   end
   else if ( state == ST_DATA_OUT_STAGE_PREP ) begin
      transfer_out_mem_len_latch <= transfer_out_mem_len ;
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      data_out_stage_end <= 0 ;
   end
   else if ( transfer_out_mem_has_data && !(|transfer_out_mem_len_latch[15:2]) ) begin
      data_out_stage_end <= 1 ;
   end
   else if ( transfer_out_mem_has_data && transfer_out_len_cnt + 4 >= transfer_out_mem_len_latch ) begin
      data_out_stage_end <= 1 ;
   end
   else begin
      data_out_stage_end <= 0 ;
   end
end
 

// Limit IN transfer length 
assign transfer_len_mux_out = ( transfer_len < wLength_latch ) ? transfer_len : wLength_latch ;


// passing through data and its index of data_stage of OUT transfer 
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      transfer_out_data_val <= 0 ;
      transfer_out_data     <= 0 ;
   end
   else if ( transfer_out_mem_rd ) begin
      transfer_out_data_val <= 1 ;
      transfer_out_data     <= transfer_out_mem_rd_data ;
   end
   else begin
      transfer_out_data_val <= 0 ;
      transfer_out_data     <= 0 ; 
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      transfer_out_data_pt <= 0 ;
   end
   else if ( transfer_out_data_val ) begin
      transfer_out_data_pt <= transfer_out_data_pt + 1 ;
   end
   else begin
      transfer_out_data_pt <= 0 ;
   end
end


// Set SEL request 
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      U1SEL <= 0 ;
      U1PEL <= 0 ;
      U2SEL <= 0 ;
      U2PEL <= 0 ;
   end
   else if ( transfer_out_data_val && bmRequestType_latch[6:5] == TYPE_STANDARD && bRequest_latch == SET_SEL ) begin
      case ( transfer_out_data_pt ) 
      0: begin
         {U2SEL,U1PEL,U1SEL} <= transfer_out_data ; 
      end
      1: begin
         U2PEL <= transfer_out_data [15:0] ;
      end
      default:;
      endcase 
   end
end


// Set Isochronous Delay request
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      Delay <= 0 ;
   end
   else if ( state == ST_SETUP_STAGE && bmRequestType_latch [6:5] == TYPE_STANDARD && bRequest_latch == SET_ISOCH_DELAY ) begin
      Delay <= wValue_latch ;
   end
end

// Set Feature request && Clear Feature request 
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      u1_enable      <= 0 ;
      u2_enable      <= 0 ;
      remoke_wakeup  <= 0 ;
      LTM_enable     <= 0 ;
   end
   else if ( warm_or_hot_reset ) begin
      u1_enable      <= 0 ;
      u2_enable      <= 0 ;
      remoke_wakeup  <= 0 ;
      LTM_enable     <= 0 ;
   end
   else if (  state == ST_CMT_REQ && bmRequestType_latch [6:0] == {TYPE_STANDARD,RECIPIENT_DEVICE} && bRequest_latch == SET_FEATURE  ) begin
      u1_enable       <= ( wValue_latch == U1_ENABLE_FS             && request_commit ) ?  1 : u1_enable        ;
      u2_enable       <= ( wValue_latch == U2_ENABLE_FS             && request_commit ) ?  1 : u2_enable        ;
      remoke_wakeup   <= ( wValue_latch == DEVICE_REMOTE_WAKEUP_FS  && request_commit ) ?  1 : remoke_wakeup    ;
      LTM_enable      <= ( wValue_latch == LTM_ENABLE_FS            && request_commit ) ?  1 : LTM_enable       ;      
   end
   else if (  state == ST_CMT_REQ && bmRequestType_latch [6:0] ==  {TYPE_STANDARD,RECIPIENT_DEVICE} && bRequest_latch == CLEAR_FEATURE  ) begin
      u1_enable       <= ( wValue_latch == U1_ENABLE_FS             && request_commit ) ?  0 : u1_enable        ;
      u2_enable       <= ( wValue_latch == U2_ENABLE_FS             && request_commit ) ?  0 : u2_enable        ;
      remoke_wakeup   <= ( wValue_latch == DEVICE_REMOTE_WAKEUP_FS  && request_commit ) ?  0 : remoke_wakeup    ;
      LTM_enable      <= ( wValue_latch == LTM_ENABLE_FS            && request_commit ) ?  0 : LTM_enable       ;      
   end   
end   

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      out_ep_halt <= 0 ;
      in_ep_halt  <= 0 ;      
   end
   else if ( state == ST_CMT_REQ && request_commit && bmRequestType_latch [6:0] == {TYPE_STANDARD,RECIPIENT_ENDPT} && bRequest_latch == SET_FEATURE && wValue_latch == ENDPOINT_HALT_FS  ) begin
      if ( !wIndex_latch[7] ) begin
         out_ep_halt[ wIndex_latch [6:0] ] <= 1 ;
      end
      else begin
         in_ep_halt[ wIndex_latch [6:0] ] <= 1 ;
      end         
   end
   else if ( state == ST_CMT_REQ && request_commit && bmRequestType_latch [6:0] == {TYPE_STANDARD,RECIPIENT_ENDPT} && bRequest_latch == CLEAR_FEATURE && wValue_latch == ENDPOINT_HALT_FS  ) begin
      if ( !wIndex_latch[7] ) begin
         out_ep_halt[ wIndex_latch [6:0] ] <= 0 ;
      end
      else begin
         in_ep_halt[ wIndex_latch [6:0] ] <= 0 ;
      end     
   end
end

// Get Status request response
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      for ( i = 0 ; i < 1 ; i = i + 1 ) begin
         device_standard_status_mem[i] <= 0 ;
      end
   end
   else begin
      device_standard_status_mem[0] <= {   BYTE 
                                          ,BYTE
                                          ,BYTE
                                          ,3'b0,LTM_enable,u2_enable,u1_enable,remoke_wakeup,self_powered
                                       } ;
   end
end

// 

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      for ( i = 0 ; i < 1 ; i = i + 1 ) begin
         interface_standard_status_mem[i] <= 0 ;
      end
   end
   else begin
      interface_standard_status_mem[0] <= {   BYTE                                    
                                             ,BYTE                                    
                                             ,BYTE                                    
                                             ,6'b0,function_remote_wakeup,function_remote_wakeup_capable                                 
                                          } ;
   end  
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      for ( i = 0 ; i < 1 ; i = i + 1 ) begin
         endpoint_standard_status_mem[i] <= 0 ;
      end
   end
   else begin
         endpoint_standard_status_mem[0] <= {    BYTE
                                                ,7'b0,Halt          
                                             };
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      for ( i = 0 ; i < 1 ; i = i + 1 ) begin
         endpoint_PTM_status_mem[i] <= 0 ;
      end
   end
   else begin
      endpoint_PTM_status_mem[0] <= {   LDM_Link_Delay [15:8]
                                       ,LDM_Link_Delay [7:0] 
                                       ,BYTE
                                       ,6'b0,LDM_valid,LDM_enable
                                    };
   end
end







// Get Descriptor request
// Descriptor content is synthesizable constant data (word packed) from usb3_desc_data.vh.
// The vendor reference loaded these arrays with $readmemh from
// ../../prj/src/usb30_user_layer/descriptors/*.dat, which ties elaboration to a working directory.
`include "usb3_desc_data.vh"
// idVendor/idProduct (bytes 8..11) and bcdDevice (bytes 12..13) from parameters.
initial begin
   device_descriptor_mem[2] = { USB_PID, USB_VID };
   device_descriptor_mem[3] = { device_descriptor_mem[3][31:16], USB_BCDDEVICE };
end


// Get Interface request && Set Interface request
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      interface_alternate_setting <= 0 ;
      set_interface <= 0 ;
      set_interface_num <= 0 ;
      set_interface_alt_setting <= 0 ;
   end
   else if (  state == ST_CMT_REQ && request_commit && bmRequestType_latch [6:5] == TYPE_STANDARD && bRequest_latch == SET_INTERFACE  ) begin
      interface_alternate_setting <= wValue_latch [7:0] ;
      set_interface <= 1 ;
      set_interface_num <= wIndex_latch ;
      set_interface_alt_setting <= wValue_latch  ;    
   end
   else begin
      set_interface <= 0 ;
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      for ( i = 0 ; i < 1 ; i = i + 1 ) begin
         interface_alternate_setting_mem[i] <= 0 ;
      end
   end
   else begin
      interface_alternate_setting_mem[0] <= {    BYTE
                                                ,BYTE
                                                ,BYTE
                                                ,interface_alternate_setting
                                             };
   end
end



// Get Configuration request && Set Configuration request 
always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      configuration_value <= 0 ;
   end
   else if (  state == ST_CMT_REQ && bmRequestType_latch [6:5] == TYPE_STANDARD && bRequest_latch == SET_CONFIGURATION && request_commit ) begin
      configuration_value <= wValue_latch[7:0] ;
   end
   // USB reset returns the device to the unconfigured default state (USB 3.2 9.1).
   // The vendor register was only cleared by the pipe reset, so a hot/warm reset
   // left usb_configured=1 (observed by the e2e reset gate).
   else if ( warm_or_hot_reset ) begin
      configuration_value <= 0 ;
   end
end

always @ ( posedge clk or negedge rst_n ) begin
   if (!rst_n) begin
      for ( i = 0 ; i < 1 ; i = i + 1 ) begin
         configuration_value_mem[i] <= 0 ;
      end
   end
   else begin
      configuration_value_mem [0] <= {     BYTE
                                          ,BYTE
                                          ,BYTE
                                          ,configuration_value
                                    };   
   end
end

assign current_config_value = configuration_value ;

always @ ( posedge clk or negedge rst_n ) begin
   if ( !rst_n ) begin
      Device_State_Configured <= 0 ;
   end
   else begin
      Device_State_Configured <= current_config_value != 0 ;
   end
end

// Mux transfer in data 
always @ ( posedge clk or negedge rst_n ) begin
   if ( !rst_n ) begin
      transfer_in_data_mux_rd_addr <= 0 ;
   end 
   else begin
      transfer_in_data_mux_rd_addr <= ( state == ST_DATA_IN_STAGE ) ? transfer_in_data_mux_rd_addr + 1 : 0 ; 
   end
end

always @ ( * ) begin
   case ( {bmRequestType_latch,bRequest_latch} ) 
   {{DIR_DEVICE_TO_HOST,TYPE_STANDARD,RECIPIENT_DEVICE},GET_STATUS } : begin
      transfer_in_data_mux <= device_standard_status_mem[transfer_in_data_mux_rd_addr] ;
   end
   {{DIR_DEVICE_TO_HOST,TYPE_STANDARD,RECIPIENT_INTF}, GET_STATUS } : begin
      transfer_in_data_mux <= interface_standard_status_mem[transfer_in_data_mux_rd_addr] ;
   end 
   {{DIR_DEVICE_TO_HOST,TYPE_STANDARD,RECIPIENT_ENDPT},GET_STATUS } : begin
      if ( wValue_latch [7:0] == PTM_STATUS ) begin
         transfer_in_data_mux <= endpoint_PTM_status_mem[transfer_in_data_mux_rd_addr] ;    
      end
      else begin
         transfer_in_data_mux <= endpoint_standard_status_mem[transfer_in_data_mux_rd_addr] ;            
      end
   end
   {{DIR_DEVICE_TO_HOST,TYPE_STANDARD,RECIPIENT_DEVICE},GET_DESCRIPTOR}: begin
      case ( wValue_latch [15:8] )  
      DEVICE_DESCRIPTOR_TYPE       : transfer_in_data_mux <= device_descriptor_mem        [transfer_in_data_mux_rd_addr];
      CONFIGURATION_DESCRIPTOR_TYPE: transfer_in_data_mux <= configuration_descriptor_mem [transfer_in_data_mux_rd_addr];
      BOS_DESCRIPTOR_TYPE          : transfer_in_data_mux <= bos_descriptor_mem           [transfer_in_data_mux_rd_addr];
      STRING_DESCRIPTOR_TYPE       : begin 
         case ( wValue_latch[7:0] ) 
         0  : transfer_in_data_mux <= string0_descriptor_mem    [transfer_in_data_mux_rd_addr];
         1  : transfer_in_data_mux <= string1_descriptor_mem    [transfer_in_data_mux_rd_addr];
         2  : transfer_in_data_mux <= string2_descriptor_mem    [transfer_in_data_mux_rd_addr];
         238: transfer_in_data_mux <= stringMSFT_descriptor_mem [transfer_in_data_mux_rd_addr];
         default: transfer_in_data_mux <= 0 ;
         endcase 
      end
      default:transfer_in_data_mux<= 0 ;
      endcase 
   end
   {{DIR_DEVICE_TO_HOST,TYPE_STANDARD,RECIPIENT_INTF},GET_INTERFACE} : begin
      transfer_in_data_mux <= interface_alternate_setting_mem [transfer_in_data_mux_rd_addr] ;
   end
   {{DIR_DEVICE_TO_HOST,TYPE_STANDARD,RECIPIENT_DEVICE},GET_CONFIGURATION} : begin
      transfer_in_data_mux <= configuration_value_mem [transfer_in_data_mux_rd_addr] ;
   end
   {{{DIR_DEVICE_TO_HOST},TYPE_VENDOR,RECIPIENT_DEVICE},GET_COM_ID}: begin
      transfer_in_data_mux <= compatibleID_descriptor_mem [transfer_in_data_mux_rd_addr] ;
   end
   default : transfer_in_data_mux <= 0 ;  
   endcase 
end





function [7:0] get_dw_byte ;
   input [31:0] dw_in ;
   input [1:0]  byte_sel ;
  
   begin
      case ( byte_sel )
      0:get_dw_byte = dw_in[7:0] ;
      1:get_dw_byte = dw_in[15:8] ;
      2:get_dw_byte = dw_in[23:16] ;
      3:get_dw_byte = dw_in[31:24] ;
      default:get_dw_byte = 0 ;
      endcase 
   end

endfunction


endmodule 



