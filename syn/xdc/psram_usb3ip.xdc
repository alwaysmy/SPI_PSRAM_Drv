#=================================================================================================
# psram_usb3ip.xdc —— dide USB3 IP (A7 GTP) + PSRAM 顶层约束（xc7a35tcsg325-2）
# 来源：usb3_demo_a35t.xdc（dev @ 8a7faf6）+ psram_top.xdc
#=================================================================================================

#---- Bitstream / 启动配置（SPIx4 + UNUSEDPIN PULLUP 防 WCH MCU 进 IAP）
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 66 [current_design]
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLUP [current_design]

#---- 50MHz 板级时钟（PHY 复位域 + POR）
set_property -dict {PACKAGE_PIN E15 IOSTANDARD LVCMOS25} [get_ports sys_clk]
create_clock -period 20.000 -name sys_clk [get_ports sys_clk]

#---- USB3 GT 引脚与位置（GTPE2_CHANNEL_X0Y0）
set_property PACKAGE_PIN B6  [get_ports gtx_refclk_p]
set_property PACKAGE_PIN B5  [get_ports gtx_refclk_n]
set_property PACKAGE_PIN H2  [get_ports gtx_txp]
set_property PACKAGE_PIN H1  [get_ports gtx_txn]
set_property PACKAGE_PIN E4  [get_ports gtx_rxp]
set_property PACKAGE_PIN E3  [get_ports gtx_rxn]
set_property LOC GTPE2_CHANNEL_X0Y0 [get_cells -hierarchical -filter {name =~ */gtpe2_i}]

#---- USB3 GT 时钟（125MHz refclk / 125MHz TXOUTCLK / 250MHz RXOUTCLK）
create_clock -period 8.000 -name refclk [get_ports gtx_refclk_p]
create_clock -period 8.000 -name gt_txoutclk \
    [get_pins -filter {REF_PIN_NAME=~*TXOUTCLK} \
        -of_objects [get_cells -hierarchical \
            -filter {NAME =~ *gt0_usb3_gtp_i*gtpe2_i*}]]
create_clock -period 4.000 -name gt_rxoutclk \
    [get_pins -filter {REF_PIN_NAME=~*RXOUTCLK} \
        -of_objects [get_cells -hierarchical \
            -filter {NAME =~ *gt0_usb3_gtp_i*gtpe2_i*}]]

#---- PSRAM 引脚（Bank 34, VCCO=3.3V；Phase 2：全引脚 IOB 寄存 + ODDR sclk + DRIVE 8）
set_property -dict {PACKAGE_PIN U7  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_csn}]
set_property -dict {PACKAGE_PIN R3  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_io[0]}]
set_property -dict {PACKAGE_PIN V6  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_io[1]}]
set_property -dict {PACKAGE_PIN U6  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_io[2]}]
set_property -dict {PACKAGE_PIN T4  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_io[3]}]
set_property -dict {PACKAGE_PIN T3  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8}          [get_ports {psram_sclk}]
set_property PULLUP TRUE [get_ports {psram_io[*]}]
set_property PULLUP TRUE [get_ports {psram_csn}]

#---- LED（载板 U10/K18）
set_property -dict {PACKAGE_PIN U10 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN K18 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property DRIVE 4 [get_ports {led[0]}]
set_property DRIVE 4 [get_ports {led[1]}]
set_false_path -to [get_ports -filter { NAME =~ "led*" }]

