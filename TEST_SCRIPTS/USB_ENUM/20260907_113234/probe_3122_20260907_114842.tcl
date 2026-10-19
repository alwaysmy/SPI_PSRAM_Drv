# probe_boards.tcl —— 枚举 JTAG 在线设备，用于区分两块板
open_hw_manager
connect_hw_server -url localhost:3122 -allow_non_jtag
puts "---- targets ----"
set targets [get_hw_targets]
if {[llength $targets] == 0} {
    puts "NO_JTAG_TARGETS (无在线 JTAG 线缆/板子未上电)"
} else {
    foreach t $targets {
        puts "TARGET: $t"
        catch { open_hw_target $t }
        foreach d [get_hw_devices] {
            puts "  DEVICE: [get_property NAME $d]"
            puts "    IDCODE   : [get_property IDCODE $d]"
            puts "    IR_LEN   : [get_property IR_LENGTH $d]"
            puts "    PART     : [get_property PART $d]"
            catch { puts "    SPEED    : [get_property SPEED $d]" }
            catch { puts "    SILICON  : [get_property SILICON_REVISION $d]" }
            catch { puts "    S/N      : [get_property SERIAL_NUM $d]" }
            catch { puts "    ARCH     : [get_property ARCHITECTURE $d]" }
        }
        catch { close_hw_target $t }
    }
}
disconnect_hw_server
exit

