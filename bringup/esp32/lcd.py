# Minimal driver for a 1.9 inch 170x320 ST7789 module
import time, framebuf
from machine import Pin, SPI
class Lcd:
    W, H, X0 = 170, 320, 35
    def __init__(self, reset):
        self.dc = Pin(18, Pin.OUT, value=0); self.cs = Pin(17, Pin.OUT, value=1)
        self.spi = SPI(2, baudrate=20000000, polarity=0, phase=0, sck=Pin(15), mosi=Pin(16), miso=None)
        self.buf = bytearray(self.W * self.H * 2); self.fb = framebuf.FrameBuffer(self.buf, self.W, self.H, framebuf.RGB565)
        reset(0); time.sleep_ms(20); reset(1); time.sleep_ms(150)
        for c, d, t in ((0x01, b"", 150), (0x11, b"", 120), (0x3A, b"\x55", 0), (0x36, b"\x00", 0), (0x21, b"", 0), (0x29, b"", 20)):
            self.cmd(c, d); time.sleep_ms(t)
    def cmd(self, c, d=b""):
        self.cs(0); self.dc(0); self.spi.write(bytes((c,))); self.dc(1)
        if d: self.spi.write(d)
        self.cs(1)
    @staticmethod
    def rgb(r, g, b):                 # the panel wants the high byte first
        v = (r & 0xF8) << 8 | (g & 0xFC) << 3 | b >> 3; return (v & 255) << 8 | v >> 8
    def show(self):
        a, b = self.X0, self.X0 + self.W - 1
        self.cmd(0x2A, bytes((a >> 8, a & 255, b >> 8, b & 255))); self.cmd(0x2B, bytes((0, 0, (self.H - 1) >> 8, (self.H - 1) & 255))); self.cmd(0x2C, self.buf)
