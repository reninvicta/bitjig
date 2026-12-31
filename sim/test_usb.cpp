// SPDX-License-Identifier: AGPL-3.0-or-later
// Tests the whole gateware at the USB PHY's pins. A model of the PHY and a USB host reset, enumerate and use the device,
// with corrupted packets and lost acknowledgements mixed in.
#include "Vsystem.h"
#include <cstdint>
#include <cstdio>
#include <deque>
#include <functional>
#include <memory>
#include <stdexcept>
#include <vector>
using Bytes = std::vector<uint8_t>;
static int bad = 0, good = 0;
#define CHECK(x) do { if (x) good++; else { bad++; printf("  FAILED line %d: %s\n", __LINE__, #x); } } while (0)

struct Phy {
    Vsystem t; uint64_t cycles = 0; int c25 = 0; bool k25 = false; uint8_t reg[64] = {}; int longest = 0;
    int line = 1; bool vbus = true; int sent_cmd = -1;
    enum { IDLE, REG, REGSTOP, TX, RXCMD, RX, TURN } st = IDLE; int addr = 0; bool dir = false, nxt = false; uint8_t d = 0; int step = 0; int stall = 0;
    std::deque<uint8_t> rx; bool rx_wait = false; Bytes tx; std::vector<Bytes> got; bool tx_raw = false; bool chirping = false; int host_line = -1; long since_rx = 0, reply_after = -1; int violations = 0; int run = 0;
    Phy() { reg[4] = 0x41; reg[0x0A] = 6; t.pin_in = 0; t.aux_scl = t.aux_sda = 3; t.fault_n = 3; t.mcu_cs_n = 1; }
    int current_line() {
        if (host_line >= 0) return host_line; if (chirping) return 2;
        bool term = reg[4] & 4; int x = reg[4] & 3; if (x == 0 && !term) return line == 9 ? 1 : 0;   // high speed: idle is squelch
        return term ? 1 : 0; }                                                                        // full speed idle is J from the pull-up
    uint8_t cmd(bool active = false) { return current_line() | (vbus ? 0x0C : 0) | (active ? 0x10 : 0) | 0x40; }
    void clock() {
        uint8_t o = t.ulpi_data_o; bool stp = t.ulpi_stp; if (t.ulpi_data_oe && dir) violations++; bool rst = !t.ulpi_rst_n;
        // decide the next cycle's outputs from what the link showed in this one
        bool ndir = dir, nnxt = false; uint8_t nd = 0; since_rx++;
        if (rst) { st = IDLE; ndir = true; nnxt = false; }
        else switch (st) {
        case IDLE:
            ndir = false;
            if (dir) break;                                                                          // turnaround
            if ((o >> 6) == 2) { addr = o & 63; st = REG; nnxt = true; step = 0; }
            else if ((o >> 6) == 1) { tx.clear(); tx_raw = !(o & 15); if (!tx_raw) tx.push_back((o & 15) | (~o & 15) << 4); st = TX; nnxt = true; step = 0; if (tx_raw) chirping = true; if (reply_after < 0) reply_after = since_rx; run = 0; }
            else if (!rx.empty()) { ndir = true; nnxt = true; st = RX; step = 0; }
            else if (cmd() != sent_cmd) { ndir = true; st = RXCMD; }
            break;
        case REG: if (step == 0) { step = 1; nnxt = true; } else { reg[addr & ~3 & 63] = o; addr &= ~3; reg[addr] = o; st = REGSTOP; } break;
        case REGSTOP: if (!stp) violations++; st = IDLE; break;
        case TX:
            if (stp) { if (!tx_raw) got.push_back(tx); chirping = false; st = IDLE; since_rx = 0; break; }
            if (nxt && step++) { if (!tx_raw) tx.push_back(o); }
            nnxt = !(++run % 11 == 0);                                                                // bit stuffing pauses the link now and then
            break;
        case RXCMD: nd = sent_cmd = cmd(); st = TURN; break;
        case TURN: ndir = false; st = IDLE; break;
        case RX:
            if (step == 0) { nd = cmd(true) | 1; step++; }
            else if (step == 7) { nd = cmd(true) | 1; step++; }                                      // a status byte in the middle of the packet
            else if (!rx.empty()) { nd = rx.front(); rx.pop_front(); nnxt = true; step++; }
            else { ndir = false; st = IDLE; since_rx = 0; reply_after = -1; sent_cmd = -1; }
            break;
        }
        if ((c25 += 5) >= 6) { c25 -= 6; k25 = !k25; }
        if (!rst) t.ulpi_clk = 0; t.clk25 = k25; t.eval();
        if (!rst) t.ulpi_clk = 1; t.eval();
        dir = ndir; nxt = nnxt; d = nd; t.ulpi_dir = dir; t.ulpi_nxt = nxt; t.ulpi_data_i = d; t.eval(); cycles++; }
    void run_for(long n) { while (n-- > 0) clock(); }
};
struct Host {
    Phy p; int addr = 0; bool tog_out = false, tog_in = false; long frame = 0; uint64_t next_sof = 0; int naks = 0;
    static uint8_t crc5(int v) { int c = 31; for (int i = 0; i < 11; i++) { int b = (v >> i & 1) ^ (c >> 4 & 1); c = (c << 1 & 31) ^ (b ? 5 : 0); } c ^= 31; int r = 0; for (int i = 0; i < 5; i++) r |= (c >> i & 1) << (4 - i); return r; }
    static uint16_t crc16(const uint8_t *d, size_t n) { uint16_t c = 0xFFFF; while (n--) { c ^= *d++; for (int i = 0; i < 8; i++) c = c & 1 ? c >> 1 ^ 0xA001 : c >> 1; } return ~c; }
    void put(const Bytes &b) { p.rx.assign(b.begin(), b.end()); while (!p.rx.empty() || p.st == Phy::RX) p.clock(); p.run_for(12); }
    void token(int pid, int v) { put({uint8_t(pid | (~pid & 15) << 4), uint8_t(v), uint8_t(v >> 8 | crc5(v) << 3)}); }
    void sof() { if (p.cycles >= next_sof) { token(5, (frame++ >> 3) & 0x7FF); next_sof = p.cycles + 7500; } }
    void data(bool t, const Bytes &b, bool corrupt = false) { Bytes q{uint8_t(t ? 0x4B : 0xC3)}; q.insert(q.end(), b.begin(), b.end()); uint16_t c = crc16(b.data(), b.size()); if (corrupt) c ^= 0x100; q.push_back(c); q.push_back(c >> 8); put(q); }
    Bytes answer() { for (int i = 0; i < 800 && p.got.empty(); i++) p.clock(); if (p.got.empty()) return {}; Bytes b = p.got[0]; p.got.clear(); if (p.reply_after > p.longest) p.longest = p.reply_after; p.run_for(12); return b; }
    int pid(const Bytes &b) { return b.empty() ? 0 : b[0] & 15; }
    enum { ACK = 2, NAK = 10, STALL = 14 };
    void idle(long n) { uint64_t e = p.cycles + n; while (p.cycles < e) { sof(); p.run_for(50); } }
    bool reset() {
        p.host_line = 0; p.sent_cmd = -1; for (int i = 0; i < 600000 && !p.chirping; i++) p.clock(); if (!p.chirping) return false;
        while (p.chirping) { p.host_line = -1; p.clock(); }
        p.host_line = 0; p.run_for(1000); for (int i = 0; i < 5; i++) { p.host_line = 2; p.run_for(3000); p.host_line = 1; p.run_for(3000); } p.host_line = -1; p.run_for(2000); addr = 0; tog_in = tog_out = false; next_sof = 0; return (p.reg[4] & 7) == 0; }
    Bytes control(uint8_t type, uint8_t req, uint16_t val, uint16_t idx, uint16_t len, bool *stalled = nullptr) {
        sof(); token(13, addr); data(false, {type, req, uint8_t(val), uint8_t(val >> 8), uint8_t(idx), uint8_t(idx >> 8), uint8_t(len), uint8_t(len >> 8)}); if (pid(answer()) != ACK) throw std::runtime_error("setup was not acknowledged");
        Bytes r; bool t = true; if (stalled) *stalled = false;
        if (type & 0x80) { while (r.size() < len) { sof(); token(9, addr); Bytes b = answer(); if (pid(b) == NAK) continue; if (pid(b) == STALL) { if (stalled) *stalled = true; return {}; } if (b.empty() || b[0] != (t ? 0x4B : 0xC3) || crc16(b.data() + 1, b.size() - 3) != (b[b.size() - 2] | b.back() << 8)) throw std::runtime_error("bad control data"); put({0xD2}); t = !t; r.insert(r.end(), b.begin() + 1, b.end() - 2); if (b.size() < 67) break; }
            for (;;) { token(1, addr); data(true, {}); int q = pid(answer()); if (q == ACK) break; if (q != NAK) throw std::runtime_error("bad status"); } }
        else for (;;) { sof(); token(9, addr); Bytes b = answer(); if (pid(b) == NAK) continue; if (pid(b) == STALL) { if (stalled) *stalled = true; return {}; } if (b.size() != 3) throw std::runtime_error("bad status"); put({0xD2}); break; }
        return r; }
    int n = 0; bool faults = false;
    void bulk_out(const Bytes &b) {
        size_t i = 0; do { size_t k = std::min<size_t>(512, b.size() - i); Bytes q(b.begin() + i, b.begin() + i + k); int tries = 0;
            for (;; tries++) { if (tries > 100000) throw std::runtime_error("the device refused data for too long"); sof();
                if (tries && naks & 1) { token(4, addr | 1 << 7); int a = pid(answer()); if (a == NAK) { naks++; p.run_for(200); continue; } }  // PING after a NAK
                bool corrupt = faults && ++n % 7 == 0, lose = faults && n % 5 == 0; token(1, addr | 1 << 7); data(tog_out, q, corrupt); Bytes a = answer();
                if (corrupt) { if (!a.empty()) throw std::runtime_error("answered a corrupted packet"); continue; }
                if (pid(a) == NAK) { naks++; continue; } if (pid(a) != ACK) throw std::runtime_error("bulk out failed"); if (lose) { lose = false; data(tog_out, {}); p.run_for(900); p.got.clear(); token(1, addr | 1 << 7); data(tog_out, q); if (pid(answer()) != ACK) throw std::runtime_error("a repeated packet was not acknowledged"); }
                break; }
            tog_out = !tog_out; i += k; } while (i < b.size()); }
    Bytes bulk_in() {
        Bytes r; int tries = 0; for (;;) { if (++tries > 200000) throw std::runtime_error("no reply"); sof(); token(9, addr | 1 << 7); Bytes b = answer(); if (pid(b) == NAK) { p.run_for(100); continue; }
            if (b.size() < 3 || b.size() > 515 || crc16(b.data() + 1, b.size() - 3) != (b[b.size() - 2] | b.back() << 8)) throw std::runtime_error("bad data packet");
            if (b[0] != (tog_in ? 0x4B : 0xC3)) throw std::runtime_error("wrong data toggle"); if (faults && ++n % 6 == 0) { p.run_for(1000); continue; }           // our acknowledgement is lost, so it must be sent again
            put({0xD2}); tog_in = !tog_in; r.insert(r.end(), b.begin() + 1, b.end() - 2); if (b.size() < 515) return r; } }
    Bytes xfer(uint8_t op, uint32_t arg, const Bytes &pl = {}) { Bytes b{0xB7, op, uint8_t(pl.size()), uint8_t(pl.size() >> 8), uint8_t(arg), uint8_t(arg >> 8), uint8_t(arg >> 16), uint8_t(arg >> 24)}; b.insert(b.end(), pl.begin(), pl.end()); bulk_out(b); Bytes r = bulk_in(); if (r.size() < 8 || r[0] != 0x7B || r[4]) throw std::runtime_error("bad reply"); return Bytes(r.begin() + 8, r.end()); }
    uint32_t rd(int a) { auto r = xfer(1, a); return r[0] | r[1] << 8 | r[2] << 16 | uint32_t(r[3]) << 24; }
    void wr(int a, uint32_t v) { xfer(2, a, {uint8_t(v), uint8_t(v >> 8), uint8_t(v >> 16), uint8_t(v >> 24)}); }
    void configure() { control(0x00, 5, 9, 0, 0); addr = 9; p.run_for(3000); control(0x00, 9, 1, 0, 0); tog_in = tog_out = false; }
};
int main() try {
    setvbuf(stdout, nullptr, _IONBF, 0);
    Host h; puts("connect and high-speed handshake"); h.p.run_for(300000); CHECK((h.p.reg[4] & 0x1F) == 0x05); CHECK(!(h.p.reg[0x0A] & 0x80)); CHECK(h.reset());
    puts("enumeration"); Bytes d = h.control(0x80, 6, 0x100, 0, 64); CHECK(d.size() == 18 && d[8] == 0x09 && d[9] == 0x12 && d[10] == 1 && d[11] == 0 && d[7] == 64);
    CHECK(!h.p.t.configured); h.control(0, 5, 9, 0, 0); h.addr = 9; h.p.run_for(3000); Bytes c = h.control(0x80, 6, 0x200, 0, 9), full = h.control(0x80, 6, 0x200, 0, 255); CHECK(c.size() == 9 && full.size() == 32 && full[2] == 32 && full[22] == 0 && full[23] == 2);
    Bytes s = h.control(0x80, 6, 0x302, 0x409, 255); CHECK(s.size() == 2 + 2 * 24 && s[2] == 'b' && s[4] == 'i'); bool st; h.control(0x80, 6, 0x600, 0, 10, &st); CHECK(st); h.control(0xC0, 0x33, 0, 0, 4, &st); CHECK(st); CHECK(h.control(0x80, 0, 0, 0, 2).size() == 2);
    h.control(0, 9, 1, 0, 0); h.p.run_for(50); CHECK(h.p.t.configured);
    puts("commands"); CHECK(h.rd(0) == 0xB17A0001); for (int i = 0; i < 20; i++) { h.wr(0x28, i * 777); CHECK(h.rd(0x28) == uint32_t(i * 777)); }
    auto capture = [&](uint32_t len) { h.p.t.pin_in = 0x5AA5; h.wr(0x70, len); h.wr(0x60, 1); while (h.rd(0x60) != 4) h.idle(1000); };
    capture(16384); for (uint32_t n : {1u, 252u, 253u, 508u, 1000u, 16384u}) { Bytes r = h.xfer(0x50, n << 16); bool same = r.size() == 2 * n; for (size_t i = 2; i + 1 < r.size(); i += 2) same &= r[i] == 0xA5 && r[i + 1] == 0x5A; CHECK(same); }   // 252 and 508 fill packets exactly
    Bytes big(1024); for (int i = 0; i < 1024; i++) big[i] = i * 13; h.wr(0x24, 4); h.wr(0x4C, 5); for (int i = 0; i < 4; i++) CHECK(h.xfer(0x30, 1, big).size() == 1024);
    h.xfer(0x30, 0, Bytes(504, 0)); h.xfer(0x30, 0, Bytes(505, 0)); CHECK(h.rd(0) == 0xB17A0001);        // a command that fills a packet exactly
    puts("measurements from the ESP32"); auto frame = [&](Bytes f, int spoil) { uint8_t sum = 0; for (auto x : f) sum += x; f.push_back(sum + spoil); auto &t = h.p.t; t.mcu_cs_n = 0; h.p.run_for(20); for (auto x : f) for (int i = 7; i >= 0; i--) { t.mcu_mosi = x >> i & 1; h.p.run_for(7); t.mcu_sck = 1; h.p.run_for(7); t.mcu_sck = 0; } h.p.run_for(20); t.mcu_cs_n = 1; h.p.run_for(20); };
    h.p.t.mcu_cs_n = 1; h.p.run_for(9); CHECK(h.rd(0x38) == 0); frame({0xA5, 0xE4, 0x0C, 0x08, 0x07, 0x3C, 0x0F, 76, 5}, 0); CHECK(h.rd(0x34) == (3300u | 1800u << 16)); CHECK(h.rd(0x38) == (0x85000000u | 76 << 16 | 3900)); CHECK(h.rd(0x10) == 4);
    frame({0xA5, 1, 1, 1, 1, 1, 1, 1, 1}, 1); frame({0xA5, 1, 1}, 0); CHECK(h.rd(0x34) == (3300u | 1800u << 16)); h.idle(61000000); CHECK(h.rd(0x34) == 0 && h.rd(0x10) == 0);
    puts("with corrupted packets and lost acknowledgements"); h.faults = true; for (int i = 0; i < 40; i++) { h.wr(0x28, i * 991); CHECK(h.rd(0x28) == uint32_t(i * 991)); } CHECK(h.xfer(0x50, 3000u << 16).size() == 6000); CHECK(h.xfer(0x30, 0, big).size() == 1024); h.faults = false;
    puts("bus reset in the middle of a reply"); h.wr(0x24, 1); h.wr(0x28, 0xFF); h.wr(0x20, 3); h.p.run_for(50); CHECK(h.p.t.power == 3 && h.p.t.pin_oe == 0xFF); h.bulk_out({0xB7, 0x50, 0, 0, 0, 0, 0xE8, 3}); h.idle(3000); CHECK(h.reset()); CHECK(h.p.t.power == 0 && h.p.t.pin_oe == 0); h.configure(); CHECK(h.rd(0) == 0xB17A0001); CHECK(h.rd(0x20) == 0);
    puts("the same configuration set twice"); h.rd(0); h.control(0, 9, 1, 0, 0); h.tog_in = h.tog_out = false; CHECK(h.rd(0) == 0xB17A0001);
    puts("cable pulled"); h.wr(0x20, 3); h.p.run_for(50); CHECK(h.p.t.power == 3); h.p.vbus = false; h.p.run_for(2000); CHECK(h.p.t.power == 0); h.p.vbus = true; h.p.run_for(100000); CHECK(h.reset()); h.configure(); CHECK(h.rd(0) == 0xB17A0001);
    printf("slowest answer: %d clocks of the 24 a high-speed host allows, before the PHY's own delay\n", h.p.longest); CHECK(h.p.longest <= 14); CHECK(h.p.violations == 0);
    printf("%d checks passed, %d failed\n", good, bad); return bad != 0;
} catch (std::exception &e) { printf("stopped: %s\n%d passed, %d failed\n", e.what(), good, bad); return 1; }
