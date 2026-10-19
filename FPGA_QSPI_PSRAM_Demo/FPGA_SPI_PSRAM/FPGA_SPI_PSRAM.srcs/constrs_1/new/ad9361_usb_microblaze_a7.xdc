## System Clock
set_property -dict {PACKAGE_PIN E15 IOSTANDARD LVCMOS25} [get_ports sys_clk]
# create_clock -period 20.000 -name sys_clk_in -waveform {0.000 10.000} [get_ports sys_clk]


## ---------------------GTP (High Speed Interface,USB3.0 5Gbps ) -----------------------
create_clock -period 8.000 -name refclk [get_ports gtx_refclk_n]

create_clock -period 4.000 -name gt_rxusrclk [get_pins -hier -filter {name =~ */rxoutclk_bufg/I }]
create_clock -period 8.000 -name gt_txusrclk [get_pins -hier -filter {name =~ */txoutclk_bufg/I }]

set_clock_groups -asynchronous -group [get_clocks -include_generated_clocks -of_objects [get_ports gtx_refclk_n]] -group [get_clocks -include_generated_clocks gt_rxusrclk] -group [get_clocks -include_generated_clocks gt_txusrclk]

set_property LOC GTPE2_CHANNEL_X0Y2 [get_cells -hierarchical -filter {name =~ */gtpe2_i}]

# GTP Reference Clock Pin
set_property PACKAGE_PIN B6 [get_ports gtx_refclk_p]
set_property PACKAGE_PIN B5 [get_ports gtx_refclk_n]
# external GTP Reference Clock Pin
# set_property PACKAGE_PIN D6 [get_ports gtx_refclk_p]
# set_property PACKAGE_PIN D5 [get_ports gtx_refclk_n]
# USB-C(not used now)
# set_property PACKAGE_PIN C4 [get_ports gtx_rxp]
# set_property PACKAGE_PIN D2 [get_ports gtx_txp]
# USB-A 3.0
set_property PACKAGE_PIN E4 [get_ports gtx_rxp]
set_property PACKAGE_PIN H2 [get_ports gtx_txp]

# external USB-C (on external board)
# set_property PACKAGE_PIN xx [get_ports gtx_rxp]
# set_property PACKAGE_PIN xx [get_ports gtx_txp]

## -----------------------BASIC Comm.. Interface ----------------------------
# set_property IOSTANDARD LVCMOS33 [get_ports uart_tx]
# set_property PACKAGE_PIN N17 [get_ports uart_tx]
# set_property OFFCHIP_TERM NONE [get_ports uart_tx]
# for USB-A USB2.0 FS
set_property -dict {PACKAGE_PIN R1 IOSTANDARD LVCMOS33 OFFCHIP_TERM NONE} [get_ports usb_dn]
set_property -dict {PACKAGE_PIN R2 IOSTANDARD LVCMOS33 OFFCHIP_TERM NONE} [get_ports usb_dp]
set_property -dict {PACKAGE_PIN N3 IOSTANDARD LVCMOS33 OFFCHIP_TERM NONE} [get_ports usb_dp_pull]
# for USB-C
# set_property -dict {PACKAGE_PIN P1 IOSTANDARD LVCMOS33 OFFCHIP_TERM NONE} [get_ports usb_dn]
# set_property -dict {PACKAGE_PIN N1 IOSTANDARD LVCMOS33 OFFCHIP_TERM NONE} [get_ports usb_dp]
# set_property -dict {PACKAGE_PIN M1 IOSTANDARD LVCMOS33 OFFCHIP_TERM NONE} [get_ports usb_dp_pull]

## ----------------------peripherals on board ---------------------------
set_property PACKAGE_PIN K3 [get_ports {key[0]}]
set_property IOSTANDARD LVCMOS33 [get_ports {key[0]}]
set_property PULLUP true [get_ports {key[0]}]
set_property PACKAGE_PIN H18 [get_ports {key[1]}]
set_property IOSTANDARD LVCMOS25 [get_ports {key[1]}]
set_property PULLUP true [get_ports {key[1]}]
set_false_path -from [get_ports -filter NAME=~key*]

set_property -dict {PACKAGE_PIN K18 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN J5 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN H17 IOSTANDARD LVCMOS25} [get_ports {led[2]}]
set_false_path -to [get_ports -filter NAME=~led*]
set_property DRIVE 4 [get_ports {led[*]}]

## Application I/O Configuration
#----------------------SPI ALl right---------------------------40mHZ 25ns

#----------------------SPI port for ad9361---------------------------
set_property -dict {PACKAGE_PIN T13 IOSTANDARD LVCMOS33} [get_ports spi_mosi]
set_property -dict {PACKAGE_PIN R7 IOSTANDARD LVCMOS33} [get_ports spi_clk]
set_property -dict {PACKAGE_PIN R5 IOSTANDARD LVCMOS33} [get_ports spi_csn]
#set_property PACKAGE_PIN P18 [get_ports spi_csn]
#set_property IOSTANDARD LVCMOS33 [get_ports spi_csn]
#set_property PULLUP true [get_ports spi_csn]
set_property -dict {PACKAGE_PIN U16 IOSTANDARD LVCMOS33} [get_ports spi_miso]
#----------------------control all right---------------------------
set_property -dict {PACKAGE_PIN N16 IOSTANDARD LVCMOS33} [get_ports en_agc]
set_property -dict {PACKAGE_PIN T18 IOSTANDARD LVCMOS33} [get_ports enable]
set_property -dict {PACKAGE_PIN P3 IOSTANDARD LVCMOS33} [get_ports txnrx]
set_property -dict {PACKAGE_PIN N17 IOSTANDARD LVCMOS33} [get_ports chip_resetb]
# set_property -dict {PACKAGE_PIN U20 IOSTANDARD LVCMOS33} [get_ports sync_in]

set_property -dict {PACKAGE_PIN T4 IOSTANDARD LVCMOS33} [get_ports {ctrl_in[0]}]
set_property -dict {PACKAGE_PIN T15 IOSTANDARD LVCMOS33} [get_ports {ctrl_in[1]}]
set_property -dict {PACKAGE_PIN T14 IOSTANDARD LVCMOS33} [get_ports {ctrl_in[2]}]
set_property -dict {PACKAGE_PIN R13 IOSTANDARD LVCMOS33} [get_ports {ctrl_in[3]}]

set_property -dict {PACKAGE_PIN G16 IOSTANDARD LVCMOS25} [get_ports {ctrl_out[0]}]
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS25} [get_ports {ctrl_out[1]}]
set_property -dict {PACKAGE_PIN B17 IOSTANDARD LVCMOS25} [get_ports {ctrl_out[2]}]
set_property -dict {PACKAGE_PIN C16 IOSTANDARD LVCMOS25} [get_ports {ctrl_out[3]}]
set_property -dict {PACKAGE_PIN E18 IOSTANDARD LVCMOS25} [get_ports {ctrl_out[4]}]
set_property -dict {PACKAGE_PIN F17 IOSTANDARD LVCMOS25} [get_ports {ctrl_out[5]}]
set_property -dict {PACKAGE_PIN R18 IOSTANDARD LVCMOS33} [get_ports {ctrl_out[6]}]
set_property -dict {PACKAGE_PIN N18 IOSTANDARD LVCMOS33} [get_ports {ctrl_out[7]}]

# ----------------------AD9361 RX LVDS---------------------------

set_property -dict {PACKAGE_PIN D13 IOSTANDARD LVDS_25 } [get_ports rx_clk_in_p]
# set_property -dict {PACKAGE_PIN P20 IOSTANDARD LVDS_25 } [get_ports rx_clk_in_n]
set_property -dict {PACKAGE_PIN A13 IOSTANDARD LVDS_25 } [get_ports rx_frame_in_p]
# set_property -dict {PACKAGE_PIN Y17 IOSTANDARD LVDS_25 } [get_ports rx_frame_in_n]

set_property -dict {PACKAGE_PIN C11 IOSTANDARD LVDS_25} [get_ports {rx_data_in_p[0]}]
set_property -dict {PACKAGE_PIN D8 IOSTANDARD LVDS_25} [get_ports {rx_data_in_p[1]}]
set_property -dict {PACKAGE_PIN D9 IOSTANDARD LVDS_25} [get_ports {rx_data_in_p[2]}]
set_property -dict {PACKAGE_PIN D11 IOSTANDARD LVDS_25} [get_ports {rx_data_in_p[3]}]
set_property -dict {PACKAGE_PIN B10 IOSTANDARD LVDS_25} [get_ports {rx_data_in_p[4]}]
set_property -dict {PACKAGE_PIN B9 IOSTANDARD LVDS_25} [get_ports {rx_data_in_p[5]}]

# set_property -dict {PACKAGE_PIN Y19 IOSTANDARD LVDS_25} [get_ports {rx_data_in_n[0]}]
# set_property -dict {PACKAGE_PIN V18 IOSTANDARD LVDS_25} [get_ports {rx_data_in_n[1]}]
# set_property -dict {PACKAGE_PIN W19 IOSTANDARD LVDS_25} [get_ports {rx_data_in_n[2]}]
# set_property -dict {PACKAGE_PIN R17 IOSTANDARD LVDS_25} [get_ports {rx_data_in_n[3]}]
# set_property -dict {PACKAGE_PIN W20 IOSTANDARD LVDS_25} [get_ports {rx_data_in_n[4]}]
# set_property -dict {PACKAGE_PIN Y14 IOSTANDARD LVDS_25} [get_ports {rx_data_in_n[5]}]
# ----------------------AD9361 TX LVDS --------------------------
set_property -dict {PACKAGE_PIN C17 IOSTANDARD LVDS_25} [get_ports tx_clk_out_p]
# set_property -dict {PACKAGE_PIN P19 IOSTANDARD LVDS_25} [get_ports tx_clk_out_n]
set_property -dict {PACKAGE_PIN E16 IOSTANDARD LVDS_25} [get_ports tx_frame_out_p]
# set_property -dict {PACKAGE_PIN W16 IOSTANDARD LVDS_25} [get_ports tx_frame_out_n]

set_property -dict {PACKAGE_PIN E17 IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[0]}]
set_property -dict {PACKAGE_PIN B16 IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[1]}]
set_property -dict {PACKAGE_PIN B14 IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[2]}]
set_property -dict {PACKAGE_PIN E13 IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[3]}]
set_property -dict {PACKAGE_PIN G17 IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[4]}]
set_property -dict {PACKAGE_PIN B12 IOSTANDARD LVDS_25} [get_ports {tx_data_out_p[5]}]

# set_property -dict {PACKAGE_PIN U17 IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[0]}]
# set_property -dict {PACKAGE_PIN U19 IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[1]}]
# set_property -dict {PACKAGE_PIN U15 IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[2]}]
# set_property -dict {PACKAGE_PIN W13 IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[3]}]
# set_property -dict {PACKAGE_PIN U12 IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[4]}]
# set_property -dict {PACKAGE_PIN W15 IOSTANDARD LVDS_25} [get_ports {tx_data_out_n[5]}]





################# ---------------------- FPGA CONFIGURATION --------------------------- ###################

set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 66 [current_design]
set_property CFGBVS VCCO [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]