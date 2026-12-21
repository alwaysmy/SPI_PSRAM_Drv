# Flash QSPI (W25Q128 SPIx4) on Artix-7 target 19E80DA ONLY (NEVER touches 0ABC01)
# Usage:
#   vivado -mode batch -nojournal -nolog -source syn/scripts/flash_qspi_19e80da.tcl -tclargs <bit_path> [mcs_path]

if {$argc < 1} {
    puts "USAGE: vivado -mode batch -source syn/scripts/flash_qspi_19e80da.tcl -tclargs <bit_path> \[mcs_path\]"
    exit 1
}

set bit_path [file normalize [lindex $argv 0]]
if {![file exists $bit_path]} {
    puts "BIT_NOT_FOUND: $bit_path"
    exit 1
}

if {$argc >= 2} {
    set mcs_path [file normalize [lindex $argv 1]]
} else {
    set mcs_path "[file rootname $bit_path].mcs"
}

puts "GEN_MCS: BIT=$bit_path -> MCS=$mcs_path (16MB SPIx4)"
write_cfgmem -force -format mcs -size 16 -interface SPIx4 -loadbit "up 0x0 $bit_path" -file $mcs_path

open_hw
connect_hw_server

set targets [get_hw_targets *19E80DA*]
if {[llength $targets] != 1} {
    puts "TARGET_19E80DA_NOT_UNIQUE: $targets"
    disconnect_hw_server
    close_hw
    exit 2
}

open_hw_target [lindex $targets 0]
set dev [lindex [get_hw_devices xc7a35t*] 0]
if {$dev eq ""} {
    puts "XC7A35T_NOT_FOUND"
    close_hw_target
    disconnect_hw_server
    close_hw
    exit 3
}

current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev

# Find W25Q128BV SPIx4 cfgmem part in Vivado 2018.3 (JEDEC EF:40:18)
set parts [get_cfgmem_parts *w25q128bv*spi-x1_x2_x4*]
if {[llength $parts] == 0} {
    set parts [get_cfgmem_parts *w25q128*spi-x1_x2_x4*]
}
if {[llength $parts] == 0} {
    puts "CFGMEM_PART_NOT_FOUND"
    close_hw_target
    disconnect_hw_server
    close_hw
    exit 4
}
set part [lindex $parts 0]
puts "TARGET=[lindex $targets 0] DEV=$dev CFGMEM_PART=$part"

create_hw_cfgmem -hw_device $dev $part
set cfgmem [get_property PROGRAM.HW_CFGMEM $dev]
set_property PROGRAM.ADDRESS_RANGE {use_file} $cfgmem
set_property PROGRAM.FILES [list $mcs_path] $cfgmem
set_property PROGRAM.PRM_FILE {} $cfgmem
set_property PROGRAM.UNUSED_PIN_TERMINATION {pull-up} $cfgmem
set_property PROGRAM.BLANK_CHECK 0 $cfgmem
set_property PROGRAM.ERASE 1 $cfgmem
set_property PROGRAM.CFG_PROGRAM 1 $cfgmem
set_property PROGRAM.VERIFY 1 $cfgmem
set_property PROGRAM.CHECKSUM 0 $cfgmem

create_hw_bitstream -hw_device $dev [get_property PROGRAM.HW_CFGMEM_BITFILE $dev]
program_hw_devices $dev
refresh_hw_device $dev
program_hw_cfgmem -hw_cfgmem $cfgmem

puts "FLASH_QSPI_19E80DA_OK"
boot_hw_device $dev
puts "BOOT_FROM_QSPI_19E80DA_OK"

close_hw_target
disconnect_hw_server
close_hw
exit 0
