# SoC 工程与文档索引

本仓库在 Artix-7 `xc7a35tcsg325-2` + 8 MiB `ESP-PSRAM64H` (`131.25 MHz`) 平台上维护多个独立演进的软核 SoC 分支（通过 Git worktree 严格隔离，互不污染）：

## 分支与工程归类

| 分支 | 推荐 Worktree | 定位与 CPU 核 | 主频 / PSRAM | 典型资源 (35T) | 核心文档 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `feat/vexriscv-soc` | `.worktree/vexriscv-soc` | 经典单发射 VexRiscv RV32IMAFC 裸机 SoC | 125 MHz / 131.25 MHz | ~10.2k LUT | [DESIGN_VEXRISCV_PSRAM_SOC.md](DESIGN_VEXRISCV_PSRAM_SOC.md) |
| `feat/vexiiriscv-soc` | `.worktree/vexiiriscv-soc` | 高性能双发射 VexiiRiscv RV32IMAFC_B + 真 FMA + 2-way 256B L2 | 100 MHz / 131.25 MHz | 16.9k LUT / 41 BRAM | [DESIGN_VEXIIRISCV_PSRAM_SOC.md](DESIGN_VEXIIRISCV_PSRAM_SOC.md) |
| **`exp/linux-soc`** | **`.worktree/linux-soc`** | **Linux 验证版单发射 VexiiRiscv RV32IMACB + Sv32 MMU + CLINT/PLIC/16550A（Tag `v0.1-linux32-35t-bringup`）** | **100 MHz / 131.25 MHz** | **11.6k LUT / 36 BRAM** | **[LINUX_BRINGUP.md](LINUX_BRINGUP.md)** |

## 文档目录

- [LINUX_BRINGUP.md](LINUX_BRINGUP.md)：Linux 6.5.12 实板启动验证报告、地址映射、Vivado 资源/时序与串口交互指南（`exp/linux-soc`）。
- [DESIGN_VEXIIRISCV_PSRAM_SOC.md](DESIGN_VEXIIRISCV_PSRAM_SOC.md)：双发射 VexiiRiscv + 256B 流式 L2 Cache 架构设计与实板跑分基线。
- [DESIGN_VEXRISCV_PSRAM_SOC.md](DESIGN_VEXRISCV_PSRAM_SOC.md)：经典单发射 VexRiscv SoC 架构与 PSRAM 控制器集成说明。
- [SDK_DEV_GUIDE.md](SDK_DEV_GUIDE.md)：裸机 C SDK 工程结构、链接脚本与 UART 加载流程。
- [QUICKREF_CHEATSHEET.md](QUICKREF_CHEATSHEET.md)：常用烧录、串口、JTAG/OpenOCD 速查表。

## 目录结构约定（`exp/linux-soc`）

```text
soc/
├── docs/              # 架构文档、Bring-up 报告与索引
├── rtl/
│   ├── cpu/           # CPU 核与 SpinalHDL 生成脚本 (GenPsramVexiiLinux32.scala / VexiiRiscvLinux32Axi4.v)
│   ├── bus/           # AXI4 互联、2-way 256B L2 WB Cache、1:4 IO Demux (axi4_io_demux.v)
│   └── periph/        # 标准 Linux 外设 (axi4_clint.v / axi4_plic.v / axi4_uart16550.v / simple_uart_stream.v)
├── linux/
│   ├── dts/           # 设备树源码 (vexii_psram_35t.dts)
│   ├── configs/       # 内核/RootFS 配置预留目录
│   └── scripts/       # 纯 Python DTB 编译器 (mkdtb.py)、JTAG 启动与串口终端脚本
├── fw/                # 32 KB BootROM（已适配 NS16550A 0x1000_0000）
├── sdk/               # 裸机例程与公共库
├── syn/               # Vivado 2018.3 构建脚本与约束
└── tools/             # 板级工具 (ftd2xx_rbb.py / openocd_bscane2.cfg / uart_load.py)
```
