# export_ila.tcl —— 触发 ILA 捕获并导出到 CSV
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
puts "ILA: $ila"

# 触发捕获
run_hw_ila $ila
wait_on_hw_ila $ila
puts "ILA capture complete"

# 导出捕获数据到 CSV
set CSV "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv/build/ila_data.csv"
export_hw_ila_data -csv_file $CSV -force $ila
puts "EXPORTED: $CSV"

exit
