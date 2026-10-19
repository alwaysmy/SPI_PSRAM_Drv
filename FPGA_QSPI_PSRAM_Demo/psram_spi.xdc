# SPI PSRAM (ESP-PSRAM64H / APS1604M / LY68L6400)
# Bank 34, VCCO = 3.3V, IOSTANDARD = LVCMOS33

set_property -dict {PACKAGE_PIN U7  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_spi_cs_n}]
set_property -dict {PACKAGE_PIN R3  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_spi_d0}]
set_property -dict {PACKAGE_PIN V6  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_spi_d1}]
set_property -dict {PACKAGE_PIN U6  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_spi_d2}]
set_property -dict {PACKAGE_PIN T4  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_spi_d3}]
set_property -dict {PACKAGE_PIN T3  IOSTANDARD LVCMOS33 SLEW FAST} [get_ports {psram_spi_clk}]
