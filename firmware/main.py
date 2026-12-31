# SPDX-License-Identifier: AGPL-3.0-or-later
# Normal operation: load the FPGA, hand the USB port to it, then report voltages to it and show the state on the screen.
#
# Hold OK while switching on to stay on the ESP32's own USB port, for updates and repairs. Hold BACK for 2 s to switch off.
import time, machine
from machine import Pin, SPI
import hw
from hw import Fail

OK, BACK = 1 << 4, 1 << 5
PERIOD = 200                              # ms between reports. The FPGA ignores them after 1 s, the app needs them fresh.
LOW_BATTERY, SCREEN_ON = 3.2, 60000

def frame(va, vb, batt, charge, flags):
    """The report the FPGA expects: see fpga/rtl/monitor.v."""
    b = bytearray((0xA5,))
    for v in (va, vb, batt):
        mv = max(0, min(65535, int(v * 1000 + .5))); b.append(mv & 255); b.append(mv >> 8)
    b.append(max(0, min(100, int(charge + .5)))); b.append(flags); b.append(sum(b) & 255)
    return b

class Board:
    def __init__(self):
        hw.expanders_start(); self.lcd = None; self.last = None; self.battery = 0x36 in hw.i2c.scan()
    def buttons(self):
        return ~hw.sup.read() & 63
    def screen(self, title, lines, colour=(255, 255, 255)):
        if self.last == (title, lines): return
        self.last = (title, lines)
        try:
            if self.lcd is None:
                import lcd; self.lcd = lcd.Lcd(lambda v: hw.sup.put(hw.S_LCDRST, v))
            d = self.lcd; f = d.fb; f.fill(0); f.fill_rect(0, 0, d.W, 24, d.rgb(0, 60, 110)); f.text("bitjig", 8, 8, 0xFFFF)
            f.text(title, 8, 40, d.rgb(*colour))
            for i, l in enumerate(lines): f.text(l, 8, 64 + 16 * i, 0xFFFF)
            d.show(); self.light(True)
        except Exception as e:            # the screen is optional
            print("screen:", e)
    def light(self, on):
        Pin(hw.nBL, Pin.OUT, value=0 if on else 1)

    def start_fpga(self):
        hw.fpga_power(True); time.sleep_ms(50); hw.Jtag().load("bitjig.bit")
        self.cs = Pin(hw.F_CS, Pin.OUT, value=1)
        self.spi = SPI(1, baudrate=2000000, polarity=0, phase=0, sck=Pin(hw.F_SCK), mosi=Pin(hw.F_MOSI), miso=None)
        self.usb, self.on_a, self.on_b = Pin(hw.F_IRQ, Pin.IN), Pin(hw.F_MISO, Pin.IN), Pin(hw.F_D2, Pin.IN)
        self.report()
        Pin(hw.USB_SEL, Pin.OUT, value=1)

    def report(self):
        va, vb, s = hw.adc_volts(4) * 2, hw.adc_volts(5) * 2, hw.sup.read()
        batt, charge = (hw.batt_volts(), hw.gauge(4) / 256) if self.battery else (0, 0)
        charging, good, adapter = not s >> hw.S_nCHG & 1, not s >> hw.S_nPG & 1, not hw.exp.get(hw.E_nPRES)
        self.cs(0); self.spi.write(frame(va, vb, batt, charge, charging | good << 1 | adapter << 2)); self.cs(1)
        return va, vb, batt, charge, charging, good, ~s & 63

    def stop(self):
        Pin(hw.USB_SEL, Pin.OUT, value=0); hw.all_off()

    def sleep(self):
        self.screen("Switching off", ()); self.stop(); time.sleep_ms(300)
        while self.buttons(): time.sleep_ms(20)
        import esp32
        hw.sup.read(); hw.exp.read()      # clears the interrupt line, which any button then pulls low
        esp32.wake_on_ext0(Pin(6, Pin.IN), esp32.WAKEUP_ALL_LOW); machine.deepsleep()

def run(b, steps=None):
    held = 0; awake = time.ticks_ms(); before = None
    while steps is None or steps > 0:
        if steps is not None: steps -= 1
        t = time.ticks_ms(); va, vb, batt, charge, charging, good, keys = b.report()
        if b.battery and batt < LOW_BATTERY and not good:
            b.screen("Battery empty", ("Plug in USB-C",), (255, 80, 80)); time.sleep_ms(3000); return b.sleep()
        held = held + PERIOD if keys & BACK else 0
        if held >= 2000: return b.sleep()
        state = (b.usb(), b.on_a(), b.on_b(), good, charging)
        if keys or state != before: awake = t; before = state
        port = lambda n, on, v: "Port %s  %s" % (n, "%.1f V" % v if on else "off")
        b.screen("USB connected" if state[0] else "Waiting for USB",
                 (port("A", state[1], va), port("B", state[2], vb), "",
                  "Battery %d%%%s" % (charge, " +" if charging else "") if b.battery else "No battery"))
        b.light(time.ticks_diff(t, awake) < SCREEN_ON)
        time.sleep_ms(max(1, PERIOD - time.ticks_diff(time.ticks_ms(), t)))

def main():
    b = Board()
    if b.buttons() & OK:
        b.screen("Repair mode", ("USB stays with", "the ESP32.", "", "Press RESET", "to leave.")); return
    try:
        b.start_fpga(); run(b)
    except Exception as e:                # never leave a port powered with nobody in charge
        b.stop(); print("stopped:", e)
        b.screen("Stopped", tuple(str(e)[i:i + 19] for i in range(0, min(len(str(e)), 114), 19)), (255, 80, 80))
        raise

if __name__ == "__main__":
    main()
