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
│ VexRiscvPsramAxi4         │ IBus  │              ├──S0──►│ axi4_bootrom (16 KB) │       │                  │       │ Cal/ST Mux +    │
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
| `0x0000_0000 ~ 0x0000_3FFF` | 16 KB | `S0: axi4_bootrom` | 只读（写回 `SLVERR`） | 复位向量 `0x0000_0000`，单口无复位 BRAM，支持 INCR/WRAP 突发 |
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

## 4. 固件自检与验证

**固件**：`soc/fw/`（`start.S`、`main.c`、`linker.ld`、`build_fw.ps1`，使用本机 `riscv-wch-elf-gcc 12.2.0` 编译，产物 `bootrom.hex` 仅 1,180 B）

1. **启动序列**：复位后纯寄存器轮询 `PSRAM_STATUS[0]` 等待 PSRAM 硬件初始化/360° 调相/自测完成 → 初始化 PSRAM 栈顶并搬运 `.data` / 清零 `.bss` → 依次执行 4 项硬件级验收：
   - **T1（8 KB Cache 写回/驱逐/重载）**：写 2× D-Cache 容量 → 读驱逐区刷出全部脏行 → 逐字回读校验；
   - **T2（字节/半字窄写）**：`sb` / `sh` 混合写 + 驱逐重载校验；
   - **T3（RV32A 原子指令）**：在 PSRAM 上执行 `lr.w`/`sc.w` 与 `amoadd.w` + 驱逐后校验落盘结果；
   - **T4（从 PSRAM 取指执行）**：将 `.psram_text` 函数搬运至 `0x8000_8000` → 驱逐 D-Cache + `fence`/`fence.i` → 跳转执行并与 BootROM 基准比对。
2. **上板交互**：上电自动跑完并打印串口报告，之后按串口任意键可随时重复执行全套测试。
3. **ModelSim 全栈仿真结果**（`soc/sim/run_soc_sim.ps1`，`100 MHz <-> 131.25 MHz`，真实 `psram_phy_ddr` + `psram_qspi_model` + 真实 UART 波形解码）：
   - T1~T4 全通过（`cycles = 0x00041002`，含 `rv_axi4_xbar` `S1` AR 寄存切片），串口实收 `215` 字符 `0` 帧错，PSRAM `protocol_errs = 0`。
4. **Vivado 2018.3 实现实测（`xc7a35tcsg325-2`, `vexriscv_psram_board_top`, `BURST_BYTES=256`, `soc_clk=100 MHz <-> psram_clk=131.25 MHz`）**：
   - **时序全部收敛**（`0 Errors / 0 Critical Warnings`，`All user specified timing constraints are met`，`No ASYNC_REG = 0`）：
     - 全局 **`WNS = +0.071 ns`**（`TNS = 0`）、**`WHS = +0.079 ns`**（`THS = 0`）、`WPWS = +2.680 ns`；
     - `soc_clk_unbuf`（100.00 MHz）`WNS = +0.071 ns`、`WHS = +0.079 ns`；
     - `psram_clk_unbuf`（131.25 MHz）`WNS = +0.223 ns`、`WHS = +0.090 ns`；
     - 跨时钟 `soc_clk -> psram_clk` `WNS = +3.871 ns`，`psram_clk -> soc_clk` `WNS = +3.551 ns`；
     - `psram_rx_clk -> psram_clk` `WNS = +1.431 ns`，PSRAM 源同步输出/输入时序均裕量充足（`WNS >= +1.827 ns`）。
   - **Routed 资源占用**：整片 **`5,908 LUT`**（Logic `5,252` + LUTRAM `656` + SRL `0`，占 35T 约 **28.4%**）/ **`4,170 FF`** / **`5 RAMB36 + 8 RAMB18`**（等效 9 块 BRAM36，占 18%）/ **`4 DSP48`**：
     - `u_cpu`（`VexRiscvPsramAxi4`）：`2,185 LUT / 1,309 FF / 1 RAMB36 + 8 RAMB18 / 4 DSP`；
     - `u_axi4_to_native`：`1,656 LUT / 1,527 FF / 0 BRAM`；
     - `u_core`：`844 LUT / 315 FF / 0 BRAM`；
     - `u_native_cdc`：`634 LUT / 301 FF / 0 BRAM`；
     - `u_phy`：`231 LUT / 164 FF / 0 BRAM`；
     - `u_mmio`（含 `simple_uart_tx/rx`）：`127 LUT / 264 FF`；
     - `u_xbar`：`104 LUT / 45 FF`；
     - `u_bootrom`：`20 LUT / 25 FF / 4 RAMB36`。
   - **位流产物**：`build/vexriscv_psram_prj/vexriscv_psram_prj.runs/impl_1/vexriscv_psram_board_top.bit`（874,168 B，`.bin` 同步生成，含 `UNUSEDPIN PULLUP`）。
   - **构建前提**：运行 Vivado 构建脚本前先执行 `soc/fw/build_fw.ps1` 生成 `soc/fw/build/bootrom.hex`。
5. **实板验收（`19E80DA` SRAM 烧录 + CH32V305 虚拟串口 `COM17` / `115200 8N1`，2026-12-22）**：
   - JTAG 烧录：`program_psram_19e80da.tcl` 烧录 `vexriscv_psram_board_top.bit`（`End of startup status: HIGH`，`PROGRAM_19E80DA_OK`）；
   - 串口链路确认：`FTDIBUS\VID_0403+PID_6010+XL19E80DB`（`COM17`）发送任意字符经 `N4 (uart_rx)` 触发复测、经 `N3 (uart_tx)` 稳定回传，连续 3 轮触发 100% 一致（每轮 215 字节，0 乱码）：
     ```text
     VexRiscv RV32IMAC + PSRAM AXI4-CDC Boot!
     PSRAM_STATUS=0x00000003
     [T1] 8KB Cache WB/Refill PASS
     [T2] Byte/Halfword Narrow PASS
     [T3] RV32A LR/SC + AMO PASS
     [T4] Execute Code From PSRAM PASS
     ALL PASS cycles=0x001BBDD4
     ```
   - `PSRAM_STATUS=0x00000003` 确认上电 360° 动态调相与 256 B 自测全部通过（`init_done=1`、`cal_pass=1`、`dbg_info=0x00`）；`cycles=0x001BBDD4`（约 `18.18 ms @ 100 MHz`，其中约 `16.4 ms` 为 `115200 bps` 同步打印耗时，实际 T1–T4 PSRAM 访存与执行耗时约 `1.8 ms`）。
