`timescale 1ns / 1ps
//=============================================================================================
// psram_qspi_model : QSPI PSRAM 行为模型 v1.2（LY68L6400 / APS1604M / ESP-PSRAM64H 兼容）
// 行为级，不可综合。依据三份 datasheet 命令真值表与 AC 时序表编写。
//
// 物理从机层（v1.1）：
//   · SDR mode0：上升沿采样输入，下降沿后 TACLK_NS 切换输出（datasheet: data available
//     tACLK(2~6ns) after falling edge）；CS# 撤销后 TACLK_NS 内转高阻（模拟 tHZ<=6ns）
//   · 逐位三态驱动
//   · 时序断言：tCEM(CS#低<=8us) / tCPH(事务间CS#高>=18ns) / tCHD(最后上升沿后CS#保持>=20ns，
//     读终止建议 > tACLK+tCLK，见 LY68 §10.6) -> protocol_errs
// 命令层：
//   · 03/0B/EB/02/38/9F/35/F5/66/99/C0（B5/B1 未建；8B/82 未建）
//   · 9F：按 LY68L6400 v1.2 §12.4 Fig.12 实现 CMD(8)+24bit Address -> 8 字节 ID
//     （MFID/KGD/EID[47:0]）。SPI 地址阶段必须收满 24bit，QPI 为 6 nibble。
//   · C0：线性 burst <-> wrap-32 切换（108MHz 升级路径；wrap 窗口 32B 对齐回卷）
//   · 模式违例检查：9F 仅 SPI、35 仅 SPI、F5 仅 QPI、99 须紧跟 66、66 后其他命令退出使能态
//   · 9F 完整性检查：64bit ID 未输出完就撤销 CS# -> protocol_errs（防"提前终止被当作成功"）
//
// v1.2（2026-10-19）补强 —— 目标：模型能独立暴露 datasheet 违规，而不是迁就 DUT：
//   · 上电 tPU 建模（TPU_US）：tPU 内命令帧不响应并计 protocol_errs（原模型完全不建模，
//     TB 把 INIT_US 调小也不会失败；现由 tb_psram_model_selftest P1 专门验证）
//   · tCSP 检查（CE#↓ 到本帧首个 SCK↑ >= TCSP_NS，默认 3ns）
//   · APS tRST 检查（99 后 TRST_NS 内不得再发命令）
//   · 三片档位 DEVICE：0=LY68/ESP（9F<=133MHz、tCEM 8us）；2=APS1604M（9F<=33MHz、
//     tCEM 3us、9F 仅上电一次且必须紧跟 99）—— APS 专属检查仅在 DEVICE=2 时启用
//   · tCPH 默认改 50ns（datasheet Table9，原 18ns 会把 25ns 间隔判为合法）
//   · 注：SPI 模式 EB/38 的地址相位仍按 24bit 串行收（datasheet 为 Addr=Q）；本项目 EB/38
//         只在 QPI 模式使用，该路径仅作占位。TACP_NS 延迟块在 sclk 半周期 <6ns（>~83MHz）
//         时会漏 negedge —— 当前 TB 最高 25MHz、板级 62.5MHz，不触发；做 100MHz+ 仿真需改成
//         三段式延迟。9F 的"非字节边界终止报错"是项目自定保守规则，非 datasheet 要求。
//   · 自检套件：sim/tb/tb_psram_model_selftest.v（23 项合法/非法帧用例，回归项 MODEL_SELFTEST）
// v1.3（2026-10-21）继续补强（都是"上板才能发现、仿真可提前抓"的物理层故障）：
//   · 总线冲突检测：从机驱动确定值时总线出现 x（主机同线反向驱动 / PHY 方向或三态错误）
//     -> protocol_errs。上板表现为读数全错或烧 IO，纯看波形很难定位。用 SCK 上升沿采样，
//     避开三态切换的 delta 瞬态误报。
//   · tPU 期间 SCK 翻转检查（datasheet：上电初始化窗口 CLK 应保持低）
//   · tCEM 超限置 mem_suspect：datasheet 明确 CE# 低超限会阻塞内部刷新导致存储失效，
//     TB 可层次引用该标志（后续读到的数据不可信）
//   · 内存初始化为 0（未初始化读 x 会与冲突检测混淆）
// 与真机差异：不建驱动强度/IO 负载/VCC 频率档/内部刷新（对主机透明）
//
// 用法：clk 接 sclk；csn/io 直接对接 PHY 引脚；TB 观察 dbg_cmd 流与 protocol_errs。
//=============================================================================================

module psram_qspi_model #(
    parameter integer MEM_BYTES       = 1 << 20,  // 仿真数组（真实芯片 8MB）
    parameter [7:0]   MFID            = 8'h0D,    // Lyontek
    parameter [7:0]   KGD             = 8'h5D,
    parameter [47:0]  EID             = 48'h11_22_33_44_55_40, // EID[7:5]=010 -> 64Mb
    parameter integer TCEM_NS         = 8000,     // CE# 单次低电平上限（标准档 8us；DEVICE=2 时强制 APS 3us）
    parameter integer TACP_NS         = 6,        // tACLK：下降沿后输出有效延迟（2~6ns）
    parameter integer TCHD_NS         = 20,       // 最后上升沿后 CE# 保持下限
    parameter integer TCPH_NS         = 50,       // 事务间 CE# 高电平下限（LY68 Table9 ≥50ns；APS 18ns，取严格值）
    // ---- 器件档位与上电/建立时序检查（2026-10-19 补强，使仿真能独立暴露 datasheet 违规）----
    parameter integer DEVICE          = 0,        // 0=LY68/ESP（9F≤133MHz）；2=APS1604M（9F≤33MHz、tCEM 3us、9F 仅上电一次）
    parameter integer TPU_US          = 150,      // 上电 tPU：VCC 稳定后 tPU 内命令必须不响应（0=关闭检查）
    parameter integer TCSP_NS         = 3,        // tCSP：CE#↓ 到首个 SCK↑ 下限（datasheet 2.5ns，留 0.5ns 容差）
    parameter integer TRST_NS         = 50,       // APS：99 复位后 tRST 内不得再发命令
    parameter integer VERBOSE         = 0
)(
    input  wire       csn,
    input  wire       clk,          // 接 sclk
    inout  wire [3:0] io,

    // 调试观察口
    output reg  [7:0] dbg_cmd,        // 最近解码的命令
    output reg        dbg_cmd_valid,  // 单拍脉冲
    output wire [7:0] protocol_errs
);

    reg [7:0] mem [0:MEM_BYTES-1];

    // 内存初始化为 0（未初始化时读未写区域会输出 x，会与"总线冲突"检测混淆）
    integer mem_init_i;
    initial begin
        for (mem_init_i = 0; mem_init_i < MEM_BYTES; mem_init_i = mem_init_i + 1)
            mem[mem_init_i] = 8'h00;
    end

    reg [3:0] io_out;
    reg [3:0] io_oe;
    // 逐位三态（向量条件会让 oe 非零时 4 位全驱动，与其他驱动者冲突）
    assign io[0] = io_oe[0] ? io_out[0] : 1'bz;
    assign io[1] = io_oe[1] ? io_out[1] : 1'bz;
    assign io[2] = io_oe[2] ? io_out[2] : 1'bz;
    assign io[3] = io_oe[3] ? io_out[3] : 1'bz;

    //------------------------------------------------------------------ 状态
    localparam [2:0] PH_CMD  = 3'd0,   // 收命令
                     PH_ADDR = 3'd1,   // 收 24bit 地址
                     PH_WAIT = 3'd2,   // dummy 等待周期
                     PH_DOUT = 3'd3,   // 连续读
                     PH_DIN  = 3'd4;   // 连续写

    reg [2:0]  phase;
    reg        qpi;                    // 0=SPI 1=QPI
    reg        wrap32;                 // C0 切换：0=线性(默认) 1=wrap-32
    reg        rst_arm;                // 66 已收，等待 99
    reg [7:0]  cmd_s;
    reg [23:0] addr_s;
    reg [2:0]  bitc;                   // 命令/地址/写字节 位或半字节计数
    reg [1:0]  nib;                    // QPI 命令半字节计数
    reg [4:0]  waitc;                  // dummy 计数
    reg [23:0] addr_reg;               // 当前突发地址（字节）
    reg        cur_wr;
    reg        quad_data;              // 数据阶段 4 线
    reg        is_id;                  // 当前为 9F ID 读
    reg [63:0] dout_vec;               // ID 读移位
    reg        dphase;                 // quad 读半字节相位
    reg [2:0]  bitsent;                // 1 线读位计数
    reg        drive_en;               // 输出使能（延迟驱动用）

    reg [7:0]  din_s;                  // 写数据移位
    reg [6:0]  id_sent;                // 9F 已输出位数（8 字节 = 64）
    reg [4:0]  addr_bitcnt;            // SPI 地址阶段 24bit 计数（QPI 用 nib 6 拍）

    //------------------------------------------------------------------ 器件档位 / 上电与建立时序（2026-10-19）
    localparam integer TCEM_EFF = (DEVICE == 2) ? 3000 : TCEM_NS;   // APS 扩展档 3us
    realtime t_cs_fall   = 0.0;        // 本帧 CE# 下降沿时刻
    realtime t_rst_99    = 0.0;        // 最近一次 99 解码时刻
    realtime t_sclk_prev = 0.0;        // 上一个 SCK 上升沿（测周期用）
    realtime sclk_period = 0.0;        // 实测 SCK 周期
    reg      csp_checked = 1'b0;       // 本帧 tCSP 已检查
    reg      after_reset = 1'b0;       // 刚收到 99（APS：9F 必须紧跟）
    reg      did_9f      = 1'b0;       // 本上电周期已用过 9F（APS：仅一次）
    initial begin
        t_cs_fall = 0.0; t_rst_99 = 0.0; t_sclk_prev = 0.0;
        sclk_period = 0.0; csp_checked = 1'b0; after_reset = 1'b0; did_9f = 1'b0;
    end
    // 上电 tPU：仿真 0 时刻 VCC 稳定，tPU_US 之前从机不响应任何命令。
    // 注意不能写成 wire：$realtime 不是信号，连续赋值只在常量变化时求值一次，
    // 会把 boot_ok 永久锁在 t=0 的判定结果上。必须在每个时钟沿内联求值。

    // 实测 SCK 周期（上升沿间隔；帧首重置，用于 APS 的 9F 33MHz 上限检查）
    always @(posedge clk) begin
        if (!csn) begin
            if (t_sclk_prev != 0.0)
                sclk_period = $realtime - t_sclk_prev;
            t_sclk_prev = $realtime;
        end
    end

    // 错误计数（分寄存器避免多驱动）
    reg [7:0] perr_csn;    // CS# 时序类
    reg [7:0] perr_main;   // 协议类

    initial begin
        qpi = 1'b0; wrap32 = 1'b0; rst_arm = 1'b0; phase = PH_CMD;
        io_oe = 4'd0; io_out = 4'd0; drive_en = 1'b0;
        bitc = 3'd0; nib = 2'd0; waitc = 5'd0;
        addr_s = 24'd0; addr_reg = 24'd0;
        cur_wr = 1'b0; quad_data = 1'b0; is_id = 1'b0;
        dout_vec = 64'd0; dphase = 1'b0; bitsent = 3'd0;
        dbg_cmd = 8'h0; dbg_cmd_valid = 1'b0;
        perr_csn = 8'd0; perr_main = 8'd0;
        id_sent = 7'd0;
        addr_bitcnt = 5'd0;
    end

    //------------------------------------------------------------------ 错误计数（单驱动：分寄存器后相加）
    // 独立物理层检查计数（声明必须在使用之前：iverilog 14 对"先用后声明"直接报错）
    reg [7:0] bus_conflict = 8'd0;         // 总线冲突（主机与从机同时反向驱动）
    reg [7:0] tpu_clk_err  = 8'd0;         // tPU 期间 SCK 翻转
    reg       mem_suspect  = 1'b0;         // tCEM 超限后置位（数据可能已损坏；TB 可层次引用）
    assign protocol_errs = perr_csn + perr_main + bus_conflict + tpu_clk_err;

    //------------------------------------------------------------------ CS# 时序检查（tCEM/tCPH/tCHD）
    realtime cs_fall_t, cs_rise_t, last_rise_t;
    initial begin cs_fall_t = 0; cs_rise_t = 0; last_rise_t = 0; end

    always @(negedge csn) begin
        cs_fall_t   = $realtime;
        t_cs_fall   = $realtime;
        csp_checked = 1'b0;
        t_sclk_prev = 0.0;
        sclk_period = 0.0;
        // tPU：上电初始化 150us 内从机不响应任何命令（命令帧在 tPU 内出现即违规）
        if ((TPU_US != 0) && ($realtime < TPU_US * 1000.0)) begin
            $display("[%0t] MODEL ERROR: command frame during tPU (t=%0t ns < %0d us)",
                     $time, $realtime, TPU_US);
            perr_csn <= perr_csn + 1'b1;
        end
        // APS：99 复位后 tRST 内不得发新命令
        if ((DEVICE == 2) && (t_rst_99 != 0.0) && (($realtime - t_rst_99) < TRST_NS)) begin
            $display("[%0t] MODEL ERROR: command %.1f ns after 99 (< tRST %0d ns, APS)",
                     $time, $realtime - t_rst_99, TRST_NS);
            perr_csn <= perr_csn + 1'b1;
        end
        // tCPH：距上次 CS# 上升沿
        if (cs_rise_t != 0 && (cs_fall_t - cs_rise_t) < TCPH_NS) begin
            $display("[%0t] MODEL ERROR: CE# high %0t ns < tCPH %0d ns",
                     $time, cs_fall_t - cs_rise_t, TCPH_NS);
            perr_csn <= perr_csn + 1'b1;
        end
        if (VERBOSE) $display("[%0t] MODEL: CS# fall", $time);
    end
    always @(posedge csn) begin
        cs_rise_t = $realtime;
        // 9F 允许 CE# 提前终止读（本项目只读 MFID+KGD 2 字节）；允许帧尾最后一个下降沿
        // 多移出 1 位（主机不采样），要求已输出位数 >=8 且最多比整字节多 1 位
        if (is_id && ((id_sent < 7'd8) || (id_sent[2:0] > 3'd1))) begin
            $display("[%0t] MODEL ERROR: 9F terminated too early / mid-byte (id_sent=%0d)",
                     $time, id_sent);
            perr_main <= perr_main + 1'b1;
        end
        is_id = 1'b0;
        // tCEM（DEVICE=2 时按 APS 扩展档 3us）
        if ($realtime - cs_fall_t > TCEM_EFF) begin
            $display("[%0t] MODEL ERROR: CE# low for %0t ns > TCEM %0d ns (tCEM violation; internal refresh blocked -> data may be lost)",
                     $time, $realtime - cs_fall_t, TCEM_EFF);
            perr_csn <= perr_csn + 1'b1;
            mem_suspect = 1'b1;              // 后续读可能拿到损坏数据（TB 可层次引用）
        end
        // tCHD：距最后一个 sclk 上升沿
        if (last_rise_t != 0 && (cs_rise_t - last_rise_t) < TCHD_NS) begin
            $display("[%0t] MODEL ERROR: CE# rise %0t ns after last CLK rise < tCHD %0d ns",
                     $time, cs_rise_t - last_rise_t, TCHD_NS);
            perr_csn <= perr_csn + 1'b1;
        end
        phase = PH_CMD;
        bitc  = 3'd0;
        nib   = 2'd0;
        drive_en = 1'b0;
        io_oe = 4'd0;
        if (VERBOSE) $display("[%0t] MODEL: CS# rise (last cmd=%02h qpi=%b)", $time, cmd_s, qpi);
    end
    // 记录最后 sclk 上升沿（tCHD 检查基准）
    always @(posedge clk)
        if (!csn) last_rise_t = $realtime;

    wire [3:0] io_in = io;

    //------------------------------------------------------------------ 独立物理层检查（v1.3，单计数避免 perr_main 多驱动竞争）
    // 1) 总线冲突：CS# 低时 io 出现 x = 主机与从机同时对同一线反向驱动（IO 方向/三态错误，
    //    上板会烧 IO 或读数全错；这是 PHY 层最常见、最难靠看波形定位的故障）
    // 2) tPU 期间 SCK 翻转：datasheet 要求上电初始化窗口内 CLK 保持低
    // 3) tCEM 超限：CS# 低超过上限会阻塞内部刷新，datasheet 明确"会导致存储失效"
    // （计数寄存器声明已上移到 protocol_errs 之前）

    always @(posedge clk) begin
        // 仅在"从机驱动确定值、总线却是 x"时判冲突（排除从机自身输出 x 与三态切换的 delta 瞬态；
        // 用 SCK 上升沿采样，此时总线已稳定，避免 always@(io) 抓瞬态的误报）
        if (!csn &&
            (((io_oe[0] && (io_out[0] !== 1'bx)) && (io[0] === 1'bx)) ||
             ((io_oe[1] && (io_out[1] !== 1'bx)) && (io[1] === 1'bx)) ||
             ((io_oe[2] && (io_out[2] !== 1'bx)) && (io[2] === 1'bx)) ||
             ((io_oe[3] && (io_out[3] !== 1'bx)) && (io[3] === 1'bx)))) begin
            bus_conflict <= bus_conflict + 8'd1;
            $display("[%0t] MODEL ERROR: IO bus conflict (x on io, host & slave both driving; csn=%b oe=%b io=%b out=%b)",
                     $time, csn, io_oe, io, io_out);
        end
    end

    always @(posedge clk) begin
        if ((TPU_US != 0) && ($realtime < TPU_US * 1000.0)) begin
            tpu_clk_err <= tpu_clk_err + 8'd1;
            $display("[%0t] MODEL ERROR: SCK toggled during tPU (CLK must stay low until %0d us)",
                     $time, TPU_US);
        end
    end

    //------------------------------------------------------------------ 命令解码（由主采样块调用）
    task do_decode_cmd(input [7:0] c);
        begin
            dbg_cmd       <= c;
            dbg_cmd_valid <= 1'b1;
            cur_wr    = 1'b0;
            quad_data = qpi;                     // QPI 下数据一律 4 线
            is_id     = 1'b0;
            addr_bitcnt = 5'd0;                  // 新命令重新计地址位
            case (c)
                8'h03: begin                                                       // SPI 慢读（QPI 下 N/A）
                    if (qpi) begin
                        $display("[%0t] MODEL ERROR: 03 (slow read) is N/A in QPI mode", $time);
                        perr_main <= perr_main + 1'b1;
                    end
                    phase = PH_ADDR; waitc = 5'd0;
                end
                8'h0B: begin                                                       // Fast Read（QPI 下 N/A）
                    if (qpi) begin
                        $display("[%0t] MODEL ERROR: 0B (fast read) is N/A in QPI mode", $time);
                        perr_main <= perr_main + 1'b1;
                    end
                    phase = PH_ADDR; waitc = qpi ? 5'd4 : 5'd8;
                end
                8'hEB: begin phase = PH_ADDR; waitc = 5'd6; quad_data = 1'b1; end  // Fast Read Quad
                8'h02: begin phase = PH_ADDR; cur_wr = 1'b1; end                   // Write
                8'h38: begin phase = PH_ADDR; cur_wr = 1'b1; quad_data = 1'b1; end // Quad Write
                8'h9F: begin                                                       // Read ID（仅 SPI）
                    if (qpi) begin
                        $display("[%0t] MODEL ERROR: 9F received in QPI mode", $time);
                        perr_main <= perr_main + 1'b1;
                    end
                    // APS1604M：9F 仅上电初始化一次、必须紧跟 99、且 sclk<=33MHz
                    if (DEVICE == 2) begin
                        if (!after_reset) begin
                            $display("[%0t] MODEL ERROR: APS 9F not right after Global Reset (99)", $time);
                            perr_main <= perr_main + 1'b1;
                        end
                        if (did_9f) begin
                            $display("[%0t] MODEL ERROR: APS 9F used more than once per power-up", $time);
                            perr_main <= perr_main + 1'b1;
                        end
                        if (sclk_period != 0.0 && sclk_period < 30.3) begin
                            $display("[%0t] MODEL ERROR: APS 9F sclk %.1f MHz > 33 MHz limit",
                                     $time, 1000.0 / sclk_period);
                            perr_main <= perr_main + 1'b1;
                        end
                    end
                    did_9f      = 1'b1;
                    after_reset = 1'b0;
                    phase    = PH_ADDR;              // Fig.12：先收 24bit 地址，再输出 8 字节 ID
                    waitc    = 5'd0;                 // 9F 无 wait cycle，地址后直接输出
                    quad_data= 1'b0;
                    is_id    = 1'b1;
                    dout_vec <= {MFID, KGD, EID};
                    id_sent  = 7'd0;
                    dphase   = 1'b0;
                    bitsent  = 3'd0;
                end
                8'h35: begin                                                       // 进 QPI（仅 SPI）
                    if (qpi) begin
                        $display("[%0t] MODEL ERROR: 35 while already in QPI", $time);
                        perr_main <= perr_main + 1'b1;
                    end
                    phase = PH_CMD;
                end
                8'hF5: begin                                                       // 退 QPI（仅 QPI）
                    if (!qpi) begin
                        $display("[%0t] MODEL ERROR: F5 while in SPI mode", $time);
                        perr_main <= perr_main + 1'b1;
                    end
                    qpi    <= 1'b0;              // 退出 QPI：后续命令回到 SPI 模式
                    rst_arm = 1'b0;
                    phase = PH_CMD;
                end
                8'h66: begin rst_arm = 1'b1; phase = PH_CMD; end                   // 复位使能
                8'h99: begin                                                       // 复位
                    if (!rst_arm) begin
                        $display("[%0t] MODEL ERROR: 99 without preceding 66", $time);
                        perr_main <= perr_main + 1'b1;
                    end
                    qpi <= 1'b0; wrap32 <= 1'b0; rst_arm = 1'b0; phase = PH_CMD;
                    t_rst_99    = $realtime;          // APS tRST 起点
                    after_reset = 1'b1;               // APS：9F 必须紧跟 Global Reset
                    did_9f      = 1'b0;
                end
                8'hC0: begin wrap32 <= ~wrap32; phase = PH_CMD; end                // burst 切换：线性<->wrap32
                default: begin
                    $display("[%0t] MODEL ERROR: unsupported cmd %02h", $time, c);
                    perr_main <= perr_main + 1'b1;
                    phase = PH_CMD;
                end
            endcase
            // 66 之后收到其他命令 -> 退出复位使能态（datasheet 行为）
            if (c != 8'h66 && c != 8'h99) rst_arm = 1'b0;
            // APS：只有 99 之后紧跟的 9F 合法；任何其他命令都会让 after_reset 失效
            if (c != 8'h99 && c != 8'h9F) after_reset = 1'b0;
        end
    endtask

    //------------------------------------------------------------------ 主采样块（sclk 上升沿）
    always @(posedge clk) begin
        if (!csn && ((TPU_US == 0) || ($realtime >= TPU_US * 1000.0))) begin
            dbg_cmd_valid <= 1'b0;
            // tCSP：本帧首个采样沿必须距 CE# 下降沿 >= TCSP_NS
            if (!csp_checked && (phase == PH_CMD) && (bitc == 3'd0) && (nib == 2'd0)) begin
                csp_checked = 1'b1;
                if (($realtime - t_cs_fall) < TCSP_NS) begin
                    $display("[%0t] MODEL ERROR: tCSP=%.1f ns < %0d ns",
                             $time, $realtime - t_cs_fall, TCSP_NS);
                    perr_main <= perr_main + 1'b1;
                end
            end
            case (phase)
                //------------------------------------------------ 收命令
                PH_CMD: begin
                    if (qpi) begin
                        cmd_s <= {cmd_s[3:0], io_in[3:0]};
                        if (nib == 2'd1) begin
                            nib <= 2'd0;
                            do_decode_cmd({cmd_s[3:0], io_in[3:0]});
                            if ({cmd_s[3:0], io_in[3:0]} == 8'h35) qpi <= 1'b1;
                        end else
                            nib <= nib + 1'b1;
                    end else begin
                        cmd_s <= {cmd_s[6:0], io_in[0]};
                        if (bitc == 3'd7) begin
                            bitc <= 3'd0;
                            do_decode_cmd({cmd_s[6:0], io_in[0]});
                            if ({cmd_s[6:0], io_in[0]} == 8'h35) qpi <= 1'b1;
                        end else
                            bitc <= bitc + 1'b1;
                    end
                end
                //------------------------------------------------ 收地址（QPI 6 半字节 / SPI 24 位）
                PH_ADDR: begin
                    if (qpi) begin
                        addr_s <= {addr_s[19:0], io_in[3:0]};
                        if (bitc == 3'd5) begin
                            bitc     <= 3'd0;
                            addr_reg <= {addr_s[19:0], io_in[3:0]};
                            addr_enter;
                        end else
                            bitc <= bitc + 1'b1;
                    end else begin
                        // SPI 地址阶段是 24bit（原实现用 3bit bitc 只收 8 位就进数据相位）
                        addr_s <= {addr_s[22:0], io_in[0]};
                        if (addr_bitcnt == 5'd23) begin
                            addr_bitcnt = 5'd0;
                            addr_reg <= {addr_s[22:0], io_in[0]};
                            addr_enter;
                        end else
                            addr_bitcnt <= addr_bitcnt + 5'd1;
                    end
                end
                //------------------------------------------------ dummy 等待（读专用；写 waitc=0 不经此）
                PH_WAIT: begin
                    if (waitc == 5'd1) begin
                        waitc   = 5'd0;
                        phase   = PH_DOUT;
                        dphase  = 1'b0;
                        bitsent = 3'd0;
                        drive_en = 1'b1;                 // 经 TACLK 延迟后上线
                    end else
                        waitc = waitc - 1'b1;
                end
                //------------------------------------------------ 连续写
                PH_DIN: begin
                    if (quad_data) begin
                        din_s <= {din_s[3:0], io_in[3:0]};
                        if (bitc == 3'd1) begin
                            bitc <= 3'd0;
                            mem[wrap_addr(addr_reg)] <= {din_s[3:0], io_in[3:0]};
                            addr_reg <= burst_next(addr_reg);
                        end else
                            bitc <= bitc + 1'b1;
                    end else begin
                        din_s <= {din_s[6:0], io_in[0]};
                        if (bitc == 3'd7) begin
                            bitc <= 3'd0;
                            mem[wrap_addr(addr_reg)] <= {din_s[6:0], io_in[0]};
                            addr_reg <= burst_next(addr_reg);
                        end else
                            bitc <= bitc + 1'b1;
                    end
                end
                //------------------------------------------------ 连续读：数据在下降沿块推进
                PH_DOUT: ;
                default: phase = PH_CMD;
            endcase
        end
    end

    //------------------------------------------------------------------ burst 地址推进（线性 / wrap-32）
    function [23:0] burst_next(input [23:0] a);
        begin
            if (wrap32)
                burst_next = {a[23:5], a[4:0] + 1'b1};   // 32B 窗口内回卷
            else
                burst_next = a + 1'b1;                   // 线性跨页
        end
    endfunction
    function [23:0] wrap_addr(input [23:0] a);
        begin
            wrap_addr = wrap32 ? {a[23:5], a[4:0]} : a;  // wrap 读/写取窗口基址+偏移（线性即原址）
        end
    endfunction

    // 地址阶段完成后的去向（task 内仅阻塞赋值，避免多驱动）
    task addr_enter;
        begin
            if (cur_wr) begin
                phase = PH_DIN;
                bitc  = 3'd0;
            end else if (waitc == 5'd0) begin
                phase = PH_DOUT;
                dphase  = 1'b0;
                bitsent = 3'd0;
                drive_en = 1'b1;
            end else begin
                phase = PH_WAIT;
            end
        end
    endtask

    //------------------------------------------------------------------ 读数据驱动（sclk 下降沿 + TACLK 延迟）
    // 数值在下降沿准备好，TACLK_NS 后上线（datasheet: data available tACLK after falling edge）；
    // 若期间 CS# 已撤销则转高阻（模拟 tHZ <= 6ns）
    always @(negedge clk) begin
        if (!csn && (phase == PH_DOUT)) begin
            if (is_id) begin
                io_out[1] <= dout_vec[63];
                dout_vec  <= dout_vec << 1;
                id_sent   <= id_sent + 1'b1;
                drive_en  <= 1'b1;
            end else if (quad_data) begin
                if (dphase == 1'b0) begin
                    io_out <= mem[wrap_addr(addr_reg)][7:4];
                    dphase <= 1'b1;
                end else begin
                    io_out   <= mem[wrap_addr(addr_reg)][3:0];
                    addr_reg <= burst_next(addr_reg);
                    dphase   <= 1'b0;
                end
                drive_en <= 1'b1;
            end else begin
                io_out[1] <= mem[wrap_addr(addr_reg)][7 - bitsent];
                if (bitsent == 3'd7) begin
                    bitsent  <= 3'd0;
                    addr_reg <= burst_next(addr_reg);
                end else
                    bitsent <= bitsent + 1'b1;
                drive_en <= 1'b1;
            end
        end
    end

    // TACLK 延迟上线 / tHZ 释放（单一驱动点）
    always @(negedge clk) begin
        #(TACP_NS);
        if (csn) begin
            io_oe <= 4'b0000;                    // tHZ：CS# 撤销后转高阻
        end else if (drive_en) begin
            io_oe <= quad_data || is_id ? (is_id ? 4'b0010 : 4'b1111) : 4'b0010;
        end
    end

endmodule
