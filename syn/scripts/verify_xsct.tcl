# verify_xsct.tcl —— XSCT jtag_axi_master 板级 PSRAM 读写验证
connect
puts "targets:"
foreach t [targets] { puts "TGT: $t" }
# 选第一个 AMD/Xilinx FPGA 目标
# xc7a35t 是 targets 列表第 1 项（idx 1）
target 1
puts "SEL: target 1"

jtag_axi_master connect
puts "jtag_axi_master connected"

proc chk {addr datalist} {
    jtag_axi_master wr $addr $datalist
    set rd [jtag_axi_master rd $addr [llength $datalist]]
    # rd 返回格式：地址 对 值 列表
    set i 0; set errors 0
    foreach {a v} $rd {
        set e [lindex $datalist $i]
        if {[string toupper $v] ne [string toupper $e]} {
            puts "MISMATCH @0x[format %X $a]: got $v exp $e"
            incr errors
        }
        incr i
    }
    return $errors
}

puts "---- T1: walk x8 ----"
set e 0
for {set i 0} {$i < 8} {incr i} {
    set w [format 0x%X [expr {0xA5000000 + $i*0x01010101}]]
    set a [format 0x%X $i]
    jtag_axi_master wr $a [list $w]
    set rd [jtag_axi_master rd $a 1]
    # 解析 {addr val}
    set v [lindex $rd 1]
    if {[string toupper $v] ne [string toupper $w]} { puts "T1 FAIL @$a got $v exp $w"; incr e }
}
if {$e == 0} { puts "T1 PASS" }

puts "---- T2: burst 8 words ----"
set dat {}
for {set i 0} {$i < 8} {incr i} { lappend dat [format 0x%08X [expr {0x11000000 + $i*0x11111111}]] }
set e2 [chk 0x100 $dat]
if {$e2 == 0} { puts "T2 PASS (8-word burst)" }

puts "==== XSCT VERIFY DONE (T1 fail=$e, T2 fail=$e2) ===="
