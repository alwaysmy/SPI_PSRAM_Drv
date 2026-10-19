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
puts "ILA_OK: $ila"

# 读取每个 probe 的 VALUE
foreach p [get_hw_probes -of_objects $ila] {
    set pn [get_property NAME $p]
    if {[catch {set pv [get_property VALUE $p]} err]} {
        puts "P: $pn = ERR"
    } else {
        puts "P: $pn = $pv"
    }
}

# 判定
set result "UNKNOWN"
catch {
    set id [get_property VALUE [get_hw_probes init_done -of_objects $ila]]
    set sv [get_property VALUE [get_hw_probes st -of_objects $ila]]
    if {$id == 1 && $sv == 6} { set result "PASS" }
    elseif {$sv == 7} { set result "FAIL" }
}
puts "BOARD_RESULT: $result"
exit
