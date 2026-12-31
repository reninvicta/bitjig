// SPDX-License-Identifier: AGPL-3.0-or-later
// The real FPGA core (compiled by Verilator) wired to simple models of the chips around it.
#pragma once
#include "Vbitjig_core.h"
#include <cstdint>
#include <cstdio>
#include <deque>
#include <memory>
#include <stdexcept>
#include <vector>
using Bytes = std::vector<uint8_t>;

// Open-drain I2C target. Several can share a bus.
struct I2cTarget {
    uint8_t addr; bool scl0 = true, sda0 = true, low = false, active = false, reading = false; int bit = 0; uint8_t sh = 0, out = 0; bool first = true, addressed = false, running = true;
    int stretch = 0;                                   // clocks to hold SCL low after each byte
    int hold = 0;
    explicit I2cTarget(uint8_t a) : addr(a) {}
    virtual ~I2cTarget() = default;
    virtual void start() {}
    virtual bool write(uint8_t, bool first_byte) = 0;  // returns true to acknowledge
    virtual uint8_t read() = 0;
    bool scl_low() const { return hold > 0; }
    void step(bool scl, bool sda) {
        if (hold > 0) hold--;
        if (!running) { low = false; active = false; return; }
        if (scl && scl0 && sda0 && !sda) { active = true; addressed = false; reading = false; bit = 0; sh = 0; low = false; first = true; }        // start
        else if (scl && scl0 && !sda0 && sda) { active = false; low = false; }                                                 // stop
        else if (active && scl && !scl0) {                                                                                     // rising
            if (bit < 8) { sh = sh << 1 | sda; } else if (reading && addressed && sda) { active = false; }                     // NACK ends a read
            bit++;
        } else if (active && !scl && scl0) {                                                                                   // falling
            if (bit == 8) {
                if (!addressed) { bool me = sh >> 1 == addr; if (!me) { active = false; low = false; } else { addressed = true; reading = sh & 1; low = true; just_addr = true; start(); } }
                else if (!reading) { low = write(sh, first); first = false; if (!low) {} }
                else low = false;
                hold = stretch;
            } else if (bit == 9) {
                bit = 0; sh = 0; low = false;
                if (reading) { out = read(); low = !(out >> 7 & 1); }
                just_addr = false;
            } else if (reading && !just_addr && bit < 8) low = !(out >> (7 - bit) & 1);
            else if (reading && bit == 0) low = !(out >> 7 & 1);
        }
        scl0 = scl; sda0 = sda;
    }
    bool just_addr = false;
};
struct Eeprom : I2cTarget {                            // 256 bytes, like a 24C02
    uint8_t mem[256], p = 0; Eeprom() : I2cTarget(0x50) { for (int i = 0; i < 256; i++) mem[i] = i ^ 0x5A; }
    bool write(uint8_t b, bool f) override { if (f) p = b; else mem[p++] = b; return true; }
    uint8_t read() override { return mem[p++]; }
};
struct Dac : I2cTarget { uint16_t code = 0x800; int n = 0, k = 0; uint8_t hi = 0; Dac() : I2cTarget(0x60) {}
    void start() override { n = k = 0; }
    bool write(uint8_t b, bool) override { if (n++ % 2 == 0) hi = b; else code = (hi & 15) << 8 | b; return true; }
    uint8_t read() override { int i = k++; return i == 0 ? 0xC0 : i == 1 ? code >> 4 : i == 2 ? code << 4 : 0; } };
struct Monitor : I2cTarget { const double &v; double amps = 0.012; uint8_t reg = 0; int k = 0; explicit Monitor(const double &x) : I2cTarget(0x40), v(x) {}
    void start() override { k = 0; }
    bool write(uint8_t b, bool f) override { if (f) reg = b; return true; }
    uint8_t read() override { int x = reg == 2 ? int(v / 1.25e-3 + .5) : reg == 1 ? int(amps * .1 / 2.5e-6 + .5) : reg == 0xFE ? 0x5449 : 0; return k++ % 2 ? x : x >> 8; } };
struct Expander : I2cTarget { uint8_t r[8] = {0, 0, 255, 255, 0, 0, 255, 255}, p = 0; Expander() : I2cTarget(0x20) {}
    bool write(uint8_t b, bool f) override { if (f) p = b & 7; else { r[p] = b; p ^= 1; } return true; } uint8_t read() override { uint8_t x = r[p]; p ^= 1; return x; }
    void reset() { r[2] = r[3] = r[6] = r[7] = 255; } };

struct Flash {                                         // 128 Mbit SPI flash, like a W25Q128. Erased apart from the pattern below.
    bool clk0 = false, cs0 = true, miso = true, wel = false; int bit = 0; uint8_t sh = 0, cmd = 0, out = 0; long n = 0; uint32_t addr = 0;
    static uint8_t at(uint32_t a) { return a < 0x8000 ? uint8_t(a * 7 + (a >> 8)) : 0xFF; }
    uint8_t next() {                                   // value of byte n, once the bytes before it are in
        if (cmd == 0x9F) return n == 1 ? 0xEF : n == 2 ? 0x40 : n == 3 ? 0x18 : 0;
        if (cmd == 0x05) return 0;
        if (cmd == 0x03 && n >= 4) return at((addr + n - 4) & 0xFFFFFF);
        return 0xFF; }
    void step(bool cs, bool clk, bool mosi) {
        if (cs) { bit = 0; n = 0; cmd = 0; addr = 0; out = 0xFF; miso = true; }
        else if (clk && !clk0) { sh = sh << 1 | mosi; if (++bit == 8) { bit = 0; if (n == 0) cmd = sh; else if (n < 4) addr = addr << 8 | sh; n++; out = next(); } }
        else if (!clk && clk0) miso = out >> (7 - bit) & 1;
        clk0 = clk; cs0 = cs; }
};
struct Tap {                                           // one JTAG chip with BYPASS and IDCODE
    uint32_t id; int irlen; int s = 15; uint32_t ir = 0, irs = 0; uint64_t dr = 0; bool tdo = true;
    Tap(uint32_t i, int l) : id(i), irlen(l) {}
    // states: 0 reset 1 idle 2 selDR 3 capDR 4 shDR 5 ex1DR 6 pauDR 7 ex2DR 8 updDR 9 selIR 10 capIR 11 shIR 12 ex1IR 13 pauIR 14 ex2IR 15 updIR
    void rise(bool tms, bool tdi) {
        static const uint8_t t[16][2] = {{1,0},{1,2},{3,9},{4,5},{4,5},{6,8},{6,7},{4,8},{1,2},{10,0},{11,12},{11,12},{13,15},{13,14},{11,15},{1,2}};
        uint32_t idc = irlen == 4 ? 0xE : 0xFE & ((1u << irlen) - 1);
        if (s == 3) dr = ir == idc ? id : 0; if (s == 4) dr = ir == idc ? (dr >> 1 | uint64_t(tdi) << 31) : tdi;
        if (s == 10) irs = 1; if (s == 11) irs = irs >> 1 | uint32_t(tdi) << (irlen - 1);
        s = t[s][tms]; if (s == 0) ir = idc; }
    void fall() { if (s == 15) ir = irs; tdo = s == 4 ? dr & 1 : s == 11 ? irs & 1 : true; }
};

struct Board {
    std::unique_ptr<Vbitjig_core> t{new Vbitjig_core}; uint64_t cycles = 0; int sc = 0; bool sclk = false, clock_stopped = false;
    Eeprom ee; Flash flash; Tap tap[2] = {{0x4BA00477, 4}, {0x41111043, 8}}; bool tck0 = false; bool stuck_scl = false; double drain = 2e-7; double speed = 1;   // makes voltages settle faster, for when simulated time runs slowly
    double volts[2] = {0, 0}, converter[2] = {0, 0}, external[2] = {0, 0}, external0[2] = {0, 0}; int battery_mv = 3900; Dac dac[2]; Monitor mon[2] = {Monitor(volts[0]), Monitor(volts[1])}; Expander ex[2];
    int mode[2] = {0, 0}; std::deque<bool> echo; uint16_t extern_in = 0; bool use_extern = false; int extern_ports = 0; long contention = 0;
    explicit Board(bool wake = true) { t->usb_reset = 1; t->fault_n = 3; t->aux_scl = t->aux_sda = 3; t->pin_in = 0xFFFF; t->tx_ready = 0; run(20); t->usb_reset = 0; run(5); if (wake) rd(0); }
    void clock() {
        // pins as the outside world sees them
        uint16_t oe = t->pin_oe, dir = t->pin_dir, out = t->pin_out, in = 0;
        if (oe & ~dir) contention++;                   // the FPGA must never drive a pin whose shifter points inwards
        for (int p = 0; p < 2; p++) {
            auto drv = [&](int b) { return bool(oe >> (8 * p + b) & 1); }; auto lv = [&](int b) { return bool(out >> (8 * p + b) & 1); };
            uint8_t v = 0xFF; for (int b = 0; b < 8; b++) if (drv(b) && !lv(b)) v &= ~(1 << b);
            if (use_extern || extern_ports >> p & 1) for (int b = 0; b < 8; b++) if (!drv(b)) v = (v & ~(1 << b)) | ((extern_in >> (8 * p + b) & 1) << b);
            switch (mode[p]) {
            case 2: echo.push_back(v & 1); if (echo.size() > 3000) echo.pop_front(); v = (v & ~2) | (echo.front() ? 2 : 0); break;
            case 3: { bool scl = (v & 1) && !ee.scl_low() && !stuck_scl, sda = (v & 2) && !ee.low; ee.step(scl, sda); v = (v & ~3) | scl | sda << 1; break; }
            case 4: flash.step(v >> 3 & 1, v & 1, v >> 1 & 1); v = (v & ~4) | (flash.miso ? 4 : 0); break;
            case 5: { bool c = v & 1; if (c && !tck0) { bool d1 = tap[0].tdo; tap[0].rise(v >> 1 & 1, v >> 2 & 1); tap[1].rise(v >> 1 & 1, d1); } if (!c && tck0) { tap[0].fall(); tap[1].fall(); } tck0 = c; v = (v & ~8) | (tap[1].tdo ? 8 : 0); break; }
            }
            in |= v << (8 * p);
            // supply and the chips on the port's internal bus
            bool conv = t->power >> (2 * p) & 1, sw = t->power >> (2 * p + 1) & 1, rstn = t->power >> (4 + p) & 1;
            double top = 0.5 * (1 + 511 / 61.9 + 511 / 487.0), set = top - 511 / 487.0 * 3.3 * dac[p].code / 4095;
            // the converter drives up quickly but only drains slowly. The switch connects it to the port.
            if (conv && converter[p] < set) converter[p] += (set - converter[p]) * 2e-5 * speed; else converter[p] -= (converter[p] - (conv ? set : 0)) * drain * speed;
            bool dropped = external0[p] > 0 && external[p] == 0; if (dropped) volts[p] = 0; external0[p] = external[p];
            double want = external[p] > 0 ? external[p] : sw && conv ? converter[p] : 0; volts[p] += (want - volts[p]) * (want > 0 || conv ? 2e-5 : 1e-9) * speed;   // drained only while the converter is on
            ex[p].running = rstn; if (!rstn) ex[p].reset();
            bool scl = !(t->aux_scl_low >> p & 1), sda = !(t->aux_sda_low >> p & 1) && !dac[p].low && !mon[p].low && !ex[p].low;
            dac[p].step(scl, sda); mon[p].step(scl, sda); ex[p].step(scl, sda);
            t->aux_scl = (t->aux_scl & ~(1 << p)) | scl << p; t->aux_sda = (t->aux_sda & ~(1 << p)) | sda << p;
        }
        t->pin_in = in; cycles++;
        if (cycles % long(100000 / speed) == 0) { t->mon_ports = int(converter[0] * 1000) | int(converter[1] * 1000) << 16; t->mon_battery = 0x82000000 | 76 << 16 | battery_mv; }
        if (!clock_stopped) t->clk = 0;
        t->eval(); if (!clock_stopped) t->clk = 1;
        if ((sc += 5) >= 6) { sc -= 6; sclk = !sclk; t->safe_clk = sclk; }    // 25 MHz against 60 MHz
        t->eval();
    }
    void run(long n) { while (n-- > 0) clock(); }
    void reset() { t->usb_reset = 1; run(20); t->usb_reset = 0; run(5); mode[0] = mode[1] = 0; }
    // send bytes and collect the reply packet
    void send(const Bytes &b) {
        for (uint8_t x : b) { t->rx_data = x; t->rx_valid = 1; t->eval(); long g = 0; while (!t->rx_ready) { clock(); if (++g > 20000000) throw std::runtime_error("the core stopped taking bytes"); } clock(); }
        t->rx_valid = 0; t->eval(); }
    Bytes recv(long limit = 40000000) {
        Bytes r; t->tx_ready = 1; t->eval(); for (long g = 0; g < limit; g++) { bool v = t->tx_valid, l = t->tx_last; uint8_t d = t->tx_data; clock(); if (v) { r.push_back(d); if (l) { t->tx_ready = 0; t->eval(); return r; } } }
        t->tx_ready = 0; throw std::runtime_error("no reply"); }
    static Bytes cmd(uint8_t op, uint32_t arg, const Bytes &p = {}) { Bytes b{0xB7, op, uint8_t(p.size()), uint8_t(p.size() >> 8), uint8_t(arg), uint8_t(arg >> 8), uint8_t(arg >> 16), uint8_t(arg >> 24)}; b.insert(b.end(), p.begin(), p.end()); return b; }
    int status = 0;
    Bytes xfer(uint8_t op, uint32_t arg, const Bytes &p = {}) {
        send(cmd(op, arg, p)); Bytes r = recv(); if (r.size() < 8 || r[0] != 0x7B || r[1] != op || r.size() != 8u + (r[2] | r[3] << 8)) throw std::runtime_error("bad reply header"); status = r[4]; return Bytes(r.begin() + 8, r.end()); }
    uint32_t rd(uint32_t a) { auto r = xfer(1, a); return r[0] | r[1] << 8 | r[2] << 16 | uint32_t(r[3]) << 24; }
    void wr(uint32_t a, uint32_t v) { xfer(2, a, {uint8_t(v), uint8_t(v >> 8), uint8_t(v >> 16), uint8_t(v >> 24)}); if (a == 0x24) { mode[0] = v & 15; mode[1] = v >> 4 & 15; } }
};
