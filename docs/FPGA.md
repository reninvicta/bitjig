# FPGA design

Verilog for the Lattice ECP5 LFE5U-25F, built with open-source tools. It uses about 20% of the logic and 38 of 56 memory blocks.

| File | Does |
|---|---|
| `rtl/top.v` | pins only |
| `rtl/system.v` | reset sequence, and joins the USB core to the rest |
| `rtl/bitjig_core.v` | command decoder, registers, port pins, safety timer |
| `rtl/uart.v`, `i2c.v`, `shift.v` | UART, I2C, SPI and JTAG |
| `rtl/analyser.v` | logic analyser |
| `rtl/monitor.v` | receives the ESP32's voltage and battery measurements |
| `usb/gen.py` | makes `usb_core.v` with [LUNA](https://github.com/greatscottgadgets/luna) |
| `constraints/bitjig.lpf` | pin numbers, from the routed board |
| `timing.py` | checks the build, including the paths to the USB PHY, which the place-and-route tool does not check |

## Clocks

Nearly everything runs from the 60 MHz clock that the USB PHY sends. The safety timer and the start-up sequence run from the board's own
25 MHz oscillator, so that they keep working when USB does not.

## Things to keep if you change it

- **The safety timer.** `cmd_done` flips after every finished command. If it stops for 3 s, `off` forces the power switches, pin
  outputs and level shifter directions off, directly and without the 60 MHz clock.
- **The order in `port_pins`.** The level shifter turns before the FPGA drives, and turns back after it lets go.
- **The sampling delay in `shift.v`.** An input comes back 5 clocks after the edge that caused it.
- **`RegisteredTransmit` in `gen.py`.** It replaces one LUNA block so that bytes reach the PHY's pins straight from registers. Without
  it, they arrive several nanoseconds too late.

## Adding an engine

Give it an operation number, check its arguments in `S_CHECK` (this is also where the reply length is set), connect it to `pay_take`,
`out_valid` and `out_data`, and give it a port mode if it uses pins. Every payload byte accepted and every reply byte promised must really
move, or the command never ends. Then describe it in [PROTOCOL.md](PROTOCOL.md), and add a target model and checks in `sim/`.
