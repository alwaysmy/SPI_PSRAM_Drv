# capture_ila.tcl —— 触发 ILA 并读取捕获数据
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

# 读取当前 probe 值（自测已完成，probe 保存的是最后状态）
foreach p [get_hw_probes -of_objects $ila] {
    set pname [get_property NAME $p]
    set pval [get_property VALUE $p]
    puts "PROBE $pname = $pval"
}

# 判断结果
set init_done_val [get_property VALUE [get_hw_probes init_done -of_objects $ila]]
set st_val [get_property VALUE [get_hw_probes st -of_objects $ila]]
set dbg_val [get_property VALUE [get_hw_probes dbg_info -of_objects $ila]]
set last_rd [get_property VALUE [get_hw_probes last_rd_r -of_objects $ila]]

puts "=== RESULT ==="
puts "init_done: $init_done_val"
puts "selftest_state: $st_val (6=PASS, 7=FAIL)"
puts "dbg_info: $dbg_val"
puts "last_read_data: $last_rd"

if {$init_done_val == 1 && $st_val == 6} {
    puts "==== BOARD PSRAM READ/WRITE PASS ===="
} elseif {$st_val == 7} {
    puts "==== BOARD PSRAM READ/WRITE FAIL (selftest state=T_FAIL) ===="
} else {
    puts "==== BOARD PSRAM STATE UNCLEAR (st=$st_val) ===="
}

exit
