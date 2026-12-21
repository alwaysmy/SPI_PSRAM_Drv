#=================================================================================================
# psram_usb3ip_cdc.tcl —— 经审查的 A7 GTP USB3 逐点 CDC 例外（源自 usb3_demo_checks_a35t.tcl）
# 仅约束 2FF 同步器第一级 D/CLR/PRE 与 rx_bridge Gray 指针/分布式 RAM，禁止全局 clock_groups。
#=================================================================================================

proc usb_fp {clk pat} {
    set p [get_pins -hier -quiet -filter "NAME =~ $pat"]
    if {[llength $p] != 1} {
        puts "WARNING: USB_CDC_PIN '$pat' count=[llength $p] (expected 1)"
        return
    }
    set_false_path -from [get_clocks $clk] -to $p
}

proc usb_fp_n {clk pat n} {
    set p [get_pins -hier -quiet -filter "NAME =~ $pat"]
    if {[llength $p] != $n} {
        puts "WARNING: USB_CDC_PIN '$pat' count=[llength $p] (expected $n)"
        return
    }
    set_false_path -from [get_clocks $clk] -to $p
}

usb_fp sys_clk */gt_rst_sync_reg[0]/D
usb_fp sys_clk */pipe_rst_sync_reg[0]/CLR
usb_fp sys_clk */dev_rst_n_sync_reg[0]/CLR
usb_fp clkout0 */gt0_rxresetfsm_i/sync_data_valid/data_sync_reg1/D
usb_fp clkout0 */gt0_rxresetfsm_i/sync_RXRESETDONE/data_sync_reg1/D
usb_fp clkout0 */gt0_txresetfsm_i/sync_TXRESETDONE/data_sync_reg1/D
usb_fp clkout0 */rxdone_sys_reg[0]/D
usb_fp clkout0 */txdone_sys_reg[0]/D
usb_fp clkout0 */pd_tog_s1_reg/D

usb_fp_n rxpll_clk0 */gt0_rxresetfsm_i/sync_RXRESETDONE/data_sync_reg1/D 1
usb_fp_n rxpll_clk0 */rxdone_sys_reg[0]/D 1
usb_fp_n rxpll_clk0 *u_phy/rxdone_pipe_reg[0]/D 1
usb_fp_n rxpll_clk0 *u_phy/phys_tog_p_reg[0]/D 1
usb_fp_n rxpll_clk0 *u_phy/rxb_ovf_p_reg[0]/D 1
usb_fp_n clkout0    *u_phy/rxpol_rx_reg[0]/D 1
usb_fp_n clkout0    *u_phy/comma_en_rx_reg[0]/D 1

set rxst_dst [get_pins -hier -quiet -filter {NAME =~ *u_phy/gt_rxstatus_p_reg[*]/D}]
if {[llength $rxst_dst] == 3} {
    set_max_delay -datapath_only 8.000 -from [get_clocks rxpll_clk0] -to $rxst_dst
}

usb_fp_n rxpll_clk0 */gt0_rxsyncdone_s_reg[0]/D 1
usb_fp_n rxpll_clk0 */gt0_rxdlysrstdone_s_reg[0]/D 1
usb_fp_n rxpll_clk0 */gt0_rxphaligndone_s_reg[0]/D 1
usb_fp_n rxpll_clk0 */gt0_rxresetdone_s_reg[0]/D 1
usb_fp_n sys_clk    */u_rx_bridge/wr_rst_sync_reg[*]/PRE 2
usb_fp_n sys_clk    */u_rx_bridge/rd_rst_sync_reg[*]/PRE 2
usb_fp_n rxpll_clk0 */u_rx_bridge/drop_s_reg[0]/D 1

set rxb_w2r [get_pins -hier -quiet -filter {NAME =~ */u_rx_bridge/wr_gray_r1_reg[*]/D}]
set rxb_r2w [get_pins -hier -quiet -filter {NAME =~ */u_rx_bridge/rd_gray_w1_reg[*]/D}]
if {[llength $rxb_w2r] == 6 && [llength $rxb_r2w] == 6} {
    set_max_delay -datapath_only 8.000 -from [get_clocks rxpll_clk0] -to $rxb_w2r
    set_max_delay -datapath_only 8.000 -from [get_clocks clkout0]    -to $rxb_r2w
}
set rxb_dst [get_pins -hier -quiet -filter {NAME =~ */u_rx_bridge/pipe_*_reg*/D}]
set rxb_sp  [all_fanin -flat -startpoints_only -to $rxb_dst]
set rxb_ram [get_cells -quiet -of_objects $rxb_sp -filter {PRIMITIVE_GROUP == DMEM}]
if {[llength $rxb_ram] > 0} {
    set_max_delay -datapath_only 8.000 -from $rxb_ram -to [get_clocks clkout0]
}
