#=================================================================================================
# build_psram_prj.tcl —— 工程模式构建（xillyusb_core.edf 正确集成，Vivado 2023.1）
# 用法：vivado -mode batch -source build_psram_prj.tcl [-tclargs <PART>]
# 产物：build/psram_prj/psram_prj.runs/impl_1/psram_top.bit
#=================================================================================================
if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
set PRJ_DIR  "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv"
set PRJ_PATH "$PRJ_DIR/build/psram_prj"
set OUT_DIR  "$PRJ_DIR/build"
puts "PART = $PART  PRJ = $PRJ_PATH"

create_project psram_prj $PRJ_PATH -part $PART -force

#------------------------------------------------------------------ 源文件（xillyusb_core: .v 空壳 + .edf 网表同时加，Vivado 工程模式自动选 edf）
set srcs [list \
  "[file normalize $PRJ_DIR/rtl/core/psram_ctrl_core.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/qspi_engine_ef.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/qspi_io.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/psram_phy_ef.v]" \
  "[file normalize $PRJ_DIR/rtl/usb/xillyusb.v]" \
  "[file normalize $PRJ_DIR/rtl/usb/xillyusb_core.v]" \
  "[file normalize $PRJ_DIR/rtl/usb/gtp_frontend.v]" \
  "[file normalize $PRJ_DIR/rtl/usb/psram_usb_bridge.v]" \
  "[file normalize $PRJ_DIR/SPI_PSRAM_NativePort/psram_native_wrap.v]" \
  "[file normalize $PRJ_DIR/rtl/intf/psram_top.v]" \
  "[file normalize $PRJ_DIR/syn/edf/xillyusb_core.edf]" \
]
add_files -norecurse -fileset [get_filesets sources_1] $srcs

#------------------------------------------------------------------ ILA IP
file mkdir [file normalize $PRJ_PATH/ip_ila]
create_ip -name ila -vendor xilinx.com -library ip -module_name ila_0 -dir [file normalize $PRJ_PATH/ip_ila]
set_property -dict [list CONFIG.C_NUM_OF_PROBES {6} CONFIG.C_DATA_DEPTH {4096} CONFIG.C_PROBE0_WIDTH {7} CONFIG.C_PROBE1_WIDTH {32} CONFIG.C_PROBE2_WIDTH {14} CONFIG.C_PROBE3_WIDTH {7} CONFIG.C_PROBE4_WIDTH {3} CONFIG.C_PROBE5_WIDTH {8}] [get_ips ila_0]

#------------------------------------------------------------------ XDC
add_files -fileset [get_filesets constrs_1] -norecurse [file normalize $PRJ_DIR/syn/xdc/psram_top.xdc]

set_property top psram_top [current_fileset]
update_compile_order -fileset sources_1

#------------------------------------------------------------------ 综合/实现/bit
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    puts "SYNTH_FAILED"
    exit 1
}
set_property STEPS.WRITE_BITSTREAM.ARGS.BIN_FILE true [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    puts "IMPL_FAILED"
    exit 1
}

#------------------------------------------------------------------ 时序检查
open_run impl_1
set WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1]]
puts "WNS = $WNS"
if {$WNS < 0} { puts "TIMING_FAILED"; exit 1 }

puts "BUILD_OK: [file join $PRJ_PATH psram_prj.runs impl_1 psram_top.bit]"
