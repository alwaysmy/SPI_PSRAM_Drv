#=================================================================================================
# syn_jtag_top.tcl —— JTAG-to-AXI 板级验证顶层综合（Vivado 2023.1 非工程模式）
# 用法：vivado -mode batch -source syn_jtag_top.tcl [-tclargs <PART>]
# 产物：build/psram_jtag_top_<PART>.bit
#=================================================================================================
if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
set PRJ_DIR [file normalize [file join [file dirname [info script]] .. ..]]
set OUT_DIR [file join $PRJ_DIR build]
file mkdir $OUT_DIR
puts "PART = $PART"

#------------------------------------------------------------------ IP：JTAG-to-AXI Master（AXI4 全）
create_project -in_memory -part $PART
set IPDIR $OUT_DIR/ip_jtag
file mkdir $IPDIR
create_ip -name jtag_axi -vendor xilinx.com -library ip -module_name jtag_axi -dir $IPDIR
generate_target {instantiation_template synthesis} [get_ips jtag_axi]
synth_ip [get_ips jtag_axi]
# IP 以黑盒综合，实现阶段融合 IP DCP（见 opt_design 前）

#------------------------------------------------------------------ RTL
read_verilog $PRJ_DIR/rtl/core/psram_ctrl_core.v
read_verilog $PRJ_DIR/rtl/phy/qspi_engine_ef.v
read_verilog $PRJ_DIR/rtl/phy/qspi_io.v
read_verilog $PRJ_DIR/rtl/phy/psram_phy_ef.v
read_ip [file join $IPDIR jtag_axi jtag_axi.xci]
read_verilog $PRJ_DIR/SPI_PSRAM_AXI4/psram_axi4_wrap.v
read_verilog $PRJ_DIR/rtl/intf/psram_jtag_top.v
read_xdc    $PRJ_DIR/syn/xdc/psram_jtag.xdc

synth_design -top psram_jtag_top -part $PART
opt_design
place_design
route_design

report_timing_summary -file $OUT_DIR/jtag_timing.rpt
set WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1]]
puts "WNS = $WNS"
if {$WNS < 0} { puts "TIMING FAILED"; exit 1 }

write_bitstream -force -file $OUT_DIR/psram_jtag_top_$PART.bit
puts "SYNTH OK"
