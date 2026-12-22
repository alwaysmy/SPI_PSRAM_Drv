#=================================================================================================
# vexriscv_psram_cdc.tcl —— soc_clk (100 MHz) <-> psram_clk (131.25 MHz) 逐点 CDC + PSRAM I/O 约束
#=================================================================================================

set clk_soc   [get_clocks -quiet -of_objects [get_pins -hier -quiet -filter {NAME =~ *u_soc_pll/CLKOUT0}]]
set clk_psram [get_clocks -quiet -of_objects [get_pins -hier -quiet -filter {NAME =~ *u_psram_mmcm/CLKOUT0}]]
set clk_rx    [get_clocks -quiet -of_objects [get_pins -hier -quiet -filter {NAME =~ *u_psram_mmcm/CLKOUT1}]]

if {[llength $clk_soc] != 1 || [llength $clk_psram] != 1} {
    puts "ERROR: SoC CDC clocks missing: soc=[llength $clk_soc] psram=[llength $clk_psram]"
    return -code error "SoC CDC clocks missing"
}

set psram_per [get_property PERIOD $clk_psram]
set cdc_dly   [expr {$psram_per < 7.5 ? ($psram_per * 0.95) : 7.500}]
puts [format "INFO: SoC CDC soc=%s psram=%.3f ns -> datapath_only=%.3f ns (clk_rx=%d)" [get_property PERIOD $clk_soc] $psram_per $cdc_dly [llength $clk_rx]]

# 1. psram_native_cdc 4 路 async_fifo (soc->ram: u_cmd_fifo, u_wdata_fifo; ram->soc: u_rdata_fifo, u_wcpl_fifo)
foreach fifo {u_cmd_fifo u_wdata_fifo} {
    set w2r [get_pins -hier -quiet -filter "NAME =~ *u_native_cdc/$fifo/wr_gray_r1_reg[*]/D"]
    set r2w [get_pins -hier -quiet -filter "NAME =~ *u_native_cdc/$fifo/rd_gray_w1_reg[*]/D"]
    set ram [get_pins -hier -quiet -filter "NAME =~ *u_native_cdc/$fifo/mem_reg*/*/CLK && IS_LEAF"]
    if {[llength $ram] == 0} {
        set ram [get_cells -hier -quiet -filter "NAME =~ *u_native_cdc/$fifo/* && IS_SEQUENTIAL && NAME !~ *gray* && NAME !~ *bin*"]
    }
    if {[llength $w2r] == 0 || [llength $r2w] == 0} {
        puts "ERROR: $fifo CDC gray pins unmatched: w2r=[llength $w2r] r2w=[llength $r2w]"
        return -code error "$fifo CDC gray pins unmatched"
    }
    set_max_delay -datapath_only $cdc_dly -from $clk_soc   -to $w2r
    set_max_delay -datapath_only $cdc_dly -from $clk_psram -to $r2w
    if {[llength $ram] > 0} {
        set_max_delay -datapath_only $cdc_dly -from $ram   -to $clk_psram
    }
    puts "INFO: $fifo CDC constrained: w2r=[llength $w2r] r2w=[llength $r2w] ram=[llength $ram]"
}

foreach fifo {u_rdata_fifo u_wcpl_fifo} {
    set w2r [get_pins -hier -quiet -filter "NAME =~ *u_native_cdc/$fifo/wr_gray_r1_reg[*]/D"]
    set r2w [get_pins -hier -quiet -filter "NAME =~ *u_native_cdc/$fifo/rd_gray_w1_reg[*]/D"]
    set ram [get_pins -hier -quiet -filter "NAME =~ *u_native_cdc/$fifo/mem_reg*/*/CLK && IS_LEAF"]
    if {[llength $ram] == 0} {
        set ram [get_cells -hier -quiet -filter "NAME =~ *u_native_cdc/$fifo/* && IS_SEQUENTIAL && NAME !~ *gray* && NAME !~ *bin*"]
    }
    if {[llength $w2r] == 0 || [llength $r2w] == 0} {
        puts "ERROR: $fifo CDC gray pins unmatched: w2r=[llength $w2r] r2w=[llength $r2w]"
        return -code error "$fifo CDC gray pins unmatched"
    }
    set_max_delay -datapath_only $cdc_dly -from $clk_psram -to $w2r
    set_max_delay -datapath_only $cdc_dly -from $clk_soc   -to $r2w
    if {[llength $ram] > 0} {
        set_max_delay -datapath_only $cdc_dly -from $ram   -to $clk_soc
    }
    puts "INFO: $fifo CDC constrained: w2r=[llength $w2r] r2w=[llength $r2w] ram=[llength $ram]"
}

# 2. 准静态状态 2-FF 同步器 (psram_clk -> soc_clk)
foreach pat {
    *u_native_cdc/init_done_s1_reg/D
    *u_mmio/cal_pass_s1_reg/D
    *u_mmio/dbg_info_s1_reg[*]/D
    *boot_fail_s1_reg/D
} {
    set p [get_pins -hier -quiet -filter "NAME =~ $pat"]
    if {[llength $p] > 0} { set_false_path -from $clk_psram -to $p }
}

# 3. PSRAM 源同步 SCLK 生成时钟与 ESP-PSRAM64H I/O 时序约束
set oddr_c [get_pins -hier -quiet -filter {NAME =~ *u_oddr_sclk/C}]
if {[llength $oddr_c] == 1} {
    create_generated_clock -name psram_sclk_out -source $oddr_c -divide_by 1 -invert [get_ports psram_sclk]
    set_output_delay -clock psram_sclk_out -max  1.500 [get_ports {psram_csn psram_io[*]}]
    set_output_delay -clock psram_sclk_out -min -1.500 [get_ports {psram_csn psram_io[*]}]
    set_input_delay  -clock psram_sclk_out -max  5.500 [get_ports {psram_io[*]}]
    set_input_delay  -clock psram_sclk_out -min  1.000 [get_ports {psram_io[*]}]
    if {[llength $clk_rx] == 1} {
        set_multicycle_path -setup 2 -from [get_clocks psram_sclk_out] -to $clk_rx
        set_multicycle_path -hold  1 -from [get_clocks psram_sclk_out] -to $clk_rx
    }
    puts "INFO: Applied psram_sclk_out generated clock + ESP-PSRAM64H I/O timing constraints"
}

# 4. Xilinx BSCANE2 JTAG Debug 时钟域约束（jtag_clk <-> soc_clk 异步）
set bscan_tck [get_pins -hier -quiet -filter {NAME =~ *u_bscan/TCK}]
if {[llength $bscan_tck] == 1} {
    create_clock -name jtag_tck -period 100.000 $bscan_tck
    set clk_jtag [get_clocks -quiet jtag_tck]
    set_clock_groups -asynchronous -group $clk_jtag -group [list $clk_soc $clk_psram]
    puts "INFO: Applied BSCANE2 jtag_tck (10 MHz) asynchronous clock group"
}
