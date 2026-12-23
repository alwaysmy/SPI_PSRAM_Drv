# VexRiscv RV32IMAC + 64 KB L2 WB Cache + 256B DMA + 131.25 MHz PSRAM 参考 SoC 设计文档

**工作树 / 分支**：`.worktree/vexriscv-soc`（`feat/vexriscv-soc`）  
**目标器件**：`xc7a35tcsg325-2`（Artix-7 GTP USB3 WCH MCU 载板，SCH RevB.1）+ ESP-PSRAM64H（8 MiB）  
**核心目标**：基于解耦后的 `psram_axi4_to_native` + `psram_native_cdc`，构建运行在 `125 MHz`、配备 `16 KB L1 I/D-Cache + 64 KB 统一写回式 L2 Cache`、`256B 突发 AXI4 DMA`（旁路 L2 跑满 62 MB/s 物理带宽）与 `BSCANE2 (USER4)` 在线 JTAG 调试 + 串口免重编动态加载的 VexRiscv RV32IMAC 参考 SoC。

---

## 1. 系统架构与双时钟域规划

```text
  50 MHz (E15) ─┬─► PLLE2_BASE  ──► soc_clk   = 125.00 MHz (CPU / Xbar / BootROM / L2 WB / DMA / UART / AXI4 前端)
                └─► MMCME2_ADV  ──► psram_clk = 131.25 MHz + psram_rx_clk (360° 动态细相移)
  19E80DA JTAG ───► BSCANE2(USER4) ─► jtag_tck (~10 MHz) ──► RISC-V Debug Module (OpenOCD/GDB)

                     soc_clk (125 MHz)                                                                     psram_clk (131.25 MHz)
┌────────────────────────────┐       ┌──────────────┐       ┌──────────────────────────┐       ┌──────────────────┐       ┌─────────────────┐
│ VexRiscvPsramAxi4          │ IBus  │              ├──S0──►│ axi4_bootrom (32 KB)     │       │                  │       │ Cal/ST Mux +    │
│ RV32IMAC + 16KB I$/D$ 64B  ├──────►│ rv_axi4_xbar ├──S1──►│ axi4_l2_wb_cache (64 KB) ├─M0─┐  │ psram_native_cdc ├──────►│ psram_ctrl_core │
│ LR/SC + AMO + RV Debug DM  ├──────►│ (2M x 3S)    ├──S2──►│ axi4_mmio_regs (UART/L2/ │    ├─►│ (4路LUTRAM FIFO) │       │ + psram_phy_ddr │
└────────────────────────────┘ DBus  └──────────────┘       │   DMA) ─► axi4_psram_dma ├─M1─┘  └──────────────────┘       └─────────────────┘
                                                            └──────────────────────────┘  └─► axi4_psram_arb ─► psram_axi4_to_native
```

* **主频分工**：CPU 与片上外设跑在 `125.00 MHz`（`PLLE2_BASE` 独立生成，`SOC_PLL_DIV=8`，可经参数 `10/12` 一键切至 `100/83.33 MHz`），PSRAM Core + DDR PHY 保持已验证的 `131.25 MHz` 黄金链路零改动，中间由 `psram_native_cdc` 桥接。
* **复位策略**：`both_locked = psram_mmcm_locked && soc_pll_locked` 分别经 5 级同步释放生成 `soc_rst_n` 与 `psram_rst_n`，避免双域异步 FIFO 单边热复位；Debug Module 的 `ndmreset` 仅复位 CPU 核（`cpu_rst_n = soc_rst_n && !cpu_ndmreset_r`），不复位 Debug Module 与 PSRAM。

---

## 2. 地址空间映射

| 地址区间 | 大小 | 目标从机 | 属性 | 说明 |
| :--- | :--- | :--- | :--- | :--- |
| `0x0000_0000 ~ 0x0000_7FFF` | 32 KB | `S0: axi4_bootrom` | 只读（写回 `SLVERR`） | 复位向量 `0x0000_0000`，单口无复位 BRAM（`8 RAMB36`），支持 INCR/WRAP 突发 |
| `0x8000_0000 ~ 0x807F_FBFF` | 8191 KB | `S1: 64KB L2 WB -> PSRAM` | Cacheable 读写/执行 | 顶 1 KB (`0x807F_FC00..0x807F_FFFF`) 为硬件校准/自测保留区，访问返回 `SLVERR`；建议链接脚本按 4 KB 对齐取上限 `0x807F_F000` |
| `0xF000_0000 ~ 0xF000_00FF` | 256 B | `S2: axi4_mmio_regs` | Non-Cacheable IO | 由 VexRiscv `StaticMemoryTranslatorPlugin(addr[31:28]==0xF)` 直通绕过 D-Cache |
| 其余未映射空间 | — | 默认错误从机 | 错误拦截 | 干净完成握手并返回 `SLVERR`，防止总线挂死 |

### MMIO 寄存器表（基址 `0xF000_0000`）
| 偏移 | 名称 | 权限 | 位定义 |
| :--- | :--- | :--- | :--- |
| `0x00` | `UART_TXDATA` | W | `[7:0]` 写入待发送字节（写前轮询 `UART_STATUS[0]==0`） |
| `0x04` | `UART_STATUS` | R | `[0]=tx_busy`、`[1]=rx_valid`、`[2]=rx_frame_err` |
| `0x08` | `UART_RXDATA` | R | `[7:0]` 读取接收字节并自动清零 `rx_valid` |
| `0x10` | `PSRAM_STATUS` | R | `[0]=init_done`（已同步，含动态调相+自测完成）、`[1]=cal_pass`（2-FF 同步）、`[15:8]=dbg_info`（2-FF 同步） |
| `0x14` | `CYCLE_LO` | R | 64-bit `soc_clk` 自由运行周期计数器低 32 位 |
| `0x18` | `CYCLE_HI` | R | 64-bit `soc_clk` 自由运行周期计数器高 32 位 |
| `0x20` | `LED_REG` | RW | `[1:0]` 软件控制 LED 状态（`[0]` 心跳模式切换，`[1]` 故障灯） |
| `0x30` | `L2_CTRL` | W | `[0]=flush_req`（全盘回写）、`[1]=flush_inv`（配合 `[0]` 回写并失效）、`[2]=stat_clr`（清空命中统计） |
| `0x34` | `L2_STATUS` | R | `[0]=flush_busy`（刷盘/初始化忙标志） |
| `0x38` | `L2_HITS` | R | L2 Cache 命中计数（32-bit） |
| `0x3C` | `L2_MISSES` | R | L2 Cache 缺失计数（32-bit） |
| `0x40` | `L2_WB` | R | L2 Cache 脏行回写次数（32-bit） |
| `0x50` | `DMA_SRC` | RW | `[22:0]` DMA 源字节偏移（4B 对齐，PSRAM 相对地址） |
| `0x54` | `DMA_DST` | RW | `[22:0]` DMA 目的字节偏移（4B 对齐，PSRAM 相对地址） |
| `0x58` | `DMA_LEN` | RW | `[23:0]` 传输字节长度（4B 对齐，支持任意非 256B 对齐尾块） |
| `0x5C` | `DMA_FILL` | RW | `[31:0]` FILL 模式初始 32-bit 填充字 |
| `0x60` | `DMA_CTRL` | RW | `[0]=start`（写 1 触发）、`[2:1]=mode`（`0=FILL`, `1=READ_SUM`, `2=COPY`）、`[3]=fill_inc`（FILL 逐字 +1） |
| `0x64` | `DMA_STATUS` | R | `[0]=busy`、`[1]=done`、`[2]=err` |
| `0x68` | `DMA_CYCLES` | R | 本次 DMA 任务精确 `soc_clk` 周期计数（`start` 至末拍完成） |
| `0x6C` | `DMA_RESULT` | R | `READ_SUM` / `COPY` 硬件实时 32-bit XOR 校验和 |
| `0xF0` | `SIM_CTRL` | RW | 仿真收口寄存器（`0xCAFE_0001`=PASS，`0xDEAD_xxxx`=FAIL） |

---

## 3. CPU 核、64 KB L2 WB Cache 与调试架构

* **VexRiscv 配置**（`soc/rtl/cpu/GenPsramRv32Axi4.scala` -> `soc/rtl/cpu/VexRiscvPsramAxi4.v`）：
  * 指令集：**`RV32IMAFC`**（`compressedGen=true`、`MulPlugin`、`DivPlugin`、`FullBarrelShifterPlugin(earlyInjection=true)`、`withLrSc=true`、`withAmo=true`、单精度硬件 FPU `FpuPlugin(externalFpu=false, FpuParameter(withDouble=false, asyncRegFile=false, schedulerM2sPipe=true))` 含 `FpuDiv` + `FpuSqrt`）；
  * L1 缓存：**16 KB I-Cache + 16 KB D-Cache**（1-way，**64 B Cache Line**，16-beat × 32-bit 突发，静态分支预测 `STATIC` 避免 `RV32C` 压缩指令下 `DYNAMIC_TARGET` redo 跳过问题）；
  * 官方 RISC-V 调试：`CsrPlugin(withPrivilegedDebug=true, ebreakGen=true, debugTriggers=2)` + `EmbeddedRiscvJtag(withTap=false, withTunneling=true)`，顶层直连 Xilinx **`BSCANE2 #(.JTAG_CHAIN(4))`** 复用板载 `19E80DA` JTAG（不额外占 IO）；
  * 总线：`iBusAxi`（Read-Only AXI4）与 `dBusAxi`（Full AXI4，`toAxi4Shared(stageCmd=false, pendingWritesMax=7)`）经 `Axi4SpecRenamer` 导出；
  * 复位：同步低有效复位（`spinal.core.SYNC` + `LOW`），`RegFilePlugin(SYNC, zeroBoot=true)`。
* **64 KB 统一写回式 L2 Cache**（`soc/rtl/bus/axi4_l2_wb_cache.v`，1024 行 × 64 B，1-way 直接映射，`16 RAMB36 + 1 RAMB18`）：
  * 吸收 VexRiscv L1 Write-Through 的全部 4 B 零散写（配合 `rv_axi4_xbar` S1 写通道 AW+W 同拍直通，写命中仅 3 拍回 `BVALID`）；
  * 缺失填充与脏行驱逐均以 64 B（16-beat × 32-bit INCR）整行突发访问 `psram_axi4_to_native`，并将回写 `B` 响应与填充 `AR` 并发隐藏；
  * 统一缓存 IBus + DBus，天然保证自修改代码、UART 动态加载与 JTAG 写入的指令数据一致性；支持 MMIO 硬件刷盘/失效及实时命中率统计。
* **256B 突发 AXI4 DMA 与 2:1 仲裁器**（`soc/rtl/periph/axi4_psram_dma.v` + `soc/rtl/bus/axi4_psram_arb.v`，旁路 L1/L2 直连 `psram_axi4_to_native`）：
  * `FILL` 支持 4 笔 256B 突发在飞（喂满 4-credit 写流水）、`READ_SUM` 支持 2-in-flight 256B 预取读与硬件 XOR、`COPY` 内置 `512×32b`（2 KB = 8×256B，1 `RAMB18`）同步 BRAM FIFO 并发读写；
  * `axi4_psram_arb` 用 `ID` 最高位区分 `M0=L2` / `M1=DMA`，写通道内置 4-deep `W` 归属 FIFO 保序，仅占 `14 LUT / 12 FF`；DMA 旁路 Cache 时通过软件调用 `soc_l2_flush()` 保证一致性。
* **板上引脚映射**（核对自 `SCH_XC7K35T_GTP_USB_Core_LiteRevB.1.sch_2025-10-08.pdf` P3/P12）：
  * `sys_clk` = `E15`（LVCMOS25, 50 MHz）
  * `uart_rx` = `N4`（Bank 34 LVCMOS33，接 CH32V305 Pin 4 `PC2/UART7TX` / `MCU_UART_TX`）
  * `uart_tx` = `N3`（Bank 34 LVCMOS33，接 CH32V305 Pin 5 `PC3/UART7RX` / `MCU_UART_RX`）
  * `psram` = `U7(csn)`、`T3(sclk)`、`R3/V6/U6/T4(io[3:0])`（Bank 34 LVCMOS33, `IOB TRUE`, `DRIVE 8`, `SLEW FAST`）
  * `led[0..1]` = `U10 / K18`；XDC 保留 `BITSTREAM.CONFIG.UNUSEDPIN PULLUP`。

---

## 4. 固件自检、基准测试与免重编加载/调试

**BootROM 固件**：`soc/fw/`（本机 `riscv-wch-elf-gcc 12.2.0` 编译，总镜像 `30,428 B` / 7,607 字，装入 32 KB BootROM；CoreMark 与 Dhrystone `.bench_code` 共 `22,808 B` 按需搬运至 PSRAM `0x8001_0000` 全速执行）

1. **交互菜单与功能**（`COM17` / `115200 8N1`，可用 `python soc/tools/run_board_bench.py COM17 a` 一键跑完全套）：
   - `[1]` 快速自检（T1–T4：Cache 写回/驱逐/重载、窄写、`RV32A` `LR/SC + AMO`、PSRAM 取指执行）；
   - `[2]` 全空间 ~8 MiB PSRAM 压测（`[0x8002_0000, 0x807F_F000)` = `8,060 KiB`，顺序图样 + 全位反码翻转 + 65,536 点跨行/字节混测 + L2 命中统计）；
   - `[3]` EEMBC CoreMark 1.0（`-O3 -funroll-loops`，`4,000` 次迭代，代码与栈全在 PSRAM）；
   - `[4]` Dhrystone 2.1（`-O3` + `no-inline`，`500,000` 次迭代，代码与 10 KB 全局数组全在 PSRAM）；
   - `[a]` 一键连续跑完 `[1]+[2]+[3]+[4]`；
   - `[L]` 串口二进制加载器（协议：`VEX1` 魔数 + 目标地址 + 长度 + 入口 + payload + 32-bit 滚动校验和，接收后自动 `l2_flush + fence.i` 并跳转执行，结束后返回 BootROM 菜单）。
2. **ModelSim 全栈仿真结果**（`soc/sim/run_soc_sim.ps1`，`100 MHz <-> 131.25 MHz`）：
   - T1–T4 全通过（`cycles = 0x0002E3A0`，较无 L2 时的 `0x00042F18` 减少约 85K 拍），串口实收 `215` 字符 `0` 帧错，PSRAM `protocol_errs = 0`。
3. **Vivado 2018.3 实现实测（`xc7a35tcsg325-2`, `vexriscv_psram_board_top`, `RV32IMAFC FPU + 16KB L1 + 64KB L2 WB + 256B DMA + BSCANE2 Debug`）**：
   - **125 MHz 主频全收敛**（切断 `axi4_l2_wb_cache` `s_axi_wready` 对 `aw_oob` 及 `rv_axi4_xbar` `ar_dec -> arready` 组合依赖、`use_soc_r` 加 `max_fanout=32`、FPU 启用 `schedulerM2sPipe=true`、`Performance_ExplorePostRoutePhysOpt`；`0 Errors / 0 Critical Warnings`，`All user specified timing constraints are met`，`No ASYNC_REG = 0`，单轮完整构建约 `5.5 min`）：
     - 全局：**`WNS = +0.017 ns`**（`TNS = 0`）、**`WHS = +0.041 ns`**（`THS = 0`）、`WPWS = +2.680 ns`；
     - `soc_clk_unbuf`（**125.00 MHz**）：**`WNS = +0.017 ns`**、`WHS = +0.041 ns`；
     - `psram_clk_unbuf`（**131.25 MHz**）：**`WNS = +0.667 ns`**、`WHS = +0.063 ns`；
     - `jtag_tck`（10 MHz `BSCANE2`）：`WNS = +95.478 ns`、`WHS = +0.121 ns`，与 `soc_clk` 跨时钟域 100% Safe；
     - 跨时钟：`soc_clk -> psram_clk` `+3.667 ns`，`psram_clk -> soc_clk` `+3.594 ns`，`psram_rx_clk -> psram_clk` `+1.373 ns`。
   - **Routed 资源占用（125 MHz + DMA + 单精度 FPU 版）**：整片 **`9,821 LUT`**（Logic `9,116` + LUTRAM `702` + SRL `3`，占 35T 约 **47.2%**）/ **`7,556 FF`**（18.2%）/ **`32 RAMB36 + 9 RAMB18`**（等效 36.5 块 BRAM36，占 73%）/ **`7 DSP48`**（7.8%）：
     - `u_cpu`（`RV32IMAFC` + 16 KB I/D$ + RV Debug）：`4,909 LUT / 3,931 FF / 8 RAMB36 + 7 RAMB18 / 7 DSP`（其中 `FpuPlugin_fpu` 占 `2,069 LUT / 1,810 FF / 3 RAMB18 / 3 DSP`，Debug 占 `296 LUT / 413 FF / 0 BRAM`）；
     - `u_l2_cache`（64 KB 统一 WB L2）：`392 LUT / 295 FF / 16 RAMB36 + 1 RAMB18`；
     - `u_psram_dma`（256B 突发 DMA + 2 KB FIFO）：`630 LUT / 361 FF / 1 RAMB18`；
     - `u_psram_arb`（2:1 AXI4 仲裁器）：`14 LUT / 12 FF / 0 BRAM`；
     - `u_axi4_to_native`：`1,602 LUT / 1,505 FF / 0 BRAM`；
     - `u_core`：`842 LUT / 317 FF / 0 BRAM`；
     - `u_native_cdc`：`627 LUT / 299 FF / 0 BRAM`；
     - `u_phy`：`237 LUT / 164 FF / 0 BRAM`；
     - `u_mmio`：`353 LUT / 375 FF`；
     - `u_xbar`：`106 LUT / 41 FF`；
     - `u_bootrom`（32 KB）：`11 LUT / 26 FF / 8 RAMB36`。
4. **实板多阶段优化与 125 MHz 实测对比（`19E80DA` SRAM 烧录 + `COM17` 实测，2026-12-23）**：

   | 测试指标（代码+数据全在 PSRAM） | 初始版（100 MHz, 4 KB L1 WT） | L2 优化版（100 MHz, 16K L1 + 64K L2） | **125 MHz 版（16K L1 + 64K L2）** | 累计提升 |
   | :--- | :--- | :--- | :--- | :--- |
   | **EEMBC CoreMark 1.0**（4,000 iters, `-O3 -funroll-loops`） | `113.05` (`1.13/MHz`, `IPC=0.31`) | `226.22` (`2.26/MHz`, `IPC=0.62`) | **`282.78 CoreMark`** (**`2.26/MHz`**, `IPC=0.62`, `14.14 s`) | **2.50×** |
   | **Dhrystone 2.1**（500k runs, `-O3 no-inline`） | `15.12 DMIPS` (`0.15/MHz`, `IPC=0.14`) | `54.98 DMIPS` (`0.55/MHz`, `IPC=0.53`) | **`68.73 DMIPS`** (**`0.55/MHz`**, `IPC=0.53`, `4.14 s`) | **4.55×** |
   | **8 MiB 全空间顺序写 [P1/P2]**（8,060 KiB, 0 错） | `9.99 MB/s` | `13.84 MB/s` | **`15.21 MB/s`** (`L2 87.70%`) | **1.52×** |
   | **8 MiB 全空间顺序读 [P1/P2]**（8,060 KiB, 0 错） | `17.77 MB/s` | `16.85 MB/s` | **`19.45 MB/s`** | **1.09×** |
   | **全套基准总耗时**（T1–T4 + 8 MiB + CoreMark + Dhrystone） | `57.67 s` | `26.25 s` | **`21.38 s`**（全程 **0 误码**） | **2.70×** |

   * **125 MHz 下与 ESP32（同款 ESP-PSRAM64H）对比结论**：同频效率 `2.26 CoreMark/MHz` 处于经典 ESP32（Xtensa LX6 ~`2.0–2.4/MHz`）区间，PSRAM 物理带宽 `62.38 MB/s` 显著高于 ESP32 80 MHz QSPI；125 MHz 单核总分 `282.8 CoreMark` 已超越 80–120 MHz 档位 ESP32/ESP32-C3，约为 240 MHz 满频 ESP32 单核的 50–60%。
5. **125 MHz 软核算法例程实板耗时汇总（`soc/sdk/examples/`，免重编位流经 `COM17` 动态加载运行，`-O2`，全部 15/15 PASS，`L2 = 100.00%`）**：

   | 类别 | 例程 / 算法 | 精度 | 单次耗时 | 等效吞吐 / 帧率 | IPC |
   | :--- | :--- | :--- | :--- | :--- | :--- |
   | **DSP** | `FFT-256`（Radix-2 Cooley-Tukey，含比特反转） | Q15 定点 | **`473.54 µs`** | `~2.11 kFrames/s` | `0.73` |
   | **DSP** | `FIR-64`（64 阶 × 256 采样点） | Q15 定点 | **`1,470.57 µs`** | `~5.74 µs/sample` | `0.63` |
   | **DSP** | `IIR-4xBiquad`（4 级级联 × 256 采样点） | Q14/Q15 | **`276.54 µs`** | `~1.08 µs/sample` | `0.79` |
   | **DSP** | `DLIA-IQ`（正交数字锁相放大器 × 256 采样点） | Q15+CORDIC | **`612.48 µs`** | `~2.39 µs/sample` | `0.68` |
   | **DSP** | `CORDIC`（16 级 `sin/cos + atan2`） | Q15/Q32 | **`4.23 µs`** | `~236 kCalls/s` | `0.67` |
   | **控制** | `PID`（抗饱和 + 微分先行） | Q16.16 | **`0.39 µs`** | `~2.56 MHz` | `0.75` |
   | **控制** | `FOC + SVPWM`（Clarke/Park/2xPI/InvPark/SVPWM） | Q15 定点 | **`0.78 µs`** | `~1.28 MHz` | `0.60` |
   | **控制** | `Kalman-2D`（位置+速度卡尔曼滤波） | Q16.16 | **`4.40 µs`** | `~227 kHz` | `0.37` |
   | **控制** | `Kalman-2D`（同算法软件浮点对比） | soft-f32 | **`34.43 µs`** | `~29 kHz`（定点快 **7.8×**） | `0.66` |
   | **控制** | `LQR-4State`（4 状态状态反馈） | Q16.16 | **`0.64 µs`** | `~1.56 MHz` | `0.90` |
   | **运动学** | `6DOF-FK`（UR5 DH 6 关节 4×4 矩阵连乘） | soft-f32 | **`840.84 µs`** | `~1.19 kHz` | `0.67` |
   | **运动学** | `3DOF-IK`（空间 3 自由度解析逆解） | soft-f32 | **`75.10 µs`** | `~13.3 kHz` | `0.58` |
   | **运动学** | `6DOF-DLS-IK`（数值雅可比单步阻尼迭代） | soft-f32 | **`5,962.53 µs`** | `~168 Hz` | `0.67` |
   | **运动学** | `Quat-SLERP + RotMat`（四元数插值+旋转矩阵） | soft-f32 | **`65.16 µs`** | `~15.3 kHz` | `0.67` |
   | **运动学** | `S-Curve`（7 段 S 型加减速轨迹采样） | soft-f32 | **`7.89 µs`** | `~126 kHz` | `0.64` |
   | **大内存** | `FFT-64K`（65536 点 Q15 高分辨率谱分析，`384 KB`） | Q15 定点 | **`1,566.54 ms`** | `L2 66.64%` | `0.10` |
   | **大内存** | `Sobel-1MP`（1024×1024 灰度图边缘检测，`2.0 MiB`） | uint8 | **`576.44 ms`** | `L2 97.84%` | `0.71` |
   | **大内存** | `A* 512×512`（机器人栅格地图最短路径，`3.25 MiB`） | uint32/heap | **`2,193.19 ms`** | `L2 90.39%` | `0.19` |
   | **大内存** | `RadixSort-768K`（786,432×u32 4 趟排序，`6.0 MiB`） | uint32 | **`3,672.19 ms`** | `L2 88.25%` | `0.17` |
6. **256B 突发 AXI4 DMA 实板满速基准（`soc/sdk/examples/05_dma_bench`，`19E80DA` + `COM17` 动态加载实测，2026-12-23）**：

   | DMA 测试项（旁路 L2，125 MHz `soc_clk` <-> 131.25 MHz `psram_clk`） | 硬件周期数 | 耗时 | 实测带宽 | 校验结果 |
   | :--- | :--- | :--- | :--- | :--- |
   | **`DMA FILL 4 MiB`**（`inc=1`，256B 突发 4-in-flight） | `8,395,052` | `67.16 ms` | **`62.45 MB/s`**（写满物理带宽，较 CPU `15.21 MB/s` 快 **4.11×**） | **PASS** |
   | **`DMA READ 4 MiB`**（`READ_SUM`，256B 突发 2-in-flight） | `8,488,703` | `67.91 ms` | **`61.76 MB/s`**（较 CPU `19.45 MB/s` 快 **3.18×**） | **PASS**（XOR 精确一致） |
   | **`DMA COPY 3.5 MiB`**（`0x8004_0000 -> 0x803C_0000` 并发搬运） | `14,772,923` | `118.18 ms` | **`31.05 MB/s` 拷贝**（**`62.10 MB/s`** 总线总吞吐） | **PASS**（目的区复核一致） |
   | **`CPU <-> DMA` 一致性 + `4,100 B` 尾块**（`16×256 + 4 B`） | — | — | 含 `soc_l2_flush` + L1 驱逐及首/中/尾字抽检 | **PASS**（`cpu_errs = 0`） |
7. **硬件单精度 FPU（`RV32IMAFC` / `ilp32f`）实板加速比实测（`19E80DA` + `COM17` 动态加载，`-O2`，2026-12-23）**：

   | 浮点算法（代码+数据在 PSRAM @ 125 MHz） | 软浮点（`rv32imac/ilp32`） | **硬件 FPU（`rv32imafc/ilp32f`）** | 实测加速比 | 硬浮点等效频率 | 代码体积变化 |
   | :--- | :--- | :--- | :--- | :--- | :--- |
   | **`Kalman-2D f32`**（`02_control_suite`） | `34.43 µs` | **`0.96 µs`**（快于 Q16 定点 `4.42 µs` **4.6×**） | **35.86×** | **`1.04 MHz`** | `10,192 B` → `5,952 B` (-41.6%) |
   | **`6DOF-FK (DH)`**（`03_kinematics_suite`） | `840.84 µs` | **`101.41 µs`** | **8.29×** | **`9.86 kHz`** | `10,920 B` → `5,636 B` (-48.4%) |
   | **`3DOF-IK (Ana)`**（含硬件 `fsqrt.s`） | `75.10 µs` | **`4.54 µs`** | **16.54×** | **`220.3 kHz`** | 同上 |
   | **`6DOF-DLS-IK`**（数值雅可比单步） | `5,962.53 µs` | **`715.30 µs`** | **8.34×** | **`1.40 kHz`** | 同上 |
   | **`Quat-SLERP + RotMat`** | `65.16 µs` | **`6.41 µs`** | **10.17×** | **`156.0 kHz`** | 同上 |
   | **`S-Curve (7seg)`** | `7.89 µs` | **`0.62 µs`** | **12.73×** | **`1.61 MHz`** | 同上 |

   * 同期复验 `05_dma_bench` 与 BootROM T1–T4 零回归（`DMA FILL 62.45 MB/s`、`DMA READ 61.76 MB/s`、`DMA COPY 31.05 MB/s / bus 62.10 MB/s`、`cpu_errs = 0`）。

---

## 5. 免重编固件加载与 JTAG 在线调试实测指南

### 5.1 串口动态加载运行（复用 `COM17`，零位流重编）
示例工程见 `soc/fw/app_demo/`（链接至 `0x8002_0000`）：
```powershell
# 1. 编译独立 RV32IMAC 二进制（无需重综合 FPGA）
riscv-wch-elf-gcc -march=rv32imac -mabi=ilp32 -Os -ffreestanding -nostdlib -nostartfiles `
  -T soc/fw/app_demo/app_demo.ld soc/fw/app_demo/app_demo.c -o soc/fw/app_demo/build/app_demo.elf
riscv-wch-elf-objcopy -O binary soc/fw/app_demo/build/app_demo.elf soc/fw/app_demo/build/app_demo.bin

# 2. 通过 BootROM [L] 命令下载到 PSRAM 并立即执行
python soc/tools/uart_load.py COM17 soc/fw/app_demo/build/app_demo.bin --addr 0x80020000
```
实板验证输出（304 B 传输耗时 `14.4 ms`）：
```text
VEXLOAD_OK addr=0x80020000 size=304 entry=0x80020000
[APP_DEMO] Loaded dynamically into PSRAM @ 0x80020000!
[APP_DEMO] hash=0xEDAF65A8 cycles=0x000138A3
VEXLOAD_RET
```

### 5.2 复用板载 `19E80DA` JTAG + `BSCANE2 (USER4)` 在线调试（OpenOCD + GDB）
无需用 Zadig 替换 Windows FTDI 驱动（与 Vivado `hw_server` 共存，仅需在使用前关闭 Vivado 硬件目标释放 `19E80DA`）：
```powershell
# 终端 1：启动原生 ftd2xx.dll MPSSE -> remote_bitbang 桥（端口 9824）
python soc/tools/ftd2xx_rbb.py --serial 19E80DA --port 9824

# 终端 2：启动 OpenOCD 0.12.0（监听 GDB 端口 3333）
openocd -f soc/tools/openocd_bscane2.cfg

# 终端 3：使用 riscv-wch-elf-gdb 连接在线调试/下载 ELF
riscv-wch-elf-gdb -ex "target extended-remote :3333" soc/fw/app_demo/build/app_demo.elf
```
实板验收输出（全程 `1.77 s`，0 警告 0 错误）：
* 识别 Artix-7 TAP：`0x0362d093`，通过 BSCAN Tunnel `IR=0x23`（`USER4`）接入 RISC-V Debug Module；
* 识别 CPU：`XLEN=32, misa=0x40001105 (RV32IMAC)`，`Found 2 triggers`（2 硬件断点）；
* 实测 `halt` → 读 `pc=0x00000b52` / `sp=0x8000f7b0` → 读回 UART 加载的 PSRAM 代码 `0x80020000: f00007b7 4bd41141 9e3787b7 8793c422` → `mww/mdw 0x80030000 = 0xa55a1234` → `step` 单步至 `0x00000b54` → `resume` 全通。
