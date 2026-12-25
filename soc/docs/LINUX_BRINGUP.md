# Artix-7 35T VexiiRiscv-Linux32 + 8 MiB PSRAM Linux 启动验证报告

> **分支 / Worktree**：`exp/linux-soc` (`.worktree/linux-soc`)
> **硬件平台**：Artix-7 `xc7a35tcsg325-2`（板载 `19E80DA` JTAG + `COM17` 115200 8N1）+ 8 MiB `ESP-PSRAM64H` (`131.25 MHz`)
> **验证状态**：**PASS** — 实板 1.85 s 启动至 Linux 6.5.12 BusyBox `/bin/sh` 交互式串口控制台（`ttyS0` / `COM17`），`uname`/`cpuinfo`/`free`/`ls`/`uptime` 全部正常响应。

## 1. 架构设计与关键改造

1. **单发射 Linux-Capable CPU 核 (`VexiiRiscvLinux32Axi4`)**：
   - 由 `soc/rtl/cpu/GenPsramVexiiLinux32.scala` 生成（SpinalHDL `VexiiRiscv`）。
   - ISA：`RV32IMACB` + `Zicsr / Zicntr / Zifencei / Zihpm / Svade / Svvptc`（**去掉 FPU** 节省 ~4.5k LUT，同时保留完整 M/S/U 特权级、**Sv32 MMU**、`rdtime` 硬件计时输入与 `BSCANE2 USER4` JTAG 调试），同一份位流同时兼容 **M-mode nommu Linux** 与 **S-mode Sv32 MMU Linux (OpenSBI)**。
   - 缓存：8 KB 2-way I$ + 8 KB 2-way Write-Back D$，下游接 64 KB 2-way 256B 流式 L2 WB Cache（复用 `feat/vexiiriscv-soc` 已收敛版本）。
2. **标准 Linux 外设与同步上游 `simple_uart`**：
   - 同步上游 `simple_uart_tx.v`、`simple_uart_rx.v`、`simple_uart_stream.v`（含 64B LUTRAM TX/RX FIFO）。
   - 新增 `axi4_uart16550.v`（`0x1000_0000`）：标准 NS16550A 寄存器模型（兼容 8/32-bit 访问、IIR/IER/FCR/LCR/MCR/LSR/SCR、THRE 与 RX 中断），直连板载 UART，BootROM 与 Linux `8250/16550A` 驱动共用。
   - 新增 `axi4_clint.v`（`0x1100_0000`）：SiFive CLINT，100 MHz 分频 1 MHz `mtime`/`mtimecmp`/`msip`，同时直驱 CPU `rdtime`、`mtip`、`msip`。
   - 新增 `axi4_plic.v`（`0x0C00_0000`）：1 Hart × 2 Contexts (M/S) × 4 中断源（`src 1 = UART16550A`）。
   - 新增 `axi4_io_demux.v`：1:4 AXI4 IO 解复用器，挂载 PLIC / UART16550A / CLINT / SoC MMIO。

## 2. 地址映射（Memory Map）

| 基地址 | 大小 | 模块 | 说明 |
| :--- | :--- | :--- | :--- |
| `0x0000_0000` | 32 KB | `axi4_bootrom` | BootROM（已适配 `0x1000_0000` NS16550A，偏移 `0x37c` 含 `fence.i`） |
| `0x0C00_0000` | 4 MB | `axi4_plic` | SiFive PLIC（IRQ 1 = UART16550A） |
| `0x1000_0000` | 4 KB | `axi4_uart16550` | NS16550A UART（`115200 8N1`，64B TX/RX FIFO，`COM17`） |
| `0x1100_0000` | 64 KB | `axi4_clint` | SiFive CLINT（1 MHz `timebase-frequency`） |
| `0x8000_0000` | 8 MiB | `axi4_l2_wb_cache` + PSRAM | ESP-PSRAM64H（顶 1 KB `0x807FFC00` 为硬件保留区；DTB 通过 `mem_rsvmap` 保护顶 4 KB `0x807FF000`） |
| `0xF000_0000` | 64 KB | `axi4_mmio_regs` | SoC 状态/LED/L2 Flush & 统计/DMA 寄存器 |

## 3. Vivado 2018.3 时序与资源（`xc7a35tcsg325-2`）

构建结果：**0 Errors，0 Critical Warnings**，全时钟域收敛：

| 指标 | 本分支 (`exp/linux-soc`) | 对比基线 (`feat/vexiiriscv-soc` 双发射+FMA) | 变化 |
| :--- | :--- | :--- | :--- |
| **`soc_clk_unbuf` (100 MHz) WNS** | **`+0.625 ns`** | `+0.085 ns` | 余量 +0.540 ns |
| **`psram_clk_unbuf` (131.25 MHz) WNS** | **`+0.375 ns`** | `+0.475 ns` | 充裕收敛 |
| **全局 WHS / TNS / THS** | **`+0.036 ns` / `0` / `0`** | `+0.072 ns` / `0` / `0` | 零违例 |
| **Slice LUTs** | **`11,598 / 20,800` (55.8%)** | `16,900+` (~81%) | **节省 >5,300 LUT** |
| **Flip-Flops** | **`8,285 / 41,600` (19.9%)** | `10,582` (25.4%) | 节省 ~2,300 FF |
| **BRAM36 等效** | **`36.0 / 50` (72.0%)** (`27×36 + 18×18`) | `41.0 / 50` (82.0%) | 节省 5.0 BRAM36 |
| **DSP48E1** | **`4 / 90` (4.4%)** | `4 / 90` (4.4%) | 持平 |

模块级 LUT 分布：`u_cpu = 5,858 LUT`、`u_l2_cache = 1,075 LUT`、`u_clint = 162 LUT`、`u_io_demux = 62 LUT`。

## 4. 实板验证记录（`19E80DA` + `COM17`）

### 4.1 关键内存布局细节（8 MiB nommu）
- `linux-6.5.12-rv32nommu` 的 BusyBox (`binfmt_flat`, 552 KB) 需要 Buddy Allocator 分配一个连续 `order:8`（1 MiB 对齐）内存块。
- 若把设备树 `memory@80000000` 截短为 `< 8 MiB`，最后一个 1 MiB 块会被拆碎。采用 **完整 `0x00800000` 声明 + FDT `mem_rsvmap` 保护顶部 4 KB (`0x807FF000`, size `0x1000`) + `rdinit=/bin/sh`**，既严格避开 `USER_ADDR_LIMIT = 0x7FFC00`，又为 `/bin/sh` 保留近 4 MB 连续可用内存。

### 4.2 实板启动与交互实录（节选）

```text
[    0.000000] Linux version 6.5.12mini-rv32ima (charlesl@charlesl-linux) (riscv32-buildroot-linux-uclibc-gcc.br_real 13.2.0) #14
[    0.000000] Machine model: Artix-7 35T VexiiRiscv-Linux32 + 8MiB ESP-PSRAM64H
[    0.000000] earlycon: uart8250 at MMIO 0x10000000 (options '115200n8')
[    0.000000] Memory: 5540K/8192K available (1226K kernel code, 278K rwdata, 131K rodata, 793K init, 92K bss, 2652K reserved)
[    0.000000] plic: interrupt-controller@c000000: mapped 4 interrupts with 1 handlers for 2 contexts.
[    0.000000] clint: clint@11000000: timer running at 1000000 Hz
[    1.138651] 10000000.serial: ttyS0 at MMIO 0x10000000 (irq = 4, base_baud = 6250000) is a 16550A
[    1.854700] Run /bin/sh as init process
~ # mount -t proc proc /proc 2>/dev/null; uname -a
Linux (none) 6.5.12mini-rv32ima #14 Wed Nov 29 12:14:26 PST 2023 riscv32 GNU/Linux
~ # cat /proc/cpuinfo
processor	: 0
hart		: 0
isa		: rv32imac_zicntr_zicsr_zifencei_zihpm
mmu		: none
mvendorid	: 0x0
marchid		: 0x2e
mimpid		: 0x0
~ # free
              total        used        free      shared  buff/cache   available
Mem:           6332        1180        3956           0        1196        3516
~ # ls /
bin      init     linuxrc  opt      run      tmp
dev      lib      media    proc     sbin     usr
etc      lib32    mnt      root     sys      var
~ # uptime
 00:00:07 up 0 min,  load average: 0.00, 0.00, 0.00
```

## 5. 快速上手：打开串口交互终端

1. **直接连入当前已启动的 Linux 控制台**（按 `Ctrl+]` 退出）：
   ```powershell
   .\soc\linux\scripts\open_console.ps1
   ```
   （也可直接用任意串口工具打开 `COM17`、`115200 8N1` 无流控，按回车即出现 `~ #`。）

2. **重新通过 JTAG 加载并启动 Linux（含自动生成 DTB + 进入控制台）**：
   ```powershell
   .\soc\linux\scripts\boot_linux_jtag.ps1
   ```

3. **OpenSBI v1.5.1 + S-mode Sv32 MMU 实板硬件验证（已完成 PASS）**：
   - 使用 `soc/linux/sv32_test/build_and_test_sv32.py --board`，在不重编 FPGA 位流的情况下，直接加载标准 `opensbi-riscv32-generic-fw_dynamic.bin`（OpenSBI v1.5.1，`0x8000_0000`）+ S-mode 验证内核（`0x8008_0000`）+ Sv32 DTB（`mmu-type = "riscv,sv32"`），在 `19E80DA` 实板一次性通过全部 5 项硬件验证：
     - `T0`：OpenSBI v1.5.1 解析 FDT（`uart8250` + `clint` + `plic`）、配置 PMP 并干净降权至 S-mode，开启 `satp = 0x80080082`（Sv32 模式）；
     - `T1`：Sv32 两级 4 KiB 页表翻译与双虚拟别名（`0xC0001000` / `0xC0002000` → `0x80200000`）读写一致；
     - `T2`：改写叶页表并执行 `sfence.vma`，TLB 刷新命中新物理页；
     - `T3`：写只读页 `0xC0003000` 触发硬件 Store Page Fault（`scause = 15`，`stval = 0xC0003000`），经 `medeleg` 委托至 S-mode `stvec` 并 `sret` 恢复；
     - `T4`：通过 OpenSBI `sbi_set_timer()` 触发硬件 CLINT → S-mode 定时器中断 `STIP`（`scause = 0x80000005`）。
   - **JTAG 调试要点**：OpenSBI v1.5+ 启动时会执行 `ebreak` 探测 RISC-V Semihosting，用 OpenOCD 启动时需加上 `riscv set_ebreakm off`（已内置于 `build_and_test_sv32.py`）。
   - **用户态交叉编译模板**：见 `soc/linux/app_template/`（复用本机 `riscv-wch-elf-gcc` + `elf2flt.py`，已实板编译并运行 `/tmp/hello`，16384 素数筛 `1900/1900` `7,547 us` PASS）。
   - **后续迁往大资源 FPGA / DDR 跑完整 MMU Linux**：本里程碑已打检查点 Tag `v0.1-linux32-35t-bringup`；在更大容量内存（≥ 16–32 MiB DDR）平台上直接配 OpenSBI + `CONFIG_MMU=y` RV32 内核即可无缝启动。
