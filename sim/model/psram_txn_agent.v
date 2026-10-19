`timescale 1ns / 1ps
//=============================================================================================
// psram_txn_agent : L1 验证用事务执行器（行为级，不可综合）
//
// 直接挂在 psram_ctrl_core 的 PHY 事务接口上，用内部数组代替 PSRAM：
//   · 校验并记录命令序列（dbg_cmd/dbg_cmd_valid，TB 用来核对 init 流程）
//   · 写事务：把字节流写入数组；读事务：从数组（或 ID 表）产出字节流
//   · 可注入随机 gnt 延迟 / 流 ready 随机反压，用于shake出core的握手死角
//   · +BAD_ID 让 Read ID 返回 KGD=0x55，测 init 失败路径
//=============================================================================================

module psram_txn_agent #(
    parameter integer MEM_BYTES   = 1 << 20,  // 仿真数组大小（1MB）
    parameter integer RANDOM_STALL= 1,        // 1: gnt/ready 注入随机延迟
    parameter integer VERBOSE     = 0
)(
    input  wire               clk,
    input  wire               rst_n,

    // 与 psram_ctrl_core 的 PHY 事务接口对接
    input  wire               txn_req,
    output reg                txn_gnt,
    input  wire               txn_wr,
    input  wire [7:0]         txn_cmd,
    input  wire [23:0]        txn_addr,
    input  wire [15:0]        txn_len,
    output reg                txn_done,
    output wire               txn_err,

    input  wire [7:0]         wbyte,
    input  wire               wbyte_valid,
    output reg                wbyte_ready,

    output reg  [7:0]         rbyte,
    output reg                rbyte_valid,
    input  wire               rbyte_ready,

    // 调试：向 TB 报告每笔事务的命令
    output reg  [7:0]         dbg_cmd,
    output reg                dbg_cmd_valid
);

    reg [7:0] mem [0:MEM_BYTES-1];

    // Read ID 返回值：MFID + KGD + EID[47:0]
    reg [7:0] idtab [0:7];
    integer   bad_id;

    assign txn_err = 1'b0;

    reg         busy;
    reg         cur_wr;
    reg         txn_cmd_was_rdid;    // 9F 判定（声明须在使用前，xsim 严格）
    reg [23:0]  cur_addr;
    reg [15:0]  cur_len, dcnt;
    reg [31:0]  stall;

    initial begin
        bad_id = 0;
`ifdef BAD_ID
        bad_id = 1;      // xsim 走编译宏（与 TB 的 -d BAD_ID 配套）
`else
        if ($value$plusargs("BAD_ID=%d", bad_id) == 0) bad_id = 0;
`endif
        idtab[0] = 8'h0D;                          // MFID (Lyontek)
        idtab[1] = (bad_id != 0) ? 8'h55 : 8'h5D;  // KGD
        idtab[2] = 8'h11; idtab[3] = 8'h22; idtab[4] = 8'h33;
        idtab[5] = 8'h44; idtab[6] = 8'h55; idtab[7] = 8'h4A; // EID[7:5]=010 -> 64Mb
    end

    // 事务接收
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            txn_gnt      <= 1'b0;
            txn_done     <= 1'b0;
            busy         <= 1'b0;
            cur_wr       <= 1'b0;
            cur_addr     <= 24'd0;
            cur_len      <= 16'd0;
            dcnt         <= 16'd0;
            stall        <= 32'd0;
            dbg_cmd      <= 8'd0;
            dbg_cmd_valid<= 1'b0;
            wbyte_ready  <= 1'b0;
            rbyte        <= 8'd0;
            rbyte_valid  <= 1'b0;
        end else begin
            txn_gnt       <= 1'b0;
            txn_done      <= 1'b0;
            dbg_cmd_valid <= 1'b0;

            if (!busy) begin
                if (txn_req) begin
                    txn_gnt <= 1'b1;
                    busy    <= 1'b1;
                    cur_wr  <= txn_wr;
                    cur_addr<= txn_addr;
                    cur_len <= txn_len;
                    dcnt    <= 16'd0;
                    dbg_cmd <= txn_cmd;
                    dbg_cmd_valid <= 1'b1;
                    if (VERBOSE)
                        $display("[%0t] AGENT txn cmd=%02h addr=%06h len=%0d wr=%b",
                                 $time, txn_cmd, txn_addr, txn_len, txn_wr);
                    stall = (RANDOM_STALL != 0) ? ({$random} % 4) : 32'd0;
                end
                wbyte_ready <= 1'b0;
                rbyte_valid <= 1'b0;
            end else begin
                // 随机 gnt 后延迟若干拍再开始数据阶段
                if (stall != 0) begin
                    stall = stall - 1;
                end else if (cur_len == 0) begin
                    // 纯命令：立即完成
                    txn_done <= 1'b1;
                    busy     <= 1'b0;
                end else if (cur_wr) begin
                    // 写：消费 len 字节
                    wbyte_ready <= 1'b1;
                    if (wbyte_valid && wbyte_ready) begin
                        mem[cur_addr + dcnt] <= wbyte;
                        dcnt        <= dcnt + 1'b1;
                        wbyte_ready <= 1'b0;
                        if (RANDOM_STALL != 0 && ({$random} % 8) == 0)
                            stall = ({$random} % 5);   // 消费后随机停顿
                        if (dcnt == cur_len - 1) begin
                            wbyte_ready <= 1'b0;
                            stall       = 32'd1;       // 下一拍走 done 分支
                            dcnt        <= cur_len;    // 标记数据收完
                        end
                    end
                    // dcnt==cur_len: 等 stall 到 0 后 done
                    if (dcnt == cur_len && stall == 0) begin
                        txn_done <= 1'b1;
                        busy     <= 1'b0;
                        wbyte_ready <= 1'b0;
                    end
                end else begin
                    // 读：产出 len 字节（9F 用 idtab）
                    if (!rbyte_valid) begin
                        if (dcnt < cur_len) begin
                            rbyte       <= (txn_cmd_was_rdid) ? idtab[dcnt[2:0]] : mem[cur_addr + dcnt];
                            rbyte_valid <= 1'b1;
                        end else if (stall == 0) begin
                            txn_done <= 1'b1;
                            busy     <= 1'b0;
                        end else begin
                            stall = stall - 1;
                        end
                    end else if (rbyte_ready) begin
                        rbyte_valid <= 1'b0;
                        dcnt        <= dcnt + 1'b1;
                        if (RANDOM_STALL != 0 && ({$random} % 8) == 0)
                            stall = ({$random} % 5);
                    end
                end
            end
        end
    end

    // 9F 判定：gnt 时刻锁存
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) txn_cmd_was_rdid <= 1'b0;
        else if (txn_req && !busy) txn_cmd_was_rdid <= (txn_cmd == 8'h9F);
    end

endmodule
