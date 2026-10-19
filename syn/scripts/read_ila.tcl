# read_ila.tcl —— 编程后读 ILA 数据确认 PSRAM 读写状态
open_hw_manager
connect_hw_server -allow_non_jtag
set target [lindex [get_hw_targets] 0]
open_hw_target $target
set dev [lindex [get_hw_devices] 0]
puts "DEVICE: [get_property NAME $dev]"

# 设置 probes file（ILA 元数据）
set LTX "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv/build/selftest_prj/selftest_prj.runs/impl_1/psram_selftest_top.ltx"
if {[file exists $LTX]} {
    set_property PROBES.FILE $LTX $dev
    set_property FULL_PROBES.FILE $LTX $dev
    puts "LTX loaded: $LTX"
} else {
    puts "LTX not found: $LTX"
    # 尝试刷新设备
    refresh_hw_device $dev
}

# 刷新设备使 ILA 可见
refresh_hw_device $dev

# 检查 ILA
set ilas [get_hw_ilas -of_objects [get_hw_devices $dev]]
puts "hw_ila count: [llength $ilas]"
foreach ila $ilas {
    puts "ILA: $ila"
    puts "  STATUS: [get_property CONTROL_DATA_DEPTH $ila]"
}

# 触发 ILA 捕获（立即触发模式）
if {[llength $ilas] > 0} {
    set ila [lindex $ilas 0]
    # 设置捕获模式：立即触发
    set_property CONTROL.TRIGGER_MODE BASIC $ila
    set_property CONTROL.TRIGGER_POSITION {0} $ila
    set_property CONTROL.WINDOW_COUNT {1} $ila
    run_hw_ila $ila
    # 等待捕获完成
    after 2000
    # 读取捕获数据
    puts "CAPTURE_STATUS: [get_property STATUS [get_hw_probes -of_objects $ila]]"
    # 读取 probe 值
    foreach probe [get_hw_probes -of_objects $ila] {
        puts "PROBE: [get_property NAME $probe] = [get_property VALUE $probe]"
    }
} else {
    puts "NO_ILA_FOUND"
}

exit
