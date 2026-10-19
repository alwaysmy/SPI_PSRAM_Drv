#=================================================================================================
# build_from_official.tcl —— 复制 XillyUSB 官方工程流程构建 PSRAM 版（用户建议的方式）
# 原理：按官方 main.tcl 的方式建工程（保证 XillyUSB 正确集成），加 PSRAM RTL，换顶层。
#=================================================================================================
if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
set VIVADO_ESSENTIALS "D:/MyProjects/2_MyDesigns/USB3_Artix_GTP/3_Hardware/Artix-7_GTP_USB3_WCH_MCU/2_Firmware/Artix-7_GTP_USB3_WCH_MCU_XillyUSB-USBC_SpeedTest/vivado-essentials"
set SPEEDTEST_SRC     "D:/MyProjects/2_MyDesigns/USB3_Artix_GTP/3_Hardware/Artix-7_GTP_USB3_WCH_MCU/2_Firmware/Artix-7_GTP_USB3_WCH_MCU_XillyUSB-USBC_SpeedTest/verilog/src"
set PRJ_DIR  "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv/build/psram_usb_prj"
set PSRAM    "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv"
puts "PART = $PART"

#------------------------------------------------------------------ 建工程（复制官方流程）
create_project psram_usb $PRJ_DIR -part $PART -force
set_property default_lib xil_defaultlib [get_projects psram_usb]

#------------------------------------------------------------------ 源文件
# PSRAM 设计文件
set psram_files [list \
  "[file normalize $PSRAM/rtl/core/psram_ctrl_core.v]" \
  "[file normalize $PSRAM/rtl/phy/qspi_engine_ef.v]" \
  "[file normalize $PSRAM/rtl/phy/qspi_io.v]" \
  "[file normalize $PSRAM/rtl/phy/psram_phy_ef.v]" \
  "[file normalize $PSRAM/rtl/usb/psram_usb_bridge.v]" \
  "[file normalize $PSRAM/SPI_PSRAM_NativePort/psram_native_wrap.v]" \
  "[file normalize $PSRAM/rtl/intf/psram_top.v]" \
]
# XillyUSB 官方文件（.v 空壳 + .edf 网表，与官方 main.tcl 一致同时加入）
set xilly_files [list \
  "[file normalize $SPEEDTEST_SRC/xillyusb.v]" \
  "[file normalize $SPEEDTEST_SRC/xillyusb_core.v]" \
  "[file normalize $SPEEDTEST_SRC/gtp_frontend.v]" \
  "[file normalize $PSRAM/syn/edf/xillyusb_core.edf]" \
]
add_files -norecurse -fileset [get_filesets sources_1] [concat $psram_files $xilly_files]

# xillyusb_core.v 标记仅仿真（综合用 .edf 网表）
set vfile [get_files xillyusb_core.v]
set_property USED_IN_SYNTHESIS false $vfile
set_property USED_IN_SIMULATION true $vfile

#------------------------------------------------------------------ XDC（复制官方 + PSRAM 引脚）
add_files -fileset [get_filesets constrs_1] -norecurse [file normalize $PSRAM/syn/xdc/psram_top.xdc]

#------------------------------------------------------------------ 顶层 + IP
set_property top psram_top [current_fileset]
update_compile_order -fileset sources_1

#------------------------------------------------------------------ 综合/实现/bit
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    puts "SYNTH_FAILED"
    exit 1
}
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    puts "IMPL_FAILED"
    exit 1
}

open_run impl_1
set WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1]]
puts "WNS = $WNS"
if {$WNS < 0} { puts "TIMING_FAILED"; exit 1 }
puts "BUILD_OK: [file join $PRJ psram_usb.runs impl_1 psram_top.bit]"
