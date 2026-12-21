# program_psram_19e80da.tcl -- Safe SRAM-only programmer locked to WCH XLink 19E80DA
if {$argc < 1} {
    puts "USAGE: vivado -mode batch -source syn/scripts/program_psram_19e80da.tcl -tclargs <bit_path>"
    exit 1
}
set bit_path [file normalize [lindex $argv 0]]
if {![file exists $bit_path]} {
    puts "BIT_NOT_FOUND: $bit_path"
    exit 1
}
open_hw_manager
connect_hw_server -allow_non_jtag
set targets [get_hw_targets *19E80DA*]
if {[llength $targets] != 1} {
    puts "TARGET_19E80DA_NOT_UNIQUE: $targets"
    exit 2
}
open_hw_target [lindex $targets 0]
set dev [lindex [get_hw_devices xc7a35t*] 0]
if {$dev eq ""} {
    puts "XC7A35T_NOT_FOUND"
    exit 3
}
puts "TARGET=[lindex $targets 0] DEV=$dev BIT=$bit_path"
set_property PROGRAM.FILE $bit_path $dev
program_hw_devices $dev
puts "PROGRAM_19E80DA_OK"
close_hw_target
disconnect_hw_server
close_hw_manager
exit 0
