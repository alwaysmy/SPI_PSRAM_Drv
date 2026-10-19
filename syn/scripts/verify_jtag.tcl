#=================================================================================================
# verify_jtag.tcl —— 下载 + hw_axi 板级 PSRAM 读写验证（JTAG 通道，无需 USB）
# 用法：vivado -mode batch -source verify_jtag.tcl [-tclargs <BIT>]
# 测试：T1 单拍游走 ×16 / T2 4 拍 burst / T3 16 拍跨段 burst / T4 32 拍反相 + 地址特征
#=================================================================================================
if {$argc >= 1} { set BIT [lindex $argv 0] } else {
    set BIT [file normalize [file join [file dirname [info script]] .. .. build psram_jtag_top_xc7a35tcsg325-2.bit]]
}
puts "BIT = $BIT"
set errors 0

open_hw_manager
connect_hw_server -allow_non_jtag
set target [lindex [get_hw_targets] 0]
open_hw_target $target
set dev [lindex [get_hw_devices] 0]
puts "DEVICE: [get_property NAME $dev]"

set_property PROGRAM.FILE $BIT $dev
program_hw_devices $dev
puts "PROGRAM_OK"
after 1500
# UG908：Refresh Device；BSCAN_SWITCH_USER_MASK 需与设计一致（USER1=1）
catch { set_property BSCAN_SWITCH_USER_MASK 1 $dev }
for {set r 0} {$r < 3} {incr r} {
    # 重扫 target（等价于右键 Refresh Hardware/Device）
    close_hw_target $target
    open_hw_target $target
    catch { refresh_hw_device $dev -update_hw_probes false -lplevel off -fplevel off -force }
    after 500
    set axes [get_hw_axis]
    if {[llength $axes] > 0} break
    puts "retry $r: no hw_axis yet"
}

set axis [lindex [get_hw_axis] 0]
if {$axis eq ""} { puts "VERIFY FAIL: NO_HW_AXIS"; exit 3 }
puts "AXI_IF: $axis"

proc axi_write {axi addr datalist} {
    set t [create_hw_axi_txn wt[incr ::txnseq] $axi -type write -address $addr -len [llength $datalist] -data $datalist -force]
    run_hw_axi $t
}
proc axi_read {axi addr len} {
    set t [create_hw_axi_txn rt[incr ::txnseq] $axi -type read -address $addr -len $len -force]
    run_hw_axi $t
    return [get_property DATA [get_hw_axi_txn $t]]
}

#------------------------------------------------------------------ T1：单拍游走 ×16
puts "---- T1: single-beat walk x16 ----"
set addr 0
for {set i 0} {$i < 16} {incr i} {
    set w [format %08X [expr {0xA5000000 + ($i * 0x01010101)}]]
    axi_write $axi [format %08X $addr] [list $w]
    set rd [axi_read $axi [format %08X $addr] 1]
    if {[lindex $rd 0] ne $w} {
        puts "T1 FAIL @0x[format %08X $addr]: got [lindex $rd 0] exp $w"
        incr errors
    }
    incr addr 4
}
if {$errors == 0} { puts "T1 PASS (16 single-beat R/W)" }

#------------------------------------------------------------------ T2：4 拍 burst（64B）
puts "---- T2: 4-beat burst ----"
set pat {}
for {set i 0} {$i < 4} {incr i} {
    lappend pat [format %08X [expr {0x12340000 + $i * 0x1111}]]
}
axi_write $axi 00000100 $pat
set rd [axi_read $axi 00000100 4]
set gi 0
foreach w $rd e $pat {
    if {$w ne $e} { puts "T2 FAIL word $gi: got $w exp $e"; incr errors }
    incr gi
}
if {$errors == 0} { puts "T2 PASS (4-beat burst)" }

#------------------------------------------------------------------ T3：16 拍跨段（256B，反相图样）
puts "---- T3: 16-beat burst across segments ----"
set pat {}
for {set i 0} {$i < 16} {incr i} {
    lappend pat [format %08X [expr {0xFFFFFFFF - $i * 0x02020202}]]
}
axi_write $axi 00000400 $pat
set rd [axi_read $axi 00000400 16]
set gi 0
foreach w $rd e $pat {
    if {$w ne $e} { puts "T3 FAIL word $gi: got $w exp $e"; incr errors }
    incr gi
}
if {$errors == 0} { puts "T3 PASS (16-beat across segments)" }

#------------------------------------------------------------------ T4：32 拍（512B，跨 16 个 32B 段，位置特征）
puts "---- T4: 32-beat burst ----"
set pat {}
for {set i 0} {$i < 32} {incr i} {
    lappend pat [format %08X [expr {0xCAFEBABE + $i * 0x01010101}]]
}
axi_write $axi 00000800 $pat
set rd [axi_read $axi 00000800 32]
set gi 0
foreach w $rd e $pat {
    if {$w ne $e} { puts "T4 FAIL word $gi: got $w exp $e"; incr errors }
    incr gi
}
if {$errors == 0} { puts "T4 PASS (32-beat burst)" }

#------------------------------------------------------------------ 结果
if {$errors == 0} {
    puts "==== BOARD JTAG PSRAM VERIFY ALL PASS ===="
} else {
    puts "==== BOARD JTAG PSRAM VERIFY FAIL: $errors ===="
}
exit [expr {$errors == 0 ? 0 : 1}]
