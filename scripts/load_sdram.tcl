# Writes a file into the SDRAM of the DE10-Lite over USB-Blaster, then reads it back.
#   quartus_stp -t scripts/load_sdram.tcl <file> [byte offset in SDRAM]
# The FPGA must already run a design that contains sdram_loader (rtl/sdram/).
# The file is little endian: byte 0 is what the CPU sees at 0x0400_0000 + offset.

set CHUNK 4096      ;# bytes in one JTAG scan
set IR_ADDR 1
set IR_WRITE 2
set IR_READ 3

proc fail {message} { puts "ERROR: $message"; exit 1 }

if {[llength $quartus(args)] < 1} { fail "usage: load_sdram.tcl <file> \[offset\]" }
set path   [lindex $quartus(args) 0]
set offset [expr {[llength $quartus(args)] > 1 ? [lindex $quartus(args) 1] : 0}]

if {[catch {open $path rb} f]} { fail $f }
set data [read $f]
close $f
while {[string length $data] % 4} { append data "\0" }
set size [string length $data]
if {$size == 0} { fail "$path is empty" }
if {$offset % 4 || $offset < 0} { fail "the offset must be a multiple of 4" }
if {$offset + $size > 64 * 1024 * 1024} { fail "the file does not fit in 64 MB" }

set cables [get_hardware_names]
if {[llength $cables] == 0} { fail "no USB-Blaster found" }
set cable  [lindex $cables 0]
set device [lindex [get_device_names -hardware_name $cable] 0]
open_device -hardware_name $cable -device_name $device
device_lock -timeout 10000

proc ir {value} { device_virtual_ir_shift -instance_index 0 -ir_value $value -no_captured_ir_value }
proc seek_to {byte} {
    ir $::IR_ADDR
    device_virtual_dr_shift -instance_index 0 -length 32 -value_in_hex \
        -dr_value [format %08X [expr {$byte / 4}]] -no_captured_dr_value
}
# The first byte goes out first, so it is the last pair of digits of the hex number.
proc to_hex {bytes} { binary scan [string reverse $bytes] H* hex; return $hex }

if {[catch {
    set t0 [clock milliseconds]
    # Clear the first word, and write the first part last. A program that waits for the
    # header of the file then never sees a header with old or missing data behind it.
    seek_to $offset
    ir $IR_WRITE
    device_virtual_dr_shift -instance_index 0 -length 39 -value_in_hex -dr_value 0000000000 -no_captured_dr_value
    set order {}
    for {set i $CHUNK} {$i < $size} {incr i $CHUNK} { lappend order $i }
    lappend order 0
    if {$size > $CHUNK} { seek_to [expr {$offset + $CHUNK}]; ir $IR_WRITE }
    foreach i $order {
        if {$i == 0} { seek_to $offset; ir $IR_WRITE }
        set part [string range $data $i [expr {$i + $CHUNK - 1}]]
        # Quartus puts (7 - length) mod 8 zero bits in front of the data (measured on
        # the board, 25.1). 7 extra bits at the end make that 0, so words stay aligned;
        # sdram_loader ignores them, because they do not fill a word.
        device_virtual_dr_shift -instance_index 0 -length [expr {8 * [string length $part] + 7}] \
            -value_in_hex -dr_value "00[to_hex $part]" -no_captured_dr_value
    }
    set t1 [clock milliseconds]

    set bad 0
    for {set i 0} {$i < $size} {incr i $CHUNK} {
        set part [string range $data $i [expr {$i + $CHUNK - 1}]]
        set n [string length $part]
        seek_to [expr {$offset + $i}]
        ir $IR_READ
        set got [device_virtual_dr_shift -instance_index 0 -length [expr {8 * $n}] \
            -value_in_hex -dr_value [string repeat 0 [expr {2 * $n}]]]
        if {[string tolower $got] ne [to_hex $part]} {
            if {$bad == 0} { puts [format "first difference in the 4 KB at 0x%08X" [expr {0x04000000 + $offset + $i}]] }
            incr bad
        }
    }
    set t2 [clock milliseconds]
    ir 0
} message]} {
    catch { device_unlock }
    catch { close_device }
    fail $message
}
device_unlock
close_device

puts [format "%d bytes at 0x%08X: written in %.1f s, read back in %.1f s" \
    $size [expr {0x04000000 + $offset}] [expr {($t1 - $t0) / 1000.0}] [expr {($t2 - $t1) / 1000.0}]]
if {$bad} { fail "$bad parts of 4 KB are different" }
puts "SDRAM OK"
