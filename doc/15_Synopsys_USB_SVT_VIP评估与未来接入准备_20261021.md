# Synopsys USB SVT VIP V-2023.12 评估与未来接入准备

- 日期：2026-10-21
- 对象：`N:\w1813\synopsys vip 2023.12 全套\synopsys vc-vip_vV-2023.12\` 下的 USB 相关安装包
- 目的：确认这套 VIP 是什么、能否用于本项目、以及为"将来自研 USB3 控制器/PHY 时的验证"预先准备什么

## 1. 结论摘要

| 问题 | 结论 |
|---|---|
| 本机有没有可用的 USB VIP？ | 有安装包（3 个 `.run`：`vip_usb_svt` 481MB、`vip_usb4_subsystem` 602MB、`vip_usb_pd` 78MB），是 Synopsys VC VIP V-2023.12 的 Linux 安装包，未安装 |
| 能否在当前环境（Windows + iverilog/Vivado xsim）跑？ | **不能**。核心实现是 VCS protected source（`.svp`），官方仅支持 VCS / Xcelium / Questa，且需要 VIP license |
| 对本项目当前验证有用吗？ | **当前不用**：项目验证的是 XillyUSB 用户 FIFO 通道 ↔ PSRAM 桥（`user_w_write_32`/`user_r_read_32`），USB 协议层在 GTP + XillyUSB EDF 网表 + Windows 驱动里，VIP 没有可接的接口 |
| 为未来准备什么？ | 已解包并提取**明文接口契约**（PIPE3/PIPE4/UTMI+/ULPI/serial/adapter 共 400+ 信号）、9 份官方 PDF、UVM/OVM 示例 TB（973 文件、47 个 top.*.sv），并整理出 4 种未来接入场景的路径与工具/成本清单 |

**一句话**：这套 VIP 是"真 USB3/USB4 协议层验证"的资产；本项目现阶段用不上，但接口契约与示例已经解出来，未来若自研 USB3 PIPE 层或 USB2 UTMI 层可直接对照使用（前提是迁移到 Linux + 受支持仿真器 + license）。

## 2. 包结构与解包方法

`.run` 是 Perl 自解压脚本：脚本头部含 `%toc` 清单（文件名、cksum、压缩大小），`__END__` 之后按顺序拼接各 `.tgz` 流。

`vip_usb_svt_V-2023.12.run` 内含 11 个成员：

| 成员 | 压缩大小 | 内容 |
|---|---:|---|
| `dwre_bin_*`（6 个） | 1.7KB–17.8KB | 安装器组件（install/wrap/error/httpcom/versionsorter/vipwrap） |
| `vip_common_V-2023.12.tgz` | 21.1MB | 通用 VIP 框架（svt_uvm_pkg 等） |
| `vip_mphy_svt_V-2023.12.tgz` | 48.8MB | M-PHY VIP（未展开） |
| `vip_svt_V-2023.12.tgz` | 32.0MB | 通用 SVT 基础设施（未展开） |
| `vip_usb_svt.readme` | 1.5KB | README（文档位置、示例入口） |
| `vip_usb_svt_V-2023.12.tgz` | 379.7MB | **USB VIP 主体**（14,003 个成员：文档、示例、接口、加密源码） |

解包产物（只读参考，位于 `TEST_RESULTS/verify_20261019/lead/vip_extract/`，不入 git）：

| 目录 | 内容 |
|---|---|
| `usb_svt/.../V-2023.12/doc/PDFs/` | 9 份官方 PDF（UVM 用户指南、Getting Started、HDL/OVM/VMM 指南、Release Notes、FAQ、性能指标、USB Router） |
| `usb_svt/.../V-2023.12/doc/class_ref/` | UVM/HDL class reference（HTML） |
| `usb_svt/.../V-2023.12/sverilog/include/` | **明文 .svi 接口定义**（57 个） |
| `usb_svt/.../V-2023.12/sverilog/src/vcs/` | 加密实现（`.svp`） |
| `usb_examples/.../examples/sverilog/` | UVM/OVM 示例 TB（973 个文件、47 个 `top.*.sv`） |
| `if_md/` | 从 .svi 自动提取的信号表（Markdown，见 §4） |
| `pdf_txt/` | PDF 文本提取（release notes / getting started / user guide / FAQ） |

## 3. VIP 能力盘点

- **版本**：VC Verification IP USB，V-2023.12；兼容 IEEE UVM 1800.2-2020-2.0。
- **支持接口**（明文 .svi + 示例已验证）：
  - USB3：PIPE3（DUT MAC 侧 / DUT PHY 侧）、USB3 serial（SS）、PIPE4（USB4/ESSP，DUT MAC 83 信号 / DUT PHY 80 信号）
  - USB2：UTMI+（DUT MAC 50 信号 / DUT PHY 42 信号）、ULPI、HSIC、eUSB2、USB2 serial
  - 其他：OTG、hub、SSIC、自定义 adapter（`svt_usb_iip_custom_adapter_dut_mac_if`，103 信号）
- **协议检查器**：VIP 内置大量 `chk_*` 检查（release notes 列出 UTMI 检查 13 项以上），可直接给出协议违规报告。
- **示例**：UVM/OVM 示例 TB 共 973 文件、47 个 `top.*.sv`（`top.usb_ss_pipe3.sv`、`top.usb_20_utmi.sv`、`top.usb_ss_serial.sv`、`top.usb_20_hsic.sv`、`top.usb_20_eusb2.sv`、`top.usb_20_ulpi_host/device.sv` 等）；每个示例含 `DUT sv_wrapper`（把 Verilog DUT 端口接到 `svt_usb_if` 接口）。
- **加密**：`sverilog/src/vcs/*.svp` 为 protected source；无法修改、无法用 iverilog/xsim 编译。

## 4. 接口契约（未来可直接对照）

PIPE3 接口（32 个信号，`svt_usb_pipe3_dut_mac_if.svi` / `_dut_phy_if.svi` 信号名一致，方向由 VIP 角色决定；宽度宏定义在 `svt_usb_defines.svi`）：

| 组 | 信号 |
|---|---|
| 数据 | `TxData` `TxDataK` `RxData` `RxDataK` |
| 命令 | `PhyMode` `ElasticityBufferMode` `TxDetectRxLoopback` `TxElecIdle` `TxCompliance` `TxOnesZeros` |
| 训练/均衡 | `RxPolarity` `RxEqTraining` `TxDeemph` `TxMargin` `TxSwing` `RxTermination` |
| 复位/电源 | `Reset_n` `PowerDown` `Rate` |
| 状态 | `RxValid` `PhyStatus` `RxElecIdle` `RxStatus` `PowerPresent` |
| 时钟/宽度 | `CLK` `PCLK` `DataBusWidth` |

UTMI+ 接口（50 个信号，`svt_usb_utmi_dut_mac_if.svi`）：
- 数据/传输：`DataIn` `DataOut` `TXValid` `TXValidH` `TXReady` `RXValid` `RXValidH` `RXActive` `RXError` `DataBus16_8`
- 控制：`Reset` `SuspendM` `SleepM` `L1SuspendM` `XcvrSelect` `TermSelect` `OpMode` `DrvVbus` `ChrgVbus` `DischrgVbus` `IdPullup` `DpPulldown` `DmPulldown` `FsPullup` `LsPullup`
- 状态/检测：`LineState` `HostDisconnect` `IdDig` `AValid` `BValid` `VbusValid` `SessEnd` `Rx_DP` `Rx_DM` `Rx_RCV`
- 串行/编码：`TxBitstuffEnable` `TxBitstuffEnableH` `Tx_Enable_N` `Tx_DAT` `Tx_SE0` `FsLsSerialMode`
- OTG/远程：`remote_gpullup_dp` `remote_gpullup_dm` `remote_gpulldown_dp` `remote_gpulldown_dm` `VbusOn`
- 时钟：`CLK`

完整信号表（PIPE3/PIPE4/UTMI/ULPI/adapter/serial，共 400+ 信号，含宽度与注释）：
`TEST_RESULTS/verify_20261019/lead/vip_extract/if_md/*.md`。

## 5. 工具链与 license 要求

| 项 | 要求（来自 release notes / Getting Started） |
|---|---|
| 仿真器 | VCS **U-2023.03-SP2 及以上**；Xcelium **23.09.001 及以上**；Questa **2022.3** |
| UVM | IEEE UVM 1800.2-2020-2.0 |
| 加密 | 实现为 `.svp` protected source；**必须**用受支持仿真器编译；Xcelium 不支持 Common Encryption + INCDIR flow |
| license | 需要 Synopsys VIP license（按 feature 名 checkout；安装文档含 license check order） |
| 环境变量 | `$DESIGNWARE_HOME` 指向安装根；文档路径 `$DESIGNWARE_HOME/vip/svt/usb_svt/latest/doc/`；示例入口 `examples/sverilog/index.html` |
| 本机现状 | Windows；iverilog 12.0 / Vivado 2023.1 xsim；**无 VCS/Xcelium/Questa、无 VIP license** → 不能运行 |

## 6. 示例结构（以 PIPE3 为例）

```systemverilog
`include "svt_usb.uvm.pkg"
`include "svt_usb_defines.svi"
`include "svt_usb_if.uvm.svi"
`include "usb_ss_pipe3_dut_sv_wrapper.sv"

module test_top;
  import uvm_pkg::*; import svt_uvm_pkg::*; import svt_usb_uvm_pkg::*;
  svt_usb_if usb_ss_pipe_mac_if();   // VIP 的 MAC 侧接口
  svt_usb_if usb_ss_pipe_phy_if();   // VIP 的 PHY 侧接口
  usb_ss_pipe3_dut_sv_wrapper dut(usb_ss_pipe_mac_if, usb_ss_pipe_phy_if);  // DUT 端口接接口
  ...
endmodule
```

要点：VIP 通过 `svt_usb_if` 内嵌子接口（`pipe3_dut_phy_if` 等）访问引脚；DUT 的 Verilog 端口由 `*_dut_sv_wrapper.sv` 完成"接口 ↔ wire 端口"转换；VIP 角色（MAC/PHY/host/device）与接口类型由 `svt_usb_agent_configuration` 配置。

## 7. 与本项目的关系与未来接入路径

**当前（XillyUSB 现成 IP）**：USB 协议层 = GTP 硬核 + XillyUSB EDF 网表 + Windows 驱动，全部是"已授权成品"；本项目自研部分是 `psram_usb_bridge`（32 位 FIFO 用户通道 ↔ PSRAM），验证层次到用户通道边界为止。VIP 在这条链上没有接口可接，**继续用自写 PC 主机模型**（`tb_usb_bridge_host.v`）是正确的。

**未来若自研 USB3 控制器/PHY（决策树）**：

| 场景 | DUT 角色 | 用 VIP 的哪个接口 | 说明 |
|---|---|---|---|
| A. 自研 USB3 **PHY**（PIPE 接口接现成 link/MAC） | PHY | `svt_usb_pipe3_dut_phy_if`（VIP 当 MAC） | 验证 PIPE3 命令/状态/数据、RxStatus、电源/复位时序；VIP 提供协议检查器 |
| B. 自研 USB3 **link/controller**（接现成 PHY IP） | MAC | `svt_usb_pipe3_dut_mac_if`（VIP 当 PHY） | 验证链路训练/低功耗/错误注入，VIP 的 LTSSM/协议序列可复用 |
| C. 自研 USB2 设备/主机控制器 | MAC 或 PHY | UTMI+ `svt_usb_utmi_dut_mac_if` / `_phy_if` | USB2 枚举/传输/挂起恢复；VIP 有 UTMI 专项检查器 |
| D. USB4/ESSP 或 SSIC | MAC/PHY | PIPE4 / SSIC 接口 | 本项目不涉及，仅作为资产记录 |
| E. 自定义物理接口 | 任意 | `svt_usb_iip_custom_adapter_dut_mac_if`（103 信号） | VIP 官方"自定义 adapter"路径，适合非标准 PHY 接口 |

**接入步骤（未来在 Linux + VCS 环境）**：
1. 安装：`./vip_usb_svt_V-2023.12.run`（需 license；安装到 `$DESIGNWARE_HOME`）；
2. 编译示例：按 `examples/sverilog/index.html` 选择对应接口示例，用示例的 `vcs_build_options`/`sim_build_options` 跑通；
3. 替换 DUT：把示例的 `usb_*_dut_sv_wrapper.sv` 换成自研 FPGA 的 wrapper（接口信号名照 §4 对照，方向按 DUT 角色）；
4. 写 UVM env/sequence：继承 VIP 的 agent/sequence（示例 `tests/ts.basic_*` 可直接改）；
5. 回归：VIP 的 `chk_*` 协议检查器输出违规报告，作为验收判据。

**成本/风险**：
- 需要 Linux 机器 + VCS（或 Xcelium/Questa）+ VC VIP USB license（商业成本）；
- 实现加密（`.svp`），无法改 VIP 内部行为，只能通过配置/后门/force 调试；
- VIP 版本与仿真器版本强绑定（VCS U-2023.03-SP2+），升级仿真器需同步升级 VIP；
- 若未来只是继续用 XillyUSB 成品，无需引入该 VIP（当前 TB 已覆盖用户通道桥）。

## 8. 已产出资产索引

| 路径（`TEST_RESULTS/verify_20261019/lead/`） | 内容 |
|---|---|
| `vip_extract/usb_svt/.../V-2023.12/doc/PDFs/` | 9 份官方 PDF（UVM 指南、Getting Started、Release Notes、FAQ 等） |
| `vip_extract/usb_svt/.../sverilog/include/` | 57 个明文 `.svi` 接口定义（PIPE3/PIPE4/UTMI/ULPI/serial/adapter/debug） |
| `vip_extract/if_md/` | 自制信号表（Markdown）：PIPE3 DUT MAC/PHY、PIPE4、UTMI、ULPI、adapter、custom adapter |
| `vip_extract/usb_examples/` | UVM/OVM 示例 TB（973 文件，含 DUT wrapper 与测试用例） |
| `vip_extract/pdf_txt/` | PDF 文本提取（便于检索） |
| `vip_extract/usb_svt_members.txt` / `usb_svt_top.txt` | 完整成员清单（14,003 条） |
| `_vip_inventory.py` / `_vip_usb_inventory.py` / `_vip_examples_extract.py` / `_vip_if_extract.py` | 可复跑的解包/提取脚本（只读源包，不修改 N 盘原文件） |

> 版权提示：VIP 源码与文档版权归 Synopsys；上述提取物仅作本机离线参考，不进入 git、不对外分发。
