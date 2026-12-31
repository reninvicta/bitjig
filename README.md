# bitjig

An open-source, handheld, battery-powered FPGA hardware debugger. It plugs in over USB-C and speaks to the pins of whatever is on your
bench: UART, I2C, SPI, JTAG, and a 16-channel logic analyser, at any voltage from 1.7 to 5.1 V.

![bitjig board and case, design render](hardware/images/cover.jpg)

> **Status: nothing has been built yet.** The board is designed and passes KiCad's checks, and the software works against a
> simulation of the FPGA. No part of this has run on real hardware. See [what is and isn't proven](docs/STATUS.md) before you build one.

## What it does today

| | |
|---|---|
| Logic analyser | 16 channels, up to 60 MS/s, 32,768 samples, edge and level triggers, saves VCD (PulseView, GTKWave) or CSV |
| UART | 916 baud to 7.5 Mbaud, as a terminal or as a normal Linux serial port |
| I2C | up to 1 MHz, scan, read and write, or as a normal Linux I2C bus for `i2cdetect` and friends |
| SPI flash | identify and read chips, up to 10 MHz |
| JTAG | lists the chips on a chain |
| Target power | 1.7 to 5.1 V at up to 500 mA on each of two ports, with voltage and current readout |

```
$ bitjig i2c --volts 3.3 scan
$ bitjig flash --volts 3.3 --verify --output dump.bin
$ bitjig capture --volts 3.3 --rate 10M --trigger a0=fall --output boot.vcd
```

The hardware can do more than the software uses so far: 8 MB of capture memory, a clock and trigger port, and adapters for bare flash
chips, RS-232/RS-485/CAN/LIN and power testing.

## What is in here

| Folder | Contents | Licence |
|---|---|---|
| [`docs/`](docs/README.md) | Documentation for everything below | AGPL-3.0-or-later |
| [`fpga/`](docs/FPGA.md) | FPGA design in Verilog, with a USB 2.0 High Speed core made with LUNA | AGPL-3.0-or-later, USB core BSD-3-Clause |
| [`driver/`](docs/DRIVER.md) | Linux kernel driver | GPL-2.0-or-later |
| [`app/`](docs/APP.md) | Command-line app in Rust | AGPL-3.0-or-later |
| [`firmware/`](docs/FIRMWARE.md) | ESP32-S3 firmware: starts the FPGA, watches the battery, runs the screen | AGPL-3.0-or-later |
| [`hardware/`](docs/HARDWARE.md) | KiCad projects, order files and printable case | AGPL-3.0-or-later |
| [`bringup/`](bringup/FIRST_POWER_ON.md) | Step-by-step tests for a newly built board | AGPL-3.0-or-later |
| [`sim/`](docs/TESTING.md) | Simulated board, and tests of the whole chain on real Linux | AGPL-3.0-or-later |

The driver has its own licence because the Linux kernel is GPL-2.0, which the AGPL cannot be combined with.

## Start here

- Building the software: [docs/BUILDING.md](docs/BUILDING.md)
- Using the app: [docs/APP.md](docs/APP.md)
- Building a board: [docs/HARDWARE.md](docs/HARDWARE.md), then [bringup/FIRST_POWER_ON.md](bringup/FIRST_POWER_ON.md)
- Safety, please read before connecting anything: [docs/SAFETY.md](docs/SAFETY.md)

## How it was made

The hardware, FPGA design, driver, app, tests and documentation were made with heavy use of an AI assistant (Claude), directed by the
author. Treat it as you would any unreviewed design: check it before trusting it. Corrections are welcome.
