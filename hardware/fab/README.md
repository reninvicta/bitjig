# Order files

Rev 0.1. **No board has been made from these files yet.** Order the main board first, and the adapters only after it passes its
[first power-on tests](../../bringup/FIRST_POWER_ON.md).

| Folder | Board | Made for |
|---|---|---|
| `jlcpcb_main/` | main board, 6 layers | JLCPCB. The settings are in [JLCPCB_SETTINGS.md](jlcpcb_main/JLCPCB_SETTINGS.md). The Gerbers work anywhere |
| `flash/`, `serial/`, `power/` | adapters, 4 layers, 80 x 87 mm | PCBWay: Gerbers, parts list, placement file and assembly drawing |

Main board essentials for any maker:

- 6 layers, 1.6 mm, 1 oz copper inside and out, ENIG finish (not HASL: there are two BGA chips)
- layer order: signal, ground, signal, 3.3 V, ground, signal
- a thin (about 0.12 mm, 2116) sheet between layers 1 and 2, and 5 and 6, for the 90 ohm USB pairs
- smallest track and gap 0.10 mm, smallest hole 0.20 mm
- unused via pads on inner layers were removed on purpose and must not be added back

R504 must stay empty. J1101 goes on the back, and is soldered by hand in the JLCPCB version.
