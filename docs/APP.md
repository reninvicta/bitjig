# The bitjig app

`bitjig --help` and `bitjig <command> --help` list every option.

## Wiring

Each port is a 2x10 connector. IO0 is pin 3, and the odd pins carry on from there.

| Port pin | Signal | UART | I2C | SPI flash | JTAG |
|---|---|---|---|---|---|
| 1, 19 | supply, 1.7 to 5.1 V | | | VCC | VREF |
| 3 | IO0 | TX, to the target's RX | SCL | CLK | TCK |
| 5 | IO1 | RX, from the target's TX | SDA | MOSI (DI) | TMS |
| 7 | IO2 | | | MISO (DO) | TDI |
| 9 | IO3 | | | CS | TDO |
| 11 | IO4 | | | WP | TRST |
| 13 | IO5 | | | HOLD | SRST |
| 15, 17 | IO6, IO7 | | | | |
| all even pins | ground | | | | |

Logic analyser channels `a0` to `a7` are port A's IO0 to IO7, and `b0` to `b7` are port B's.

## Power

Every command that uses a port needs to know who powers the target:

- `--volts 3.3`: the bitjig does, at that voltage, up to 500 mA
- `--external`: the target has its own supply, connected to pin 1 or 19 so that the bitjig can match its voltage (1.2 to 5.4 V)

The port turns off when the command ends. Use `--port b` for port B. Built-in pull-up resistors are turned on where the protocol needs
them (2.2k on SCL and SDA, 10k on RX, MISO and TDO). `--no-pulls` leaves them off.

## Commands

```
bitjig info                                              battery, port voltages, what is connected
bitjig power --volts 3.3                                 power a target and watch its current

bitjig uart --volts 3.3 --baud 115200                    terminal. Ctrl-] ends it
bitjig uart --volts 3.3 --baud 115200 --tty              leaves /dev/ttyBJ0 for picocom, screen, a script...
bitjig uart --external < commands.txt > answers.txt      also works with files

bitjig i2c --volts 3.3 scan
bitjig i2c --volts 3.3 read 0x50 16 --register 0x00
bitjig i2c --volts 3.3 write 0x50 0x10 0xde 0xad         register 10, then two bytes
bitjig i2c --volts 3.3 --rate 400k bus                   leaves the Linux I2C bus for i2cdetect, a sensor driver...

bitjig flash --volts 3.3                                 which chip is it?
bitjig flash --volts 3.3 --rate 10M --verify -o dump.bin
bitjig flash --volts 3.3 --start 0x10000 --length 0x8000 -o part.bin

bitjig jtag --volts 3.3                                  chips on the chain

bitjig capture --volts 3.3 --rate 10M -t a0=fall -o boot.vcd
bitjig capture --external --port a,b -n 5000 --before 50 -t a3=rise,b0=1 -o bus.csv
```

**Triggers** are a list like `a0=rise,a1=1`. `rise`, `fall` and `edge` name pins that must change, `1` and `0` name pins that must be at
that level when it happens. If several edges are given, any one of them is enough. `--before` is the percentage of samples kept from
before the trigger.

**Sample rate** is rounded down to 60 MHz divided by a whole number. The app prints the rate it used, and the times in the file are exact.

**Several devices:** choose with `--device 1`. `bitjig info` lists them all.

## Messages you may see

| Message | Meaning |
|---|---|
| no bitjig found | Not plugged in, switched off, still in repair mode, or the driver is not loaded |
| not allowed to open /dev/bitjig0 | Install the udev rule: see [Building](BUILDING.md) |
| port A already has 3.30 V on it | The target powers itself. Use `--external` |
| Waiting for port A to drain from 5.0 V to 1.8 V | The supply holds its old voltage for up to a minute. It is not connected to your target yet |
| the bitjig switched itself off because it heard nothing from the PC | The PC slept or froze for 3 seconds. Run the command again |
| framing error: is the baud rate right? | Bytes are arriving with the wrong timing |
