# Release Package: `fast_80m`

双时钟域高速发布版（USB3 125 MHz + 独立 160 MHz PSRAM MMCM / 80.0 MHz QPI SCLK + 格雷码 `async_fifo` CDC），在保持保守物料参数（`TCEM_US=3`）与零额外 BRAM 占用的前提下，将实测吞吐进一步推高至 31+ MB/s 级别。

## 关键实测与综合指标（`xc7a35tcsg325-2`）

| 指标 | 实测 / 综合结果 |
| :--- | :--- |
| 顶层模块 | `psram_usb3ip_fast80_top` |
| PSRAM 时钟 / SCLK | 160 MHz / 80.0 MHz（独立 `MMCME2_ADV` + Gray `async_fifo` CDC） |
| 保守物料参数 | `TCEM_US=3`, `TCPH_NS=50`, `TCHD_NS=20`, `PAGE_BYTES=1024`, `BURST_BYTES=64` |
| 时序收敛 | `WNS = +0.210 ns`, `WHS = +0.065 ns`, `TNS = 0.000`, `THS = 0.000` |
| DRC 检查 | `0 Errors` |
| PSRAM Core+PHY 占用 | `u_core + u_phy`：`552 LUT` (46 LUTRAM), `360 FF`, `0 BRAM`（含 CDC 子系统总计 `921 LUT / 933 FF`） |
| 全片资源占用 | LUT `7,151` (34.38%), FF `6,372` (15.32%), BRAM `21` (42.00%), MMCM `2` |
| 实测写入吞吐 | **`31.44 – 32.78 MB/s`**（8 MiB + 16 MiB 连续无背压全片写） |
| 实测读取吞吐 | **`31.24 – 31.70 MB/s`**（8 MiB + 16 MiB 连续回读校验，`short=0`） |
| 上板校验结果 | 原版 8 轮 (16/16) + LUTRAM 优化版 4 轮 (8/8) × (8 MiB + 16 MiB)，**ALL PASS (0 bit 错)** |

## 目录结构

- `bit/`: `psram_usb3ip_fast80_top.bit` / `psram_usb3ip_fast80_top.bin`
- `reports/`: Vivado 2023.1.1 布局布线后 `timing_summary.rpt`、`utilization.rpt`、`utilization_hier.rpt`、`drc.rpt`
- `scripts/`: `build_psram_usb3ip_fast80.tcl`（一键重建位流）、`prog_sram_fast80.tcl`（WCH XLink `19E80DA` SRAM 烧录，带 IDCODE 防误烧校验）
- `host/`: 原生 WinUSB C# 校验工具 `PsramWinUsbTest.exe`
- `filelist.f`: 本版 RTL 与约束文件清单

## 快速上板验证

```powershell
# 1. 仅下载 SRAM（不写 QSPI Flash）
& 'C:\Xilinx\Vivado\2023.1\bin\vivado.bat' -mode batch -nojournal -nolog -source release/fast_80m/scripts/prog_sram_fast80.tcl

# 2. 原生 WinUSB 全片 8 MiB + 16 MiB 连续写/读校验（默认完成后弹 Windows 通知）
.\release\fast_80m\host\PsramWinUsbTest.exe --match '6&1266488a&0&4' --sizes 8,16 --rounds 8
```
