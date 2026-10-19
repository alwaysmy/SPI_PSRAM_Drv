#=================================================================================================
# psram_top.xdc —— SPI PSRAM 上板约束 v3（2026-09-07）
# 器件：xc7a35tcsg325（-2 默认 / -1 见 build tcl）
# 来源：
#   PSRAM 6 线 —— 用户手写 FPGA_QSPI_PSRAM_Demo/psram_spi.xdc（Bank 34, VCCO=3.3V）
#   GT/LED/时钟/启动配置 —— 原样采用可工作工程 xillydemo.xdc（USB3_Artix_GTP），不做猜测
#=================================================================================================

#------------------------------------------------------------------ Bitstream / 启动配置（SPIx4，照抄 xillydemo.xdc）
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 66 [current_design]
set_property CFGBVS VCCO [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLUP [current_design]

#------------------------------------------------------------------ 时钟（照抄 xillydemo.xdc）
create_clock -period 8.000 -name refclk [get_ports gtx_refclk_n]
create_clock -period 4.000 -name gt_rxusrclk [get_pins -hier -filter {name =~ */rxoutclk_bufg/I }]
create_clock -period 8.000 -name gt_txusrclk [get_pins -hier -filter {name =~ */txoutclk_bufg/I }]
set_clock_groups -asynchronous -group [get_clocks -include_generated_clocks -of_objects [get_ports gtx_refclk_n]] -group [get_clocks -include_generated_clocks gt_rxusrclk] -group [get_clocks -include_generated_clocks gt_txusrclk]

#------------------------------------------------------------------ GT 通道与引脚（照抄 xillydemo.xdc；差分对只约束 P 端）
set_property LOC GTPE2_CHANNEL_X0Y0 [get_cells -hierarchical -filter {name =~ */gtpe2_i}]
set_property PACKAGE_PIN E4 [get_ports gtx_rxp]
set_property PACKAGE_PIN H2 [get_ports gtx_txp]
set_property PACKAGE_PIN B6 [get_ports gtx_refclk_p]
set_property PACKAGE_PIN B5 [get_ports gtx_refclk_n]

#------------------------------------------------------------------ PSRAM 引脚（用户原约束）
set_property -dict {PACKAGE_PIN U7  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_csn}]
set_property -dict {PACKAGE_PIN R3  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_io[0]}]
set_property -dict {PACKAGE_PIN V6  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_io[1]}]
set_property -dict {PACKAGE_PIN U6  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_io[2]}]
set_property -dict {PACKAGE_PIN T4  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_io[3]}]
set_property -dict {PACKAGE_PIN T3  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_sclk}]
# 内部上拉：SPI 阶段 io2=WP#/io3=HOLD# 由 FPGA 三态时必须保持高，否则 HOLD# 浮空低
# 会让芯片进 HOLD 态不输出（板级若无外部上拉，实测 ID 全 0 即此症状）；QPI 模式弱上拉不干扰芯片驱动
set_property PULLUP TRUE [get_ports {psram_io[*]}]
set_property PULLUP TRUE [get_ports {psram_csn}]

#------------------------------------------------------------------ LED（3 个：K18/H17/B12，标准照抄 xillydemo.xdc）
set_property PACKAGE_PIN K18 [get_ports {led[0]}]
set_property PACKAGE_PIN H17 [get_ports {led[1]}]
set_property PACKAGE_PIN B12 [get_ports {led[2]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[0]}]
set_property IOSTANDARD LVCMOS25 [get_ports {led[1]}]
set_property IOSTANDARD LVCMOS25 [get_ports {led[2]}]
set_property DRIVE 4 [get_ports {led[0]}]
set_property DRIVE 4 [get_ports {led[1]}]
set_property DRIVE 4 [get_ports {led[2]}]
set_false_path -to [get_ports -filter { NAME =~ "led*" }]

#------------------------------------------------------------------ 备注
# sys_clk(E15) 仅存在于仿真分支，综合被优化移除，故无约束。
# 源同步 IO 时序（tCSP/tSP/tACLK）待 L5 眼图实测后按 doc/03 §5 补 generated-clock 约束。
