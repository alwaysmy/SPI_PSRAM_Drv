#=================================================================================================
# psram_usb3ip_fast80_cdc.tcl —— 逐点 CDC + PSRAM 源同步时序约束（USB3 125MHz <-> PSRAM 域）
# 由 build_psram_usb3ip_fast80.tcl / build_psram_usb3ip_exp.tcl 于 implementation 阶段加载
#=================================================================================================

set clk_usb   [get_clocks -quiet clkout0]
set clk_psram [get_clocks -quiet -of_objects [get_pins -hier -quiet -filter {NAME =~ *u_psram_mmcm/CLKOUT0}]]
set clk_rx    [get_clocks -quiet -of_objects [get_pins -hier -quiet -filter {NAME =~ *u_psram_mmcm/CLKOUT1}]]

if {[llength $clk_usb] != 1 || [llength $clk_psram] != 1} {
    puts "ERROR: fast80 CDC clocks missing: usb=[llength $clk_usb] psram=[llength $clk_psram]"
    return -code error "fast80 CDC clocks missing"
}

set psram_per [get_property PERIOD $clk_psram]
set cdc_dly   [expr {$psram_per < 6.0 ? ($psram_per * 0.95) : 6.000}]
puts [format "INFO: fast80 CDC psram_per=%.3f ns -> datapath_only=%.3f ns (clk_rx=%d)" $psram_per $cdc_dly [llength $clk_rx]]

# 1. 写异步 FIFO (usb_clk -> psram_clk) Gray 指针与分布式 RAM (leaf CLK)
set wf_w2r     [get_pins -hier -quiet -filter {NAME =~ *u_wr_fifo/wr_gray_r1_reg[*]/D}]
set wf_r2w     [get_pins -hier -quiet -filter {NAME =~ *u_wr_fifo/rd_gray_w1_reg[*]/D}]
set wf_ram_clk [get_pins -hier -quiet -filter {NAME =~ *u_wr_fifo/mem_reg*/*/CLK && IS_LEAF}]
if {[llength $wf_w2r] == 0 || [llength $wf_r2w] == 0 || [llength $wf_ram_clk] == 0} {
    puts "ERROR: u_wr_fifo CDC pins unmatched: w2r=[llength $wf_w2r] r2w=[llength $wf_r2w] ram=[llength $wf_ram_clk]"
    return -code error "u_wr_fifo CDC pins unmatched"
}
set_max_delay -datapath_only $cdc_dly -from $clk_usb   -to $wf_w2r
set_max_delay -datapath_only $cdc_dly -from $clk_psram -to $wf_r2w
set_max_delay -datapath_only $cdc_dly -from $wf_ram_clk -to $clk_psram

# 2. 读异步 FIFO (psram_clk -> usb_clk) Gray 指针与分布式 RAM (leaf CLK)
set rf_w2r     [get_pins -hier -quiet -filter {NAME =~ *u_rd_fifo/wr_gray_r1_reg[*]/D}]
set rf_r2w     [get_pins -hier -quiet -filter {NAME =~ *u_rd_fifo/rd_gray_w1_reg[*]/D}]
set rf_ram_clk [get_pins -hier -quiet -filter {NAME =~ *u_rd_fifo/mem_reg*/*/CLK && IS_LEAF}]
if {[llength $rf_w2r] == 0 || [llength $rf_r2w] == 0 || [llength $rf_ram_clk] == 0} {
    puts "ERROR: u_rd_fifo CDC pins unmatched: w2r=[llength $rf_w2r] r2w=[llength $rf_r2w] ram=[llength $rf_ram_clk]"
    return -code error "u_rd_fifo CDC pins unmatched"
}
set_max_delay -datapath_only $cdc_dly -from $clk_psram -to $rf_w2r
set_max_delay -datapath_only $cdc_dly -from $clk_usb   -to $rf_r2w
set_max_delay -datapath_only $cdc_dly -from $rf_ram_clk -to $clk_usb
puts "INFO: CDC pins matched: wf_w2r=[llength $wf_w2r] wf_r2w=[llength $wf_r2w] wf_ram=[llength $wf_ram_clk] rf_w2r=[llength $rf_w2r] rf_r2w=[llength $rf_r2w] rf_ram=[llength $rf_ram_clk]"

# 3. 2FF 会话与复位协同同步器（usb_clk -> psram_clk，必须命中）
foreach pat {
    *w_open_sync_reg[0]/D
    *r_open_sync_reg[0]/D
    *usb_alive_sync_reg[0]/D
} {
    set p [get_pins -hier -quiet -filter "NAME =~ $pat"]
    if {[llength $p] == 0} {
        puts "ERROR: required usb->psram sync pin missing: $pat"
        return -code error "missing CDC sync pin $pat"
    }
    set_false_path -from $clk_usb -to $p
}

# 4. 2FF 协同与准静态状态同步器（psram_clk -> usb_clk）
foreach pat {
    *use_bridge_usb_sync_reg[0]/D
    *psram_alive_sync_reg[0]/D
    *r_open_ack_sync_reg[0]/D
} {
    set p [get_pins -hier -quiet -filter "NAME =~ $pat"]
    if {[llength $p] == 0} {
        puts "ERROR: required psram->usb sync pin missing: $pat"
        return -code error "missing CDC sync pin $pat"
    }
    set_false_path -from $clk_psram -to $p
}

foreach pat {
    *tst_s1_reg[*]/D
    *dbg_s1_reg[*]/D
    *flg_s1_reg[*]/D
    *id0_s1_reg[*]/D
    *id1_s1_reg[*]/D
    *wocc_nz_s1_reg/D
    *wstat_s1_reg[*]/D
    *wptr_s1_reg[*]/D
    *cal_len_s1_reg[*]/D
    *cal_ctr_s1_reg[*]/D
    *cal_stat_s1_reg[*]/D
} {
    set p [get_pins -hier -quiet -filter "NAME =~ $pat"]
    if {[llength $p] > 0} { set_false_path -from $clk_psram -to $p }
}

# 5. PSRAM 源同步 SCLK 生成时钟与外部 I/O 约束
# 注意：din_r (psram_rx_clk) -> rx_shift (psram_clk) 保持同步静态时序分析，严禁 set_false_path！
set oddr_c [get_pins -hier -quiet -filter {NAME =~ *u_oddr_sclk/C}]
if {[llength $oddr_c] == 1} {
    create_generated_clock -name psram_sclk_out -source $oddr_c -divide_by 1 -invert [get_ports psram_sclk]
    # ESP-PSRAM64H: tSP >= 1.5 ns, tHD >= 1.5 ns（含板级裕量）
    set_output_delay -clock psram_sclk_out -max  1.500 [get_ports {psram_csn psram_io[*]}]
    set_output_delay -clock psram_sclk_out -min -1.500 [get_ports {psram_csn psram_io[*]}]
    # ESP-PSRAM64H: tAC <= 5.5 ns, tOH >= 1.0 ns；131.25MHz 往返延时 > 1 拍（ODDR+OBUF+tAC+IBUF ~10ns），
    # psram_phy_ddr 架构在下一拍 RX 沿采样（1 周期往返流水），故对 SCLK->RX_CLK 设 setup=2/hold=1 多周期约束
    set_input_delay  -clock psram_sclk_out -max  5.500 [get_ports {psram_io[*]}]
    set_input_delay  -clock psram_sclk_out -min  1.000 [get_ports {psram_io[*]}]
    if {[llength $clk_rx] == 1} {
        set_multicycle_path -setup 2 -from [get_clocks psram_sclk_out] -to $clk_rx
        set_multicycle_path -hold  1 -from [get_clocks psram_sclk_out] -to $clk_rx
    }
    puts "INFO: Applied psram_sclk_out generated clock + ESP-PSRAM64H I/O timing constraints"
}

