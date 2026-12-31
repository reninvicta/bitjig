import sys; sys.path.insert(0, "../test"); sys.path.insert(0, ".")
import sim, builtins; sim.install(); import os
import boot, hw, bringup as b
b.LOG = "/tmp/results.txt"; waits = [3000]; ans = ["y"]
lost = [0]
def inp(q):                               # the person takes 3 s: port power must survive the FPGA's 2 s cut-off
    p = sim.F.reg.get(6, 0); print(q, ans[0]); sim.step(waits[0])
    if sim.F.reg.get(6, 0) != p: lost[0] += 1; print("PORT POWER LOST WHILE WAITING")
    return ans[0]
b.input = inp
res = []
def case(name, fn, want, **f):
    sim.FAULT.clear(); sim.FAULT.update(f); r = b.run(fn); ok = r == want
    safe = r or (not sim.F.pwr and not sim.F.reg.get(6, 0)); res.append((name, ok and safe)); print("---- %s: %s%s" % (name, "as expected" if ok else "UNEXPECTED", "" if safe else ", NOT SAFE"))
case("1 good", b.stage1, True)
sim.BUT[:] = [0, 1, 2, 3, 4, 5]; case("buttons", b.buttons, True); case("buttons dead", b.buttons, False)
case("screen", b.screen, True); print("lcd bytes", sum(sim.LCD))
case("2 good", b.stage2, True); case("3 good", b.stage3, True); case("4 good", b.stage4, True); case("5 good", b.stage5, True)
sim.F.cable = True; case("6 good", b.stage6, True); sim.F.cable = False; case("7 good", b.stage7, True); hw.all_off()
case("dead expander", b.stage1, False, i2c=0x21); case("short on a rail", b.stage2, False, rail="short"); case("rail dead", b.stage2, False, rail="dead")
case("no JTAG", b.stage3, False, jtag=1); case("bad bitstream", b.stage3, False, bit=1); case("oscillator 1% off", b.stage3, False, osc=1)
case("RAM dead", b.stage4, False, ram=1); case("RAM other latency", b.stage4, True, lat=13)
case("port B supply low", b.stage5, False, supply="B"); case("DAC missing", b.stage5, False, i2c=0x60)
sim.F.cable = True; case("broken pin", b.stage6, False, pin=1); sim.F.cable = False
case("expansion short", b.stage7, False, short=1); ans[0] = "n"; case("user says no", b.stage5, False)
print("\nwarnings from the simulated board:", set(sim.OUT)); print("\n".join("%-22s %s" % (n, "pass" if o else "*** WRONG") for n, o in res)); print("ALL AS EXPECTED" if all(o for _, o in res) and not sim.OUT and not lost[0] else "PROBLEMS")
