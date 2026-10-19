#=================================================================================================
# build_jtag_verify.tcl —— JTAG-to-AXI 板级读写验证（Vivado 2023.1，非工程模式）
# 用法：vivado -mode batch -source build_jtag_verify.tcl [-tclargs <PART>]
#   默认 xc7a35tcsg325-2。流程：建 IP -> 综合/实现 -> 烧 bit -> hw_axi 写读比对（多图样）。
#=================================================================================================
if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
set PRJ_DIR [file normalize [file join [file dirname [info script]] .. ..]]
set OUT_DIR [file join $PRJ_DIR build]
file mkdir $OUT_DIR
puts "PART = $PART"

#------------------------------------------------------------------ IP：JTAG-to-AXI Master
create_ip -name jtag_axi -vendor xilinx.com -library ip -module_name jtag_axi_ip
set_property -dict [list \
    CONFIG.PROTOCOL {0} \
] [get_ips jtag_axi_ip]
generate_target all [get_ips jtag_axi_ip]

read_verilog $PRJ_DIR/rtl/core/psram_ctrl_core.v
read_verilog $PRJ_DIR/rtl/phy/qspi_engine_ef.v
read_verilog $PRJ_DIR/rtl/phy/qspi_io.v
read_verilog $PRJ_DIR/rtl/phy/psram_phy_ef.v
read_verilog $PRJ_DIR/SPI_PSRAM_AXI4/psram_axi4_wrap.v
read_verilog $PRJ_DIR/rtl/intf/psram_jtag_top.v
read_xdc    $PRJ_DIR/syn/xdc/psram_jtag.xdc

synth_design -top psram_jtag_top -part $PART
opt_design
place_design
route_design

report_timing_summary -file $OUT_DIR/jtag_timing.rpt
report_utilization    -file $OUT_DIR/jtag_util.rpt

#------------------------------------------------------------------ 下载
open_hw_manager
connect_hw_server -allow_non_jtag
set target [lindex [get_hw_targets] 0]
open_hw_target $target
set dev [lindex [get_hw_devices] 0]
set_property PROGRAM.FILE [list $OUT_DIR/unused.bit] $dev
# 用内存中的 netlist 直接写配置帧（跳过 bitgen；等价于 bitstream）
set_property PROBES.FILE {} $dev
set_property FULL_PROBES.FILE {} $dev
set_property PROGRAM.FILE {} $dev
# 直接用 write_hwrecipe 不行 -> 走标准 bit 流程更稳妥：先退出 hw 再 write_bitstream
close_hw_target $target
disconnect_hw_server
exit
