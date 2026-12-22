# AXI4 前端拆分与可插拔 Native 异步 CDC 桥实施计划

**日期**：2026-12-22  
**目标平台**：`xc7a35tcsg325-2` + ESP-PSRAM64H（Golden PHY + Core `131.25 MHz`, `BURST_BYTES=256`）  
**目标场景**：保持 PSRAM 侧 `131.25 MHz` 黄金链路零改动，允许 VexRiscv RV32GC / SoC 与 AXI4 前端跑在宽松的 `sys_clk`（80–100 MHz），并保留同频单时钟旁路零 CDC 开销。

## 1. 模块拆分与目录结构

```text
SPI_PSRAM_AXI4/
├── psram_axi4_to_native.v   # 纯 AXI4 <-> Native 协议前端（运行在 sys_clk，无 u_core 例化）
├── psram_native_cdc.v       # 可插拔 Native 异步 CDC 桥（sys_clk <-> ram_clk，复用 async_fifo.v）
├── psram_axi4_wrap.v        # 向后兼容单时钟顶层（直连 psram_axi4_to_native -> psram_ctrl_core）
└── psram_axi4_async_wrap.v  # 异频双时钟顶层（sys_clk 前端 -> psram_native_cdc -> ram_clk u_core）
```

### 接口契约
- **`psram_axi4_to_native`** 暴露标准 `psram_ctrl_core` Native 端口：
  - Write：`wr_addr[AW-1:0]`, `wr_len[LEN_W-1:0]`, `wr_data[31:0]`, `wr_valid`, `wr_ready`, `wr_done`, `wr_err`
  - Read：`rd_addr[AW-1:0]`, `rd_len[LEN_W-1:0]`, `rd_req`, `rd_accept`, `rd_data[31:0]`, `rd_valid`, `rd_ready`, `rd_err`
  - Status：`init_done`（在 `psram_axi4_async_wrap` 中可由外部 `user_ready` / 校准完成信号门控）
- **`psram_axi4_wrap`** 保持与现有 100% 相同端口与参数，原有 `tb_l3_axi4` / `tb_l3_axi4_zerostrb` / `tb_axi4_p0_regression` / `tb_axi4_b256_perf` 无需修改即可直接回归。

## 2. 关键正确性加固（吸收 GPT-6.3 medium 审计结论）

1. **消除 `tx_seq` 5-bit 回绕风险（改为显式 4-bit 依赖位图）**
   - 原 v3.0 使用 5-bit 循环序号 `tx_seq` 比较 AW/AR 年龄，若某笔 AW 长期等待 WDATA 而另一侧连续完成 >15 笔非重叠 AR，`diff[4]` 会翻转导致年龄误判。
   - **改造**：在 AW 握手瞬间，记录 `awq_dep_ar[aw_slot]` = 当前所有活跃且区间重叠的 AR 槽位 4-bit 位图（若同拍有 AR 握手，按 AW 先于 AR 不计入该同拍 AR）；当某 AR 槽位全部 chunk 均完成 `rd_accept` 出队时，清除所有 `awq_dep_ar[*][ar_slot]`。
   - 同理在 AR 握手瞬间，记录 `arq_dep_aw[ar_slot]` = 当前所有活跃、合法、尚有未推送写段且区间重叠的 AW 槽位 4-bit 位图（若同拍有 AW 握手且重叠，计入该同拍 AW）；当某 AW 槽位完成全部写段推送（`awq_col_done && awq_segs_unpushed == 0`）或标记 `awq_bad` 时，清除所有 `arq_dep_aw[*][aw_slot]`。
   - **收益**：彻底消除任何序号回绕可能，无论事务存活多少万拍都严格精确，且比 5-bit 减法比较器更省 LUT。

2. **在飞写段 4-Credit 硬限流（防 `inf_aw_slot[0:3]` 在 CDC 下溢出）**
   - 在 `psram_axi4_to_native` 写推送器启动新段前增加条件 `((inf_wr_ptr - inf_rd_ptr) < 3'd4)`（4 个在飞写段 credit）。
   - 配合 `psram_native_cdc` 的 8 深 `WR_CPL` 异步 FIFO，确保无论 `WDATA` FIFO 多深，在飞未完成写段永不超过 4 笔，既杜绝 `inf_aw_slot[0:3]` 覆盖，又保证 `WR_CPL` 异步 FIFO 永不溢出（`psram_ctrl_core` 的 `wr_done` 无需反压）。

3. **4 路 Native 异步 CDC 架构（`psram_native_cdc.v`）**
   - 全部复用已验证的 `rtl/common/async_fifo.v`（`FWFT=1`，分布式 LUTRAM）：
     1. **`u_cmd_fifo`**（SYS → RAM，`DW = 1 + AW + LEN_W` = 33 bit，`AW = 3` / 深度 8）：统一 `{is_write, addr, len}`，**严格维持 WR/RD 跨域顺序，彻底杜绝独立读写 FIFO 造成的 RAW/WAR 反超**。
     2. **`u_wdata_fifo`**（SYS → RAM，`DW = 32`，`AW = $clog2(WDATA_DEPTH)`，256B 下 128 深 / 32B 下 32 深）：容纳 >= 2 个完整最大写段。
     3. **`u_rdata_fifo`**（RAM → SYS，`DW = 33` = `{rd_err, rd_data[31:0]}`，`AW = $clog2(RFIFO_DEPTH)`，256B 下 128 深 / 32B 下 32 深）：每拍错误标志与读数据绑定跨域。
     4. **`u_wcpl_fifo`**（RAM → SYS，`DW = 1` = `wr_err`，`AW = 3` / 深度 8）：捕获 `ram_clk` 单拍 `wr_done` 脉冲，防止快→慢时钟漏脉冲。
   - **SYS 侧整段写提交协议**：
     - 写段首拍检查 `!cmd_full && !wdata_full`（首拍锁存 `addr`/`len`），逐拍写入 `u_wdata_fifo`；
     - 写段**最后一拍**写入 `u_wdata_fifo` 的**同拍**，将 `{1'b1, addr, len}` 压入 `u_cmd_fifo`（保证写数据全部入队后才提交命令，且读命令在写段收齐期间暂停入 `u_cmd_fifo`，避免同拍竞争）。
     - 若某拍无活跃写段且 `s_rd_req && !cmd_full`，将 `{1'b0, rd_addr, rd_len}` 压入 `u_cmd_fifo` 并拉起单拍 `s_rd_accept`。
   - **RAM 侧严格按序消费**：
     - 从 `u_cmd_fifo` 队头取命令：
       - 若 `is_write == 1`：按 `ceil(len/4)` 拍逐拍检查 `!wdata_empty && m_wr_ready` 将数据送入 `psram_ctrl_core`（防 CMD 先于 WDATA Gray 指针可见造成的半包错位），末拍完成后才弹出 `u_cmd_fifo`；
       - 若 `is_write == 0`：保持 `m_rd_req = 1` 直至收到 `m_rd_accept` 才弹出 `u_cmd_fifo`。
     - `m_rd_valid && !rdata_full` 写入 `u_rdata_fifo`；`m_wr_done` 无条件写入 `u_wcpl_fifo`（由上游 4-credit 保证不溢出）。
   - **状态信号与复位**：
     - `init_done`、`cal_pass`、`dbg_info[7:0]` 经 2-FF `ASYNC_REG` 同步至 `sys_clk`；
     - `psram_axi4_async_wrap` 接受 `sys_rst_n` 与 `ram_rst_n`，并在桥端要求双域复位同步释放，待同步后的 `init_done_sys` 为高才开放 `AWREADY`/`ARREADY`。

## 3. 验证与综合验收标准

1. **原有 9/9 ModelSim 回归零退化**（通过 `psram_axi4_wrap` 单时钟旁路）。
2. **新增异频 ModelSim 回归 `sim/tb/tb_axi4_native_cdc.v`**（`sys_clk = 83.33 MHz` / `100 MHz` vs `ram_clk = 131.25 MHz`，真实 `psram_phy_ddr` + `psram_qspi_model`，`BURST_BYTES=256`）：
   - **T1/T2**：4 KB 流水写/读吞吐实测（目标 >= 60.0 MB/s，0 协议错）；
   - **T3**：连续 >8 笔短写段背靠背（测试 4-credit 限流与 `inf_aw_slot` / `WR_CPL` 无溢出、BID/BRESP 逐笔正确）；
   - **T4**：超过 20 笔混合非重叠 AR + 长延迟 AW + 同地址重叠 RAW/WAR（验证显式 4-bit 依赖位图零回绕、统一 `CMD` FIFO 零反超）；
   - **T5**：VexRiscv 64B `WRAP` 全 16 偏移 + 随机反压 + `RREADY=0` 下 WAR 非死锁；
   - **T6**：`wr_err` / `rd_err` 跨域传播校验（验证 `BRESP=SLVERR` / `RRESP=SLVERR` 精准对齐）。
3. **Vivado 2018.3 OOC 综合**：
   - `psram_axi4_async_wrap`（`sys_clk=100 MHz`, `ram_clk=131.25 MHz`, `BURST_BYTES=256`）实现 0 Errors / 0 Critical Warnings、双时钟域 WNS > 0、0 BRAM。

## 6. 审查闭环与实测验收结果（2026-12-22）
- **双轮审查闭环**（GPT-6.3 medium + 云端子代理 `RTL CDC Plan Auditor`）：已将全部 P0/P1 项合入实现——SYS 侧末拍（含单拍写）`s_wr_ready` 同步门控 `!wdata_full && !cmd_full`、4-bit 无回绕依赖位图（清除优先于捕获 + 同拍 AW 优先）、4-credit 硬限流、RAM 侧逐拍 `!wdata_empty` 抗 Gray 偏斜、`m_rd_req` 门控 `!m_rd_accept`、统一复位域异步置位同步释放约束、Vivado Gray CDC `set_max_delay -datapath_only 7.5 ns`。
- **ModelSim 10/10 全通过**：`tb_axi4_native_cdc`（`83.33 MHz <-> 131.25 MHz`, `BURST_BYTES=256`）实测写 `60.46 MB/s`、读 `60.94 MB/s`，16 笔连续单拍短写、24+ 笔混合 RAW/同拍 AW+AR、64B WRAP 全 16 偏移 + `RREADY=0` WAR 非死锁、`wr_err`/`rd_err` CDC 传播均 0 错误。
- **Vivado 2018.3 OOC 综合（`xc7a35tcsg325-2`, `100 MHz <-> 131.25 MHz`, `BURST_BYTES=256`）**：总计 `3,365 LUT` / `2,711 FF` / `0 BRAM`（`u_native_cdc` 仅 `523 LUT` / `268 FF`），`sys_clk` WNS = `+2.211 ns`，`ram_clk` WNS = `+0.555 ns`，跨时钟 `sys->ram` WNS = `+0.892 ns`，`ram->sys` WNS = `+5.154 ns`，`No ASYNC_REG = 0`，`0 Errors / 0 Critical Warnings`。
