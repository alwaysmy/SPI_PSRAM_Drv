# QSPI PHY 选型与复用报告（2026-09-06）

> 结论：**采用 EF_PSRAM_CTRL 引擎（Apache-2.0）打补丁复用**，配自写薄适配器与可复用 IO 层，
> L3 全线上回归 PASS。本文记录调研过程、上游缺陷、补丁清单与本层抓出的新 bug。

## 1. 候选调研

| 候选 | 许可 | 结论 | 原因 |
|---|---|---|---|
| [schang412/verilog-spi](https://github.com/schang412/verilog-spi)（已克隆 ref/） | MIT | ❌ 弃用 | 通用字级 SPI master（AXIS 接口）：**单线**（无四线）、无事务中途方向切换、CS# 按字翻转——无法表达 PSRAM"cmd+addr+dummy+data 单 CS# 多段"事务。注：alexforencich/verilog-spi 不存在（搜索误导），该仓库为 schang412 所有 |
| [oscc-ip/psram](https://github.com/oscc-ip/psram)（已克隆 ref/psram_oscc） | MulanPSL-2.0（Efabless 衍生） | ❌ 弃用，留作参考 | 目标是 **OPI 八线 DDR**（io_en[7:0]+DQS），非 QSPI x4；其 FSM 的 TCSP/tCHD 保护、latency 配置是好的模式参考 |
| ZipCPU/qspiflash | GPL-3.0 | ❌ 未采纳 | 许可传染性 + flash 导向（无 PSRAM 事务语义） |
| **EF_PSRAM_CTRL**（ref/ 本地，[efabless](https://github.com/efabless/EF_PSRAM_CTRL)） | **Apache-2.0** | ✅ **采用** | 本就照 QSPI PSRAM（ISSI WVS 系列）设计；sck=clk/2 正合 1:2 gear；wait_states=dummy；读写语义正确；dout/douten/din 分离天然配 IOBUF 层 |

## 2. 上游缺陷（检读 + 仿真确认）

| # | 缺陷 | 后果 |
|---|---|---|
| U1 | 9F 无条件发 24bit 假地址 | 采到 ID 第 3~6 字节，KGD(第1字节)不可达 → init 必失败 |
> **【2026-10-19 更正】** U1 结论错误：datasheet 要求 9F 后必须有 24bit 地址阶段，上游发地址是**正确**的。
> "采到 ID 第 3~6 字节"是**自写仿真模型漏掉地址阶段**造成的假象（模型在命令后立即输出 ID）。
> 据此打的 [P1] `no_addr` 补丁才是上板读不到 ID 的确定性根因。详见
> `doc/14_PSRAM读ID失败静态定位_20261019.md` §1/§3。
| U2 | 最后 sck 上升沿同拍拉高 ce_n | tCHD≥20ns 在 clk>50MHz 时违规 |
| U3 | 数据捕获上界 `<=final_count` | 越界写 data[size]：仿真忽略、**综合回绕破坏 data[0]** |
| U4 | sck 由 `~ce_n` 门控 | done 提前撤销后 sck 恢复翻转，事务间残留悬空边沿，从机错相位采样（仿真实锤） |
| U5 | AHBL wrapper 模块名大小写不一致 | 上游回归 Makefile 无法编译 |
| U6 | 上游回归 SPI 模式字节写失败（仅首字节落盘） | AHBL wrapper 字节通道问题；本项目数据走 QPI 不受影响，记录备查 |

## 3. 补丁清单（rtl/phy/qspi_engine_ef.v，源头注释已标）

- **P1** `no_addr` 输入：跳过地址阶段（9F 专用），采到 ID 0~3 字节
  > **【2026-10-19 更正】** 该补丁是错误修复，已撤销：9F 必须保留 24bit 地址阶段（datasheet Fig.12），
  > 改为读 MFID+KGD 2 字节（`no_addr=0`、`e_size=2`）。见 `doc/14` §3 D-01。
- **P2** tCHD 加固：done 后 ce_n 保持 2 clk 再拉高
- **P3** 捕获上界改 `< final_count`
- **P4** 文件尾恢复 `default_nettype wire`
- **P5** sck 门控改 `state==BUSY`：每笔事务 sck=0 干净起步（tCSP=1 clk），事务间零残留边沿
- **P6** 数据相位参数化扩展：DATA_BYTES=32（默认），data_i/data_o 扩 256 位，size 1..32，
  counter 扩 9 位；发送按字节 lane 动态部分选择（字节 0 先上线、字节内高位 nibble 先行），
  接收按 lane 捕获 + generate 常量索引拼接

## 4. 本层新代码抓出的 bug（L3 仿真价值实证）

1. **qspi_io 三态写成向量整体条件**：douten 非零时 4 位全部驱动力，与芯片模型在 io[1] 冲突出 x → 改逐位三态
2. **适配器 wbyte_ready 的 assign 丢失**（重构遗留）：output 悬空为 Z，iverilog 不报错，core 永远等不到 ready → 补 assign
3. **适配器写字节 lane 方向反了**：引擎 `data_i[7:0]` 是线上首字节（小地址），累加器却把首字节推上高位 → 读回整体字节旋转；改按 lane 就位
4. **[P6] QPI 地址基准回绕**：重写时 QPI 地址段误用 `-8` 基准（QPI 地址在 counter 2..7），9 位回绕产生 X 地址段，模型 addr_reg=X、写数据全部丢失 → QPI/QSPI 各用正确基准
5. **[P6] 发射序颠倒**：MSB 先行让 data_i 最高字节（addr+31）先上线，PSRAM 线性突发要求 addr+0 先发 → 改字节 lane 序（字节 0 先上线、字节内高位 nibble 先行）
6. **[P6] always @* 对数组变长索引不敏感**：data_o 拼接块停在初值全 X → 改 generate 常量索引逐位 assign

## 5. 交付物（模块级）

```
rtl/phy/qspi_engine_ef.v   补丁版 QSPI/QPI 引擎（Apache-2.0，修改已注释）
rtl/phy/qspi_io.v          可复用 IO 层（SIM_BEHAVIORAL=行为三态 / 否则 Xilinx IOBUF×4）
rtl/phy/psram_phy_ef.v     适配器：doc/03 §1.1 事务契约 ↔ 引擎（4B 分块/9F 处理/tCPH 守卫）
sim/tb/tb_l3_phy.v         L3 全线上回归（tb_l2_proto 换 DUT 零修改 + T4 变长用例）
```

## 6. 性能（[P6] 后实测，BENCH 探针统计 sclk 边沿）

| 事务 | 实测 sclk | 组成 | 效率 |
|---|---|---|---|
| 纯命令（66/99/35） | 9 | 8+1 | - |
| 9F 读 ID | 41 | 8+32 | - |
> **【2026-10-19 更正】** 41=8+32 是错误 no_addr 补丁下的数值；正确帧为 48 = 8 cmd + 24 addr + 16 data，
> 见 `doc/14` §3 D-01。
| 32B 写（38） | **72** | 2+6+64 | **89%** |
| 32B 读（EB） | **78** | 2+6+6dummy+64 | **82%** |

- 50MHz sclk：读 ≈ **20.5MB/s**、写 ≈ 22.2MB/s（此前 4B/CS# 只有 12.5MB/s——四线带宽 25MB/s 被每 4B 重发的 cmd+addr 开销砍半）
- 108MHz sclk：读 ≈ **44MB/s**
- tCEM：最长事务 1.56µs（32B 读 @50MHz）≪ 8µs 标准档，< 3µs APS 扩展档 ✓

## 6b. 仿真模型说明（v1.1，2026-09-06 审计后）

`sim/model/psram_qspi_model.v` 为**本项目自写**的行为模型（非厂商 IP），依据三份本地 datasheet
（LY68L6400 v1.2 / APS1604M v3.1 / ESP-PSRAM64H CN）的命令真值表与 AC 时序表编写。
**审计结论**（逐条对表核对）：命令集/等待周期（EB=6、0B=8/4、03=0）/QPI 6nibble 地址/9F 输出结构/
66-99 配对/模式违例检查 全部一致；修复 4 项物理从机层缺口升级 v1.1：
1. io 三态改逐位（原向量条件在 9F 时 4 位全驱动）；
2. 补 **tCPH/tCHD 断言**（原仅 tCEM）——引擎 P2 tail(≥60ns)/适配器 guard(≥40ns) 实测通过；
3. 补 **tACLK 延迟**（读数据下降沿后 TACP_NS=6ns 上线 + tHZ 释放），引擎采样对齐经回归确认不受影响；
4. 补 **C0 wrap-32 切换与地址回卷**（108MHz 升级路径的模型铺垫）。
局限仍在：不建驱动强度/IO 负载/VCC 频率档/内部刷新（对主机透明）；与 DUT 同源理解有"共谋"风险，
缓解：三方 datasheet 交叉核对 + 上游 EF 回归（Microchip 23LC1024 官方模型）旁证 + L5 上板 ground truth。

- 上游回归基线：QPI 读写 PASS；SPI 字节写失败属 U6（不阻塞）。

## 7. 验证状态

全量回归（iverilog + xvlog 2023.1 双编译）：**L0 / L1 / L1-BAD / L2 / L3-Native / L3-AXI4 / L3-PHY 全 PASS**，
模型协议断言（tCEM/命令合法性/QPI 模式）0 违例。
剩余：M2 波形对拍（psram_phy vs ref_phy 同输入序列引脚 diff，可选加强）、M3 综合 STA、M4 上板。
