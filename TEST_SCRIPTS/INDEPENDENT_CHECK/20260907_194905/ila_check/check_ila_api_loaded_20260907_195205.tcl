# Load the local API package only; never open/connect the hardware manager.
puts "API_CHECK_VERSION [version -short]"
load_features labtools
foreach api_name {upload_hw_ila_data write_hw_ila_data export_hw_ila_data} {
    puts "API_LOADED_EXISTS $api_name [llength [info commands $api_name]]"
    set help_code [catch {help $api_name} help_result]
    puts "API_LOADED_HELP $api_name code=$help_code result=$help_result"
}
puts API_CHECK_DONE
exit 0
