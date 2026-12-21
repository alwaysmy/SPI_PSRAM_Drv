module usb3_link_hp_queue(
	input wire clk 
	,input wire rst_n

	,input wire    		hp_wr
	,input wire [31:0]  hp_word_0
	,input wire [31:0]  hp_word_1
	,input wire [31:0]  hp_word_2
	
	,output wire		hp_full
	,output reg			hp_empty 
	,input wire			hp_rd 
	,output reg	[31:0]	hp_word_0_q
	,output reg	[31:0]	hp_word_1_q
	,output reg	[31:0]	hp_word_2_q
	

);


reg [3:0] rd_pt ;
reg [3:0] wr_pt ;
reg [95:0] mem [0:7]  ;

wire queue_empty = (wr_pt == rd_pt) ;
wire queue_full  = (wr_pt[3] != rd_pt[3]) && (wr_pt[2:0] == rd_pt[2:0]) ;
wire pop_en      = hp_rd && !queue_empty ;
wire push_en     = hp_wr && (!queue_full || pop_en) ;
wire [3:0] rd_pt_next = pop_en  ? (rd_pt + 4'd1) : rd_pt ;
wire [3:0] wr_pt_next = push_en ? (wr_pt + 4'd1) : wr_pt ;

assign hp_full = queue_full ;

always @ ( posedge clk or negedge rst_n ) begin
	if ( !rst_n ) begin
		rd_pt <= 4'd0 ;
		wr_pt <= 4'd0 ;
		hp_empty <= 1'b1 ; 
	end
	else begin
		wr_pt    <= wr_pt_next ;
		rd_pt    <= rd_pt_next ;
		hp_empty <= (wr_pt_next == rd_pt_next) ;
	end
end

always @ ( posedge clk  ) begin	
	if ( pop_en ) begin 
		{ hp_word_2_q , hp_word_1_q , hp_word_0_q } <= mem [rd_pt[2:0]] ; 
	end
end


always @ ( posedge clk  ) begin
	if ( push_en ) begin
		mem [wr_pt[2:0]] <= { hp_word_2 ,hp_word_1,hp_word_0 }  ;
	end	
end




endmodule