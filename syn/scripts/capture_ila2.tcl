# capture_ila2.tcl —— 读 ILA probe 值（跳过常量）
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
puts "ILA detected: $ila"

# 逐个 probe 读取
foreach p [get_hw_probes -of_objects $ila] {
    set pname [get_property NAME $p]
    catch {
        set pval [get_property VALUE $p]
        puts "PROBE $pname = $pval"
    }
}

# 关键 probe 单独读取
puts "=== KEY SIGNALS ==="
catch {
    set id [get_property VALUE [get_hw_probes init_done -of_objects $ila]]
    puts "init_done = $id"
}
catch {
    set sv [get_property VALUE [get_hw_probes st -of_objects $ila]]
    puts "selftest_state = $sv (6=PASS, 7=FAIL)"
}
catch {
    set dv [get_property VALUE [get_hw_probes dbg_info -of_objects $ila]]
    puts "dbg_info = $dv"
}
catch {
    set lr [get_property VALUE [get_hw_probes last_rd_r -of_objects $ila]]
    puts "last_read = $lr"
}

puts "=== END ==="
exit
