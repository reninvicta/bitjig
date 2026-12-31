# Adapters

![The three adapters, design render](../hardware/images/adapters.jpg)

Boards that plug into the 80-pin connector on the back of the main board. **They are designed but not built, and no software uses them yet.**
Each has a small memory chip that will tell the bitjig which adapter it is.

Fit or remove an adapter only with the bitjig off, and with every outside supply disconnected.

## Flash: bare memory chips and cards

An 80 x 87 mm board with a socket for a 48-pin TSOP module and a full-size SD card socket. For NAND, parallel NOR, SD and eMMC.

- 1.8, 2.5 or 3.3 V. The card socket is 3.3 V only.
- NAND and NOR chips use different supply pins. Choosing the wrong type can destroy the chip.
- Loose chips only. Never connect a powered board to it.

## Serial: buses with their own voltages

| Bus | Chip | Notes |
|---|---|---|
| RS-232 | MAX3232E | |
| RS-485, DMX512 | THVD1450 | 120 ohm termination by jumper |
| CAN, CAN FD | TCAN3414 | up to 5 Mbit/s, 120 ohm termination by jumper |
| LIN | TJA1021 | needs 7 to 18 V from the target. Jumper for master mode |

Not isolated from the PC. Do not use it on equipment referenced to the mains.

## Power: supply testing

Four switched rails of 0 to 12 V, 2 A each, for sequencing, brown-out and crowbar tests, with voltage, current and fast ADC measurement.

- Each input has a 3 A fuse, but still use a bench supply limited to 2 A per rail.
- The crowbar shorts a rail through a resistor to empty the target's capacitors: 1 ms at most if anything can still power the rail.
- Remove the rails' supplies before switching the bitjig off.

Pin connections are in `pin_map.json` in each adapter's folder, and in its schematic.
