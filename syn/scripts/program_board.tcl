# program_board.tcl —— JTAG 下载 psram_top bit 到 PSRAM 板
open_hw_manager
connect_hw_server -allow_non_jtag
set target [lindex [get_hw_targets] 0]
if {$target eq ""} { puts "NO_TARGET"; exit 1 }
open_hw_target $target
set dev [lindex [get_hw_devices] 0]
puts "DEVICE: $dev  PART: [get_property PART $dev]"
set_property PROGRAM.FILE "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv/build/selftest_prj/selftest_prj.runs/impl_1/psram_selftest_top.bit" $dev
if {[catch {program_hw_devices $dev} err]} {
    puts "PROGRAM_FAILED: $err"
    # 常见原因：速度等级不匹配 -> 提示换 -1
    puts "HINT: 若为速度等级/器件不匹配，用 -1 档 bit 重试"
    exit 2
}
puts "PROGRAM_OK"
after 2000
exit
