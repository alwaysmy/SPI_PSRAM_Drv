#=================================================================================================
# psram_jtag.xdc —— JTAG 直控板级验证顶层约束（psram_jtag_top）
# 器件：xc7a35tcsg325-2（PSRAM 板，JTAG 线缆 S/N 2025100501）
#=================================================================================================

# 启动配置（照抄 xillydemo.xdc）
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLUP [current_design]

# 时钟：板载 50MHz（E15）-> MMCM 125MHz 引擎（sclk=62.5MHz）
set_property -dict {PACKAGE_PIN E15 IOSTANDARD LVCMOS25} [get_ports sys_clk]
create_clock -period 20.000 -name sys_clk [get_ports sys_clk]

# PSRAM 引脚（用户原约束，Bank34 3.3V）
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

#------------------------------------------------------------------ LED（K18/H17/B12，同 xillydemo 板）
set_property PACKAGE_PIN U10 [get_ports {led[0]}]
set_property PACKAGE_PIN K18 [get_ports {led[1]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[0]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[1]}]
set_property DRIVE 4 [get_ports {led[0]}]
set_property DRIVE 4 [get_ports {led[1]}]
set_false_path -to [get_ports -filter { NAME =~ "led*" }]
