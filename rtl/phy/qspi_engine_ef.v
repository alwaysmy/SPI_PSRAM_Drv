`timescale 1ns / 1ps
//=============================================================================================
// qspi_engine_ef : QSPI/QPI PSRAM 串行引擎（复用自 efabless/EF_PSRAM_CTRL）
//
// 来源: https://github.com/efabless/EF_PSRAM_CTRL  hdl/rtl/EF_PSRAM_CTRL.v
// 许可: Apache License 2.0（原作者 Efabless Corp.）
// 修改: 本文件为"可适配修改"版本（Apache-2.0 允许），修改清单：
//   [P1] 新增 no_addr 输入：跳过 24bit 地址阶段（用于 9F Read ID——上游会发假地址，
//        导致采到 ID 第 3~6 字节，KGD(第 1 字节)采不到）
//   [P2] tCHD 加固：BUSY 后按时钟频率保持 CE#，不依赖瞬时 done
//        （上游在最后一个 sck 上升沿同拍拉高 ce_n，tCHD>=20ns 在 clk>50MHz 时违规）
//   [P3] 修数据捕获越界：counter <= final_count 改为 < final_count
//        （上游在最后一个采样沿写 data[size] 数组越界，仿真被忽略、综合会回绕破坏 data[0]）
//   [P4] 文件尾恢复 default_nettype wire（上游设 none 后不恢复，污染后续编译单元）
//   [P5] sck 门控改为 state==BUSY（上游 ~ce_n 条件在 done 撤销后会让 sck 恢复翻转，
//        事务间留下悬空高电平/多余边沿，从机按错相位采样；BUSY 门控保证每笔事务
//        从 sck=0 干净起步，tCSP=1 clk）
//   [P6] 数据相位参数化扩展：DATA_BYTES=32（上游扁平 nibble mux 硬限 4 字节/CS#，
//        QPI 效率仅 50%）。data_i/data_o 扩为 8*DATA_BYTES 位；发送用动态基部分选择
//        （MSB 先行），接收按字节 lane 捕获；size 扩为 1..DATA_BYTES；counter 扩 9 位
//        （SPI 大 size 不回绕；本项目 SPI 只用 9F/size=4）。32B/CS# 下 QPI 效率 89%，
//        tCEM=72 sclk（50MHz 下 1.44us << 8us，108MHz 下 0.67us < 3us APS 扩展档）
//   [P7] cmd_all4：命令阶段 8 拍、4 线同发同一字节。0x66/0x99 两个 nibble 相同，
//        SPI（io0 采 8 位）与 QPI（采 2 nibble）解码一致——init 在芯片模式未知时先发
//        复位（热复位/按复位键后芯片可能仍在 QPI，T5 用例实证）
// 保留上游行为：sck=clk/2、wait_states=读 dummy 数、rd_wr(1=读)、qpi=1 四线命令、
//               qspi=1 混合模式、short_cmd 纯命令
//=============================================================================================

`default_nettype none

module qspi_engine_ef #(
    parameter integer DATA_BYTES = 32,         // 单 CS# 最大字节数（[P6]）
    parameter integer CLK_FREQ_MHZ = 100
)(
    input   wire            clk,
    input   wire            rst_n,
    input   wire [23:0]     addr,
    input   wire [8*DATA_BYTES-1:0] data_i,
    output  wire [8*DATA_BYTES-1:0] data_o,
    input   wire [$clog2(DATA_BYTES+1)-1:0] size,   // 字节数 1..DATA_BYTES
    input   wire            start,
    output  wire            done,
    input   wire  [3:0]     wait_states,            // 读 dummy 周期数
    input   wire  [7:0]     cmd,
    input   wire            rd_wr,                  // 1=读 0=写
    input   wire            qspi,
    input   wire            qpi,
    input   wire            short_cmd,              // 1=只发命令（66/99/35）
    input   wire            no_addr,                // [P1] 1=无地址（9F）
    input   wire            cmd_all4,               // [P7] 1=命令阶段 8 拍 4 线同发（0x66/0x99 两半
                                                    //      字节相同，SPI/QPI 解码等价；芯片模式未知时
                                                    //      复位用——按复位键后芯片可能仍在 QPI）
    input   wire  [1:0]     sck_div,                // [P9] 半周期分频：0=clk/2, 1=clk/4（init 慢速）

    output  reg             sck,
    output  reg             ce_n,
    input   wire [3:0]      din,
    output  wire [3:0]      dout,
    output  wire [3:0]      douten
);
    localparam integer DW  = 8*DATA_BYTES;
    localparam        IDLE = 1'b0,
                      BUSY = 1'b1;

    reg         state, nstate;
    wire        core_done;
    reg  [8:0]  counter;                            // [P6] 9 位：SPI 大 size 不回绕
    reg  [7:0]  data [0:DATA_BYTES-1];
    localparam integer HOLD_CYCLES = (20 * CLK_FREQ_MHZ + 999) / 1000;
    localparam integer HOLD_WIDTH = $clog2(HOLD_CYCLES + 1);
    reg [HOLD_WIDTH-1:0] tail_cnt;                  // tCHD >= 20 ns

    always @*
        case (state)
            IDLE: if(start) nstate = BUSY; else nstate = IDLE;
            BUSY: if(core_done) nstate = IDLE; else nstate = BUSY;
        endcase

    always @ (posedge clk or negedge rst_n)
        if(!rst_n) state <= IDLE;
        else state <= nstate;

    // sck @ clk/2：仅在 BUSY 期间翻转（[P5] 起点/收尾/tail 恒 0，事务间相位干净）
    // [P8] tCSP：CE# 下降沿到第一个 SCK 上升沿 >= 2.5ns。原实现 ce_n 与首个 sck 上升沿
    //      同拍翻转（tCSP≈0，datasheet 违规，从机可能丢首个时钟/命令首 bit）；
    //      BUSY 首拍先只拉低 CE#、SCK 保持低一个 clk，再从下一拍开始翻转。
    // [P9] sck_div：半周期分频。0=clk/2（正常速度）；1=clk/4（init 慢速，用于
    //      APS1604M 的 9F 33MHz 上限 + 3us tCEM 扩展档）。counter/采样与 sck 翻转
    //      绑定到同一 div_hit 拍，保证每个 sck 周期只计/采一次。
    reg sck_lead;
    reg [1:0] div_cnt;
    wire div_hit = (sck_div == 2'd0) || (div_cnt >= sck_div);
    always @ (posedge clk or negedge rst_n)
        if(!rst_n) begin
            sck      <= 1'b0;
            sck_lead <= 1'b0;
            div_cnt  <= 2'd0;
        end else if(state == BUSY) begin
            div_cnt <= div_hit ? 2'd0 : div_cnt + 2'd1;
            if (!sck_lead) begin
                sck_lead <= 1'b1;            // 首拍留出 tCSP 窗口
                sck      <= 1'b0;
            end else if (div_hit && !core_done)
                sck <= ~ sck;                // done 后停钟，消除帧尾多 1 个 SCK
        end else begin
            sck      <= 1'b0;
            sck_lead <= 1'b0;
            div_cnt  <= 2'd0;
        end

    // done disappears when IDLE clears counter; finish the hold independently.
    always @ (posedge clk or negedge rst_n)
        if(!rst_n) begin
            ce_n    <= 1'b1;
            tail_cnt<= HOLD_CYCLES;
        end else if (state == BUSY) begin
            ce_n    <= 1'b0;
            tail_cnt<= 0;
        end else if (tail_cnt < HOLD_CYCLES) begin
            ce_n    <= 1'b0;                        // tCHD 保持
            tail_cnt<= tail_cnt + 1'b1;
        end else
            ce_n    <= 1'b1;

    // 事务位计数
    wire [8:0]  wait_start  = no_addr ? 9'd8 :                                 // [P1]
                              ((~qpi ? 9'd8 : 9'd2) + ((qpi | qspi) ? 9'd6 : 9'd24));
    wire [8:0]  data_start  = wait_start + ((rd_wr && !short_cmd) ? {5'd0, wait_states} : 9'd0);
    wire [8:0]  data_count  = ((qpi | qspi) ? 9'd2 : 9'd8) * {3'd0, size};
    // [P7'] 纯命令长度：SPI 格式 8 拍；QPI 格式（cmd_all4=1）仅 2 拍（4 线 1 字节）
    wire [8:0]  final_count = short_cmd ? (cmd_all4 ? 9'd2 : 9'd8) : data_start + data_count;

    assign core_done = (state == BUSY) && (counter == final_count);

    // Phase 2: 对齐 qspi_io 2 拍 IOB 环回延迟（1T 出 + 1T 入），done 延后 2 拍保证尾 nibble 已入 data[]
    reg done_d1, done_d2;
    always @ (posedge clk or negedge rst_n)
        if (!rst_n) begin
            done_d1 <= 1'b0;
            done_d2 <= 1'b0;
        end else begin
            done_d1 <= core_done;
            done_d2 <= done_d1;
        end
    assign done = done_d2;

    always @ (posedge clk or negedge rst_n)
        if(!rst_n)
            counter <= 9'b0;
        else if(sck & div_hit & ~core_done)
            counter <= counter + 1'b1;
        else if(state == IDLE)
            counter <= 9'b0;

    //------------------------------------------------------------------ Data Out [P6]
    // 数据段 nibble 索引（MSB 先行：data_i 最高 nibble 在前）
    wire [8:0] dn = counter - data_start;               // 数据段 nibble 序号
    // 发射序：字节 0（data_i[7:0]，对应 addr+0）最先上线；字节内高位 nibble 先行
    // 线上 nibble dn -> 字节 lane = dn>>1，dn[0]=0 取高半字节、1 取低半字节
    wire [3:0] dout_data = dn[0] ? data_i[8*dn[8:1] +: 4]
                                 : data_i[8*dn[8:1]+7 -: 4];
    // 地址 nibble：QPI 地址在 counter 2..7，QSPI 在 8..13，各自基准不能混用
    // （QPI 误用 -8 基准会 9 位回绕出 X 地址段）
    wire [3:0] addr_nib_qpi  = addr[23 - 4*(counter-9'd2) -: 4];
    wire [3:0] addr_nib_qspi = addr[23 - 4*(counter-9'd8) -: 4];

    wire [3:0] dout_qpi, dout_qspi, dout_spi;
    // QPI：cmd 2 拍四线 + addr 6 拍四线 + 数据四线
    assign dout_qpi = (counter < 9'd2) ? (counter[0] ? cmd[3:0] : cmd[7:4]) :
                      (counter < 9'd8) ? addr_nib_qpi :
                                         dout_data;

    // QSPI（SPI 模式 EB）：cmd 8 拍 io0 + addr 6 拍四线 + 数据四线
    assign dout_qspi = (counter < 9'd8)  ? {3'b000, cmd[7-counter[2:0]]} :
                       (counter < 9'd14) ? addr_nib_qspi :
                                           dout_data;

    // SPI 1 线：cmd/addr 单线；数据段本项目不用（9F 读的输出是无关项）
    assign dout_spi = (counter < 9'd8)  ? {3'b000, cmd[7-counter[2:0]]} :
                      (counter < 9'd32) ? {3'b000, addr[31-counter]} :
                                          4'b0000;

    assign  dout    =   qpi     ?   dout_qpi    :
                        qspi    ?   dout_qspi   :
                        dout_spi;

    //------------------------------------------------------------------ Data In [P3][P6][Phase2]
    // 按 byte lane 捕获，管线延后 2 拍对齐 qspi_io（1T OUT IOB + 1T IN IOB）
    wire [8:0] dc = counter - data_start;
    wire [$clog2(DATA_BYTES)-1:0] byte_index = (qpi | qspi) ? dc[8:1] : dc[8:3];
    wire cap_en = (state == BUSY) && (counter >= data_start) && (counter < final_count) && sck && div_hit;

    reg cap_en_d1, cap_en_d2;
    reg [$clog2(DATA_BYTES)-1:0] cap_idx_d1, cap_idx_d2;
    reg cap_quad_d1, cap_quad_d2;

    always @ (posedge clk or negedge rst_n)
        if (!rst_n) begin
            cap_en_d1   <= 1'b0;
            cap_en_d2   <= 1'b0;
            cap_idx_d1  <= {$clog2(DATA_BYTES){1'b0}};
            cap_idx_d2  <= {$clog2(DATA_BYTES){1'b0}};
            cap_quad_d1 <= 1'b0;
            cap_quad_d2 <= 1'b0;
        end else begin
            cap_en_d1   <= cap_en;
            cap_en_d2   <= cap_en_d1;
            cap_idx_d1  <= byte_index;
            cap_idx_d2  <= cap_idx_d1;
            cap_quad_d1 <= (qpi | qspi);
            cap_quad_d2 <= cap_quad_d1;
        end

    always @ (posedge clk)
        if (cap_en_d2) begin
            if (cap_quad_d2)        // 四线：每采样 1 nibble
                data[cap_idx_d2] <= {data[cap_idx_d2][3:0], din};
            else                    // SPI 单线：每采样 1 位（io1=SO）
                data[cap_idx_d2] <= {data[cap_idx_d2][6:0], din[1]};
        end

    // 常量索引逐字节拼接（always @* 对数组变长索引不敏感，data_o_r 会停留在初值）
    genvar gi;
    generate
        for (gi = 0; gi < DATA_BYTES; gi = gi + 1) begin : g_datao
            assign data_o[8*gi +: 8] = data[gi];
        end
    endgenerate

    //------------------------------------------------------------------ Out Enable
    wire [3:0] douten_qpi, douten_qspi, douten_spi;
    wire has_wait_states = (wait_states != 0) & rd_wr;
    assign douten_spi   =   4'b0001;
    assign douten_qspi  =   (counter < 9'd8)                            ?   4'b0001 :
                            (counter < 9'd14)                           ?   4'b1111 :
                            ((counter < data_start) & has_wait_states)  ?   4'b0000 :
                            (rd_wr)                                     ?   4'b0000 :
                            4'b1111;
    assign douten_qpi   =   (counter < 9'd8)                            ?   4'b1111 :
                            ((counter < data_start) & has_wait_states)  ?   4'b0000 :
                            (rd_wr)                                     ?   4'b0000 :
                            4'b1111;

    // [P1-fix] 仅 BUSY 期间驱动输出；IDLE（含读尾 tCHD 保持与 tHZ 释放窗口）保持高阻，消除读尾总线争用
    assign  douten      =   (state != BUSY) ?   4'b0000     :
                            qpi             ?   douten_qpi  :
                            qspi            ?   douten_qspi :
                            douten_spi;

endmodule

`default_nettype wire    // [P4] 恢复默认，避免污染后续编译单元
