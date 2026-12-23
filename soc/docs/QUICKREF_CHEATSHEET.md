# VexRiscv RV32IMAFC + PSRAM SoC 一页纸开发与烧录速查卡

> **分支 / 工作树**：`feat/vexriscv-soc`（`.worktree/vexriscv-soc`，当前独立演进，未合入主干）  
> **板卡 / 器件**：Artix-7 `xc7a35tcsg325-2`（板载 `19E80DA` CH32V305 JTAG + `COM17`）+ 8 MiB ESP-PSRAM64H  
> **当前基线**：`125 MHz` RV32IMAFC（单精度硬 FPU + 16K L1 + 64K WB L2 + 256B DMA + BSCANE2 Debug）+ `131.25 MHz` PSRAM

---

## 1. 硬件规格与关键实测指标

| 模块 / 指标 | 参数 / 实测值 | 备注 |
| :--- | :--- | :--- |
| **时序与资源** | `WNS=+0.017 ns` / `WHS=+0.041 ns`；`9,821 LUT` (47.2%) / `7,556 FF` / `36.5 BRAM36` / `7 DSP48` | 125 MHz & 131.25 MHz 全收敛 |
| **CPU 基准** | CoreMark **`282.78`** (`2.26/MHz`)；Dhrystone **`68.73 DMIPS`** (`0.55/MHz`) | 代码与数据全驻 PSRAM |
| **DMA 带宽** | FILL **`62.45 MB/s`**；READ **`61.76 MB/s`**；COPY **`31.05 MB/s`**（总线 **`62.10 MB/s`**） | 256B 突发，旁路 L2 |
| **硬浮点加速** | `Kalman-2D f32` **`0.96 µs`** (35.9×)；`3DOF-IK` **`4.54 µs`** (16.5×)；`6DOF-FK` **`101.4 µs`** (8.3×) | `-march=rv32imafc -mabi=ilp32f` |

---

## 2. 地址映射与 MMIO 速查

| 区间 / 偏移 | 大小 / 名称 | 权限 / 用途 |
| :--- | :--- | :--- |
| `0x0000_0000 ~ 0x0000_7FFF` | 32 KB `BootROM` | 只读；含自检、跑分与 `[L]` 串口加载器 |
| `0x8000_0000 ~ 0x8001_FFFF` | 128 KB `BootROM RAM` | BootROM 运行栈（`0x8000_F800`）与内置基准区 |
| **`0x8002_0000 ~ 0x807F_EFFF`** | **8,060 KiB 用户区** | **动态加载应用代码 / 数据 / 大内存工作区** |
| `0x807F_FC00 ~ 0x807F_FFFF` | 1 KB 保留区 | 硬件调相/自测专用（CPU 访问回 `SLVERR`） |
| `0xF000_0000` (`+0x00/+04/+08`) | `UART_TX/STATUS/RX` | `115200 8N1`；`STATUS`: `[0]=tx_busy, [1]=rx_valid` |
| `0xF000_0010` (`+0x14/+18/+20`) | `PSRAM_STATUS` / `CYCLE` / `LED` | `PSRAM_STATUS[1:0]=2'b11` 为调相+自测通过 |
| `0xF000_0030` (`+0x34..40`) | `L2_CTRL/STATUS/HITS/MISSES/WB` | `CTRL`: `1`=Clean, `3`=Clean+Inv, `4`=清统计 |
| `0xF000_0050` (`+0x50..6C`) | `DMA_SRC/DST/LEN/FILL/CTRL/STAT/CYC/RES` | `CTRL`: `[0]=start, [2:1]=mode(0F/1R/2C), [3]=inc` |

---

## 3. 常用一键命令（工作目录：`.worktree/vexriscv-soc`）

### ① FPGA 位流构建与 SRAM 烧录（仅改 RTL 或 BootROM 时需要）
```powershell
# 1. 重编 BootROM 固件（仅改 soc/fw/ 时需要）
.\soc\fw\build_fw.ps1

# 2. Vivado 2018.3 完整综合+实现+位流（约 5.5 min）
vivado -mode batch -nojournal -nolog -source soc/syn/scripts/build_vexriscv_psram.tcl

# 3. 烧录 SRAM 至板载 19E80DA（在主仓根目录执行，约 15 s）
vivado -mode batch -nojournal -nolog -source syn/scripts/program_psram_19e80da.tcl `
  -tclargs ".worktree/vexriscv-soc/build/vexriscv_psram_prj/vexriscv_psram_prj.runs/impl_1/vexriscv_psram_board_top.bit"
```

### ② 免重编位流：应用开发、串口下载与全量回归（`COM17`）
```powershell
# 触发 BootROM 菜单：[1]自检 [2]8MiB压测 [3]CoreMark [4]Dhrystone [a]全套
python soc\tools\run_board_bench.py COM17 a 120

# 一键编译并实板运行全部 5 套 23 项 SDK 例程（DSP / 控制 / 运动学 / 大内存 / DMA）
.\soc\sdk\examples\run_all_examples.ps1 -Port COM17 -Arch rv32imafc -Abi ilp32f -Opt "-O2"

# 基于模板新建裸机工程 -> 编译 -> 串口秒级下载运行
Copy-Item -Recurse soc\sdk\template soc\sdk\my_app
.\soc\sdk\my_app\build.ps1
.\soc\sdk\my_app\run_uart.ps1 -Port COM17
```

### ③ 复用板载 `19E80DA` JTAG 在线调试（OpenOCD + GDB，不破坏 Vivado FTDI 驱动）
```powershell
# 一键释放 hw_server -> 启动 ftd2xx_rbb.py 桥 -> 启动 OpenOCD (:3333) 并拉起 GDB
.\soc\sdk\template\debug_jtag.ps1 -Serial 19E80DA -LaunchGdb
# GDB 常用：load | hb app_main | set $pc = _app_start | c | si | info reg | x/8wx 0x80020000
```

---

## 4. 关键避坑清单

1. **DMA 与 Cache 一致性**：DMA 旁路 L1/L2 直连物理 PSRAM——CPU 写后交给 DMA 读前调用 `soc_l2_flush(0)`；DMA 写后交给 CPU 读前调用 `soc_l2_flush(1)` 并驱逐 16 KB L1 D-Cache。
2. **JTAG 与 Vivado 互斥**：`ftd2xx_rbb.py` 与 Vivado `hw_server` 共用原生 `ftd2xx.dll`（**切勿用 Zadig 换驱动**），切换前关闭另一端释放 `19E80DA`。
3. **1-way Cache 组冲突**：大数组避免按 `16 KB / 64 KB` 整数倍对齐并行访问（可交错结构体或偏移几个 64 B Cache Line）。
4. **分支预测约束**：`RV32C` 压缩指令下 VexRiscv `IBusCachedPlugin` 必须保持 `prediction = STATIC`，避免 `DYNAMIC_TARGET` redo 错位。
