# Offline Vivado API, Tcl decision, and implemented ILA inspection.
# No hardware-manager session is opened; no original hardware script is sourced.
set check_dir [file normalize [file dirname [info script]]]
set input_dir [file join $check_dir inputs_20260907_194941]
puts "CHECK_VERSION [version -short] TCL=[info patchlevel]"
foreach api_name {upload_hw_ila_data write_hw_ila_data export_hw_ila_data} {
    puts "API_EXISTS $api_name [llength [info commands $api_name]]"
    set help_code [catch {help $api_name} help_result]
    puts "API_HELP_RESULT $api_name code=$help_code result=$help_result"
}
set contains_code [catch {string contains {init_done=1 st=6} {init_done=1}} contains_result]
puts "STRING_CONTAINS code=$contains_code result=$contains_result"
set simple_path [file normalize [file join $check_dir ../sources/syn/scripts/capture_simple.tcl]]
set simple_channel [open $simple_path r]
set simple_text [read $simple_channel]
close $simple_channel
set decision_script [join [lrange [split $simple_text \n] 29 30] \n]
puts "ORIGINAL_DECISION_BLOCK_BEGIN\n$decision_script\nORIGINAL_DECISION_BLOCK_END"
foreach simulated_state {6 7} {
    set id 1
    set sv $simulated_state
    set result UNKNOWN
    set decision_code [catch {eval $decision_script} decision_error]
    puts "DECISION_TEST id=$id sv=$sv catch_code=$decision_code result=$result error=$decision_error"
}
open_checkpoint [file join $input_dir psram_selftest_top_routed.dcp]
puts "DESIGN_TOP [get_property NAME [current_design]]"
set ila_cells [get_cells -quiet -hierarchical -filter {REF_NAME =~ ila*}]
puts "ILA_CELLS $ila_cells"
foreach probe_number {0 1 2 3 4} {
    set probe_pins [get_pins -quiet -regexp "u_ila/probe${probe_number}(\\\[.*\\\])?"]
    puts "ILA_PROBE_WIDTH probe$probe_number [llength $probe_pins]"
    puts "ILA_PROBE_NETS probe$probe_number [get_nets -quiet -of_objects $probe_pins]"
}
set ila_clock_pin [get_pins -quiet u_ila/clk]
puts "ILA_CLOCK_PIN $ila_clock_pin"
puts "ILA_CLOCK_NET [get_nets -quiet -of_objects $ila_clock_pin]"
set ila_clocks [get_clocks -quiet -of_objects $ila_clock_pin]
foreach ila_clock $ila_clocks {
    puts "ILA_CLOCK name=$ila_clock period_ns=[get_property PERIOD $ila_clock]"
}
foreach debug_core [get_debug_cores -quiet] {
    puts "DEBUG_CORE $debug_core"
    report_property $debug_core
}
write_debug_probes [file join $check_dir routed_export_20260907_194941.ltx]
puts "OFFLINE_CHECK_DONE"
close_design
exit 0
