#=================================================================================================
# build_selftest.tcl —— 工程模式自测顶层构建（-2 档）
#=================================================================================================
if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
set PRJ_DIR  "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv"
set PRJ_PATH "$PRJ_DIR/build/selftest_prj"
puts "PART = $PART"

create_project selftest_prj $PRJ_PATH -part $PART -force

set srcs [list \
  "[file normalize $PRJ_DIR/rtl/core/psram_ctrl_core.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/qspi_engine_ef.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/qspi_io.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/psram_phy_ef.v]" \
  "[file normalize $PRJ_DIR/SPI_PSRAM_NativePort/psram_native_wrap.v]" \
  "[file normalize $PRJ_DIR/rtl/intf/psram_selftest_top.v]" \
  "[file normalize $PRJ_DIR/syn/edf/xillyusb_core.edf]" \
]
add_files -norecurse -fileset [get_filesets sources_1] $srcs
add_files -fileset [get_filesets constrs_1] -norecurse [file normalize $PRJ_DIR/syn/xdc/psram_jtag.xdc]

# ILA IP：JTAG 可读内部信号
file mkdir [file normalize $PRJ_PATH/ip_ila]
create_ip -name ila -vendor xilinx.com -library ip -module_name ila_0 -dir [file normalize $PRJ_PATH/ip_ila]
set_property -dict [list   CONFIG.C_NUM_OF_PROBES {7}   CONFIG.C_DATA_DEPTH {1024}   CONFIG.C_PROBE0_WIDTH {1}   CONFIG.C_PROBE1_WIDTH {3}   CONFIG.C_PROBE2_WIDTH {8}   CONFIG.C_PROBE3_WIDTH {32}   CONFIG.C_PROBE4_WIDTH {8}   CONFIG.C_PROBE5_WIDTH {64}   CONFIG.C_PROBE6_WIDTH {2} ] [get_ips ila_0]
generate_target all [get_ips ila_0]
set_property top psram_selftest_top [current_fileset]
update_compile_order -fileset sources_1

launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { puts "SYNTH_FAILED"; exit 1 }
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { puts "IMPL_FAILED"; exit 1 }
open_run impl_1
set WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1]]
puts "WNS = $WNS"
if {$WNS < 0} { puts "TIMING_FAILED"; exit 1 }
puts "BUILD_OK: [file join $PRJ_PATH selftest_prj.runs impl_1 psram_selftest_top.bit]"
