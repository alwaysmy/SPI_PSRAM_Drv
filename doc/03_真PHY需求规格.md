# 真 PHY（psram_phy.v）需求规格 v1.0（2026-09-06）

> 前置：上层（core v2 + native/AXI4 封装）已核对并通过 L1/LW 全量回归；本文列实现 `rtl/phy/psram_phy.v` 的全部要求。
> 黄金参照：`sim/model/psram_ref_phy.v`（行为级，L2 已验证其引脚时序正确）。

## 0. 上层检查结论（本 PHY 对接的前提）

| # | 检查项 | 结论 |
|---|---|---|
| 1 | core 事务握手（req 保持至 gnt、gnt 单拍、done 单拍） | ✓ 健壮；done 允许早于最后字节（core 有 done_latch） |
| 2 | len=0 纯命令（66/99/35）也回 done | core 依赖此行为，PHY 必须遵守 |
| 3 | 写流（o_wbyte_valid 提前于数据阶段拉高） | PHY 必须走 ready/valid 握手消费，不得假设固定延迟 |
| 4 | 读流（o_rbyte_ready 在整个收数期恒 1，rlen≤32 必然装得下） | PHY 不会在事务中途被反压 → **tCEM 天然安全** |
| 5 | qpi_mode 仅在事务间变化 | PHY 在 gnt 时锁存即可 |
| 6 | 事务背靠背（done 后下一拍即可 req） | PHY 内部必须自保证 tCPH（上层不等待） |
| 7 | AXI4 封装 | 有一项合规性限制见 §1.4 |
| 8 | 全量回归（L1/L1_BAD/L2/L3N/L3A）+ xvlog 2023.1 | 全 PASS / 零告警 |

## 1. 接口契约

### 1.1 端口（必须与 core 的 PHY 接口一致）

```verilog
module psram_phy #(
    parameter integer CLK_FREQ_MHZ = 50,   // ram_clk 频率
    parameter integer SCLK_MHZ     = 50    // 目标 sclk 频率（≤ ram_clk）
)(
    input  wire       clk,        // ram_clk，与 core 同域
    input  wire       rst_n,
    // 事务通道（见 doc/01 §2.2）
    input  wire       txn_req,    // 保持到 gnt
    output wire       txn_gnt,    // 单拍；busy 期间不得重复接受
    input  wire       txn_wr,
    input  wire [7:0] txn_cmd,    // 66/99/9F/35/EB/38
    input  wire [23:0] txn_addr,
    input  wire [15:0] txn_len,   // 字节数；0=纯命令
    output wire       txn_done,   // 单拍；len=0 也必须回
    output wire       txn_err,    // 预留（可 tie 0；建议实现 tCEM 看门狗时使用）
    // 字节流
    input  wire [7:0] wbyte,   input wire  wbyte_valid,  output wire wbyte_ready,
    output wire [7:0] rbyte,   output wire rbyte_valid,  input wire  rbyte_ready,
    // 模式
    input  wire       qpi_mode,   // gnt 时锁存：0=SPI cmd 1线；1=QPI cmd 4线
    // 引脚
    output wire       csn,        // 空闲高
    output wire       sclk,       // 空闲低
    inout  wire [3:0] io          // DQ[3:0]（io0=SI/MOSI, io1=SO/MISO）
);
```

### 1.2 事务语义
- 一笔事务 = 一次 CS# 低电平期间：cmd(+addr)(+数据流)。位数 = 按 cmd 与 qpi_mode 确定，len 为字节数。
- 读：addr 后插 **6 个 dummy**（EB），DQ 高阻，随后 4 线收 len 字节。
- 写（QPI）：4 线收发数据；写数据字节数 = txn_len，从 wbyte 流取。
- 9F：SPI 模式，无地址无 dummy，io1 单线输出 8 字节（MFID+KGD+EID）。
  > **【2026-10-19 更正】** 本条错误：datasheet（LY68 §12.4 Fig.12 / ESP 图6-7 / APS Fig.12）要求
  > 9F 后跟 **24bit 地址**才有 ID 输出；只读 **MFID+KGD 2 字节**即可（EID 不读），事务 48 sclk。
  > 详见 `doc/14_PSRAM读ID失败静态定位_20261019.md`。

### 1.3 引脚协议（SDR Mode 0）
- 采样：sclk 上升沿；换数据：sclk 下降沿；字节内 **MSB first**；QPI 每拍 4 bit（高半字节在前）。
- SPI 模式下 cmd/addr 仅驱动 io0，io[3:1] 高阻；QPI 模式下 cmd/addr 4 线。
- sclk 只在事务期间翻转，空闲恒低。

### 1.4 已知上层限制（不需要 PHY 解决，记录）
- AXI4 封装要求 master 先 AW 后 W（不支持 W 先于 AW 的乱序）。
- AXI4 awsize/arsize 端口未引出（strb 已覆盖窄传输语义，集成如需再补）。

## 2. 时序要求（datasheet AC 表 → FPGA 实现）

| 参数 | 要求 | 实现手段 | 预算核对（50MHz sclk） |
|---|---|---|---|
| tCSP ≥2.5ns | CS# 下降到首个 sclk 上升沿 | 首个上升沿在 CS# 后 ≥1 引擎周期 | 10ns ✓ |
| tCHD ≥20ns | 最后 sclk 上升到 CS# 释放 | CS# 在最后一个下降沿后 **≥2 引擎周期** 拉高 | 20ns ✓（必须 ≥2 拍，1 拍=10ns 不够） |
| tCPH ≥18ns | 事务间 CS# 高电平 | done 前强制 CS# 高 ≥2 引擎周期 | 20ns ✓ |
| tCEM ≤8µs | CS# 单次低 | core 预算 32B→72 sclk=1.44µs ✓；PHY 建议加超时计数器→txn_err | 余量 5.5× |
| 占空比 45~55% | sclk | ODDR 输出天然 50% | ✓ |
| tKHKL ≤1.5ns | sclk 沿速 | IOB/ODDR 直出，禁通用逻辑走线 | ✓ |
| tACLK 2~6ns | 读数据相对 sclk 下降沿 | 见 §3 采样方案 | 50MHz 裕量 ~4ns ✓ |
| tHZ ≤6ns / tKOH ≥1.5ns | 方向切换 | IOBUF + IOB oe 寄存器 | ✓ |

## 3. 时钟架构（二选一，推荐 A）

**方案 A（推荐）：1:2 gear**
- 引擎时钟 = ram_clk = 2×sclk（如 ram_clk 100MHz、sclk 50MHz；PLL 由模块外提供或参数化）。
- sclk 由寄存器逐周期翻转产生（移位时翻转，空闲 0），经 ODDR/IOB 输出。
- 数据在引擎 posedge 换（IOB 寄存器）；sclk 上升沿在下一引擎拍 → 天然满足 mode0（建立=10ns）。
- 读采样：设备数据在 sclk 下降沿（=某引擎拍）后 2~6ns 到达，引擎**下一个 posedge** 采样 → 窗口 10ns，裕量 ≥4ns，**无需 negedge 采样/IDELAY**。
- 引擎内部所有位处理在 2× 时钟域完成，字节流接口仍以 2× 时钟同步（与 core 同 clk 的前提见 §5 注意项）。

**方案 B：1:1 + 反相时钟转发**
- sclk 经 ODDR 反相转发（D1=0,D2=1），数据 posedge 换、negedge IOB 采样（doc/01 §5 方案）。
- 50/66MHz 可行；66MHz 裕量 ~1.6ns，需 STA 确认。

> 两方案都必须：sclk 走 ODDR（时钟级输出）；读数据走 IBUF→IOB 寄存器（不得过通用逻辑后再采样）。

## 4. 复位 / 上电行为
- rst_n 无效期间及 core 计时 tPU（150µs，core 负责）期间：**CS#=1、SCLK=0、DQ[3:0] 驱动低**（LY68/ESP datasheet 要求 SI/SO/SIO 保持低；与 ref_phy 的空闲高阻不同，真 PHY 明确驱动低更稳）。
- 首笔事务（66）前无任何 sclk 翻转。

## 5. 集成注意项
- **方案 A 的时钟前提变化**：1:2 gear 下 PHY 引擎时钟是 2×，core/封装是 1×——两者同 clk 的假设被打破。两种解法：
  a) PLL 输出 2× 给整条链路（core/封装/PHY 全在 2× 域，sclk=引擎/2）——**改动最小，推荐**；
  b) PHY 内部 SDR→1× 域桥接（复杂，不推荐）。
  → 选 a 时 `CLK_FREQ_MHZ` 语义 = 引擎频率，core 的 tPU 计时参数相应 ×2（参数已存在，实例化时传对即可）。
- 引脚约束：从 `FPGA_QSPI_PSRAM_Demo/psram_spi.xdc` 迁移（Bank34 LVCMOS33 SLEW FAST：CS#=U7, DQ=R3/V6/U6/T4, CLK=T3），补 IO 时序约束与 ram_clk 定义。

## 6. 验证要求（L3）
1. **回归零修改**：tb_l2_proto 中 psram_ref_phy → psram_phy，全部用例（init 序列/QPI/回环/协议断言）必须 PASS。
2. **引脚对拍**：同一输入序列下，psram_phy 与 psram_ref_phy 的 csn/sclk/io 波形逐拍一致（写一个对照 TB 或用 VCD diff）。
3. 模型协议断言扩展（可选但推荐）：psram_qspi_model 增加 tCPH/tCHD 检查（当前仅 tCEM）。
4. L4：Vivado 2023.1 综合，零 error；时序约束下 STA 通过；资源预估 <250 LUT / 4 IOBUF / 1 ODDR。
5. L5：上板 ILA 抓 init 4 命令 + 首笔 burst，与模型波形对照；实测 tACLK 窗口确认采样裕量。

## 7. 验收清单（Definition of Done）
- [ ] 端口/语义与 §1 完全一致，tb_l2_proto 换入后全 PASS
- [ ] 与 ref_phy 引脚波形对拍一致
- [ ] §2 时序表逐项有实现手段对应，tCHD/tCPH 由 RTL 保证（计数器）
- [ ] tCEM 看门狗（可选）→ txn_err
- [ ] xvlog 2023.1 + iverilog 双编译干净
- [ ] xdc 就位，综合 STA 通过

## 8. 108MHz 扩展可行性（2026-09-06 搜索核对）

**结论：可行，但不是"改个频率参数"，需要三层联动改动；建议作为 50MHz 首版之后的升级档。**

### 8.1 芯片侧（本地 datasheet 核实）

| 芯片 | 3.3V 频率上限 | 条件 |
|---|---|---|
| APS1604M-3SQR | **109MHz** | **wrap 模式**（MR0[6:5]≠11 或 8B/82 命令）；线性跨页 84MHz |
| LY68L6400 | **133MHz** | 不跨页（C0 切 wrap-32 后即满足）；跨页 84MHz |
| ESP-PSRAM64H | **133MHz** | 同上 |

→ 108MHz **必须放弃线性跨页突发**，改为 wrap-32。兼容做法：init 在进 QPI 后追加 **C0**（三片通吃：LY68/ESP 切 wrap-32；APS 的 C0 切到"固定 32"同样效果），**不需要** APS 私有的 B1/MR0。
→ 关键推论：wrap-32 下，只要控制器**从不发出跨 32B 对齐窗口的 burst**，wrap 行为与线性完全一致（wrap 永不触发），无需数据旋转逻辑——只需把切分边界从 BURST_BYTES 改为 32B 对齐窗口。

### 8.2 芯片类别旁证（网络核实，2026-09-06 第二轮修正）

- **[Gowin PSRAM Memory Interface HS IP](https://www.gowinsemi.com/en/support/ip_detail/15/)（官网核实）**：支持的是 **x8 八线 DDR 接口 PSRAM**（W955D8MKY-6I，Winbond 八线 PSRAM，1:2 时钟、六周期延迟、RWDS），**不是 QSPI x4 SDR**；HyperRAM 另有独立 IP。Tang Nano 9K 板载 W955D8MBYA 同为 DDR 接口类（HyperRAM 兼容）。→ **修正此前引用**：Gowin 166/200MHz 属 DDR 接口类 PHY 的成绩，与本项目 QSPI SDR 不是同一问题，不能直接作为旁证；仅证明"单端小封装 PSRAM 颗粒本身能跑到该频段"。
- **仍然成立的同类证据**：ESP32 量产 80MHz QSPI（同款 APS/LY/ESP 颗粒，QSPI SDR，最贴近）；ESP32-S3 量产 120MHz OPI（八线 SDR，采样难度类似）；商用 QSPI 控制器 ~104MHz（A.L.SE）；OpenCores QSPI 200MHz 核时钟/100MHz SPI 口。
- **直接对口的"A7 + 108MHz QSPI SDR PSRAM"turnkey 案例：未找到**——该确切组合需本项目自行证明（L2 模型 + 上板 ILA 眼图实测），可行性结论不变，但案例支撑按此降级。

### 8.3 FPGA 侧（A7-1）条件

1. **捕获相位**：108MHz 下数据眼 ≈ 9.26−4(tACLK 散布) ≈ 5.3ns，1:2 引擎拍 4.6ns 装不下 → 必须用 **MMCM 相移捕获时钟**（~+60°~90°，VCO 1080 时相位分辨率 115ps）。这正是 psram_cal_pass 训练钩子的用武之地——首版 PHY 的相移参数化设计直接复用。
2. **引擎频率**：sclk 108 → 引擎 216MHz。PHY 移位逻辑必须极简（移位+字节拼装）；core/封装 216MHz 在 -1 速度等级偏紧，需流水检查或 PHY 内部 1×↔2× 同源同步桥。
3. **MMCM**：50MHz 晶振 → VCO≈1080MHz（M=21.6，600–1200 范围内）→ 216 引擎 + 108 捕获(相移) + 108 转发，资源 1 个 MMCM 搞定。
4. **IO**：LVCMOS33 SLEW FAST + ODDR 直出（tKHKL/tCO 满足）；4 根信号等长要求提高，板级 SI 需实测（demo 板 PSRAM 走线未知，是最大不确定项）。

### 8.4 升级路径（对当前设计的影响面）

| 改动 | 位置 | 工作量 |
|---|---|---|
| init 追加 C0（wrap-32） | core 初始化状态机 +1 步 | 极小 |
| 段切分边界 32B 对齐窗口 | AXI4 封装 W_DATA 拆分逻辑 | 小 |
| 相移捕获时钟 + 参数化 | PHY（首版就按相移参数化设计） | 中 |
| 引擎 216MHz 时序收敛 | PHY/必要时 core 流水 | 中（STA 说话） |

### 8.5 频率阶梯建议

50（免训练基线）→ 66（STA 确认）→ 84（线性跨页极限，免 wrap）→ 108（wrap-32 + 相移捕获 + 训练）。每档上板用 ILA/眼图实测 tACLK 窗口后再宣称支持；datasheet 明确 >84MHz 参照 JESD84-B50 训练。
