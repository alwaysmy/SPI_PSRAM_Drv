#=================================================================================================
# build_psram_top.tcl —— 非工程模式综合/实现批处理（Vivado 2023.1）
# 用法（Git Bash）：
#   /c/Xilinx/Vivado/2023.1/bin/vivado.bat -mode batch -source build_psram_top.tcl \
#       -tclargs [PART]     # 默认 xc7a35tcsg325-2；-1 改传 xc7a35tcsg325-1
# 输出：build/ 下 timing/utilization 报告与 bit 流
#=================================================================================================

if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
puts "PART = $PART"

set PRJ_DIR [file normalize [file join [file dirname [info script]] .. ..]]
set OUT_DIR [file join $PRJ_DIR build]
file mkdir $OUT_DIR

read_verilog $PRJ_DIR/rtl/core/psram_ctrl_core.v
read_verilog $PRJ_DIR/rtl/phy/qspi_engine_ef.v
read_verilog $PRJ_DIR/rtl/phy/qspi_io.v
read_verilog $PRJ_DIR/rtl/phy/psram_phy_ef.v
read_verilog $PRJ_DIR/SPI_PSRAM_NativePort/psram_native_wrap.v
# ILA：抓 PSRAM 自测/USB 桥内部状态（mark_debug 信号）
create_project -in_memory -part $PART
file mkdir $OUT_DIR/ip_ila
create_ip -name ila -vendor xilinx.com -library ip -module_name ila_psram -dir $OUT_DIR/ip_ila
set_property -dict [list CONFIG.C_NUM_OF_PROBES {4} CONFIG.C_DATA_DEPTH {16384} CONFIG.C_PROBE0_WIDTH {1} CONFIG.C_PROBE1_WIDTH {1} CONFIG.C_PROBE2_WIDTH {8} CONFIG.C_PROBE3_WIDTH {3}] [get_ips ila_psram]
generate_target all [get_ips ila_psram]

read_verilog $PRJ_DIR/rtl/intf/psram_top.v
read_verilog $PRJ_DIR/rtl/usb/xillyusb.v
read_verilog $PRJ_DIR/rtl/usb/gtp_frontend.v
read_verilog $PRJ_DIR/rtl/usb/psram_usb_bridge.v
read_edif    $PRJ_DIR/syn/edf/xillyusb_core.edf
read_xdc     $PRJ_DIR/syn/xdc/psram_top.xdc

synth_design -top psram_top -part $PART
opt_design
place_design
route_design

report_drc -file $OUT_DIR/drc.rpt
report_timing_summary -file $OUT_DIR/timing_summary.rpt
report_utilization    -file $OUT_DIR/utilization.rpt
report_clocks         -file $OUT_DIR/clocks.rpt

# 关键检查：时序违例即退出非零码
set WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1]]
puts "WNS = $WNS"
if {$WNS < 0} { puts "TIMING FAILED"; exit 1 }

write_bitstream -force -bin_file -file $OUT_DIR/psram_top_$PART.bit
puts "BUILD OK"
