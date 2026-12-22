# SPI/QSPI PSRAM + USB3 (`dide_usb3_ip`) 架构与提速设计文档

## 1. 设计目标与硬件基线

本项目在 Artix-7 (`xc7a35tcsg325-2`) 上实现 8 MiB QPI PSRAM（ESP-PSRAM64H / APS6404L-3SQR，`ID = 0D:5D`，Bank 34 3.3V）与开源 USB 3.0 Gen1 IP（`dide_usb3_ip`，GTP 5 Gbps）之间的无背压全片连续读写桥接，解决原 XillyUSB 方案大块 DMA（>1 MiB）挂死、EP1 IN 过早 flush 短包、以及 31.25 MHz QPI 带宽受限三大瓶颈。

**目标实测平台**：
- FPGA：`xc7a35tcsg325-2`（WCH XLink JTAG `19E80DA`，IDCODE `0x0362D093`）
- USB3 设备：`VID=0x33AA, PID=0x0000`（WinUSB 实例 `6&1266488A&0&4`）
- 保守物料默认参数（全参数化，兼顾 ESP-PSRAM64H / APS6404L 多料号兼容）：`TCEM_US=3`（3 µs，85°C 上限 8 µs / 105°C 上限 3 µs）、`TCPH_NS=50`、`TCHD_NS=20`、`PAGE_BYTES=1024`、`BURST_BYTES=64`。

---

## 2. 系统分层架构（v2.2）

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

---

## 3. 六阶段提速演进与核心优化原理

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
  - 自动补偿 `qspi_io` 的 2 拍 IOB 往返延迟，并提供可调采样延迟参数 `RX_EXTRA_CYC`（默认 `0`）。
- **64B LUTRAM 突发桥（`psram_usb_bridge.v`）**：
  - 将 `BURST_BYTES` 从 32B 参数化提升至 64B，显著摊薄 QPI 读 6-cycle dummy 与 `tCPH` 固定开销。
  - `wfifo` / `rbuf` 使用 `(* ram_style = "distributed" *)` 映射为 `RAM32M` 分布式 LUTRAM（仅增约 150 LUT，0 额外 BRAM）。
- **实测结果**：单时钟域 125 MHz / 62.5 MHz SCLK 下，写 **`25.42 – 26.10 MB/s`**、读 **`24.72 – 24.92 MB/s`**，16/16 全片校验 0 错。

### Phase 4（`fast_80m`）：独立 160 MHz MMCM + 格雷码 CDC + 80 MHz SCLK
- **时钟架构**：直接从板载 50 MHz `sys_clk_bufg` 例化独立 `MMCME2_ADV`（`VCO = 800 MHz`，`DIV = 5` → `psram_clk = 160 MHz` → `SCLK = 80 MHz`），与 USB3 125 MHz PIPE 时钟完全解耦。
- **跨时钟域隔离（`async_fifo.v`）**：
  - 写通路 `u_wr_fifo`（`DW=32, AW=5, FWFT=1, AFULL_MARG=4`）：`usb_clk(125M) → psram_clk(160M)`；
  - 读通路 `u_rd_fifo`（`DW=32, AW=5, FWFT=0, AFULL_MARG=4`）：`psram_clk(160M) → usb_clk(125M)`，Standard 1 拍读语义原生对接 `usb3_app_ep_in`；
  - 逐点 CDC 约束（`psram_usb3ip_fast80_cdc.tcl`）：对 Gray 指针和分布式 RAM leaf `CLK` 引脚施加 `set_max_delay -datapath_only`，对 2-FF 状态/会话同步器施加定向 `set_false_path`，实现 0 警告、0 误掩盖。
- **零丢字排空与读写屏障**：
  - 写会话关闭时，`bridge_w_open = w_open_psram || !wr_fifo_empty`，确保 `u_wr_fifo` 中最后一字落盘后再结束突发；
  - 读会话开启时，`bridge_r_open = r_open_psram && wr_fifo_empty`，确保写→读切换不抢跑；
  - 调试寄存器 `0x14`/`0x15` 经 `psram_clk` 寄存 + 2-FF 同步返回 `wocc_nz` 与 `{pushing, wrestart, wr_busy}`，主机端 `WaitWriteDrain` 毫秒级确认落盘。

### Phase 5（`fast_100m`）：200 MHz 流水化 PHY + 100 MHz SCLK 时序收敛
- **瓶颈与流水化**：在 `psram_clk = 200 MHz`（`5.0 ns` 周期）下，原 `S_START` 单拍内串联 `page_rem_w` / `next_seg_w` 比较与 `final_tick` 加法导致 `WNS = -1.072 ns`。将 `S_START` 拆为两级流水（`S_PREP` 寄存 `seg_bytes` 与 `data_start`，`S_START` 计算 `final_tick` 并拉低 `e_ce_n`）后，200 MHz 路径完全收敛至 **`WNS = +0.139 ns, WHS = +0.043 ns`**（0 DRC Errors）。
- **时序与实测**：`MMCME2_ADV` 配置 `VCO = 1000 MHz`（`MULT=20, DIV=5` → `psram_clk = 200 MHz` → `SCLK = 100 MHz`），`RX_EXTRA_CYC=0`；实板含厘米级飞线 8 轮全片 `8 MiB + 16 MiB`（192 MiB 写 + 192 MiB 读校验）16/16 ALL PASS，写 **`38.47 – 40.48 MB/s`**、读 **`38.46 – 39.25 MB/s`**。

### Phase 6（`fast_133m`）：1× 速率 DDR-SCLK PHY + 133.33 MHz SCLK 实板收敛
- **核心架构（`rtl/phy/qspi_io_ddr.v` + `rtl/phy/psram_phy_ddr.v`）**：
  - 彻底摆脱 2× 逻辑时钟限制：整个 PSRAM 控制核心与 PHY 仅运行在 **133.33 MHz**（`7.5 ns` 周期，`VCO = 800 MHz, MULT = 16, DIV = 6`），通过单颗 `ODDR(SAME_EDGE)` 在每个 `psram_clk` 周期输出完整 1 个 SCLK 周期（`D1=0, D2=sck_en_i`），TX 数据与 SCLK 上升沿天然中心对齐（3.75 ns 建立 + 3.75 ns 保持）。
  - **无毛刺低速初始化（0 颗 `BUFGMUX`）**：SPI 初始化与读 ID 阶段由 `ODDR` 复用同一时钟（`D1=D2=sck_slow_i`）输出 6 分频 **22.2 MHz** 低速时钟（满足 ≤33 MHz 读 ID 规格），进入 QPI 后无缝切换至 133.33 MHz 全速。
  - **自动页边界与 `tCEM` 切分**：保持与 `psram_phy_stream` 引脚兼容，硬件自动处理 1 KB 页边界回绕与 `tCEM = 3 µs`（`SEG_MAX_BYTES = 172`），满足 ESP-PSRAM64H 3.3V 133 MHz 非跨页规格。
  - **独立 RX 相移采样时钟**：`MMCME2_ADV` `CLKOUT1` 生成 `+135°`（`+2.8125 ns`）相移 `psram_rx_clk` 驱动 4 个 `(* IOB = "TRUE" *)` 输入寄存器 `din_r`，将采样点精确置于第 6 个 Dummy 下降沿后 `+10.3125 ns` 的眼图中心（Vivado STA 同步分析 `psram_rx_clk -> psram_clk`，零额外异步 FIFO）。
- **时序、面积与实测**：
  - 时序收敛：**`WNS = +0.064 ns, WHS = +0.063 ns`**（0 DRC Errors，全部 `din_r/dout_r/t_r/csn_r` 打包进 IOB）。
  - 面积：`u_core + u_phy = 537 LUT / 359 FF / 0 BRAM`（与 `fast_100m` 持平）。
  - 实板（含厘米级飞线）8 轮全片 `8 MiB + 16 MiB` 连续回读校验 **16/16 ALL PASS（0 bit 错，`short=0`）**：写 **`48.50 – 49.78 MB/s`**、读 **`46.64 – 47.39 MB/s`**（相对 66.67 MB/s 理论线速达 73.5% 写 / 71.0% 读有效带宽）。

---

## 4. 全阶段实测性能演进汇总（`19E80DA` 实板，含厘米级飞线）

| 阶段 / 版本 | PSRAM 时钟 / SCLK | 突发 / PHY | 写入吞吐 (MB/s) | 读取吞吐 (MB/s) | 读短包 `short` | 校验结果 |
| :--- | :---: | :--- | :---: | :---: | :---: | :---: |
| Baseline (`c6d79cf`) | 125 / 31.25 MHz | 32B / 旧 PHY | 11.28 – 11.55 | 6.28 – 6.54 | 65,548 / 131,084 | PASS |
| Phase 1 (`78a5b80`) | 125 / 31.25 MHz | 32B / `IDLE=1024` | 11.39 – 11.54 | 10.84 – 10.87 | 0 | 8/8 PASS |
| Phase 2 (`52036c7`) | 125 / 62.5 MHz | 32B / ODDR+IOB | 19.17 – 19.57 | 18.48 – 18.60 | 0 | 8/8 PASS |
| **Phase 3 (`compact_62m5`)** | **125 / 62.5 MHz** | **64B / 流式 PHY** | **25.42 – 26.10** | **24.72 – 24.92** | **0** | **16/16 PASS** |
| **Phase 4 (`fast_80m`)** | **160 / 80.0 MHz** | **64B / 流式 PHY + CDC** | **31.44 – 32.78** | **31.24 – 31.70** | **0** | **16/16 PASS** |
| **Phase 5 (`fast_100m`)** | **200 / 100.0 MHz** | **64B / 流水化 PHY + CDC** | **38.47 – 40.48** | **38.46 – 39.25** | **0** | **16/16 PASS** |
| **Phase 6 (`fast_133m`)** | **133.33 / 133.33 MHz** | **64B / 1× DDR-SCLK PHY** | **48.50 – 49.78** | **46.64 – 47.39** | **0** | **16/16 ALL PASS (0 bit 错)** |
| **Phase 7 (`fast_131m_cal`)** | **131.25 / 131.25 MHz** | **64B / 动态调相 + AXI4 v2** | **44.94 – 49.02** | **45.72 – 46.65** | **0** | **16/16 ALL PASS** |
| **Phase 8 (`fast_131m_b256`)** | **131.25 / 131.25 MHz** | **256B / 2-slot + 2-in-flight** | **62.22 – 62.38** | **61.45 – 61.74** | **0** | **16/16 ALL PASS (0 bit 错)** |

### Phase 7（`fast_131m_cal`）：131.25 MHz 严格合规 + 56 点动态调相 + AXI4 v2
- 将默认高速档切至 **131.25 MHz**（`MULT=21, DIV=8`，满足 ESP-PSRAM64H 133 MHz 规格上限并保留 133.33 MHz 可选），上电扫描 MMCM 56 点细相移（360°）自动锁眼图中心（含飞线实测 `cal_win=33/56 = 212.1°`），并保留顶部 1 KB `[0x7FFC00, 0x800000)` 专供校准与自测。
- Core 新增精确 `CLK_FREQ_HZ` 计时、`EN_ACCEPT_ORDER=1` 同址保序与错误传播；`psram_axi4_wrap.v` 升级至 v2（窄传输字节车道对齐、保守 B 响应、`EN_HAZARD_BARRIER=1`、保留区拦截）。

### Phase 8（`fast_131m_b256` + AXI4 原生 `WRAP`）：方案 B 突破 62 MB/s
- 在 131.25 MHz + `tCPH=50 ns` + `tCHD=20 ns` 零放松下，采用 `BURST_BYTES=256`、`TCEM_US=5`（单段 4.05 µs ≤ 8 µs 规格）、Core 2-slot ping-pong 双缓冲与 USB Bridge 2-in-flight 读预取，实测稳态吞吐跃升至 **WR 62.22–62.38 MB/s / RD 61.45–61.74 MB/s**（Core+PHY 仅 `1,018 LUT / 443 FF / 0 BRAM`，`WNS=+0.219 ns, WHS=+0.059 ns`）。
- `psram_axi4_wrap.v` 补齐 Arm IHI0022H 原生 `WRAP`（2/4/8/16 拍）突发支持，配套 `sim/run_modelsim.ps1` 实现 ModelSim 8 套件一键回归。

---

## 5. 分级发布选型对比（`compact_62m5` / `fast_80m` / `fast_100m` / `fast_133m`）

| 维度 | `compact_62m5`（紧凑单域版） | `fast_80m`（高速 80M 版） | `fast_100m`（高速 100M 版） | `fast_133m`（旗舰 133M DDR 版） |
| :--- | :--- | :--- | :--- | :--- |
| 顶层与构建脚本 | `psram_usb3ip_top` / `build_psram_usb3ip.tcl` | `psram_usb3ip_fast80_top` / `build_psram_usb3ip_fast80.tcl` | `psram_usb3ip_fast80_top` / `build_psram_usb3ip_exp.tcl fast100_pipe 200 20.000 5.000 0 1 1` | `psram_usb3ip_fast80_top` / `build_psram_usb3ip_exp.tcl fast133_ddr_p135 133 16.000 6.000 0 1 1 1 135.000 6.000` |
| PSRAM 逻辑 / SCLK | 125 / 62.5 MHz（同域） | 160 / 80.0 MHz（2× PHY） | 200 / 100.0 MHz（2× PHY） | **133.33 / 133.33 MHz（1× DDR PHY）** |
| 额外时钟 / CDC 资源 | 0 额外 MMCM，0 异步 FIFO | +1 MMCM，+2 `async_fifo` | +1 MMCM，+2 `async_fifo` | +1 MMCM（含 135° RX 抽头），+2 `async_fifo` |
| PSRAM Core+PHY (`u_core+u_phy`) | `594` LUT / `359` FF / `0` BRAM | `552` LUT / `360` FF / `0` BRAM | `537` LUT / `361` FF / `0` BRAM | **`537` LUT / `359` FF / `0` BRAM** |
| PSRAM 子系统（不含 `u_usb3`） | `857` LUT / `853` FF / `0` BRAM | `921` LUT / `933` FF / `0` BRAM | `898` LUT / `922` FF / `0` BRAM | **`900` LUT / `920` FF / `0` BRAM** |
| 全片 LUT / FF / BRAM (`xc7a35t`) | `7,132` (34.29%) / `6,291` (15.12%) / `21` | `7,151` (34.38%) / `6,372` (15.32%) / `21` | `7,135` (34.30%) / `6,360` (15.29%) / `21` | **`7,149` (34.37%) / `6,358` (15.28%) / `21`** |
| 时序收敛 (`WNS` / `WHS`) | `+0.794 ns` / `+0.047 ns` | `+0.210 ns` / `+0.065 ns` | `+0.139 ns` / `+0.043 ns` | **`+0.064 ns` / `+0.063 ns`** |
| 实测吞吐（写 / 读） | `25.42–26.10` / `24.72–24.92 MB/s` | `31.44–32.78` / `31.24–31.70 MB/s` | `38.47–40.48` / `38.46–39.25 MB/s` | **`48.50–49.78` / `46.64–47.39 MB/s`** |
| 适用场景 | 无 MMCM/CDC 最简部署 | 通用高余量 80 MHz 基线 | 无需 RX 相移的 100 MHz 版 | 满血 133 MHz 最高吞吐（ESP-PSRAM64H） |

### 5.1 控制器资源压缩（P0+P1+P2 LUTRAM 与窄计数器优化）
- **`psram_ctrl_core.v`**：将 64B `wbuf`（16×32b）与 `rbuf`（4×16×8b 分体）改为 `(* ram_style = "distributed" *)` 分布式 LUTRAM（单读口地址复用 + 无复位写口，保持出口寄存），`pwcnt` 宽 32→15 bit，消除 `wlen`/`raddr`/`rlen` 重复请求寄存，`idbuf` 收缩为 2 字节（MFID+KGD）。
- **`psram_phy_stream.v` / `psram_phy_ddr.v`**：`tcem_cnt`/`hold_cnt`/`guard_cnt` 参数化位宽并移除死寄存器 `wait_start`；`psram_phy_ddr` 保持 537 LUT / 359 FF 零面积膨胀的同时将有效时钟速率翻倍至 1× DDR-SCLK。
- **实测收益（`u_core + u_phy`）**：
  - `fast_133m`（133.33 MHz 1× DDR SCLK）：**`537 LUT / 359 FF`**（0 BRAM），PSRAM 全子系统（含 Bridge+CDC+Top）仅 `900 LUT / 920 FF`。
  - `fast_100m`（100 MHz 2× SCLK）：**`537 LUT / 361 FF`**（0 BRAM），PSRAM 全子系统 `898 LUT / 922 FF`。
  - `fast_80m`：`927 LUT / 1,424 FF` → **`552 LUT / 360 FF`**（**-375 LUT / -40.5%**，**-1,064 FF / -74.7%**）。
  - `compact_62m5`：`1,042 LUT / 1,423 FF` → **`594 LUT / 359 FF`**（**-448 LUT / -43.0%**，**-1,064 FF / -74.8%**）。

---

## 6. 物理信号完整性与后续演进建议

- 在当前开发板带数厘米逻辑分析仪飞线的条件下，**131.25 MHz 方案 B（`fast_131m_b256`）** 通过 `ODDR` 中心对齐 TX 与 56 点动态调相 RX 采样（实测眼宽 `192.9°–212.1°`），已稳定通过 8 轮全片 `8 MiB + 16 MiB` 连续回读校验（0 bit 错，`short=0`，写 `62.22–62.38 MB/s`、读 `61.45–61.74 MB/s`）。
- 后续待办项见根目录 [`README.md`](../README.md) 路线图：去飞线实板复测眼宽与长稳烤机、按需评估全 1-bit SPI 兼容模式与 SPI 长写续传、以及公开发布前的 `LICENSE` 与 `ref/` 清理。
