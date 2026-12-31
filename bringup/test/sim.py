# Simulated bitjig: runs the real bring-up scripts on a PC with the Unix port of MicroPython.
import sys, time as _t
FAULT = {}; now = [0.0]; OUT = []
class T:                                   # fast virtual time
    @staticmethod
    def sleep_ms(n): step(n)
    @staticmethod
    def sleep_us(n): step(n / 1000)
    @staticmethod
    def ticks_ms(): return int(now[0])
    @staticmethod
    def ticks_us(): return int(now[0] * 1000)
    @staticmethod
    def ticks_diff(a, b): return a - b
timers = []
def step(ms):
    e = now[0] + ms
    while now[0] < e:
        d = min(50, e - now[0]); now[0] += d; F.tick(d)
        for t in timers: t.tick(d)
class Timer:
    PERIODIC = 1
    def __init__(s, n): s.p = 0
    def init(s, period, mode, callback): s.p, s.cb, s.a = period, callback, 0; timers.append(s)
    def tick(s, d):
        s.a += d
        if s.a >= s.p: s.a = 0; s.cb(s)
    def deinit(s): timers.remove(s)
lvl = {}; mode = {}
def level(n):                              # what a pin reads when it is an input
    if n == 42: return 1 if F.pwr and FAULT.get("rail") != "dead" else 0
    if n == 48: return int(F.pwr and F.conf)
    if n == 41: return tap.tdo
    if n == 3: return F.reg.get(14, 0) & 1 if F.conf else 0
    return lvl.get(n, 0)
class Pin:
    IN, OUT = 0, 1
    def __init__(s, n, m=None, pull=None, value=None):
        s.n = n
        if m is not None: mode[n] = m
        if value is not None: s(value)
    def __call__(s, v=None):
        if v is None: return lvl.get(s.n, 0) if mode.get(s.n) == 1 else level(s.n)
        v = int(bool(v)); old = lvl.get(s.n, 0); lvl[s.n] = v
        if s.n == 45: F.power(v)
        if s.n == 38 and v and not old: tap.clock(lvl.get(39, 0), lvl.get(40, 0))
        if s.n == 38 and old and not v: tap.fall()
        if s.n in (9, 10, 11, 12, 14, 38, 39, 40, 47) and v and not F.pwr: OUT.append("BACKFEED pin %d" % s.n)
    value = __call__
class Tap:
    N = dict(tlr=("rti", "tlr"), rti=("rti", "sdr"), sdr=("cdr", "sir"), cdr=("shd", "e1d"), shd=("shd", "e1d"), e1d=("pd", "ud"), pd=("pd", "e2d"), e2d=("shd", "ud"), ud=("rti", "sdr"),
             sir=("cir", "tlr"), cir=("shi", "e1i"), shi=("shi", "e1i"), e1i=("pi", "ui"), pi=("pi", "e2i"), e2i=("shi", "ui"), ui=("rti", "sdr"))
    def __init__(s): s.st = "tlr"; s.ir = 0xE0; s.sh = 0; s.tdo = 0; s.n = 0; s.stat = 0; s.seq = []; s.bits = bytearray(); s.acc = 0; s.k = 0
    def clock(s, tms, tdi):
        if not F.pwr: return
        st = s.st
        if st == "cdr": s.sh = (0 if FAULT.get("jtag") else 0x41111043) if s.ir == 0xE0 else s.stat if s.ir == 0x3C else 0; s.w = 32
        elif st == "cir": s.sh = 0; s.w = 8
        elif st == "shd" and s.ir == 0x7A: s.bit(tdi)
        elif st in ("shd", "shi"): s.sh = s.sh >> 1 | tdi << s.w - 1
        elif st == "ui": pass
        s.st = s.N[st][tms]
        if s.st == "ui":
            s.ir = s.sh & 255; s.seq.append(s.ir)
            if s.ir == 0x0E: F.conf = False; s.stat &= ~(1 << 8)
            if s.ir == 0x7A: s.bits = bytearray(); s.k = 0
        if s.st == "ud" and s.ir == 0x7A: s.finish()
        if s.st == "tlr": s.ir = 0xE0
    def bit(s, b):
        s.acc = (s.acc << 1 | b) & 255; s.k += 1
        if s.k & 7 == 0: s.bits.append(s.acc)
    def fall(s): s.tdo = s.sh & 1
    def finish(s):
        d = open("bringup.bit", "rb").read(); d = d[d.find(b"\xff\xff\xbd\xb3"):]
        good = bytes(s.bits) == d and s.k & 7 == 0 and s.seq[-6:] == [0xC6, 0x0E, 0x3C, 0x46, 0x7A][-6:] or (bytes(s.bits) == d and 0xC6 in s.seq and 0x0E in s.seq and 0x46 in s.seq)
        if FAULT.get("bit"): good = False
        s.stat = 1 << 8 if good else 1 << 13 | 3 << 23; F.conf = good; F.reg = {}
class PBus:                                # I2C slaves on one port bus, decoded from the wires
    def __init__(s, name): s.name = name; s.scl = s.sda = 1; s.reset(); s.dac = 2048
    def reset(s): s.on = False; s.n = 0; s.by = 0; s.drv = 1; s.tx = None; s.ack = False; s.buf = []
    def wires(s, scl, sda):
        oscl, osda = s.scl, s.sda; s.scl, s.sda = scl, sda
        if oscl and scl:
            if osda and not sda: b = s.buf if s.on else []; s.on = True; s.n = 0; s.by = 0; s.drv = 1; s.tx = None; s.first = True; s.keep = b; s.buf = []
            elif sda and not osda: s.end(); s.reset()
        elif s.on and scl and not oscl:
            if s.n < 8:
                s.by = s.by << 1 | (sda & s.drv); s.n += 1
            else: s.n = 9; s.mack = not sda
        elif s.on and oscl and not scl:
            if s.n == 8:
                if s.tx is None:
                    ok = True
                    if s.first: s.addr = s.by >> 1; s.rd = s.by & 1; ok = s.has(s.addr); s.first = False; s.ok = ok
                    else: s.buf.append(s.by); ok = s.ok
                    s.drv = 0 if ok else 1; s.n = 8.5
                else: s.drv = 1; s.n = 8.5
            elif s.n == 9:
                s.n = 0; s.by = 0; s.drv = 1
                if s.ok and s.rd and (s.tx is None or s.mack):
                    if s.tx is None: s.tx = list(F.ina(s.name, s.keep[0] if s.keep else 0))
                    s.cur = s.tx.pop(0) if s.tx else 255
                elif s.tx is not None: s.tx = None; s.rd = 0
            if s.tx is not None and s.n < 8 and s.n == int(s.n): s.drv = s.cur >> 7 - s.n & 1
    def has(s, a): return a in (0x40, 0x60) and FAULT.get("i2c") != a or a == 0x20 and F.reg.get(6, 0) >> (4 if s.name == "A" else 5) & 1 and F.vport(s.name) > 1.6
    def end(s):
        if s.on and not s.first and s.ok and s.addr == 0x60 and len(s.buf) == 2: s.dac = (s.buf[0] & 15) << 8 | s.buf[1]
class Fpga:
    def __init__(s): s.pwr = 0; s.conf = False; s.reg = {}; s.idle = 0; s.vc = dict(A=0.0, B=0.0); s.bus = dict(A=PBus("A"), B=PBus("B")); s.up = 0; s.hr = 0; s.trip = 0; s.cable = False; s.spi_bits = []
    def power(s, v):
        if not v: s.conf = False; s.reg = {}
        s.pwr = v
    def set(s, n): d = s.bus[n].dac / 4095 * 3.3; return .5 * (1 + 511 / 61.9 + 511 / 487) - 511 / 487 * d
    def tick(s, d):
        s.up += d; s.idle += d
        if s.idle > 2000 and s.conf: s.trip = s.trip or s.reg.get(6, 0); s.reg = {2: s.reg.get(2, 0)}
        for n, b in (("A", 0), ("B", 2)):
            on = s.reg.get(6, 0) >> b & 1
            if on: s.vc[n] = max(s.set(n) * (.8 if FAULT.get("supply") == n else 1), s.vc[n] - 0)      # cannot pull down
            else: s.vc[n] *= 1 - d / 5000 if d < 5000 else 0
    def vport(s, n):
        v = s.vc[n] if s.reg.get(6, 0) >> (1 if n == "A" else 3) & 1 else 0
        if s.cable and n == "B": v = max(v, s.vport("A"))
        return v
    def ina(s, n, r):
        v = 0x5449 if r == 0xFE else int(s.vport(n) / 1.25e-3) if r == 2 else 40 if r == 1 else 0
        return bytes((v >> 8, v & 255))
    def write(s, r, v):
        s.idle = 0; s.reg[r] = v
        if r == 8:
            for n, k in (("A", 0), ("B", 2)): s.bus[n].wires(1 - (v >> k & 1), 1 - (v >> k + 1 & 1))
        if r == 0x20: s.hr = now[0] + 1500
        if r == 0x28: s.flash(v)
    def flash(s, v):
        if v & 4: s.spi_bits = []; return
        if v & 2: s.spi_bits.append(v & 1)
    def read(s, r):
        s.idle = 0; g = s.reg.get
        if not s.conf: return 0xFFFF
        if r == 0: return 0xB17A
        if r == 3: return 60010 if g(5) else 0
        if r == 4: return int(s.up * (1.01 if FAULT.get("osc") else 1.0)) & 0xFFFF
        if r == 7: return 0b1111
        if r == 8:
            v = 0
            for n, k in (("A", 0), ("B", 2)): b = s.bus[n]; v |= b.scl << k | (b.sda & b.drv) << k + 1
            return v
        if r == 11:
            o, d = g(10, 0), g(9, 0); v = o & d
            if s.cable and s.vport("B") > 1.6: v |= (o & d & 255) << 8 | (o & d) >> 8
            if FAULT.get("pin"): v &= ~(1 << 11)
            return v
        if r == 14: return (lvl.get(14, 0) | lvl.get(9, 0) << 1 | lvl.get(47, 0) << 2) << 1 | g(14, 0) & 1
        if 16 <= r <= 19:
            x = g(12, 0); v = 0
            if x >> 15 and x >> 6 & 1 and i2c.xon():
                k = x & 63; v = 1 << k
                if FAULT.get("short") and k in (20, 21): v = 3 << 20
            return v >> 16 * (r - 16) & 0xFFFF
        if r == 0x20: return 1 if now[0] >= s.hr else 2
        if r == 0x22: return 0 if g(0x21) == FAULT.get("lat", 11) and not FAULT.get("ram") else 0xFFFF
        if r == 0x23: return 0x0C86
        if r in (0x25, 0x26): return (0x0424, 0x0007)[r - 0x25] if g(5) else 0
        if r == 0x28:
            b = s.spi_bits; k = len(b) - 9
            if k < 0: return 0
            c = 0
            for i in b[:8]: c = c << 1 | i
            return 0xEF4018 >> 23 - k & 1 if c == 0x9F else 0
        return g(r, 0)
class SPI:
    def __init__(s, n, baudrate=0, polarity=0, phase=0, sck=None, mosi=None, miso=None): s.sck = sck.n; s.on = True
    def write(s, d):
        if s.sck == 38:
            for b in d: tap.bits.append(b)
            tap.k += 8 * len(d); step(len(d) / 1000)
        elif s.sck == 12:
            if not lvl.get(10) and len(d) == 3 and d[0] & 128: F.write(d[0] & 127, d[1] << 8 | d[2])
        else: LCD.append(len(d)); step(len(d) / 2500)
    def write_readinto(s, d, r): v = F.read(d[0]); r[2] = v >> 8; r[3] = v & 255; r[1] = 0xEE
    def deinit(s): s.on = False
LCD = []
class ADC:
    ATTN_11DB = 3
    def __init__(s, p, atten=0): s.n = p.n
    def read_uv(s): return int(1e6 * {4: F.vc["A"] / 2, 5: F.vc["B"] / 2, 1: .92, 2: .0}[s.n])
class I2C:
    def __init__(s, *a, **k): s.r = {0x20: bytearray(b"\xff\x3f\xff\xff\x00\x00\xff\xff"), 0x21: bytearray(8)}; s.r[0x21][6] = s.r[0x21][7] = 255; s.press = 0
    def scan(s): return [a for a in (0x20, 0x21, 0x36) if a != FAULT.get("i2c")]
    def xon(s): r = s.r[0x21]; return r[2] & 7 == 7 and r[6] & 7 == 0
    def writeto_mem(s, a, reg, d):
        if a == FAULT.get("i2c"): raise OSError(19)
        s.r[a][reg:reg + len(d)] = d
        if a == 0x20 and reg == 6 and (s.r[a][3] >> 1 & 3) != 1: OUT.append("CHARGER LIMIT wrong")
    def readfrom_mem(s, a, reg, n):
        if a == FAULT.get("i2c"): raise OSError(19)
        if a == 0x36: v = int((3.9 - (.4 if F.pwr and FAULT.get("rail") == "short" else .03 if F.pwr else 0)) / 78.125e-6) if reg == 2 else 80 << 8; return bytes((v >> 8, v & 255))
        if a == 0x20:
            v = 63
            if BUT: v ^= 1 << BUT[0] if (int(now[0]) // 200) % 2 else 0; BUT_step()
            return bytes((v | 0x80 | 0x40, 1))
        v = 1 << 3 | (3 << 6 if F.pwr else 0) | (1 << 8 if F.pwr else 0) | (1 << 9 if s.xon() else 0); return bytes((v & 255, v >> 8))
BUT = []; _p = [0]
def BUT_step():
    k = (int(now[0]) // 200) % 2
    if _p[0] and not k: BUT.pop(0)
    _p[0] = k
tap = Tap(); F = Fpga(); i2c = None
class M: pass
def install():
    global i2c
    m = M(); m.Pin, m.SPI, m.ADC, m.Timer = Pin, SPI, ADC, Timer
    def mk(*a, **k):
        global i2c; i2c = I2C(); return i2c
    m.I2C = mk; sys.modules["machine"] = m; sys.modules["time"] = T
