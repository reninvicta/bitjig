# bitjig rev 0.1: first power-on

Work in this order, and stop at the first thing that looks wrong. Nothing here has run on real hardware yet.
The program was tested against a simulated board, so treat a failure as either a board fault or a bug in the test.

You need: multimeter, USB-C cable, a PC, and later a straight 20-way IDC ribbon cable.
A USB power meter or a 5 V supply limited to 0.5 A is strongly recommended for steps 2 and 3.

## 1. Before any power (no battery, no USB, no screen)

Look for solder bridges and check the direction of U501, U601, U802, U901 and U1001 against pin 1 on the assembly drawing.

Measure resistance to GND. Anything under about 10 ohms (3 ohms on 1.1 V) means a short: do not power it.

| Rail | Measure at | | Rail | Measure at |
|---|---|---|---|---|
| USB 5 V | C503 | | 1.1 V | C512 |
| VSYS | C508 | | 1.8 V | C514 |
| ESP32 3.3 V | C506 | | 2.5 V | C516 |
| FPGA 3.3 V | C510 | | Battery | C502 |

## 2. First power: USB only

Plug in USB-C. It should draw well under 200 mA. Unplug if anything gets hot.

- VSYS (C508): 4.3 to 4.5 V
- ESP32 3.3 V (C506): 3.2 to 3.4 V
- 1.1, 1.8 and 2.5 V: about 0 V. The FPGA rails must be off at this point.

## 3. Install MicroPython (once)

1. On the PC: `pip install esptool mpremote`
2. Download `ESP32_GENERIC_S3-SPIRAM_OCT` v1.29.0 from https://micropython.org/download/ESP32_GENERIC_S3/
   It must be the SPIRAM_OCT version for this module.
3. Hold BOOT, tap RESET, release BOOT. Then:

```
esptool.py erase_flash
esptool.py --baud 460800 write_flash 0 ESP32_GENERIC_S3-SPIRAM_OCT-20260824-v1.29.0.bin
```

4. Tap RESET, then from the `bringup/esp32` folder:

```
mpremote cp boot.py hw.py lcd.py bringup.py bringup.bit :
mpremote reset
mpremote
>>> import bringup; bringup.menu()
```

On Linux, add yourself to the `dialout` group (or `uucp` on Arch) if the port is refused.

## 4. Run the stages in order

| Stage | Checks | You do |
|---|---|---|
| 1 | I2C chips, battery gauge, USB-C | watch the LED blink 3 times |
| b | six buttons | press each one |
| s | screen | plug it in with power off, check colours |
| 2 | FPGA rails | measure 1.1, 1.8, 2.5 and 3.3 V |
| 3 | FPGA loads, clocks, ESP32 link | nothing |
| 4 | 8 MB memory, flash chip, USB PHY | nothing |
| 5 | ports A and B at 1.8, 3.3 and 5 V | nothing plugged in, measure 5 V |
| 6 | all port signals both ways | ribbon cable from A to B |
| 7 | 56 expansion lines, shorts | no adapter fitted, measure 3.3 V |

Each stage prints what to check if it fails, then switches the FPGA and ports off. Results are added to
`results.txt` on the ESP32. Copy it with `mpremote cp :results.txt .`

## 5. Battery (after stage 7 passes)

1. Check the plug polarity with a meter: pin 1 BAT+, pin 2 thermistor, pin 3 BAT-. Pack makers differ. If yours does not match, stop.
   Use one probe at a time and never bridge two pins.
2. Use only a pack with a 10k NTC thermistor touching the cell, at least 2000 mAh, rated for 1C charging. No thermistor wire: do not
   use that pack. Leave R504 empty, because fitting it would hide a hot or freezing cell from the charger.
3. Plug the battery in with USB disconnected. If the board stays dead, plug USB in once to wake the protection chip.
4. Run stage 1 again. Charging input is limited to 500 mA by this program. Stay with it for the first charge.

## Not covered

24 V port protection, the current limit under load, USB high speed, memory at full speed, the aux connector
signals (only their protection supply), and the adapters. Test the 24 V protection last, on a board you can afford to lose.

## Files

- `esp32/`: files to copy to the board. `bringup.bit` is the compiled FPGA design.
- `fpga/`: its source, pin file, build script and simulation (`tb.v`).
- `test/`: the simulated board. From `esp32/`: `micropython -X heapsize=64m ../test/run.py`

The FPGA design is loaded into working memory only. The flash chip is never written, so a power cycle clears it.
