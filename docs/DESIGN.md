# SPI/QSPI PSRAM + USB3 (`dide_usb3_ip`) 架构与提速设计文档

## 1. 设计目标与硬件基线

本项目在 Artix-7 (`xc7a35tcsg325-2`) 上实现 8 MiB QPI PSRAM（APS6404L-3SQR，`ID = 0D:5D`，Bank 34 3.3V）与开源 USB 3.0 Gen1 IP（`dide_usb3_ip`，GTP 5 Gbps）之间的无背压全片连续读写桥接，解决原 XillyUSB 方案大块 DMA（>1 MiB）挂死、EP1 IN 过早 flush 短包、以及 31.25 MHz QPI 带宽受限三大瓶颈。

**目标实测平台**：
- FPGA：`xc7a35tcsg325-2`（WCH XLink JTAG `19E80DA`，IDCODE `0x0362D093`）
- USB3 设备：`VID=0x33AA, PID=0x0000`（WinUSB 实例 `6&1266488A&0&4`）
- 保守物料默认参数（全参数化，兼顾采购兼容性）：`TCEM_US=3`（3 µs，APS6404L 85°C 上限 8 µs / 105°C 上限 3 µs）、`TCPH_NS=50`、`TCHD_NS=20`、`PAGE_BYTES=1024`、`BURST_BYTES=64`。

---

## 2. 系统分层架构

```text
Host (WinUSB C# PsramWinUsbTest.exe, RAW_IO + Async Overlapped Pipeline)
  │  EP0 0xB2 (stream_active mask) / EP1 OUT & IN (32-bit) / EP3 OUT & EP2 IN (8-bit DBG)
  ▼
dide_usb3_ip (Artix-7 GTP, 125 MHz usb_clk)
  │
  ├─ [compact_62m5] 直连同域 125 MHz ────────────────────────────┐
  │                                                               │
  └─ [fast_80m] Gray 码 async_fifo (DW=32, AW=5, FWFT/Std) ──────┤
                                                                  ▼
                                                 psram_usb_bridge (64B LUTRAM 突发桥)
                                                                  │
                                                 psram_native_wrap + psram_ctrl_core
                                                                  │
                                                 psram_phy_stream (零气泡流式 QPI PHY)
                                                                  │
                                                 qspi_io (ODDR + IOB=TRUE FF, DRIVE 8 FAST)
                                                                  ▼
                                                 APS6404L QPI PSRAM (8 MiB, 62.5 / 80 MHz SCLK)
```

---

## 3. 四阶段提速演进与核心优化原理

### Phase 1：消除 USB3 端侧短包与桥路状态机简化
- **根因**：原 `EP1_IN_IDLE_LIMIT` 偏小，PSRAM 突发间隙触发 USB3 EP1 IN 提前 commit 短包（实测每 8 MiB 产生 65,548 个短 URB），导致读吞吐被压低至 `6.28 MB/s`。
- **优化**：将 `EP1_IN_IDLE_LIMIT` 调优至 `1024`（8.192 µs），同时将 `psram_usb_bridge` 精简为 4 状态无泡状态机，并将 `TCEM_US` 设为保守值 `3`。
- **效果**：读短包数由 `65,548` 降至 **`0`**，读吞吐从 `6.28 MB/s` 跃升至 `10.87 MB/s`。

### Phase 2：`qspi_io` 专用 I/O 原语与 62.5 MHz SCLK
- **优化**：在 `rtl/phy/qspi_io.v` 中引入 Artix-7 `ODDR` 输出低抖动 `psram_sclk`，所有 `csn` / `io_o` / `io_t` / `io_i` 寄存器打 `(* IOB = "TRUE" *)` 锚定到 OLOGIC/ILOGIC，`psram_usb3ip.xdc` 配置 `DRIVE 8` + `SLEW FAST`。
- **效果**：消除普通 Fabric 走线偏斜，SCLK 直接倍频至 62.5 MHz（`psram_clk = 125 MHz`，半周期驱动），写/读吞吐提升至 `19.57 / 18.60 MB/s`。

### Phase 3（`compact_62m5`）：零气泡流式 PHY + 64B LUTRAM 突发桥
- **零气泡流式 PHY（`psram_phy_stream.v`）**：
  - 取代原逐字节握手带间隙的 `psram_phy_qspi`，在 QPI 模式下每个字节严格占用 2 个 SCLK（4 个 `psram_clk`），吞吐效率达理论峰值。
  - 硬件透明处理 **1 KB 页边界回绕** 与 **`tCEM`（3 µs）强制刷新上限**：一旦剩余字节将跨页或 `CS#` 拉低时间接近 `TCEM_US`，PHY 自动在字节边界拉高 `CS#` 保持 `tCPH` 后续发新命令，无需软件或上层干预，且**不需要动态切时钟**（固定 SCLK 即可在任意频率下安全跨越 1 KB 页边界）。
  - 自动补偿 `qspi_io` 的 2 拍 IOB 往返延迟（`RX_LAT`）。
- **64B LUTRAM 突发桥（`psram_usb_bridge.v`）**：
  - 将 `BURST_BYTES` 从 32B 参数化提升至 64B，显著摊薄 QPI 读 6-cycle dummy 与 `tCPH` 固定开销。
  - `wfifo` / `rbuf` 使用 `(* ram_style = "distributed" *)` 映射为 `RAM32M` 分布式 LUTRAM（仅增约 150 LUT，0 额外 BRAM）。
- **实测结果**：单时钟域 125 MHz / 62.5 MHz SCLK 下，写 **`25.42 – 26.10 MB/s`**、读 **`24.72 – 24.92 MB/s`**，16/16 全片校验 0 错。

### Phase 4（`fast_80m`）：独立 160 MHz MMCM + 格雷码 CDC + 80 MHz SCLK
- **时钟架构**：直接从板载 50 MHz `sys_clk_bufg` 例化独立 `MMCME2_ADV`（`VCO = 800 MHz`，`DIV = 5` → `psram_clk = 160 MHz` → `SCLK = 80 MHz`），与 USB3 125 MHz PIPE 时钟完全解耦，不采用不安全的动态时钟切换。
- **跨时钟域隔离（`async_fifo.v`）**：
  - 写通路 `u_wr_fifo`（`DW=32, AW=5, FWFT=1, AFULL_MARG=4`）：`usb_clk(125M) → psram_clk(160M)`；
  - 读通路 `u_rd_fifo`（`DW=32, AW=5, FWFT=0, AFULL_MARG=4`）：`psram_clk(160M) → usb_clk(125M)`，Standard 1 拍读语义原生对接 `usb3_app_ep_in`；
  - 逐点 CDC 约束（`psram_usb3ip_fast80_cdc.tcl`）：对 Gray 指针和分布式 RAM leaf `CLK` 引脚施加 `set_max_delay -datapath_only 6.000`，对 2-FF 状态/会话同步器施加定向 `set_false_path`，实现 0 警告、0 误掩盖。
- **零丢字排空与读写屏障**：
  - 写会话关闭时，`bridge_w_open = w_open_psram || !wr_fifo_empty`，确保 `u_wr_fifo` 中最后一字落盘后再结束突发；
  - 读会话开启时，`bridge_r_open = r_open_psram && wr_fifo_empty`，确保写→读切换不抢跑；
  - 调试寄存器 `0x14`/`0x15` 经 `psram_clk` 寄存 + 2-FF 同步返回 `wocc_nz` 与 `{pushing, wrestart, wr_busy}`，主机端 `WaitWriteDrain` 毫秒级确认落盘。

---

## 4. 全阶段实测性能演进汇总（`19E80DA` 实板，含厘米级飞线）

| 阶段 / 版本 | PSRAM 时钟 / SCLK | 突发 / PHY | 写入吞吐 (MB/s) | 读取吞吐 (MB/s) | 读短包 `short` | 校验结果 |
| :--- | :---: | :--- | :---: | :---: | :---: | :---: |
| Baseline (`c6d79cf`) | 125 / 31.25 MHz | 32B / 旧 PHY | 11.28 – 11.55 | 6.28 – 6.54 | 65,548 / 131,084 | PASS |
| Phase 1 (`78a5b80`) | 125 / 31.25 MHz | 32B / `IDLE=1024` | 11.39 – 11.54 | 10.84 – 10.87 | 0 | 8/8 PASS |
| Phase 2 (`52036c7`) | 125 / 62.5 MHz | 32B / ODDR+IOB | 19.17 – 19.57 | 18.48 – 18.60 | 0 | 8/8 PASS |
| **Phase 3 (`compact_62m5`)** | **125 / 62.5 MHz** | **64B / 流式 PHY** | **25.42 – 26.10** | **24.72 – 24.92** | **0** | **16/16 PASS** |
| **Phase 4 (`fast_80m`)** | **160 / 80.0 MHz** | **64B / 流式 PHY + CDC** | **31.59 – 32.78 MB/s** | **31.24 – 31.70 MB/s** | **0** | **16/16 ALL PASS (0 bit 错)** |

---

## 5. 分级发布选型对比（`compact_62m5` vs `fast_80m`）

| 维度 | `compact_62m5`（紧凑单域版） | `fast_80m`（高速双域版） |
| :--- | :--- | :--- |
| 顶层与构建脚本 | `psram_usb3ip_top` / `build_psram_usb3ip.tcl` | `psram_usb3ip_fast80_top` / `build_psram_usb3ip_fast80.tcl` |
| PSRAM SCLK | 62.5 MHz（与 USB3 125 MHz 同域） | 80.0 MHz（独立 160 MHz MMCM + Gray CDC） |
| 额外时钟 / CDC 资源 | 0 额外 MMCM，0 异步 FIFO | +1 `MMCME2_ADV`，+2 `async_fifo` (LUTRAM) |
| PSRAM Core+PHY (`u_core+u_phy`) | `594` LUT (46 LUTRAM) / `359` FF / `0` BRAM | `552` LUT (46 LUTRAM) / `360` FF / `0` BRAM |
| PSRAM 子系统（不含 `u_usb3`） | `857` LUT / `853` FF / `0` BRAM | `921` LUT / `933` FF / `0` BRAM（含 CDC） |
| 全片 LUT / FF / BRAM (`xc7a35t`) | `7,132` (34.29%) / `6,291` (15.12%) / `21` (42%) | `7,151` (34.38%) / `6,372` (15.32%) / `21` (42%) |
| 时序收敛 (`WNS` / `WHS`) | `+0.794 ns` / `+0.047 ns` (0 DRC Errors) | `+0.210 ns` / `+0.065 ns` (0 DRC Errors) |
| 实测吞吐（写 / 读） | `25.42–26.10` / `24.72–24.92 MB/s` | `31.44–32.78 MB/s` / `31.24–31.70 MB/s` |
| 适用场景 | 时钟/MMCM 资源紧张、追求最简无 CDC 部署 | 追求更高吞吐（80 MHz 下实板厘米级飞线亦 0 误码） |

### 5.1 控制器资源压缩（P0+P1+P2 LUTRAM 与窄计数器优化）
- **`psram_ctrl_core.v`**：将 64B `wbuf`（16×32b）与 `rbuf`（4×16×8b 分体）改为 `(* ram_style = "distributed" *)` 分布式 LUTRAM（单读口地址复用 + 无复位写口，保持出口寄存），`pwcnt` 宽 32→15 bit，消除 `wlen`/`raddr`/`rlen` 重复请求寄存，`idbuf` 收缩为 2 字节（MFID+KGD）。
- **`psram_phy_stream.v`**：`tcem_cnt`/`hold_cnt`/`guard_cnt` 参数化位宽并移除死寄存器 `wait_start`。
- **实测收益（`u_core + u_phy`）**：
  - `fast_80m`：`927 LUT / 1,424 FF` → **`552 LUT / 360 FF`**（**-375 LUT / -40.5%**，**-1,064 FF / -74.7%**），且 `WNS` 从 `+0.198 ns` 改善至 `+0.210 ns`，`WHS` 从 `+0.028 ns` 改善至 `+0.065 ns`。
  - `compact_62m5`：`1,042 LUT / 1,423 FF` → **`594 LUT / 359 FF`**（**-448 LUT / -43.0%**，**-1,064 FF / -74.8%**），`WNS` 从 `+0.220 ns` 提升至 `+0.794 ns`。

---

## 6. 物理信号完整性与进一步提速说明

- 在当前开发板带数厘米逻辑分析仪飞线的条件下，80 MHz SCLK（`DRIVE 8`, `SLEW FAST`, `ODDR` + `IOB=TRUE`）已通过全片 8 MiB + 16 MiB 多轮连续回读校验（0 bit 错）。
- 如后续需要继续冲击 100–108 MHz SCLK：需拆除 PSRAM 飞线并缩短 PCB 走线，同时将 `psram_usb3ip_fast80_top.v` 中 `MMCME2_ADV` 倍频/分频参数改为 200–216 MHz，并结合 `psram_phy_stream` 的 `RX_LAT` 与可选 `IDELAYE2` 进行采样窗口标定。
