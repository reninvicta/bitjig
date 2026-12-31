# bitjig rev 0.1 staged bring-up.   >>> import bringup; bringup.menu()
# Each stage checks one part of the board and stops at the first problem, switching everything off.
import time, sys
from machine import Pin, Timer
import hw
from hw import Fail

LOG = "results.txt"
def say(*a):
    s = " ".join(str(x) for x in a); print(s)
    try:
        with open(LOG, "a") as f: f.write(s + "\n")
    except OSError:
        pass
def check(name, ok, got, hint):
    say("  %s  %-34s %s" % ("ok  " if ok else "FAIL", name, got))
    if not ok: raise Fail(name + ". Check: " + hint)
def near(name, v, want, pct, hint, unit="V"):
    check(name, abs(v - want) <= abs(want) * pct / 100, "%.3f %s (want %.2f, +/-%g%%)" % (v, unit, want, pct), hint)
fpga = None
def ask(q):
    # The test design switches the ports off after 2 s without contact, so keep talking to it while waiting.
    t = None
    if fpga is not None:
        f = fpga; t = Timer(0); t.init(period=400, mode=Timer.PERIODIC, callback=lambda _: f.read(hw.R_ID))
    try:
        return input(q + " [y/n] ").strip().lower().startswith("y")
    finally:
        if t: t.deinit()

def stage1():
    "ESP32, I2C chips, battery gauge, USB-C"
    found = hw.i2c.scan(); got = " ".join("0x%02X" % a for a in found)
    for a, n in ((0x20, "U902 expander"), (0x21, "U1101 expander"), (0x36, "U502 battery gauge")):
        if a == 0x36 and a not in found:
            say("  note  battery gauge silent: normal if no battery is connected"); continue
        check(n, a in found, got, "%s soldering, R510/R511 pull-ups, 3.3 V supply" % n.split()[0])
    hw.expanders_start(); s = hw.sup.read()
    check("board revision straps", s >> 14 == 0, s >> 14, "R913, R914")
    check("buttons all released", s & 63 == 63, "0x%02X" % (s & 63), "a shorted button or missing pull-up (R901 to R906)")
    if 0x36 in found:
        v = hw.batt_volts(); check("battery voltage", 2.9 < v < 4.3, "%.3f V" % v, "battery plug polarity, fuse F701, R501")
        say("        charge %.0f %%" % (hw.gauge(4) / 256))
    cc = max(hw.adc_volts(1), hw.adc_volts(2)); src = "none" if cc < .2 else "500 mA" if cc < .66 else "1.5 A" if cc < 1.23 else "3 A"
    say("        USB-C source offers: %s (%.2f V)" % (src, cc)); say("        USB power good: %s, charging: %s" % (not s >> hw.S_nPG & 1, not s >> hw.S_nCHG & 1))
    for _ in range(3):
        hw.led(1); time.sleep_ms(150); hw.led(0); time.sleep_ms(150)

def buttons():
    "press each button"
    hw.expanders_start()
    for i, n in enumerate(hw.BTN):
        print("  press", n); t = time.ticks_ms()
        while hw.sup.read() & 63 != 63 & ~(1 << i):
            if time.ticks_diff(time.ticks_ms(), t) > 15000: check("button " + n, False, "nothing in 15 s", "SW90%d and R90%d" % (i + 1, i + 1))
            time.sleep_ms(20)
        check("button " + n, True, "", "")
        while hw.sup.read() & 63 != 63: time.sleep_ms(20)

def screen():
    "screen colours and text"
    import lcd
    hw.expanders_start(); d = lcd.Lcd(lambda v: hw.sup.put(hw.S_LCDRST, v)); f = d.fb; c = d.rgb
    f.fill(0)
    for i, (n, col) in enumerate((("RED", c(255, 0, 0)), ("GREEN", c(0, 255, 0)), ("BLUE", c(0, 0, 255)))):
        f.fill_rect(10, 40 + 60 * i, 150, 50, col); f.text(n, 60, 60 + 60 * i, 0xFFFF)
    f.rect(0, 0, d.W, d.H, 0xFFFF); f.text("bitjig rev 0.1", 28, 12, 0xFFFF); d.show(); Pin(hw.nBL, Pin.OUT, value=0)
    check("screen", ask("  White border on all four edges, colours match their names?"), "", "module pin order GND VCC SCL SDA RES DC CS BLK, Q901")

def stage2():
    "FPGA power rails"
    hw.expanders_start(); hw.fpga_power(False); time.sleep_ms(300)
    check("rail is off before the test", not Pin(hw.nPROG, Pin.IN, pull=None).value(), "", "FPGA 3.3 V already present: U504 enable, or back-feeding")
    v0 = hw.batt_volts() if 0x36 in hw.i2c.scan() else None
    hw.fpga_power(True); time.sleep_ms(50)
    check("3.3 V rail came up", Pin(hw.nPROG, Pin.IN, pull=None).value(), "", "U504, L502, a short on +3V3")
    if v0:
        time.sleep_ms(700); v = hw.batt_volts(); check("battery holds up", v0 - v < .25, "dropped %.0f mV" % ((v0 - v) * 1000), "a short on 1.1, 1.8 or 2.5 V")
    print("  Measure to GND now: 1.1 V at C512, 1.8 V at C514, 2.5 V at C516, 3.3 V at C510.")
    if not ask("  All within 3%, and nothing getting hot?"): raise Fail("rail voltage. Check: U505 (1.1), U506 (1.8), U507 (2.5), U504 (3.3)")
    time.sleep_ms(100); e = hw.exp.read()
    for b, n, h in ((hw.E_AOK, "port A protection", "U1103 9.6 V supply, Q105, U110"), (hw.E_BOK, "port B protection", "U1103 9.6 V supply, Q205, U210"), (hw.E_XOK, "aux protection", "U1103 9.6 V supply, Q1106")):
        check(n + " ready", e >> b & 1, "", h)

def stage3():
    "load the test design and check clocks"
    global fpga
    if not Pin(hw.PWR_EN).value(): hw.expanders_start(); hw.fpga_power(True); time.sleep_ms(100)
    j = hw.Jtag(); i = j.idcode()
    check("FPGA answers on JTAG", i == j.IDCODE, "0x%08X" % i, "U601 soldering, 3.3 V and 1.1 V rails, R605 to R608" if i in (0, 0xFFFFFFFF) else "a different FPGA size is fitted; rebuild the design for it")
    t = time.ticks_ms(); j.load("bringup.bit"); say("        design loaded in %d ms" % time.ticks_diff(time.ticks_ms(), t)); time.sleep_ms(20)
    check("DONE pin", Pin(hw.DONE, Pin.IN, pull=None).value(), "", "R604")
    f = fpga = hw.Fpga(); v = f.read(hw.R_ID); check("design ID over SPI", v == 0xB17A, "0x%04X" % v, "Y601 25 MHz oscillator, R617, SPI pins")
    for p in (0x0000, 0xFFFF, 0xA5C3, 0x3C5A):
        f.write(hw.R_SCRATCH, p); r = f.read(hw.R_SCRATCH); check("SPI pattern %04X" % p, r == p, "0x%04X" % r, "SPI signal quality")
    a, t = f.read(hw.R_UPTIME), time.ticks_us(); time.sleep_ms(2000); b, u = f.read(hw.R_UPTIME), time.ticks_us()
    near("25 MHz oscillator", ((b - a) & 0xFFFF) * 25000 / time.ticks_diff(u, t), 25, .2, "Y601", "MHz")
    d2, d3, ax, irq = Pin(hw.F_D2, Pin.OUT, value=0), Pin(hw.F_D3, Pin.OUT, value=0), Pin(hw.F_AUX, Pin.OUT, value=0), Pin(hw.F_IRQ, Pin.IN, pull=None)
    for k in range(3):
        d2(k == 0); d3(k == 1); ax(k == 2); r = f.read(hw.R_MCU) >> 1 & 7; check("MCU line %s" % ("D2", "D3", "AUX")[k], r == 1 << k, "0x%X" % r, "U901 or U601 soldering")
    for k in (1, 0):
        f.write(hw.R_MCU, k); check("MCU line IRQ = %d" % k, irq.value() == k, "", "U901 or U601 soldering")

def need():
    if fpga is None or fpga.read(hw.R_ID) != 0xB17A: stage3()
    return fpga

def stage4():
    "memory, configuration flash, USB PHY"
    f = need()
    def fl(tx, n):
        r = []
        def bit(d): f.write(hw.R_FLASH, d); f.write(hw.R_FLASH, 2 | d); v = f.read(hw.R_FLASH) & 1; f.write(hw.R_FLASH, d); return v
        f.write(hw.R_FLASH, 0)
        for k in range(7, -1, -1): bit(tx >> k & 1)
        for _ in range(n):
            v = 0
            for _ in range(8): v = v << 1 | bit(0)
            r.append(v)
        f.write(hw.R_FLASH, 4); return r
    fl(0xAB, 0); i = fl(0x9F, 3); check("flash chip ID", i == [0xEF, 0x40, 0x18], " ".join("%02X" % x for x in i), "U602, R610 to R615")
    def ram(lat):
        f.write(hw.R_HRLAT, lat); f.write(hw.R_HR, 1); t = time.ticks_ms()
        while f.read(hw.R_HR) != 1:
            if time.ticks_diff(time.ticks_ms(), t) > 10000: raise Fail("memory test did not finish. Check: Y601 clock")
            time.sleep_ms(20)
        return f.read(hw.R_HRERR)
    n = ram(11); i = f.read(hw.R_HRID); check("HyperRAM answers", i not in (0, 0xFFFF) and i & 15 == 6, "ID 0x%04X" % i, "U1001 soldering, 1.8 V rail")
    if n:                             # wrong latency setting looks like total failure, so try the neighbours
        for lat in (10, 12, 9, 13, 14, 15):
            if ram(lat) == 0: n = 0; say("  note  memory works with latency setting %d, not 11: tell the FPGA design" % lat); break
        else: n = ram(11)
    check("HyperRAM 8 MB test", n == 0, "%s errors" % (n if n < 65535 else "65535 or more"), "U1001 data lines, C1001 to C1003")
    f.write(hw.R_USB, 1); time.sleep_ms(50); k = f.read(hw.R_ULPI_KHZ); near("USB PHY clock", k / 1000, 60, .5, "U802, Y801 24 MHz, R807, R808", "MHz")
    v, p = f.read(hw.R_USBVID), f.read(hw.R_USBPID); check("USB PHY ID", (v, p) == (0x0424, 0x0007), "%04X:%04X" % (v, p), "ULPI lines between U802 and U601"); f.write(hw.R_USB, 0)

def port_test(name):
    f = need(); p = hw.Port(f, name); s = 100 if name == "A" else 200; q = 300 if name == "A" else 400
    p.off(); check("port %s I2C idle" % name, p.bus.idle(), "", "R%d, R%d pull-ups" % (s + 33, s + 34))
    for a, n in ((0x40, "current monitor U%d" % (q + 3)), (0x60, "DAC U%d" % (q + 4))): check(n, p.bus.ping(a), "", "soldering")
    b = p.bus.read(0x40, 0xFE); check("monitor ID", b == b"\x54\x49", "%02X%02X" % (b[0], b[1]), "U%d" % (q + 3))
    try:
        p.settle(1.8)
        for v in (1.8, 3.3, 5.0):      # upwards only: the converter cannot pull its output down
            p.switch(0); p.set_volts(v); p.enable(1); time.sleep_ms(30)
            near("port %s converter at %.1f V" % (name, v), p.converter_volts(), v, 5, "U%d, L%d, R%d to R%d" % (q + 1, q + 1, q + 2, q + 4))
            p.switch(1); time.sleep_ms(20); near("port %s output at %.1f V" % (name, v), p.volts(), v, 5, "U%d switch, or a short on the port" % (q + 2))
            a = p.amps(); check("port %s idle current" % name, abs(a) < .02, "%.1f mA" % (a * 1000), "a level shifter fitted wrongly on port " + name)
        check("port %s no fault" % name, not p.faulted(), "", "U%d" % (q + 2))
        p.reset(0); time.sleep_ms(2); check("pull-up expander U%d" % (s + 9), p.bus.ping(0x20), "", "soldering")
        print("  Measure port %s: pin 1 (square pad) to pin 2 should be 5.0 V." % name)
        if not ask("  Correct?"): raise Fail("port voltage at the connector. Check: Q%d and its gate voltage (9.6 V)" % (s + 6))
    finally:
        p.off()

def stage5():
    "port A and B supplies (nothing plugged in)"
    if not ask("  Nothing connected to port A or B?"): raise Fail("unplug both ports first")
    port_test("A"); port_test("B")

def stage6():
    "port signals (ribbon cable from port A to port B)"
    f = need(); p = hw.Port(f, "A")
    if not ask("  Straight 20-way ribbon cable fitted between ports A and B, nothing else?"): raise Fail("fit the cable first")
    try:
        p.off(); p.settle(3.3); p.set_volts(3.3); p.enable(1); time.sleep_ms(30); p.switch(1); time.sleep_ms(50)
        near("cable carries port A power", hw.Port(f, "B").volts(), 3.3, 6, "the cable, Q206")
        for src, d in (("A", 0x00FF), ("B", 0xFF00)):
            so, si = (0, 8) if src == "A" else (8, 0)
            f.write(hw.R_OUT, 0); f.write(hw.R_DIR, d); time.sleep_ms(2); bad = []
            for v in [0, 255] + [1 << k for k in range(8)] + [255 ^ 1 << k for k in range(8)]:
                f.write(hw.R_OUT, v << so); time.sleep_ms(1); r = f.read(hw.R_IN) >> si & 255
                if r != v: bad.append("sent %02X got %02X" % (v, r))
            f.write(hw.R_DIR, 0); check("8 signals %s to %s" % (src, "B" if src == "A" else "A"), not bad, "; ".join(bad[:4]), "the failing bits show the pin: IO0 is bit 0")
    finally:
        f.write(hw.R_DIR, 0); f.write(hw.R_OUT, 0); p.off()

def stage7():
    "expansion connector (nothing plugged in)"
    f = need(); check("no adapter fitted", hw.exp.get(hw.E_nPRES), "", "unplug the adapter")
    try:
        hw.exp.put(hw.E_XVA, 1); hw.exp.put(hw.E_XVB, 1); hw.exp.put(hw.E_XEN, 1); time.sleep_ms(50)
        check("expansion supply on", hw.exp.get(9), "", "U1102, L1101")
        print("  Measure J1101 pin 1 to pin 7 (back of the board): should be 3.3 V.")
        if not ask("  Correct?"): raise Fail("expansion supply. Check: U1102, Q1101, R1102 to R1105")
        def rd(): return [f.read(hw.R_XIN + k) for k in range(4)]
        f.write(hw.R_X, 0); time.sleep_ms(2); r = rd(); check("all 56 lines low when released", not any(r), " ".join("%04X" % x for x in r), "a line shorted to 3.3 V")
        bad = []
        for k in range(56):
            f.write(hw.R_X, 0x8040 | k); time.sleep_us(50); r = rd(); w = [0] * 4; w[k >> 4] = 1 << (k & 15)
            if r != w:
                hi = [i for i in range(56) if r[i >> 4] >> (i & 15) & 1]
                bad.append("X%d %s" % (k, "stuck low" if k not in hi else "shorted to " + ",".join("X%d" % i for i in hi if i != k)))
        check("56 lines, no shorts", not bad, "; ".join(bad[:6]), "J1101 or U601 solder bridges")
    finally:
        f.write(hw.R_X, 0); hw.exp.start(0, 0xFFFF & ~7)

STAGES = (("1", stage1), ("b", buttons), ("s", screen), ("2", stage2), ("3", stage3), ("4", stage4), ("5", stage5), ("6", stage6), ("7", stage7))
def run(fn):
    global fpga
    say("\n== %s" % (getattr(fn, "title", None) or fn.__name__))
    try:
        fn(); say("  PASSED"); return True
    except (Fail, OSError, KeyboardInterrupt) as e:
        say("  STOPPED:", "I2C error, a chip stopped answering" if isinstance(e, OSError) else e or "interrupted")
    except Exception as e:
        sys.print_exception(e); say("  STOPPED: program error", repr(e))
    hw.all_off(); fpga = None; say("  FPGA and ports are now OFF."); return False
def menu():
    names = {"1": "ESP32, I2C chips, battery, USB-C", "b": "buttons", "s": "screen", "2": "FPGA power rails", "3": "load test design, clocks", "4": "memory, flash, USB PHY",
             "5": "port A and B supplies", "6": "port signals (ribbon cable A to B)", "7": "expansion connector"}
    while True:
        print("\nbitjig bring-up. Do the stages in this order:")
        for k, _ in STAGES: print("  %s  %s" % (k, names[k]))
        print("  0  switch everything off    q  quit"); c = input("> ").strip().lower()
        if c == "q": hw.all_off(); return
        if c == "0": hw.all_off(); globals()["fpga"] = None; print("  off")
        for k, fn in STAGES:
            if c == k: run(fn)
