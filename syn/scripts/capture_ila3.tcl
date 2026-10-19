# capture_ila3.tcl —— 正确读取 ILA probe 值
open_hw_manager
connect_hw_server -allow_non_jtag
set target [lindex [get_hw_targets] 0]
open_hw_target $target
set dev [lindex [get_hw_devices] 0]

set LTX "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv/build/selftest_prj/selftest_prj.runs/impl_1/psram_selftest_top.ltx"
set_property PROBES.FILE $LTX $dev
set_property FULL_PROBES.FILE $LTX $dev
refresh_hw_device $dev

set ila [lindex [get_hw_ilas -of_objects [get_hw_devices $dev]] 0]
puts "ILA: $ila"

# 列出所有 probe
foreach p [get_hw_probes -of_objects $ila] {
    set pname [get_property NAME $p]
    set ptype [get_property PROBE_TYPE $p]
    # 尝试读取 VALUE
    if {[catch {set pval [get_property VALUE $p]} err]} {
        puts "PROBE $pname: ERROR ($err)"
    } else {
        puts "PROBE $pname = $pval"
    }
}

# 使用 run_hw_ila 重新触发捕获
puts "Running ILA capture..."
run_hw_ila $ila
wait_on_hw_ila $ila

# 读取关键 probe 值
puts "=== RESULTS ==="
set result_str ""

catch {
    set v [get_property VALUE [get_hw_probes init_done -of_objects $ila]]
    append result_str "init_done=$v "
    puts "init_done = $v"
}
catch {
    set v [get_property VALUE [get_hw_probes st -of_objects $ila]]
    append result_str "st=$v "
    puts "selftest_state = $v"
}
catch {
    set v [get_property VALUE [get_hw_probes dbg_info -of_objects $ila]]
    append result_str "dbg=$v "
    puts "dbg_info = $v"
}
catch {
    set v [get_property VALUE [get_hw_probes last_rd_r -of_objects $ila]]
    append result_str "last_rd=$v "
    puts "last_read = $v"
}

puts "RESULT_STR: $result_str"

# 判定
if {[string contains $result_str "init_done=1"] && [string contains $result_str "st=6"]} {
    puts "==== BOARD PSRAM READ/WRITE PASS ===="
} elseif {[string contains $result_str "st=7"]} {
    puts "==== BOARD PSRAM READ/WRITE FAIL ===="
} else {
    puts "==== BOARD STATE UNCLEAR ===="
    puts $result_str
}

exit
