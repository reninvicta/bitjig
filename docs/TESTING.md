# Testing

None of this replaces testing on a real board.

| Test | Run | Covers |
|---|---|---|
| FPGA core | `make -C sim test_core && ./sim/test_core` | 127 checks. Every operation against models of an I2C memory, an SPI flash chip, a two-chip JTAG chain, a UART echo and the port power chips. Bad commands, stuck buses, triggers, the safety timer, and that the FPGA never drives against a level shifter |
| USB | `make -C sim test_usb && ./sim/test_usb` | 103 checks at the PHY's pins. A model of a High Speed host resets, enumerates and uses the device, with corrupted packets, lost acknowledgements, resets mid-reply and a pulled cable |
| App | `cd app && cargo test` | triggers, file formats, voltage settings, JTAG decoding |
| Firmware | `cd firmware && micropython -X heapsize=64m test.py` | start-up, measurements, empty battery, failures |
| Whole chain | see below | 56 checks. The real driver and app on real Linux, talking to the real FPGA design in simulation |

Needs Verilator 5, a C++ compiler, Rust and MicroPython.

## The whole chain

`sim/e2e/run.sh` boots Linux in QEMU. Inside, `usbip_server` runs the FPGA design, compiled by Verilator, with models of targets on its
pins, and presents it to the kernel as a USB device. The tests in `guest.sh` then use the app, `i2cdetect`, `i2cget`, `i2ctransfer` and
`picocom` like a person would. They also kill the app, freeze it, unplug the device while it is in use, make it stop answering, and
reload the driver. The run fails if the kernel logs any warning.

USB packets are not simulated in this test, only their contents. `test_usb` covers the packets.

```
# get a kernel, for example on Ubuntu 24.04
apt download linux-image-unsigned-6.8.0-163-generic linux-modules-6.8.0-163-generic linux-headers-6.8.0-163-generic
for p in linux-image*.deb linux-modules*.deb; do dpkg-deb -x $p /tmp/kernel; done

make -C driver KDIR=/usr/src/linux-headers-6.8.0-163-generic
cd app && RUSTFLAGS="-C target-feature=+crt-static" cargo build --release --target $(uname -m)-unknown-linux-gnu && cd ..
make -C sim usbip_server
sim/e2e/run.sh /tmp/kernel
```

It takes about 3 minutes. Simulated time runs about 100 times slower than real time, so the server uses shorter timers than the hardware.
