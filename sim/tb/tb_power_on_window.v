`timescale 1ns / 1ps
//=============================================================================================
// tb_power_on_window : 上电→FPGA 配置窗的 PSRAM 引脚电平签核（P0-1）
//
// 背景：真实板上电后 FPGA 需要 ~130ms（W25Q128 SPIx4 加载 ~1MB bitstream）才配置完成；
//       这段（以及 tPU 150us）期间 FPGA 的 IO 全是高阻，xdc 里的 PULLUP/PULLDOWN 尚未生效，
//       PSRAM 实际看到的 CS#/CLK/SIO 只由子卡外部电阻决定。
//       datasheet（LY68 §9/§10.4）要求：从上电到 tPU 结束，CLK 保持低、CE# 保持高、
//       SI/SO/SIO[3:0] 保持低；若这些脚浮空，上电行为不确定，可能进入伪命令/刷新阻塞。
//
// 本 TB 不经过 RTL：用三态门 + 板级电阻模型直接签核"子卡有/无上下拉"两种假设。
// 判定：tPU 窗内三线电平确定且符合 datasheet 才 PASS；浮空则 UNKNOWN（需子卡电阻）。
//=============================================================================================
module psram_poweron_checker #(
    parameter integer T_CFG_US = 200,   // 配置窗（真实 ~130ms；仿真缩短）
    parameter integer RES_CS   = 1,     // 子卡 CS# 上拉
    parameter integer RES_CLK  = 1,     // 子卡 CLK 下拉
    parameter integer RES_IO   = 1      // 子卡 DQ 下拉
)(
    output reg [31:0] cfg_cs_low_events,   // 配置窗内 CS# 被拉低的事件数
    output reg [31:0] cfg_sck_edges,       // 配置窗内 SCK 边沿数
    output reg [31:0] cfg_max_cs_low_ns,   // 配置窗内 CS# 低电平最长时长（ns）
    output reg [31:0] tpu_cs_fail,         // tPU 窗内 CE# 非高
    output reg [31:0] tpu_clk_fail,        // tPU 窗内 CLK 非低
    output reg [31:0] tpu_io_fail,         // tPU 窗内 SIO 非低（确定高）
    output reg [31:0] tpu_unknown          // tPU 窗内任一信号浮空（x/z）
);
    reg cfg_done = 1'b0;
    initial begin
        #(T_CFG_US * 1000);
        cfg_done = 1'b1;
    end

    // FPGA 侧：配置前高阻；配置完成后 CE# 由逻辑拉高、SCK 由 engine 复位保持低、DQ 仍高阻
    wire psram_csn  = cfg_done ? 1'b1  : 1'bz;
    wire psram_sclk = cfg_done ? 1'b0  : 1'bz;
    wire [3:0] psram_io = 4'bzzzz;

    // 子卡板级电阻（datasheet 上电要求：CS# 高、CLK 低、SIO 低）
    generate
        if (RES_CS) begin : g_cs_pu
            pullup pu_cs (psram_csn);
        end
        if (RES_CLK) begin : g_clk_pd
            pulldown pd_clk (psram_sclk);
        end
        if (RES_IO) begin : g_io_pd
            genvar gi;
            for (gi = 0; gi < 4; gi = gi + 1) begin : g_pd
                pulldown pd_io (psram_io[gi]);
            end
        end
    endgenerate

    initial begin
        cfg_cs_low_events = 0; cfg_sck_edges = 0; cfg_max_cs_low_ns = 0;
        tpu_cs_fail = 0; tpu_clk_fail = 0; tpu_io_fail = 0; tpu_unknown = 0;
    end

    //------------------------------------------------------------------ 配置窗事件统计
    // 电阻在 t=0 生效会把 z 拉到 0/1，产生一次"建立沿"；用 stat_en 排除
    reg stat_en = 1'b0;
    initial #1 stat_en = 1'b1;
    realtime cfg_cs_fall = 0.0;
    always @(negedge psram_csn) begin
        if (!cfg_done && stat_en) begin
            cfg_cs_low_events = cfg_cs_low_events + 1;
            cfg_cs_fall = $realtime;
        end
    end
    always @(posedge psram_csn) begin
        if (!cfg_done && cfg_cs_fall != 0.0) begin
            if (($realtime - cfg_cs_fall) > cfg_max_cs_low_ns)
                cfg_max_cs_low_ns = $realtime - cfg_cs_fall;
        end
    end
    always @(posedge psram_sclk or negedge psram_sclk) begin
        if (!cfg_done && stat_en) cfg_sck_edges = cfg_sck_edges + 1;
    end

    //------------------------------------------------------------------ tPU 窗电平签核（0..150us）
    reg tpu_cs_bad = 1'b0, tpu_clk_bad = 1'b0, tpu_io_bad = 1'b0, tpu_unk = 1'b0;
    always #100 begin
        if ($realtime <= 150_000.0) begin
            // CE# 必须高
            if (psram_csn === 1'b0) tpu_cs_bad = 1'b1;
            else if (psram_csn !== 1'b1) tpu_unk = 1'b1;
            // CLK 必须低
            if (psram_sclk === 1'b1) tpu_clk_bad = 1'b1;
            else if (psram_sclk !== 1'b0) tpu_unk = 1'b1;
            // SIO 必须低（确定高才算违规；浮空算不确定）
            if (psram_io === 4'b1111) tpu_io_bad = 1'b1;
            else if (psram_io !== 4'b0000) tpu_unk = 1'b1;
        end
    end
    always @(*) begin
        tpu_cs_fail  = tpu_cs_bad;
        tpu_clk_fail = tpu_clk_bad;
        tpu_io_fail  = tpu_io_bad;
        tpu_unknown  = tpu_unk;
    end
    // 记录配置窗内 tPU 之后（仍配置中）的电平也一并统计到上面 same 窗（0..150us 是子集）
endmodule

module tb_power_on_window;
    wire [31:0] cs_low_r1, sck_r1, cs_low_r0, sck_r0;
    wire [31:0] maxlow_r1, maxlow_r0;
    wire [31:0] cs_f1, clk_f1, io_f1, unk1;
    wire [31:0] cs_f0, clk_f0, io_f0, unk0;

    localparam integer T_CFG_US = 200;

    psram_poweron_checker #(.T_CFG_US(T_CFG_US), .RES_CS(1), .RES_CLK(1), .RES_IO(1)) chk_with_res (
        .cfg_cs_low_events(cs_low_r1), .cfg_sck_edges(sck_r1), .cfg_max_cs_low_ns(maxlow_r1),
        .tpu_cs_fail(cs_f1), .tpu_clk_fail(clk_f1), .tpu_io_fail(io_f1), .tpu_unknown(unk1)
    );
    psram_poweron_checker #(.T_CFG_US(T_CFG_US), .RES_CS(0), .RES_CLK(0), .RES_IO(0)) chk_no_res (
        .cfg_cs_low_events(cs_low_r0), .cfg_sck_edges(sck_r0), .cfg_max_cs_low_ns(maxlow_r0),
        .tpu_cs_fail(cs_f0), .tpu_clk_fail(clk_f0), .tpu_io_fail(io_f0), .tpu_unknown(unk0)
    );

    initial begin
        #(T_CFG_US * 1000 + 1000);
        $display("\n==== POWER-ON WINDOW CHECK (tPU 0..150us, config window %0d us) ====", T_CFG_US);
        $display("假设                          CE#低事件  SCK边沿  CE#低最长    tPU: CE#非高 CLK非低 SIO高 浮空");
        $display("子卡有 CS#上拉/CLK下拉/DQ下拉      %0d         %0d      %0d ns      %0d        %0d      %0d    %0d",
                 cs_low_r1, sck_r1, maxlow_r1, cs_f1, clk_f1, io_f1, unk1);
        $display("子卡无上下拉（浮空）               %0d         %0d      %0d ns      %0d        %0d      %0d    %0d",
                 cs_low_r0, sck_r0, maxlow_r0, cs_f0, clk_f0, io_f0, unk0);

        if ((cs_f1 == 0) && (clk_f1 == 0) && (io_f1 == 0) && (unk1 == 0) && (cs_low_r1 == 0) && (sck_r1 == 0))
            $display("\n[有电阻] PASS: tPU 窗内 CE#=高 / CLK=低 / SIO=低，配置窗无伪命令与时钟");
        else
            $display("\n[有电阻] FAIL: 存在电平违规或浮空（见上表）");

        if ((unk0 != 0) || (cs_f0 != 0) || (clk_f0 != 0) || (io_f0 != 0))
            $display("[无电阻] 预期结果：浮空/不确定（UNKNOWN）——上电窗电平无法保证，必须靠子卡电阻");
        else
            $display("[无电阻] 意外：浮空仍被判为确定电平（检查模型）");

        if ((cs_f1 == 0) && (clk_f1 == 0) && (io_f1 == 0) && (unk1 == 0) && (cs_low_r1 == 0) && (sck_r1 == 0))
            $display("\n==== POWER-ON WINDOW PASS (子卡电阻齐备时) ====\n");
        else
            $display("\n==== POWER-ON WINDOW FAIL ====\n");
        $display("注：xdc 的 PULLUP/PULLDOWN 只在 FPGA 配置完成后生效，覆盖不了本窗；");
        $display("    真实上电需示波器确认子卡 CS# 上拉 / CLK 下拉 / DQ 下拉的存在与阻值。");
        $finish;
    end
endmodule
