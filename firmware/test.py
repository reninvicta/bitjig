# SPDX-License-Identifier: AGPL-3.0-or-later
# Runs main.py against the simulated board from bringup/test:   micropython -X heapsize=64m test.py
import sys
sys.path[:0] = ["../bringup/test", "../bringup/esp32", "."]
import sim; sim.install()
import machine, hw, main
bad = []
def check(name, ok): print("ok   " if ok else "FAIL ", name); ok or bad.append(name)
check("report format", bytes(main.frame(3.3, 1.8, 3.9, 76, 5)) == bytes((0xA5, 0xE4, 0x0C, 0x08, 0x07, 0x3C, 0x0F, 76, 5, (0xA5 + 0xE4 + 0x0C + 8 + 7 + 0x3C + 0x0F + 76 + 5) & 255)))
frames = []; loaded = []
class Spi:
    def __init__(self, *a, **k): pass
    def write(self, d): frames.append(bytes(d))
main.SPI = Spi
class FakeJtag:
    def load(self, path): loaded.append(path)
real = hw.Jtag; hw.Jtag = FakeJtag; slept = []; main.Board.sleep = lambda self: (self.stop(), slept.append(1))
b = main.Board(); b.start_fpga(); check("loads the FPGA", loaded == ["bitjig.bit"]); check("FPGA power is on", sim.F.pwr)
main.run(b, 5); check("reports every pass", len(frames) == 6 and all(len(f) == 10 and f[0] == 0xA5 and sum(f[:9]) & 255 == f[9] for f in frames))
sim.F.vc["A"] = 3.3; main.run(b, 1); check("port voltage is reported", abs((frames[-1][1] | frames[-1][2] << 8) - 3300) < 20)
low = hw.batt_volts; good = hw.S_nPG; hw.batt_volts = lambda: 3.0; read = hw.sup.read; hw.sup.read = lambda: read() | 1 << hw.S_nPG
main.run(b, 3); check("an empty battery switches off", slept == [1] and not sim.F.pwr); hw.batt_volts = low; hw.sup.read = read
b = main.Board(); b.start_fpga(); hw.sup.read = lambda: read() & ~main.BACK; main.run(b, 30); check("holding BACK switches off", slept == [1, 1] and not sim.F.pwr)
hw.sup.read = lambda: read() & ~main.OK; sim.F.pwr = 0; loaded.clear(); main.main(); check("holding OK stays in repair mode", not loaded and not sim.F.pwr); hw.sup.read = read
class Broken:
    def load(self, path): raise hw.Fail("FPGA rejected the design")
hw.Jtag = Broken
try: main.main(); check("a failure is reported", False)
except hw.Fail: check("a failure switches everything off", not sim.F.pwr)
print("ALL PASSED" if not bad else "FAILED: %s" % bad); sys.exit(1 if bad else 0)
