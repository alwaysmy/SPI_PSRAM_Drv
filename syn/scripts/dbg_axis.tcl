open_hw_manager
connect_hw_server -allow_non_jtag
set target [lindex [get_hw_targets] 0]
open_hw_target $target
set dev [lindex [get_hw_devices] 0]
puts "DEV: [get_property NAME $dev]"
if {[catch { refresh_hw_device $dev } err]} { puts "REFRESH_ERR: $err" }
puts "hw_axis count: [llength [get_hw_axis]]"
puts "hw_ila count: [llength [get_hw_ilas]]"
puts "hw_probe count: [llength [get_hw_probes]]"
# 尝试强制再次 refresh 带 probes 关闭
catch { refresh_hw_device $dev -update_hw_probes false }
after 1000
puts "hw_axis count2: [llength [get_hw_axis]]"
foreach a [get_hw_axis] { puts "AXIS: $a" }
exit
