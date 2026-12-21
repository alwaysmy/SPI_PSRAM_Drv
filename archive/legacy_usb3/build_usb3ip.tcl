#=================================================================================================
# build_usb3ip.tcl —— dide USB3 IP + PSRAM 工程模式构建（Vivado 2023.1, xc7a35tcsg325-2）
# 文件清单来源：原工程 usb3_demo.vivado.toml（filelists + sources），DEBUG_ENABLE=0 省略 debug/
#=================================================================================================
if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
set PRJ_DIR  [file normalize [file join [file dirname [info script]] .. ..]]
set PRJ_PATH "$PRJ_DIR/build/usb3ip_prj"
set OUT_DIR  "$PRJ_DIR/build"
puts "PART = $PART  PRJ = $PRJ_PATH"

create_project usb3ip_prj $PRJ_PATH -part $PART -force

#------------------------------------------------------------------ 源文件
set IP $PRJ_DIR/rtl/usb3_ip
set srcs [list \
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
  "$PRJ_DIR/rtl/core/psram_ctrl_core.v" \
  "$PRJ_DIR/rtl/phy/qspi_engine_ef.v" \
  "$PRJ_DIR/rtl/phy/qspi_io.v" \
  "$PRJ_DIR/rtl/phy/psram_phy_ef.v" \
  "$PRJ_DIR/SPI_PSRAM_NativePort/psram_native_wrap.v" \
  "$PRJ_DIR/rtl/usb/psram_usb_bridge.v" \
  "$PRJ_DIR/rtl/intf/psram_usb3ip_top.v" \
]
# 原工程 systemverilog 目录（.v 含 SV 语法如 .name 隐式端口连接）
set sv_dirs [list "$IP/core" "$IP/app"]
foreach f $srcs {
    set is_sv 0
    foreach d $sv_dirs {
        if {[string first [file normalize $d] [file normalize $f]] >= 0} { set is_sv 1 }
    }
    if {$is_sv} {
        add_files -fileset [get_filesets sources_1] -norecurse $f
        set_property FILE_TYPE {SystemVerilog} [get_files $f]
    } else {
        add_files -norecurse -fileset [get_filesets sources_1] $f
    }
}

# include 目录
set_property include_dirs [list \
  "$IP/core/common/include" \
  "$IP/core/gen1/include" \
] [current_fileset]

#------------------------------------------------------------------ XDC
add_files -fileset [get_filesets constrs_1] -norecurse [file normalize "$PRJ_DIR/syn/xdc/psram_usb3ip.xdc"]

set_property top psram_usb3ip_top [current_fileset]
update_compile_order -fileset sources_1

#------------------------------------------------------------------ 构建
launch_runs synth_1 -jobs 8
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    puts "SYNTH_FAILED"
    exit 1
}
set_property STEPS.WRITE_BITSTREAM.ARGS.BIN_FILE true [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    puts "IMPL_FAILED"
    exit 1
}

open_run impl_1
set WNS [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1]]
puts "WNS = $WNS"
if {$WNS < 0} { puts "TIMING_FAILED"; exit 1 }
puts "BUILD_OK: [file join $PRJ_PATH usb3ip_prj.runs impl_1 psram_usb3ip_top.bit]"
