open_hw_manager
connect_hw_server -url localhost:3122 -allow_non_jtag
set targets [get_hw_targets]
puts "TARGET_COUNT=[llength $targets]"
foreach target $targets {
    puts "TARGET=$target"
    if {[catch {open_hw_target $target} message]} {
        puts "TARGET_OPEN_FAILED=$message"
        continue
    }
    set devices [get_hw_devices]
    puts "DEVICE_COUNT=[llength $devices]"
    foreach device $devices {
        puts "DEVICE=$device PART=[get_property PART $device] IDCODE=[get_property IDCODE $device]"
    }
    close_hw_target
}
disconnect_hw_server
close_hw_manager
exit 0
