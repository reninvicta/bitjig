// SPDX-License-Identifier: AGPL-3.0-or-later
// Checks every operation of the FPGA core, including the ways it should fail.
#include "board.hpp"
#include <cmath>
static int bad = 0, good = 0;
#define CHECK(x) do { if (x) good++; else { bad++; printf("  FAILED line %d: %s\n", __LINE__, #x); } } while (0)
static Bytes i2c_read(int reg, int n) { Bytes s{0, 0, 2, 0xA0, 2, uint8_t(reg), 0, 0, 2, 0xA1}; for (int i = 0; i < n; i++) { s.push_back(3); s.push_back(i == n - 1); } s.push_back(1); s.push_back(0); return s; }
int main() {
    setvbuf(stdout, nullptr, _IONBF, 0);
    { Board b(false); puts("refuses to act until a register has been read");
      b.xfer(2, 0x24, {1, 0, 0, 0}); CHECK(b.status == 4); b.xfer(0x30, 0, {1}); CHECK(b.status == 4); CHECK(b.rd(0) == 0xB17A0001); CHECK(b.rd(0x24) == 0); b.wr(0x24, 1); CHECK(b.status == 0 && b.rd(0x24) == 1); }
    { Board b; puts("registers and framing");
      CHECK(b.rd(0) == 0xB17A0001); CHECK(b.rd(8) == 60000000); CHECK(b.rd(0xC) == 32768); CHECK(b.rd(0x20) == 0);
      b.wr(0x28, 0x1234); CHECK(b.rd(0x28) == 0x1234);
      b.xfer(0x77, 0, {1, 2, 3}); CHECK(b.status == 1); b.xfer(2, 0x28, {1}); CHECK(b.status == 2); b.xfer(1, 0x102); CHECK(b.status == 2); CHECK(b.rd(0) == 0xB17A0001);
      Bytes big(1025, 0); b.xfer(0x30, 0, big); CHECK(b.status == 2); CHECK(b.rd(0) == 0xB17A0001);
      b.send({0x00, 1, 2, 3}); b.send(Board::cmd(1, 0)); bool silent = false; try { b.recv(20000); } catch (...) { silent = true; } CHECK(silent);
      b.reset(); CHECK(b.rd(0) == 0xB17A0001); CHECK(b.rd(0x28) == 0); }
    { Board b; puts("GPIO and the level shifter order");
      b.wr(0x24, 1); b.wr(0x2C, 0x55); b.wr(0x28, 0xFF); b.run(50); CHECK((b.rd(0x30) & 0xFF) == 0x55); CHECK(b.t->pin_dir == 0xFF);
      b.wr(0x28, 0); b.run(50); CHECK(b.t->pin_dir == 0 && b.t->pin_oe == 0); CHECK((b.rd(0x30) & 0xFF) == 0xFF); CHECK(b.contention == 0); }
    { Board b; puts("UART");
      b.wr(0x24, 2); b.wr(0x40, 60000000 / 1000000 - 1); b.run(4000); Bytes m; for (int i = 0; i < 900; i++) m.push_back(i * 37); b.xfer(0x10, 0, m); CHECK(b.status == 0);
      b.run(700000); Bytes r; while (true) { auto x = b.xfer(0x11, 300); if (x.empty()) break; CHECK(x.size() <= 300); r.insert(r.end(), x.begin(), x.end()); } CHECK(r == m); CHECK((b.rd(0x10) >> 4 & 3) == 0);
      for (uint32_t c : {1u, 3u, 4u, 7u}) { b.wr(0x40, 59 | c << 16); b.run(4000); b.xfer(0x10, 0, {0x00, 0xFF, 0xA5, 0x31}); b.run(8000); auto x = b.xfer(0x11, 99); CHECK((x == Bytes{0x00, 0xFF, 0xA5, 0x31})); CHECK((b.rd(0x10) >> 5 & 1) == 0); }
      b.wr(0x40, 59); Bytes k(1024, 1); b.xfer(0x10, 0, k); CHECK(b.status == 0); b.xfer(0x10, 0, k); b.xfer(0x10, 0, k); CHECK(b.status == 3);
      b.run(2200000); CHECK((b.rd(0x44) >> 16) == 0); for (int i = 0; i < 3; i++) { b.xfer(0x10, 0, k); b.run(700000); } CHECK(b.rd(0x10) >> 4 & 1); b.wr(0x14, 0x10); CHECK(!(b.rd(0x10) >> 4 & 1)); }
    { Board b; puts("I2C");
      b.wr(0x24, 0x30); CHECK(b.rd(0x24) == 0x30);
      for (int div : {149, 36, 14}) { b.wr(0x48, div); auto r = b.xfer(0x20, 0, i2c_read(0x10, 16)); CHECK(r.size() == 23 && r.back() == 0); bool same = true; for (int i = 0; i < 16; i++) same &= r[5 + i] == b.ee.mem[0x10 + i]; CHECK(same); }
      auto w = b.xfer(0x20, 0, {0, 0, 2, 0xA0, 2, 0x20, 2, 0xDE, 2, 0xAD, 1, 0}); CHECK(w.back() == 0); CHECK(b.ee.mem[0x20] == 0xDE && b.ee.mem[0x21] == 0xAD);
      auto n = b.xfer(0x20, 0, {0, 0, 2, 0x22, 2, 0, 1, 0}); CHECK((n == Bytes{0, 1, 0xFF, 0, 3})); CHECK(b.xfer(0x20, 0, i2c_read(0, 1)).back() == 0);
      b.ee.stretch = 9000; auto s = b.xfer(0x20, 0, i2c_read(0x10, 4)); CHECK(s.back() == 0 && s[5] == b.ee.mem[0x10] && s[8] == b.ee.mem[0x13]); b.ee.stretch = 0;
      b.stuck_scl = true; auto t = b.xfer(0x20, 0, {0, 0, 2, 0xA0, 1, 0}); CHECK(t.back() == 1); b.stuck_scl = false; b.run(2000); CHECK(b.xfer(0x20, 0, i2c_read(0x10, 2)).back() == 0);
      b.xfer(0x20, 0, {0}); CHECK(b.status == 2); b.xfer(0x20, 1, {0, 0}); CHECK(b.status == 2); CHECK(b.contention == 0); }
    { Board b; puts("port power through the internal bus");
      b.wr(0x20, 0x10); int code = int((0.5 * (1 + 511 / 61.9 + 511 / 487.0) - 3.3) / (511 / 487.0) / 3.3 * 4095 + .5); auto r = b.xfer(0x20, 2, {0, 0, 2, 0xC0, 2, uint8_t(code >> 8), 2, uint8_t(code), 1, 0}); CHECK(r.back() == 0);
      b.wr(0x20, 0x12); CHECK((b.t->power & 3) == 0); b.wr(0x20, 0x13); b.run(600000); CHECK(std::fabs(b.volts[0] - 3.3) < .02); CHECK(b.volts[1] < .01); b.run(100000); CHECK(std::abs(int(b.rd(0x34) & 0xFFFF) - 3300) < 20); CHECK((b.rd(0x38) & 0xFFFF) == 3900);
      auto v = b.xfer(0x20, 2, {0, 0, 2, 0x80, 2, 2, 0, 0, 2, 0x81, 3, 0, 3, 1, 1, 0}); CHECK(v.back() == 0 && std::abs((v[5] << 8 | v[6]) * 1.25e-3 - 3.3) < .02); CHECK(b.xfer(0x20, 3, {0, 0, 2, 0x80, 1, 0}).back() == 0); }
    { Board b; puts("SPI");
      b.wr(0x24, 4); for (int c : {29, 5, 2}) { b.wr(0x4C, c); CHECK((b.xfer(0x30, 0, {0x9F, 0, 0, 0}) == Bytes{0xFF, 0xEF, 0x40, 0x18})); b.xfer(0x30, 1, {0x03, 0x00, 0x12, 0x34}); auto a = b.xfer(0x30, 1, Bytes(1024, 0)), e = b.xfer(0x30, 0, Bytes(500, 0)); bool same = true; for (int i = 0; i < 1024; i++) same &= a[i] == Flash::at(0x1234 + i); for (int i = 0; i < 500; i++) same &= e[i] == Flash::at(0x1634 + i); CHECK(same); }
      b.run(100); CHECK(b.t->pin_out >> 3 & 1); b.wr(0x4C, 5 | 3 << 16); b.xfer(0x30, 0, {0}); CHECK((b.xfer(0x30, 0, {0x9F, 0, 0, 0}) == Bytes{0xFF, 0xEF, 0x40, 0x18})); b.wr(0x4C, 0); CHECK(b.rd(0x4C) == 2); CHECK(b.contention == 0); }
    { Board b; puts("JTAG");
      b.wr(0x24, 5); for (int d : {29, 2}) { b.wr(0x50, d); b.xfer(0x40, 9, {0x5F, 0xFF, 0x00, 0xFF}); // reset, idle, select, capture, shift
        Bytes p; for (int i = 0; i < 12; i++) { p.push_back(0); p.push_back(0xFF); } auto r = b.xfer(0x40, 96, p); uint32_t a = r[0] | r[1] << 8 | r[2] << 16 | uint32_t(r[3]) << 24, c = r[4] | r[5] << 8 | r[6] << 16 | uint32_t(r[7]) << 24, e = r[8] | r[9] << 8 | r[10] << 16 | uint32_t(r[11]) << 24; CHECK(a == 0x41111043); CHECK(c == 0x4BA00477); CHECK(e == 0xFFFFFFFF); }
      b.xfer(0x40, 9, {0, 0}); CHECK(b.status == 2); b.xfer(0x40, 0); CHECK(b.status == 2); }
    { Board b; puts("logic analyser");
      b.use_extern = true; b.wr(0x64, 5); b.wr(0x70, 1000); b.wr(0x74, 200); b.wr(0x6C, 1); b.wr(0x68, 0x00020002); b.extern_in = 0; b.wr(0x60, 1); b.run(3000); CHECK(b.rd(0x60) == 2);
      b.extern_in = 1; b.run(600); CHECK(b.rd(0x60) == 2); b.extern_in = 0; b.run(600); b.extern_in = 2; b.run(600); CHECK(b.rd(0x60) == 2); // level alone and edge alone are not enough
      b.extern_in = 3; for (int i = 0; i < 1300; i++) { b.run(6); if (i % 50 == 49) b.extern_in ^= 0x8000; } CHECK(b.rd(0x60) == 4); CHECK(b.rd(0x78) == 1000);
      auto r = b.xfer(0x50, 1000u << 16); auto at = [&](int i) { return r[2 * i] | r[2 * i + 1] << 8; }; CHECK(r.size() == 2000); CHECK(at(199) == 2 && at(200) == 3); int f = 0; for (int i = 201; i < 1000; i++) if (at(i) != at(i - 1)) { if (f) CHECK(i - f == 50); f = i; } CHECK(f > 900);
      auto part = b.xfer(0x50, 150 | 100u << 16); CHECK(Bytes(r.begin() + 300, r.begin() + 500) == part); b.xfer(0x50, 950 | 51u << 16); CHECK(b.status == 2);
      b.wr(0x64, 0); b.wr(0x6C, 0); b.wr(0x68, 0); b.wr(0x74, 0); b.wr(0x70, 32768); b.wr(0x60, 1); b.run(33000); CHECK(b.rd(0x60) == 4); CHECK(b.xfer(0x50, 16384 | 16384u << 16).size() == 32768);
      b.wr(0x6C, 0x4); b.wr(0x60, 1); b.run(500); CHECK(b.rd(0x60) == 2); b.wr(0x60, 4); b.run(40000); CHECK(b.rd(0x60) == 4); b.wr(0x60, 1); b.run(300); b.wr(0x60, 2); CHECK(b.rd(0x60) == 4); uint32_t c = b.rd(0x78); CHECK(c > 250 && c < 1000); }
    { Board b; puts("safety timer (3 s of simulated time, twice)");
      b.wr(0x24, 1); b.wr(0x2C, 0xFF); b.wr(0x28, 0xFF); b.wr(0x20, 0x13); b.run(200); CHECK(b.t->power == 0x13 && b.t->pin_oe == 0xFF); b.run(170000000); CHECK(b.t->power == 0x13); b.run(12000000); CHECK(b.t->power == 0 && b.t->pin_oe == 0 && b.t->pin_dir == 0);
      CHECK(b.rd(0x10) & 8); CHECK(b.rd(0x20) == 0 && b.rd(0x24) == 0); CHECK(b.t->power == 0); b.wr(0x14, 8); CHECK(!(b.rd(0x10) & 8));
      b.wr(0x24, 1); b.wr(0x28, 0xFF); b.wr(0x20, 0x13); b.run(200); b.clock_stopped = true; b.run(182000000); CHECK(b.t->power == 0 && b.t->pin_oe == 0); b.clock_stopped = false;   // the USB clock itself stops
      b.wr(0x20, 0x13); CHECK(b.status == 4); b.rd(0); b.wr(0x20, 0x13); CHECK(b.t->power == 0x13); b.t->usb_reset = 1; b.run(3); CHECK(b.t->power == 0); }
    printf("%d checks passed, %d failed\n", good, bad); return bad != 0;
}
