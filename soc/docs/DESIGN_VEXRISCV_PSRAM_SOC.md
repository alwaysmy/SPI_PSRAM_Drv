# VexRiscv RV32IMAC + 131.25 MHz PSRAM 最小参考 SoC 设计文档

**工作树 / 分支**：`.worktree/vexriscv-soc`（`feat/vexriscv-soc`）  
**目标器件**：`xc7a35tcsg325-2`（Artix-7 GTP USB3 WCH MCU 载板，SCH RevB.1）+ ESP-PSRAM64H（8 MiB）  
**核心目标**：基于解耦后的 `psram_axi4_to_native` + `psram_native_cdc`，构建运行在 `100 MHz` 的 VexRiscv RV32IMAC 软核主存参考 SoC，验证 Cache 64B 突发写回/填充、窄传输、`RV32A` 原子指令及从 PSRAM 直接取指执行，并输出可上板位流。

---

## 1. 系统架构与双时钟域规划

```text
  50 MHz (E15) ─┬─► PLLE2_BASE  ──► soc_clk   = 100.00 MHz (CPU / Xbar / BootROM / UART / AXI4 前端)
                └─► MMCME2_ADV  ──► psram_clk = 131.25 MHz + psram_rx_clk (360° 动态细相移)

                     soc_clk (100 MHz)                                         psram_clk (131.25 MHz)
┌───────────────────────────┐       ┌──────────────┐       ┌──────────────────────┐       ┌──────────────────┐       ┌─────────────────┐
│ VexRiscvPsramAxi4         │ IBus  │              ├──S0──►│ axi4_bootrom (32 KB) │       │                  │       │ Cal/ST Mux +    │
│ RV32IMAC + 4KB I$/D$ 64B  ├──────►│ rv_axi4_xbar ├──S1──►│ psram_axi4_to_native ├──────►│ psram_native_cdc ├──────►│ psram_ctrl_core │
│ LR/SC + AMO + M-mode CSR  ├──────►│ (2M x 3S)    ├──S2──►│ axi4_mmio_regs       │       │ (4路LUTRAM FIFO) │       │ + psram_phy_ddr │
└───────────────────────────┘ DBus  └──────────────┘       │ (simple_uart/Timer)  │       └──────────────────┘       └─────────────────┘
                                                           └──────────────────────┘
```

* **主频分工**：CPU 与片上外设跑在宽松的 `100.00 MHz`（`PLLE2_BASE` 独立生成，可经参数 `SOC_PLL_DIV=12` 一键降档至 `83.33 MHz`），PSRAM Core + DDR PHY 保持已验证的 `131.25 MHz` 黄金链路零改动，中间由 `psram_native_cdc` 桥接。
* **复位策略**：`both_locked = psram_mmcm_locked && soc_pll_locked` 分别经 5 级同步释放生成 `soc_rst_n` 与 `psram_rst_n`，避免双域异步 FIFO 单边热复位。

---

## 2. 地址空间映射

| 地址区间 | 大小 | 目标从机 | 属性 | 说明 |
| :--- | :--- | :--- | :--- | :--- |
| `0x0000_0000 ~ 0x0000_7FFF` | 32 KB | `S0: axi4_bootrom` | 只读（写回 `SLVERR`） | 复位向量 `0x0000_0000`，单口无复位 BRAM（`8 RAMB36`），支持 INCR/WRAP 突发 |
| `0x8000_0000 ~ 0x807F_FBFF` | 8191 KB | `S1: PSRAM (AXI4-CDC)` | Cacheable 读写/执行 | 顶 1 KB (`0x807F_FC00..0x807F_FFFF`) 为硬件校准/自测保留区，访问返回 `SLVERR`；建议链接脚本按 4 KB 对齐取上限 `0x807F_F000` |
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
| `0xF0` | `SIM_CTRL` | RW | 仿真收口寄存器（`0xCAFE_0001`=PASS，`0xDEAD_xxxx`=FAIL） |

---

## 3. CPU 核与关键模块选型

* **VexRiscv 配置**（`soc/rtl/cpu/GenPsramRv32Axi4.scala` -> `soc/rtl/cpu/VexRiscvPsramAxi4.v`）：
  * 指令集：**`RV32IMAC`**（开启 `compressedGen=true`、`MulPlugin`、`DivPlugin`、`FullBarrelShifterPlugin`、`withLrSc=true`、`withAmo=true`）；
  * 缓存：**4 KB I-Cache + 4 KB D-Cache**（1-way，**64 B Cache Line**，16-beat × 32-bit 突发），内部处理单核 `LR/SC` Reservation 与 `AMO`，不依赖外部 AXI `AxLOCK`；
  * 总线：`iBusAxi`（Read-Only AXI4）与 `dBusAxi`（Full AXI4）经 `Axi4SpecRenamer` 导出；
  * 复位：同步低有效复位（`spinal.core.SYNC` + `LOW`），`RegFilePlugin(SYNC, zeroBoot=true)`。
* **外设复用**：直接复用 `6_HDL_Designs/simple_uart` 的 `simple_uart_tx.v` / `simple_uart_rx.v`（已验证 8N1 移位器 + 3 点多数表决采样）。
* **板上引脚映射**（核对自 `SCH_XC7K35T_GTP_USB_Core_LiteRevB.1.sch_2025-10-08.pdf` P3/P12）：
  * `sys_clk` = `E15`（LVCMOS25, 50 MHz）
  * `uart_rx` = `N4`（Bank 34 LVCMOS33，接 CH32V305 Pin 4 `PC2/UART7TX` / `MCU_UART_TX`）
  * `uart_tx` = `N3`（Bank 34 LVCMOS33，接 CH32V305 Pin 5 `PC3/UART7RX` / `MCU_UART_RX`）
  * `psram` = `U7(csn)`、`T3(sclk)`、`R3/V6/U6/T4(io[3:0])`（Bank 34 LVCMOS33, `IOB TRUE`, `DRIVE 8`, `SLEW FAST`）
  * `led[0..1]` = `U10 / K18`；XDC 保留 `BITSTREAM.CONFIG.UNUSEDPIN PULLUP`。

---

## 4. 固件自检、基准测试与验证

**固件**：`soc/fw/`（`start.S`、`main.c`、`soc_hw.h`、`soc_printf.c`、`linker.ld`、`build_fw.ps1`、`bench/coremark/`、`bench/dhrystone/`；本机 `riscv-wch-elf-gcc 12.2.0` 编译，总镜像 `29,528 B` / 7,382 字，装入 32 KB BootROM；其中 CoreMark 与 Dhrystone `.bench_code` 共 `22,808 B` 按需搬运至 PSRAM `0x8001_0000` 全速执行）

1. **启动序列与交互菜单**：复位后纯寄存器轮询 `PSRAM_STATUS[0]` 等待 PSRAM 硬件初始化/360° 调相/自测完成 → 初始化 PSRAM 栈顶并搬运 `.data` / 清零 `.bss` → 开机自动执行 T1–T4 并置 `SIM_CTRL=0xCAFE0001`（兼容 ModelSim 3 秒自动验收），随后进入串口交互菜单（可用 `soc/tools/run_board_bench.py COM17 a` 一键触发）：
   - **`[1]` 快速自检（T1–T4）**：8 KB Cache 写回/驱逐/重载、字节/半字窄写、`RV32A` `lr.w`/`sc.w` + `amoadd.w`、搬运函数至 `0x8000_8100` 经 `fence.i` 在 PSRAM 取指执行；
   - **`[2]` 全空间 ~8 MiB PSRAM 压测**（`[0x8002_0000, 0x807F_F000)` = `8,060 KiB`）：P1 顺序地址-哈希写读吞吐与校验、P2 全位反码翻转写读校验、P3 65,536 点跨行/字节混合写与顶边界 `0x807F_EFFC` 校验；
   - **`[3]` EEMBC CoreMark 1.0**（`-O3 -funroll-loops`，`4,000` 次迭代，代码与栈均位于 PSRAM，采用 64-bit `mcycle`/`minstret` 计量）；
   - **`[4]` Dhrystone 2.1**（`-O3` + 源码内置 `no-inline`，`500,000` 次迭代，代码与 10 KB 全局数组均位于 PSRAM）；
   - **`[a]` 全套一键连续执行**（`[1]+[2]+[3]+[4]`）。
2. **ModelSim 全栈仿真结果**（`soc/sim/run_soc_sim.ps1`，32 KB BootROM，`100 MHz <-> 131.25 MHz`，真实 `psram_phy_ddr` + `psram_qspi_model` + 真实 UART 波形解码）：
   - T1–T4 全通过（`cycles = 0x00042F18`），串口实收 `215` 字符 `0` 帧错，PSRAM `protocol_errs = 0`。
3. **Vivado 2018.3 实现实测（`xc7a35tcsg325-2`, `vexriscv_psram_board_top`, 32 KB BootROM, `BURST_BYTES=256`, `soc_clk=100 MHz <-> psram_clk=131.25 MHz`）**：
   - **时序全部收敛**（`0 Errors / 0 Critical Warnings`，`All user specified timing constraints are met`，`No ASYNC_REG = 0`）：
     - 全局 **`WNS = +0.083 ns`**（`TNS = 0`）、**`WHS = +0.063 ns`**（`THS = 0`）、`WPWS = +2.680 ns`；
     - `soc_clk_unbuf`（100.00 MHz）**`WNS = +0.301 ns`**、`WHS = +0.063 ns`；
     - `psram_clk_unbuf`（131.25 MHz）**`WNS = +0.083 ns`**、`WHS = +0.091 ns`；
     - 跨时钟 `soc_clk -> psram_clk` `WNS = +3.882 ns`，`psram_clk -> soc_clk` `WNS = +3.857 ns`；
     - `psram_rx_clk -> psram_clk` `WNS = +1.453 ns`，PSRAM 源同步输出/输入时序均裕量充足（`WNS >= +1.827 ns`）。
   - **Routed 资源占用**：整片 **`5,891 LUT`**（Logic `5,235` + LUTRAM `656` + SRL `0`，占 35T 约 **28.3%**）/ **`4,171 FF`** / **`9 RAMB36 + 8 RAMB18`**（等效 13 块 BRAM36，占 26%）/ **`4 DSP48`**：
     - `u_cpu`（`VexRiscvPsramAxi4`）：`2,174 LUT / 1,309 FF / 1 RAMB36 + 8 RAMB18 / 4 DSP`；
     - `u_axi4_to_native`：`1,654 LUT / 1,527 FF / 0 BRAM`；
     - `u_core`：`843 LUT / 315 FF / 0 BRAM`；
     - `u_native_cdc`：`632 LUT / 301 FF / 0 BRAM`；
     - `u_phy`：`230 LUT / 164 FF / 0 BRAM`；
     - `u_mmio`（含 `simple_uart_tx/rx`）：`128 LUT / 264 FF`；
     - `u_xbar`：`104 LUT / 45 FF`；
     - `u_bootrom`（32 KB）：`21 LUT / 26 FF / 8 RAMB36`。
   - **位流产物**：`build/vexriscv_psram_prj/vexriscv_psram_prj.runs/impl_1/vexriscv_psram_board_top.bit`（`.bin` 同步生成，含 `UNUSEDPIN PULLUP`）。
   - **构建前提**：运行 Vivado 构建脚本前先执行 `soc/fw/build_fw.ps1` 生成 `soc/fw/build/bootrom.hex`。
4. **实板全套验收与跑分（`19E80DA` SRAM 烧录 + CH32V305 `COM17` / `115200 8N1`，`python soc/tools/run_board_bench.py COM17 a`，2026-12-22）**：
   - **硬件状态**：`PSRAM_STATUS=0x00000003`（上电 360° 动态调相与 256 B 自测全通过，`dbg_info=0x00`）；
   - **快速自检 T1–T4**：全部 PASS（`cycles=0x001BD49C`）；
   - **全空间 ~8 MiB PSRAM 压测**（`[0x8002_0000, 0x807F_F000)` = `8,060 KiB`，`total_errs = 0`）：
     | 测试项 | 校验结果 | 实测写带宽 | 实测读带宽 | 说明 |
     | :--- | :--- | :--- | :--- | :--- |
     | `[P1]` 顺序地址-哈希图样 | **PASS (`0` 错)** | `9.99 MB/s` | `17.77 MB/s` | 含全空间 D-Cache 驱逐与逐字回读 |
     | `[P2]` 全位反码翻转 | **PASS (`0` 错)** | `9.99 MB/s` | `17.77 MB/s` | 覆盖全部 bit `0->1` / `1->0` 翻转 |
     | `[P3]` 跨行/字节混合压测 | **PASS (`0` 错)** | — | — | 65,536 点随机+步进字/字节混写及 `0x807F_EFFC` 边界，耗时 `0.70 s` |
   - **EEMBC CoreMark 1.0**（代码与数据均在 PSRAM @ `100 MHz`，4,000 次迭代，官方 2K 性能种子 `seedcrc=0xe9f5`，`crclist=0xe714` / `crcmatrix=0x1fd7` / `crcstate=0x8e3a` / `crcfinal=0x65c5`，`Correct operation validated`）：
     - **`113.05 CoreMark`（`1.13 CoreMark/MHz`）**，耗时 `35.38 s`，`cycles = 3,538,082,976`，`instret = 1,104,346,912`，**`IPC = 0.31`**；
   - **Dhrystone 2.1**（代码与数据均在 PSRAM @ `100 MHz`，`no-inline`，500,000 次迭代，不变量全通过 `errs = 0`）：
     - **`26,567 Dhrystones/Sec` → `15.12 DMIPS`（`0.15 DMIPS/MHz`）**，耗时 `18.82 s`，`cycles = 1,882,002,088`，`instret = 275,500,034`，**`IPC = 0.14`**。
5. **性能瓶颈定量归因（后续 Stage 3 优化方向）**：
   - **为什么顺序写为 `9.99 MB/s`、Dhrystone 仅 `0.15 DMIPS/MHz`（`IPC = 0.14`）**：
     1. VexRiscv `DataCache` 采用 **Write-Through（直写）** 策略，且当前默认未开启 `withWriteAggregation`；每条 `sw`/`sb` 都会在 `dBusAxi` 上发起一笔 1-beat（4 B）AXI 写事务；
     2. 当前 `rv_axi4_xbar` 写通道为单笔阻塞状态机（等 `BVALID` 返回后才放行下一笔 `AW`），同时 `psram_axi4_to_native` 采用保守写响应（等 PSRAM PHY `wr_done` 经 CDC 返回才出 `BVALID`），单笔 4 B 写往返耗时约 `400 ns`（`4 B / 400 ns = 10.0 MB/s`，与实测 `9.99 MB/s` 精确吻合）；
     3. 顺序读则受益于 64 B Cache Line 突发填充（一次 miss 搬回 16 字，后续 15 字 1 拍命中），因此达到 `17.77 MB/s`；Dhrystone 循环内密集执行 `strcpy`/`structassign`/`Arr_2_Glob` 写操作（且 10 KB 数组超过 4 KB 1-way D-Cache），大量时间耗在直写停顿上，而计算密度更高的 CoreMark（2 KB 工作集可常驻 4 KB D-Cache）在同样条件下达到了 `1.13 CoreMark/MHz`。
   - **后续提速路线（不改动 PSRAM Core/PHY）**：
     1. 在 `rv_axi4_xbar` 写通道支持多笔在飞（配合 `psram_axi4_to_native` 已有的 4-credit 流水）或对 Cacheable PSRAM 写启用 Posted Write（写缓冲入队即提前回 `BVALID`，RAW 由 `psram_axi4_to_native` 依赖位图保证）；
     2. 在 `GenPsramRv32Axi4.scala` 中开启 `withWriteAggregation = true` 并将 I/D-Cache 扩至 8 KB 2-way（当前 35T 仅用 28.3% LUT 与 26% BRAM，余量充裕）。
