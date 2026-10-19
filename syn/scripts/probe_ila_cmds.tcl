set PRJ_DIR  "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv"
set BIT      "$PRJ_DIR/build/psram_prj/psram_prj.runs/impl_1/psram_top.bit"
set LTX      "$PRJ_DIR/build/psram_prj/psram_prj.runs/impl_1/psram_top.ltx"

open_hw
connect_hw_server -allow_non_jtag
after 3000
foreach t [get_hw_targets] {
    if {[catch {open_hw_target $t} err]} { puts "SKIP $err"; continue }
    set dev [lindex [get_hw_devices -of_objects $t] 0]
    current_hw_device $dev
    set_property PROBES.FILE $LTX $dev
    set_property PROGRAM.FILE $BIT $dev
    refresh_hw_device $dev
    set ilas [get_hw_ilas -of_objects $dev]
    puts "ILAS: $ilas"
    puts "CMDS: [lsort [info commands *hw_ila*]]"
    if {[llength $ilas]} {
        set ila [lindex $ilas 0]
        puts "STATUS: [get_property STATUS $ila]"
        puts "PROBES: [get_hw_probes -of_objects $ila]"
    }
    close_hw_target $t
    break
}
close_hw
exit 0
