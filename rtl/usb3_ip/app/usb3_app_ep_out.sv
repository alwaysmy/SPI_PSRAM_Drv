`timescale 1ns / 1ps

// ---------------------------------------------------------------------------
// EP OUT adapter: endpoint memory -> user FIFO, one memory word per cycle.
// The endpoint memory read is synchronous: the word at the address presented
// in cycle t is on rd_data in cycle t+1. The address is combinational: it
// advances only in the cycle the current word is taken, so a stall (FIFO full)
// re-reads the same word and nothing is lost. 32-bit mode sustains one word per
// cycle, 8-bit mode one byte per cycle. The previous ST_RD/ST_CAP/ST_PUSH loop
// needed 3 (32-bit) or 7 (8-bit) cycles per word and capped the OUT stream at
// 167 / 71 MB/s (board 2026-10-29: 132.8 / 70.4 MB/s).
// ---------------------------------------------------------------------------
module usb3_app_ep_out #(
    parameter BYTE_MODE = 0,     // 0: 32-bit sink with byte assembly, 1: 8-bit sink
    parameter MAX_BYTES = 2048   // endpoint buffer limit; len above this is clipped
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        enable,
    input  wire        has_data,
    input  wire [15:0] len,
    output wire [13:0] rd_addr,
    input  wire [31:0] rd_data,
    output reg         clr,
    output wire        wr_en,
    output wire [31:0] wr_data,
    input  wire        full,
    output reg         residual
);

    localparam [2:0] ST_IDLE = 3'd0;
    localparam [2:0] ST_PRE  = 3'd1;   // word 0 address presented, data registers
    localparam [2:0] ST_STRM = 3'd2;   // rd_data holds word idx of the packet
    localparam [2:0] ST_DONE = 3'd3;
    localparam [2:0] ST_RLS  = 3'd4;   // one release cycle after clr

    localparam integer CNT_W = $clog2(MAX_BYTES + 1);
    localparam [CNT_W-1:0] MAX_LEN = MAX_BYTES;

    reg [2:0]  state;
    reg [CNT_W-1:0] bytes_left;   // bytes of the packet not yet taken
    reg [13:0] idx;               // word index on rd_data while streaming
    reg [55:0] acc;               // 32-bit assembly: pending bytes, LSB first
    reg [2:0]  acc_n;
    reg [31:0] buf_word;          // 8-bit mode byte buffer
    reg [2:0]  buf_n;

    wire [2:0]  cap_valid = (bytes_left >= 4) ? 3'd4 : bytes_left[2:0];
    wire [31:0] cap_word  = (bytes_left >= 4) ? rd_data :
                            (bytes_left == 1) ? {24'd0, rd_data[7:0]} :
                            (bytes_left == 2) ? {16'd0, rd_data[15:0]} :
                                                {8'd0,  rd_data[23:0]};

    // Push handshake: valid and data are combinational, acceptance is decided by
    // full in the same cycle as the write.
    wire push_valid = (state == ST_STRM) &&
                      ((BYTE_MODE == 1) ? (buf_n != 3'd0) : (acc_n >= 3'd4));
    wire push       = rst_n && enable && push_valid && !full;
    assign wr_en   = push;
    assign wr_data = (BYTE_MODE == 1) ? {24'd0, buf_word[7:0]} : acc[31:0];

    // Bytes left in the assembly register after this cycle's push; a new word
    // is taken only if it fits (32-bit: at most 7 bytes held, 8-bit: empty).
    wire [2:0] n_after = (BYTE_MODE == 1) ? (buf_n - {2'd0, push})
                                          : (acc_n - (push ? 3'd4 : 3'd0));
    wire take = (state == ST_STRM) && enable && (bytes_left != {CNT_W{1'b0}}) &&
                ((BYTE_MODE == 1) ? (n_after == 3'd0) : (n_after <= 3'd3));

    assign rd_addr = take ? (idx + 14'd1) : idx;

    always @ (posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= ST_IDLE;
            bytes_left <= {CNT_W{1'b0}};
            idx        <= 14'd0;
            acc        <= 56'd0;
            acc_n      <= 3'd0;
            buf_word   <= 32'd0;
            buf_n      <= 3'd0;
            clr        <= 1'b0;
            residual   <= 1'b0;
        end
        else begin
            clr <= 1'b0;

            if (BYTE_MODE == 0) begin
                if (take) begin
                    acc   <= (push ? (acc >> 32) : acc) | ({24'd0, cap_word} << {n_after, 3'b000});
                    acc_n <= n_after + cap_valid;
                end
                else if (push) begin
                    acc   <= acc >> 32;
                    acc_n <= n_after;
                end
            end
            else begin
                if (take) begin
                    buf_word <= cap_word;
                    buf_n    <= cap_valid;
                end
                else if (push) begin
                    buf_word <= {8'd0, buf_word[31:8]};
                    buf_n    <= n_after;
                end
            end
            if (take) begin
                idx        <= idx + 14'd1;
                bytes_left <= (bytes_left >= 4) ? (bytes_left - 4) : {CNT_W{1'b0}};
            end

            case (state)
            ST_IDLE: begin
                residual <= 1'b0;
                // idx is 0 here; ST_PRE presents word 0 for one more cycle so the
                // packet is read from the address set after has_data, with the same
                // margin as the previous adapter.
                if (!clr && enable && has_data) begin
                    // Full-width load: a 1024-byte packet must not truncate to 0.
                    bytes_left <= (len[CNT_W-1:0] > MAX_LEN) ? MAX_LEN : len[CNT_W-1:0];
                    state      <= ST_PRE;
                end
                else if (!enable && (acc_n != 3'd0 || buf_n != 3'd0)) begin
                    // Stream stopped with a partial word: those bytes are dropped.
                    residual <= 1'b1;
                    acc      <= 56'd0;
                    acc_n    <= 3'd0;
                    buf_n    <= 3'd0;
                end
            end

            ST_PRE: state <= ST_STRM;

            ST_STRM: begin
                // Every byte taken and every full word pushed; a 32-bit partial
                // word (< 4 bytes) is carried into the next packet.
                if (bytes_left == {CNT_W{1'b0}} &&
                    ((BYTE_MODE == 1) ? (buf_n == 3'd0) : (acc_n < 3'd4)))
                    state <= ST_DONE;
            end

            ST_DONE: begin
                // clr is asserted in the release cycle, not in ST_IDLE: the
                // buffer's has_data is still visible in the cycle clr is
                // registered, and re-arming there reads the same packet a second
                // time (observed twice on EP1 OUT).
                clr   <= 1'b1;
                idx   <= 14'd0;
                state <= ST_RLS;
            end
            ST_RLS: begin
                clr   <= 1'b0;
                state <= ST_IDLE;
            end
            default: state <= ST_IDLE;
            endcase

            // Stream stop mid-packet: release the buffer, keep residual visible.
            if (state != ST_IDLE && !enable) begin
                if (acc_n != 3'd0 || buf_n != 3'd0)
                    residual <= 1'b1;
                acc   <= 56'd0;
                acc_n <= 3'd0;
                buf_n <= 3'd0;
                idx   <= 14'd0;
                clr   <= 1'b1;
                state <= ST_IDLE;
            end
        end
    end

    wire unused_ok = &{1'b0, acc[55:32]};

endmodule
