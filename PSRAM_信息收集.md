# QSPI PSRAM 信息收集（2026-09-06）

> 本文档汇总项目现状、目标芯片命令集/时序、参考设计与网络资源，作为 RTL 设计的输入依据。
> 数据来源：本地 datasheet 提取（LY68L6400 v1.2 / APS1604M-3SQR v3.1 / ESP-PSRAM64H CN / UM324xF AN1816）+ 网络检索。

---

## 1. 项目现状

| 项 | 内容 |
|---|---|
| 目标器件 | Xilinx Artix-7 **XC7A35T-CSG325**（Vivado 工程 `FPGA_QSPI_PSRAM_Demo/FPGA_SPI_PSRAM`） |
| 时钟 | 50MHz 输入 → PLL 输出 60MHz（USB）/ 40MHz（AD9361）/ 100MHz（CPU） |
| 顶层 | `spi_psram_usb_demo_top.v`：由 AD9361+XillyUSB demo 改造，**PSRAM 端口已声明但控制器尚未例化** |
| 引脚 | `FPGA_QSPI_PSRAM_Demo/psram_spi.xdc`，Bank34 LVCMOS33 SLEW FAST：CS#=U7, D0=R3, D1=V6, D2=U6, D3=T4, CLK=T3。**该 xdc 尚未加入 Vivado 工程** |
| 规划模块 | `SPI_PSRAM_AXI4/`、`SPI_PSRAM_NativePort/`（目前为空目录） |
| 框图要点 | `SPIPSRAM框图.drawio`：wr_fifo/rd_fifo 跨时钟域（wr_clk→ram_clk，N=8/16…）；上电 IDLE→psram_init_done（初始延时+读 ID）；psram_cal_pass（>84MHz 需采样训练）；psram_dbg_info[7:0]；PLL 在模块外；IO delay 调整；QPI_CLK 决策"是否固定频率（≤84MHz）" |
| 已知问题 | ① 顶层第 532 行有孤立 `` `endif``（无匹配 `` `ifdef``，编译报错）；② 主 xdc（ad9361_usb_microblaze_a7.xdc）中没有 PSRAM 引脚约束 |

**目标芯片**（xdc 注释，命令集三者兼容，APS 为超集）：ESP-PSRAM64H、APS1604M-3SQR、LY68L6400 —— 均为 64Mbit(8MB)、2.7~3.6V、SOP-8、线性突发/1K 页、上电 SPI 模式。

---

## 2. 命令集真值表（三片兼容，★=APS1604M 独有）

SPI 模式（QE=0）与 QPI 模式（QE=1）：

| 命令 | Code | SPI: CMD/Addr/Wait/DIO/Fmax | QPI: CMD/Addr/Wait/DIO/Fmax |
|---|---|---|---|
| Read | `h03 | S/S/0/S，33MHz | N/A |
| Fast Read | `h0B | S/S/8/S，133 | ★Q/Q/4/Q，**66MHz**（QPI 模式专用上限） |
| Fast Read Quad | `hEB | S/**Q**/6/Q，133/84* | Q/Q/6/Q，133/84* |
| Write | `h02 | S/S/0/S，133/84* | Q/Q/0/Q，133/84*（QPI 写也可用 `h38） |
| Quad Write | `h38 | S/**Q**/0/Q，133 | 同 `h02 |
| ★Wrapped Read | `h8B | S/S/8/S，133 | Q/Q/6/Q，133 |
| ★Wrapped Write | `h82 | S/S/0/S，133 | Q/Q/0/Q，133 |
| ★MR Read | `hB5 | S/S/8/S，133 | Q/Q/6/Q，133 |
| ★MR Write | `hB1 | S/S/0/S，133 | Q/Q/0/Q，133 |
| Enter Quad Mode | `h35 | 仅 SPI 模式有效 | N/A |
| Exit Quad Mode | `hF5 | N/A | 仅 QPI 模式有效 |
| Reset Enable | `h66 | S | Q |
| Reset | `h99 | S | Q（须紧跟 `h66） |
| Set Burst Length | `hC0 | S | Q（线性 512（默认）↔ wrap 32 切换） |
| Read ID | `h9F | S/S/0/S，33MHz | N/A（读出 MID+EID，无等待周期） |
> **【2026-10-19 更正】** 9F 频率上限：LY68L6400 = **133MHz**、ESP-PSRAM64H = 133/144MHz、
> **仅 APS1604M = 33MHz**（datasheet 真值表：LY68 §10.5 第 327 行；33MHz 是 `h03` 的限值）。
> 9F 帧为 `CMD(8)+24bit 地址+ID 字节流`（MFID/KGD/EID），只读 MFID+KGD 2 字节即可。
> 详见 `doc/14_PSRAM读ID失败静态定位_20261019.md`。

- `*`：133MHz 为跨页线性突发 @3.0V±10%；**3.3V 时为 109MHz**（APS1604M）；跨页 84MHz； LY68 标称 133MHz（不跨页）/84MHz（跨页）。
- 等待周期（Wait Cycle）以 **CLK 周期**计，模式寄存器固定，不可配置：SPI Fast Read=8，Quad Read=6（QPI 下 0x0B=4 但限 66MHz）。
- 地址 A[22:0]（8MB），页 1K（CA[9:0]）。

### MR0（APS1604M，`hB1 写 / `hB5 读，MA=`h0）

| 位 | 功能 |
|---|---|
| [7][4:2] | 保留 |
| [6:5] | Wrap 设置：00=16 / 01=32 / 10=64 / **11=512 线性跨页（默认）** |
| [1:0] | DQ 驱动强度：**00=50Ω（默认）** / 01=100Ω / 10=200Ω |

LY68L6400 v1.2 与 ESP-PSRAM64H 无 MR 读/写命令（固定 50Ω、固定延迟）。

---

## 3. 关键时序（3.3V，两片取交集）

| 参数 | 含义 | 值 |
|---|---|---|
| tPU | 上电初始化 | **≥150μs**，期间 CLK 低、CE# 高（跟随 VCC±200mV）、DQ 低 |
| tCLK | 时钟周期 min | 11.9ns（84MHz）/ 9.17ns（109MHz@3.3V）/ 7.5ns（133@3.0V）；0x03 读 30.3ns |
| tCH/tCL | 占空比 | 45%~55% |
| tCPH | 突发间 CE# 高时间 | ≥18ns（APS）/ 50ns（LY68） |
| **tCEM** | **CE# 单次低电平最长** | **8μs（标准档）/ 3μs（APS 扩展档）** → 长传输必须分段拉高 CE#，否则阻塞内部刷新导致数据丢失 |
| tCSP | CE# 建立到 CLK↑ | ≥2.5ns |
| tCHD | CE# 保持（CLK↑ 后） | ≥20ns（LY68）；读终止建议 CE# 保持 > tACLK+tCLK |
| tSP/tHD | 数据/命令建立保持 | ≥2ns |
| tACLK | CLK→DQ 输出延迟 | 2~6ns |
| tHZ | CE# 撤销到 DQ 高阻 | ≤6ns |
| tKOH | 读数据保持（CLK↓后） | ≥1.5ns |

- **>84MHz 需参考 JEDEC JESD84-B50 做数据采样训练**（对应框图的 psram_cal_pass）；≤84MHz 固定等待周期即可。
- 写命令终止：CE# 拉高立即结束并回到 standby。

---

## 4. 参考初始化流程（数据手册 + ESP-IDF 软件金标准）

ESP-IDF 底层实现在 `components/esp_psram/esp32/esp_psram_impl_quad.c`（`psram_init/psram_read_mode/psram_write_mode/psram_set_driving_strength/psram_enable_qio_mode`），本项目 `esp_psram.c` 为其上层抽象拷贝。设备级流程：

1. 上电等 tPU≥150μs（时钟保持低）→（可选）`h66/`h99 软复位回 SPI 模式（对未知状态兜底）；
2. SPI `h9F Read ID：读 MID(1B)+EID(3B)，校验 KGD=0x5D、EID[7:5]=容量（010=64Mbit）；
   > **【2026-10-19 更正】** 9F 帧 = `CMD(8) + 24bit 地址（任意） + 8 字节 ID`（MFID,KGD,EID[47:0]），
   > 无 wait cycle；实现可只读前 2 字节（MFID+KGD）。缺地址阶段是导致上板读不到 ID 的根因，见 `doc/14`。
3. （APS 类）`hB1 写 MR0：设驱动强度/wrap；不写则全默认；
4. SPI `h35 进 QPI 模式；
5. QPI 访问：Fast Read Quad `hEB（6 等待周期）/ Write `h38（或 `h02）；
6. `hC0 设定 burst（默认线性 512 已满足线性突发需求）；
7. 读终止前保证 CE# 保持时间以锁存末字节数据。

---

## 5. 参考设计与资源

**本地已 clone（`ref/`）**

| 工程 | 说明 | 对本项目的价值 |
|---|---|---|
| efabless/**EF_PSRAM_CTRL** | SPI/QSPI/QPI PSRAM 控制器，~800 cells；start/done 握手、24bit 地址、32bit 数据、cmd/wait_states 可编程；带 AHBL wrapper；ASIC 导向，IO 侧仅 dout/douten | **主参考**：命令状态机与 SPI/QSPI/QPI 三模式；移植 Xilinx 需自补 IOBUF 三态 |
| machdyne/**qqspi** | ICE40（SB_IO 原语）轻量 QSPI PSRAM 控制器，valid/ready，QUAD_MODE 参数 | 三态 IO 原语写法、精简实现参考 |
| zf3/**psram-tang-nano-9k** | 注意：是 Tang Nano 9K 板载 **HyperRAM**（DDR 接口 W955D8MBYA）控制器，非 QSPI PSRAM | 架构参考：1:1 时钟、ODDR/IDDR、延迟计数、init 状态机、150us 计时参数化 |
| ESP-IDF 拷贝 | `esp_psram.c`、`esp_psram_mspi.c`、`spiram_psram.h` | 软件初始化流程参考（见上） |
| 广芯微 AN1816 | `UM324xF QSPI PSRAM.pdf`（10 页，中文） | MCU 侧 APS1604M-3S 使用指南，QSPI 控制器配置实例 |

**网络资源**

- ESP-IDF 官方文档：[Support for External RAM (ESP32)](https://docs.espressif.com/projects/esp-idf/en/stable/esp32/api-guides/external-ram.html)、[SPI Flash & PSRAM 配置 (ESP32-S3)](https://docs.espressif.com/projects/esp-idf/en/stable/esp32s3/api-guides/flash_psram_config.html)
- [efabless/EF_PSRAM_CTRL](https://github.com/efabless/EF_PSRAM_CTRL)、[ZipCPU/qspiflash](https://github.com/ZipCPU/qspiflash)、[litex-hub/litespi #25（LY68L6400 支持讨论）](https://github.com/litex-hub/litespi/issues/25)
- [APS6404L STM32 驱动（协议参考）](https://github.com/RpDp-git/APS6404L_STM32_DRIVER)、[Efinix 直驱 APS6404 实战博客](https://community.element14.com/members-area/personalblogs/b/michael-kellett-s-blog/posts/efinix-dev-board---psram-working)

---

## 6. 设计输入摘要（RTL 直接可用）

- 端口规划（对齐框图）：`wr_data[N:0]/wr_clk` + `rd_data/rd_clk` → wr_fifo/rd_fifo CDC → 控制器（ram_clk 域）→ QSPI 引脚；输出 `psram_init_done`、`psram_cal_pass`、`psram_dbg_info[7:0]`。
- 初始化状态机：RESET(150us) → 0x9F 读 ID 校验 → （0xB1 MR0，可选）→ 0x35 进 QPI → IDLE。
- 访问：QPI 0xEB 读（cmd+24bit addr+6 wait+读数）/0x38 写；burst 间 CE# 高 ≥tCPH，且单次 CE# 低 <tCEM(8us/3us)。
- 频率决策：≤84MHz 可省训练逻辑（固定 6 周期延迟）；>84MHz 需 cal_pass 训练。
- 板上 Bank34 走线 LVCMOS33、SLEW FAST；50Ω 默认驱动与 3.3V 上限 109MHz 留有余量。

---

## 7. 补充收集（第二轮，2026-09-06）

### 7.1 datasheet 细节复核

- **读数据启动沿**：两片 datasheet 明确 *"data will be available tACLK after the falling edge of CLK"* —— 读数据相对**下降沿**启动 2~6ns，FPGA 在上升沿采样（详见 `doc/01_分层架构与接口定义.md` §5 采样预算表）。
- **命令结构确认**：EB/38 全流程无 mode bits（不同于 NOR flash）：cmd(8) + A23-A0 + 6 dummy + 数据；QPI 模式下 cmd 也是 4 线。QPI 专用 0x0B 仅 4 dummy 且限 66MHz，无实用价值，统一用 EB/38 即可。
- **Read ID 结构**：`9F` + 24bit 任意地址 → 输出 8 字节：MFID(LYontek=0x0D) + KGD(0x5D=PASS，0x55=FAIL) + EID[47:0]（含容量位）。控制器校验 byte1==0x5D 即可。
- **读终止**：datasheet 建议 CE# 保持 > tACLK + tCLK 以锁存末字节（LY68 §10.6）。
- **9F 只能在上电/复位初始化时用**（APS §13：Read ID 仅用于上电初始化，复位后 tRST≥50ns）。
- **用户已有假设核对结果**：`QSPI_FPGA驱动设计.md` 速率表（66.5=133×4bit、42=84×4bit、16.6=133×1bit）数学关系正确；drawio"固定频率 ≤84MHz 可免训练"与 datasheet 一致。未发现硬伤；框图缺 tCEM 分片概念（已补入 doc/01 §4）。

### 7.2 仿真资源（本地现成）

- `ref/EF_PSRAM_CTRL/verify/utb/`：**Microchip 23LC1024 官方行为模型**（Young Engineering 写的三态 SPI/SQI slave，可作 QSPI model 模板）+ AHBL testbench + **iverilog Makefile**（`iverilog tb.v rtl.v 23LC1024.v && ./a.out`）。
- 23LC1024 命令集与 PSRAM 不同（0x03/0x0B/0x02/EQIO=0x38/RSTIO=0xFF，无 35/EB/9F），**不能直接当 PSRAM 用，只能当写法模板**；自写 `psram_qspi_model.v` 是必须的。
- qqspi 无 testbench。

### 7.3 网络新发现

- **[retroSoC/psram (oscc-ip/psram)](https://github.com/oscc-ip/psram)**：AXI4 接口 PSRAM 控制器，SPI/QPI/**OPI** 三模式，仓库含 `rtl/tb/model/doc` 分层与 datasheet.md；VCS+Verdi 工作流（model 可尝试移植 iverilog/xsim）；MulanPSL-2.0。**与本项目 AXI4 规划高度相关，值得克隆研读**。
- [efabless/EF_PSRAM_CTRL_OLD](https://github.com/efabless/EF_PSRAM_CTRL_OLD-DONT-USE-)：旧版仅用 EBh/38h 读写，更贴近本项目最小实现。
- 其余资源见 §5/§6（ZipCPU/qspiflash、litespi #25 等）。

### 7.4 架构决策（记录）

- 采用三层：core（类FIFO，先做）→ PHY（QSPI 引擎，暂缓）→ 自有 SPI FIFO 接口（未来桥接）。接口边界与 PHY 验收清单见 `doc/01_分层架构与接口定义.md`。
- 首版 ram_clk=50MHz，上升沿 IOB 寄存器直采；66MHz 需 STA 确认；84MHz+ 需 IDELAY/相移/训练。
