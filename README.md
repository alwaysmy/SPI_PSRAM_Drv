# SPI / QPI PSRAM Controller (`SPI_PSRAM_Drv`)

面向 Xilinx 7-Series（Artix-7 `xc7a35tcsg325-2` 实板验证）的开源 QPI PSRAM 控制器 IP，支持 **Native 流式接口** 与 **AXI4（含原生 `WRAP` 突发）从机接口**，默认搭载 **131.25 MHz 严格合规 1× DDR-SCLK PHY + 56 点 360° 上电动态 MMCM 细相移校准 + 2-slot ping-pong 双缓冲**。

在带厘米级逻辑分析仪飞线的 ESP-PSRAM64H（8 MiB，3.3V）实板上，通过开源 USB 3.0 Gen1（`dide_usb3_ip`）测试架全片回读校验（192 MiB 写 + 192 MiB 读，16/16 零误码），实测持续吞吐达到 **WR 62.22–62.38 MB/s / RD 61.45–61.74 MB/s**（PSRAM Core + PHY 仅占 **1,018 LUT / 443 FF / 0 BRAM**）。

## 系统架构（v2.2）

```mermaid
flowchart TB
    subgraph USER["用户接入层（核心 IP 任选其一，或接 USB3 测试架）"]
        direction LR
        NAT["psram_native_wrap<br/>Native 32-bit 流式封装"]
        AXI["psram_axi4_wrap<br/>AXI4 从机: INCR + WRAP 2/4/8/16<br/>窄传输对齐 + 保守 B + RAW/WAR 屏障"]
        subgraph BENCH["USB3 实板测试架（非独立 IP 本体）"]
            direction TB
            USB["dide_usb3_ip<br/>Artix-7 GTP 5Gbps, 125 MHz"]
            CDC["双 Gray 码 async_fifo<br/>u_wr_fifo / u_rd_fifo: 128x32b"]
            BRG["psram_usb_bridge<br/>2-in-flight 读预取 + 256B LUTRAM 桥"]
            USB --> CDC --> BRG
        end
    end

    subgraph CAL["顶层时钟与上电校准（psram_usb3ip_fast80_top）"]
        direction LR
        MMCM["MMCME2_ADV<br/>50MHz -> 131.25MHz psram_clk<br/>+ 动态细相移 psram_rx_clk"]
        CALFSM["56 点 360° 动态调相 + 自测 FSM<br/>仅访问保留区 0x7FFC00..0x7FFFFF"]
        CALFSM -- "PSEN / PSINCDEC" --> MMCM
    end

    subgraph CORE["PSRAM 核心控制层（psram_clk 131.25 MHz）"]
        CC["psram_ctrl_core<br/>上电初始化: 150us -> 66/99 -> 9F ID -> 35 QPI<br/>2-slot Ping-Pong 缓冲 (2W+2R LUTRAM)<br/>跨槽 2-bit RAW/WAR 保序 + 读写轮转仲裁"]
    end

    subgraph PHY["高速物理层（二选一，事务接口兼容）"]
        direction LR
        DDR["psram_phy_ddr + qspi_io_ddr<br/>1x DDR-SCLK ODDR 中心对齐 TX<br/>自动 1KB 跨页 + tCEM=5us 切分<br/>独立 psram_rx_clk IOB 采样"]
        STR["psram_phy_stream + qspi_io<br/>2x 逻辑时钟流式 PHY<br/>适用于 62.5 / 80 / 100 MHz"]
    end

    CHIP["ESP-PSRAM64H 8 MiB QPI<br/>CS# / SCLK / IO[3:0] (Bank 34 3.3V)"]

    NAT --> CC
    AXI --> CC
    BRG --> CC
    CALFSM -. "上电独占复用 -> 完成后交权" .-> CC
    CC -- "事务级接口: o_txn_* + 字节流" --> DDR
    CC -. "可选低速档" .-> STR
    MMCM -. "psram_clk / psram_rx_clk" .-> DDR
    DDR --> CHIP
    STR -.-> CHIP
```

## 目录分层（独立 IP 与 USB3 测试架解耦）

### 1. 可独立复用的 PSRAM Core IP
- `rtl/core/psram_ctrl_core.v`：参数化 2-slot ping-pong 控制器核心（精确 Hz 计时、`EN_ACCEPT_ORDER=1` 跨槽同址 RAW/WAR 保序、端口 100% 兼容）。
- `rtl/phy/psram_phy_ddr.v` + `rtl/phy/qspi_io_ddr.v`：1× 速率 DDR-SCLK 高速 PHY（ODDR 中心对齐 TX、无 `BUFGMUX` 低速初始化、自动 1 KB 页边界回绕与 `tCEM` 刷新分段、独立相移 RX 采样）。
- `rtl/phy/psram_phy_stream.v` + `rtl/phy/qspi_io.v`：2× 逻辑时钟流式 PHY（适用于 62.5 / 80 / 100 MHz 无需 RX 相移场景）。
- `SPI_PSRAM_NativePort/psram_native_wrap.v`：Native 读写流式封装。
- `SPI_PSRAM_AXI4/psram_axi4_wrap.v`：面向 32-bit 软核主存与 DMA 的 AXI4 从机封装（原生 `INCR` + `WRAP` 2/4/8/16 拍、1/2/4 B 窄传输字节通道对齐、保守 B 响应、`EN_HAZARD_BARRIER=1`、保留顶部 1 KB 保护）。
- `sim/model/psram_qspi_model.v`：行为级 QPI PSRAM 仿真模型（含 `tCEM` / `tCPH` / 跨页协议检查）。

### 2. USB3 实板测试架与示例（非独立 IP 本体）
- `rtl/usb3_ip/`、`rtl/usb/psram_usb_bridge.v`、`rtl/intf/psram_usb3ip_*.v`：基于 `dide_usb3_ip`（Artix-7 GTP 5 Gbps）的 2-in-flight 全片高速验证架与顶层。
- `tools/PsramWinUsbTest/`：Windows C# WinUSB（`RAW_IO` + Async Overlapped）高速吞吐与全片校验上位机。
- `release/`：各速度档位已收敛的参考 bitstream 与 Vivado 报告归档（`compact_62m5` / `fast_80m` / `fast_100m` / `fast_133m` / `fast_131m_b256`）。
- `archive/legacy_usb3/`：早期迁移阶段历史脚本归档。

## 各档位实测指标对比（`xc7a35tcsg325-2` + ESP-PSRAM64H 含飞线）

| 档位 / 发布目录 | SCLK / 架构 | Core+PHY 资源 (LUT / FF / BRAM) | WNS / WHS | 实测写入 (MB/s) | 实测读取 (MB/s) | 校验 |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| `release/compact_62m5` | 62.5 MHz 单域 2× PHY (64 B) | 594 / 359 / 0 | +0.794 / +0.047 ns | 25.42–26.10 | 24.72–24.92 | 16/16 PASS |
| `release/fast_80m` | 80.0 MHz 2× PHY + CDC (64 B) | 552 / 360 / 0 | +0.210 / +0.065 ns | 31.44–32.78 | 31.24–31.70 | 16/16 PASS |
| `release/fast_100m` | 100.0 MHz 流水化 2× PHY (64 B) | 537 / 361 / 0 | +0.139 / +0.043 ns | 38.47–40.48 | 38.46–39.25 | 16/16 PASS |
| `release/fast_133m` | 133.33 MHz 1× DDR 静态 135° (64 B) | 537 / 359 / 0 | +0.064 / +0.063 ns | 48.50–49.78 | 46.64–47.39 | 16/16 PASS |
| `v2.1 fast_131m_cal` | 131.25 MHz 1× DDR 动态调相 (64 B) | 700 / 362 / 0 | +0.600 / +0.036 ns | 44.94–49.02 | 45.72–46.65 | 16/16 PASS |
| **`release/fast_131m_b256`（默认）** | **131.25 MHz 动态调相 + 2-slot 256 B** | **1,018 / 443 / 0** | **+0.219 / +0.059 ns** | **62.22–62.38** | **61.45–61.74** | **16/16 PASS** |

> 注：以上吞吐均为 8 轮 `8 MiB + 16 MiB`（192 MiB 写 + 192 MiB 读，绕过顶部 1 KB 校准/自测保留区 `[0x7FFC00, 0x800000)`）端到端实测结果，`short=0`，`DRC_ERR=0`。详见 [`CHANGELOG.md`](CHANGELOG.md)。

## 快速开始

### 1. ModelSim 一键全量仿真回归（8 套 Testbench）
```powershell
pwsh -File sim/run_modelsim.ps1
```
覆盖：`tb_l3_axi4`（含全套 `WRAP` 2/4/8/16 拍与非法突发拦截）、`tb_l3_axi4_zerostrb`、`tb_axi4_p0_regression`（并发 INCR/WRAP RAW/WAR）、`tb_l1_core`、`tb_usb_bridge_host`、`tb_fast80_cdc`、`tb_phy_ddr`、`tb_scheme_b_perf`（方案 B 吞吐与双槽 RAW）。

### 2. Vivado 2018.3 构建与 SRAM 实板验证
```powershell
# 构建默认 131.25 MHz 方案 B（内置 WNS<0 / WHS<0 / DRC_ERR>0 失败即退出门禁）
& "C:\Xilinx\Vivado\2018.3\bin\vivado.bat" -mode batch -nojournal -nolog -source syn/scripts/build_psram_usb3ip_exp.tcl -tclargs fast_131m_b256 131 21.000 8.000 0 1 1 1 135.000 8.000 131250000

# 仅烧录 SRAM（安全隔离目标板 19E80DA，不触碰 QSPI Flash）
& "C:\Xilinx\Vivado\2018.3\bin\vivado.bat" -mode batch -nojournal -nolog -source syn/scripts/program_psram_19e80da.tcl -tclargs "release/fast_131m_b256/bit/psram_usb3ip_fast131m_b256_top.bit"

# WinUSB 全片吞吐与零误码校验
& "tools\PsramWinUsbTest\bin\Release\net10.0\PsramWinUsbTest.exe" --match '6&1266488a&0&4' --sizes 8,16 --rounds 8 --no-popup
```

## 文档索引
- [`CHANGELOG.md`](CHANGELOG.md)：各版本变更原因、实板/仿真数据与分模块资源分解。
- [`docs/DESIGN.md`](docs/DESIGN.md)：从 31.25 MHz 到 131.25 MHz 62+ MB/s 的架构演进与时序收敛说明。
- [`doc/06_native接口使用说明.md`](doc/06_native接口使用说明.md)：Native 端口参数与时序说明。
- [`doc/07_AXI4接口使用说明.md`](doc/07_AXI4接口使用说明.md)：AXI4 软核主存接口（`INCR`/`WRAP`/窄传输/RAW-WAR 屏障）说明。

## 路线图（Roadmap）
- [x] 131.25 MHz 严格合规默认档 + 133.33 MHz 可选参数 + 56 点上电动态调相
- [x] Core 2-slot ping-pong 双缓冲 + 256 B 长突发 + USB Bridge 2-in-flight 预取（突破 60 MB/s）
- [x] AXI4 原生 `WRAP`（2/4/8/16 拍）、窄传输字节车道对齐、保守 B 响应与跨层 RAW/WAR 屏障
- [x] ModelSim 8 套件一键自动化回归 + Vivado 时序/DRC 硬门禁
- [x] **去飞线实板复测**：移除飞线后复测 `fast_131m_b256`（16/16 ALL PASS，WR 峰值 `62.38 MB/s` / RD 峰值 `61.74 MB/s`），眼宽 `cal_win` 由 `30/56 (192.9°)` 扩至 `33/56 (212.1°)`（+408 ps），中心 `ctr` 自动从 `7` 前移至 `5`（-272 ps 寄生延迟）
- [x] **QSPI Flash 固化 + 5 小时烤机长测（2026-12-22）**：`fast_131m_b256` 固化至板载 `w25q128bv` 自启动，连续跑满 18,000 s（690 Batch / 17,250 轮，累计 **404.3 GiB 写 + 404.3 GiB 读校验**，总流量 **808.6 GiB**），**0 误码 / `short=0`**，WR 均速 `59.91 MB/s`（峰 `62.39 MB/s`）、RD 均速 `61.54 MB/s`（峰 `61.76 MB/s`），眼宽全程稳定在 `33/56 (212.1°)` / `ctr=5`
- [ ] **VexRiscv 软核主存实板案例**（`RV32IMAC` / `RV32GC` + `psram_axi4_wrap` 原生 `WRAP` 实板验证与基准测试）
- [ ] **跨 FPGA 移植接口抽离**（将 56 点动态调相 FSM 抽成独立通用 `phase_req/dir/done` 模块，便于移植至非 Xilinx 平台；不做动态变频）
- [ ] **全 1-bit SPI 兼容模式**（非 QPI 器件/低引脚场景）：待按需排期
- [ ] **SPI 长写 / 自动 `tCEM` 连续流式续写**：当前 256 B 分段已达 62+ MB/s，列入后续优化项
- [x] **开源发布合规收口**：已添加根目录 [`LICENSE`](LICENSE)（`MITNC-1.0`）

## 开源许可与第三方说明
- 本项目采用 **[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)**（`SPDX-License-Identifier: LicenseRef-MITNC-1.0`）。
- `ref/` 目录下的第三方开源仓库仅用于早期方案调研与离线对照，**未编入本项目的综合网表与仿真构建**。
- USB3 测试架复用自 `dide_usb3_ip`（仅作为实板高速验证平台，与 PSRAM Core IP 解耦）。
