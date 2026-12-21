# 分级发布包总览（`release/`）

本项目提供两档经过实板（`xc7a35tcsg325-2` + APS6404L + `dide_usb3_ip`）全片 8 MiB + 16 MiB 连续写/读校验的独立发布包，均采用保守物料参数（`TCEM_US=3`, `TCPH_NS=50`, `TCHD_NS=20`, `PAGE_BYTES=1024`, `BURST_BYTES=64`），且共用同一套主机端协议与原生 WinUSB 校验工具 `PsramWinUsbTest.exe`。

| 发布包 | 时钟架构 / SCLK | 额外 MMCM / CDC | Core+PHY (LUT/FF) | 全片 LUT / FF / BRAM | 时序 (`WNS` / `WHS`) | 实测写 / 读吞吐 | 校验结果 |
| :--- | :--- | :---: | :---: | :--- | :--- | :--- | :---: |
| [`compact_62m5/`](compact_62m5/README.md) | 单域 125 MHz / **62.5 MHz** | 0 / 无 | 594 / 359 | 7,132 / 6,291 / 21 | `+0.794 ns` / `+0.047 ns` | `25.42–26.10` / `24.72–24.92 MB/s` | 16/16 PASS |
| [`fast_80m/`](fast_80m/README.md) | 双域 125+160 MHz / **80.0 MHz** | +1 / Gray FIFO | 552 / 360 | 7,151 / 6,372 / 21 | `+0.210 ns` / `+0.065 ns` | `31.44–32.78` / `31.24–31.70 MB/s` | ALL PASS (0 bit 错) |

详细文档见：
- 接口文档：[`../docs/INTERFACE.md`](../docs/INTERFACE.md)
- 设计文档：[`../docs/DESIGN.md`](../docs/DESIGN.md)
