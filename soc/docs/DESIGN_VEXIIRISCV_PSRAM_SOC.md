# VexiiRiscv 双发射（RV32IMAFC_Zba_Zbb_Zbc_Zbs + 真 IEEE-754 FMA）PSRAM SoC 设计与实板对比报告

**工作树 / 分支**：`.worktree/vexiiriscv-soc`（`feat/vexiiriscv-soc`，独立挂起，未合入主干）  
**目标器件**：`xc7a35tcsg325-2`（Artix-7 35T 载板，板载 `19E80DA` JTAG + `COM17`）+ ESP-PSRAM64H（8 MiB @ `131.25 MHz`）  
**核心升级**：在完整保留 `64 KB 统一写回式 L2 Cache`、`256B 突发 AXI4 DMA`（62.45 MB/s）与 `BSCANE2 (USER4)` OpenOCD/GDB 在线调试链的前提下，将 CPU 核从单发射 `VexRiscv` 升级为**双发射 2-lane `VexiiRiscv`**（单精度全精度单舍入真 IEEE-754 FMA + `Zba/Zbb/Zbc/Zbs` 位操作 + 2-way Write-Back L1 + Next-Line 硬件预取 + BTB/GShare/RAS）。

---

## 1. 硬件架构与总线拓扑变更

```text
  50 MHz (E15) ─┬─► PLLE2_BASE  ──► soc_clk   = 100.00 MHz (VexiiRiscv 2-lane / Xbar / BootROM / L2 WB / DMA / MMIO)
                └─► MMCME2_ADV  ──► psram_clk = 131.25 MHz + psram_rx_clk (360° 动态细相移)
  19E80DA JTAG ───► BSCANE2(USER4) ─► jtag_tck (~10 MHz) ──► EmbeddedRiscvJtag (OpenOCD/GDB, 零改动复用)

┌─────────────────────────────────┐
│ VexiiRiscvPsramAxi4 (2-lane)    │─ iBusAxi (32b RO, 64b->32b窄化) ─► rv_axi4_xbar ─► S0: axi4_bootrom (32 KB)
│ RV32IMAFC_Zba_Zbb_Zbc_Zbs + FMA │─ dBusAxi (32b RW, WB L1 + NL)  ─►              ─► S1: axi4_l2_wb_cache (64 KB) ─► M0 ┐
│ BTB/GShare/RAS + RV Debug DM    │─ ioBusAxi (32b NC IO 直通)     ───────────────► axi4_mmio_regs (UART/L2/DMA)          ├─► axi4_psram_arb ─► psram_axi4_to_native ─► CDC ─► 131.25MHz PSRAM
└─────────────────────────────────┘                                                      └─► axi4_psram_dma (256B 突发) ─► M1 ┘
```

* **生成器**：`soc/rtl/cpu/GenPsramVexiiAxi4.scala` → `soc/rtl/cpu/VexiiRiscvPsramAxi4.v`（基于 `SpinalHDL/VexiiRiscv` `01fbca5`）。
* **缓存一致性要点**：VexiiRiscv L1 D-Cache 为 **2-way Write-Back**（原 VexRiscv 为 Write-Through），CPU 写完交由旁路 DMA 搬运前需先执行 `fence.i` 刷出 L1 脏行至 L2，再调 `soc_l2_flush(0)` 落盘至物理 PSRAM；DMA 写入后 CPU 回读前执行 `fence.i` + `soc_l2_flush(1)` + 32 KB L1 驱逐。

---

## 2. Artix-7 35T 资源与 100 MHz 时序演进（三档配置实测）

| 配置版本 | 关键微架构差异 | 整片 LUT (20,800) | FF (41,600) | BRAM36 (50) | DSP48 (90) | `soc_clk` WNS / WHS | 131.25 MHz `psram_clk` WNS |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **VexRiscv 基线（125 MHz）** | 单发射 `RV32IMAFC`，16K L1 WT + 64K L2 + DMA | `9,821` (47.2%) | `7,556` (18.2%) | `36.5` (73.0%) | `7` | `+0.017` / `+0.041 ns` (@125M) | `+0.667 ns` |
| **VexiiRiscv 满配版（100 MHz）** | 2-lane + **Late-ALU** + 16K 2-way L1 + `regFileSync=true` | `19,160` (92.1%) | `11,507` (27.7%) | `44.0` (88.0%) | `4` | `-0.559 ns` (82 pts) / `+0.064 ns` | `+0.190 ns` |
| **VexiiRiscv 异步RF版（100 MHz）** | 2-lane（关 Late-ALU）+ 8K 2-way L1 + `regFileSync=false` | `16,118` (77.5%) | `10,320` (24.8%) | `35.5` (71.0%) | `4` | `-0.966 ns` (592 pts) / `+0.064 ns` | `+0.285 ns` |
| **VexiiRiscv 同步RF收敛版（100 MHz，64B L2 基线）** | 2-lane（关 Late-ALU）+ 8K 2-way L1 + `regFileSync=true` + 64B 1-way L2 | `15,780` (75.9%) | `10,582` (25.4%) | `41.0` (82.0%) | `4` | `+0.085` / `+0.072 ns`（全收敛） | `+0.475 ns` |
| **VexiiRiscv + L2 256B 流式版（100 MHz，当前）** | 同上 CPU 核零改动 + **2-way 256B 自适应 L2（Early-Restart + 后台 Next-256B 预取 + 免 RFO）** | **`16,383`** (**78.8%**) | **`10,727`** (25.8%) | **`41.0`** (**82.0%**, 0 新增) | **`4`** | **`+0.020` / `+0.039 ns`（全收敛）** | **`+0.486 ns`** |

* **面积与时序收敛总结**：
  * 关闭 `withLateAlu`（砍掉 `late0/late1` 冗余执行管线与双份重复 Bitmanip 硬件）将整片 LUT 从 `19,160`（92.1%）压降至 **`15,780`（75.9%）**，布线拥塞彻底解除，FMA 完整复用整数乘法器仅占 `4 DSP48`；
  * 保持 `regFileSync = true`（`RamSyncMwMux` 同步读寄存器堆，读后打一拍再送入旁路网络）切断了 `Dispatch -> 异步RF -> Bypass` 的 15 级组合长路径，**100.00 MHz 与 131.25 MHz 全约束零违例一次收敛**（`WNS = +0.085 ns`, `WHS = +0.072 ns`, `TNS = 0`, `THS = 0`）。

---

## 3. `19E80DA` 实板全量跑分对比（VexRiscv @ 125 MHz vs VexiiRiscv 双发射 @ 100 MHz）

全部基准均在 `19E80DA` + `COM17` 实板运行（代码与数据全驻 PSRAM，`01`–`06` 共 6 套 27 项全部 **27/27 PASS**；`BSCANE2` OpenOCD 实测识别 `misa = 0x40001127` = `RV32IMAFBC`，2 硬件断点单步正常）：

| 测试项目（代码+数据全在 PSRAM） | VexRiscv @ **125 MHz** (`RV32IMAFC`) | VexiiRiscv 满配 @ **100 MHz** (Late-ALU) | **VexiiRiscv 收敛版 @ 100 MHz（当前）** | 收敛版相对 125M VexRiscv 加速 |
| :--- | :--- | :--- | :--- | :--- |
| **EEMBC CoreMark 1.0** | `282.78` (`2.26/MHz`, `IPC=0.62`) | `401.46` (`4.01/MHz`, `IPC=1.10`, 4k iters) | **`336.74 CoreMark`** (**`3.36/MHz`**, `IPC=0.92`, **6k iters `17.81 s` 合规**) | **+19.1%**（同频 **1.49×**） |
| **Dhrystone 2.1**（500k, `no-inline`） | `68.73 DMIPS` (`0.55/MHz`, `IPC=0.53`) | `123.19 DMIPS` (`1.23/MHz`, `IPC=1.19`) | **`108.40 DMIPS`** (**`1.08/MHz`**, `IPC=1.04`) | **+57.7%**（同频 **1.96×**） |
| **8 MiB PSRAM 顺序读 [P1/P2]** | `19.45 MB/s` | `37.66 MB/s` | **`35.05 MB/s`**（Next-Line 预取 + WB L1） | **1.80×** |
| **8 MiB PSRAM 顺序写 [P1/P2]** | `15.21 MB/s` | `17.66 MB/s` | **`17.48 MB/s`** | **1.15×** |
| **DSP `FFT-256` / `FIR-64` / `IIR-4xBQ`** | `470.6` / `1,601.6` / `276.6 µs` | `323.4` / `1,011.4` / `218.0 µs` | **`417.1` / `1,339.0` / `259.7 µs`** (`IPC 0.87–1.05`) | **1.07× ~ 1.20×** |
| **DSP `DLIA-IQ` / `CORDIC`** | `611.5` / `4.23 µs` | `471.8` / `3.35 µs` | **`499.4` / `3.39 µs`** (`IPC 1.05`) | **1.22× ~ 1.25×** |
| **控制 `PID` / `FOC+SVPWM` / `LQR`** | `0.39` / `0.78` / `0.65 µs` | `0.21` / `0.43` / `0.38 µs` | **`0.24` / `0.51` / `0.42 µs`** (`IPC 1.06–1.69`) | **1.53× ~ 1.63×** |
| **控制 `Kalman-2D Q16` / `f32`** | `4.42` / `0.96 µs` | `3.46` / `0.95 µs` | **`3.84` / `0.95 µs`** | **1.15×** / 持平（低频反超） |
| **运动学 `6DOF-FK` / `3DOF-IK`** | `101.40` / `4.54 µs` | `62.29` / `3.33 µs` | **`62.47` / `3.42 µs`** | **1.62×** / **1.33×** |
| **运动学 `DLS-IK` / `SLERP` / `S-Curve`** | `715.30` / `6.41` / `0.62 µs` | `442.78` / `3.08` / `0.38 µs` | **`443.83` / `3.22` / `0.41 µs`** | **1.51× ~ 1.99×** |
| **大内存 `FFT-64K` / `Sobel-1MP`** | `1,562.9` / `576.4 ms` | `1,617.7` / `408.2 ms` | **`1,536.9` / `590.4 ms`** | 持平 |
| **256B DMA `FILL` / `READ` / `COPY`** | `62.45` / `61.76` / `31.05 MB/s` | `62.45` / `61.76` / `31.05 MB/s` | **`62.45` / `61.76` / `31.05 MB/s`** (`bus 62.10`, `0` 错) | 零回归 |

### 真 IEEE-754 FMA 专项实测（`soc/sdk/examples/06_fma_bench/main.c`，100 MHz，4/4 PASS）
* **单舍入精度校验**：`fmadd.s(1+2⁻¹², 1+2⁻¹², -(1+2⁻¹¹))` = **`0x33800000`**（精确保留 $2^{-24}$），而分离 `fmul.s + fadd.s` 丢失低位得 `0x00000000`；
* **`MatMul4x4 FMA`**（2,000 次）：**`7.28 µs`**（`~137.4 kMatMul/s`）；
* **`Dot256-4x FMA`**（1,000 次，512 FLOPs/次）：**`8.21 µs`**（**`62.4 MFLOP/s`**, `IPC = 1.18`）；
* **`FIR32-f32 FMA`**（256 采样 × 32 阶，16,384 FLOPs/次）：**`348.82 µs`**（**`47.0 MFLOP/s`**, `IPC = 0.97`）。

---

## 4. SDK 升级与关键修复说明

* **默认工具链参数升级**：`soc/sdk/template/build.ps1` 与 `soc/sdk/examples/run_all_examples.ps1` 默认切换为 `-march=rv32imafc_zba_zbb_zbc_zbs -mabi=ilp32f`，`soc/sdk/include/vex_soc_hal.h` 默认主频更新为 `100 MHz`；
* **新增 `06_fma_bench`**：一键纳入 `run_all_examples.ps1`（现覆盖 6 套 27 项例程）；
* **修复 `soc/fw/linker.ld` `.srodata` 孤儿段**：将 `.srodata .srodata.*` 纳入 `.bench_code` 与 `.text`，修复 CoreMark 6,000 次迭代时 64-bit 常量被放置到 `_ebench_code` 之后导致 `CoreMark Exact` 打印溢出的问题（下次重编位流自动生效）。

---

## 5. L2 Cache 256 B 突发与流式流水升级实板对比（零新增 BRAM，不动 CPU 核）

在严格不修改 `VexiiRiscvPsramAxi4.v`、保持 L2 外部端口与 MMIO 寄存器协议完全兼容的前提下，仅升级 `soc/rtl/bus/axi4_l2_wb_cache.v`（并配套新增独立单元仿真 `soc/sim/tb_axi4_l2_wb_cache.v` 与 BootROM T3 `lr.w/sc.w` 标准有界重试修复）：

* **2-Way 组相联 256 B 物理行 + 4-bit 子块有效/脏位**（`128 sets × 2 ways × 256 B = 64 KB`）：Data BRAM 为 `2 × (8192 × 32b)` = `16 RAMB36`，Tag BRAM 为 `128 × 33b` = `1 RAMB18`（**整片 BRAM 保持 `41.0 / 50`，零新增**），彻底消除 64 KB 整数倍双流冲突（如 `Sobel-1MP` `src/dst` 间距 1 MiB）。
* **自适应 64 B / 256 B 读填充 + Early-Restart（边收边吐）**：内置步进顺序流检测器（`last_rd_64b + seq_streak`），随机/冷缺失仅补读 64 B 子块（避免随机访问 4× 过度预取惩罚），顺序流缺失自动切换 256 B（64-beat）满速突发并边收边吐返回 CPU。
* **后台非阻塞 Next-256B 流式预取（`pf_inflight`）**：顺序读期间自动预发下一 256 B 行 AR 并后台排入干净/无效路，预取在飞期间不阻塞 CPU 对其他 set 的命中读写，实现 CPU 循环计算与 PSRAM 传输重叠。
* **1 拍/字流式写 + 64 B 整行写免 RFO + 连续脏子块合并回写**：写命中单状态连续 1 拍/字吸收 16-beat 写突发；L1 全字节 64 B 整行写回冷缺失免 RFO；脏驱逐与 `flush` 按 `sub_dirty[3:0]` 精准合并连续脏子块为 64 B / 128 B / 192 B / 256 B 突发。

| 对比指标（`19E80DA` + `COM17`, 100 MHz CPU / 131.25 MHz PSRAM） | 优化前（64B 1-way L2 基线 `d2bf806`） | **优化后（256B 2-way 自适应流式 L2）** | 变化 |
| :--- | :--- | :--- | :--- |
| **Vivado 时序 (`soc_clk` 100M / `psram_clk` 131.25M)** | `+0.085 / +0.072 ns` \| `+0.475 ns` | **`+0.020 / +0.039 ns`** \| **`+0.486 ns`** | `TNS=0 / THS=0`，0 CritWarn |
| **Vivado 资源 (LUT / FF / BRAM36 / DSP48)** | `15,780` (75.9%) / `10,582` / `41.0` / `4` | **`16,383` (78.8%) / `10,727` / `41.0` / `4`** | **0 新增 BRAM**，LUT +2.9% |
| **8 MiB CPU 顺序读 `[P1 / P2]`** | `35.05 MB/s` | **`50.18 / 50.19 MB/s`** (`total_errs=0`) | **`+43.2%` (1.43×)** |
| **8 MiB CPU 顺序写 `[P1 / P2]`** | `17.48 MB/s` | **`18.95 / 20.01 MB/s`** (`total_errs=0`) | **`+14.5%` (1.14×)** |
| **CoreMark 1.0 (6,000 iters)** | `336.74` (`3.36/MHz`, `IPC=0.92`, `17.81 s`) | **`336.74`** (`3.36/MHz`, `IPC=0.92`, `17.81 s`) | 零回归 (`L2=99.98%`) |
| **Dhrystone 2.1 (500k)** | `108.40 DMIPS` (`1.08/MHz`, `IPC=1.04`) | **`108.40 DMIPS`** (`1.08/MHz`, `IPC=1.04`) | 零回归 (`L2=99.99%`) |
| **256B DMA `FILL / READ / COPY`** | `62.45 / 61.76 / 31.05 MB/s` | **`62.45 / 61.76 / 31.05 MB/s`** (`coh errs=0`) | 零回归 |
| **`04_big_ram_suite` — `Sobel-1MP` (2 MiB)** | `590.4 ms` | **`407.95 ms`** (`IPC=1.20`) | **`-30.9%` (1.45× 加速)** |
| **`04_big_ram_suite` — `A* 512×512` (3.3 MiB)** | `2,418.1 ms` | **`1,724.54 ms`** (`IPC=0.29`) | **`-28.7%` (1.40× 加速)** |
| **`04_big_ram_suite` — `Radix768K` (6 MiB)** | `4,556.7 ms` | **`4,648.12 ms`** (`IPC=0.14`) | 基本持平 (`+2.0%`) |
| **`04_big_ram_suite` — `FFT-64K` (384 KB)** | `1,536.9 ms` | **`2,236.81 ms`** (`IPC=0.09`) | 256B 行仅 256 个 Tag 槽（见下说明） |
| **全套 SDK 例程 (`01`–`06`)** | `27/27 PASS` | **`27/27 PASS`** (`06_fma_bench` 零回归) | 100% 通过 |

* **架构权衡说明**：
  * `Sobel-1MP`（1.45×）与 `A* 512×512`（1.40×）显著提速，8 MiB 顺序读突破 **`50.19 MB/s`**；
  * `FFT-64K` 因 256 B 物理行将总 Tag 槽数从 `1,024 × 64 B` 缩减为 `256 × 256 B`（128 sets × 2 ways，32 KB 步距多流蝶形复用冲突增多），带来局部时间上升；
  * CPU 纯顺序写受限于 VexiiRiscv L1 Write-Allocate（物理总线 1 读 + 1 写，且 `P1/P2` 循环每字计算与 L1 写回交替），实板达 **`20.01 MB/s`**；若后续需要 CPU 顺序写冲破 `45+ MB/s`，可在二期增加独立的 Non-Cacheable Write-Combining 窗口（如 `0x9000_0000`）。
