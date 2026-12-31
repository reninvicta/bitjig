#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Checks build/report.json: internal clocks, and the paths to and from the pins, which nextpnr does not check itself."""
import json, sys
r = json.load(open("build/report.json"))
ok = True
for clock, f in r["fmax"].items():
    good = f["achieved"] >= f["constraint"]; ok &= good
    print(f"{clock.split('$')[2]:10} {f['achieved']:6.1f} MHz, needs {f['constraint']:.0f}  {'ok' if good else 'TOO SLOW'}")
# Budgets. The PHY needs data 5 ns before its clock edge and changes its own outputs up to 5 ns after one.
# From the clock pin, through the clock network and a register, to an output pin takes about 6.1 ns on this speed grade.
OUT, IN = 16.7 - 5 - 6.1, 16.7 - 5 - 1.2
worst = {"to": (0, ""), "from": (0, "")}
for net in r["detailed_net_timings"]:
    for e in net["endpoints"]:
        d = max(e["delay"]) if isinstance(e["delay"], list) else e["delay"]
        if e["event"] == "<async>" and net["event"].count("ULPI_CLK") and e["cell"].startswith(("ULPI_D[", "ULPI_STP")):
            worst["to"] = max(worst["to"], (d, e["cell"]))
        if net["event"] == "<async>" and e["event"].count("ULPI_CLK"):
            worst["from"] = max(worst["from"], (d, net["net"]))
for way, limit in (("to", OUT), ("from", IN)):
    d, cell = worst[way]; good = 0 < d <= limit; ok &= good
    print(f"{way + ' the PHY':13} {d:4.1f} ns, at most {limit:.1f}  {'ok' if good else 'TOO SLOW'}")
used = r["utilization"]
print(", ".join(f"{n} {used[k]['used']}/{used[k]['available']}" for k, n in (("TRELLIS_COMB", "logic"), ("TRELLIS_FF", "registers"), ("DP16KD", "block RAM"))))
sys.exit(not ok)
