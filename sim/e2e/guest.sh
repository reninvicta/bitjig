# SPDX-License-Identifier: AGPL-3.0-or-later
# Runs inside the test machine.
# the built-in sleep ends early when a background program is paused or resumed
sleep() { /bin/busybox sleep "$@"; }
good=0; bad=0
ok() { good=$((good+1)); echo "ok    $1  ($(cut -d. -f1 /proc/uptime) s)"; }
fail() { bad=$((bad+1)); echo "FAIL  $1"; echo "$2" | head -20 | sed 's/^/      | /'; }
# has NAME PATTERN command...   runs the command and looks for the pattern in what it prints
has() { n=$1; p=$2; shift 2; o=$("$@" 2>&1); if echo "$o" | tr '\r' '\n' | grep -qE -- "$p"; then ok "$n"; else fail "$n" "$o"; fi; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1" "got '$2', wanted '$3'"; fi; }
board() { echo "$1 ${2:-0}" >&3; sleep ${3:-1}; tail -1 /tmp/server; }
there() { if [ -e /dev/bitjig0 ]; then echo up; else echo down; fi; }
wait_dev() { i=0; while [ $i -lt 150 ] && [ "$(there)" != $1 ]; do sleep 0.2; i=$((i+1)); done; }
plug() { rm -f /tmp/in; mkfifo /tmp/in; usbip_server < /tmp/in > /tmp/server 2>&1 & srv=$!; exec 3> /tmp/in; wait_dev up; }

has "without a device the app says so" "no bitjig found" bitjig info
insmod /lib/usbip-core.ko; insmod /lib/vhci-hcd.ko; insmod /lib/bitjig.ko || fail "the driver loads"
plug
[ -c /dev/bitjig0 ] && [ -c /dev/ttyBJ0 ] && ok "driver found the device" || fail "driver found the device" "$(dmesg | tail -20)"
dmesg | grep -i bitjig | tail -3
bus=$(ls -d /sys/bus/i2c/devices/i2c-* | head -1 | sed 's/.*-//')
has "info" "battery 3.90 V, 76%" bitjig info

has "I2C scan at 3.3 V" "Found: 0x50$" bitjig i2c --volts 3.3 --rate 400k scan
has "the port is off afterwards" "power 00 oe 0000 dir 0000" board run
has "I2C read" "^4a 4b 48 49" bitjig i2c --volts 3.3 read 0x50 4 --register 0x10
has "I2C write" "Wrote 3 bytes" bitjig i2c --volts 1.8 write 0x50 0x20 0xde 0xad
has "the write arrived" "^de ad 78" bitjig i2c --volts 5 read 0x50 3 --register 0x20
is "I2C long read" "$(bitjig i2c --volts 5 --rate 400k read 0x50 256 --register 0 2>/dev/null | tail -1)" "aa ab a8 a9 ae af ac ad a2 a3 a0 a1 a6 a7 a4 a5"
has "I2C to an empty address" "nothing answers at 0x22" bitjig i2c --volts 3.3 read 0x22 1
has "a voltage out of range is refused" "must be 1.7 to 5.1" bitjig i2c --volts 12 scan

bitjig i2c --volts 3.3 bus > /tmp/hold 2>&1 & holder=$!
i=0; while ! grep -q ready /tmp/hold && [ $i -lt 100 ]; do sleep 0.2; i=$((i+1)); done
has "i2cdetect finds it on the Linux bus" "^50: 50 --" i2cdetect -y $bus
has "i2cget" "0x4a" i2cget -y $bus 0x50 0x10
has "i2ctransfer, a long one" "0x5a 0x5b .* 0xa5$" i2ctransfer -y $bus w1@0x50 0 r256
i2cset -y $bus 0x50 0x40 0x99; is "i2cset" "$(i2cget -y $bus 0x50 0x40)" 0x99
has "nothing at another address"  "failed|Error" i2cget -y $bus 0x51 0
board stuck 1 >/dev/null; has "a stuck clock is reported"  "failed|Error" i2cget -y $bus 0x50 0x10; board stuck 0 >/dev/null
is "and it recovers" "$(i2cget -y $bus 0x50 0x10)" 0x4a
has "pull-ups are on for SCL and SDA" "pulls faff" board run
kill -9 $holder; wait $holder 2>/dev/null; has "killing the app turns the port off" "power 00 oe 0000 dir 0000" board run

has "after 5 V, 1.8 V waits for the old voltage to drain" "Port A on, 1.8" sh -c "bitjig i2c --volts 5 scan >/dev/null 2>&1; bitjig i2c --volts 1.8 scan"
board external0 2.5 >/dev/null; has "a target with its own supply" "Port A on, 2.50 V" bitjig i2c --external scan
has "--volts on a powered target is refused" "already has 2.50 V" bitjig i2c --volts 3.3 scan
board external0 0 4 >/dev/null; has "--external without a supply is refused" "must be 1.2 to 5.4" bitjig i2c --external scan

has "JTAG chain" "0: 41111043  Lattice part 1111 revision 4" bitjig jtag --volts 3.3
has "JTAG chain, second chip" "1: 4ba00477  ARM core" bitjig jtag --volts 3.3 --rate 10M
has "flash ID" "Winbond flash, ID ef 40 18, 16 MB" bitjig flash --volts 3.3
has "flash read, checked twice" "read twice and identical" bitjig flash --volts 3.3 --rate 10M --start 0x7000 --length 0x2000 --verify --output /tmp/f.bin
awk 'BEGIN { for (a = 28672; a < 36864; a++) printf "%02x\n", (a < 32768) ? (a * 7 + int(a / 256)) % 256 : 255 }' > /tmp/want
hexdump -v -e '1/1 "%02x\n"' /tmp/f.bin > /tmp/got; cmp /tmp/want /tmp/got && ok "flash contents are right" || fail "flash contents are right"
has "past the end is refused" "only holds 16777216" bitjig flash --volts 3.3 --start 0xffffff --length 2 --output /tmp/f.bin

seq 1 250 > /tmp/text; bitjig uart --volts 3.3 --baud 1M < /tmp/text > /tmp/echo 2>/tmp/err; cmp /tmp/text /tmp/echo && ok "UART terminal, $(wc -c < /tmp/text) bytes both ways" || fail "UART terminal" "$(cat /tmp/err; wc -c /tmp/echo)"
bitjig uart --volts 3.3 --baud 460800 --tty > /tmp/hold 2>&1 & holder=$!
i=0; while ! grep -q ready /tmp/hold && [ $i -lt 100 ]; do sleep 0.2; i=$((i+1)); done
stty -F /dev/ttyBJ0 460800 raw -echo; cat /dev/ttyBJ0 > /tmp/echo & reader=$!; sleep 1; cat /tmp/text > /dev/ttyBJ0; i=0; while [ $(wc -c < /tmp/echo) -lt $(wc -c < /tmp/text) ] && [ $i -lt 100 ]; do sleep 0.3; i=$((i+1)); done
cmp /tmp/text /tmp/echo && ok "UART through /dev/ttyBJ0" || fail "UART through /dev/ttyBJ0" "$(wc -c /tmp/echo; dmesg | tail -5)"
is "the serial port shows the rate" "$(stty -F /dev/ttyBJ0 speed)" 460800
kill $reader; wait $reader 2>/dev/null
has "picocom" "bitjig says hi" sh -c "echo 'bitjig says hi' | picocom -qrx 3000 -b 460800 /dev/ttyBJ0"
is "one tty user leaving does not cut the power" "$(board run | cut -c1-8)" "power 13"

has "logic analyser" "Saved 2000 samples" bitjig capture --volts 3.3 --port b --rate 1M -n 2000 --trigger b0=rise,b1=0 --before 25 --timeout 60 -o /tmp/c.csv
is "the trigger is where it should be" "$(awk -F, 'NR==501 {p=$2} NR==502 {print p $2 $3}' /tmp/c.csv)" 010
is "10 samples between changes at 1 MHz" "$(awk -F, 'NR>1 && $2!=p {if (l && NR-l!=10) e++; l=NR; n++} NR>1 {p=$2} END {print (n>150) e+0}' /tmp/c.csv)" 10
kill -9 $holder; wait $holder 2>/dev/null
has "a VCD of both ports" "Saved 32768 samples" bitjig capture --volts 3.3 --port a,b --rate 60M -o /tmp/c.vcd
is "VCD channels" "$(grep -c '^.var wire 1' /tmp/c.vcd)" 16
has "a trigger that never comes" "did not happen in time" bitjig capture --volts 3.3 --trigger a7=rise --timeout 2 -o /tmp/c.vcd

bitjig power --volts 3.3 > /tmp/hold 2>&1 & holder=$!; sleep 6
is "power stays on while held" "$(board run | cut -c1-8)" "power 13"
kill -STOP $holder; sleep 12; is "and while the app is stopped, as the driver keeps talking" "$(board run | cut -c1-8)" "power 13"
kill -9 $srv; wait $srv 2>/dev/null; wait_dev down; kill -CONT $holder; sleep 2
has "unplugged in use: the app reports it" "unplugged|No such device" cat /tmp/hold
wait $holder 2>/dev/null; exec 3>&-; [ ! -e /dev/bitjig0 ] && ok "unplugged: the device is gone" || fail "unplugged: the device is gone"
plug; has "plugged in again" "battery" bitjig info
cat /dev/ttyBJ0 > /dev/null & reader=$!; sleep 1; kill -9 $srv; wait $srv 2>/dev/null; wait_dev down; sleep 1; kill -0 $reader 2>/dev/null && fail "unplugging ends a serial port reader" || ok "unplugging ends a serial port reader"
exec 3>&-; plug
board mute 1 >/dev/null; has "a device that stops answering" "stopped answering" bitjig info; board mute 0 >/dev/null; sleep 5; has "works again after the reset" "battery" bitjig info
rmmod bitjig && ok "the driver unloads" || fail "the driver unloads"; insmod /lib/bitjig.ko; wait_dev up; has "and loads again" "battery" bitjig info
bitjig power --volts 3.3 > /tmp/hold 2>&1 & holder=$!; sleep 6; is "power is on" "$(board run | cut -c1-8)" "power 13"
board drop 1 >/dev/null; sleep 10; is "if Linux stops talking, the device switches itself off" "$(board run | cut -c1-23)" "power 00 oe 0000 dir 00"
board drop 0 >/dev/null; sleep 6; has "and the app reports it" "stopped answering|switched itself off" cat /tmp/hold; kill -9 $holder 2>/dev/null; wait $holder 2>/dev/null
is "FPGA and level shifters never fought" "$(board run | sed 's/.*contention //')" 0
if dmesg | grep -E "BUG|WARNING|Oops|Call trace"; then fail "kernel log is clean" "$(dmesg | tail -40)"; else ok "kernel log is clean"; fi
echo; echo "$good passed, $bad failed"
