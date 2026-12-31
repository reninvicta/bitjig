# Building

## App

Needs Rust 1.82 or newer.

```
cd app
cargo build --release
sudo install target/release/bitjig /usr/local/bin/
```

## Driver

Needs the headers for your running kernel, 6.6 or newer (tested on 6.8).

```
sudo apt install build-essential linux-headers-$(uname -r)     # Arch: sudo pacman -S base-devel linux-headers
cd driver
make
sudo make install
sudo cp 60-bitjig.rules /etc/udev/rules.d/                      # on Arch, first change "dialout" to "uucp" in this file
sudo udevadm control --reload
sudo modprobe bitjig
```

To rebuild it by itself after each kernel update, use DKMS instead of `make install`:

```
sudo cp -r driver /usr/src/bitjig-0.1.0
sudo dkms install bitjig/0.1.0
```

With Secure Boot on, the kernel only loads signed modules. DKMS signs them and tells you how to enrol its key.

## FPGA design

You only need this to change the design. A finished build is in `firmware/bitjig.bit`.

With [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build), or with `pip install yowasp-yosys yowasp-nextpnr-ecp5` and
`PREFIX=yowasp-`:

```
cd fpga
make PREFIX=yowasp-          # makes build/bitjig.bit in about a minute
python3 timing.py            # must say "ok" on every line
cp build/bitjig.bit ../firmware/
```

If a timing line says TOO SLOW, try another placement: `make -W build/bitjig.json build/bitjig.config SEED=2`, then `make` again.

The USB core is already generated in `fpga/usb/usb_core.v`. To change it:

```
pip install luna-usb==0.2.3 amaranth==0.5.10
cd fpga/usb && python3 gen.py
```

## ESP32 firmware

Install MicroPython first, as in step 3 of [First power-on](../bringup/FIRST_POWER_ON.md). Then:

```
cd firmware
mpremote cp ../bringup/esp32/boot.py ../bringup/esp32/hw.py ../bringup/esp32/lcd.py main.py bitjig.bit :
mpremote reset
```

After this the USB port belongs to the FPGA. To update again, hold OK while pressing RESET.

Do this only once the board has passed the [first power-on tests](../bringup/FIRST_POWER_ON.md).
