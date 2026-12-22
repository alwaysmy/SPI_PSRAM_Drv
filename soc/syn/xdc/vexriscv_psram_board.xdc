#=================================================================================================
# vexriscv_psram_board.xdc —— xc7a35tcsg325-2 VexRiscv RV32IMAC + PSRAM 上板约束
# 引脚来源：SCH_XC7K35T_GTP_USB_Core_LiteRevB.1.sch_2025-10-08.pdf (P3/P12) + psram_usb3ip.xdc
#=================================================================================================

#---- Bitstream / 启动配置（SPIx4 + UNUSEDPIN PULLUP 保持未用 IO 安全上拉）
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 66 [current_design]
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLUP [current_design]

#---- 50MHz 板级时钟（E15, Bank 14/LVCMOS25）
set_property -dict {PACKAGE_PIN E15 IOSTANDARD LVCMOS25} [get_ports sys_clk]
create_clock -period 20.000 -name sys_clk [get_ports sys_clk]

#---- CH32V305 板上串口（Bank 34, LVCMOS33）
# MCU_UART_TX (CH32 Pin4 PC2/UART7TX) -> FPGA N4 (IO_L10N_T1_34) = uart_rx
# MCU_UART_RX (CH32 Pin5 PC3/UART7RX) <- FPGA N3 (IO_L11P_T1_SRCC_34) = uart_tx
set_property -dict {PACKAGE_PIN N4 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports uart_rx]
set_property -dict {PACKAGE_PIN N3 IOSTANDARD LVCMOS33 DRIVE 4}     [get_ports uart_tx]
set_false_path -from [get_ports uart_rx]
set_false_path -to   [get_ports uart_tx]

#---- PSRAM 引脚（Bank 34, VCCO=3.3V；全引脚 IOB 寄存 + ODDR sclk + DRIVE 8）
set_property -dict {PACKAGE_PIN U7  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_csn}]
set_property -dict {PACKAGE_PIN R3  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_io[0]}]
set_property -dict {PACKAGE_PIN V6  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_io[1]}]
set_property -dict {PACKAGE_PIN U6  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_io[2]}]
set_property -dict {PACKAGE_PIN T4  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8 IOB TRUE} [get_ports {psram_io[3]}]
set_property -dict {PACKAGE_PIN T3  IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8}          [get_ports {psram_sclk}]
set_property PULLUP TRUE [get_ports {psram_io[*]}]
set_property PULLUP TRUE [get_ports {psram_csn}]

#---- LED（载板 U10 / K18）
set_property -dict {PACKAGE_PIN U10 IOSTANDARD LVCMOS33 DRIVE 4} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN K18 IOSTANDARD LVCMOS33 DRIVE 4} [get_ports {led[1]}]
set_false_path -to [get_ports {led[*]}]
