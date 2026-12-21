# Release Package: `compact_62m5`

单时钟域（125 MHz `usb_clk` / 62.5 MHz QPI SCLK）低资源高性能发布版，无需额外 MMCM 与跨时钟域 FIFO，适用于逻辑/时钟资源受限或追求最简部署的场景。

## 关键实测与综合指标（`xc7a35tcsg325-2`）

| 指标 | 实测 / 综合结果 |
| :--- | :--- |
| 顶层模块 | `psram_usb3ip_top` |
| PSRAM 时钟 / SCLK | 125 MHz / 62.5 MHz（与 USB3 PIPE 同域，0 额外 MMCM） |
| 保守物料参数 | `TCEM_US=3`, `TCPH_NS=50`, `TCHD_NS=20`, `PAGE_BYTES=1024`, `BURST_BYTES=64` |
| 时序收敛 | `WNS = +0.794 ns`, `WHS = +0.047 ns`, `TNS = 0.000`, `THS = 0.000` |
| DRC 检查 | `0 Errors` |
| PSRAM Core+PHY 占用 | `u_core + u_phy`：`594 LUT` (46 LUTRAM), `359 FF`, `0 BRAM`（PSRAM 子系统总计 `857 LUT / 853 FF`） |
| 全片资源占用 | LUT `7,132` (34.29%), FF `6,291` (15.12%), BRAM `21` (42.00%), MMCM `1` (GT 内置) |
| 实测写入吞吐 | **`25.42 – 26.10 MB/s`**（8 MiB + 16 MiB 连续无背压全片写） |
| 实测读取吞吐 | **`24.72 – 24.92 MB/s`**（8 MiB + 16 MiB 连续回读校验，`short=0`） |
| 上板校验结果 | 8 轮 × (8 MiB + 16 MiB) = 192 MiB 写 + 192 MiB 读，**16/16 ALL PASS（0 bit 错）** |

## 目录结构

- `bit/`: `psram_usb3ip_top.bit` / `psram_usb3ip_top.bin`
- `reports/`: Vivado 2023.1.1 布局布线后 `timing_summary.rpt`、`utilization.rpt`、`utilization_hier.rpt`、`drc.rpt`
- `scripts/`: `build_psram_usb3ip.tcl`（一键重建位流）、`prog_sram.tcl`（WCH XLink `19E80DA` SRAM 烧录，带 IDCODE 防误烧校验）
- `host/`: 原生 WinUSB C# 校验工具 `PsramWinUsbTest.exe`
- `filelist.f`: 本版 RTL 源文件清单

## 快速上板验证

```powershell
# 1. 仅下载 SRAM（不写 QSPI Flash）
& 'C:\Xilinx\Vivado\2023.1\bin\vivado.bat' -mode batch -nojournal -nolog -source release/compact_62m5/scripts/prog_sram.tcl

# 2. 原生 WinUSB 全片 8 MiB + 16 MiB 连续写/读校验（默认完成后弹 Windows 通知）
.\release\compact_62m5\host\PsramWinUsbTest.exe --match '6&1266488a&0&4' --sizes 8,16 --rounds 8
```
