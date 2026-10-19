#=================================================================================================
# build_project_mode.tcl —— 工程模式构建（Vivado 2023.1）
# 非工程模式 read_edif 网表不参与 synth_design 链接，工程模式自动处理 EDIF 子模块。
# 用法：vivado -mode batch -source build_project_mode.tcl [-tclargs <PART>]
# 产物：build/psram_prj/psram_prj.runs/impl_1/psram_top.bit
#=================================================================================================
if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
set PRJ_DIR [file normalize [file join [file dirname [info script]] .. ..]]
set PRJ    [file join $PRJ_DIR build psram_prj]
set OUT    [file join $PRJ_DIR build]
puts "PART = $PART  PRJ = $PRJ"

create_project psram_prj $PRJ -part $PART -force
set_property "default_lib" "xil_defaultlib" [get_projects psram_prj]

#------------------------------------------------------------------ 源文件（xillyusb_core：.v 仿真 + .edf 综合，与官方 main.tcl 一致）
set srcs [list \
  "[file normalize $PRJ_DIR/rtl/core/psram_ctrl_core.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/qspi_engine_ef.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/qspi_io.v]" \
  "[file normalize $PRJ_DIR/rtl/phy/psram_phy_ef.v]" \
  "[file normalize $PRJ_DIR/rtl/usb/xillyusb.v]" \
  "[file normalize $PRJ_DIR/rtl/usb/xillyusb_core.v]" \
  "[file normalize $PRJ_DIR/syn/edf/xillyusb_core.edf]" \
  "[file normalize $PRJ_DIR/rtl/usb/gtp_frontend.v]" \
  "[file normalize $PRJ_DIR/rtl/usb/psram_usb_bridge.v]" \
  "[file normalize $PRJ_DIR/SPI_PSRAM_NativePort/psram_native_wrap.v]" \
  "[file normalize $PRJ_DIR/rtl/intf/psram_top.v]" \
]
add_files -norecurse -fileset [get_filesets sources_1] $srcs
# xillyusb_core.edf：标记参与综合与实现（EDIF 网表替代 RTL 综合）
set xedf [get_files xillyusb_core.edf]
set_property USED_IN_SYNTHESIS true $xedf
set_property USED_IN_IMPLEMENTATION true $xedf
set_property FILE_TYPE {EDIF} $xedf

#------------------------------------------------------------------ ILA IP（工程模式 create_ip 顺畅）
file mkdir [file join $PRJ ip_ila]
create_ip -name ila -vendor xilinx.com -library ip -module_name ila_psram -dir [file join $PRJ ip_ila]
# dir auto-created by create_ip
set_property -dict [list \
  CONFIG.C_NUM_OF_PROBES {4} \
  CONFIG.C_DATA_DEPTH {16384} \
  CONFIG.C_PROBE0_WIDTH {1} \
  CONFIG.C_PROBE1_WIDTH {1} \
  CONFIG.C_PROBE2_WIDTH {8} \
  CONFIG.C_PROBE3_WIDTH {3} \
] [get_ips ila_psram]

#------------------------------------------------------------------ XDC
add_files -fileset [get_filesets constrs_1] -norecurse [file normalize $PRJ_DIR/syn/xdc/psram_top.xdc]

set_property top psram_top [current_fileset]
update_compile_order -fileset sources_1

#------------------------------------------------------------------ 综合/实现/烧写文件
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    puts "SYNTH FAILED"; exit 1
}
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    puts "IMPL FAILED"; exit 1
}

open_run impl_1
report_timing_summary -file $OUT_DIR/timing_summary.rpt
set WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1]]
puts "WNS = $WNS"
if {$WNS < 0} { puts "TIMING FAILED"; exit 1 }

puts "BUILD OK: [file join $PRJ psram_prj.runs impl_1 psram_top.bit]"
