# QSPI/SPI（含 QPI）PSRAM 开源 RTL 控制器调研

> **文档版本 v1.2.2（2026-11-22）**（含 v1.2 参数级勘误 + v1.2.1 二次复核 + v1.2.2 第三方复核补正）。v1.0 为主体调研；v1.1 针对「多时钟域 / 是否纯 QSPI / 速率与跨页降频 / 是否要动态调整时钟」四问做了定向补检并回写正文；**v1.2 为参数级勘误**，依据对原厂 PDF、RTL 源码与逐条复算的独立复核，修正 7 处会导致 RTL 行为错误或约束过松的字段（KGD 判据、Exit QPI 命令、LY68 频率版本、tCEM 分档、单笔带宽算术、16Mbit 页大小、Read ID 频率上限）。新增一手证据 [33]–[41]，逐条核实记录见**第十一章**。第九、十章保留补录过程与证据链，正文与附录冲突处一律以正文为准。
>
> **v1.2.1（二次独立复核，2026-11-22）**：对第十一章的 7 条判定再做一轮原厂 PDF / raw RTL / 数值复算的交叉验证，结论为 **7 条全部成立**，其中 2 条需收紧边界、2 条证据等级微调：乐鑫 Table 6-1 已读到一手原文[42]；LY68「DFN 144MHz」未在一手手册复现、降级为经销商口径[43]；E2 严重度建议由「中」升为「严重」；[34] 的 Change Log 2.6（3µs）本轮 PDF 未抓取成功，标注为未独立复现。新增证据 [42]–[46]，详见第十一章 **O 节**。

> **v1.2.2（第三方复核补正，2026-11-22）**：对 v1.2.1 再做一轮独立核实（GitHub 实时 API + 本机 5 份原厂 datasheet 文本 + `ref/EF_PSRAM_CTRL` 源码 + 逐项复算），**E1–E7 主体已全部落地**，另补正 4 处——① 第四章「其二」三模式表的 **1-1-4 地址相位线宽写错**（原按 4 线 6 SCK 计，实为 1 线 24 SCK，合计 46 SCK / 460ns / 8.70MB/s）；② APS tCEM 的 **3µs 已由 v3.1 一手 AC 表复现**（[35] 的 4µs 属 Rev2.6 前旧值）；③ 4 条引用域名拼写（`gitgub.com`/`guthub.com`/`github.org`/`github.co.uk`）改回 `github.com`；④「api.github.com 不可达」前提过期，已标注 API 实测可达。核实记录见 `doc/17_开源调研核实报告_20261122.md` §7。

## 摘要

结论先给：**有人做了，但“开箱即用、带仿真/上板、AXI4 从接口内存映射”的成熟 QSPI PSRAM RTL 只有一个半候选，类 FIFO 流式原生接口基本是空白；且几乎所有开源核都是「单时钟域 + 同源分频」，没有一个做成独立总线时钟 + 异步 FIFO 的真 CDC。**

1. 最接近需求的是 efabless 的 EF_PSRAM_CTRL / EF_PSRAM_CTRL_V2（Apache-2.0，Verilog），按 ISSI IS66WVS4M8ALL 设计，支持 SPI/QSPI/QPI、读写命令与 dummy 可寄存器配置，官方提供 AHB-Lite 与 Wishbone 两种 wrapper，约 800 cells，是 AHB 路线唯一可直接移植的基线；但它只做过 Microchip M23LC1024 的 SPI/QPI 仿真验证，未见 FPGA 上板报告[1]。
2. AXI4 路线有两个中文/开源社区仓库：retroSoC/psram（MulanPSL-2.0，SystemVerilog，声明支持 SPI/QPI/OPI 三模式 + AXI4 + 自带 4bit PSRAM 模型）[2]；以及 AccurateRTL 的 lio_qspi_axil（AXI4-Lite 寄存器口做 QSPI PSRAM 内存映射）。两者均无公开板级验证，retroSoC 仓库 README 未写目标型号与频率，落地前必须自己补约束与回归。
3. 类 FIFO（valid-ready / AXI-Stream）原生接口：公开仓库里**未发现**任何以流式接口为主端口的 QSPI PSRAM 控制器；现有一例是个人笔记把 async FIFO 插在自研 AHB2QSPI 桥与 104 MHz QSPI PSRAM 之间做 CDC，作者自述尚未集成进桥[9]。工程上只能“AXI/AHB 从口 + 内部 FIFO”或“自包一层 stream→AXI”实现。
4. LiteX 生态已有可用路径：xobs 的 haddecks `spi_ram.py`（Migen/nMigen）被社区合入 litex-boards，让 QSPI PSRAM 以“伪 SPI Flash”形式进 Wishbone 地址空间，有人在 APS6404L-3SQR-SN 上以 dummy=6 跑通[3]。SpinalHDL/Amaranth/Chisel/OpenCores 侧未发现专用 QSPI PSRAM 核（OpenCores 热门 SPI 类 IP 只有 Quad SPI Flash Controller）。
5. 网上大量标题写“PSRAM 接 AXI”的中文技术文，正文其实是 HyperBus（RWDS、DDR、W958D/Winbond）实现[10]，与本文目标器件引脚/命令/时序完全不同，选型时务必先排除。
6. **多时钟域与模式纯度（v1.1 新增）**：EF_PSRAM_CTRL_V2 的 AHBL wrapper 只有 `HCLK` 一个时钟口、运行时可改的是 `wait_states` 而非 SCK 频率；retroSoC/psram 的 `Programmable prescaler ... can be changed ongoing` 是开源里唯一的运行时分频机制，但 README 同时写明 `Static synchronous design`，仍属同源同步分频。真·独立 AXI 时钟 + 异步 FIFO 只见于商业 IP（Arasan `Separate AXI clock` + `Return Async FIFO`[22]）与那篇未集成的个人 CDC 笔记[9]。模式上也不「都是 QSPI」：纯 QSPI/QPI PSRAM 语义仅 5 个项目，retroSoC 混了 OPI/DDR，其余多为通用 QSPI NOR 引擎。详见第五、十章。
7. **速率与跨页（v1.1 新增，v1.2 修订）**：133MHz 只在「32B Wrap Burst + 不跨页 + 电压/料号匹配」时成立；Linear/跨页一律 84MHz，且**单次 burst 最多跨一次页边界**[25]。经销商料号表把常见 3.0V 的 `APS6404L-3SQR-SN` 标为 84(SDR)、只有 1.8V `-3SQN-*` 标 133(SDR)[26]，写 SDC 前必须按料号后缀查原厂 Ordering Information。**LY68L6400 现行 Rev1.2 已升到 133MHz（非跨页）/ 84MHz（跨页），文档此前沿用的 100MHz 是旧 Rev0.4 口径**[33]。**tCEM 不是全族统一 8µs**：LY68 Rev1.2 与 APS6404L-3SQR standard 档为 8µs，但 **APS1604M extended（105°C）档为 3µs**（旧版 4µs）[34][35][36][37]，用 8µs 跑该档超限 2.67×——`CS_LOW_MAX_CYC` 必须按料号+温度档参数化。
8. **「要不要调时钟」的结论（v1.1 新增）**：方向对，但成熟解法不是运行时切主频，而是「固定一个安全 SCK 档 + 按 tCEM/页边界切事务 + 运行时调采样相位 +（可选）双分频档仅在事务边界 glitch-free 切换」。RP2350 QMI 的 `MAX_SELECT / MIN_DESELECT / COOLDOWN / PAGEBREAK / RXDELAY` 五字段协同、STM32 OCTOSPI 的 `CSBOUND / MAXTRAN`、CAST 的可编程 delay line 是三条独立验证过的工程路径[25][27][29]；理论估算（QPI 4-4-4、14 SCK 开销、CS# 高插 4 SCK）133MHz Wrap32 逐 32B 切片约 52MB/s、84MHz Linear 按 8µs 切约 41MB/s，前者快约 25% 却无法跨页连续；**这两个数字是按手册时序算的，不是板级实测**。详见第十章 J 节与第六章层次六。
9. **v1.2 参数级勘误（会直接改变 RTL 行为，优先级最高）**：① 表7 原写「KGD=55h PASS」**判据写反**——LY68 Rev1.2 Table 4、APS1604M-3SQR Table 6、APS6404L-SQRH v3.8 Table 3、ISSI Rev.A2 §6.1 四份手册一致为 **55h('b0101_0101)=FAIL / 5Dh('b0101_1101)=PASS**，照原文会把未测/坏 die 判为合格[33][35][36][38]；② EF 的 `xqpi_cmd` 复位值 **RTL 为 8'hF5**（`EF_PSRAM_CTRL_AHBL.v:203`），README 寄存器表标 0xFE 属文档陈旧值，器件手册 Exit QPI 亦为 F5h[39]；③ QPI 单笔 32bit 读为 **22 SCK / 220ns / 18.2MB/s@100MHz**，原文 70 SCK / 45MB/s 是「1-1-1 全单线计数 + Mbit/s 误标成 MB/s」的双重错误；④ **APS1604M 页大小 512B**、wrap 长度可配 16/32/64/512，与 64Mbit 档 1024B/32B 不同[34][41]；⑤ **9Fh Read ID 有硬限速**：APS 家族 SQR 系列 SPI ≤33MHz、QPI 多为 N/A，上板高频读不到 ID 即此坑（LY68 Rev1.2 例外，标 133MHz；APS1604M v2.8 与 ESP-PSRAM16H 另有 QPI Read ID 章节）[33][35][36]。逐条证据与判定见第十一章。

## 一、范围界定与排除项

本报告的目标器件严格限定为 6 引脚（CE#、SCLK、SIO[0:3]，部分含 DPD 复用）SDR 串行伪静态 RAM：ESP-PSRAM32/64（ESP32/S2/S3 常用，die 多为 APMemory 或 ISSI）、APMemory APS6404L-3SQR(-SN)、Lyontek LY68L6400SLIT、ISSI IS66WVS4M8ALL/BLL（及 IS66/67WVS 系列）与国产 pin-to-pin 兼容料。判定一个 RTL“算数”的三条硬标准：事务以 CS# 拉低开始、先发 8bit 命令（可选 24bit 地址）、数据阶段为 1 线或 4 线 SDR；无 RWDS/DQS；不需要控制器发刷新命令（刷新由颗粒内部完成，但要求 CS# 及时拉高）。

### 四类必须排除的东西

表1：易混淆但不属于本报告范围的接口

| 类别 | 代表器件 | 关键差异（与 QSPI PSRAM） | 处理 |
|---|---|---|---|
| HyperRAM/HyperBus | Infineon S27KL/S27KS、Winbond W958D | 8bit 双向 DQ + RWDS + CK/CK#，命令/地址/数据全 DDR，无逐字节命令码，48bit CA 字段 | 排除，即使仓库名含 psram |
| 并行/异步 PSRAM | CellularRAM、CY62167 类 | 16/8bit 并口地址数据总线 + WE#/OE#/ADV#，无串并转换 | 排除 |
| SPI NOR Flash 控制器 | MX25L6436F、S25HS01GT 类 QSPI 核 | 有 ERASE/WEL/状态轮询语义，无自刷新、无 C0h wrap | 仅作复用对比 |
| DDR/LPDDR/SDRAM | 各类 SDRAM 核 | 需 REFRESH/预充电/行命中管理 | 排除 |
| Octal/OPI PSRAM（邻近） | ESP32-S3 八线 PSRAM | 8 线、ESP32-S3 上强制 DTR（DDR），命令集不同 | 单列，不计入主结论 |

HyperBus 的差异不是“线多一根”而是协议族不同：英飞凌应用笔记明确 HYPERRAM 在 DQ[7:0] 上以 DDR 传命令/地址/数据，读数据边沿对齐 RWDS，1.8V 器件还需差分时钟[8]。这意味着 HyperRAM 控制器的 PHY（DDR 采样、RWDS 门控、ODT/驱动）无法降级复用给 QSPI PSRAM；反过来 QSPI 核也绝不能接 HyperRAM。CSDN 上《PSRAM接入AXI总线实战》一类文章标题泛化，正文出现“hb_rwds 必须用 Zynq HR bank 专用 IO”“Winbond W956 手册第23页”，可判定为 HyperBus 方案[10]——这是本次调研中最容易误导 RTL 工程师的信息源，引用前先看有没有 RWDS。

并行 PSRAM 同理：CSDN 多篇“verilog 编写 PSRAM 驱动”示例把 APS6404L 写成 16bit 双向数据总线 + WE#/OE# 状态机，属于作者张冠李戴，代码对 QSPI 颗粒完全不可用，本文不采信。

### QPI 不是 DDR，这点要先钉死

QPI（Quad Peripheral Interface）只是把命令和地址也放到 4 根线上发，时钟仍是单端 SDR、上升沿发送、下降沿后 tACLK 出数。APMemory、ISSI、Lyontek 三家手册的命令真值表结构几乎一致，这也是开源核能“一个状态机吃三家”的根本原因。唯一带 DDR 的是 Octal/OPI：乐鑫官方明确“Quad PSRAM only supports STR mode, while Octal PSRAM only supports DTR mode”[7]。所以任何宣称“QSPI PSRAM DDR”的仓库，要么讲的是 OPI，要么描述有误，评审时直接问这一句即可。

## 二、器件命令集与时序基线（RTL 约束来源）

三家目标器件的命令集高度同构，差异集中在最高频率、dummy 数和 wrap 默认值上；RTL 应把这些做成参数而非硬编码。下表由数据手册原文核定（一手）。

表2：APS6404L-3SQR / LY68L6400（Rev1.2）/ IS66WVS4M8ALL 命令与频率对照（v1.2 修订）

| 命令 | APS6404L-3SQR（3.3V） | LY68L6400 **Rev1.2**（旧 Rev0.4 见注） | IS66WVS4M8ALL（1.8V） |
|---|---|---|---|
| 03h Read | SPI 1-1-1，≤33MHz | SPI ≤33MHz，wait 0 | SPI 低速读 |
| 0Bh Fast Read | SPI ≤133MHz，8 dummy | SPI ≤**133MHz**（旧 Rev0.4 为 100MHz），8 dummy | QPI ≤84MHz，4 wait |
| EBh Quad Read | 1-1-4：6 dummy，≤133MHz | 1-1-4：6 dummy，≤**133MHz**（跨页 84MHz）；旧 Rev0.4 100MHz | 1-1-4 ≤104MHz；QPI 4-4-4 6 wait ≤104MHz |
| 02h Page Write | 1-1-1 | ≤**133MHz**（133MHz 档注 2「Linear burst is prohibited」） | 支持 |
| 38h Quad Write | 1-1-4，0 dummy | 1-1-4，0 dummy，≤133MHz | SPI/QPI 均支持 |
| 35h Enter QPI | 仅 SPI 态可发 | 仅 SPI 态可发 | 仅 SPI 态可发 |
| F5h Exit QPI | 仅 QPI 态可发 | 仅 QPI 态可发 | 仅 QPI 态可发 |
| 66h+99h Reset | 紧邻发出，回 SPI 待机 | 同左 | 同左，中间插任何命令即失效 |
| C0h Wrap Toggle | 默认 Linear 1K；可切 Wrap32 | 默认 Linear 1K；可切 Wrap32 | 默认 1024B；可切 32B |
| **9Fh Read ID** | **SPI ≤33MHz、QPI N/A**（SQR 系列手册命令表）[35][36] | **SPI ≤133MHz、QPI N/A**（Rev1.2 命令表）[33] | QPI 态下无地址、6 wait |
| **9Fh KGD 判据** | **55h=FAIL / 5Dh=PASS**（四份手册一致）[33][35][36][38] | 同左 | 同左（ISSI 措辞为 Not Passed Yet / Passed） |
| DPD 深掉电 | 本型号未见（见正文） | 本手册未见 | 有，B9h 进入，tDPDIN 后降至 Isb2 |

注（v1.2 改写）：APS6404L 手册 8.2 节口径为 133MHz@3.0V±10% / 109MHz@3.3V±10%（**仅 32B Wrapped Burst**）、**84MHz Linear Burst**；跨页 burst 最高 84MHz 且**单次 burst 只能跨一次页边界**[25]。⚠️ **料号坑**：经销商选型表把 3.0V 的 `APS6404L-3SQR-SN` / `-3SQRX-SN` / `-3SQR-ZR` 标为 **84(SDR)**，只有 1.8V 的 `-3SQN-SN` / `-3SQN-ZR` / `-3SQNX-SN` 标 **133(SDR)**[26]；Mouser 料号表则把 `-3SQR-SN` 标成「84MHz/133MHz」双档[33]，说明「84 是 Linear、133 是 Wrap32」的口径差异常被混写。**常见 3.3V SOP-8 的 -3SQR-SN 不要直接按 133MHz 落约束**，须按后缀查原厂 Ordering Information。国产 CSS6404LS-LI 同口径（133/109/84MHz、单次突发仅一次页面跨越）[30]。
**版本坑（v1.2 更正）**：Lyontek 官网现行 **LY68L6400 Rev1.2**（2023-05-23）命令表把 0Bh/EBh/02h/38h 全部提到 **133MHz**，注 1「133MHz max without crossing page boundary, 84MHz max when burst commands cross page boundary」、注 2「Linear burst is prohibited」（针对 133MHz 档）[33]；此前正文引用的 Rev0.3/0.4 是 100MHz 旧口径[6][16]，偏保守、低估一档，**不是器件上限**。ISSI 一列取自 ISSI 官网 Rev.A1 手册原文（IS66WVR4M8ALL Rev.A2 §6.1 另确认 KGD 55h=Not Passed Yet / 5Dh=Passed[38]）。
**页大小（v1.2 更正）**：64Mbit 档（APS6404L / LY68L6400 / IS66WVS4M8ALL）为 1024B；**16Mbit 档（APS1604M、ESP-PSRAM16H）为 512B**[15][34][41]，且 APS1604M 的 wrap 长度寄存器可配 **16/32/64/512**，不是只有 32B/1K。故 `PAGE_BYTES` 与 `WRAP_LEN` 都必须按 Read ID 参数化。
**Read ID 限速（v1.2 新增）**：9Fh 不是「随便发」的探测命令——APS6404L-SQRH v3.8 与 APS1604M-3SQR 命令表标 **SPI ≤33MHz、QPI N/A**[35][36]；LY68 Rev1.2 例外（SPI ≤133MHz、QPI N/A）[33]；APS1604M v2.8 有 §13.2 QPI Read ID（change log 2.16 追加 84MHz 上限）[34]、ESP-PSRAM16H 有 §11.2 QPI 读取 ID[13]，故「QPI 下 N/A」**不是全族通则**。工程上统一约束为「**读 ID 阶段先降到 ≤33MHz 且用 SPI 态**」，再按 ID 切高频。详细速率与切频论证见第十章 H/J 节；逐条核实见第十一章。

### 七条写进 RTL 就少踩坑的硬规则（v1.2 增补第六、七条）

第一，上电 150μs：VDD 到最低值后颗粒需 150μs 自初始化，期间 SCLK 保持低、CE# 保持高、SIO 全低；LY68L6400 还要求在 150μs 后、CE# 高期间给至少 1 个 clk 才算复位完成。复位序列 66h→99h 必须背靠背，QPI 态下要按 QPI 时序发（4 线），最稳妥是上电与异常恢复一律先用 SPI 态发复位。

第二，CS# 必须及时拉高，且有硬上限——**但 tCEM 不是一个常数**。APMemory 与 Lyontek 手册措辞一致：读写后不拉高 CE# 会阻断内部刷新直至 wordline 终止，长时间拉低直接丢数据。AC 特性表实测分档为[33][34][35][36][37]：

| 料号 / 温度档 | tCEM | 84MHz 折算 |
|---|---|---|
| LY68L6400 Rev1.2（标准） | **8µs** | 672 SCK |
| APS6404L-3SQR-SN（Standard grade） | **8µs** | 672 SCK |
| APS1604M-3SQR（Standard grade） | **8µs** | 672 SCK |
| APS1604M / APS1604M-SQR（**Extended, 105°C**） | **3µs**（Rev2.6 由 4µs 改 3µs；旧手册仍写 4µs） | **252 SCK** |
| ESP-PSRAM16H（用户提供，本环境未直接核到原厂 AC 表） | 8µs | 672 SCK |

这一条决定了 AXI 从口**不能**把一个超长 AXI burst 映射成一次超长 CS# 低电平——必须按 `CS_LOW_MAX_CYC = F_SCK × tCEM(料号,温度档)`、32B/页边界或固定拍数取最小来切事务，这是自研 wrapper 最常见的第一个 bug。**把 8µs 硬编码到 APS1604M extended 档会超限 2.67×**。另注：原文 v1.0/v1.1 把「CS# 高 ≥ tCEM」当作约束是概念错误，正确是「**CS# 低 ≤ tCEM**，且 CS# 高 ≥ tCPH（手册约 18–50ns）」。STM32 OCTOSPI 的 `DCR3.CSBOUND / MAXTRAN`、RP2350 QMI 的 `MAX_SELECT` 就是为这道闸存在的[25][27]。

第三，wrap 边界与跨页次数。C0h 在 Linear（默认，可跨 1K 页但降频到 84MHz）与 Wrap32（CA[4:0] 回绕）间切换。AXI 协议本身有 WRAP 突发类型，但实践中 master 多发 INCR；若控制器声明支持 AXI，正确做法是在内部按 32B 切分事务，而不是依赖 master 发 WRAP，否则 4-4-4 读跨 32B 边界时返回数据顺序错乱。**v1.1 追加**：Linear 模式下**单次 burst 仅允许跨一次页边界**[25]，所以「按 32B 切片」之外还要加一条「每事务最多跨 1 个 1K 页」的检查；跨页事务必须落 84MHz 档。

第四，读采样。所有厂家都是“CLK 下降沿后 tACLK（2–5.5ns）出数”，FPGA 侧推荐 SCK 由 DDR/ODDR 或反相时钟产生、下降沿采入后立即打一拍进本域，100MHz 以上不要靠组合逻辑采。

第五，DPD 只在 ISSI IS66WVS 系列明确存在（B9h 进入，返回需 66h/99h 复位）；APS6404L-3SQR 与 LY68L6400 的手册未定义 B9h，RTL 若做通用 DPD 必须按型号参数门控，否则对 AP Memory/Lyontek 颗粒发 B9h 是未定义行为。旁证：ESP-IDF 的 QSPI PSRAM 初始化路径同样只对识别到的特定 KGD/EID 组合发扩展命令，说明软件栈也是“按 ID 分支”而非无脑发。

第六，**KGD 判据不能写反**（v1.2 严重勘误）。Read ID 返回的 KGD 字节，**55h('b0101_0101) = FAIL / Not Passed Yet，5Dh('b0101_1101) = PASS**——LY68 Rev1.2 Table 4、APS1604M-3SQR Table 6、APS6404L-SQRH v3.8 Table 3、ISSI IS66WVR4M8ALL Rev.A2 §6.1 四份手册措辞完全一致[33][35][36][38]。手册还注明「Default is FAIL die, only mark PASS after all tests passed」。所以 boot FSM 里必须写成 `if (kgd == 8'h5D) pass else fail/重发 66h/99h`；v1.1 表7 写的「KGD=55h PASS」会把坏 die 判为合格，属会导致量产事故的反向判据。

第七，**9Fh Read ID 必须在 SPI 态、低速档发**（v1.2 新增）。APS 家族 SQR 系列命令表标 9Fh **SPI ≤33MHz、QPI N/A**[35][36]；LY68 Rev1.2 标 133MHz、QPI N/A[33]；APS1604M v2.8 / ESP-PSRAM16H 虽有 QPI Read ID 章节（前者 ≤84MHz）[34][13]，也不能按 133MHz 高频发。上板「9F 读不到 ID / 读到全 0」的第一嫌疑就是 init 阶段没降频或误在 QPI 态发 9F。统一做法：`ID_SCK ≤33MHz + SPI 1-1-1 + 复位后`，判完型再按料号切高频与 QPI。

### 软件栈只作时序参考，不是 RTL

乐鑫 ESP-IDF（esp_psram/MSPI 驱动）、Zephyr、Arduino-ESP32、esp-hal 里的 PSRAM 代码都是“配 MSPI 寄存器 + Cache 映射”，属非 RTL。可借鉴的是顺序：读 ID 判型 → 66h/99h 软复位 → 按型发 35h 进 QPI（或保持 1-1-4）→ C0h 定 wrap → 切高频。ESP32 官方口径是 PSRAM 与 Flash 并挂同一 SPI 总线、80MHz 时须占用 HSPI/VSPI，且 ESP-IDF 只认乐鑫品牌 ESP-PSRAM32/64[5]；ESP32-S3 则经 MSPI+Cache 访问，F4R4 组合支持 120/80/40MHz，八线 PSRAM 只能 DTR，120MHz 属实验特性且需温度相位校准[7]。这些数字对 FPGA RTL 的意义是“量产级时序余量参考”：乐鑫在 120MHz QSPI 上不敢上 DDR，个人 FPGA 核跑 100–133MHz SDR 已是合理上限。

## 三、逐项目清单（一手可核查）

下列每个仓库都给出 URL、许可与语言；凡本次未能读到 README 原文的字段一律写“未核实”，不做推测填充。读取方式说明：github.com 网页与 api.github.com 在本环境被拦截，仓库信息经 GitHub 镜像解析页与仓库页镜像核对，关键参数以镜像页正文为准；**【2026-11-22 二次核实补正】该前提在本机不成立：`api.github.com` 全部可达**，已用 API 复核全部 12 个被引仓库的存在性/License/语言/star/最后提交/commit 数（见 `doc/17` §6）；原文引用中的 `gitgub.com`/`guthub.com`/`github.org`/`github.co.uk` 均为拼写错误，已改回 `github.com`。标注“未核实”项建议工程师点开原链接二次确认。

表3：QSPI/QPI PSRAM 开源 RTL 项目总表

| 项目 | 许可/语言 | 主机接口 | 模式与器件 | 验证与活跃 |
|---|---|---|---|---|
| efabless/EF_PSRAM_CTRL(_V2) | Apache-2.0 / Verilog | AHB-Lite + Wishbone | SPI/QSPI/QPI，IS66WVS4M8ALL、M23LC1024 | 仅仿真；v1.0.8，2024-11 |
| retroSoC/psram | MulanPSL-2.0 / SV+Verilog | AXI4 从 | SPI/QPI/OPI，型号未写 | 自带4bit模型；81次提交，2024-12 |
| AccurateRTL/lio_qspi_axil | 未核实 / SystemVerilog | AXI4-Lite（寄存器式内存映射） | QSPI PSRAM，型号未核实 | 未核实；2024-09 更新 |
| xobs/haddecks（spi_ram.py） | 未核实 / Migen(nMigen) | Wishbone（伪装 SPI Flash） | LY68L6400×2、APS6404L | HAD2022 徽章上板；2022起，2024合入 |
| sylefeb/Silice qpsram | 未核实 / Silice→Verilog | UART 装载（无总线） | QPI PSRAM、QQSPI Pmod | mch2022/icebreaker/ULX3S 上板；2025更新 |
| RISCuinho/tang-nano-psram | 未声明 / Verilog | 顶层测试态（按钮+示波器） | Tang Nano 板载 PSRAM，QPI 宏可选 | Gowin 在线逻辑分析仪；入门级 |
| ytcheng-lab/Async-FIFO-Design-Notes | 未声明 / Verilog | async FIFO（CDC 中间件） | QSPI PSRAM 104MHz ↔ AHB 500MHz | 仅仿真，未集成进桥 |

### 3.1 EF_PSRAM_CTRL / EF_PSRAM_CTRL_V2（首选基线）

URL：https://github.com/efabless/EF_PSRAM_CTRL_V2 （旧版 efabless/EF_PSRAM_CTRL_OLD-DONT-USE 已废弃，勿用）。作者/组织：efabless（Efabless Caravel 生态）。License：Apache-2.0（镜像页 LICENSE 区确认）。语言：Verilog 约67% + Python（cocotb）约26%。

支持能力：按 ISSI IS66WVS4M8ALL-BLL 与 Microchip M23LC1024 设计，明确支持 SPI、QSPI（1-1-4）、QPI（4-4-4）三态；读命令、写命令、进/退 QPI 命令、wait state 数全部为运行时可写寄存器（rd_cmd 默认03h、wr_cmd 默认02h、eqpi_cmd 默认35h、**xqpi_cmd 复位值 8'hF5**、wait_states、mode{ qpi, qspi }），另有 enter_qpi/exit_qpi 触发寄存器。⚠️ **v1.2 勘误**：README 寄存器表把 `xqpi_cmd` 复位值写成 **0x000000FE**，但仓库 RTL `hdl/rtl/bus_wrapper/EF_PSRAM_CTRL_AHBL.v:203` 原文为 `XQPI_CMD_REG <= 8'hF5;`（同文件 200–203 行依次为 03h/02h/35h/F5h），全文检索 8'hFE 零命中[39]；且 LY68 / APS / ISSI 三家手册的 Exit Quad Mode 命令均为 **F5h**，FEh 属未定义命令。判定 README 表格为陈旧/笔误值，**设计以 RTL 的 F5h 为准**，v1.1 §3.1 照抄 README 造成与 §6「xqpi_cmd 改 F5h」自相矛盾，已修正。地址空间 0x0000_0000–0x07FF_FFFF 为数据区（上限8MB），0x0800_0000 以上为配置区，CPU 读写数据区即透明触发 SPI 事务，等效 XIP/内存映射。对外物理口为 sck/ce_n/din[3:0]/dout[3:0]/douten[3:0]（已拆好三态，FPGA 直接接 OBUF 即可）。面积约800 cells（旧版口径约500 cells）。

接口：官方给出 EF_PSRAM_CTRL_AHBL（AMBA AHB-Lite：HADDR/HWRITE/HSEL/HTRANS/HWDATA/HRDATA/HREADY/HREADYOUT）wrapper；旧版 README 另注明“two versions for both AHB and Wishbone (classical) buses”，即 Wishbone 版存在于旧 tag，V2 仓库以 AHBL 为主。无 AXI、无流式口、无 cache、无 DDR。

验证与完成度：官方自述“verified against the Verilog model of Microchip M23LC1024 for SPI and QPI modes only”——注意这是对串行 SRAM 模型的仿真，不是对 ISSI PSRAM 的仿真，更没有 FPGA 上板；Sky130 HD + OpenLane2 的综合面积表在 README 里仍为 TBD；cocotb UVM testbench 标 TBD。最新发布 v1.0.8（2024年11月27日）。已知限制：①单笔事务粒度等于总线单次传输，无 burst 合并，连续读吞吐≈每笔(命令+地址+dummy+数据)；②无自动复位/上电150μs延时/DPD/C0h wrap 逻辑，需由上层固件或外包状态机补；③只支持≤8MB（24bit 地址，正好覆盖64Mb/128Mb 颗粒，ESP-PSRAM64 8MB 卡线）。

判断：AHB 路线**可直接用**，改三处即可量产预研——加 por_cnt（150μs）+66h/99h 上电序列、把 wait_states 按“EBh+6/QPI+6”在切频时自动改写、在 wrapper 外层加 32B 事务切片保证 CS# 不长时间拉低。

### 3.2 retroSoC/psram（AXI4 路线唯一“声明完整”的候选）

URL：https://github.com/retroSoC/psram 。作者/组织：retroSoC（国内个人/小团队主导的开源 SoC IP 组织，同组织有 APB4 I2S、AXI4 SDRAM、QPI FRAM 等 IP）。License：MulanPSL-2.0（仓库页徽章确认）。语言：SystemVerilog 60.9% + Verilog 37.5%。

README 原文要点：“Support SerialRAM(SPI, QPI and OPI mode)”、“Programmable prescaler max division factor is up to 2^20, can be changed ongoing”、“Maskable overflow interrupt”、“Static synchronous design, Full synthesizable”，仿真用 VCS（make comp/run/wave），仓库含 model/ 目录（提交信息“feat: add simple 4bit psram model”）与 tb/。组织主页把该 IP 列为置顶，并在 SoC 规格中写“8-32MB(8MBx4) QPI PSRAM、32MB DDR OPI PSRAM”，IP 清单写作“QPI SDR FRAM/PSRAM”。目录含 doc/（datasheet.md）、rtl/（含 psram_axi4_fsm 类提交）。

接口：AXI4 从机（仓库标题即“An AXI4-based PSRAM Controller”），带溢出中断意味着内部有请求 FIFO/深度计数。频率、目标型号、wrap 处理、outstanding 深度、是否上板：README 未写，**未核实**（doc/datasheet.md 在镜像端返回空文件）。提交节奏：2024年6月至12月，共81次提交，之后无更新。

判断：这是唯一一个“AXI4 + QPI SDR + 开源许可 + 带仿真模型”三件套齐全的仓库，值得第一时间 clone 读 rtl/psram_axi4_fsm*.v 确认 burst 切分与 CS# 行为；但零板级证据、OPI 模式与 QPI 共仓易混淆（评审时确认 OPI 路径可综合关闭），定位为**要改**而非直接用。

### 3.3 AccurateRTL/lio_qspi_axil

URL：https://github.com/AccurateRTL/lio_qspi_axil （topic 页摘要：QSPI controller for Leningrad IO subsystem，“Can support memory map to QSPI PSRAM”，标签 axilite/qspi，SystemVerilog，2024年9月19日更新，2 star）。License、目标型号、仿真/上板情况：本次未读到 README 原文，**未核实**。

判断：架构上是“AXI4-Lite 寄存器口 + QSPI 状态机 + 地址译码成内存映射窗口”，适合 MCU 类轻量 SoC 挂 32bit 读；AXI4-Lite 无 burst、无 outstanding，做帧缓冲会吃不饱。作为“AXI-Lite 怎么包 QSPI PSRAM”的代码范例有价值，不作为高性能基线。

### 3.4 LiteX 生态：haddecks spi_ram.py（Python 生成 RTL，上板过）

来源（一手讨论）：LiteX issue #25 “Support the SPI RAM found on HAD badge”（https://github.com/litex-hub/litex/issues/25 ）。xobs 在 https://github.com/xobs/haddecks/blob/master/rtl/spi_ram.py 给出 Migen 实现，配套 sim/spiram.v 与 spi_ram_dual.py（双片交织）；machdyne 反馈“dummy=6 配 APS6404L-3SQR-SN 一次跑通”，suarezvictor 2023年2月把它补进 litex-hub/micropython 例程，并以 litex-boards commit b1df2c0 让 PSRAM“伪装成 SPI Flash”进映射，issue 于2024年7月31日随 #70 关闭。同议题里 machdyne 自述“长期尝试 LiteX 内存映射 (Q)SPI PSRAM 均失败”，侧面说明这类核在2022年前确属空白。

接口：LiteX Wishbone（经 SoCMemory/SPIFlash 映射），支持读+写内存映射，无 cache（LiteX CPU cache 另挂），SDR，频率取 sys_clk 分频（HAD 徽章实测档位未披露，按 APS6404L 口径 ≤133MHz）。板级：Hackaday MCH2022 徽章（双 LY68L6400）、QQSPI Pmod（32MB）均上板。License：haddecks 仓库未逐一核实。

判断：用 nMigen/Amaranth 体系的团队**可直接用**，且是唯一有“多人在不同板复现”背书的 QSPI PSRAM 内存映射 RTL；要 AXI 就在 Wishbone 侧挂 LiteX 自带 wb2axi 桥，代价是多一级流水延迟。

### 3.5 Silice qpsram、Tang Nano 例程、异步 FIFO 笔记（社区级）

sylefeb/Silice 仓库 projects/qpsram（https://github.com/sylefeb/Silice/tree/wip/projects/qpsram ）：QPI-PSRAM 写/读装载器，经 UART 先把数据灌进 PSRAM 再切换 bitstream 运行，在 mch2022 板载 PSRAM 与 icebreaker/icestick/ULX3S/ecpix5 + QQSPI Pmod 上验证，可导出 Verilog。无总线接口、无内存映射，属“工具型”而非“控制器型”；README 自述两个限制：传输被 Ctrl-C 打断即状态未知、QPI 下错误命令可能把颗粒锁进不可恢复态（FPGA 重下 bitstream 不会复位 PSRAM，必须断电）——这条坑对所有自研 RTL 同样成立，异常路径必须能发 66h/99h 救回来。最近提交2025年9–10月。

RISCuinho/tang-nano-psram（镜像可读页 https://git.codeproxy.net/RISCuinho/tang-nano-psram ）：作者自述“第一个 Verilog 项目”，用 Gowin 软件自带逻辑分析仪示波器验证，宏 QPI 开关；自测 QPI 读2字节18个时钟、SPI 读2字节24个时钟，读写后多加1个空拍以满足 tCHD（CS 释放距时钟边沿≥3ns）。这是 Gowin/Sipeed 板级最真实的“最小可跑”参考，但无总线封装，适合当 PHY 时序模板。

ytcheng-lab/Async-FIFO-Design-Notes（https://github.com/ytcheng-lab/Async-FIFO-Design-Notes ）：RISC-V SoC 里 AHB 500MHz 与 QSPI PSRAM 104MHz 跨域，FIFO 每槽存 {addr[31:0], data[31:0], size[2:0], write}，“Next Steps”写明“Integrate this FIFO into the actual AHB2QSPI bridge”“Evaluate write-thru vs buffered”——即作者自己也没做完。列它是因为这是本次唯一命中的、与用户“类 FIFO 流式”诉求直接相关的公开设计，可作为 stream 化封装的字段定义参考。

machdyne/qqspi 是 QQSPI Pmod（32MB，4×QSPI 器件、12-pin Pmod，Lone Dynamics Open License；KiCad 部分为 Apache-2.0），仓库同时含 `pcb/` 与 `rtl/`（Verilog 约 44.7%、Python 约 55.3%，11 次提交、14 star）[20]，并非纯硬件仓——其 `rtl/` 可当 QSPI PSRAM PHY 的最小参考；它也是 LiteX/Silice 两例上板的载体，采购验证板时可直接买[14][20]。

### 3.6 板厂与 FPGA 原厂：结论是“没有开源 QSPI PSRAM 参考设计”

Gowin 官方 IP 里名字带 PSRAM 的是“Gowin UHS PSRAM Memory Interface 2CH”，特征是 x8/x16 数据宽度、burst 16/32/64/2K、初始 latency 5/6/7、RWDS 类固定/可变时延语义——属 HyperBus 家族，不是 QSPI PSRAM，排除。Sipeed Tang Nano 20K 官方资料板载的是64Mbit SDRAM（SIP）+64Mbit QSPI Flash，并无 QSPI PSRAM；Tang Nano 4K 的 SIP 是 HyperRAM。这是“板厂例程找不到 QSPI PSRAM”的根因：高云系板子要么给 SDRAM 要么给 HyperRAM，QSPI PSRAM 只能外挂 Pmod/飞线，故只有 3.5 节社区自测例。Lattice/Intel/Xilinx 官方参考设计本次未发现面向 QSPI PSRAM 的开源 RTL（Intel/Xilinx 的“PSRAM”文档同样指 HyperRAM 或并行 CellularRAM）；商业 IP 倒很成熟（Arasan xSPI/PSRAM MASTER IP、CAST xSPI-MC 均提供 AXI4/AHB 从口 + WRAP 原生支持 + PSRAM/HyperRAM 通吃），可作为接口语义的“黄金参考”，但非开源。OpenCores 热门 SPI 类 IP 仅 Quad SPI Flash Controller；ZipCPU/qspiflash 是 Wishbone 的 SPI/Dual/Quad NOR Flash 核（LGPL，形式验证完备），作 PHY 复用基线见第六章。

## 四、对外接口维度拆解（RTL 工程师最关心的部分）

表4：各项目主机接口与 burst 语义对照

| 项目 | 主机口 | burst→SPI 切分 | 地址/字节使能 | 读延迟 | outstanding | wrap/刷新/仲裁 |
|---|---|---|---|---|---|---|
| EF_PSRAM_CTRL_V2 | AHB-Lite / Wishbone | 无，1次传输=1事务 | 32bit 地址，无字节使能 | 命令+Addr+wait+N | 不支持（HREADY 拉低背压） | 无 wrap 处理；无刷新逻辑；无仲裁 |
| retroSoC/psram | AXI4 从 | 未核实（需读 rtl） | 未核实 | 未核实 | 有溢出中断⇒有队列 | 未核实 |
| lio_qspi_axil | AXI4-Lite | 无 | 32bit 字 | 寄存器轮询或固定等待 | 无 | 未核实 |
| haddecks spi_ram.py | Wishbone（SDRAM/Flash 映射） | 按总线单拍 | 32bit，写按字节拼 4 线 | dummy=6（APS6404L） | 无 | 无；双片版做交织仲裁 |
| Silice qpsram | UART 流（非总线） | 定长块 | 偏移+长度 | 流式的字节吞吐 | 无 | 无，打断即锁死 |
| tang-nano-psram | 测试顶层 | 固定2字节 | 固定 | QPI 18clk/2B | 无 | 无 |
| Async-FIFO 笔记 | async FIFO（CDC） | 不适用 | 每槽 addr/data/size/we | 不适用 | FIFO 深度 | 只解决跨域，不含协议 |

从表中读出三件事。

其一，**“AXI4 从 + QSPI PSRAM”在开源界只有 retroSoC 一个完整声明**，且它把 OPI 塞进同一个顶层，说明作者目标是 ASIC/SoC 预研而非 FPGA 上板；AXI4 的 WSTRB 字节使能如何映射到“4 线写不支持掩码”这一根本矛盾（QSPI PSRAM 没有字节掩码，必须读-改-写或丢弃），README 回避了。任何自研/改造方案第一件要定的就是：WSTRB≠4'b1111 时是报错、还是读改写、还是要求 master 对齐 32bit 写。推荐约束为“只承诺 32bit 对齐访问，非对齐写返回 SLVERR”，与 Arasan/CAST 商业 IP 的做法一致（它们在 AXI 层收 WRAP，物理层仍按整字节发）。

其二，读延迟决定要不要 outstanding。**v1.2 重算，原文此处有两处算术错误**：按线宽逐段折算，读 32bit（4B）单笔的 SCK 数为——

| 模式 | cmd | addr | dummy | data | 合计 SCK | @100MHz | 4B 有效带宽 |
|---|---|---|---|---|---|---|---|
| 1-1-1（全单线） | 8 | 24 | 6 | 32 | **70** | 700ns | **5.71 MB/s** = 45.7 Mbit/s |
| 1-1-4（QSPI） | 8 | **24** | 6 | 8 | **46** | 460ns | **8.70 MB/s**（**【2026-11-22 二次核实补正】原表把 addr 写成 6 SCK，那是 4 线地址；1-1-4 的地址在 1 根线上发，须 24 SCK**） |
| **4-4-4（QPI）** | **2** | **6** | **6** | **8** | **22** | **220ns** | **18.18 MB/s**（含 4 SCK CS# 高则 15.38 MB/s） |

原文的 70 SCK 是 **1-1-1 全单线**计数，却安在「QPI 读」头上；且 4B/700ns = 5.71MB/s，写成「45MB/s」是把 **45.7 Mbit/s 误标成 MB/s**（8 倍量纲错）。QPI 正确口径为 **22 SCK / 220ns / 18.2MB/s**。原文「单笔极限 45MB/s，需背靠背才能逼近 50MB/s 线速」的逻辑随之失效：线速 4bit×100MHz = **50MB/s**，单笔只吃到 18.2MB/s（36%），所以才必须把 AXI INCR burst 拆成背靠背多笔 CS# 事务、并把每笔数据拉长（第十章 J 节按 32B/事务算到约 52MB/s@133MHz）——**18.2（单笔 4B）与 52（连续 32B）是不同事务粒度的两个口径，不是数值冲突，而是同一条效率曲线的两端**。EF_PSRAM_CTRL 单拍一事务，tang-nano 自测 QPI 读 2 字节 18 个时钟 = 180ns@100M ≈ **11.1 MB/s**（原稿写「≈9 字节/μs」，量级同阶，二次核实改为实算值），做 CPU 取指够用，做 720p 帧缓冲（1280×720×2B≈1.8MB、60fps 需≈110MB/s）不够。要上帧缓冲必须走 retroSoC 式队列 + 深 FIFO，或改用 OPI（不计入本结论）。

其三，类 FIFO 接口空白的原因不难理解：QSPI PSRAM 是随机存取器件，流式场景（摄像头写入、DAC/显示读出）真正需要的是“给个起始地址 + 一直写/读”的顺序引擎，而现有开源核都把地址放在每个总线拍上。最省事的流式封装不是在 PSRAM 核里改，而是在 AXI4 从口外加一层 AXI-Stream→AXI4-Master 打包器（把连续 stream 打成 16/32beat INCR burst），复用 retroSoC 核的 burst 路径；若走 AHB 基线，则在 EF_PSRAM_CTRL_AHBL 前挂一个“地址自增 + FIFO 预取”小模块（约150行），写侧用 FIFO 满度反压 axis_tready，读侧预取 32B 对齐块。这也是第五章给的工作量里最划算的一块。

刷新与仲裁：三家颗粒都是自刷新，RTL **不需要**发刷新命令，但必须满足「**CS# 连续拉低 ≤ tCEM**（按料号/温度档取 3µs 或 8µs）+ **CS# 高 ≥ tCPH**（手册约 18–50ns）」两条约束（手册只从反面说「不拉高会阻断刷新」）。v1.1 曾把前者误写成「CS# 高 ≥ tCEM」，概念写反，v1.2 已更正。多主（如 CPU + 显示 DMA）仲裁建议在 AXI/AHB 层做（round-robin + 每主最长连续 N 笔后插入 1 个 CS# 高拍），不要进 PSRAM 核，这样换颗粒不用改仲裁。

## 五、结论表：三类接口覆盖度与“有没有人做了”

表5：AXI4 / AHB / 类FIFO 三类接口覆盖度判定

| 接口类型 | 已有开源实现 | 可直接用 | 需要改 | 空白点 |
|---|---|---|---|---|
| AXI4（含AXI4-Lite） | retroSoC/psram（AXI4，MulanPSL-2.0）；lio_qspi_axil（AXI4-Lite） | 无 | retroSoC 补 WSTRB 策略、32B 切片、CS#保刷新、上板约束；lio 仅适合低速寄存器式访问 | AXI4 带 outstanding+WRAP 且上板验证过的 QSPI PSRAM 从机 |
| AHB / AHB-Lite | EF_PSRAM_CTRL_V2 官方 AHBL wrapper（Apache-2.0）；旧版另有 Wishbone 版 | 是（Caravel/低功耗 MCU 类场景） | 补上电150μs+66h/99h、wait 自动切换、burst 切片、C0h 初始化 | AHB 多burst（INCR4/8/16）合并版 |
| 类 FIFO（valid-ready/AXI-Stream） | 无原生实现；仅 Async-FIFO 笔记（CDC中间件，未集成）与 Silice UART 装载器（准流式） | 否 | 在任一 AXI/AHB 核外挂 stream→burst 打包器（推荐）或地址自增预取壳 | 原生“addr+stream 顺序读写”引擎、带 backpressure 与 undershoot 保护的开源核 |

明确回答用户的问题：

- AHB：**有人做了且能用**——efabless EF_PSRAM_CTRL_V2 是业界引用最多的开源 QSPI PSRAM 核（Caravel 生态、IPM 包管理可装），AHB-Lite/Wishbone 双 wrapper、命令与 dummy 全可配，缺点是无上电时序与 burst 合并。
- AXI4：**有人做了但没上板**——retroSoC/psram 是唯一 AXI4 从机 + SPI/QPI/OPI 三模 + 自带仿真模型的 MulanPSL-2.0 仓库；lio_qspi_axil 是 AXI4-Lite 轻量替代。两者都需按第四章三条约束改造后才能进项目。
- 类 FIFO：**没人做**（精确边界见附录 E）。公开范围内不存在以 valid-ready 或 AXI-Stream 为主接口、且实现 PSRAM 语义（C0h wrap、66h/99h 异常恢复、CS# 保自刷新）的开源控制器；已有的只是三类半成品——flex_qspi 命令 FIFO[19]、AXI4→QSPI 核内 TX/RX FIFO[18]、未集成的 CDC async FIFO 笔记[9]。这一格是自研性价比最高的差异化点。

### 5.1 追加维度：多时钟域、模式纯度与速率覆盖（v1.1）

接口覆盖度之外，还有三个维度会直接决定「能不能直接拿用」，本次补检结论如下。

表5b：时钟域 / 模式 / 速率三维覆盖

| 项目 | 时钟域结构 | 运行时改 SCK 频率 | 模式纯度 | 实测/标称速率 |
|---|---|---|---|---|
| EF_PSRAM_CTRL_V2 | 单 `HCLK` 同源分频 | ❌ 仅 `wait_states` 可写 | 纯 QSPI/QPI PSRAM | 未标称；无上板 |
| retroSoC/psram | 单域同步（`Static synchronous`） | ✅ prescaler ≤2^20、`can be changed ongoing` | **混 OPI/DDR** | 未写目标型号与频率 |
| flex_qspi / axi-qspi / qspi_master | 单域 + baud divider | ✅ 分频寄存器 | 通用 QSPI NOR | 依赖系统时钟 |
| haddecks spi_ram.py | LiteX `sys_clk` 分频 | ❌ | 纯 QSPI/QPI PSRAM | APS6404L `dummy=6` 上板跑通，频率未披露 |
| ytcheng-lab async FIFO | **500MHz AHB ↔ 104MHz PSRAM 异步 CDC** | — | CDC 中间件 | 仅仿真，未集成进桥 |
| Arasan xSPI x16（商业） | `Separate AXI clock` + `Return Async FIFO` | ✅ Clock Divider | xSPI 通吃（含 OPI） | JESD251C |
| CAST xSPI-MC（商业） | 多 operating modes | 运行时可编程 **input delay line**（非主频） | 1x–16x + HyperBus/Xccela | 运行时/校准期可调 |

**多时钟域：开源侧全空白。** 严格区分「同源分频」与「独立总线时钟 + 异步 FIFO」——前者是同步派生时钟，STA 里同一条 clock 组即可收敛，不需要 CDC 元件；开源核全部落在前者。要「AXI 200MHz ↔ SCK 84/133MHz」独立时钟，必须自加双侧 async FIFO（命令/写数据下行、读数据上行）+ 指针同步，可参照的只有 Arasan 的 `Return Async FIFO` 与那篇 CDC 笔记；**更省事的工程解法是让 AXI 与 SCK 同源于一个 PLL、只用整数分频，省掉全部 CDC 验证**。

**模式纯度：不都是 QSPI。** 纯 QSPI(1-1-4)/QPI(4-4-4) PSRAM 语义仅 5 个（EF_V2、haddecks、qqspi `rtl/`、Silice `qpsram`、tang-nano-psram），其中带总线口的只有 EF 与 LiteX；`lio_qspi_axil`/`flex_qspi`/`axi-qspi`/`qspi_master` 是通用 QSPI NOR 引擎需整套换命令表；**retroSoC 是 SPI+QPI+OPI 混合**（组织页另写 `32MB DDR OPI PSRAM`），评审必须确认 OPI 路径可综合关闭。

**速率：133MHz 不是通用工况，tCEM 也不是单一常数。** 32B Wrap 且不跨页才 133/109MHz（LY68 Rev1.2 亦为 133MHz，旧 Rev0.4 是 100MHz[33]），Linear/跨页 84MHz，单次 burst 最多跨一次页边界[25]；常见 `-3SQR-SN` 料号甚至被标 84(SDR)[26]。且 **tCEM 是比频率更硬的闸**——standard 档 8µs（84MHz 下 672 SCK），**APS1604M extended 档仅 3µs（252 SCK）**[34][35][36][37]，参数必须按料号+温度档取值。带宽估算（按 8µs 档）：84MHz Linear 按 tCEM 切到 ~329B ≈ **41MB/s**；133MHz Wrap32 每 32B 切片 ≈ **52MB/s**（线速 66.5MB/s、效率 ~78%，但无法跨页连续），逐项复算比值 **+26.9%**（原文 +25% 为约数）。若目标料为 3µs 档，事务长度上限直接砍到约 1/2.67，带宽估算须重算，不能沿用 41。双档收益只在「随机小粒度 + 流式大块」混合负载才划得来，纯流式固定 84MHz Linear 最省心。完整推导与五条切频约束见第十章 H/I/J 节。

补充一句风险提示（v1.1 更新）：以上“没人做”的结论基于 GitHub 镜像解析页、镜像仓库页与中英文技术检索可覆盖的范围；github.com 网页与 GitHub REST 搜索接口在本环境不可直连，故 star 数、精确最后提交日期等细粒度字段中标“未核实”者，请以链接原页为准。**【2026-11-22 二次核实补正】** `api.github.com` 实际可达；12 个被引仓库中 11 个存在（`EF_PSRAM_CTRL_V2` 已改名 `EF_PSRAM_CTRL`，`EF_PSRAM_CTRL_OLD-DONT-USE` 确认 404），`AccurateRTL/lio_qspi_axil` 的 License 核实为 **MIT**。若贵司有商用 IP 预算，Arasan xSPI/PSRAM MASTER IP 与 CAST xSPI-MC 是“AXI4/AHB 从 + AXI WRAP 原生 + QSPI/OPI/HyperRAM 通吃”的现成答案，可拿其公开 datasheet 的接口时序当自研验证的黄金模型。

## 六、无成熟方案时的最可复用基线与自研拆解

若项目要求“AXI4 从 + 类 FIFO 双口、FPGA（Gowin/Xilinx）上板、支持 APS6404L 与 LY68L6400 混用”，推荐如下基线，而不是从零写。

### 基线组合（v1.1：单档 14 人日 / 含双档 18.5 人日；极限裁剪可压到 10）

层次一，PHY/命令引擎：直接取 EF_PSRAM_CTRL_V2 的 ef_psram_core（Verilog，三态已拆，Apache-2.0 商用友好），把 rd_cmd 复位值改 EBh、wait_states 复位值改 6、eqpi_cmd 改 35h、xqpi_cmd 改 F5h，即覆盖 APS6404L/LY68L6400/IS66WVS 三家 QPI 入口。理由：它是唯一被多方引用、寄存器化设计最干净的 QSPI PSRAM 状态机，比从 ZipCPU/qspiflash（NOR 语义，带擦除/状态轮询，删起来比重写累）改更快。

层次二，上电与异常管理（新增 psram_boot_fsm，约120行）：150μs 计数（SCLK 低、CE# 高、SIO 低）→ SPI 态发 66h/99h → 等50ns（tRST）→ **保持 SPI 态、把 SCK 降到 ≤33MHz** 再发 9Fh（APS SQR 系列 9Fh 限速 33MHz 且 QPI N/A[35][36]）→ **校验 KGD == 8'h5D 才判 PASS**（55h 是 FAIL，四份手册一致[33][35][36][38]）→ 按 EID/ID **判型**（决定 `PAGE_BYTES` = 512 或 1024、`WRAP_LEN` 可配 16/32/64/512 还是仅 32、`tCEM` 取 8µs 还是 3µs、DPD 是否门控、该料号到底支持 84/109/133MHz 哪一档）→ 发 35h 进 QPI → 发 C0h 定 wrap → **切到该料号验证过的安全档，默认 84MHz**。任何总线超时/校验失败跳回「SPI 态 66h/99h」重来，解决 Silice 作者踩到的「QPI 锁死」问题。⚠️ 不要按营销页无脑切 133MHz：常见 `APS6404L-3SQR-SN` 被经销商标 84(SDR)[26]。

层次三，AXI4 从 wrapper（改写 retroSoC/psram 的 axi4_fsm 思路，约400行）：单 outstanding 起步；切片长度取 `min(axi_len, 32B边界, 单事务最多跨1个页, CS_LOW_MAX_CYC = F_SCK × tCEM)` **四者最小**（v1.1 由 32B 单条件升级为四闸；**v1.2：`tCEM` 必须是 Read ID 后装载的参数 8µs / 3µs，且页大小 512B/1024B 同理参数化，禁止写死 1K 与 8µs**）；每片一次 CS# 事务、片间插入 `CS_HIGH_CYC`（默认 4，按频率档联动的 `MIN_DESELECT/COOLDOWN` 语义[25]）个 SCK 的 CS# 高保刷新；WSTRB 非全1 时按「读改写」或 SLVERR 二选一（参数 `PSRAM_WSTRB_MODE`）；读数据用 32-bit 深8 FIFO 吸收 SCK 域→AXI 域延迟，AW/AR 各深2 队列即够；BVALID 在最后一片 CS# 拉高后给，绝不能拿 WLAST 直接顶。

层次四，流式口（新增，约150行）：AXI-Stream 从（s_axis_tvalid/tready/tdata[31:0]/tlast）→ 地址自增 + 深 FIFO → 层次三的 AXI4 master 口回环到自家从口；或更省资源：绕过 AXI，直接给 PSRAM 核包一层 psram_stream.v，写侧 FIFO 满水线反压 tready，读侧按 32B 预取、axis_tvalid 随 SCK 域数据进 FIFO 后抬。摄像头/显示场景建议读、写各例化一份 + 简单固定优先级仲裁（显示读优先，每16笔让1笔给写）。可复用的骨架见附录 B/E（flex_qspi 命令 FIFO 编码[19] + axi-qspi 的 TX/RX FIFO[18]）。

层次五，约束与 CDC（v1.1 修订）：**默认单 PLL 同源**——AXI 与 SCK 由同一 PLL 整数分频派生，省掉全部 CDC 验证；确需独立 AXI 时钟时再按第十章 F 节加双侧 async FIFO。SCK 用 ODDR（Xilinx）或 OEN+CLK 反相（Gowin，GW1N 用 CLKDIV/DDRO 原语保证 90°/0° 相位）；输入在 SCK 下降沿采完立刻打两拍进 sys 域；**主档 create_clock -period 11.9（84MHz）**，可选档 9.17（109MHz）/ 7.5（133MHz）单列成第二组约束，配 set_input_delay 按 tACLK max 5.5ns、min 2ns 做双边界检查；Gowin 需对 SIO[3:0] 设 8mA 驱动并打开 IOB。采样余量靠**运行时可编程 delay line / IDELAY**（CETC55 的 128 级 0.1ns 延迟链[28]、CAST 的 programmable input delay[29]、RP2350 `RXDELAY` 实测取 0x3[25]），而不是靠降主频换余量。

层次六，**频率策略（v1.1 新增，约80行）**：默认单档 84MHz Linear，把「吃满 133MHz」的诉求转成「按事务形状选档 + 切事务长度 + 调采样相位」。可选双档实现要点：① `F_SCK_SEL` 由事务译码产生——跨 32B / 1K 边界或超单页的事务自动落 84MHz 档，短随机事务走 109/133MHz 档，**不做全局 DFS 寄存器让软件乱写**；② 只在 CS# 高、无 outstanding、FIFO 排空的事务边界切换，切频期间禁新事务；③ 用 glitch-free mux（Xilinx `BUFGMUX` / Gowin 时钟选择原语）或「单一 PLL + 可在线改分频器 + shadow register + BUSY 位」，分频值仅在计数归零/时钟低电平时装载，避免 runt pulse[31]；④ **分频值、dummy/wait_states、C0h wrap 模式、采样相位必须成组提交**（1-1-4 与 4-4-4 的 dummy 数不同，单独改分频必采错一位）；⑤ 切频后首笔事务前留 ≥1 个 CS# 高 SCK。retroSoC 的 `prescaler can be changed ongoing` 正好可借，但要自己补 shadow/busy 语义。

### 自研工作量拆解

表6：自研/改造工作量估算（熟练 RTL 工程师，含仿真）

| 任务 | 人日 | 依赖与风险 |
|---|---:|---|
| 读手册建参数表+Behavioral PSRAM 模型（含 **tCEM 8µs/3µs 分档**超时报错、wrap 回绕、**PAGE_BYTES 512/1024**、单事务最多跨 1 页、**9F 限速与 KGD 55h/5Dh 判据**） | 2 | 必须先有模型，否则后续全靠上板盲调 |
| 移植 EF_PSRAM_CTRL_V2 + 改命令/dummy 复位值 | 1.5 | Apache-2.0 需保留版权头 |
| psram_boot_fsm（150μs/复位/ID 判型/35h/C0h/异常恢复/按料号定频） | 2 | DPD 与频率档按型号门控 |
| AXI4 从 wrapper（四闸切片/WSTRB/CS# 保刷新/FIFO） | 4 | 用 axi4_slave_bfm 跑随机 burst 回归 |
| AXI-Stream 流式壳 + 双口仲裁 | 2 | 反压与 tlast 对齐易错 |
| **双分频档 + glitch-free mux/shadow divider + 成组提交（分频/dummy/wrap/相位）** | 1.5 | v1.1 新增；只在事务边界切，漏了 BUSY 会出 runt pulse |
| **运行时可编程采样相位（IDELAY / delay line）+ 三档相位扫描回归** | 1 | v1.1 新增；100MHz 以上必做 |
| FPGA 上板（Gowin + Xilinx 各一板）与眼图/温度扫频 | 3 | 需 Pmod 或飞线，PCB 走线等长<10mm |
| 文档与时序约束交付 | 1.5 | 主档 84MHz + 可选 109/133MHz 两组 SDC |
| 合计 | **18.5** | 单档 84MHz、不双板可压到 **14**；若直接改 retroSoC 且不上双板约 10 人日 |
| （可选）独立 AXI 时钟 + 双侧 async FIFO CDC | +2 | v1.1：仅当 AXI 无法与 SCK 同源时才做，含指针同步与 CDC 断言 |

### 必须逐项核对的数据手册参数（Checklist）

下表是写 RTL/约束/回归用例前必须对着目标型号 datasheet 逐格填的表，填不齐不要冻RTL。

表7：RTL 冻结前必核参数清单（v1.2 勘误版；新增 16Mbit 档列）

| 参数 | 为什么要核 | APS6404L-3SQR | LY68L6400(**Rev1.2**) | IS66WVS4M8ALL | **16Mbit 档**（APS1604M / ESP-PSRAM16H） |
|---|---|---|---|---|---|
| VDD 档与最高频率 | 决定 SCK 约束 | **按料号后缀核**：-3SQR-* 标 84(SDR)/133 双档[26][33]；-3SQN-*(1.8V) 标 133(SDR) | **133MHz**（旧 Rev0.4 为 100MHz）[33] | 104M（1.8V±0.15） | APS1604M 133/144MHz（按后缀）[34][41]；ESP-16H 133MHz[15] |
| Wrap / Linear 分档 | 决定选档逻辑 | 133M@3.0V / 109M@3.3V（仅 Wrap32）；**Linear/跨页 84M**[25] | **133M 非跨页 / 84M 跨页**；133MHz 档注 2「Linear burst is prohibited」[33] | 104M | 144M Wrap / **84M Linear 512**[34][41] |
| **单次 burst 最多跨页数** | 四闸之一 | **1 次（1K 页）**[25] | 见手册（按 row / 页边界） | 见手册 | 512B 页，**Linear 512** 长度突发 |
| **页大小 PAGE_BYTES** | 决定切页检测 | 1024B | 1024B | 1024B | **512B**[15][34][41] |
| **Wrap 长度可配** | 四闸之一，别写死 32 | 32 / 1024 | 32 / 1024 | 32 / 1024 | **16 / 32 / 64 / 512**（寄存器可配）[34][41] |
| EBh dummy(wait) 数 | 采早一位全错 | SPI 6 / QPI 6 | SPI 6 / QPI 6 | QPI 6 | 按频率档查表 |
| Linear 与 Wrap32 默认态 | 决定 AXI 切片长度 | 默认 Linear(1K)，降 84M | 默认 Linear(1K) | 默认 1024B | 默认 512B Linear |
| tPU 上电等待 | 复位释放时间 | 150μs | 150μs + 用户发 RESET[33] | 150μs | 150μs |
| 66h/99h 是否可在 QPI 发 | 异常恢复路径 | 可（按当前线宽发） | 可 | 可，中间插命令即作废 | 可 |
| tRST 复位后等待 | 复位后首命令时机 | ≥50ns | 见手册复位章节 | 见手册 | 见手册 |
| CE# 高最小时间/tCPH、tCHD | burst 切片间隔 | tCPH≈18ns、tCHD≈3ns[35][37] | 同左量级 | 同左 | 同左 |
| **tCEM 最长低电平** | 超了丢数据 | **8µs（standard）=672 SCK@84M**[37] | **8µs**=672 SCK[33] | 以原厂 AC 表复核 | **8µs standard / 3µs extended(105°C)=252 SCK@84M**（Rev2.6 前为 4µs）[34][35][36] |
| **9Fh Read ID 限速 / QPI** | 上板读不到 ID 首因 | **SPI ≤33MHz、QPI N/A**[35][36] | **SPI ≤133MHz、QPI N/A**[33] | 按手册 | APS1604M v2.8 有 §13.2 QPI Read ID（≤84MHz）[34]；ESP-16H 有 §11.2 QPI 读取 ID[13] |
| **Read ID KGD 判据** | **v1.2 严重勘误** | **55h=FAIL / 5Dh=PASS** | **55h=FAIL / 5Dh=PASS**（Table 4）[33] | **55h=Not Passed Yet / 5Dh=Passed**[38] | **55h=FAIL / 5Dh=PASS**（APS1604M Table 6）[35] |
| 切频时须成组更新的字段 | v1.1 新增 | 分频值 / dummy / C0h wrap / 采样相位 | 同左 | 同左 | 同左 |
| DPD 命令与退出 | 门控用 | 未见定义 | 未见定义 | B9h 进，退出需 66h/99h | 未见定义（APS1604M 有 Half Sleep，按型号核） |
| 驱动强度/上电默认 | IO 约束与功耗 | 见手册 AC 表 | 上电 50Ω | 见手册 | 可编程 50/100/200Ω[34] |

注（v1.2 改写）：tCEM 已从「rsemu 二手转述」升级为一手 AC 特性表核对——LY68 Rev1.2 AC 表 8µs[33]、APS6404L-3SQR-SN AC 表 8µs Standard grade[37]、APS1604M-3SQR Table 13「Standard 8µs / Extended 4µs」[35]、AP Memory 官方 v2.8 Change Log 2.6「Revised tCEM value from 4us to 3us @105C」[34]；rsemu 的 8µs 转述[27]仅对 standard 档成立。工程兜底从「单常数」升级为**三闸**：`CS_LOW_MAX_CYC = F_SCK × tCEM(料号,温度档)`（硬上限，8µs/3µs）+ `CS_HIGH_CYC` 默认 4（切片间隔，随频率档联动）+ 页/32B 边界；上板用逻辑分析仪看连续读写 4 小时零误码再把 `CS_HIGH_CYC` 收敛到 2。**KGD 判据四份手册一致（55h=FAIL、5Dh=PASS），任何写反的实现必须打回**。频率、页大小、wrap 长度、tCEM、9F 限速全部做成按 Read ID 装载的参数表，禁止硬编码 133MHz / 1024B / 8µs / 55h PASS。

### 回归用例建议（仿照商业IP验收）

必跑16条（v1.2 由 14 条扩充）：①上电150μs内发命令应被吞掉；②SPI→QPI→SPI往返1000次；③QPI态发F5h以外的非法命令后能用66h/99h恢复（**并验证 Exit QPI 寄存器确为 8'hF5 而非 README 的 0xFE**[39]）；④EBh读跨32B边界（Wrap32）与跨页边界（Linear）各随机长度1..1024字节，**并验证单事务最多跨一次页边界**[25]；⑤WSTRB=4'b0011/4'b1001 在三模式下行为符合PSRAM_WSTRB_MODE；⑥AXI4连续16笔INCR16写后用读回比对，逻辑分析仪确认**无 CS# 低超过 tCEM（8µs 档 84MHz ≤672 SCK；3µs 档 ≤252 SCK）**[33][34][35][37]；⑦读写穿插使FIFO满，检验axis_tready反压不丢数；⑧SCK 84/100/109/133MHz 四档 × 0°/90°/运行时可编程 delay 相位扫描，逐档校验 dummy 数（**LY68 Rev1.2 需覆盖 133MHz 非跨页档**[33]）；⑨DPD进入与退出（仅IS66WVS）；⑩复位中AXI来事务不挂死；⑪双口仲裁显示读优先下写带宽不低于总带宽30%；⑫掉电重上（不重下bitstream）数据保留验证——对应Silice作者踩的坑；⑬**切频只在 CS# 高且 FIFO 排空的事务边界发生**，BUSY 期间来事务不丢、切频后首笔事务前有 ≥1 个 CS# 高 SCK，示波器抓 SCK 无 runt pulse；⑭**分频值 / dummy / C0h wrap / 采样相位成组提交**，单独改分频不改 dummy 的用例应被设计检测或明确报错；⑮**KGD 判据**：注入 55h 必须判 FAIL 并回到 66h/99h 重试，注入 5Dh 才放行（四份手册一致[33][35][36][38]）；⑯**9Fh 限速**：SPI 态 ≤33MHz 能读到 ID，高频 133MHz 或在 QPI 态发 9F 的用例必须被 boot FSM 拦截/降级，且 PAGE_BYTES 按 ID 在 512/1024 间切换[35][36]。

## 七、生态覆盖盘点与证据分级

表8：各生态/社区对 QSPI PSRAM RTL 的覆盖情况

| 生态/社区 | 有无专用QSPI PSRAM RTL | 代表证据 | 备注 |
|---|---|---|---|
| LiteX（Migen/nMigen） | 有，且上板 | issue#25、haddecks spi_ram.py、litex-boards b1df2c0 | Wishbone映射，伪装SPI Flash |
| Amaranth | 无独立核 | 同上 nMigen 代码可零改运行 | 推断：语法兼容，未实测 |
| SpinalHDL | 未发现 | — | 建议用 Blackbox 包 EF_PSRAM_CTRL |
| Chisel/PULP | 未发现PSRAM核 | PULP 的 axi-qspi 类均为NOR XIP | 复用见第二章排除项 |
| ZipCPU | 无（只有NOR Flash核） | ZipCPU/qspiflash，LGPL，Wishbone，形式验证 | PHY可参考，命令层要重写 |
| alexforencich/verilog-axi | 无PSRAM核 | 提供 axi4_if/axi_ram 用于搭BFM | 做第六章回归的BFM最省事 |
| OpenCores / FreeCores | 无 | OpenCores热门SPI类仅“Quad SPI Flash Controller” | — |
| Gitee / 国内博客 | 有文章无完整仓 | CSDN APS6404L驱动系列（2026年3月）、hqwc AXI文（实为HyperBus） | Gitee未命中可编译QSPI PSRAM RTL仓，标注未核实 |
| Gowin/Sipeed板厂 | 官方无，社区有 | RISCuinho/tang-nano-psram；Tang Nano20K板载SDRAM非PSRAM | Gowin官方UHS PSRAM IP是HyperBus |
| Lattice/Intel/Xilinx参考设计 | 未发现开源 | 商业：Arasan xSPI/PSRAM、CAST xSPI-MC | 拿商业datasheet当黄金接口模型 |
| 英文社区 | 有高质量一手讨论 | LiteX issue#25、Hackaday MCH2022徽章、QQSPI Pmod产品页 | Hackaday/EEVblog/Reddit未检出独立RTL仓 |
| 论文/学位论文 | 未核实 | 中文硕博库全文不可达 | 如需请走校内网补检 |

证据分级说明（v1.2 修订）：本报告标「一手」的包括——EF_PSRAM_CTRL_V2 仓库页（镜像解析）、retroSoC 组织页与仓库页、LiteX issue#25 原始讨论、AP Memory/Lyontek/ISSI/Infineon 官方 PDF（Lyontek、ISSI、Infineon 三份读取成功，AP Memory 两份抓取失败，其数值来自搜索引擎对同版 PDF 的索引正文，已就地标注）、**乐鑫 ESP-PSRAM16H Datasheet v1.1 官方 PDF**[15]、**LY68L6400 Rev0.3 手册镜像**[16]、**RP2350 QMI / APS6404L 手册 8.2 节逐字引述**[25]、**CETC55《固体电子学研究与进展》QSPI 控制器论文**[28]、**Arasan xSPI PSRAM x16 产品页**[22] 与 **Altera UHS OPI PSRAM Controller 产品页**[21]、乐鑫 ESP-IDF 官方文档两篇、Gowin 官网 IP 页、Sipeed Wiki。标「二手」的包括——CSDN/编程知识站技术文、经销商参数页（含 APS6404L 料号后缀表[26]、CSS6404LS-LI 代理页[30]）、DeepWiki 自动生成页、Async-FIFO 个人笔记、CodeProxy 镜像仓库页、**rsemu 器件模型对 tCEM=8µs 的转述**[27]、RP2350 超频论坛回帖（其手册引文按一手对待，超频结论按二手）、CAST 新闻稿转载页[29]、分频器/SoC 时钟域通用技术文[31][32]。凡一手与二手冲突处，正文一律取一手手册并注明冲突。**v1.2 更新两点**：① LY68L6400 的「100MHz vs 133MHz」是**手册版本差**而非虚标——Rev0.3/0.4 为 100MHz、**官网现行 Rev1.2 命令表 133MHz（非跨页）/ 84MHz（跨页）**[33]，正文已改用 Rev1.2；**v1.2.1 收紧**：经销商选型页的 144MHz[43] 未在一手手册复现（Rev1.2 FEATURES 未按封装分频），按二手口径处理、**不作约束依据**；② **tCEM 已由二手升级为一手** AC 特性表：LY68 Rev1.2 8µs[33]、APS6404L-3SQR-SN 8µs Standard[37]、APS1604M Table 13 Standard 8µs / Extended 4µs[35]、AP Memory 官方 v2.8 Change Log 2.6 改 3µs@105°C[34]；rsemu 转述[27]只对 standard 档成立。经销商料号表仍属二手，冻 RTL 前须回原厂 PDF 复核。新增一手：[33]–[39]、[41]。**v1.2 更正**：本轮 `raw.githubusercontent.com` 已可达并成功抓取 EF 仓库两份 RTL[39]，但 ESP-IDF/esp-hal/Zephyr/Arduino 的 PSRAM 源码仍未逐行读取，其初始化顺序结论仍由官方文档页+镜像索引片段交叉得到，标注为非 RTL、仅供时序参考。

## 八、给评审会的一页纸建议

1. 若目标是“MCU/AHB 类 SoC 挂 8MB 扩 RAM”：直接集成 EF_PSRAM_CTRL_V2（Apache-2.0），外挂120行 boot FSM，2人日进仿真，5人日上板。不要自己写状态机，这个核的寄存器化命令设计已经比绝大多数自研版本干净。
2. 若目标是“AXI4 主机（如 RISC-V/小 Cortex-M）+ 帧缓冲/ DMA”：以 retroSoC/psram 为读码对象、以 EF 核为 PHY，按第四章自写 AXI4 从 wrapper（WSTRB 策略、32B切片、CS#高保刷新三件事写进设计文档第一行），预留16人日。不要直接用 lio_qspi_axil 扛带宽。
3. 若目标是“摄像头写/显示屏读的流式口”：确认空白，按第六章层次四自研 psram_stream.v，FIFO 深度按“突发长度×2/线速比”取（104MHz PSRAM 对 200MHz 用户域，写侧建议≥512×32bit）；这块的公开参考只有那篇未集成的 async FIFO 笔记，写设计说明时引它要注明“社区未验证”。
4. 引脚/时序评审一票否决项（v1.2 扩充）：出现 RWDS、DQS、CK#、DDR 字样 ⇒ 拿错IP了；CS# 在一个事务里拉低超过 **tCEM（8µs 档 84MHz ≤672 SCK；3µs 档 ≤252 SCK）** ⇒ 打回；**把 tCEM 或 PAGE_BYTES 写死成单一常数** ⇒ 打回；单事务跨超过 1 个页仍按高频档跑 ⇒ 打回；QPI 切换失败路径没有 66h/99h 恢复 ⇒ 打回；**KGD 判据写成 55h=PASS**（正确为 55h FAIL / 5Dh PASS）⇒ 打回；**init 阶段在高频或 QPI 态发 9Fh**（应 SPI ≤33MHz）⇒ 打回；**Exit QPI 命令用 FEh**（应为 F5h）⇒ 打回；对 APS6404L/LY68L6400 发 B9h ⇒ 打回；按营销页把 -3SQR-SN 直接约束到 133MHz ⇒ 打回（先查原厂 Ordering Information）。
5. 频率策略（v1.1 新增）：**默认单档 84MHz Linear，不要为了「吃满 133MHz」做全局动态调主频**。带宽靠「四闸切片（32B / 1 页 / tCEM / axi_len）+ 运行时可编程采样相位」拿回来；确需双档时按第六章层次六做「按事务译码选档 + 事务边界 glitch-free 切换 + 分频/dummy/wrap/相位成组提交」，并预留 2.5 人日。RP2350 QMI、STM32 OCTOSPI、CAST/Arasan 三条独立工程线都是这个做法[25][27][29]。
6. 时钟域策略（v1.1 新增）：优先让 AXI 与 SCK **同源于一个 PLL、只用整数分频**，省掉全部 CDC 验证；只有 AXI 时钟确实无法同源时才做独立时钟 + 双侧 async FIFO（+2 人日）。开源核没一个提供现成 CDC 骨架，别指望 clone 下来就有。
7. 需要更高带宽（≥150MB/s）时不要再在 QSPI 上优化，转 ESP32-S3 同款 OPI PSRAM（8线DTR、120MHz，乐鑫自己都标实验特性需温度校准）或 HyperRAM（换协议族换IP），两条路都不计入本报告主结论。

## 引用来源

[1] https://github.com/efabless/EF_PSRAM_CTRL_V2 （现名 `efabless/EF_PSRAM_CTRL`，旧名 301 跳转）
> The IP comes with an AHBL Wrapper ... EF_PSRAM_CTRL_AHBL INST ( .HCLK(CLK), .HRESETn(RESETn), .HADDR(HADDR), .HWRITE(HWRITE), .HSEL(HSEL), .HTRANS(HTRANS) ... Apache-2.0 license ... EF_PSRAM_CTRL_V2-v1.0.8 Latest Nov 27, 2024

[2] https://github.com/retroSoC/psram
> An AXI4-based PSRAM Controller ... Features Support SerialRAM(SPI, QPI and OPI mode) Programmable prescaler max division factor is up to 2^20 ... Maskable overflow interrupt Static synchronous design Full synthesizable

[3] https://github.com/litex-hub/litex/issues/25
> machdyne: This is working for me. I had to use dummy=6 with APS6404L-3SQR-SN PSRAM. Maybe this can be merged into litex.soc.cores ... enjoy-digital closed this as completed in #70 on Jul 31, 2024

[4] https://github.com/retroSoC
> MEMORY IP: 0-1024KB OCM, 16MB SPI NOR FLASH, 8-32MB(8MBx4) QPI PSRAM, 32MB DDR OPI PSRAM, 32MB SDRAM ... psram Public An AXI4-based PSRAM Controller SystemVerilog

[5] https://docs.espressif.com/projects/esp-idf/en/stable/esp32/api-guides/external-ram.html
> ESP32 supports PSRAM connected in parallel with the SPI flash chip. ... ESP-IDF currently only supports Espressif branded PSRAM chips (e.g., ESP-PSRAM32, ESP-PSRAM64, etc).

[6] https://tomverbeure.github.io/assets/icev/LY68L6400-0.4.pdf
> Fast Read Quad 'hEB | S | Q | 6 | Q | 100 | Q | Q | 6 | Q | 100* ... Quad operations that cross a row boundary are limited to 84 MHz MAX. ... Not doing so will block internal refresh operations

[7] https://documentation.espressif.com/projects/esp-idf/en/latest/esp32s3/api-guides/flash_psram_config.html?title=ESP-IDF%20User%20Guide%20for%20ESP32-P4%2C%20SDK%20latest
> Quad PSRAM only supports STR mode, while Octal PSRAM only supports DTR mode.

[8] https://community.infineon.com/gfawx74859/attachments/gfawx74859/HYPERRAM/335/1/Infineon-AN226576_Getting_Started_with_HyperRAM-ApplicationNotes-v02_00-EN.pdf
> These devices transmit data and command/address information in DDR mode over the 8-bit data bus. Data Strobe (RWDS/DQS) ... indicates when data is being transferred out of the devices to the host.

[9] https://github.com/ytcheng-lab/Async-FIFO-Design-Notes
> This note documents a clean, minimal async FIFO design ... to bridge a high-speed AHB bus (500 MHz) and a low-speed QSPI PSRAM controller (104 MHz) ... Integrate this FIFO into the actual AHB2QSPI bridge

[10] https://www.hqwc.cn/a/1823858.html
> HyperBus PSRAM页面大小为1024字节(256 words @32bit) ... HyperBus的hb_rwds信号,必须用FPGA的专用IO(如Zynq的HR bank)

[11] https://issi.com.cn/WW/pdf/66-67WVS4M8ALL-BLL.pdf
> Set Burst Operation toggles the device's burst length wrap between 1024 byte and 32 byte. Default burst length is 1024 byte. ... Deep Power-down instruction (B9h) ... VCC 1.65V (VMIN) –1.95V (VMAX); 1.8V (Typ)

[12] https://git.codeproxy.net/RISCuinho/tang-nano-psram
> I added a macro QPI to enable QPI mode. 2 byte read with QPI 18 clocks + cooldown 2 byte read with SPI 24 clocks + cooldown

[13] https://www.lcsc.com/product-detail/PSRAM_AP-Memory-APS6404L-3SQR-SN_C5333729.html
> Manufacturer AP Memory MPN APS6404L-3SQR-SN ... Memory Size 64Mbit Voltage - Supply 2.7V~3.3V ... Access Time 5.5ns ... Interface SPI;QPI

[14] https://githubhelp.com/machdyne/qqspi
> QQSPI Pmod-compatible 32MB PSRAM module ... The QQSPI module provides access to four Quad SPI devices via a 12-pin Pmod™ compatible interface.

---

## 九、附录：补充一手证据与结论精确化（补录）

正文第一至八章基于一次独立检索；本附录补录另一轮检索里可直接核查的官方页与镜像页，用途有三：补齐乐鑫官方 QSPI PSRAM 器件手册（正文此前只引了 ESP-IDF 文档）、修正并新增几个可复用仓库、把"类 FIFO 空白"的边界说得更准。所有链接为官方原页或检索可见的镜像页；`github.com` 原域在本环境仍不可直连，star 数与精确提交日期以原页为准。**【2026-11-22 二次核实补正】** 本机 `api.github.com` 可达，本轮仓库元数据已全部经 API 复核。新增引用编号 [15]–[24] 在附录末尾单列，不与正文引用区混排。

> **v1.1 阅读提示**：本章结论（乐鑫手册 512B 页、qqspi 含 `rtl/`、flex_qspi / axi-qspi 骨架、类 FIFO 精确边界）已回写进正文摘要、第二章表2 注、第五章类 FIFO 条目与第六章层次四，此处保留原始补录过程与逐条证据。**若附录表述与正文不一致，以正文为准。**

### A. 乐鑫官方 QSPI PSRAM 数据手册（正文缺项，补齐）

**ESP-PSRAM16H Datasheet v1.1**（乐鑫官网 PDF，2020-10-13）[15]：16 Mbit、3.3V、SOP8-150mil、最高 133MHz、SPI/QPI、512-byte Pages、Standard/Quad SPI。目录包含 Mode Register 定义与读写、SPI/QPI 读写操作、SPI Quad Mode Enable、QPI Quad Mode Exit、Reset Operation、**Toggle Burst Length**、Read ID、I/O Timing 与 AC 电气特性。这是"乐鑫 psram"最直接的一手器件资料，说明乐鑫自家颗粒与 APS6404L / LY68L6400 / IS66WVS 同属 SPI/QPI SDR 命令族——正文第二章的 150μs 上电、66h+99h 复位、35h 进 QPI、C0h 切 wrap、9Fh 读 ID 流程在乐鑫手册里同样成立，因此同一个状态机按 ID 参数化即可通吃。

**必须注意的差异（v1.2 修订）**：**16Mbit 档（ESP-PSRAM16H、APS1604M）页大小是 512 字节**，64Mbit 档（APS6404L / LY68L6400 / IS66WVS4M8ALL）才是 1024 字节 [6][11][15][16][23][34][41]；APS1604M 还额外支持寄存器可配 wrap 长度 16/32/64/512，不能套用 64Mbit 档的「32B / 1K」二选一。正文第六章把 AXI burst 按 32B 切片是对的（Wrap32 与页大小解耦），但"Linear 模式跨页"与 `tCEM` 相关的事务长度上限必须做成参数 `PAGE_BYTES`，按读 ID 结果选 512 或 1024，不能写死 1K。

### B. 项目定位修正与新增可复用仓库

1. **machdyne/qqspi 定位修正**（已在正文 3.5 节就地改）：仓库含 `rtl/`，Verilog 占 44.7%，不是纯 PCB 仓 [20]。LiteX issue #25 里 machdyne 原话即 "I have some working Verilog for QSPI PSRAM in this repo: https://github.com/machdyne/qqspi"，并说明 APS6404L-3SQR-SN 需 `dummy=6` 才跑通 [3]。

2. **RPG-7/flex_qspi**（新增，最贴近"类 FIFO"）[19]：APB4 + AXI4 双主机口的 Quad SPI Master，fork 自 `retroSoC/qspi`。其架构核心是**命令 FIFO + command stream mode**：控制寄存器 `base+20` 写命令字即可驱动一串事务（`0x1XX` SPI Tx、`0x2XX` SPI Rx、`0x6XX` QPI Tx、`0x7XX` QPI Rx、`0x8XX`–`0xBXX` 循环等待等），配 TX/RX FIFO 与高/低水位中断、`[29:28]` 选 SPI/DPI/QPI、SPI_MODE 0–3 可编。它面向通用 QSPI 器件而非 PSRAM 语义，但"用 FIFO 喂命令流 + 水位反压"正是用户说的类 FIFO 接口在公开世界里最接近的骨架；改造点为：去掉 NOR 的擦除/状态轮询、把命令表换成 03h/0Bh/EBh/02h/38h/35h/F5h/66h+99h/C0h、加 wrap 边界切分与 CS# 高插入。

3. **persimmonsai/axi-qspi**（新增，AXI4 wrapper 的最佳移植模板）[18]：AXI4→QSPI bridge，Solderpad Hardware License v2.1、SystemVerilog、Bender 管理（依赖 PULP AXI）、Verilator CI，2026 年仍在提交。特性：AXI4 从口数据/地址宽度可配（默认 32bit）、寄存器直控模式 + XIP 内存映射模式（AXI 读自动翻译成 SPI 读命令）、最多 4 个 CS 且基址/掩码可配、**上电自动初始化**（例如自动使能 Quad Mode）、内部 TX/RX FIFO、PeakRDL 生成寄存器 RTL 与 C 头文件。它是 NOR Flash 语义，但"AXI4 从 + 自动初始化 + 内部 FIFO + XIP 地址译码"的分层几乎就是正文第六章层次三想要的形状；改造清单：删 ERASE/WEL/状态轮询、把 dummy cycles 参数化、写路径改 02h/38h 且不做页编程等待、加 32B 切片与事务间 CS# 高、BVALID 必须等最后一片 CS# 拉高后再给。

4. **Chisel-blocks/qspi_master**（新增，Chisel 体系 PHY 起点）[24]：Chisel/Scala 生成 Verilog，Apache-2.0 与 BSD-3-Clause 双许可，191 次提交；单线/四线读写 FSM、SCK 分频可配、下降沿发送上升沿采样、Modelsim + MT25QL128ABA QSPI Flash 模型验证。Scala/Chisel 团队可拿它当 PHY，命令层仍需按 A 节参数化重写。

5. **AccurateRTL/lio_qspi_axil** 正文已列；补一条原文口径：topic 摘要为 "QSPI controller for Leningrad IO subsystem. Can support memory map to QSPI PSRAM"，标签 `axilite/qspi`，SystemVerilog，2024-09-19 更新，2 star；License、目标型号、板级验证仍未核实。

### C. 商业 IP 的接口语义（非开源，仅当黄金模型）

正文只点了 Arasan 与 CAST 的名字，这里补两家公开产品页里对自研 wrapper 最有用的字段：

- **Altera Partner「UHS OPI PSRAM Controller」**[21]：AXI4 内存映射 **with outstanding addresses** + APB 控制寄存器，支持 wrap 与 continuous burst、auto-initiate（减少固件初始化负担）、Global Reset / Self-Refresh / ZQ Calibration 由 CSR 暴露，Octal-SPI **DDR**，适配 AP325608AOKx(x8) / AP325616AOKx(x16)，Encrypted Verilog、Production、带 SystemVerilog/UVM testbench 与 protocol checker。属 OPI/DDR 邻近方案，不计入主结论；但「AXI4 outstanding + WRAP/INCR + 自动初始化 + 低功耗 CSR」正是自研 AXI4 从口该照抄的接口语义清单。
- **Arasan xSPI PSRAM x16 Master IP**[22]：JESD251C、16-bit xSPI（兼容 Octal/Quad/Dual SPI）、**Memory-Mapped AXI4 Slave** + 可选 **DMA AXI4 Master**、APB 或 AXI4-Lite 配置口、可配置 R/W 命令、独立 AXI 时钟与时钟分频/门控、**Return Async FIFO**、CS#[3:0] / CK/CK# / DS / RESET# / WP# / INT#。其中 Return Async FIFO 是读返回跨域的成熟做法，对应正文第六章"读数据用深 FIFO 吸收 SCK 域→AXI 域延迟"；"独立 AXI 时钟 + 配置口分离"也值得在 FPGA 上照做（用户域 100–200MHz、SCK 84–133MHz 不必同源）。

### D. 手册镜像与中文资料补充链接

- **LY68L6400 Rev0.3 手册镜像**[16]（ElectroDragon，本次可直接读）：33MHz(normal read) / 100MHz(fast read)、SPI/QPI、8M×8、1K byte/page、单 3.3V、SOP-8；POWER-UP INITIALIZATION 明确 150μs 自初始化，期间 SCLK 低、CE# 高、SIO 全低，且 150μs 后需在 CE# 高期间给**至少 1 个时钟**才算复位完成。**v1.2 注**：该镜像及 Rev0.4 的 100MHz 均为旧版口径；Lyontek 官网现行 **Rev1.2 已把 0Bh/EBh/02h/38h 提到 133MHz（跨页 84MHz）**[33]，做约束请以 Rev1.2 为准，Rev0.3/0.4 仅作上电初始化与命令时序兜底。
- **APS6404L-3SQR 参数页**[23]（经销商，二手）：2.7–3.6V、SPI/QPI SDR、133MHz@3.0V±10% 与 109MHz@3.3V±10%（32B wrap）、84MHz 线性突发、8M×8（A[22:0]）、1024B page、自管理刷新、软件复位、SOP-8/USON-8、50Ω 输出驱动。与正文表2 一致，仅作交叉核对；**时序约束仍以 AP Memory 原厂 PDF 为准**。
- **CSDN《基于FPGA的APS6404L-3SQR QSPI PSRAM驱动设计(1)》**[17]（检索摘要可读、原文 URL 本次未解析，标未核实）：给出上电 ≥150μs(tPU，期间 CLK 低 / CE# 高 / SIO 低)、0x66+0x99 背靠背软件复位、复位后 ≥50ns(tRST)、默认线性突发（可跨页、≤84MHz）与 32B wrap（109/133MHz）切换、QPI 进/出必须分别在 SPI/QPI 态发送、读数据在 CLK 下降沿后 tACLK(2~5.5ns) 输出故 FPGA 应在下降沿采样。与正文第二章五条硬规则一致，可作中文侧时序讲解补充。

### E. 对"类 FIFO 没人做"的精确化

正文第五章的判定**仍然成立**，但边界要收紧一层：公开范围内不存在**以 valid-ready / AXI-Stream 数据口为主接口、且实现 QSPI PSRAM 语义（C0h wrap、66h/99h 异常恢复、CS# 保自刷新）**的开源控制器。已经存在的是三类"半成品"：

| 已有件 | 性质 | 离目标还差什么 |
|---|---|---|
| flex_qspi 命令 FIFO / command stream[19] | 通用 QSPI 命令流引擎，有 FIFO 水位反压 | 命令表是通用 QSPI，缺 PSRAM 初始化、wrap 切分、CS# 保刷新 |
| AXI4→QSPI 核内 TX/RX FIFO[18] | 桥内部缓冲，不对外暴露流式口 | 对外仍是 AXI4 从口，需把 FIFO 升格成主口 |
| AHB↔QSPI 桥间 async FIFO CDC 件[9] | 跨域中间件，作者自述未集成 | 不含地址自增、不含协议语义 |

所以自研流式口的真实工作量不是"从零写 FIFO"，而是"把命令 FIFO 升格成带地址自增、wrap 边界与背压保护的顺序引擎"；正文第六章层次四约 150 行、2 人日的估算不变，且现在有了可直接读的骨架（flex_qspi 命令字编码 + axi-qspi 的 TX/RX FIFO 结构）。

### 附录新增引用

[15] https://www.espressif.com/sites/default/files/documentation/esp-psram16h_datasheet_en.pdf
> ESP-PSRAM16H Datasheet v1.1 ... 16 Mbit ... 3.3 V ... 133 MHz ... SPI mode / 512-byte Pages / Standard, Quad SPI ... 10. Toggle Burst Length Operation ... 9. Reset Operation

[16] https://www.electrodragon.com/w/images/0/04/LY68L6400_0.3.pdf
> 64M Bits Serial Pseudo-SRAM with SPI and QPI ... Clock rate: 33MHz(max) for normal read, 100MHz(max) for fast read ... 1K byte per page ... POWER-UP INITIALIZATION ... require 150μs ... after the 150μs period, the device requires at least one clock during CE# high

[17] CSDN《基于FPGA的APS6404L-3SQR QSPI PSRAM驱动设计(1)》（检索摘要，原文 URL 本次未解析，未核实）
> 电压稳定等待 ≥150μs(tPU) ... 复位使能(0x66)+复位(0x99) ... tRST ≥50ns ... 默认线性突发(跨页, 最高84MHz) ... 32字节环绕突发(109/133MHz) ... 下降沿后 tACLK(2~5.5ns) 输出

[18] https://github.com/persimmonsai/axi-qspi
> AXI QSPI Controller — A high-performance AXI4-to-QSPI bridge ... AXI4 Slave Interface ... Memory Mapped Mode (XIP) with automatic address translation ... Auto-Initialization ... FIFO Buffer: Internal TX and RX FIFOs ... Solderpad Hardware License v2.1 ... Verilator CI

[19] https://git.codeproxy.net/RPG-7/flex_qspi
> An APB4-based and AXI4-based Quad SPI Master Controller ... Command FIFO W Command buffer ... mode 0 = conventional, 1 = command stream mode ... 0x1XX SPI Tx ... 0x6XX QPI Tx ... [29:28] Q/D/SPI select

[20] https://github.com/machdyne/qqspi
> QQSPI Pmod-compatible 32MB PSRAM module ... rtl/ ... LICENSE.md ... Languages Python 55.3%, Verilog 44.7% ... 11 Commits, 14 stars ... Lone Dynamics Open License（KiCad 部分 Apache-2.0）

[21] https://www.altera.com/partners/offering/po-2500/uhs-opi-psram-controller-silicon-proven-ip-altera-devices
> Ultra-high-speed OPI PSRAM controller for APMemory UHS devices (x8/x16), with Octal-SPI DDR, AXI4 memory-mapped access (with outstanding addresses), APB control, wrap & continuous burst modes ... Encrypted Verilog, Verilog ... Production

[22] https://www.arasan.com/product/16-bit-xspi-psram-master/
> Memory-Mapped AXI4 Slave Port / (Optional) Direct Memory Access AXI4 Master Port / APB or AXI4-Lite Configuration Port ... Return Async FIFO ... JESD251C ... backward compatible with Octal, Quad, and Dual SPI

[23] https://www.sramsun.com/show-22-1716-1.html
> APS6404L-3SQR ... 4个SDR I/O引脚, 以SPI或QPI模式工作, 频率高达133MHz ... 32字节封装突发 133MHz@3.0V / 109MHz@3.3V ... 线性突发 84MHz ... 页面大小 1024字节 ... 自我管理刷新

[24] https://github.com/Chisel-blocks/qspi_master （2026-11-22 经 API 核实：存在，Apache-2.0，191 commits）
> Qspi master ... reading and writing to flash memory in both single and quad modes ... adjustable division relative to the system clock ... Apache-2.0, BSD-3-Clause ... verified with MT25QL128ABA qspi flash memory model in modelsim

---

## 十、追问补录：多时钟域、模式纯度、速率与动态切频

针对「这些核做没做多时钟域 / 是否都是 QSPI / 速率几何 / 跨页不能满 133MHz 是否要靠调时钟」四问，补一轮定向核查。新增引用 [25]–[32] 单列于本章末尾。

> **v1.1 阅读提示**：本章不是补丁而是推导底稿——F 节（时钟域）已回写摘要第 6 条与 5.1 表5b、第六章层次五；G 节（模式纯度）回写 5.1；H/I 节（速率、料号坑、tCEM 8µs/3µs 分档）回写第二章表2 注、硬规则二/三、表7；J 节（动态切频与带宽估算）回写摘要第 8 条、5.1、第六章层次六与表6、第八章第 5/6 条。**结论以正文为准，本章保留完整表格、计算与证据链供评审追溯。**

### F. 多时钟域：开源核几乎全是「单时钟域 + 同源分频」，真 CDC 只在商业 IP

先把术语钉死，否则容易误判：**同源分频**（一个 `sys_clk`/`HCLK` 进来，SCK 由分频器或 clock-enable 产生）属于同步派生时钟，STA 里同一条 clock 组即可收敛，不需要 CDC 元件；**独立总线时钟 + 异步 FIFO** 才是真多时钟域。开源核全部落在前者。

| 项目 | 时钟结构 | 判定 |
|---|---|---|
| EF_PSRAM_CTRL_V2 | AHBL wrapper 只有 `HCLK/CLK` 一个时钟口，`sck` 同源派生；无第二时钟、无异步 FIFO | 单域同步；运行时可改的是 `wait_states` 寄存器，**不是 SCK 频率** |
| retroSoC/psram | README：`Programmable prescaler max division factor is up to 2^20, can be changed ongoing` + `Static synchronous design` | 单域同步，但**开源里唯一具备运行时改 SCK 速率的硬件机制**；`Static synchronous` 说明不是异步 CDC [7] |
| RPG-7/flex_qspi | 控制寄存器 `[7:0]` baud divider 可配；APB4 与 AXI4 共用时钟口 | 单域同步，分频可写 |
| haddecks spi_ram.py | 由 LiteX `sys_clk` 分频 | 单域同步 |
| Chisel-blocks/qspi_master | 独立 `clockgen` 子模块做系统时钟分频 | 单域同步 |
| ytcheng-lab Async-FIFO 笔记 | 500MHz AHB ↔ 104MHz QSPI PSRAM | **唯一明确的异步 CDC FIFO**，但作者自述未集成进桥 [9] |
| Arasan xSPI PSRAM x16 | `Separate AXI clock (Optional)` + `Clock Divider` + `Return Async FIFO` | 真·多时钟域，读返回跨域用 async FIFO [22] |
| CAST xSPI-MC | `programmable input delay lines ... dynamically programmable at run time or during initialization and calibration` | 调的是**采样相位/延迟线**，不是主时钟频率 [29] |

**结论：拿不到现成的 CDC 骨架。** 若要「AXI 200MHz ↔ SCK 84/133MHz」独立时钟，必须自己加双侧 async FIFO（命令/写数据下行、读数据上行）+ 指针同步，Arasan 的 `Return Async FIFO` 与 ytcheng-lab 笔记是仅有的两个可参照结构。工程上更省事的是让 AXI 与 SCK 同源于一个 PLL、只用整数分频，省掉全部 CDC 验证。

### G. 模式纯度：不都是 QSPI，至少三种混法

| 类别 | 项目 | 说明 |
|---|---|---|
| 纯 QSPI(1-1-4) / QPI(4-4-4) PSRAM 语义 | EF_PSRAM_CTRL_V2、haddecks `spi_ram.py`、machdyne/qqspi `rtl/`、Silice `qpsram`、tang-nano-psram | QPI 属 QSPI 家族（仅命令/地址也走 4 线），SDR，可计入主结论 |
| QSPI 通用引擎（非 PSRAM 语义） | lio_qspi_axil、flex_qspi、persimmonsai/axi-qspi、Chisel-blocks/qspi_master | 命令表是通用 QSPI/NOR，需替换 PSRAM 命令集与初始化 |
| 混了 OPI / Octal DDR | retroSoC/psram（README 明写 `SPI, QPI and OPI mode`；组织页写 `32MB DDR OPI PSRAM`） | **不是纯 QSPI**，评审时确认 OPI 路径可综合关闭 [7][4] |
| 商业通吃型 | Arasan xSPI PSRAM x16（JESD251C，兼容 Octal/Quad/Dual）、CAST xSPI-MC（1x–16x + HyperBus/Xccela） | 不计入主结论，只借接口语义 |

所以「都是 QSPI 吗」的准确答案是：**真正按 QSPI PSRAM 语义写的只有 5 个，且其中只有 EF 与 LiteX 带总线口**；retroSoC 是 QPI+QPI+OPI 混合，商业 IP 是 xSPI/HyperBus 通吃。

### H. 速率与一个容易踩的料号坑（对正文表2 的重要修正）

APS6404L 手册 8.2 节原话（RP2350 论坛逐字引述）[25]：

> 133MHz for 32 Bytes Wrapped Burst operation at VDD=3.0V±10% / 109MHz for 32 Bytes Wrapped Burst at VDD=3.3V±10% / 84MHz for Linear Burst operation. Page size is 1K (CA[9:0]). Default burst setting is Linear Bursting that crosses page boundary in a continuous manner. **Note however that burst operations which cross page boundary have a lower max input clock frequency of 84MHz, and it can cross page boundary one time only in a burst.**

三个必须写进设计文档的要点：

1. **133MHz 不是通用工况**：只在 32B wrap、不跨页、且电压档/料号匹配时成立；线性/跨页一律降到 84MHz。
2. **单次 burst 只能跨一次页边界**——正文第六章「按 32B 切片」是对的，但还要额外加一条「每笔事务最多跨 1 个 1K 页」的检查。
3. **料号后缀坑**：经销商料号表 [26] 把 `APS6404L-3SQR-SN`（3.0V）标成 **84(SDR)**、`-3SQRX-SN` 84(SDR)、`-3SQR-ZR` 84(SDR)，只有 1.8V 的 `-3SQN-SN` / `-3SQN-ZR` / `-3SQNX-SN` 才标 **133(SDR)**。这与正文表2「3.0V→133MHz」的口径冲突（可能是经销商按「线性突发最大 data rate」标、与手册按「32B wrap 最大 SCK」标的口径差异）。**常见 3.3V SOP-8 的 -3SQR-SN 很可能拿不到 133MHz**；写 SDC 前必须按手上料号后缀查原厂 PDF 的 Ordering Information 表，不要拿营销页的 133MHz 当约束。国产兼容料 CSS6404LS-LI 同样口径：133MHz@3.0V±10% 32B wrap / 109MHz@3.3V±10% / 84MHz 线性跨页、连续带宽标 84MB/s、单次突发仅支持一次页面跨越 [30]。

**其余型号口径（v1.2 更正）**：LY68L6400 现行 **Rev1.2 为 133MHz（非跨页）/ 84MHz（跨页）**，正文此前的 100MHz 是 Rev0.3/0.4 旧口径，偏保守低估一档[33][6][16]；IS66WVS4M8ALL 104MHz@1.8V[11]；ESP-PSRAM16H 133MHz 且**页大小 512B**[15]；**APS1604M 也是 512B 页**、144MHz Wrap / 84MHz Linear 512、wrap 长度可配 16/32/64/512[34][41]。

**跨页降频的本质**不是信号完整性，而是 DRAM 阵列跨行需要额外的行激活/预充电时间，叠加「自刷新只能在 CS# 高时做」这一硬约束——长 burst 既拖慢跨行又饿死刷新，器件厂就用降频 + tCEM 两道闸把主机框住 [5][27]。

### I. tCEM：从「单一 8µs」改为「按料号+温度档分列」（v1.2 修订）

rsemu 的 APS6404L 器件模型注释给出 tCEM = 8µs，并换算为「84MHz 时 672 SCK、60MHz 时 480 SCK」[27]；这在 **standard 温度档**是对的，但**泛化到全部料号会出事**。本轮补到的一手 AC 表如下[33][34][35][36][37]：

| 料号 / 档位 | tCEM | 84MHz | 60MHz | 133MHz | 来源 |
|---|---|---|---|---|---|
| LY68L6400 Rev1.2 | **8µs** | 672 | 480 | 1064 | 官网 Rev1.2 AC 表[33] |
| APS6404L-3SQR-SN Standard | **8µs** | 672 | 480 | 1064 | AC Characteristics「CE# low pulse width tCEM 8µs Standard grade」[37] |
| APS1604M-3SQR Standard | **8µs** | 672 | 480 | 1064 | Table 13[35] |
| APS1604M / -SQR **Extended(105°C)** | **3µs**（Rev2.6 前 4µs） | **252** | 180 | 399 | 官方 v2.8 Change Log 2.6「Revised tCEM value from 4us to 3us @105C」[34]；旧版 Table 13 写 4µs[35] |

所以正确写法是 `CS_LOW_MAX_CYC = F_SCK × tCEM(料号, 温度档)`，由 boot FSM 读 ID 后装载；**把 8µs 用在 APS1604M extended 档会超限 2.67×**。另：手册对 CS# 高的约束是 **tCPH（约 18–50ns）与 tCHD（约 3ns）**，不是「CS# 高 ≥ tCEM」——v1.1 第四章该句概念写反，v1.2 已更正。STM32 OCTOSPI 的 `DCR3.CSBOUND / MAXTRAN`、RP2350 QMI 的 `MAX_SELECT` 就是为这道闸存在的[25][27]。

### J. 动态切频：方向对，但成熟解法不是切 SCK 频率

**最佳一手工程证据是 RP2350 的 QMI** [25]：Pimoroni Pico Plus 2 板载 APS6404L-3SQR，超频到 280MHz/3≈93.33MHz 跑长 burst 出错，社区给出的修复不是降频，而是四个寄存器字段协同：

| QMI 字段 | 作用 | 对应自研 RTL 的模块 |
|---|---|---|
| `MAX_SELECT` | 强制单次 CS# 拉低最长时长 | tCEM 切片计数器（**8µs 或 3µs 按料号装载**） |
| `MIN_DESELECT` / `COOLDOWN` | CS# 高最小间隔，保证内部刷新 | `CS_HIGH_CYC`，并随频率档联动 |
| `PAGEBREAK`（1K / 256） | 按页切断，避免跨页 | 页边界检测 + 单 burst 最多跨 1 页 |
| `RXDELAY` | 采样相位微调（CLK 8mA / 其余 4mA，实测取 0x3） | IDELAY / 可编程采样延迟 [28] |

即「**固定一个安全 SCK 档 + 按事务形状切片 + 运行时调采样点**」，而不是运行时改主频。CAST 的运行时可编程 delay line [29]、CETC55 论文里 128 级 0.1ns 延迟链做动态采样时钟 [28] 是同一思路的商业/学术版本。

**算一笔账**（QPI 4-4-4：开销 = cmd 2 + addr 6 + dummy 6 = 14 SCK，数据 2 SCK/Byte；CS# 高按 4 SCK 插）：

| 方案 | 单事务构成 | 有效带宽 | 备注 |
|---|---|---|---|
| 84MHz Linear，按 tCEM 8µs 切到 ~329B（数据 658 SCK） | 开销 14 + 数据 658 + CS# 高 4 = **676 SCK** ≈ 8.05µs | **≈40.9 MB/s** | 逼近 42MB/s 线速，唯一能连续大块读；**3µs 档须另算**（252 SCK 上限） |
| 133MHz Wrap32，每 32B 切一次 + 4 SCK CS# 高 | 14 + 64 + 4 = 82 SCK ≈ 0.617µs | **≈51.9 MB/s** | 线速 66.5MB/s、效率 ~78%；每 32B 要重发地址，不能跨页连续 |

133MHz wrap32 即便被 32B 切片吃掉 ~22% 开销，仍比 84MHz linear 快约 **27%**（v1.1 写 +25% 为约数，本轮逐项复算为 +26.9%）；但代价是必须逐 32B 重发地址、无法跨页连续。所以双档切换的收益**只在「随机小粒度（CPU 取指 / cache line）」与「流式大块（帧缓冲）」混合负载里才划得来**，纯流式场景固定 84MHz linear 反而最省心。

若确实要双档（84 / 109或133），五条硬约束：

1. **只在 CS# 高、无 outstanding、FIFO 排空的事务边界切**，绝不中途切；切频期间禁止新事务。
2. 用 glitch-free clock mux（Xilinx `BUFGMUX`、Gowin 时钟选择原语），或更省事的「单一 PLL + 可在线改分频器 + shadow register + BUSY 位」：分频值只在计数归零 / 时钟低电平时装载，避免 runt pulse 与占空比违例 [31]。retroSoC 的 `can be changed ongoing` 正是该被利用的机制，但要自己补 shadow/busy 语义。
3. **切频必须与 `wait_states`/dummy、C0h wrap 模式、采样相位成组更新**：35h 进 QPI 后命令/地址/数据全 4 线，1-1-4 与 4-4-4 的 dummy 数不同，单独改分频不改 dummy 会采错一位。
4. 切频后首笔事务前留 ≥1 个 CS# 高 SCK，给颗粒内部状态机 settling。
5. 更正确的抽象是**「按事务类型选档」而非全局 DFS**：地址跨 32B / 1K 边界或长度超过单页的那笔，自动落 84MHz 档；短于 32B 且不跨界的随机事务走 109/133MHz 档。把 `F_SCK_SEL` 做成 AXI/AHB 事务译码的一位置，比让软件写 DFS 寄存器安全得多。

一句话：**把「动态调时钟」换成「固定安全 SCK + 按 tCEM/页边界切事务 + 运行时调采样相位 +（可选）双分频档在事务边界切换」**，这是 RP2350 QMI、STM32 OCTOSPI、CAST/Arasan 三条线共同验证过的做法；为跨页丢掉的那 49MHz，靠切事务长度与采样余量补回来，比冒险切主频划算。

### 本章新增引用

[25] https://forums.raspberrypi.com/viewtopic.php?p=2345801
> This board uses APS6404L-3SQR QSPI PSRAM ... 133MHz for 32 Bytes Wrapped Burst at VDD=3.0V±10% / 109MHz at 3.3V±10% / 84MHz for Linear Burst ... burst operations which cross page boundary have a lower max input clock frequency of 84MHz, and it can cross page boundary one time only in a burst ... MAX_SELECT, MIN_DESELECT, PAGEBREAK, COOLDOWN, RXDELAY (QMI timing)

[26] https://www.sramsun.com/show-21-1737-1.html
> APS6404L-3SQR-SN 84(SDR) 3.0 ... APS6404L-3SQN-SN 133(SDR) 1.8 ... 线性突发支持高达84MHz，并且只要满足tCEM，就可以跨越页面边界

[27] https://docs.rs/rsemu/latest/src/rsemu/dev/psram.rs.html
> It can only refresh while the chip select is high ... the datasheet specifies tCEM, a maximum time the chip select may stay low — 8 µs ... stm32.octospi grew DCR3's CSBOUND and MAXTRAN ... 8 µs is 672 cycles at 84 MHz, 480 at 60

[28] http://gtdzx.cetc55.com:81/CN/10.12450/j.gtdzx.202506011
> 通过时钟沿的配置与时钟相位的延时，来产生一个动态的采样时钟 ... CLKDELAY_CR[7:0] 128级高精度延迟链 ... 每级0.1ns ... RWDS为HyperRAM模式下的采样时钟

[29] CAST xSPI-MC 增强版新闻稿（检索可见转载页，原厂为 cast-inc.com，未核实）
> runtime-programmable protocol engine ... programmable input delay lines across all operating modes, including SDR/DDR, 1x–16x ... dynamically programmable at run time or during initialization and calibration

[30] https://www.eepw.com.cn/zhuanlan/202607/398373.html
> CSS6404LS ... 3.0V±10% 32字节打包突发 133MHz / 3.3V±10% 109MHz / 线性突发 84MHz ... 默认线性突发可跨页，最大输入时钟84MHz，且单次突发仅支持一次页面跨越

[31] https://www.positioniseverything.net/configurable-dividers-for-soc-block-level-clocking/
> Changing a divider value while running ... can produce a runt pulse ... shadow register plus explicit commit ... glitchless muxing ... waits until both clocks are in a known inactive state

[32] https://electronics.stackexchange.com/revisions/346690ec-28d1-4e8a-882b-e6bb1bfec98a/view-source
> each subunit has 2 or more clocks: I/O clock, internal block-level clock(s), AXI fabric ... each transition is treated as a clock boundary crossing ... a retiming slice like a FIFO or register with handshake

---

## 十一、v1.2 勘误核实记录（对 7 条更正建议的独立复核）

用户提出 7 处「必须更正」与若干「核实为正确」的抽核项。本轮按**原厂 PDF 原文 → GitHub raw RTL 源码 → 逐条数值复算**三条路径独立复核，不直接采信建议本身。总结论：**5 条完全成立、2 条成立但需限定料号/版本、1 条附带的判定（「与 §10J 冲突」）降级为「口径不同」**。所有成立项已回写正文并在表7、硬规则、回归用例、评审否决项四处落地。

### K. 逐条判定

| # | 判定 | 独立核实依据 | 文档处置 |
|---|---|---|---|
| **E1 严重** | ✅ **完全成立** | 四份手册措辞一致：LY68 Rev1.2 **Table 4**[33]、APS1604M-3SQR **Table 6**[35]、APS6404L-SQRH v3.8 **Table 3**[36] 均为 `'b0101_0101 → FAIL` / `'b0101_1101 → PASS`，并注「Default is FAIL die, only mark PASS after all tests passed」；ISSI IS66WVR4M8ALL Rev.A2 §6.1 为「55h = Not Passed Yet / 5Dh = Passed」[38]。**二次复核补强**：乐鑫同族 ESP-PSRAM64 Datasheet **Table 6-1 已直接读到原文**——`'b0101_0101 Fail / 'b0101_1101 Pass`，Note「The default is FAIL, which is changed to PASS only after all tests are passed」，且 Figure 6-7 标「SPI Read ID 'h9F (Available Only in SPI Mode)」[42]；ESP-PSRAM16H 中文版 PDF 正文仍抓取失败。故判定由「用户引述 + 四份交叉」升级为**乐鑫一手原文 + 四份同族手册五重印证**，E1 不再有任何证据缺口。 | 表7 四列全部改写为 55h=FAIL / 5Dh=PASS；新增硬规则六、回归⑮、一票否决项；摘要第 9 条标为「会把坏 die 判为合格」的严重错误 |
| **E2 中 → 二次复核建议升为「严重」** | ✅ **完全成立，精确到行号；影响面比建议更大** | 通过 GitHub tree API 定位到 `hdl/rtl/bus_wrapper/EF_PSRAM_CTRL_AHBL.v` 并抓取 raw 源码[39]：第 200–203 行 `RD_CMD_REG<=8'h03; WR_CMD_REG<=8'h02; EQPI_CMD_REG<=8'h35; **XQPI_CMD_REG<=8'hF5;**`，全文检索 `8'hFE` **零命中**；同轮独立下载 V2 `README.md` 第 76 行确认写 `0x000000FE`。且 LY68 Rev1.2 / APS6404L / APS1604M 三家手册 Exit Quad Mode 均为 **F5h**[33][35][36]，FEh 是未定义命令——**照 README 默认值发 FEh 会退不出 QPI、异常恢复路径锁死，不只是「文档自相矛盾」**，故严重度应从「中」上调。 | §3.1 改为 F5h 并保留「README 0xFE vs RTL 8'hF5」差异说明；回归③；摘要第 9 条 |
| **E3 中** | ✅ **完全成立** | Lyontek 官网 `LY68L6400-1.2.pdf`[33] 命令表：0Bh/EBh/02h/38h/35h/F5h/66h/99h/C0h 全部 **133MHz**，注 1「133MHz max without crossing page boundary, 84MHz max when burst commands cross page boundary」、注 2「Linear burst is prohibited」（限 133MHz 档）。**Rev0.3/0.4 命令表确为 100MHz**[6][16]，属版本差而非虚标。⚠️ **二次复核收紧**：v1.2 曾写「SOP 133MHz / DFN 144MHz」，但 Lyontek 官网 Rev1.2 FEATURES 原文只给「133MHz (non-page boundary crossing) / 84MHz (page boundary crossing)」并**未按封装分频**；144MHz 仅见于经销商选型页[43]，本轮未在一手手册复现，**已降级为二手口径、不作为约束依据**。 | 表2 改标题为 Rev1.2 并逐行改频率；表7、§5.1、第十章 H 节、第七章证据分级同步；回归⑧加 133MHz 非跨页档；第九章 D 节标注 Rev0.3 仅作上电时序兜底 |
| **E4 中** | ⚠️ **成立，但须限定为「APS1604M extended 档」** | APS1604M-3SQR Table 13：Standard **8µs** / Extended **4µs**[35]；AP Memory 官方 v2.8 Change Log 2.6（2021-10-08）「**Revised tCEM value from 4us to 3us @105C**」[34]；LY68 Rev1.2 AC 表 **8µs**[33]；APS6404L-3SQR-SN AC 表「CE# low pulse width tCEM **8µs Standard grade**」[37]。故 8µs 对 standard 档与 APS6404L/LY68 都成立，**只对 APS1604M extended(105°C) 超限 2.67×**；旧手册还可能是 4µs（2× 超限）。⚠️ **二次复核边界**：本轮直接抓取 [35] 镜像的 §19.5 Table 13，读到的是 **Extended 4µs / Standard 8µs**（与文档引文一致）；[34] 官方 v2.8 PDF 本轮抓取失败，**Change Log 2.6「4us→3us @105°C」未独立复现**，3µs 采信文档引述。工程上按 3µs 兜底比按 4µs 更保守、无安全风险，但冻 RTL 前建议回原厂 v2.8 原文确认该条修订适用料号范围。 | 硬规则二新增 5 行分档表；`CS_LOW_MAX_CYC` 全文改为 `F_SCK × tCEM(料号,温度档)`；表7 新增按档列；第十章 I 节给出 8/3µs 在 60/84/133MHz 下的 SCK 折算（3µs@84MHz=252）；回归⑥、一票否决项、J 表同步 |
| **E5 中** | ✅ **算术错误成立**；⚠️「与 §10J 口径冲突」**降级为「口径不同，非数值冲突」** | Python 逐项复算：① 70 SCK = **1-1-1 全单线**（8+24+6+32），不是 QPI；② 4B/700ns = **5.71MB/s = 45.7Mbit/s**，原文「45MB/s」是 Mbit/s 误标为 MB/s（8×）；③ QPI 4-4-4 = 2+6+6+8 = **22 SCK / 220ns / 18.18MB/s**（含 4 SCK CS# 高为 15.38MB/s），1-1-4 = 8+24+6+8 = **46 SCK / 460ns / 8.70MB/s**（原稿把地址相位误按 4 线 6 SCK 计，得 28 SCK）；④ §10J 的 51.9MB/s 是「每事务 32B 连续流」口径，与「单笔 4B」是**不同事务粒度**，改完后不冲突而是效率曲线两端（18.2 → 51.9）。但原文「单笔极限 45MB/s，需背靠背才能逼近 50MB/s 线速」逻辑确实坏掉（45 已接近 50）。 | 第四章「其二」重写为三模式对照表并明确粒度关系；摘要第 9 条；顺带修正 J 表「14+672=686」应为 **676 SCK**（含 4 SCK CS# 高）、「~336B」应为 **~329B**、「+25%」为约数（复算 **+26.9%**） |
| **E6 轻** | ✅ **完全成立**，且比建议更多一层 | APS1604M-SQ v2.7/v2.8 规格页与 -3SQR 系列[34][41]：**Page Size 512 bytes**、Linear **512** 长度突发（84MHz）、**寄存器可配 wrap 长度 16/32/64/512**。即 16Mbit 档不只页大小不同，wrap 长度集合也不同。 | 表7 新增「16Mbit 档」整列 + 「Wrap 长度可配」行；表2 注、第九章 A 节、第十章 H 节同步；`WRAP_LEN` 加入 boot FSM 判型参数 |
| **E7 轻** | ⚠️ **工程结论成立，但「9F=33MHz、QPI N/A」不是全族通则** | **33MHz ✅**：APS6404L-SQRH v3.8 与 APS1604M-3SQR 命令表均标 `Read ID 'h9F ... 33 ... N/A`[35][36]。**QPI N/A ⚠️**：对 APS6404L-SQRH、LY68 Rev1.2 成立[33][36]；但 **LY68 Rev1.2 的 9F 标 133MHz**[33]、**APS1604M v2.8 有 §13.2 QPI Read ID**（change log 2.16 追加 84MHz 上限）[34]、**ESP-PSRAM16H 有 §11.2 QPI 读取 ID 操作**[13]。 | 采纳「读 ID 阶段统一 SPI 态 + ≤33MHz」的工程约束（硬规则七、层次二、表7、回归⑯、一票否决项），但**拒绝把 QPI N/A 写成全族通则**，表2 与表7 按料号分列 |

### L. 用户标注「核实为正确」的抽核项复核

| 抽核项 | 本轮结果 |
|---|---|
| EF Apache-2.0 / 800 cells / 仅 M23LC1024 SPI+QPI 仿真 / v1.0.8 | 沿用 v1.1 一手证据[1][11]；补一处口径差：ChipFoundry marketplace 标 Release Date **Aug 11, 2024**，正文写 2024-11-27，属不同平台的记录日期，**版本号 v1.0.8 一致**，不影响结论 |
| EF 无 150µs / 66h / 99h / C0h / AXI / stream | ✅ 本地抓取 `EF_PSRAM_CTRL.v`（8390B）与 `EF_PSRAM_CTRL_AHBL.v`（10535B）全文检索，六项均**零命中**[39] |
| `data_cfg = ~HADDR[23]`、数据区 0–8MB / 配置区 0x800000 以上 | ✅ AHBL.v:76 注释 `// wire data_cfg = ~HADDR[23];`、:78 `wire last_data_cfg = ~last_HADDR[23];`、:79 `control = HADDR[22]`[39] |
| retroSoC 许可/81 commits/README 四条；haddecks `spi_ram.py` + `spi_ram_dual.py`；qqspi 11 commits；qspi_master 191 commits | 属仓库元数据，本轮未重复抓取，沿用 v1.1 证据[2][3][20][24] |
| 41 vs 52MB/s、+25%、672/480 SCK | 复算 **40.88 / 51.90 MB/s、+26.9%、672/480** ✅；正文已把 +25% 改为约数说明，J 表周期 686→**676 SCK**、数据量 336→**329B** |

### M. 复核中顺带发现、一并修正的两处（非用户提出）

1. v1.1 第四章「刷新与仲裁」写「满足 **CS# 高 ≥ tCEM** 的隐性约束」——**概念写反**。tCEM 是 CS# 允许的最长**连续拉低**时间；CS# 高的约束是 **tCPH（约 18–50ns）与 tCHD（约 3ns）**。已改为「CS# 低 ≤ tCEM + CS# 高 ≥ tCPH」。
2. 第十章 J 表 84MHz Linear 行把事务周期写成 `14+672=686 SCK`（应为含 4 SCK CS# 高的 **676 SCK**），数据字节写 ~336B（应为 **~329B**）。已修，带宽 40.9MB/s 不变。

### N. 本轮新增证据（[33]–[41]）

[33] https://www.lyontek.com.tw/pdf/ddr/LY68L6400-1.2.pdf （Lyontek 官网，Rev1.2，2023-05-23；一手）
> Table 4: KGD 'b0101_0101 FAIL / 'b0101_1101 PASS ... tCEM CE# low pulse width 8 µs ... Read ID 'h9F 133 / N/A ... Fast Read 'h0B 133, Fast Read Quad 'hEB 133*1, Write 'h02 133*2, Quad Write 'h38 133 ... Note 1. 133MHz max without crossing page boundary, and 84MHz max when burst commands cross page boundary. 2. Linear burst is prohibited. ... Page size is 1K (CA[9:0])

[34] https://www.apmemory.com/wp-content/uploads/APM_PSRAM_E5_QSPI_APS1604M-SQR-v2.8-KGD_PKG.pdf （AP Memory 官方 v2.8；一手）
> Change Log 2.6 Oct 08, 2021: Revised tCEM value from 4us to 3us @105C by BD ... 2.16 Jun 11, 2019: added max freq 84MHz on figure of "QPI read ID" ... Page Size: 512 bytes ... §13.2 QPI Read ID Operation

[35] https://resources.ampheo.com/static/datasheets/ap-memory/aps1604m-3sqr-sn.pdf （APS1604M-3SQR-SN 手册镜像；一手内容、镜像载体）
> tCEM CE# low pulse width ... Extended grade 4 μs / Standard grade 8 μs (Table 13) ... Read ID 'h9F Max Freq. 33 ... Table 6: KGD 'b0101_0101 FAIL / 'b0101_1101 PASS

[36] https://www.apmemory.com/wp-content/uploads/APM_PSRAM_E3_QSPI-APS6404L-SQRH-v3.8-KGD_PKG.pdf （AP Memory 官方 v3.8；一手）
> Read ID 'h9F S S 0 S 33 / N/A ... Fast Read 'h0B ... 84 ... Table 3: Known Good Die 'b0101_0101 FAIL / 'b0101_1101 PASS ... All Reads & Writes must be completed by raising CE# high ... block internal refresh operations

[37] https://wiki.adom.inc/adom/aps6404l-3sqr-sn/files （APS6404L-3SQR-SN 原厂 24pp datasheet 的 AC 特性逐行摘录，标注 datasheet sha256；二手载体、一手内容）
> CE# low pulse width tCEM 8 µs Standard grade ... CE# HIGH between subsequent burst operations tCPH 18 ns ... CE# hold time from CLK rising edge tCHD 3 ns ... CLK period - all other operations 3V 7.5ns 133MHz / 3.3V 9.17ns 109MHz / 11.9ns 84MHz

[38] https://htmlapp.alldatasheet.com/html-pdf/2223127/ISSI/IS66WVR4M8ALL/2969/24/IS66WVR4M8ALL.html （ISSI Rev.A2 手册 HTML 镜像；一手内容）
> 6.1 DEVICE IDENTIFICATION REGISTER ... b. KGD Test i. Not Passed Yet (55h) ii. Passed (5Dh) ... Table 6.2 ID Register Bits 55-48 KGD Test 0101 0101 (55h) = Not Passed Yet

[39] https://raw.githubusercontent.com/efabless/EF_PSRAM_CTRL_V2/main/hdl/rtl/bus_wrapper/EF_PSRAM_CTRL_AHBL.v 与 .../hdl/rtl/EF_PSRAM_CTRL.v （GitHub raw RTL；一手）
> :200 RD_CMD_REG <= 8'h03; :201 WR_CMD_REG <= 8'h02; :202 EQPI_CMD_REG <= 8'h35; :203 XQPI_CMD_REG <= 8'hF5; ... :76 // wire data_cfg = ~HADDR[23]; :78 wire last_data_cfg = ~last_HADDR[23]; ... 全文无 8'hFE、无 150µs/66h/99h/C0h/AXI/stream

[40] https://www.mt-system.ru/upload/iblock/173/kgrinb1rjr7669ocpjy50nl6wjjtxneo.pdf （LY68L6400 Rev1.2 镜像，用于交叉核对修订历史与规格页；二手载体）
> Rev. 1.2 May.23.2023 ... Performance: Clock rate up to 133MHz (non-page boundary crossing), 84MHz (page boundary crossing) ... Page size: 1024 bytes ... Linear Burst is supported up to 84MHz and can cross page boundary as long as tCEM is met

[41] https://www.lcsc.com/zh-TW/product-detail/C22423430.html 与 https://www.apmemory.com/wp-content/uploads/APM_PSRAM_QSPI-APS1604M-SQ-v2.7-PKG.pdf （APS1604M 规格；一手 + 经销商镜像）
> Page Size: 512 bytes ... Register Configurable Wrap Lengths of 16, 32, 64 and 512 ... Linear 512 Length Burst is supported up to 84MHz and can cross page boundary as long as tCEM is met ... Clock rate up to 144MHz for Wrapped Burst operation, 84MHz for Linear 512 Burst operation

---

### O. 二次独立复核结论（v1.2.1，对「核实这个建议」的直接答复）

复核路径与第十一章 K 节不重合：本轮重新下载 **Lyontek 官网 Rev1.2 PDF 全文**、**APS1604M-SQR-SN 手册 §19.5**、**EF_PSRAM_CTRL_V2 的 `README.md` 与 `EF_PSRAM_CTRL_AHBL.v` raw 原文**、**ISSI IS66WVS4M8ALL §6.1**、**乐鑫 ESP-PSRAM64 Table 6-1 HTML 镜像**，并用 Python 逐项复算全部带宽数字。结论：

| 建议 | 二次复核判定 | 与 v1.2 文档的差异 |
|---|---|---|
| **E1** | ✅ 成立，且证据更硬 | 补到乐鑫同族 **ESP-PSRAM64 Table 6-1 一手原文**（55h Fail / 5Dh Pass）[42]，文档原写「未直接读到」已升级；ISSI IS66WVS4M8ALL §6.1 原文亦为「55h = Not Passed Yet / 5Dh = Passed」[11][38]。**四家同族手册 + 乐鑫原文，判据再无歧义** |
| **E2** | ✅ 成立，**建议升严重度** | 独立抓到 `README.md:76` = `0x000000FE` 与 `AHBL.v:203` = `8'hF5` 的冲突；三家器件手册 Exit QPI 均为 F5h[33][35][36]。**照 README 值发 FEh 会退不出 QPI、异常恢复路径锁死**，不只是文档内部矛盾，严重度应由「中」升「严重」 |
| **E3** | ✅ 成立，**一处需收紧** | Lyontek 官网 Rev1.2 FEATURES/Truth Table 确认 0Bh/EBh/02h/38h = 133MHz、跨页 84MHz、页 1024B、9F = 133MHz/N/A、tCEM 8µs、Exit F5h[33]；Rev0.4 确为 100MHz[6][16]。但文档「**SOP 133 / DFN 144MHz**」未在一手手册复现（Rev1.2 未按封装分频），144MHz 只见经销商页[43]，**已降级为二手口径** |
| **E4** | ✅ 方向成立，**数值按版本分列** | 直接读到 [35] §19.5 Table 13 为 **Extended 4µs / Standard 8µs**；[34] 官方 v2.8 Change Log 2.6 的「4→3µs @105°C」本轮 PDF 抓取失败、**未独立复现**。**【2026-11-22 二次核实补正】3µs 已完成一手复现**：本机 `datasheet/APM_PSRAM_E5_QSPI (APS1604M-3SQR KGD_PKG) v3.1.pdf` 的 AC 特性表 tCEM 行直读为 **3µs（Extended grade）/ 8µs（Standard grade）**，且同册温度等级表写明 standard = −40~+85°C、extended = −40~+105°C，故「Extended 3µs」表述成立；[35] 镜像里的 **4µs 属 Rev2.6 之前的旧值**，不宜再作现值引用。文档并列 3µs（现行）/4µs（旧版）/8µs（standard）三档是对的；按 3µs 兜底更保守无风险，但冻 RTL 前建议回原厂 v2.8 确认适用料号。LY68 Rev1.2 = 8µs 不分档[33]，APS6404L-3SQR-SN 原厂 AC 表仅列 8µs Standard[37] |
| **E5** | ✅ 算术错误成立，「与 §10J 冲突」应降级为**口径不同** | 复算：1-1-1 = 8+24+6+32 = **70 SCK / 700ns / 5.71MB/s**（45.7 **Mbit/s** 被误标成 45MB/s，8× 量纲错）；1-1-4 = 8+**24**+6+8 = **46 SCK / 460ns / 8.70MB/s**（原稿误把 1 线地址算成 6 SCK）；4-4-4 QPI = 2+6+6+8 = **22 SCK / 220ns / 18.18MB/s**（含 4 SCK CS# 高为 15.38MB/s）。§10J 的 51.9MB/s 是「每事务 32B 连续流」，与单笔 4B 是效率曲线两端，**不是数值冲突** |
| **E6** | ✅ 成立，且多一层 | AP Memory APS1604M-3SQR 官方 §9.2「default page size 512 bytes」[44]、1.8V -SQR 规格[41][45] 与 DDR -DQRA §9.2 均 512B[45]；且 wrap 长度可配 **16/32/64/512**、Linear 为「Linear **512** Burst with RBX」[41][44]——`PAGE_BYTES` 与 `WRAP_LEN` 都得按 ID 参数化 |
| **E7** | ✅ 工程结论成立，**不能通用化** | AP Memory 命令表：9F SPI **33MHz** / QPI **N/A**，且「Read ID can be used ONLY as power up initialization after device Reset tRST≥50ns」[35][36][37]；但 **LY68 Rev1.2 的 9F = 133MHz**[33]（Rev0.4 = 100MHz[6][16]），**APS1604M v2.8 有 §13.2 QPI Read ID**[34]、**ESP-PSRAM16H 有 §11.2 QPI 读取 ID**[15][46]。「统一 SPI 态 + ≤33MHz 读 ID」是安全兜底，但「QPI N/A」不是全族通则——文档已按料号分列，处理正确 |

**抽核「核实为正确」项**：Python 逐项复算 84MHz Linear = 672 SCK CS# 低上限 → 658 SCK 数据 → **329B / 676 SCK / 8.048µs / 40.88MB/s**；133MHz Wrap32 = **82 SCK / 0.6165µs / 51.90MB/s**；提升 **+26.96%**（v1.1 的 +25% 为约数）；tCEM 折算 8µs@60MHz=480、@84MHz=672、3µs@84MHz=252、@133MHz=399 SCK —— **与文档第十一章 L/M 节修正值逐位一致** ✅。EF 两份 RTL 全文检索 150µs/66h/99h/C0h/AXI/stream 零命中、`data_cfg=~HADDR[23]` 命中[39] ✅。

**净结论**：7 条建议**没有一条需要驳回**；v1.2 已把参数级勘误全部落地，v1.2.1 只做三处收紧——① 乐鑫证据升级为一手、② LY68「DFN 144MHz」降级为经销商口径、③ E2 严重度上调并标注 [34] 的 3µs 未独立复现。**可以据此冻结参数表**，唯一仍建议人工回查的是 AP Memory v2.8 Change Log 2.6 的原文（本轮 PDF 不可达）。

### O 节新增引用

[42] https://www.alldatasheet.co.uk/html-pdf/1353614/ETC/ESP-PSRAM64/1161/16/ESP-PSRAM64.html （乐鑫 ESP-PSRAM64 Datasheet HTML 镜像；一手内容、镜像载体）
> 6. SPI Mode Operations ... Figure 6-7. SPI Read ID 'h9F (Available Only in SPI Mode) **Table 6-1. Known Good Die (KGD)**: 'b0101_0101 **Fail** / 'b0101_1101 **Pass**. Note: The default is "FAIL", which is changed to PASS only after all tests are passed. Espressif Systems, 2018.06

[43] https://www.sst-ic.com/p/LY68L6400SLIT5995.html （LY68L6400 经销商选型页；**二手**）
> LY68L6400SLIT SOP-8 ... 最高 CLK 144MHz ... QPI 非跨页(144MHz×4) 72MB/s ... 跨页时(84MHz) —— 该 144MHz 未见于 Lyontek 官网 Rev1.2 FEATURES，仅作口径反证，不作约束依据

[44] https://www.apmemory.com/wp-content/uploads/APS1604M-3SQR.pdf （AP Memory 官方 APS1604M-3SQR；一手）
> 9.2 Page Length: Read and write operations are default page size of **512 bytes** ... Table 1 Ordering Information: 133MHz for Wrapped Burst @3.0V / 109MHz @3.3V / **84MHz for Linear 512 Burst operation with RBX (row boundary crossing)** ... Table 4 Wrap Codes: 00=16, 01=32, 10=64, 11(default)=512

[45] https://www.apmemory.com/wp-content/uploads/APS1604M-DQRA.pdf 与 https://www.lcsc.com/zh-TW/product-detail/C22423430.html （DDR QPI 与 1.8V -SQR 规格；一手 + 经销商镜像）
> 9.2 Page Length: Read and write operations have a page size of **512 bytes**（DDR QPI 版）... Page Size: 512 bytes ... Clock rate up to 144MHz for Wrapped Burst operation, 84MHz for Linear 512 Burst operation（1.8V -SQR 版）

[46] https://www.espressif.com.cn/sites/default/files/documentation/esp-psram16h_datasheet_cn.pdf （乐鑫 ESP-PSRAM16H 技术规格书 v1.1 中文版；一手）
> 4.2 页面大小 ... 11 读取 ID 操作 / 11.1 SPI 读取 ID 操作 / **11.2 QPI 读取 ID 操作** —— 证明「9F 在 QPI 下 N/A」不是乐鑫全系通则
