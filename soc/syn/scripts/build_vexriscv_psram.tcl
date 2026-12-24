#=================================================================================================
# build_vexriscv_psram.tcl —— xc7a35tcsg325-2 VexRiscv RV32IMAC (100MHz) + PSRAM (131.25MHz) 构建
# 用法：vivado -mode batch -nojournal -nolog -source soc/syn/scripts/build_vexriscv_psram.tcl
#=================================================================================================
if {$argc >= 1} { set PART [lindex $argv 0] } else { set PART "xc7a35tcsg325-2" }
set PRJ_DIR  [file normalize [file join [file dirname [info script]] .. .. ..]]
set PRJ_PATH "$PRJ_DIR/build/vexriscv_psram_prj"
set RPT_DIR  "$PRJ_DIR/build/vexriscv_psram_reports"
file mkdir $RPT_DIR
puts "PART = $PART  PRJ = $PRJ_PATH"

create_project vexriscv_psram_prj $PRJ_PATH -part $PART -force

set rtl_srcs [list \
  "$PRJ_DIR/rtl/common/async_fifo.v" \
  "$PRJ_DIR/rtl/core/psram_ctrl_core.v" \
  "$PRJ_DIR/rtl/phy/qspi_io_ddr.v" \
  "$PRJ_DIR/rtl/phy/psram_phy_ddr.v" \
  "$PRJ_DIR/SPI_PSRAM_AXI4/psram_axi4_to_native.v" \
  "$PRJ_DIR/SPI_PSRAM_AXI4/psram_native_cdc.v" \
  "$PRJ_DIR/soc/rtl/cpu/VexiiRiscvLinux32Axi4.v" \
  "$PRJ_DIR/soc/rtl/periph/simple_uart_tx.v" \
  "$PRJ_DIR/soc/rtl/periph/simple_uart_rx.v" \
  "$PRJ_DIR/soc/rtl/periph/simple_uart_stream.v" \
  "$PRJ_DIR/soc/rtl/periph/axi4_bootrom.v" \
  "$PRJ_DIR/soc/rtl/periph/axi4_clint.v" \
  "$PRJ_DIR/soc/rtl/periph/axi4_plic.v" \
  "$PRJ_DIR/soc/rtl/periph/axi4_uart16550.v" \
  "$PRJ_DIR/soc/rtl/periph/axi4_mmio_regs.v" \
  "$PRJ_DIR/soc/rtl/periph/axi4_psram_dma.v" \
  "$PRJ_DIR/soc/rtl/bus/axi4_io_demux.v" \
  "$PRJ_DIR/soc/rtl/bus/axi4_l2_wb_cache.v" \
  "$PRJ_DIR/soc/rtl/bus/axi4_psram_arb.v" \
  "$PRJ_DIR/soc/rtl/bus/rv_axi4_xbar.v" \
  "$PRJ_DIR/soc/rtl/vexriscv_psram_board_top.v" \
]

add_files -norecurse -fileset [get_filesets sources_1] $rtl_srcs

# 添加 ROM hex 初始化数据文件，保证 $readmemh 在综合阶段自动命中
set mem_files [list \
  "$PRJ_DIR/soc/fw/build/bootrom.hex" \
]
add_files -norecurse -fileset [get_filesets sources_1] $mem_files
foreach mf $mem_files {
    set_property FILE_TYPE {Memory Initialization Files} [get_files $mf]
}

add_files -fileset [get_filesets constrs_1] -norecurse [file normalize "$PRJ_DIR/soc/syn/xdc/vexriscv_psram_board.xdc"]
set cdc_tcl [file normalize "$PRJ_DIR/soc/syn/xdc/vexriscv_psram_cdc.tcl"]
add_files -fileset [get_filesets constrs_1] -norecurse $cdc_tcl
set_property USED_IN_SYNTHESIS false [get_files $cdc_tcl]
set_property USED_IN_IMPLEMENTATION true [get_files $cdc_tcl]

set_property top vexriscv_psram_board_top [current_fileset]
update_compile_order -fileset sources_1

launch_runs synth_1 -jobs 8
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    puts "SYNTH_FAILED"
    exit 1
}

set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
set_property STEPS.WRITE_BITSTREAM.ARGS.BIN_FILE true [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    puts "IMPL_FAILED"
    exit 1
}

open_run impl_1
report_timing_summary -file "$RPT_DIR/timing_summary.rpt"
report_utilization -hierarchical -file "$RPT_DIR/util_hier.rpt"
report_cdc -file "$RPT_DIR/cdc.rpt"
report_drc -file "$RPT_DIR/drc.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
puts "VEXRISCV_SOC_BUILD_OK WNS=$wns WHS=$whs"
exit 0
