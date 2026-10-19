open_hw_manager
connect_hw_server -url localhost:3122 -allow_non_jtag
refresh_hw_server [current_hw_server]
set targets [get_hw_targets -quiet]
puts "REFRESHED_TARGET_COUNT=[llength $targets]"
foreach target $targets {
    puts "TARGET=$target"
    if {[catch {open_hw_target $target} message]} {puts "OPEN_FAILED=$message"; continue}
    foreach device [get_hw_devices -quiet] {puts "DEVICE=$device PART=[get_property PART $device]"}
    close_hw_target
}
disconnect_hw_server
close_hw_manager
exit 0
