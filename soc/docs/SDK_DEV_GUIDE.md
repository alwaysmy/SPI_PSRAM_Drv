# VexRiscv RV32IMAC + PSRAM SoC 软件开发套件（SDK）使用指南

本指南用于在不重新综合 FPGA 位流的前提下，快速编写、编译、通过串口动态加载运行以及通过板载 JTAG（`BSCANE2` + OpenOCD + GDB）在线调试 RV32IMAC 裸机程序。

---

## 1. 目录结构

```text
soc/
├── docs/
│   ├── DESIGN_VEXIIRISCV_PSRAM_SOC.md # 双发射 VexiiRiscv 架构、资源与 VexRiscv 同板对比报告
│   ├── DESIGN_VEXRISCV_PSRAM_SOC.md   # VexRiscv 基线架构、时序/资源与实板跑分报告
│   ├── SDK_DEV_GUIDE.md               # 本文档：SDK、工具链、模板与调试说明
│   └── QUICKREF_CHEATSHEET.md         # 一页纸开发、烧录、回归与调试速查卡
├── sdk/
│   ├── toolchain/
│   │   ├── toolchain.ps1              # 自动定位 GCC / GDB / OpenOCD / Python
│   │   ├── README.md                  # 离线便携工具链放置说明
│   │   └── local/                     # （可选，.gitignore 忽略）本地便携工具链目录
│   ├── include/
│   │   ├── vex_soc_hal.h              # 片上 MMIO / UART / 64-bit CSR / L2 Cache / 256B DMA HAL
│   │   └── vex_soc_fmt.h              # 轻量定点格式化与算法耗时统计打印辅助
│   ├── examples/                      # 软核算法与 DMA/FMA 基准例程（一键编译并通过串口实板跑分）
│   │   ├── run_all_examples.ps1       # 一键编译并下载运行全部 6 套 27 项例程
│   │   ├── 01_dsp_suite/              # FFT-256 / FIR-64 / IIR-4xBQ / DLIA / CORDIC
│   │   ├── 02_control_suite/          # PID / FOC+SVPWM / Kalman-2D(Q16 vs f32) / LQR
│   │   ├── 03_kinematics_suite/       # 6DOF-FK / 3DOF-IK / DLS-IK / SLERP / S-Curve
│   │   ├── 04_big_ram_suite/          # FFT-64K(384KB) / Sobel-1MP(2M) / A*512(3.3M) / Radix768K(6M)
│   │   ├── 05_dma_bench/              # 4MiB FILL / 4MiB READ / 3.5MiB COPY / CPU<->DMA 缓存一致性
│   │   └── 06_fma_bench/              # 单精度真 IEEE-754 FMA 精度校验 / MatMul4x4 / Dot256 / FIR32-f32
│   └── template/                      # 可直接复制新建工程的裸机编程模板
│       ├── app_psram.ld               # 链接至 PSRAM 0x8002_0000（8,060 KiB 可用）
│       ├── start.S                    # 清零 .bss -> app_main() -> 返回 BootROM
│       ├── main.c                     # 示例应用源码
│       ├── build.ps1                  # 一键编译（生成 .elf / .bin / .dis）
│       ├── run_uart.ps1               # 一键经 COM17 [L] 下载并运行
│       └── debug_jtag.ps1             # 一键启动 FTD2XX 桥 + OpenOCD (+ 可选 GDB)
├── tools/
│   ├── uart_load.py                   # 串口 VEX1 协议二进制加载器
│   ├── ftd2xx_rbb.py                  # Windows 原生 ftd2xx.dll MPSSE -> OpenOCD 桥
│   ├── openocd_bscane2.cfg            # Artix-7 BSCANE2 (USER4=0x23) 调试配置
│   └── run_board_bench.py             # 一键触发全套 8 MiB / CoreMark / Dhrystone
└── fw/                                # 片上 32 KB BootROM 源码（含自检、跑分与 [L] 加载器）
```

---

## 2. 工具链配置

`soc/sdk/toolchain/toolchain.ps1` 自动按以下顺序查找工具链，无需手改脚本：
1. `soc/sdk/toolchain/local/riscv-gcc/bin` 与 `soc/sdk/toolchain/local/openocd/`（便携目录，不进 Git）
2. 环境变量 `$env:VEX_RISCV_GCC_BIN`、`$env:VEX_OPENOCD_EXE`
3. 本机默认安装路径（MounRiver WCH `RISC-V Embedded GCC12`、OpenOCD `0.12.0+`）与系统 `PATH`

* **目标架构参数**：默认 `-march=rv32imafc_zba_zbb_zbc_zbs -mabi=ilp32f -ffreestanding -nostdlib -nostartfiles`（硬件单精度真 IEEE-754 FMA + Bitmanip，`start.S` 启动时自动置位 `mstatus.FS`；可通过 `-Arch rv32imafc -Abi ilp32f` 或 `-Arch rv32imac -Abi ilp32` 切换对比）
* **串口脚本依赖**：`pip install pyserial`
* **JTAG 驱动**：复用 Windows 原生 `ftd2xx.dll`（与 Vivado `hw_server` 共存，**不要**用 Zadig 替换为 WinUSB/libusbK）

---

## 3. 快速上手：基于模板新建并运行一个 PSRAM 应用

```powershell
# 1. 复制模板目录为你的新工程
Copy-Item -Recurse soc/sdk/template soc/sdk/my_app
cd soc/sdk/my_app

# 2. 编译（自动生成 build/app.elf, build/app.bin, build/app.dis）
.\build.ps1

# 3. 通过串口 COM17 秒级下载到 PSRAM 0x8002_0000 并运行（无需重编位流！）
.\run_uart.ps1 -Port COM17
```

### 内存布局约定（重要）
| 地址范围 | 大小 | 用途 |
| :--- | :--- | :--- |
| `0x0000_0000 ~ 0x0000_7FFF` | 32 KB | BootROM（只读，含 `[L]` 串口加载器） |
| `0x8000_0000 ~ 0x8001_FFFF` | 128 KB | BootROM 运行期 `.data`/`.bss`/栈（`0x8000_F800`）与内置基准代码区 |
| **`0x8002_0000 ~ 0x807F_EFFF`** | **8,060 KiB** | **用户应用自由区（代码 + 数据 + 堆/栈）** |
| `0x807F_FC00 ~ 0x807F_FFFF` | 1 KB | 硬件调相/自测保留区（访问返回 `SLVERR`） |
| `0xF000_0000 ~ 0xF000_00FF` | 256 B | 片上 MMIO（UART / 64-bit 周期计数器 / LED / L2 Cache 控制与统计 / 256B DMA） |

---

## 4. 在线 JTAG 调试与 GDB 常用命令

```powershell
# 启动 FTD2XX 桥 + OpenOCD（并自动拉起 GDB 连接 :3333）
.\debug_jtag.ps1 -Serial 19E80DA -LaunchGdb
```

进入 GDB 后常用操作：
```gdb
(gdb) load                 # 通过 JTAG 直接把 ELF 下载到 PSRAM（跳过串口）
(gdb) hb app_main          # 设置硬件断点（共 2 个硬件 trigger）
(gdb) set $pc = _app_start # 设置入口 PC
(gdb) c                    # 继续运行至断点
(gdb) si / n               # 汇编单步 / C 源码单步
(gdb) info reg             # 查看全部 RV32 寄存器
(gdb) x/8wx 0x80020000     # 查看 PSRAM 内存
```
* **注意**：切换回 Vivado 烧录位流前，先退出 `debug_jtag.ps1` 释放 `19E80DA`；同理，启动 `debug_jtag.ps1` 时脚本会自动结束可能残留的 `hw_server`。

---

## 5. BootROM 串口加载协议（`VEX1`）说明

BootROM 内置的 `uart_load_and_run()`（位于 `soc/fw/main.c`，自研轻量裸机实现，非 VexRiscv 硬件扩展）协议如下：
1. 上位机发送单字节 `'L'`（`0x4C`），收到目标回传 `VEXLOAD_READY\n`；
2. 上位机小端发送 16 字节帧头：`magic(0x31584556="VEX1") | addr | size | entry`；
3. 上位机发送 `size` 字节原始二进制 payload（目标要求 `0x8002_0000 <= addr` 且 `addr + size <= 0x807F_F000`）；
4. 上位机发送 4 字节校验和（逐字节 `csum = rotl32(csum, 5) ^ byte`）；
5. 校验通过后，目标执行 `l2_flush(0)` + `fence; fence.i`，打印 `VEXLOAD_OK ...` 并跳转到 `entry` 执行；应用 `ret` 返回后打印 `VEXLOAD_RET` 并回到 BootROM 菜单。
