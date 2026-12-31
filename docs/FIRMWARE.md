# ESP32 firmware

`firmware/main.py`, in MicroPython. It shares its hardware code (`boot.py`, `hw.py`, `lcd.py`) with the test program in `bringup/esp32`.

At power-up it:

1. puts every control pin in a safe state (`boot.py`)
2. turns the FPGA's supplies on and loads `bitjig.bit` into it over JTAG. The FPGA's own flash chip is never written
3. switches the USB connector from itself to the FPGA
4. every 200 ms, measures both port converters and the battery and sends them to the FPGA, which the app reads

The screen shows whether USB is connected, the port voltages and the battery. It goes dark after a minute without a change, and any
button wakes it.

| Button | Does |
|---|---|
| hold BACK for 2 s | switches off. Any button switches it on again |
| hold OK while switching on or pressing RESET | repair mode: USB stays with the ESP32, for updates |
| RESET, BOOT | as on any ESP32 board. Holding BOOT during RESET always reaches the chip's built-in loader, so it cannot be bricked |

If anything fails, it turns the FPGA and both ports off, gives USB back to the ESP32 and shows the reason. It also switches off when the
battery drops below 3.2 V with no USB power.

The USB input is limited to 500 mA for now, whatever the charger offers.

Test it without a board: `cd firmware && micropython -X heapsize=64m test.py`
