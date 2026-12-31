# bitjig hardware access. Pin numbers come from the routed board (rev 0.1).
import time
from machine import Pin, I2C, ADC, SPI

class Fail(Exception):
    pass

# ---- pins -----------------------------------------------------------------
PWR_EN, USB_SEL, nBL = 45, 46, 21
TCK, TMS, TDI, TDO, nPROG, DONE = 38, 39, 40, 41, 42, 48
F_SCK, F_MOSI, F_MISO, F_CS, F_D2, F_D3, F_IRQ, F_AUX = 12, 11, 13, 10, 14, 9, 3, 47
F_PINS = (F_SCK, F_MOSI, F_MISO, F_CS, F_D2, F_D3, F_AUX, TCK, TMS, TDI)

i2c = I2C(0, scl=Pin(7), sda=Pin(8), freq=100000)

class Expander:                       # TCA6416A
    def __init__(self, bus, addr):
        self.bus, self.addr, self.out, self.dir = bus, addr, 0, 0xFFFF
    def start(self, out, dir_):       # output values first, then direction, so nothing glitches
        self.out, self.dir = out, dir_
        self.bus.writeto_mem(self.addr, 2, bytes((out & 255, out >> 8)))
        self.bus.writeto_mem(self.addr, 6, bytes((dir_ & 255, dir_ >> 8)))
    def put(self, bit, val):
        self.out = (self.out & ~(1 << bit)) | (bool(val) << bit)
        self.bus.writeto_mem(self.addr, 2, bytes((self.out & 255, self.out >> 8)))
    def read(self):
        b = self.bus.readfrom_mem(self.addr, 0, 2)
        return b[0] | b[1] << 8
    def get(self, bit):
        return self.read() >> bit & 1

sup = Expander(i2c, 0x20)             # buttons, charger, screen reset, LED
exp = Expander(i2c, 0x21)             # expansion supply, protection status
BTN = ("UP", "DOWN", "LEFT", "RIGHT", "OK", "BACK")
S_nCHG, S_nPG, S_nALRT, S_EN1, S_EN2, S_LCDRST, S_LEDK, S_INITN = 6, 7, 8, 9, 10, 11, 12, 13
E_XEN, E_XVA, E_XVB, E_nPRES, E_AOK, E_BOK, E_XOK = 0, 1, 2, 3, 6, 7, 8

def expanders_start():
    # charger input limit 500 mA (EN1=1, EN2=0), screen in reset, LED off
    sup.start(1 << S_EN1 | 1 << S_LEDK, 0xFFFF & ~(1 << S_EN1 | 1 << S_EN2 | 1 << S_LCDRST | 1 << S_LEDK))
    exp.start(0, 0xFFFF & ~7)

def led(on):
    sup.put(S_LEDK, not on)

def adc_volts(pin, n=16):
    a = ADC(Pin(pin), atten=ADC.ATTN_11DB)
    return sum(a.read_uv() for _ in range(n)) / n / 1e6

def gauge(reg):
    b = i2c.readfrom_mem(0x36, reg, 2)
    return b[0] << 8 | b[1]

def batt_volts():
    return gauge(2) * 78.125e-6

# ---- FPGA power -------------------------------------------------------------
def fpga_power(on):
    if not on:                        # let go of every FPGA pin first, or it is fed through them
        for p in F_PINS:
            Pin(p, Pin.IN, pull=None)
        Pin(nPROG, Pin.IN, pull=None)
    Pin(PWR_EN, Pin.OUT, value=1 if on else 0)

def all_off():
    fpga_power(False)
    Pin(nBL, Pin.OUT, value=1)
    try:
        exp.start(0, 0xFFFF & ~7)
    except OSError:
        pass

# ---- registers inside the test design ----------------------------------------
class Fpga:
    def __init__(self):
        self.cs = Pin(F_CS, Pin.OUT, value=1)
        self.spi = SPI(1, baudrate=5000000, polarity=0, phase=0, sck=Pin(F_SCK), mosi=Pin(F_MOSI), miso=Pin(F_MISO))
    def write(self, reg, val):
        self.cs(0); self.spi.write(bytes((0x80 | reg, val >> 8 & 255, val & 255))); self.cs(1)
    def read(self, reg):
        r = bytearray(4)
        self.cs(0); self.spi.write_readinto(bytes((reg, 0, 0, 0)), r); self.cs(1)
        return r[2] << 8 | r[3]

R_ID, R_SCRATCH, R_ULPI_KHZ, R_UPTIME, R_USB, R_PWR, R_STATUS, R_I2C = 0, 2, 3, 4, 5, 6, 7, 8
R_DIR, R_OUT, R_IN, R_X, R_AUX, R_MCU, R_XIN = 9, 10, 11, 12, 13, 14, 16
R_HR, R_HRLAT, R_HRERR, R_HRID, R_HRCR, R_USBVID, R_USBPID, R_FLASH = 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x28

class PortBus:
    """I2C on a port's private bus, driven through the FPGA registers."""
    def __init__(self, f, port):
        self.f, self.sh, self.v = f, 0 if port == "A" else 2, 0
    def _set(self, scl, sda):         # 1 = released, 0 = pulled low
        self.f.write(R_I2C, ((not scl) | (not sda) << 1) << self.sh)
    def _sda(self):
        return self.f.read(R_I2C) >> self.sh + 1 & 1
    def idle(self):
        self._set(1, 1); return self.f.read(R_I2C) >> self.sh & 3 == 3
    def _start(self):
        self._set(1, 1); self._set(1, 0); self._set(0, 0)
    def _stop(self):
        self._set(0, 0); self._set(1, 0); self._set(1, 1)
    def _wr(self, b):
        for i in range(7, -1, -1):
            d = b >> i & 1; self._set(0, d); self._set(1, d); self._set(0, d)
        self._set(0, 1); self._set(1, 1); ack = not self._sda(); self._set(0, 1)
        return ack
    def _rd(self, ack):
        b = 0; self._set(0, 1)
        for _ in range(8):
            self._set(1, 1); b = b << 1 | self._sda(); self._set(0, 1)
        self._set(0, not ack); self._set(1, not ack); self._set(0, not ack); self._set(0, 1)
        return b
    def ping(self, addr):
        self._start(); a = self._wr(addr << 1); self._stop(); return a
    def write(self, addr, data):
        self._start(); ok = self._wr(addr << 1)
        for b in data:
            ok = ok and self._wr(b)
        self._stop()
        if not ok:
            raise Fail("no answer from I2C address 0x%02X on the port bus" % addr)
    def read(self, addr, reg, n=2):
        self._start(); ok = self._wr(addr << 1) and self._wr(reg)
        self._start(); ok = ok and self._wr(addr << 1 | 1)
        r = [self._rd(i < n - 1) for i in range(n)] if ok else None
        self._stop()
        if not ok:
            raise Fail("no answer from I2C address 0x%02X on the port bus" % addr)
        return bytes(r)

class Port:
    # port voltage = 0.5*(1 + 511/61.9 + 511/487) - (511/487)*Vdac, DAC reference is the 3.3 V rail
    TOP, SLOPE = 0.5 * (1 + 511 / 61.9 + 511 / 487), 511 / 487
    def __init__(self, f, name):
        self.f, self.name, self.bus = f, name, PortBus(f, name)
        self.b0 = 0 if name == "A" else 2; self.rst = 4 if name == "A" else 5
        self.vmon = 4 if name == "A" else 5; self.fault_bit = 0 if name == "A" else 1
    def _pwr(self, bit, on):
        v = self.f.read(R_PWR); self.f.write(R_PWR, v | 1 << bit if on else v & ~(1 << bit))
    def set_volts(self, v):
        if not 1.7 <= v <= 5.1:
            raise ValueError("port voltage must be 1.7 to 5.1 V")
        c = min(4095, max(0, int((self.TOP - v) / self.SLOPE / 3.3 * 4095 + .5)))
        self.bus.write(0x60, bytes((c >> 8, c & 255)))
    def enable(self, on): self._pwr(self.b0, on)
    def switch(self, on): self._pwr(self.b0 + 1, on)
    def reset(self, on): self._pwr(self.rst, not on)
    def converter_volts(self): return adc_volts(self.vmon) * 2
    def volts(self):
        b = self.bus.read(0x40, 2); return (b[0] << 8 | b[1]) * 1.25e-3
    def amps(self):
        b = self.bus.read(0x40, 1); v = b[0] << 8 | b[1]
        return (v - 65536 if v & 0x8000 else v) * 2.5e-6 / 0.1
    def faulted(self): return not (self.f.read(R_STATUS) >> self.fault_bit & 1)
    def off(self):
        self.switch(0); self.enable(0); self.reset(1)
    def settle(self, v, limit=60):    # wait for a higher voltage left over from before to drain away
        t = time.ticks_ms()
        while self.converter_volts() > v * 1.02 or self.volts() > v * 1.02:
            if time.ticks_diff(time.ticks_ms(), t) > limit * 1000:
                raise Fail("port %s voltage did not fall. Is something else powering it?" % self.name)
            time.sleep_ms(200)

# ---- FPGA loading over JTAG ----------------------------------------------------
class Jtag:
    IDCODE = 0x41111043               # LFE5U-25F
    def __init__(self):
        self.tck = Pin(TCK, Pin.OUT, value=0); self.tms = Pin(TMS, Pin.OUT, value=1)
        self.tdi = Pin(TDI, Pin.OUT, value=1); self.tdo = Pin(TDO, Pin.IN)
        self.go("11111" "0")          # reset, then run-test/idle
    def clk(self, tms, tdi=1):
        self.tms(tms); self.tdi(tdi); r = self.tdo(); self.tck(1); self.tck(0); return r
    def go(self, bits):
        for b in bits:
            self.clk(b == "1")
    def _shift(self, val, n):         # LSB first, leaves via exit1
        r = 0
        for i in range(n):
            r |= self.clk(i == n - 1, val >> i & 1) << i
        return r
    def ir(self, code):
        self.go("1100"); self._shift(code, 8); self.go("10")
    def dr(self, val, n):
        self.go("100"); r = self._shift(val, n); self.go("10"); return r
    def idle(self, n):
        for _ in range(n):
            self.clk(0)
    def idcode(self):
        self.ir(0xE0); return self.dr(0, 32)
    def status(self):
        self.ir(0x3C); return self.dr(0, 32)
    def load(self, path, progress=None):
        """Loads into the FPGA's working memory. The flash chip is not touched."""
        f = open(path, "rb"); head = f.read(512); i = head.find(b"\xff\xff\xbd\xb3")
        if i < 0:
            f.close(); raise Fail("%s is not an ECP5 bitstream" % path)
        f.seek(i)
        self.ir(0xC6); self.dr(0, 8); self.idle(200); time.sleep_ms(2)      # enable programming
        self.ir(0x0E); self.dr(1, 8); self.idle(20)                         # clear memory
        for _ in range(100):
            time.sleep_ms(10)
            if not self.status() >> 12 & 1:
                break
        else:
            f.close(); raise Fail("FPGA stayed busy while clearing its memory")
        self.ir(0x46); self.dr(1, 8)                                        # start address
        self.ir(0x7A); self.go("100")                                       # burst write
        spi = SPI(2, baudrate=8000000, polarity=0, phase=0, sck=Pin(TCK), mosi=Pin(TDI), miso=Pin(TDO))
        buf = f.read(4096); sent = 0
        while True:
            nxt = f.read(4096)
            if nxt:
                spi.write(buf); sent += len(buf); buf = nxt
                if progress: progress(sent)
            else:
                spi.write(memoryview(buf)[:-1]); break
        f.close(); spi.deinit()
        self.tck = Pin(TCK, Pin.OUT, value=0); self.tdi = Pin(TDI, Pin.OUT, value=1); self.tdo = Pin(TDO, Pin.IN)
        for k in range(7, -1, -1):
            self.clk(k == 0, buf[-1] >> k & 1)                              # last byte ends the shift
        self.go("10"); self.idle(100)
        s = self.status()
        self.ir(0x26); self.idle(200); self.ir(0xFF); self.idle(100)        # leave programming mode
        if not s >> 8 & 1 or s >> 13 & 1:
            raise Fail("FPGA rejected the design: status 0x%08X, error code %d" % (s, s >> 23 & 7))
        return s
