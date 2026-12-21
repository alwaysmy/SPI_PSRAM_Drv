#=================================================================================================
# psram_usb3ip_fast80_cdc.tcl —— fast_80m 逐点 CDC 约束（USB3 125MHz <-> PSRAM 160MHz）
# 由 build_psram_usb3ip_fast80.tcl 与 psram_usb3ip_cdc.tcl 共同加载于 implementation 阶段
#=================================================================================================

set clk_usb   [get_clocks -quiet clkout0]
set clk_psram [get_clocks -quiet -of_objects [get_pins -hier -quiet -filter {NAME =~ *u_psram_mmcm/CLKOUT0}]]

if {[llength $clk_usb] == 1 && [llength $clk_psram] == 1} {
    set psram_per [get_property PERIOD $clk_psram]
    set cdc_dly   [expr {$psram_per < 6.0 ? ($psram_per * 0.95) : 6.000}]
    puts [format "INFO: fast80 CDC psram_per=%.3f ns -> datapath_only=%.3f ns" $psram_per $cdc_dly]

    # 1. 写异步 FIFO (usb_clk -> psram_clk) Gray 指针与分布式 RAM (leaf CLK)
    set wf_w2r [get_pins -hier -quiet -filter {NAME =~ *u_wr_fifo/wr_gray_r1_reg[*]/D}]
    set wf_r2w [get_pins -hier -quiet -filter {NAME =~ *u_wr_fifo/rd_gray_w1_reg[*]/D}]
    if {[llength $wf_w2r] > 0} { set_max_delay -datapath_only $cdc_dly -from $clk_usb   -to $wf_w2r }
    if {[llength $wf_r2w] > 0} { set_max_delay -datapath_only $cdc_dly -from $clk_psram -to $wf_r2w }
    set wf_ram_clk [get_pins -hier -quiet -filter {NAME =~ *u_wr_fifo/mem_reg*/*/CLK && IS_LEAF}]
    if {[llength $wf_ram_clk] > 0} { set_max_delay -datapath_only $cdc_dly -from $wf_ram_clk -to $clk_psram }

    # 2. 读异步 FIFO (psram_clk -> usb_clk) Gray 指针与分布式 RAM (leaf CLK)
    set rf_w2r [get_pins -hier -quiet -filter {NAME =~ *u_rd_fifo/wr_gray_r1_reg[*]/D}]
    set rf_r2w [get_pins -hier -quiet -filter {NAME =~ *u_rd_fifo/rd_gray_w1_reg[*]/D}]
    if {[llength $rf_w2r] > 0} { set_max_delay -datapath_only $cdc_dly -from $clk_psram -to $rf_w2r }
    if {[llength $rf_r2w] > 0} { set_max_delay -datapath_only $cdc_dly -from $clk_usb   -to $rf_r2w }
    set rf_ram_clk [get_pins -hier -quiet -filter {NAME =~ *u_rd_fifo/mem_reg*/*/CLK && IS_LEAF}]
    if {[llength $rf_ram_clk] > 0} { set_max_delay -datapath_only $cdc_dly -from $rf_ram_clk -to $clk_usb }
    puts "INFO: CDC pins matched: wf_w2r=[llength $wf_w2r] wf_r2w=[llength $wf_r2w] wf_ram=[llength $wf_ram_clk] rf_w2r=[llength $rf_w2r] rf_r2w=[llength $rf_r2w] rf_ram=[llength $rf_ram_clk]"

    # 3. 2FF 会话与准静态状态同步器第一级 D
    foreach pat {
        *w_open_sync_reg[0]/D
        *r_open_sync_reg[0]/D
    } {
        set p [get_pins -hier -quiet -filter "NAME =~ $pat"]
        if {[llength $p] > 0} { set_false_path -from $clk_usb -to $p }
    }

    foreach pat {
        *use_bridge_usb_sync_reg[0]/D
        *tst_s1_reg[*]/D
        *dbg_s1_reg[*]/D
        *flg_s1_reg[*]/D
        *id0_s1_reg[*]/D
        *id1_s1_reg[*]/D
        *wocc_nz_s1_reg/D
        *wstat_s1_reg[*]/D
        *wptr_s1_reg[*]/D
    } {
        set p [get_pins -hier -quiet -filter "NAME =~ $pat"]
        if {[llength $p] > 0} { set_false_path -from $clk_psram -to $p }
    }
} else {
    puts "WARNING: fast80 CDC clocks not found: usb=[llength $clk_usb] psram=[llength $clk_psram]"
}
