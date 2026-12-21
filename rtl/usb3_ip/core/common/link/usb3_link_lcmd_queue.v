module usb3_link_lcmd_queue(
	input wire 		clk 
	,input wire 	rst_n
	
	,input wire 		tx_lcmd_act 
	,input wire [10:0]	tx_lcmd
	
	,input wire 		tx_lcmd_pop
	,output reg [10:0]	tx_lcmd_q
	
	,output reg 		tx_lcmd_empty
	
);


reg [3:0] rd_pt ;
reg [3:0] wr_pt ;
reg [10:0] mem [0:7] ;

wire queue_empty = ( wr_pt == rd_pt ) ;
wire queue_full  = ( wr_pt[3] != rd_pt[3] ) && ( wr_pt[2:0] == rd_pt[2:0] ) ;
wire pop_en      = tx_lcmd_pop && !queue_empty ;
wire push_en     = tx_lcmd_act && ( !queue_full || pop_en ) ;
wire [3:0] wr_pt_next = wr_pt + (push_en ? 4'd1 : 4'd0) ;
wire [3:0] rd_pt_next = rd_pt + (pop_en  ? 4'd1 : 4'd0) ;

//always @ ( posedge clk or negedge rst_n ) begin
always @ ( posedge clk  ) begin
	if ( !rst_n ) begin
		rd_pt <= 0 ;
		wr_pt <= 0 ;
		tx_lcmd_empty <= 1 ; 
		tx_lcmd_q <= 11'd0 ;
	end
	else begin
		wr_pt <= wr_pt_next ;
		rd_pt <= rd_pt_next ;
		tx_lcmd_empty <= ( wr_pt_next == rd_pt_next ) ;
		if ( push_en && ( wr_pt == rd_pt_next ) ) begin
			tx_lcmd_q <= tx_lcmd ;
		end
		else begin
			tx_lcmd_q <= mem [rd_pt_next[2:0]] ;
		end
	end
end


always @ ( posedge clk  ) begin
	if ( push_en ) begin
		mem [wr_pt[2:0]] <= tx_lcmd ;
	end	
end
















endmodule