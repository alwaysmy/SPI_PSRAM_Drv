# Changelog — SPI / QPI PSRAM Controller (`SPI_PSRAM_Drv`)

记录各阶段架构演进、关键缺陷修复原因、资源占用与实板/仿真验证数据（硬件平台：`xc7a35tcsg325-2` + ESP-PSRAM64H 8 MiB + USB3 测试架）。

## [v2.4 — AXI4-to-Native 解耦 + 可插拔 Native CDC 异步桥] — 2026-12-22
### 架构拆分（面向 VexRiscv RV32GC 80–100 MHz `sys_clk` + 131.25 MHz 黄金 `ram_clk`）
- **四模块清晰分层（均在 `SPI_PSRAM_AXI4/`）**：
  - `psram_axi4_to_native.v`：纯 `sys_clk` 域 AXI4 -> Native 协议前端；将 5-bit `tx_seq` 升级为 **4-bit 无回绕依赖位图**（`awq_dep_ar` / `arq_dep_aw`，清除优先于捕获、同拍 `AW+AR` 显式 AW 优先），新增 **4-credit 在飞写段硬限流**防止 `inf_aw_slot` / `WR_CPL` 溢出。
  - `psram_native_cdc.v`：可插拔 4 路分布式 LUTRAM `async_fifo`（全 `FWFT=1`，`0 BRAM`）跨时钟桥：`CMD`（33b×8，统一写段+读请求保序）、`WDATA`（32b×32/128）、`RDATA`（33b×32/128）、`WR_CPL`（1b×8，承载 `wr_done`/`wr_err`）；内置 `s_wr_ready` 末拍（含单拍写）同步门控、RAM 侧逐拍 `!wdata_empty` 抗 Gray 偏斜、`m_rd_req` 门控 `!m_rd_accept` 防双接与 `ASYNC_REG` 2-FF 同步器。
  - `psram_axi4_wrap.v`（v3.1）：重构为薄单时钟封装（`psram_axi4_to_native` 直连 `psram_ctrl_core`），端口/参数 100% 向后兼容，同频零 CDC 开销。
  - `psram_axi4_async_wrap.v`：双时钟域顶层封装（`psram_axi4_to_native` + `psram_native_cdc` + `psram_ctrl_core`），`sys_clk` 与 `ram_clk` 完全解耦。
- **验证与综合实测**：
  - **ModelSim 10/10 套件全通过**（新增 `sim/tb/tb_axi4_native_cdc.v`，`sys_clk = 83.33 MHz` <-> `ram_clk = 131.25 MHz` 非整数频比，`BURST_BYTES=256`，直连真实 `psram_phy_ddr` + `psram_qspi_model`）：
    - 4 KB 异步流水写：**`60.46 MB/s`**；4 KB 异步流水读：**`60.94 MB/s`**（相比单时钟 131.25 MHz 吞吐损耗 < 1.7%，`protocol_errs=0`）；
    - 16 笔背靠背 1-beat 短写、24+ 笔混合长写+非重叠短读+重叠 RAW/同拍 AW+AR、64B WRAP 全 16 偏移 + `RREADY=0` 跨时钟 WAR 非死锁、`wr_err`/`rd_err` 跨 CDC 传播全通过。
  - **Vivado 2018.3 OOC 综合（`xc7a35tcsg325-2`, `BURST_BYTES=256`, `sys_clk=100 MHz`, `ram_clk=131.25 MHz`, Gray CDC `set_max_delay -datapath_only 7.5 ns`）**：
    - `psram_axi4_async_wrap` 总计 **`3,365 LUT`**（2,707 Logic + 658 LUTRAM） / **`2,711 FF`** / **`0 BRAM`** / **`0 DSP`**；其中 `u_native_cdc` 仅占 **`523 LUT` / `268 FF` / `0 BRAM`**；
    - **`sys_clk` WNS = `+2.211 ns`**，**`ram_clk` WNS = `+0.555 ns`**（较单时钟 `+0.094 ns` 大幅提升），跨时钟 `sys->ram` WNS = `+0.892 ns`、`ram->sys` WNS = `+5.154 ns`，`No ASYNC_REG = 0`，`0 Errors / 0 Critical Warnings`。

## [v2.3 — AXI4 v3.0 流式 LUTRAM + 双槽满速重构] — 2026-12-22
### AXI4 Wrapper v3.0 全面重构（`SPI_PSRAM_AXI4/psram_axi4_wrap.v` + `rtl/core/psram_ctrl_core.v`）
- **解决全部审查硬伤与隐藏缺陷**：
  - **消除二维 FF 阵列爆炸**：移除 v2.0 `q_word[0:7][0:WPW-1]` + `run_buf`（256B 下高达 ~18.7k FF），改为单写单读分布式 LUTRAM `wdata_ram`（1 word/clk 流式写入）+ 16 深段描述符 FIFO，写数据收集与 Core 推送彻底解耦并行；保留全 `WSTRB` 空洞免 RMW 拆段与 `WREADY` 不组合依赖 `WVALID` 的 AXI4 规范。
  - **解锁 2-in-flight 读预取与 AW/B 流水**：4 深 `AR` 队列 + 独立 `rd_accept` 发射器 + `RFIFO`（LUTRAM）+ 8 深 `R` 回收描述符 FIFO，充分喂满 `psram_ctrl_core` 双读槽；4 深 `AW` 队列 + 保守 `B` 寄存输出（每段精确归属 `c_wr_done` / `c_wr_err`），取消事务间 PHY 排空等待。
  - **消除跨通道死锁与边界隐患**：`EN_HAZARD_BARRIER` 升级为 5-bit 接受序号保序（仅年轻重叠事务等待更老事务，`WAR` 仅待更老 `AR` 登记进 Core 而不再依赖 `RREADY` 排空）；收紧非对齐首拍 `f_lane_mask` 屏蔽低位 lane；同步更新文件头 `WRAP` 注释；加固 `psram_ctrl_core.v` 在 PHY `i_txn_done && i_txn_err` 异常提前终止时立即收口释放槽位防挂死。
- **验证与综合实测**：
  - **ModelSim 9/9 套件全通过**（新增 `sim/tb/tb_axi4_b256_perf.v`，直连真实 `psram_phy_ddr` + `psram_qspi_model` @ 131.25 MHz / `BURST_BYTES=256`）：
    - 4 KB 流水写：**`61.49 MB/s`**；4 KB 流水读：**`61.27 MB/s`**（`protocol_errs=0`）；
    - VexRiscv 64B `WRAP` 全 16 偏移 + 随机反压、`RREADY=0` 下 `WAR` 非死锁（214 clk 返回 `BVALID`）、非对齐违规 `WSTRB` 保护全通过。
  - **Vivado 2018.3 OOC 综合（`xc7a35tcsg325-2`, `BURST_BYTES=256`, `131.25 MHz`）**：
    - `psram_axi4_wrap`（含 `u_core`）合计 **`3,169 LUT`**（2,713 Logic + 456 LUTRAM） / **`2,552 FF`**（其中 `u_core` 311 FF，wrapper 2,241 FF，相比 v2.0 256B 的 ~18.7k FF 下降 **86.4%**） / **`0 BRAM`** / **`0 DSP`**；
    - **`WNS = +0.094 ns`**，**`WHS = +0.177 ns`**，`0 Errors / 0 Critical Warnings`，131.25 MHz 时序收敛。

## [v2.2 — `fast_131m_b256` + AXI4 Native `WRAP`] — 2026-12-22
### Track 1：AXI4 原生 `WRAP`（`2'b10`）突发与 ModelSim 自动化回归（`99adca8`）
- **变更与原因**：
  - `SPI_PSRAM_AXI4/psram_axi4_wrap.v`：补齐 Arm IHI0022H 标准 `WRAP`（`2'b10`）读写突发，支持 2/4/8/16 拍（`awlen/arlen ∈ {1,3,7,15}`）与 `size=0/1/2`（1/2/4 B）；严格校验地址对齐与长度合法性，按 `[wrap_base, wrap_end)` 实施保留区 `0x7FFC00` 保护和跨层 RAW/WAR 冲突屏障，并以零回绕误差的 3 段切分完成全宽/窄传输回绕读写。
  - `sim/run_modelsim.ps1`：新增 ModelSim 自动化批量回归脚本（`vlog`/`vsim`），统一替代手工单跑；新增/扩展 `tb_l3_axi4.v`（T6 非法突发 + T10 `WRAP` 专项）、`tb_l3_axi4_zerostrb.v`（`INCR` + `WRAP` 全零选通）、`tb_axi4_p0_regression.v`（T7 `WRAP`+`INCR` 并发 RAW/WAR）。
  - 同步更新 `doc/07_AXI4接口使用说明.md` 与 `.gitignore`（排除 `sim/msim_work/`）。

### Track 2：方案 B 保守提速突破 60 MB/s（`fast_131m_b256`）
- **变更与原因**（131.25 MHz 严格合规，`tCPH=50 ns`、`tCHD=20 ns` 零放松）：
  - **256 B 长突发 + 5 µs `tCEM` 预算**（`rtl/intf/psram_usb3ip_fast80_top.v`）：默认切至 `BURST_BYTES=256`、`TCEM_US=5`（单段片选 4.05 µs ≤ 8 µs 规格上限，保留近 2× 温度余量），大幅摊薄每段 14+ 拍命令/地址/等待与 `tCPH` 开销；`u_wr_fifo`/`u_rd_fifo` 加深至 `AW=7`（128×32b）并新增调试寄存器 `0x0C = BURST_BYTES[15:8]`。
  - **Core 2-slot ping-pong 双缓冲**（`rtl/core/psram_ctrl_core.v`）：保持 100% 端口兼容，升级为 2 写槽 + 2 读槽（`SLOT_STRIDE = 1 << BW` 兼容非 2 次幂长度），消除突发间主机装填/排空死区；增加 `!rd_accept` 同拍防重入、跨槽 2-bit RAW/WAR 依赖位图（`w_dep_r`/`r_dep_w`）与持久 `rslot_ready`/`rslot_err`。
  - **USB Bridge 2-in-flight 读预取与 `wrestart` 排空修复**（`rtl/usb/psram_usb_bridge.v`）：`WFIFO_DEPTH = 2*BURST_WORDS`、`RFIFO_DEPTH = 4*BURST_WORDS`，按 `rbuf_occ + (r_inflight+1)*BURST_WORDS <= RFIFO_DEPTH` 严格防溢出；修复 `wrestart` 在 `w_open=1` 期间误置位导致主机 `wstat=0x02` 排空超时告警的缺陷。
  - **验证与回归**：新增 `sim/tb/tb_scheme_b_perf.v` 吞吐与 2-slot RAW 验证，ModelSim **8/8 套件全通过**（`tb_l3_axi4`, `tb_l3_axi4_zerostrb`, `tb_axi4_p0_regression`, `tb_l1_core`, `tb_usb_bridge_host`, `tb_fast80_cdc`, `tb_phy_ddr`, `tb_scheme_b_perf`），仿真吞吐 WR **`62.22 MB/s`** / RD **`61.76 MB/s`**（`proto_err=0`）。

### 实测与验证结果（`fast_131m_b256`）
- **Vivado 2018.3（`xc7a35tcsg325-2`）**：`WNS = +0.219 ns`，`WHS = +0.059 ns`，`DRC_ERR = 0`，`0 Critical Warnings`，`0 Unconstrained Endpoints`。
- **实板（`19E80DA` SRAM 烧录 + 厘米级飞线，ESP-PSRAM64H `ID=0D:5D`）**：
  - 上电调相：含飞线 `cal_win = 30/56`（**192.9°**），锁定 `ctr = 7`；**去飞线复测** `cal_win = 33/56`（**212.1° / 4.49 ns**，+408 ps 眼宽），中心自动前移至 `ctr = 5`（-272 ps 寄生延迟），`cal_stat = 0x0F`。
  - USB3 8 轮 `8 MiB + 16 MiB`（192 MiB 写 + 192 MiB 读，按 `0x7FFC00` 回绕）：含飞线与去飞线均 **16/16 ALL PASS**，**零排空告警**，`short = 0`；WR 峰值 **`62.38 MB/s`**，RD 峰值 **`61.74 MB/s`**（稳态 `61.31–61.74 MB/s`），与 ModelSim 仿真吻合度 > 99.7%。
  - **5 小时连续烤机长测（2026-12-22 `09:18:32 ~ 14:18:32`，QSPI Flash 固化自启动 + 去飞线实板 `19E80DA`）**：
    - 完整跑满 **18,000 s（5 小时）**，共计 **690 Batch / 17,250 轮**（`8 MiB + 16 MiB` 交替全片回绕），累计写入 **`404.3 GiB`** + 回读校验 **`404.3 GiB`**（总流量 **`808.6 GiB`**），**0 校验错误 / 0 超时告警 / `short = 0`**。
    - 吞吐统计：**WR 均速 `59.91 MB/s`**（区间 `12.40–62.39 MB/s`，17,250 轮中仅 Batch #242/#273 出现 2 次单轮低谷；PSRAM/PHY 侧零告警，当前瞬时采样日志尚未区分宿主机调度抖动与 USB3 瞬时 `Recovery` 重传），**RD 均速 `61.54 MB/s`**（区间 `50.15–61.76 MB/s`）。
    - 全程硬件遥测无漂移：`tst=6 (PASS)`、`dbg_info=0x00`、`flags=0xEF`、`ID=0D:5D`、`LTSSM=16`、`clk=131 MHz`、`cal_win=33/56 (212.1°)`、`ctr=5`、`cal_stat=0x0F`、`span=0x7FFC00`。

---

## 资源占用分解（`fast_131m_b256`，`xc7a35tcsg325-2`）

| 层级 / 模块 | Total LUTs | Logic LUTs | LUTRAMs | FFs | RAMB36 | RAMB18 | 占 35T LUT 比例 |
|---|---:|---:|---:|---:|---:|---:|---:|
| **`u_core` (`psram_ctrl_core`, 2-slot 256 B)** | 761 | 577 | 184 | 279 | 0 | 0 | 3.66% |
| **`u_phy` (`psram_phy_ddr` + `qspi_io_ddr`)** | 257 | 257 | 0 | 164 | 0 | 0 | 1.24% |
| **PSRAM Core IP 合计（Core + PHY）** | **1,018** | **834** | **184** | **443** | **0** | **0** | **4.89%** |
| `u_bridge` (`psram_usb_bridge`, 2-in-flight 256 B) | 777 | 513 | 264 | 183 | 0 | 0 | 3.74% |
| `u_wr_fifo` + `u_rd_fifo`（128×32b 双 FIFO）+ Top/Native | 596 | 420 | 176 | 627 | 0 | 0 | 2.87% |
| **PSRAM 子系统净合计（不含 USB3，含跨层合并）** | **2,334** | **1,710** | **624** | **1,253** | **0** | **0** | **11.22%** |
| `u_usb3`（USB3 测试架，非 IP 本体） | 6,644 | 6,413 | 201 | 5,600 | 20 | 2 | 31.94% |
| **全片合计（`psram_usb3ip_fast80_top`）** | **8,978** | **8,123** | **825** | **6,853** | **20** | **2** | **43.16%** |

> 相比 `v2.1 fast_131m_cal`（Core+PHY `700 LUT / 362 FF`），方案 B 仅在 Core IP 内增加 **+318 LUT（含 +128 LUTRAM 双槽缓冲）/ +81 FF / 0 BRAM**，即可将实测读写带宽从 `45–49 MB/s` 提升至 **`61.5–62.4 MB/s`**（**+30% ~ +35%**）。

---

## [v2.1 — `fast_131m_cal`] — 2026-12-21 (`8fb6623`, `bab792b`)
### 变更与原因
- **默认高速档切至 131.25 MHz 严格合规 + 56 点 360° 上电动态 MMCM 细相移校准**：
  - *原因*：133.33 MHz 超出 ESP-PSRAM64H 标称 133 MHz 约 0.25%，且静态 135° 相移无法自动适配板间/飞线/工艺偏差；改用 `MULT=21, DIV=8`（131.25 MHz）并保留 133.33 MHz 可选参数，上电扫描 56 点自动锁眼图中心。
- **保留顶部 1 KB `[0x7FFC00, 0x800000)`**：
  - *原因*：将上电相位训练（128 B @ `0x7FFD00`）与自测（256 B @ `0x7FFC00`）隔离出用户区，避免污染用户数据；`psram_axi4_wrap` 与 `psram_usb_bridge` 统一施加 `USER_ADDR_LIMIT=0x7FFC00` 保护/回绕。
- **Core & PHY 时序与并发加固**：
  - `psram_ctrl_core.v`：新增 `CLK_FREQ_HZ` 精确 Hz 计时、`EN_ACCEPT_ORDER=1`（基于 `w_reserved`/`w_older`/`AW+1` 半开区间重叠的同址 RAW/WAR 保序）、`wr_len`/`rd_len` 限幅、`drain_beats` 扩宽、`wr_done`/`wr_err`/`rd_err` 状态反馈。
  - `qspi_io_ddr.v`：移除 `din_r` 异步复位（避免 RX IOB 时序/综合冲突）。
  - `psram_phy_ddr.v` / `psram_phy_stream.v`：锁存 `l_fast_ddr` 防止单段中途切模式，按精确周期预算计算 `DATA_CLK_BUDGET` 与 `SEG_MAX_BYTES`。
- **AXI4 v2 轻量软核主存封装（`SPI_PSRAM_AXI4/psram_axi4_wrap.v`）**：
  - *原因*：修复 v1 非对齐/窄传输字节车道错误、写响应过早返回、并发 RAW/WAR 乱序与异常 `WLAST` 挂死问题；支持 32-bit 软核 `awsize/arsize`（1/2/4 B）Arm IHI0022H 车道对齐、保守 B 响应 + PHY 错误传播、`EN_HAZARD_BARRIER=1` 无死锁跨层屏障、`R_BAD` 零访存回 `SLVERR`。
- **顶层复位树、XDC 约束与硬门禁**：
  - 5-FF 异步置位/同步释放双域复位树与双 FIFO 联动复位；新增 `psram_sclk_out` 生成时钟及 `psram_sclk_out -> clk_rx` multicycle(2/1) 约束；`build_psram_usb3ip_exp.tcl` 增加 `WNS<0 || WHS<0 || DRC_ERR>0` 失败即退出门禁；修复 Vivado 2018.3 `program_psram_19e80da.tcl` 语法。
- **工程整理（`bab792b`）**：
  - 将早期未跟踪脚本归档至 `archive/legacy_usb3/`；`.gitignore` 排除 `release/*/host/` 与 `.worktree/`。

### 实测与验证结果（`fast_131m_cal`）
- **Vivado 2018.3（`xc7a35tcsg325-2`）**：`WNS = +0.600 ns`（`psram_clk` 域 `+1.509 ns`），`WHS = +0.036 ns`，`DRC_ERR = 0`，`0 Critical Warnings`，`0 Unconstrained Endpoints`，CDC 100% Safely Timed。
- **实板（`19E80DA` + 厘米级飞线，ESP-PSRAM64H `ID=0D:5D`）**：
  - 上电调相：`cal_win = 33/56`（**212.1° / ~4.49 ns** 眼宽），自动锁定 `ctr = 7`（`135° + 45° = 180°` 中心点），`cal_stat = 0x0F`。
  - USB3 8 轮 `8 MiB + 16 MiB`（192 MiB 写 + 192 MiB 读，按 `0x7FFC00` 回绕）：**16/16 ALL PASS**，WR **`44.94–49.02 MB/s`**，RD **`45.72–46.65 MB/s`**，`short = 0`。

---

## 资源占用分解（`fast_131m_cal`，`xc7a35tcsg325-2`）

| 层级 / 模块 | Total LUTs | Logic LUTs | LUTRAMs | FFs | RAMB36 | RAMB18 | 占 35T LUT 比例 |
|---|---:|---:|---:|---:|---:|---:|---:|
| **`u_core` (`psram_ctrl_core`)** | 443 | 387 | 56 | 200 | 0 | 0 | 2.13% |
| **`u_phy` (`psram_phy_ddr` + `qspi_io_ddr`)** | 257 | 257 | 0 | 162 | 0 | 0 | 1.24% |
| **PSRAM Core IP 合计（Core + PHY）** | **700** | **644** | **56** | **362** | **0** | **0** | **3.37%** |
| `u_bridge` (`psram_usb_bridge`) | 240 | 192 | 48 | 157 | 0 | 0 | 1.15% |
| `u_wr_fifo` + `u_rd_fifo` + Top（调相/自测/调试） | 362 | 314 | 48 | 595 | 0 | 0 | 1.74% |
| **PSRAM 子系统合计（不含 USB3）** | **1,302** | **1,150** | **152** | **1,114** | **0** | **0** | **6.26%** |
| `u_usb3`（USB3 测试架，非 IP 本体） | 6,636 | 6,405 | 201 | 5,600 | 20 | 2 | 31.90% |
| **全片合计（`psram_usb3ip_fast80_top`）** | **7,938** | **7,555** | **353** | **6,714** | **20** | **2** | **38.16%** |

> 对比历史发布包（Core + PHY / 子系统 / WNS / 实测 WR & RD）：
> - `release/compact_62m5`（62.5 MHz 单域）：`594 LUT / 359 FF` | 子系统 `857/853` | `WNS=+0.794 ns` | `25.4–26.1 / 24.7–24.9 MB/s`
> - `release/fast_80m`（80 MHz 2× PHY）：`552 LUT / 360 FF` | 子系统 `921/933` | `WNS=+0.210 ns` | `31.4–32.8 / 31.2–31.7 MB/s`
> - `release/fast_100m`（100 MHz 2× PHY）：`537 LUT / 361 FF` | 子系统 `898/922` | `WNS=+0.139 ns` | `38.5–40.5 / 38.5–39.3 MB/s`
> - `release/fast_133m`（133.33 MHz 静态 135°）：`537 LUT / 359 FF` | 子系统 `900/920` | `WNS=+0.064 ns` | `48.5–49.8 / 46.6–47.4 MB/s`
> - **`fast_131m_cal`（131.25 MHz 动态调相）**：`700 LUT / 362 FF`（新增保序与精确预算） | 子系统 `1,302/1,114`（含 56 点动态调相 FSM） | `WNS=+0.600 ns` | `44.9–49.0 / 45.7–46.7 MB/s`
