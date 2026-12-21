`timescale 1ns / 1ps
//=============================================================================================
// psram_phy_ef : PSRAM 事务契约 <-> qspi_engine_ef 适配器（doc/03 §1.1 接口实现）
//
// 职责：
//  · core 事务（cmd/addr/len + 字节流）-> 引擎分块事务（[P6] 后单块可达 32 字节）：
//      66/99/35 -> short_cmd 纯命令（SPI 模式）
//      9F       -> SPI 读 ID：CMD(8) + 24bit Address + MFID/KGD 2 字节（datasheet Fig.12；
//                  core 只需 KGD=byte1，EID 不读；读由 CE# 拉高正常终止）
//      EB 读    -> qpi=1, wait_states=6, 分块读
//      38 写    -> qpi=1, 先收齐块字节再 start（data_i 稳定后发）
//  · 写装配：字节按 lane 累积 wacc | (wbyte << 8*wcnt)，data_i[7:0]=线上首字节(小地址)
//  · 读拆包：e_data_o[8*i +: 8] 按序推给 core
//  · tCPH 守卫：CE# 实际拉高后保持至少 50ns 才报 txn_done
//  · len 非 32 倍数由尾块（1..31B）覆盖；32B/CS# 下 QPI 效率 89%
//=============================================================================================

module psram_phy_ef #(
    parameter integer DATA_BYTES  = 32,         // 与引擎一致
    parameter integer CLK_FREQ_MHZ = 100,       // 引擎时钟（tCEM 换算）
    parameter integer TCEM_US      = 8,         // datasheet 标准档 8us
    parameter integer FORCE_SLOW  = 0           // [调试] QPI 数据段也用 clk/4：板上 62.5MHz
                                                // QPI 采样失败时降速闭环（31.25MHz@125M 引擎）
)(
    input  wire               clk,
    input  wire               rst_n,

    input  wire               txn_req,
    output reg                txn_gnt,
    input  wire               txn_wr,
    input  wire [7:0]         txn_cmd,
    input  wire [23:0]        txn_addr,
    input  wire [15:0]        txn_len,
    input  wire               txn_qcmd,     // 纯命令按 QPI 格式执行（init 双格式前导）
    output reg                txn_done,
    output reg                txn_err,
    input  wire               qpi_mode,

    input  wire [7:0]         wbyte,
    input  wire               wbyte_valid,
    output wire               wbyte_ready,

    output reg  [7:0]         rbyte,
    output reg                rbyte_valid,
    input  wire               rbyte_ready,

    output wire               csn,
    output wire               sclk,
    inout  wire [3:0]         io
);

    localparam [7:0] CMD_RDID = 8'h9F;
    localparam integer SZW = $clog2(DATA_BYTES+1);

    //------------------------------------------------------------------ init 慢速时钟选择（[P9]）
    // init 阶段（复位后到 35 进 QPI 完成）sclk=clk/4，完成后退回 clk/2：
    //   · APS1604M 的 9F 上限 33MHz（LY68/ESP 为 133MHz），clk/4 在 100MHz 引擎=25MHz、
    //     125MHz 引擎=31.25MHz，均 <=33MHz；
    //   · 9F 只读 MFID+KGD 2 字节 = 8+24+16 = 48 sclk，@31.25MHz 1.54us < APS tCEM 3us 扩展档。
    reg  init_phase;
    always @(posedge clk or negedge rst_n)
        if (!rst_n)     init_phase <= 1'b1;
        else if (qpi_mode) init_phase <= 1'b0;   // 35 完成后 core 置 qpi_mode=1
    wire [1:0] eng_sck_div = (init_phase || FORCE_SLOW != 0) ? 2'd1 : 2'd0;

    //------------------------------------------------------------------ 引擎例化 + IO 层
    wire               e_done, e_sck, e_ce_n;
    wire [3:0]         e_dout, e_douten, e_din;
    wire [8*DATA_BYTES-1:0] e_data_o;
    reg  [23:0]        e_addr;
    reg  [8*DATA_BYTES-1:0] e_data_i;
    reg  [SZW-1:0]     e_size;
    reg                e_start, e_rdwr, e_qpi, e_short, e_noaddr, e_all4;
    reg  [3:0]         e_wait;
    reg  [7:0]         e_cmd;

    qspi_engine_ef #(.DATA_BYTES(DATA_BYTES), .CLK_FREQ_MHZ(CLK_FREQ_MHZ)) u_eng (
        .clk(clk), .rst_n(rst_n),
        .addr(e_addr), .data_i(e_data_i), .data_o(e_data_o),
        .size(e_size), .start(e_start), .done(e_done),
        .wait_states(e_wait), .cmd(e_cmd),
        .rd_wr(e_rdwr), .qspi(1'b0), .qpi(e_qpi),
        .short_cmd(e_short), .no_addr(e_noaddr), .cmd_all4(e_all4),
        .sck_div(eng_sck_div),
        .sck(e_sck), .ce_n(e_ce_n),
        .din(e_din), .dout(e_dout), .douten(e_douten)
    );

    qspi_io u_io (
        .clk(clk), .rst_n(rst_n),
        .sck_i(e_sck), .csn_i(e_ce_n),
        .dout_i(e_dout), .douten_i(e_douten), .din_o(e_din),
        .sclk_o(sclk), .csn_o(csn),
        .io(io)
    );

    //------------------------------------------------------------------ 辅助（先声明后使用）
    reg  [8*DATA_BYTES-1:0] wacc;       // 写块字节累积（lane = 字节序）
    reg  [8*DATA_BYTES-1:0] wb_ext;     // wbyte 零扩展（iverilog 不接受非常量 repeat 拼接）
    reg  [15:0] t_rem;                  // 剩余字节临时量

    always @* wb_ext = wbyte;

    function [15:0] chunk_bytes(input [SZW-1:0] sz);
        begin
            chunk_bytes = sz;   // 零扩展到 16 位
        end
    endfunction

    //------------------------------------------------------------------ 主 FSM
    localparam [2:0] S_IDLE     = 3'd0,
                     S_WCOLLECT = 3'd1,   // 收集写块字节（<=DATA_BYTES）
                     S_EWAIT    = 3'd2,   // 等引擎 done
                     S_RPUSH    = 3'd3,   // 推读字节（9F 推 2 字节 MFID/KGD）
                     S_GUARD    = 3'd4,   // tCPH 守卫后报 done
                     S_CGUARD   = 3'd5;   // 分块间 tCPH 守卫（续块不报 done）
    reg [2:0] st;

    reg               l_wr, l_rdid;
    reg [7:0]         l_cmd;
    reg [23:0]        cur_addr;
    reg [15:0]        remaining;
    reg [5:0]         wcnt;             // 块内字节计数（0..31）
    reg [SZW-1:0]     cur_sz;           // 当前块字节数
    reg [5:0]         ridx, npush;      // 读推字节游标/终点
    localparam integer GUARD_CYCLES = (50 * CLK_FREQ_MHZ + 999) / 1000;
    reg [$clog2(GUARD_CYCLES+1)-1:0] gcnt;
    reg               done_d;
    reg               g_start;              // S_CGUARD 结束去向：0=收写块 1=启动续读块

    wire       done_p = e_done & ~done_d;
    assign     wbyte_ready = (st == S_WCOLLECT);

    //------------------------------------------------------------------ tCEM 看门狗（doc/03 §1.4/§7：CS# 低超限 -> txn_err 电平，core 锁存 dbg_info[1]）
    // 正常事务最长 32B 读 = 78 sclk ≪ 限值；触发即说明软件/逻辑异常，仅报告不中断（保数据完整性优先）
    localparam integer TCEM_CYCLES = TCEM_US * CLK_FREQ_MHZ;
    reg  [15:0] tcem_cnt;
    reg        cs_low_d;
    wire       cs_low = ~csn;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tcem_cnt <= 16'd0;
            cs_low_d <= 1'b1;                // 复位期视为 CS# 高（清计数）
            txn_err  <= 1'b0;
        end else begin
            cs_low_d <= cs_low;
            if (cs_low) begin
                if (tcem_cnt < TCEM_CYCLES[15:0])
                    tcem_cnt <= tcem_cnt + 1'b1;
                txn_err <= (tcem_cnt >= TCEM_CYCLES[15:0] - 1'b1);   // 超限后保持电平
            end else begin
                tcem_cnt <= 16'd0;
                txn_err  <= 1'b0;
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= S_IDLE; txn_gnt <= 1'b0; txn_done <= 1'b0;
            l_wr <= 1'b0; l_rdid <= 1'b0; l_cmd <= 8'd0;
            cur_addr <= 24'd0; remaining <= 16'd0;
            wcnt <= 6'd0; cur_sz <= {SZW{1'b0}};
            ridx <= 6'd0; npush <= 6'd0;
            gcnt <= 2'd0; done_d <= 1'b0; g_start <= 1'b0;
            rbyte <= 8'd0; rbyte_valid <= 1'b0;
            wacc <= {(8*DATA_BYTES){1'b0}}; t_rem <= 16'd0;
            e_start <= 1'b0; e_addr <= 24'd0; e_data_i <= {(8*DATA_BYTES){1'b0}};
            e_size <= {SZW{1'b0}}; e_wait <= 4'd0; e_cmd <= 8'd0;
            e_rdwr <= 1'b0; e_qpi <= 1'b0; e_short <= 1'b0; e_noaddr <= 1'b0; e_all4 <= 1'b0;
        end else begin
            done_d  <= e_done;
            txn_gnt <= 1'b0;

            case (st)
                //------------------------------------------------ 等 core 事务
                S_IDLE: begin
                    rbyte_valid <= 1'b0;
                    if (txn_req) begin
                        txn_gnt   <= 1'b1;
                        l_wr      <= txn_wr;
                        l_cmd     <= txn_cmd;
                        l_rdid    <= (txn_cmd == CMD_RDID);
                        remaining <= txn_len;
                        if (txn_len == 16'd0) begin
                            // 纯命令 66/99/35；qcmd=1 时按 QPI 格式（init 双格式前导）
                            e_cmd <= txn_cmd; e_short <= 1'b1; e_noaddr <= 1'b0;
                            e_rdwr <= 1'b0; e_qpi <= txn_qcmd; e_wait <= 4'd0;
                            e_all4 <= txn_qcmd;
                            e_size <= {{(SZW-1){1'b0}},1'b1}; e_addr <= 24'd0; e_start <= 1'b1;
                            st <= S_EWAIT;
                        end else if (txn_cmd == CMD_RDID) begin
                            // 9F 读 ID：datasheet Fig.12 -> CMD(8) + 24bit Address + ID 字节流
                            // （MFID / KGD / EID[47:0]）。必须走地址阶段：跳过地址会让采样窗
                            // 整体前移 24bit，KGD 落不进采样窗，正常芯片也只会读到浮空值。
                            // 只读前 2 字节（MFID+KGD，core 只校验 KGD）：48 sclk，
                            // APS tCEM 3us 扩展档下 31.25MHz 仅 1.54us；读由 CE# 拉高终止是
                            // datasheet 允许的正常读终止，不必读满 8 字节 EID。
                            e_cmd <= txn_cmd; e_short <= 1'b0; e_noaddr <= 1'b0;
                            e_rdwr <= 1'b1; e_qpi <= 1'b0; e_wait <= 4'd0; e_all4 <= 1'b0;
                            e_size <= 2; e_addr <= 24'd0; e_start <= 1'b1;
                            st <= S_EWAIT;
                        end else if (txn_wr) begin
                            // 写：先收第一块
                            cur_addr <= txn_addr;
                            wcnt <= 6'd0;
                            wacc <= {(8*DATA_BYTES){1'b0}};
                            cur_sz <= (txn_len >= DATA_BYTES) ? DATA_BYTES[SZW-1:0]
                                                              : txn_len[SZW-1:0];
                            st <= S_WCOLLECT;
                        end else begin
                            // 读：直接发第一块
                            cur_addr <= txn_addr;
                            e_cmd <= txn_cmd; e_short <= 1'b0; e_noaddr <= 1'b0;
                            e_rdwr <= 1'b1; e_qpi <= qpi_mode; e_wait <= 4'd6; e_all4 <= 1'b0;
                            e_size <= (txn_len >= DATA_BYTES) ? DATA_BYTES[SZW-1:0]
                                                              : txn_len[SZW-1:0];
                            e_addr <= txn_addr; e_start <= 1'b1;
                            st <= S_EWAIT;
                        end
                    end
                end

                //------------------------------------------------ 写块收集
                S_WCOLLECT: begin
                    e_start <= 1'b0;
                    if (wbyte_valid) begin
                        wacc <= wacc | (wb_ext << (8*wcnt));
                        if (wcnt == {2'd0, cur_sz} - 6'd1) begin
                            // 块收齐（含本拍字节）
                            e_data_i <= wacc | (wb_ext << (8*wcnt));
                            e_cmd <= l_cmd; e_short <= 1'b0; e_noaddr <= 1'b0;
                            e_rdwr <= 1'b0; e_qpi <= qpi_mode; e_wait <= 4'd0; e_all4 <= 1'b0;
                            e_size <= cur_sz; e_addr <= cur_addr; e_start <= 1'b1;
                            st <= S_EWAIT;
                        end else
                            wcnt <= wcnt + 1'b1;
                    end
                end

                //------------------------------------------------ 等引擎完成
                S_EWAIT: begin
                    e_start <= 1'b0;
                    if (done_p) begin
                        if (e_short) begin
                            st <= S_GUARD;                         // 66/99/35
                        end else if (l_rdid) begin
                            ridx <= 6'd0; npush <= 6'd1;      // MFID + KGD 2 字节
                            rbyte <= e_data_o[7:0]; rbyte_valid <= 1'b1;
                            st <= S_RPUSH;
                        end else if (!l_wr) begin
                            ridx <= 6'd0; npush <= {2'd0, e_size} - 6'd1;
                            rbyte <= e_data_o[7:0]; rbyte_valid <= 1'b1;
                            st <= S_RPUSH;
                        end else begin
                            // 写块完成
                            t_rem = remaining - chunk_bytes(e_size);
                            if (t_rem != 16'd0) begin
                                remaining <= t_rem;
                                cur_addr  <= cur_addr + {16'd0, e_size};
                                wcnt <= 6'd0;
                                wacc <= {(8*DATA_BYTES){1'b0}};
                                cur_sz <= (t_rem >= DATA_BYTES) ? DATA_BYTES[SZW-1:0]
                                                                : t_rem[SZW-1:0];
                                g_start <= 1'b0;               // 守卫满后去收下一写块
                                st <= S_CGUARD;
                            end else
                                st <= S_GUARD;
                        end
                    end
                end

                //------------------------------------------------ 推读字节流
                S_RPUSH: begin
                    if (rbyte_ready) begin
                        if (ridx == npush) begin
                            rbyte_valid <= 1'b0;
                            if (l_rdid) begin
                                st <= S_GUARD;                     // MFID+KGD 2 字节已推完
                            end else begin
                                t_rem = remaining - chunk_bytes(e_size);
                                if (t_rem != 16'd0) begin
                                    // 后续读块：先过分块守卫，CE# 高满 50ns 再启动引擎
                                    remaining <= t_rem;
                                    cur_addr  <= cur_addr + {16'd0, e_size};
                                    e_cmd <= l_cmd; e_short <= 1'b0; e_noaddr <= 1'b0;
                                    e_rdwr <= 1'b1; e_qpi <= qpi_mode; e_wait <= 4'd6; e_all4 <= 1'b0;
                                    e_size <= (t_rem >= DATA_BYTES) ? DATA_BYTES[SZW-1:0]
                                                                    : t_rem[SZW-1:0];
                                    e_addr <= cur_addr + {16'd0, e_size};
                                    e_start <= 1'b0;
                                    g_start <= 1'b1;
                                    st <= S_CGUARD;
                                end else
                                    st <= S_GUARD;
                            end
                        end else begin
                            ridx <= ridx + 1'b1;
                            rbyte <= e_data_o[8*(ridx+6'd1) +: 8];
                            rbyte_valid <= 1'b1;
                        end
                    end
                end

                //------------------------------------------------ tCPH 守卫 -> 报 done
                S_GUARD: begin
                    if (!csn) begin
                        gcnt <= 0;
                    end else if (gcnt == GUARD_CYCLES-1) begin
                        gcnt <= 2'd0;
                        txn_done <= 1'b1;
                        st <= S_IDLE;
                    end else
                        gcnt <= gcnt + 1'b1;
                end

                //------------------------------------------------ 分块间 tCPH 守卫 -> 续块（不报 done）
                S_CGUARD: begin
                    e_start <= 1'b0;
                    if (!csn) begin
                        gcnt <= 0;                     // 引擎 tCHD 保持期 CE# 还低，等实际拉高
                    end else if (gcnt == GUARD_CYCLES-1) begin
                        gcnt <= 2'd0;
                        if (g_start) begin
                            e_start <= 1'b1;           // 续读块：守卫满后再启动引擎
                            st <= S_EWAIT;
                        end else
                            st <= S_WCOLLECT;          // 续写块：去收字节
                    end else
                        gcnt <= gcnt + 1'b1;
                end

                default: st <= S_IDLE;
            endcase

            // txn_done 1 clk 脉冲回收（S_GUARD 拉起后的下一拍清零）
            if (txn_done)
                txn_done <= 1'b0;
        end
    end

endmodule
