`timescale 1ns / 1ps

// ---------------------------------------------------------------------------
// EP IN adapter: endpoint memory <- user FIFO (standard, 1-cycle read latency)
// ---------------------------------------------------------------------------
module usb3_app_ep_in #(
    parameter BYTE_MODE  = 0,
    parameter MAX_BYTES  = 1024,
    parameter IDLE_LIMIT = 16
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        enable,
    output wire        rd_en,
    input  wire [31:0] rd_data,
    input  wire        rd_empty,
    output reg         wr,
    output reg  [3:0]  wr_mask,
    output reg  [13:0] wr_addr,
    output reg  [31:0] wr_data,
    output reg         commit,
    output reg  [15:0] commit_len,
    input  wire        mem_ready,
    input  wire        mem_done,
    input  wire        mem_empty,
    output reg         idle_flush
);

    localparam [2:0] ST_IDLE = 3'd0;
    localparam [2:0] ST_FILL = 3'd1;
    localparam [2:0] ST_FLSH = 3'd2;
    localparam [2:0] ST_CMT  = 3'd3;
    localparam [2:0] ST_WAIT = 3'd4;
    localparam [2:0] ST_CWAIT= 3'd5;   // commit consumed: wait for owner ready

    localparam integer CNT_W = $clog2(MAX_BYTES + 1);
    localparam integer IDLE_W = (IDLE_LIMIT > 31) ? $clog2(IDLE_LIMIT + 1) : 5;
    localparam [CNT_W-1:0] UNIT_BYTES = (BYTE_MODE == 0) ? 4 : 1;

    reg [2:0]  state;
    reg        rd_cap;        // delayed rd_en: rd_data is valid in this cycle
    reg        drain;         // no more issue, wait for the pipeline to empty
    reg [CNT_W-1:0] byte_cnt;
    reg [1:0]  pack_n;
    reg [31:0] pack_word;
    reg [IDLE_W-1:0] idle_cnt;
    reg [13:0] wr_idx;        // next address to allocate (NOT the presented addr)

    // Pipelined read: rd_en is asserted in the same cycle the FIFO samples it, and
    // rd_data is valid one cycle later. The capture flag is exactly the delayed
    // rd_en, so one asserted read maps to exactly one captured unit of data.
    // rd_cap is also the in-flight indicator: an issued but not yet captured read
    // must reserve its bytes, otherwise the final capture lands past MAX_BYTES
    // (observed 1028 for a 1024-byte packet).
    wire       space_ok   = (byte_cnt + (rd_cap ? UNIT_BYTES : {CNT_W{1'b0}}) + UNIT_BYTES) <= MAX_BYTES;
    wire       issue      = (state == ST_FILL) && !drain && enable && !rd_empty && space_ok;

    assign rd_en = issue;

    always @ (posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= ST_IDLE;
            rd_cap    <= 1'b0;
            drain     <= 1'b0;
            byte_cnt  <= {CNT_W{1'b0}};
            pack_n    <= 2'd0;
            pack_word <= 32'd0;
            idle_cnt  <= {IDLE_W{1'b0}};
            wr        <= 1'b0;
            wr_mask   <= 4'b0000;
            wr_addr   <= 14'd0;
            wr_idx    <= 14'd0;
            wr_data   <= 32'd0;
            commit    <= 1'b0;
            commit_len<= 16'd0;
            idle_flush<= 1'b0;
        end
        else begin
            wr         <= 1'b0;
            commit     <= 1'b0;
            idle_flush <= 1'b0;
            rd_cap     <= rd_en;

            case (state)
            ST_IDLE: begin
                byte_cnt <= {CNT_W{1'b0}};
                pack_n   <= 2'd0;
                pack_word<= 32'd0;
                wr_addr  <= 14'd0;
                wr_idx   <= 14'd0;
                idle_cnt <= {IDLE_W{1'b0}};
                drain    <= 1'b0;
                if (enable && mem_ready)
                    state <= ST_FILL;
            end

            ST_FILL: begin
                // Commit when the source stops, the buffer is full, or the source
                // stays idle long enough to deliver the staged bytes as a short packet.
                if (!enable || !space_ok || (byte_cnt != {CNT_W{1'b0}} && rd_empty && idle_cnt >= IDLE_LIMIT))
                    drain <= 1'b1;

                if (rd_cap) begin
                    idle_cnt <= {IDLE_W{1'b0}};
                    if (BYTE_MODE == 0) begin
                        wr       <= 1'b1;
                        wr_data  <= rd_data;
                        wr_mask  <= 4'b0000;
                        wr_addr  <= wr_idx;
                        wr_idx   <= wr_idx + 14'd1;
                        byte_cnt <= byte_cnt + 4;
                    end
                    else begin
                        case (pack_n)
                        2'd0: pack_word[7:0]   <= rd_data[7:0];
                        2'd1: pack_word[15:8]  <= rd_data[7:0];
                        2'd2: pack_word[23:16] <= rd_data[7:0];
                        2'd3: pack_word[31:24] <= rd_data[7:0];
                        endcase
                        byte_cnt <= byte_cnt + 1;
                        if (pack_n == 2'd3) begin
                            wr        <= 1'b1;
                            wr_data   <= {rd_data[7:0], pack_word[23:0]};
                            wr_mask   <= 4'b0000;
                            wr_addr   <= wr_idx;
                            wr_idx    <= wr_idx + 14'd1;
                            pack_n    <= 2'd0;
                            pack_word <= 32'd0;
                        end
                        else
                            pack_n <= pack_n + 2'd1;
                    end
                end
                else if (!drain && !rd_empty)
                    idle_cnt <= {IDLE_W{1'b0}};
                else if (!drain && idle_cnt != IDLE_LIMIT)
                    idle_cnt <= idle_cnt + {{(IDLE_W-1){1'b0}}, 1'b1};

                if (drain && !rd_cap)
                    state <= ST_CMT;
            end

            ST_FLSH: begin
                wr        <= 1'b1;
                wr_data   <= pack_word;
                wr_mask   <= 4'b0000;
                wr_addr   <= wr_idx;
                wr_idx    <= wr_idx + 14'd1;
                pack_word <= 32'd0;
                pack_n    <= 2'd0;
                state     <= ST_CMT;
            end

            ST_CMT: begin
                if (BYTE_MODE == 1 && pack_n != 2'd0)
                    state <= ST_FLSH;
                else if (byte_cnt == {CNT_W{1'b0}}) begin
                    // Nothing staged: a stream stop must not emit a phantom ZLP.
                    // The vendor buffer treats commit_len==0 as a real zero-length
                    // packet, so a disable with no data goes straight to ST_WAIT.
                    state <= ST_WAIT;
                end
                else begin
                    commit     <= 1'b1;
                    commit_len <= byte_cnt;
                    if (byte_cnt != {CNT_W{1'b0}} && byte_cnt < MAX_BYTES && idle_cnt >= IDLE_LIMIT)
                        idle_flush <= 1'b1;
                    state      <= ST_CWAIT;
                end
            end

            // commit is presented during ST_CWAIT and sampled at the end of that
            // cycle; the memory's write pointer and the new slot's ready update
            // then. Start the next fill from the memory's own ownership signal
            // (mem_ready for the new write slot), never from a delay guess.
            ST_CWAIT: begin
                state <= ST_WAIT;
            end

            ST_WAIT: begin
                drain <= 1'b0;
                if (mem_ready) begin
                    byte_cnt <= {CNT_W{1'b0}};
                    pack_n   <= 2'd0;
                    // ST_WAIT re-enters ST_FILL directly (no ST_IDLE pass), so the
                    // per-packet write allocation must be restarted here. Leaving
                    // wr_idx at the previous packet's end wrote the second packet
                    // into the next ping-pong bank at the wrong addresses, leaving
                    // address 0 unwritten and the first payload word X (observed on
                    // the second EP2 IN packet).
                    wr_addr  <= 14'd0;
                    wr_idx   <= 14'd0;
                    state    <= enable ? ST_FILL : ST_IDLE;
                end
            end
            default: state <= ST_IDLE;
            endcase
        end
    end

    wire unused_ok = &{1'b0, mem_done, mem_empty};

endmodule
