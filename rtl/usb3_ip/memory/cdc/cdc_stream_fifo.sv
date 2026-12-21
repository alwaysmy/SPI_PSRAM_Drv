// Stream asynchronous FIFO (valid/ready on both sides), behaviour of
// Migen/LiteX stream.AsyncFIFO: gray counters, 2-FF synchronizers, read port
// addressed by the next consume pointer; BUFFERED adds a registered output
// stage as AsyncFIFOBuffered. DEPTH is a power of two >= 4. Generation and
// vendor independent (used by core/gen2 and phy/gen2 clock crossings).
`timescale 1ns / 1ps
`default_nettype none

module cdc_stream_fifo #(
    parameter int W        = 32,
    parameter int DEPTH    = 16,
    parameter bit BUFFERED = 1
) (
    input  wire          wclk,
    input  wire          wrst,
    input  wire          snk_valid,
    output wire          snk_ready,
    input  wire [W-1:0]  snk_data,
    input  wire          rclk,
    input  wire          rrst,
    output wire          src_valid,
    input  wire          src_ready,
    output wire [W-1:0]  src_data
);
    localparam int AB = $clog2(DEPTH);

    function automatic logic [AB:0] b2g(input logic [AB:0] b);
        return b ^ (b >> 1);
    endfunction

    logic [W-1:0] mem [DEPTH];

    // write side
    // consume_b/consume_g are declared before the write-side sync sampling
    // (`consume_w1 <= consume_g`): with `default_nettype none, strict
    // compilers (ModelSim) reject use-before-declaration of variables.
    logic [AB:0] consume_b, consume_g;
    logic [AB:0] produce_b, produce_g;
    (* ASYNC_REG = "TRUE" *) logic [AB:0] consume_w1, consume_w2;
    wire writable = (AB == 1) ?
        ((produce_g[AB] == consume_w2[AB]) || (produce_g[AB-1] == consume_w2[AB-1])) :
        ((produce_g[AB] == consume_w2[AB]) || (produce_g[AB-1] == consume_w2[AB-1]) ||
         (produce_g[AB-2:0] != consume_w2[AB-2:0]));
    wire we = writable && snk_valid;
    assign snk_ready = writable;
    always_ff @(posedge wclk) begin
        if (wrst) begin
            produce_b <= '0; produce_g <= '0; consume_w1 <= '0; consume_w2 <= '0;
        end else begin
            consume_w1 <= consume_g;
            consume_w2 <= consume_w1;
            if (we) begin
                produce_b <= produce_b + 1'b1;
                produce_g <= b2g(produce_b + 1'b1);
            end
        end
        if (we) mem[produce_b[AB-1:0]] <= snk_data;
    end

    // read side (consume_b/consume_g declared above, shared with write side)
    (* ASYNC_REG = "TRUE" *) logic [AB:0] produce_r1, produce_r2;
    wire         f_readable = (consume_g != produce_r2);
    wire         f_re;
    wire [AB:0]  consume_nb = consume_b + ((f_readable && f_re) ? 1'b1 : 1'b0);
    logic [W-1:0] f_dout;
    always_ff @(posedge rclk) begin
        if (rrst) begin
            consume_b <= '0; consume_g <= '0; produce_r1 <= '0; produce_r2 <= '0;
        end else begin
            produce_r1 <= produce_g;
            produce_r2 <= produce_r1;
            consume_b  <= consume_nb;
            consume_g  <= b2g(consume_nb);
        end
        f_dout <= mem[consume_nb[AB-1:0]];
    end

    generate if (BUFFERED) begin : g_buf
        logic          readable;
        logic [W-1:0]  dout;
        assign f_re = src_ready || !readable;
        always_ff @(posedge rclk) begin
            if (rrst) readable <= 1'b0;
            else if (src_ready || !readable) begin
                dout     <= f_dout;
                readable <= f_readable;
            end
        end
        assign src_valid = readable;
        assign src_data  = dout;
    end else begin : g_nobuf
        assign f_re      = src_ready;
        assign src_valid = f_readable;
        assign src_data  = f_dout;
    end endgenerate
endmodule

`default_nettype wire
