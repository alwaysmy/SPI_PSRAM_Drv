open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target {localhost:3121/xilinx_tcf/Xilinx/19E80DA}
set dev [lindex [get_hw_devices xc7a35t_0] 0]
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev
set idc [get_property IDCODE $dev]
puts "TARGET_IDCODE=$idc"
if {$idc ne "00000011011000101101000010010011"} {
    puts "ERROR: Unexpected IDCODE $idc"
    exit 1
}
set_property PROGRAM.FILE {D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv-usb3ip/.worktree/speedup/build/psram_usb3ip_fast80_prj/psram_usb3ip_fast80_prj.runs/impl_1/psram_usb3ip_fast80_top.bit} $dev
program_hw_devices $dev
puts "PROGRAM_SRAM_FAST80_OK"
close_hw_target
disconnect_hw_server
close_hw_manager
exit 0
