#=================================================================================================
# build_psram_usb3ip_exp.tcl —— 参数化高速/开关验证 Vivado 构建脚本
# 用法：vivado -mode batch -source syn/scripts/build_psram_usb3ip_exp.tcl \
#        -tclargs <TAG> <PSRAM_CLK_MHZ> <MMCM_MULT_F> <MMCM_DIV_F> <RX_EXTRA_CYC> <EN_ST> <EN_DBG>
#=================================================================================================
set TAG           [lindex $argv 0]
set PSRAM_CLK_MHZ [lindex $argv 1]
set MMCM_MULT_F   [expr {int([lindex $argv 2])}]
set MMCM_DIV_F    [expr {int([lindex $argv 3])}]
set RX_EXTRA_CYC  [lindex $argv 4]
set EN_ST         [lindex $argv 5]
set EN_DBG        [lindex $argv 6]
set USE_DDR_PHY      [expr {$argc > 7 ? [lindex $argv 7] : 1}]
set RX_CLK_PHASE     [expr {$argc > 8 ? int([lindex $argv 8]) : 135}]
set MMCM_RX_DIV      [expr {$argc > 9 ? [lindex $argv 9] : 0}]
set PSRAM_CLK_HZ     [expr {$argc > 10 ? [lindex $argv 10] : 0}]
set ENABLE_PHASE_CAL [expr {$argc > 11 ? [lindex $argv 11] : 1}]
set PART             "xc7a35tcsg325-2"

set PRJ_DIR  [file normalize [file join [file dirname [info script]] .. ..]]
set PRJ_PATH "$PRJ_DIR/build/exp_${TAG}_prj"
set RPT_DIR  "$PRJ_DIR/build/exp_${TAG}_reports"
file mkdir $RPT_DIR
puts "EXP TAG=$TAG CLK=$PSRAM_CLK_MHZ HZ=$PSRAM_CLK_HZ MULT=$MMCM_MULT_F DIV=$MMCM_DIV_F RX_EXTRA=$RX_EXTRA_CYC EN_ST=$EN_ST EN_DBG=$EN_DBG DDR=$USE_DDR_PHY RX_PH=$RX_CLK_PHASE CAL=$ENABLE_PHASE_CAL"

create_project "exp_${TAG}_prj" $PRJ_PATH -part $PART -force

set IP $PRJ_DIR/rtl/usb3_ip
set usb3_sv_srcs [list \
  "$IP/core/common/crc/usb3_crc_cw.v" \
  "$IP/core/common/crc/usb3_crc_hp.v" \
  "$IP/core/common/crc/usb3_crc_dpp32_rx.v" \
  "$IP/core/common/crc/usb3_crc_dpp32_tx.v" \
  "$IP/core/common/crc/usb3_crc_dpp24.v" \
  "$IP/core/common/crc/usb3_crc_dpp16.v" \
  "$IP/core/common/crc/usb3_crc_dpp8.v" \
  "$IP/core/common/link/usb3_link_hp_queue.v" \
  "$IP/core/common/link/usb3_link_lcmd_queue.v" \
  "$IP/core/common/buffer/usb3_in_bank.v" \
  "$IP/core/common/buffer/usb3_in_buf.v" \
  "$IP/core/common/buffer/usb3_out_buf.v" \
  "$IP/core/common/protocol/usb3_ep0.v" \
  "$IP/core/common/protocol/usb3_out_seq.sv" \
  "$IP/core/common/protocol/usb3_protocol.sv" \
  "$IP/core/common/usb3_lfps_trace.v" \
  "$IP/core/common/usb3_controller.sv" \
  "$IP/core/gen1/usb3_g1_lfsr.v" \
  "$IP/core/gen1/usb3_g1_scramble.v" \
  "$IP/core/gen1/usb3_g1_descramble.v" \
  "$IP/core/gen1/usb3_g1_pipe.v" \
  "$IP/core/gen1/usb3_g1_ltssm.v" \
  "$IP/core/gen1/usb3_g1_link.v" \
  "$IP/app/usb3_app_ctrl_xfer.v" \
  "$IP/app/usb3_app_ep_in.sv" \
  "$IP/app/usb3_app_ep_out.sv" \
  "$IP/app/usb3_app.sv" \
  "$IP/core/usb3_pipe_device.sv" \
  "$IP/phy/gtp/wizard/usb3_gtp.v" \
  "$IP/phy/gtp/wizard/usb3_gtp_gt.v" \
  "$IP/phy/gtp/wizard/usb3_gtp_multi_gt.v" \
  "$IP/phy/gtp/wizard/usb3_gtp_init.v" \
  "$IP/phy/gtp/wizard/reset/usb3_gtp_gtrxreset_seq.v" \
  "$IP/phy/gtp/wizard/reset/usb3_gtp_rx_startup_fsm.v" \
  "$IP/phy/gtp/wizard/reset/usb3_gtp_rxpmarst_seq.v" \
  "$IP/phy/gtp/wizard/reset/usb3_gtp_rxrate_seq.v" \
  "$IP/phy/gtp/wizard/reset/usb3_gtp_sync_block.v" \
  "$IP/phy/gtp/wizard/reset/usb3_gtp_tx_startup_fsm.v" \
  "$IP/phy/gtp/wizard/support/usb3_gtp_clock_module.v" \
  "$IP/phy/gtp/wizard/support/usb3_gtp_cpll_railing.v" \
  "$IP/phy/gtp/wizard/support/usb3_gtp_common.v" \
  "$IP/phy/gtp/wizard/support/usb3_gtp_common_reset.v" \
  "$IP/phy/gtp/wizard/support/usb3_gtp_gt_usrclk_source.v" \
  "$IP/phy/gtp/wizard/support/usb3_gtp_support.v" \
  "$IP/phy/common/usb3_lfps_envelope.sv" \
  "$IP/phy/gen1/usb3_g1_rx_bridge.sv" \
  "$IP/phy/gtp/usb3_gtp_phy.sv" \
  "$IP/phy/gtp/usb3_gtp_phy_ctrl.sv" \
  "$IP/usb3_device.sv" \
]

set psram_v_srcs [list \
  "$PRJ_DIR/rtl/common/async_fifo.v" \
  "$PRJ_DIR/rtl/core/psram_ctrl_core.v" \
  "$PRJ_DIR/rtl/phy/qspi_io.v" \
  "$PRJ_DIR/rtl/phy/psram_phy_stream.v" \
  "$PRJ_DIR/rtl/phy/qspi_io_ddr.v" \
  "$PRJ_DIR/rtl/phy/psram_phy_ddr.v" \
  "$PRJ_DIR/SPI_PSRAM_NativePort/psram_native_wrap.v" \
  "$PRJ_DIR/rtl/usb/psram_usb_bridge.v" \
  "$PRJ_DIR/rtl/intf/psram_usb3ip_fast80_top.v" \
]

foreach f $usb3_sv_srcs {
    add_files -norecurse -fileset [get_filesets sources_1] $f
    set_property FILE_TYPE {SystemVerilog} [get_files $f]
}
add_files -norecurse -fileset [get_filesets sources_1] $psram_v_srcs

set_property include_dirs [list \
  "$IP/core/common/include" \
  "$IP/core/gen1/include" \
] [current_fileset]

add_files -fileset [get_filesets constrs_1] -norecurse [file normalize "$PRJ_DIR/syn/xdc/psram_usb3ip.xdc"]
set cdc_base_tcl [file normalize "$PRJ_DIR/syn/xdc/psram_usb3ip_cdc.tcl"]
set cdc_tcl      [file normalize "$PRJ_DIR/syn/xdc/psram_usb3ip_fast80_cdc.tcl"]
add_files -fileset [get_filesets constrs_1] -norecurse [list $cdc_base_tcl $cdc_tcl]
set_property USED_IN_SYNTHESIS false [get_files [list $cdc_base_tcl $cdc_tcl]]
set_property USED_IN_IMPLEMENTATION true [get_files [list $cdc_base_tcl $cdc_tcl]]

set_property top psram_usb3ip_fast80_top [current_fileset]
set_property generic [list \
  "PSRAM_CLK_MHZ=$PSRAM_CLK_MHZ" \
  "PSRAM_CLK_HZ=$PSRAM_CLK_HZ" \
  "MMCM_MULT_F=$MMCM_MULT_F" \
  "MMCM_DIV_F=$MMCM_DIV_F" \
  "RX_EXTRA_CYC=$RX_EXTRA_CYC" \
  "ENABLE_SELFTEST=$EN_ST" \
  "ENABLE_DEBUG_STATS=$EN_DBG" \
  "USE_DDR_PHY=$USE_DDR_PHY" \
  "RX_CLK_PHASE=$RX_CLK_PHASE" \
  "MMCM_RX_DIV=$MMCM_RX_DIV" \
  "ENABLE_PHASE_CAL=$ENABLE_PHASE_CAL" \
] [current_fileset]
update_compile_order -fileset sources_1

launch_runs synth_1 -jobs 8
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    puts "SYNTH_FAILED"
    exit 1
}

set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.WRITE_BITSTREAM.ARGS.BIN_FILE false [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    puts "IMPL_FAILED"
    exit 1
}

open_run impl_1
report_timing_summary -file "$RPT_DIR/timing_summary.rpt"
report_utilization -file "$RPT_DIR/utilization.rpt"
report_utilization -hierarchical -file "$RPT_DIR/utilization_hier.rpt"
report_drc -file "$RPT_DIR/drc.rpt"
report_cdc -file "$RPT_DIR/cdc.rpt"

set WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set WHS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
set drc_errs [llength [get_drc_violations -quiet -filter {SEVERITY == "Error"}]]
puts "EXP_RESULT TAG=$TAG WNS=$WNS WHS=$WHS DRC_ERR=$drc_errs BIT=[file join $PRJ_PATH exp_${TAG}_prj.runs impl_1 psram_usb3ip_fast80_top.bit]"

if {$WNS < 0.0 || $WHS < 0.0 || $drc_errs > 0} {
    puts "BUILD_GATE_FAIL: TAG=$TAG WNS=$WNS WHS=$WHS DRC_ERR=$drc_errs"
    exit 1
}
