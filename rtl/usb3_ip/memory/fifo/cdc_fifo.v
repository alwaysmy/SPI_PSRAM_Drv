// Small dual-clock FIFO (gray pointers, registered read data).
// Depth 128, used for the 100 MHz phase stream -> 200 MHz HyperRAM pairer.

`timescale 1ns / 1ps

module cdc_fifo #(
    parameter integer WIDTH = 45,
    parameter integer ADDR  = 7
) (
    input  wire             wr_clk,
    input  wire             wr_reset,
    input  wire             wr_push,
    input  wire [WIDTH-1:0] wr_data,
    output wire             wr_full,

    input  wire             rd_clk,
    input  wire             rd_reset,
    input  wire             rd_pop,
    output wire [WIDTH-1:0] rd_data,
    output wire             rd_valid
);

    localparam integer DEPTH = (1 << ADDR);

    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [ADDR:0] wr_bin, wr_gray;
    reg [ADDR:0] rd_bin, rd_gray;

    reg [ADDR:0] rd_gray_sync1, rd_gray_sync2;
    reg [ADDR:0] wr_gray_sync1, wr_gray_sync2;

    reg [WIDTH-1:0] rd_data_reg;
    reg             rd_valid_reg;

    wire [ADDR:0] wr_bin_next = wr_bin + 1'b1;
    wire [ADDR:0] wr_gray_next = (wr_bin_next >> 1) ^ wr_bin_next;
    wire [ADDR:0] rd_bin_next = rd_bin + 1'b1;
    wire [ADDR:0] rd_gray_next = (rd_bin_next >> 1) ^ rd_bin_next;

    wire wr_full_now = (wr_gray_next ==
        {~rd_gray_sync2[ADDR:ADDR-1], rd_gray_sync2[ADDR-2:0]});
    wire rd_empty_now = (rd_gray == wr_gray_sync2);

    assign wr_full = wr_full_now;
    assign rd_data = rd_data_reg;
    assign rd_valid = rd_valid_reg;

    // Write domain.
    always @(posedge wr_clk or posedge wr_reset) begin
        if (wr_reset) begin
            wr_bin <= 0;
            wr_gray <= 0;
            rd_gray_sync1 <= 0;
            rd_gray_sync2 <= 0;
        end else begin
            rd_gray_sync1 <= rd_gray;
            rd_gray_sync2 <= rd_gray_sync1;
            if (wr_push && !wr_full_now) begin
                mem[wr_bin[ADDR-1:0]] <= wr_data;
                wr_bin  <= wr_bin_next;
                wr_gray <= wr_gray_next;
            end
        end
    end

    // Read domain.
    always @(posedge rd_clk or posedge rd_reset) begin
        if (rd_reset) begin
            rd_bin <= 0;
            rd_gray <= 0;
            wr_gray_sync1 <= 0;
            wr_gray_sync2 <= 0;
            rd_data_reg <= 0;
            rd_valid_reg <= 1'b0;
        end else begin
            wr_gray_sync1 <= wr_gray;
            wr_gray_sync2 <= wr_gray_sync1;

            if (rd_valid_reg && rd_pop) begin
                rd_valid_reg <= 1'b0;
            end
            if (!rd_valid_reg && !rd_empty_now) begin
                rd_data_reg  <= mem[rd_bin[ADDR-1:0]];
                rd_valid_reg <= 1'b1;
                rd_bin       <= rd_bin_next;
                rd_gray      <= rd_gray_next;
            end
        end
    end

endmodule
