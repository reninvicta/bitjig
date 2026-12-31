# Hardware, rev 0.1

![Main board, design render](../hardware/images/main_board.jpg)

An 80 x 150 mm, 6-layer board, all parts on top except the adapter socket. Open `hardware/kicad/bitjig.kicad_pro` in KiCad 10.

| Sheet | Contents |
|---|---|
| `power.kicad_sch` | charger, battery gauge, supplies |
| `battery.kicad_sch` | battery connector, fuse, protection |
| `usb.kicad_sch` | USB-C, USB switch, High Speed PHY |
| `mcu.kicad_sch` | ESP32-S3, screen, buttons |
| `fpga.kicad_sch` | FPGA and its flash chip |
| `memory.kicad_sch` | capture memory |
| `io_port.kicad_sch` | one 8-channel port, used twice |
| `port_supply.kicad_sch` | one adjustable supply, used twice |
| `expansion.kicad_sch` | adapter connector, aux port |

## Main parts

| Part | Job |
|---|---|
| U601 LFE5U-25F-7BG256I | FPGA |
| U802 USB3320C | High Speed USB PHY |
| U801 TS3USB221A | switches USB between the FPGA and the ESP32 |
| U901 ESP32-S3-WROOM-1-N16R8 | starts the FPGA, screen, buttons, battery |
| U1001 W956D8MBYA5I | 8 MB HyperRAM, not used by the software yet |
| U501 BQ24074, U502 MAX17048, U701 BQ29700 | charging, gauge, protection |
| U503, U504, U301, U401 TPS631000 | ESP32 3.3 V, FPGA 3.3 V, port A, port B |
| U505, U506 TLV62568, U507 AP2112K | 1.1 V, 1.8 V and 2.5 V for the FPGA |
| U101-108, U201-208 SN74LXC1T45 | one level shifter for each pin |

## Power

USB-C (5 V only, no Power Delivery) or a single LiPo cell. The ESP32's supply is always on. It turns the FPGA's supplies on. Charging is
at 1 A at most, and the USB input is limited to 500 mA by the firmware.

## Ports A and B

2x10 connectors, 2.54 mm, `J101` and `J201`. Pins 1 and 19 are the port supply, 3 to 17 are IO0 to IO7, and all even pins are ground.

Each signal passes through, from the outside in: an ESD diode, a transistor that switches off when a voltage is too high,
series resistors, a second ESD part, and a level shifter powered by the port's own voltage. Each pin has its own direction.

Each port also has a private I2C bus, which the app uses:

| Address | Chip | Does |
|---|---|---|
| 20 (hex) | TCA6416A | pulls: P00 to P07 = 10k on IO0 to IO7, P10/P11 = 2.2k/680R on IO0, P12/P13 IO1, P14/P15 IO2, P16/P17 IO3. High pulls up, low pulls down |
| 40 | INA226 | port voltage, and current through 0.1 ohm |
| 60 | MCP4725 | sets the voltage: 5.153 V - 1.0493 x DAC volts |

The supply passes a TPS22950C load switch. The [protocol](PROTOCOL.md) page gives the order in which to turn a port on.

## Aux port, J1102

2x8, 2.54 mm, 3.3 V, protected like the ports. Odd pins are signals, even pins ground. Nothing uses it yet.

| Pin | 1 | 3 | 5 | 7 | 9 | 11 | 13 | 15 |
|---|---|---|---|---|---|---|---|---|
| Signal | clock out 0 | clock out 1 | trigger out | trigger in | power trigger 0 | 1 | 2 | 3 |

## Smaller connectors

| Connector | Pins, from 1 |
|---|---|
| J601, FPGA JTAG | 3.3 V, TCK, TMS, TDI, TDO, GND |
| J701, battery, JST XH | BAT+, 10k thermistor, BAT- |
| J901, screen | GND, 3.3 V, SCL, SDA, RES, DC, CS, BLK |
| J902, ESP32 serial | 3.3 V, TX, RX, GND |

BAT- is **not** ground: the protection transistors sit between them. Never connect them together.

## Adapter connector, J1101

2x40, 1.27 mm, on the back. X signals go straight to the FPGA with **no protection**, at 3.3 V at most.

| Pin | Net | Pin | Net |
|---|---|---|---|
| 1 | VCCIO (1.8, 2.5 or 3.3 V) | 2 | VCCIO (1.8, 2.5 or 3.3 V) |
| 3 | 3.3 V, 200 mA | 4 | nPRESENT |
| 5 | ID_SCL | 6 | ID_SDA |
| 7 | GND | 8 | GND |
| 9 | X0 | 10 | X1 |
| 11 | X2 | 12 | X3 |
| 13 | X4 | 14 | X5 |
| 15 | X6 | 16 | X7 |
| 17 | GND | 18 | GND |
| 19 | X8 | 20 | X9 |
| 21 | X10 | 22 | X11 |
| 23 | X12 | 24 | X13 |
| 25 | X14 | 26 | X15 |
| 27 | GND | 28 | GND |
| 29 | X16 | 30 | X17 |
| 31 | X18 | 32 | X19 |
| 33 | X20 | 34 | X21 |
| 35 | X22 | 36 | X23 |
| 37 | GND | 38 | GND |
| 39 | X24 | 40 | X25 |
| 41 | X26 | 42 | X27 |
| 43 | X28 | 44 | X29 |
| 45 | X30 | 46 | X31 |
| 47 | GND | 48 | GND |
| 49 | X32 | 50 | X33 |
| 51 | X34 | 52 | X35 |
| 53 | X36 | 54 | X37 |
| 55 | X38 | 56 | X39 |
| 57 | GND | 58 | GND |
| 59 | X40 | 60 | X41 |
| 61 | X42 | 62 | X43 |
| 63 | X44 | 64 | X45 |
| 65 | X46 | 66 | X47 |
| 67 | GND | 68 | GND |
| 69 | X48 | 70 | X49 |
| 71 | X50 | 72 | X51 |
| 73 | X52 | 74 | X53 |
| 75 | X54 | 76 | X55 |
| 77 | GND | 78 | GND |
| 79 | VCCIO (1.8, 2.5 or 3.3 V) | 80 | VCCIO (1.8, 2.5 or 3.3 V) |

An adapter must connect nPRESENT to GND and carry a 24AA02 memory on ID_SCL and ID_SDA.

## FPGA pins

| Signal | Balls, bit 0 first |
|---|---|
| Port A IO0 to 7 | L1 M1 T3 R2 L3 L2 N1 N3 |
| Port A direction | P3 M2 M4 P2 M3 R1 P1 R3 |
| Port B IO0 to 7 | J1 K1 E2 G2 D1 H2 E1 F2 |
| Port B direction | C2 F1 C1 H3 B2 G1 J2 K2 |
| ULPI data | J15 K15 H15 G15 J16 G16 F16 E16 |
| ULPI CLK, DIR, NXT, STP, reset | K16 G14 H14 F15 E15 |
| 25 MHz clock | P6 |
| Port A SCL, SDA, EN, SW, nFAULT, nRESET | P4 R4 T4 N4 R5 T2 |
| Port B, the same | F3 G3 C3 D3 E3 B1 |
| HyperRAM DQ | C15 D14 B16 D16 C16 E14 F13 F12 |
| X0 to X55 | A2 B3 A3 E4 B4 C4 A4 D4 B5 E5 A5 D5 C5 D6 B6 E6 A6 C6 A7 D7 C7 E7 B7 C8 A8 D8 B8 E8 A9 E9 B9 D9 C9 E10 B10 C10 A10 D10 B11 E11 A11 D11 B12 C11 C12 D12 A12 E12 A13 D13 B13 E13 A14 C13 A15 B14 |

Voltages and pulls are in `bringup/fpga/bringup.lpf`, which lists every pin.
