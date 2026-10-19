# Derived from vivado-ops program_sram_template.tcl. SRAM only.
set BIT_FILE [file normalize {D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv/build/usb_enum_current/artifacts/psram_usb_enum_top.bit}]
if {![file isfile $BIT_FILE]} { error "Missing bitstream: $BIT_FILE" }
open_hw_manager
connect_hw_server -url localhost:3122
set targets [get_hw_targets -quiet */Xilinx/2025100501]
if {[llength $targets] != 1} { error "Expected exactly one verified JTAG target: $targets" }
set target [lindex $targets 0]
open_hw_target $target
set devices [get_hw_devices]
if {[llength $devices] != 1} { error "Expected one FPGA on verified target: $devices" }
set dev [lindex $devices 0]
if {[get_property PART $dev] ne "xc7a35t"} { error "Unexpected FPGA part: [get_property PART $dev]" }
current_hw_device $dev
puts "PROGRAM_TARGET=$target PART=[get_property PART $dev] BIT=$BIT_FILE"
set_property PROBES.FILE {} $dev
set_property PROGRAM.FILE $BIT_FILE $dev
program_hw_devices $dev
refresh_hw_device -update_hw_probes false $dev
puts "SRAM_PROGRAM_OK bit=$BIT_FILE"
close_hw_target
disconnect_hw_server
close_hw_manager
exit 0
