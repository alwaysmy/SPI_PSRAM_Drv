# SPI/QSPI PSRAM + USB3 (`dide_usb3_ip`) 接口文档

本文档定义 `SPI_PSRAM_Drv`（Artix-7 GTP + `dide_usb3_ip` 分支）的完整硬件引脚、USB3 端点与控制协议、调试寄存器映射、内部 RTL 桥接/PHY 接口契约以及原生 WinUSB 主机工具命令行接口，适用于 **`compact_62m5`**（125 MHz 单时钟域 / 62.5 MHz SCLK）与 **`fast_80m`**（125 MHz USB3 + 160 MHz PSRAM / 80 MHz SCLK）两套发布版。

---

## 1. 顶层模块与硬件引脚接口

### 1.1 顶层模块列表

| 发布版 | 顶层模块 | 源码路径 | USB3 时钟 | PSRAM 域时钟 | SCLK 频率 | 额外 MMCM |
| :--- | :--- | :--- | :---: | :---: | :---: | :---: |
| **`compact_62m5`** | `psram_usb3ip_top` | `rtl/intf/psram_usb3ip_top.v` | 125 MHz (`usb_clk`) | 125 MHz (`usb_clk`) | 62.5 MHz | 0 |
| **`fast_80m`** | `psram_usb3ip_fast80_top` | `rtl/intf/psram_usb3ip_fast80_top.v` | 125 MHz (`usb_clk`) | 160 MHz (`psram_clk`) | 80.0 MHz | 1 (`MMCME2_ADV`) |

### 1.2 顶层可配置参数（编译期，保守物料默认值）

| 参数名 | 默认值 | 单位 | 说明 |
| :--- | :---: | :---: | :--- |
| `INIT_US` | `150` | us | APS6404L / 兼容 PSRAM 上电等待时间（`>= 150 us`） |
| `FORCE_SLOW` | `0` | - | `0`: 全速 QPI 模式（`SCLK = F_psram / 2`）；`1`: 降频调试模式 |
| `BURST_BYTES` | `64` | Byte | `psram_usb_bridge` 单次传输突发字节数（须为 4 的倍数；推荐 64 B） |
| `TCEM_US` | `3` | us | 单次 CS# 拉低最大时间 `tCEM` 硬件切分预算（保守默认 3 us，兼容宽温/多源物料，APS6404L 商业级 8 us / 工业级 3~4 us） |
| `TCPH_NS` | `50` | ns | 两次 CS# 之间的最小高电平恢复时间 `tCPH`（保守默认 50 ns，APS6404L 最小 18 ns） |
| `TCHD_NS` | `20` | ns | CS# 拉高前最后一个 SCLK 沿后的保持时间 `tCHD`（保守默认 20 ns） |
| `PAGE_BYTES` | `1024` | Byte | PSRAM 页边界自动切分粒度（1 KB，支持跨页地址自动拆分为多段 CS# 事务） |

### 1.3 FPGA 顶层引脚映射（目标器件：`xc7a35tcsg325-2`）

| 信号名 | 方向 | 位宽 | 封装引脚 | I/O 电平 / 约束 | 说明 |
| :--- | :---: | :---: | :--- | :--- | :--- |
| `sys_clk` | Input | 1 | `E15` | `LVCMOS33` | 50 MHz 板载晶振（经 `IBUF+BUFG` 驱动 GTP 复位与 POR；`fast_80m` 同源驱动 `MMCME2_ADV` 产生 160 MHz） |
| `gtx_refclk_p/n` | Input | 1/1 | `B6` / `B5` | GTP Refclk | 125 MHz 差分参考时钟（GTP Quad 216） |
| `gtx_rxp/n` | Input | 1/1 | `E4` / `E3` | GTP RX | USB 3.0 SuperSpeed 5 Gbps 差分接收 |
| `gtx_txp/n` | Output | 1/1 | `H2` / `H1` | GTP TX | USB 3.0 SuperSpeed 5 Gbps 差分发送 |
| `psram_csn` | Output | 1 | `U7` | `LVCMOS33`, `DRIVE 8`, `SLEW FAST`, `IOB=TRUE` | PSRAM 片选（低有效） |
| `psram_sclk` | Output | 1 | `T3` | `LVCMOS33`, `DRIVE 8`, `SLEW FAST`, `ODDR` | PSRAM 串行时钟（经 `ODDR` 同沿输出） |
| `psram_io[3:0]` | Inout | 4 | `R3, V6, U6, T4` | `LVCMOS33`, `DRIVE 8`, `SLEW FAST`, `IOB=TRUE` | QSPI 四线双向数据（`io[0]=SI/SIO0`, `io[1]=SO/SIO1`, `io[2]=SIO2`, `io[3]=SIO3`） |
| `led[1:0]` | Output | 2 | `U10`, `K18` | `LVCMOS33` | `led[0]`: 自检通过心跳闪烁；`led[1]`: 错误指示或未完成 USB 枚举 |

---

## 2. USB 3.0 协议与端点接口

### 2.1 设备标识与端点分配

- **USB VID / PID**: `0x33AA` / `0x0000`（WinUSB 设备接口类 GUID `{a5dcbf10-6530-11d2-901f-00c04fb951ed}`）
- **USB3 速率**: SuperSpeed Gen1 (5 Gbps)，Bulk 最大包长 `MPS = 1024 B`
- **端点配置**：

| 端点 | 方向 | 类型 | 数据宽度 | 用途 | 内部接口契约 |
| :--- | :---: | :---: | :---: | :--- | :--- |
| **EP0** | Control | Control | - | 标准枚举 + Vendor `0xB2` 流会话控制 | `user_stream_active[3:0]` |
| **EP1 OUT** (`0x01`) | Host → FPGA | Bulk | 32-bit | PSRAM 连续写数据流 | `wren` / `data[31:0]` / `full`（零延迟反压至 USB3 NRDY/ERDY） |
| **EP1 IN** (`0x81`) | FPGA → Host | Bulk | 32-bit | PSRAM 连续读数据流 | Standard 1 拍读延迟（`rden` 拍锁存 `data[31:0]`），`EP1_IN_IDLE_LIMIT = 1024` |
| **EP3 OUT** (`0x03`) | Host → FPGA | Bulk | 8-bit | 调试寄存器地址写入 | 单字节地址，写满反压 `d8_full` |
| **EP2 IN** (`0x82`) | FPGA → Host | Bulk | 8-bit | 调试寄存器值回读 | Standard 1 拍读延迟，对应最近一次 EP3 OUT 地址 |

### 2.2 EP0 Vendor 请求 `0xB2`（会话边界与写排空触发）

用于替代原 XillyUSB 的 `w_open` / `r_open` 会话边界语义：

| 字段 | 值 | 说明 |
| :--- | :---: | :--- |
| `bmRequestType` | `0x40` | Host-to-Device, Vendor, Device |
| `bRequest` | `0xB2` | 设置活跃流掩码 `user_stream_active[3:0]` |
| `wValue` | `mask` (`0x0000`..`0x000F`) | Bit0=`EP1 IN` (`r_open`), Bit1=`EP1 OUT` (`w_open`), Bit2=`EP2 IN`, Bit3=`EP3 OUT` |
| `wIndex` | `0x0000` | 保留 |
| `wLength` | `0` | 无数据阶段 |

**常用会话切换掩码**：
- `0x0C` (`MASK_DBG_ONLY`)：仅开启调试通道（EP2 IN + EP3 OUT），关闭数据写/读会话；
  - 若从 `0x0E` 切到 `0x0C`（`w_open` 下降沿）：触发桥路将 `wfifo`（及 `fast_80m` 的 `u_wr_fifo`）中所有剩余数据**完整排空写入 PSRAM**，排空完成后地址指针 `wptr` 自动归零。
  - 若从 `0x0D` 切到 `0x0C`（`r_open` 下降沿）：停止新读突发，清零读地址指针 `rptr` 并丢弃在途残留，同步刷新 USB3 EP1 IN 端侧缓冲。
- `0x0E` (`MASK_WRITE`)：开启调试 + PSRAM 写会话（`w_open=1`）。
- `0x0D` (`MASK_READ`)：开启调试 + PSRAM 读会话（`r_open=1`）。

> **全片与回绕语义**：PSRAM 物理容量为 8 MiB（`AW=23`，地址 `0x000000`..`0x7FFFFF`）。当主机单次会话连续写入/读取超过 8 MiB（如 16 MiB）时，地址指针按 `23-bit` 自然回绕（`addr mod 8 MiB`），后 8 MiB 覆盖前 8 MiB，用于验证无背压长流与跨回绕边界稳定性。

---

## 3. 8-bit 调试寄存器映射（EP3 OUT 写地址 / EP2 IN 读值）

主机向 EP3 OUT 写入 1 字节寄存器地址后，从 EP2 IN 读取 1 字节寄存器值。未定义地址返回 `0xEE`。

| 地址 | 名称 | 位域定义 | 说明 |
| :---: | :--- | :--- | :--- |
| `0x00` | `MAGIC` | `8'hA6` | 固件标识（区分原 XillyUSB 版 `0xA5`） |
| `0x01` | `TST_STATE` | `[2:0]` | 上电自检状态机：`0=IDLE, 1=WR, 2=WWAIT, 3=RD, 4=RWAIT, 5=CHK, 6=DONE(PASS), 7=FAIL` |
| `0x02` | `DBG_INFO` | `[7:0]` | `psram_ctrl_core` 诊断码：`0x00` 为正常无错 |
| `0x03` | `STATUS_FLAGS` | `[7:0]` | `{init_done, qpi_mode, cal_pass, txn_err, usb_configured, usb_attached, usb_ready, psram_pll_locked(fast80) / 1'b0(compact)}` |
| `0x04` | `PSRAM_ID0` | `[7:0]` | PSRAM Read-ID 第 0 字节（APS6404L 为 `0x0D`） |
| `0x05` | `PSRAM_ID1` | `[7:0]` | PSRAM Read-ID 第 1 字节（APS6404L 为 `0x5D`） |
| `0x06` | `USB_DBG_STAT` | `[7:0]` | `usb3_device.debug_status` 实时状态 |
| `0x07` | `BURST_BYTES` | `[7:0]` | 当前综合的桥路突发长度（默认 `64` = `0x40`） |
| `0x08` | `PSRAM_CLK_MHZ` | `[7:0]` | PSRAM 域工作时钟 MHz：`125` (`0x7D`, `compact_62m5`) 或 `160` (`0xA0`, `fast_80m`) |
| `0x10..0x12` | `WPTR[23:0]` | LSB→MSB | 写桥当前字节地址指针（`0x13` 固定 `0x00`） |
| `0x14` | `WOCC` | `[5:0]` | 写桥 `wfifo` 当前已用 32-bit 字数 |
| `0x15` | `WR_FLAGS` | `[2:0]` | `{pushing, wrestart, wr_busy}` |
| `0x16` | `CORE_FLAGS` | `[1:0]` | `{core_wr_full, core_rd_busy}` |
| `0x17` | `CORE_STATE` | `[7:0]` | `psram_ctrl_core` 主状态机编码 |
| `0x20..0x22` | `RPTR[23:0]` | LSB→MSB | 读桥当前字节地址指针（`0x23` 固定 `0x00`） |
| `0x24` | `RWC` | `[5:0]` | 读桥 `rbuf` 写计数 |
| `0x25` | `RRC` | `[5:0]` | 读桥 `rbuf` 读计数 |
| `0x26` | `RD_FLAGS` | `[2:0]` | `{rden_d, rflight[0], rdiscard}` |
| `0x30` | `LTSSM_STATE` | `[4:0]` | USB3 LTSSM 状态（`16` = `U0` 正常通信态） |
| `0x31` | `STREAM_ACTIVE` | `[3:0]` | 当前 EP0 `0xB2` 生效的 `user_stream_active` |
| `0x32` | `TST_PROGRESS` | `{2'b0, burst_i[2:0], beat_i[2:0]}` | 上电自检当前进度 |
| `0x33..0x36` | `LAST_RD_DBG` | `[31:0]` | 上电自检最后一次读回的 32-bit 字 |
| `0x40..0x43` | `CNT_WREN` | `[31:0]` | EP1 OUT 写入 32-bit 字累计计数 |
| `0x44..0x47` | `CNT_RDEN` | `[31:0]` | EP1 IN 读出 32-bit 字累计计数 |
| `0x48..0x4B` | `CNT_BD` | `[31:0]` | 写地址推进次数计数 |
| `0x4C..0x4D` | `CNT_STALL` | `[15:0]` | 写桥推数据遇到 `wr_ready=0` 反压拍数 |
| `0x4E..0x4F` | `CNT_RACC` | `[15:0]` | 读请求 `rd_accept` 次数计数 |
| `0x50..0x53` | `WOCC_HIST` | `[5:0]`×4 | 最近 4 拍 `wocc` 采样历史 |
| `0x54..0x57` | `CNT_RDV` | `[31:0]` | 读桥收到 `rd_valid && rd_ready` 计数 |

---

## 4. 内部 RTL 关键模块接口契约

### 4.1 `psram_usb_bridge`（`rtl/usb/psram_usb_bridge.v`）

| 端口组 | 信号 | 方向 | 契约说明 |
| :--- | :--- | :---: | :--- |
| **USB/CDC 写口** | `w_open`, `w_wren`, `w_data[31:0]`, `w_full` | In/Out | `w_open` 上升沿/高电平接收 32-bit 字，`w_full` 组合输出反压；`w_open` 拉低后自动把剩余字凑成整字突发写完再复位 `wptr`。 |
| **USB/CDC 读口** | `r_open`, `r_rden`, `r_data[31:0]`, `r_empty` | In/Out | **Standard 非 FWFT 契约**：当 `!r_empty` 且 `r_rden=1` 时，下一拍 `r_data` 稳定输出当前队头 32-bit 字并弹出队头。 |
| **Native 写口** | `wr_addr[22:0]`, `wr_len[15:0]`, `wr_valid`, `wr_data[31:0]`, `wr_ready`, `wr_busy` | Out/In | 突发写流控接口，每次突发 `BURST_BYTES`（或排空尾包）字节；`wr_valid && wr_ready` 握手推进。 |
| **Native 读口** | `rd_req`, `rd_addr[22:0]`, `rd_len[15:0]`, `rd_accept`, `rd_valid`, `rd_data[31:0]`, `rd_ready` | Out/In | 1-in-flight 预取状态机，每次读取 `BURST_BYTES` 字节存入 `rbuf`（LUTRAM `RAM32M`）。 |

### 4.2 `psram_phy_stream`（`rtl/phy/psram_phy_stream.v`）

兼容原 `psram_phy_qspi` 端口签名，可无缝替换：
- **输入命令**：`cmd_valid / cmd_ready / cmd_is_rd / cmd_qpi / cmd_opcode[7:0] / cmd_addr_en / cmd_addr[23:0] / cmd_dummy_cyc[4:0] / cmd_len[15:0]`
- **流式写数据**：`tx_valid / tx_ready / tx_data[7:0]`（零气泡逐字节发送，每字节在 QPI 下仅占 4 拍 `psram_clk` = 2 拍 `SCLK`）
- **流式读数据**：`rx_valid / rx_ready / rx_data[7:0]`（自动补偿 `qspi_io` 2 拍 IOB 往返延迟，反压暂停 SCLK）
- **硬件自动切分**：当 `cmd_addr_en=1` 且满足以下任一条件时，PHY 在字节边界自动拉高 `CS#` 保持 `tCPH`，并自动重发 `opcode + new_addr` 续传剩余字节，对上层 `psram_ctrl_core` 完全透明：
  1. 跨 `PAGE_BYTES`（默认 1024 B）页边界；
  2. 当前 CS# 拉低周期即将达到 `TCEM_US`（默认 3 us）安全上限。

### 4.3 `async_fifo`（`rtl/common/async_fifo.v`，仅 `fast_80m` 使用）

- 参数：`DW=32`, `AW=5`（深度 32 字）, `FWFT`（`1` 用于 `u_wr_fifo`，`0` Standard 1 拍读用于 `u_rd_fifo` 直接匹配 `usb3_app_ep_in`）, `AFULL_MARG=4`。
- `u_wr_fifo` 与 `u_rd_fifo` 均采用格雷码双拍同步跨时钟域，并在 `psram_usb3ip_fast80_cdc.tcl` 中约束 `set_max_delay -datapath_only 6.000`。
- **排空与读写屏障**：
  - `bridge_w_open = w_open_psram || !wr_fifo_empty`（保证 `usb_clk` 侧最后几拍写入的数据完全落盘后再触发写排空结束）；
  - `bridge_r_open = r_open_psram && wr_fifo_empty`（保证写→读切换绝不抢跑）。

---

## 5. 原生 WinUSB 主机测试工具接口（`PsramWinUsbTest.exe`）

位于 `tools/PsramWinUsbTest/`（纯 C# .NET 10 + Win32 `winusb.dll` / `setupapi.dll`，零 Python、零第三方 NuGet 依赖）。

### 5.1 命令行参数

```powershell
PsramWinUsbTest.exe [选项]
```

| 参数 | 默认值 | 说明 |
| :--- | :---: | :--- |
| `--match <substr>` | 无（取首个 `VID_33AA&PID_0000`） | 按 USB 设备路径子串筛选目标板卡（多块 A7 在线时必填，如 `--match '6&1266488a&0&4'`） |
| `--sizes <list>` | `8,16` | 每轮依次测试的传输大小（MiB，逗号分隔；`8`=全片一次，`16`=双倍全片回绕覆盖） |
| `--rounds <N>` | `1` | 连续测试轮数（长测建议 `8` / `16` / `32`） |
| `--chunk-kb <KB>` | `256` | 单次 WinUSB 异步 URB 大小（KiB，须为 1 KiB 倍数） |
| `--pipe <depth>` | `16` | Overlapped 异步 I/O 管线深度 |
| `--no-popup` | 关闭（默认弹通知） | 禁用测试完成时的 Windows 通知弹窗（无人值守 CI 使用；人工长测请省略此项以在完成时弹窗提醒） |

### 5.2 校验机制与返回码

- 每轮每个尺寸使用唯一确定性 32-bit 伪随机种子生成全量数据，先通过 `MASK_WRITE (0x0E)` 整块写入，再切 `MASK_DBG_ONLY (0x0C)` 触发硬件排空并 `DrainInPipe` 清空残包，再通过 `MASK_READ (0x0D)` 整块回读并与期望数组逐字节比对（若 `size > 8 MiB`，自动按 8 MiB 回绕规则校验最后写入覆盖的 8 MiB 内容）。
- 返回码：`0` = 全部 PASS；非 `0` = 设备未找到、WinUSB 传输失败或存在任意 bit 校验错误（同时打印首个错字偏移、期望值、实测值及 FPGA 调试寄存器快照）。
