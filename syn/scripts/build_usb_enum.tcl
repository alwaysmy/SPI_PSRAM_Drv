# USB enumeration baseline project build, created 2026-09-07.
# Derived from vivado-ops/scripts/build_template.tcl archive/report flow
# and build_psram_prj.tcl project-mode EDF integration.
# Usage: vivado -mode batch -source syn/scripts/build_usb_enum.tcl
# No programming is performed. Existing output is archived, never deleted.

# ---------------- CONFIG ----------------
set TOP psram_usb_enum_top
set PART xc7a35tcsg325-2
set JOBS 4
set PROJECT_ROOT [file normalize [file join [file dirname [info script]] ../..]]
set BUILD_ROOT [file normalize [file join $PROJECT_ROOT build]]
set OUT_DIR [file join $BUILD_ROOT usb_enum_current]
set ARCHIVE_DIR [file join $BUILD_ROOT usb_enum_archive]
set SOURCE_PATHS [list rtl/intf/psram_usb_enum_top.v rtl/usb/xillyusb.v \
    rtl/usb/xillyusb_core.v rtl/usb/gtp_frontend.v syn/edf/xillyusb_core.edf]
set XDC_PATH syn/xdc/psram_top.xdc
# ----------------------------------------

set BUILD_TIMESTAMP [clock format [clock seconds] -format %Y%m%d_%H%M%S]
set SOURCE_FILES {}
foreach source_path $SOURCE_PATHS {
    set source_file [file normalize [file join $PROJECT_ROOT $source_path]]
    if {![file isfile $source_file]} { error "Missing source: $source_file" }
    lappend SOURCE_FILES $source_file
}
set XDC_FILE [file normalize [file join $PROJECT_ROOT $XDC_PATH]]
if {![file isfile $XDC_FILE]} { error "Missing constraints: $XDC_FILE" }

# Verify both move paths remain directly below this workspace's build folder.
if {[file normalize [file dirname $OUT_DIR]] ne $BUILD_ROOT ||
    [file normalize [file dirname $ARCHIVE_DIR]] ne $BUILD_ROOT} {
    error "Build/archive paths must stay inside $BUILD_ROOT"
}
if {[file exists $OUT_DIR]} {
    file mkdir $ARCHIVE_DIR
    set archive_destination [file join $ARCHIVE_DIR "build_$BUILD_TIMESTAMP"]
    while {[file exists $archive_destination]} { append archive_destination _ }
    if {[file normalize [file dirname $archive_destination]] ne [file normalize $ARCHIVE_DIR]} {
        error "Archive destination escaped archive folder"
    }
    file rename $OUT_DIR $archive_destination
    puts "ARCHIVED previous build -> $archive_destination"
}
file mkdir $OUT_DIR
set REPORT_DIR [file join $OUT_DIR reports]
set ARTIFACT_DIR [file join $OUT_DIR artifacts]
set SNAPSHOT_DIR [file join $OUT_DIR "inputs_$BUILD_TIMESTAMP"]
file mkdir $REPORT_DIR $ARTIFACT_DIR $SNAPSHOT_DIR
foreach input_file [concat $SOURCE_FILES [list $XDC_FILE [file normalize [info script]]]] {
    file copy $input_file [file join $SNAPSHOT_DIR [file tail $input_file]]
}
set manifest_channel [open [file join $REPORT_DIR "build_inputs_$BUILD_TIMESTAMP.txt"] w]
puts $manifest_channel "timestamp=$BUILD_TIMESTAMP\ntop=$TOP\npart=$PART\nvivado=[version -short]"
foreach input_file [concat $SOURCE_FILES [list $XDC_FILE]] { puts $manifest_channel $input_file }
close $manifest_channel

create_project usb_enum [file join $OUT_DIR project] -part $PART
add_files -norecurse -fileset sources_1 $SOURCE_FILES
add_files -norecurse -fileset constrs_1 $XDC_FILE
set_property top $TOP [get_filesets sources_1]
update_compile_order -fileset sources_1

launch_runs synth_1 -jobs $JOBS
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    error "SYNTH_FAILED: [get_property STATUS [get_runs synth_1]]"
}
launch_runs impl_1 -to_step route_design -jobs $JOBS
wait_on_run impl_1
set implementation_status [get_property STATUS [get_runs impl_1]]
if {![string match {*route_design Complete*} $implementation_status]} {
    error "IMPL_FAILED: $implementation_status"
}
open_run impl_1
report_timing_summary -file [file join $REPORT_DIR "timing_$BUILD_TIMESTAMP.rpt"]
report_utilization -hierarchical -file [file join $REPORT_DIR "utilization_$BUILD_TIMESTAMP.rpt"]
report_drc -file [file join $REPORT_DIR "drc_$BUILD_TIMESTAMP.rpt"]
set black_boxes [get_cells -quiet -hierarchical -filter {IS_BLACKBOX == 1}]
if {[llength $black_boxes] != 0} { error "UNRESOLVED_BLACKBOX: $black_boxes" }
foreach delay_type {max min} metric_name {WNS WHS} {
    set timing_path [get_timing_paths -delay_type $delay_type -max_paths 1 -nworst 1]
    if {[llength $timing_path] == 0} { error "TIMING_UNAVAILABLE: $metric_name" }
    set timing_slack [get_property SLACK $timing_path]
    puts "$metric_name = $timing_slack ns"
    if {![string is double -strict $timing_slack] || $timing_slack < 0} {
        error "TIMING_FAILED: $metric_name=$timing_slack"
    }
}
write_bitstream -bin_file [file join $ARTIFACT_DIR "$TOP.bit"]
foreach artifact_extension {bit bin} {
    set artifact_file [file join $ARTIFACT_DIR "$TOP.$artifact_extension"]
    if {![file isfile $artifact_file] || [file size $artifact_file] == 0} {
        error "Missing build artifact: $artifact_file"
    }
}
puts "BUILD_OK out=$ARTIFACT_DIR timestamp=$BUILD_TIMESTAMP"
close_project
exit 0
