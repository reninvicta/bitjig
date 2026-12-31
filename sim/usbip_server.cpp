// SPDX-License-Identifier: AGPL-3.0-or-later
// Presents the simulated board to Linux as a USB device, through the kernel's own USB/IP support, so that the real driver and app
// can be tested against the real FPGA design. Bulk data goes straight to bitjig_core: test_usb covers the USB core itself.
//
//   usbip_server      runs in the test machine, as root, with vhci-hcd loaded
//
// "key value" lines on stdin change the board while it runs, for example "external0 3.3".
#include "board.hpp"
#include "Vbitjig_core___024root.h"
#include <arpa/inet.h>
#include <cstring>
#include <endian.h>
#include <fcntl.h>
#include <list>
#include <poll.h>
#include <sstream>
#include <string>
#include <sys/socket.h>
#include <unistd.h>

static const Bytes DEVICE{18, 1, 0, 2, 0xFF, 0, 0, 64, 0x09, 0x12, 1, 0, 1, 0, 1, 2, 3, 1};
static const Bytes CONFIG{9, 2, 32, 0, 1, 1, 0, 0x80, 250, 9, 4, 0, 0, 2, 0xFF, 0, 0, 0, 7, 5, 1, 2, 0, 2, 0, 7, 5, 0x81, 2, 0, 2, 0};
struct Urb { uint32_t seq, ep, dir, len; uint8_t setup[8]; Bytes data; size_t done = 0; };
static uint32_t rd32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return ntohl(v); }
struct Server {
    Board b; int fd; Bytes in; std::list<Urb> out_q, in_q; bool short_end = false; long mute = 0;
    explicit Server(int f) : b(false), fd(f) { b.speed = 100; }
    void send_all(const void *p, size_t n) { auto c = (const uint8_t *)p; while (n) { ssize_t k = write(fd, c, n); if (k <= 0) { if (k < 0 && (errno == EAGAIN || errno == EINTR)) { pollfd q{fd, POLLOUT, 0}; poll(&q, 1, 100); continue; } exit(0); } c += k; n -= k; } }
    void ret(uint32_t seq, int status, uint32_t actual, const Bytes &data, uint32_t kind = 3) { uint32_t h[12] = {htonl(kind), htonl(seq), 0, 0, 0, htonl(status), htonl(actual), 0, 0, 0, 0, 0}; send_all(h, 48); if (!data.empty()) send_all(data.data(), data.size()); }
    void control(const Urb &u) {
        const uint8_t *s = u.setup; int val = s[2] | s[3] << 8, len = s[6] | s[7] << 8; Bytes r; bool ok = true;
        if (s[0] == 0x80 && s[1] == 6) { int kind = val >> 8, i = val & 255;
            if (kind == 1) r = DEVICE; else if (kind == 2) r = CONFIG; else if (kind == 3 && i <= 3) { if (i == 0) r = {4, 3, 9, 4}; else { std::string t = i == 1 ? "bitjig" : i == 2 ? "bitjig hardware debugger" : "0001"; r = {uint8_t(2 + 2 * t.size()), 3}; for (char c : t) { r.push_back(c); r.push_back(0); } } } else ok = false; }
        else if (s[1] == 0) r = {0, 0}; else if (s[1] == 9 && s[0] == 0) { b.reset(); out_q.clear(); in_q.clear(); } else if (s[1] == 5 || s[1] == 1 || s[1] == 11) {} else if (s[0] == 0x23) {} else ok = false;
        if ((int)r.size() > len) r.resize(len); ret(u.seq, ok ? 0 : -EPIPE, r.size(), r); }
    void parse() {
        while (in.size() >= 48) { uint32_t cmd = rd32(&in[0]); Urb u; u.seq = rd32(&in[4]); u.dir = rd32(&in[12]); u.ep = rd32(&in[16]); u.len = rd32(&in[24]); memcpy(u.setup, &in[40], 8);
            if (cmd == 2) { uint32_t victim = rd32(&in[20]); in.erase(in.begin(), in.begin() + 48); bool was = false; for (auto *q : {&out_q, &in_q}) for (auto i = q->begin(); i != q->end(); ++i) if (i->seq == victim) { q->erase(i); was = true; break; } ret(u.seq, was ? -ECONNRESET : 0, 0, {}, 4); continue; }
            size_t extra = u.dir == 0 ? u.len : 0; if (in.size() < 48 + extra) return; u.data.assign(in.begin() + 48, in.begin() + 48 + extra); in.erase(in.begin(), in.begin() + 48 + extra);
            if (u.ep == 0) control(u); else if (u.dir) in_q.push_back(u); else out_q.push_back(u); } }
    void line(const std::string &l) { std::istringstream i(l); std::string k; double v; if (!(i >> k >> v)) return;
        if (k == "external0") b.external[0] = v; if (k == "drain") b.drain = v; if (k == "stuck") b.stuck_scl = v; if (k == "mute" || k == "drop") mute = v; if (k == "battery") b.battery_mv = v; if (k == "run") b.run(v);
        printf("power %02x oe %04x dir %04x volts %.2f %.2f converter %.2f %.2f pulls %02x%02x %02x%02x contention %ld\n", b.t->power, b.t->pin_oe, b.t->pin_dir, b.volts[0], b.volts[1], b.converter[0], b.converter[1], b.ex[0].r[7], b.ex[0].r[6], b.ex[0].r[3], b.ex[0].r[2], b.contention); fflush(stdout); }
    std::string pending;
    void loop() {
        fcntl(fd, F_SETFL, O_NONBLOCK); fcntl(0, F_SETFL, O_NONBLOCK); uint8_t buf[65536];
        for (;;) {
            pollfd p[2] = {{fd, POLLIN, 0}, {0, POLLIN, 0}}; poll(p, 2, 0);
            if (p[0].revents) { ssize_t k = read(fd, buf, sizeof buf); if (k == 0) { puts("disconnected"); return; } if (k > 0) { in.insert(in.end(), buf, buf + k); parse(); } }
            if (p[1].revents & POLLIN) { ssize_t k = read(0, buf, sizeof buf); for (ssize_t j = 0; j < k; j++) if (buf[j] == '\n') { line(pending); pending.clear(); } else pending += buf[j]; }
            // below, the port's mode decides what is wired to it, as if the user had connected the matching target
            for (int c = 0; c < 3000; c++) {
                int m = b.t->rootp->bitjig_core__DOT__r_mode; b.mode[0] = m & 15; b.mode[1] = m >> 4; b.extern_ports = (b.mode[0] == 0) | (b.mode[1] == 0) << 1;
                b.extern_in = b.cycles / 600 % 128 * 0x101;   // unused pins count up at 100 kHz, for the logic analyser to see. IO7 stays low
                bool rx = !out_q.empty() && mute == 0, tx = !in_q.empty() && mute == 0;
                if (rx) b.t->rx_data = out_q.front().done < out_q.front().data.size() ? out_q.front().data[out_q.front().done] : 0; b.t->rx_valid = rx; b.t->tx_ready = tx; b.t->eval();
                bool took = rx && b.t->rx_ready, got = tx && b.t->tx_valid, last = b.t->tx_last; uint8_t d = b.t->tx_data; b.clock();
                if (took && ++out_q.front().done >= out_q.front().data.size()) { ret(out_q.front().seq, 0, out_q.front().data.size(), {}); out_q.pop_front(); }
                if (got) { Urb &u = in_q.front(); u.data.push_back(d); if (last || u.data.size() == u.len) { ret(u.seq, 0, u.data.size(), u.data); in_q.pop_front(); } }
            }
 } }
};
int main() {
    int sv[2]; if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv)) return perror("socketpair"), 1;
    int port = 0; FILE *f = fopen("/sys/devices/platform/vhci_hcd.0/attach", "w"); if (!f) return perror("vhci attach"), 1;
    fprintf(f, "%d %d %d %d", port, sv[1], 1 << 16 | 2, 3); if (fclose(f)) return perror("vhci attach"), 1;   // port, socket, device id, high speed
    close(sv[1]); puts("attached"); fflush(stdout); auto s = std::make_unique<Server>(sv[0]); s->loop();
}
