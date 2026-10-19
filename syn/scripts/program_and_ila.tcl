#=================================================================================================
# program_and_ila.tcl —— 烧写 psram_top 位流并立即读回 ILA 稳态采样（Vivado 2023.1）
# 用法：vivado -mode batch -source program_and_ila.tcl
# 判定：CSV 末行 probe0=init_done(1), probe1=dbg_info(8b, 0=无错), probe2=tst(6=T_DONE/PASS, 7=FAIL)
#=================================================================================================
set PRJ_DIR  "D:/MyProjects/2_MyDesigns/6_HDL_Designs/SPI_PSRAM_Drv"
set BIT      "$PRJ_DIR/build/psram_prj/psram_prj.runs/impl_1/psram_top.bit"
set LTX      "$PRJ_DIR/build/psram_prj/psram_prj.runs/impl_1/psram_top.ltx"
set CSV      "$PRJ_DIR/build/ila_steady.csv"

open_hw
connect_hw_server -allow_non_jtag
after 3000

# 按线缆序列号选板：本机挂了多根 JTAG 线，必须精确匹配 PSRAM 目标板（教训：2026-09-07 烧错板）
set want "2025100501"
set tgt ""
foreach t [get_hw_targets] {
    if {[string first $want $t] >= 0} { set tgt $t; break }
}
if {$tgt eq ""} { puts "NO_TARGET_FOUND serial=$want"; close_hw; exit 3 }
puts "USING_TARGET: $tgt"
if {[catch {open_hw_target $tgt} err]} { puts "OPEN_ERR: $err"; close_hw; exit 3 }
set devs [get_hw_devices -of_objects $tgt]
if {[llength $devs] == 0} { puts "NO_DEVICE"; close_hw; exit 3 }
set dev [lindex $devs 0]
puts "DEVICE: $dev  IDCODE=[get_property IDCODE $dev]"
current_hw_device $dev
refresh_hw_device $dev
set_property PROGRAM.FILE $BIT $dev
set_property PROBES.FILE  $LTX $dev
puts "PROGRAMMING..."
program_hw_devices $dev
after 3000
refresh_hw_device $dev

    # ILA 采集（2023.1 batch 命令集）：探针名=信号名；init_done 稳态恒 1，触发恒真即立即采样
    set ilas [get_hw_ilas -of_objects $dev]
    puts "ILA_COUNT: [llength $ilas]"
    if {[llength $ilas] == 0} { puts "NO_ILA_FOUND"; exit 2 }
    set ila [lindex $ilas 0]
    foreach p [get_hw_probes -of_objects $ila] { puts "PROBE_NAME: [get_property NAME $p]" }
    set p0 [lindex [get_hw_probes -of_objects $ila -filter {NAME =~ *init_done}] 0]
    if {$p0 eq ""} { puts "NO_INIT_DONE_PROBE"; exit 2 }
    set_property TRIGGER_COMPARE_VALUE eq1'b1 $p0
    run_hw_ila -force $ila      ;# 忽略触发条件立即采样：要的是"当前稳态"客观证据
    wait_on_hw_ila $ila
    set data [upload_hw_ila_data $ila]
    write_hw_ila_data -csv_file $CSV $data
    puts "ILA_CSV: $CSV"
    puts "PROGRAM_AND_CAPTURE_DONE"
    close_hw_target $tgt
    close_hw
    exit 0
puts "NO_TARGET_FOUND"
close_hw
exit 3
