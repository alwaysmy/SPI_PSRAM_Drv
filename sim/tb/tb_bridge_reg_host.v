`timescale 1ns/1ps
// tb_bridge_reg_host : 寄存器化握手主机模型（模拟 xillyusb 真实行为）
// 关键差异：主机在 posedge N 采样 full，若 full==0 则在 posedge N+1 呈现下一个字
// （1 拍延迟）——真 IP 是寄存器化 full，桥的 w_full=wissue 有 1 拍拒收窗口。
module tb_bridge;
reg clk=0; always #5 clk=~clk;
reg rst_n=0;
reg w_open=0, r_open=0;
wire w_full, r_empty, r_eof, wr_valid, rd_req;
reg  [31:0] w_data=0;
wire [31:0] r_data, wr_data;
reg  wr_ready=1;                 // native 写口恒收（简化，真实 core 有突发等待）
reg  rd_accept=0, rd_valid=0, rd_ready=1;
reg  [31:0] rd_data=0;
wire [22:0] wr_addr, rd_addr;
reg        w_wren=0;
reg        r_rden=0;

psram_usb_bridge dut(.bus_clk(clk),.rst_n(rst_n),
 .w_wren(w_wren),.w_data(w_data),.w_full(w_full),.w_open(w_open),
 .r_rden(r_rden),.r_data(r_data),.r_empty(r_empty),.r_eof(r_eof),.r_open(r_open),
 .wr_addr(wr_addr),.wr_data(wr_data),.wr_valid(wr_valid),.wr_ready(wr_ready),.wr_busy(wr_busy),
 .rd_addr(rd_addr),.rd_req(rd_req),.rd_accept(rd_accept),
 .rd_data(rd_data),.rd_valid(rd_valid),.rd_ready(rd_ready));

// ---- 主机写模型（寄存器化 full）：full 在 posedge 采样，word 在下一 posedge 呈现 ----
reg        host_push_pend=0;
reg        full_q = 1'b0;         // IP 视角的 full（寄存一拍）
always @(posedge clk) full_q <= w_full;
reg [31:0] host_word=0;
integer    sent=0;
// 主机队列：待发 256B = 64 字
reg [31:0] txq [0:63];
integer    txi=0;
always @(posedge clk) begin
    if (host_push_pend) begin
        w_wren   <= 1'b1;
        w_data   <= host_word;
        host_push_pend <= 1'b0;
    end else begin
        w_wren <= 1'b0;
        // 真机 IP 节律：决策基于寄存一拍的 full（滞后），满速率背靠背呈现
        if (w_open && txi < 64 && !full_q) begin
            host_word      <= txq[txi];
            host_push_pend <= 1'b1;
            txi            <= txi + 1;
        end
    end
end

// ---- native 写口记录器：按字节记录落盘内容 ----
reg [7:0] mem [0:8191];
integer   mem_used=0;
integer   beat=0;
always @(posedge clk) begin
    if (wr_valid && wr_ready) begin
        for (beat=0; beat<4; beat=beat+1)
            mem[mem_used*4+beat] <= wr_data[8*beat +: 8];
        mem_used <= mem_used + 1;
    end
end

// ---- 读口简易模型：rd_req -> 延迟 20 拍后回 8 个字（内容=addr 序号）----
reg [1:0] rphase=0;
always @(posedge clk) begin
    rd_accept <= 1'b0;
    rd_valid  <= 1'b0;
    if (rd_req && !rd_accept && rphase==0) begin
        rd_accept <= 1'b1;
        rphase <= 1;
    end else if (rphase!=0 && rphase<3) rphase <= rphase+1;
    else if (rphase==3) begin
        rd_valid <= 1'b1;
        rd_data  <= 32'hAA00_0000;   // 占位内容（本 TB 只查写路径）
        rphase   <= 0;
    end
end
// 读模型要回 8 拍 —— 简化：本 TB 聚焦写路径，读口只回 1 拍会被桥当残块丢弃，无碍

initial begin
    for (integer k=0;k<64;k=k+1) txq[k] = 32'h4000_0000 + k*4;  // 字 k = 字节 4k..4k+3 (LE)
    rst_n=0; repeat(4) @(posedge clk); rst_n=1; repeat(2) @(posedge clk);
    @(negedge clk); w_open=1;
    // 等发送完（txi 到 64 且桥发完）
    wait(txi==64); repeat(200) @(posedge clk);
    // 校验：mem 应为 字节流 0x00..0xFF（txq 字 k 的 LE 字节 = 4k,4k+1,4k+2,4k+3 的低位...）
    //  txq[k]=0x40000000+4k -> 字节 LE: [8k+0..8k+3]=0x40+... 实际: word=32'h40000000+(4k) 只在低 8 位有 4k
    //  为字节级精确，改用下面的直接比对：打印 mem 前 40 字节人工核对
    $display("MEM_DUMP_BEGIN");
    for (integer j=0;j<64;j=j+1) $display("MEM[%0d]=%02x", j*4+0, mem[j*4+0]);
    $display("MEM_DUMP_END");
    $display("words_captured_mem=%0d (期望 64)", mem_used);
    $finish;
end
initial begin #200000; $display("TIMEOUT"); $finish; end
endmodule
