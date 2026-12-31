# bitjig USB protocol, version 1

The FPGA design, the Linux driver and the app all follow this page.

## USB

| Item | Value |
|---|---|
| Speed | High speed (480 Mbit/s), bus powered |
| Vendor and product ID | `1209:0001`, a shared **test** ID from pid.codes. Get a proper ID before giving boards to other people |
| Interface | 1, class `FF` (vendor specific) |
| Endpoint `01` | Bulk OUT, 512 bytes: commands |
| Endpoint `81` | Bulk IN, 512 bytes: replies |

One command is in progress at a time. Send a command, then read its reply. All numbers are little-endian.

## Command

| Byte | Meaning |
|---|---|
| 0 | `B7` |
| 1 | operation |
| 2-3 | payload length, 0 to 1024 |
| 4-7 | argument |
| 8... | payload |

## Reply

| Byte | Meaning |
|---|---|
| 0 | `7B` |
| 1 | operation |
| 2-3 | payload length, 0 to 32768 |
| 4 | status: 0 OK, 1 unknown operation, 2 bad length or argument, 3 no room, 4 switched off for safety |
| 5-7 | 0 |
| 8... | payload |

A reply ends with a short packet, or an empty one if it is an exact multiple of 512 bytes. If a command does not start with `B7`,
the device ignores everything until the next USB reset or `SET_CONFIGURATION`. The driver resets the device after a timeout.

## Operations

| Op | Name | Argument | Payload | Reply |
|---|---|---|---|---|
| `01` | REG_READ | register | none | 4 bytes |
| `02` | REG_WRITE | register | 4 bytes | none |
| `10` | UART_TX | 0 | bytes to send | none. Status 3 if they do not all fit, and none are sent |
| `11` | UART_RX | most bytes to return, up to 1024 | none | bytes received so far |
| `20` | I2C | bus: 0 pins, 2 port A internal, 3 port B internal | steps, 2 bytes each | 1 byte per step, then 1 result byte |
| `30` | SPI | bit 0: keep chip select low afterwards | bytes to send | the same number of bytes received |
| `40` | JTAG | number of bits | a TMS byte then a TDI byte, for each 8 bits | TDO, 1 byte for each 8 bits |
| `50` | LA_READ | first sample, plus sample count << 16 | none | 2 bytes per sample, port A in the low byte |

**I2C steps** are a step code, then a data byte: `0` start or repeated start, `1` stop, `2` write the data byte (returns 0 for
ACK, 1 for NACK), `3` read a byte (data bit 0 = 1 answers with NACK). The result byte is 0 OK, 1 the clock was held low for too long,
2 another master took the bus, 3 a write was not acknowledged. After an error, every step except stop is skipped.

**JTAG** bits go out lowest bit first. TDO is sampled just before each rising TCK edge.

## Registers

| Address | Name | Access | Meaning |
|---|---|---|---|
| `00` | ID | R | `B17A0001`: the low half is the protocol version |
| `04` | VERSION | R | gateware version, `00MMmmpp` |
| `08` | CLOCK_HZ | R | clock used by every divider below |
| `0C` | LA_DEPTH | R | samples the capture memory holds |
| `10` | STATUS | R | 0 port A fault, 1 port B fault, 2 expansion adapter fitted, 3 safety timer has tripped, 4 UART data lost, 5 UART framing error |
| `14` | CLEAR | W | write 1s to clear STATUS bits 3 to 5 |
| `20` | POWER | RW | 0 A converter, 1 A output switch, 2 B converter, 3 B output switch, 4 A pull-resistor chip out of reset, 5 the same for B |
| `24` | MODE | RW | bits 0-3 port A, 4-7 port B: 0 off, 1 GPIO, 2 UART, 3 I2C, 4 SPI, 5 JTAG |
| `28` | GPIO_DIR | RW | 1 = output. Port A is bits 0-7, port B bits 8-15 |
| `2C` | GPIO_OUT | RW | |
| `30` | PINS | R | live pin levels |
| `34` | CONVERTER | R | voltage of each port's converter in mV, before the output switch: port A in bits 0-15, port B in 16-31 |
| `38` | BATTERY | R | 0-15 battery mV, 16-23 charge %, 24 charging, 25 USB power good, 26 expansion adapter fitted, 31 these values are fresh |
| `40` | UART_CFG | RW | bits 0-15 clock / baud rate - 1 (at least 7), 16 parity on, 17 odd parity, 18 two stop bits |
| `44` | UART_LEVEL | R | bits 0-15 bytes waiting to be read, 16-31 bytes waiting to be sent |
| `48` | I2C_DIV | RW | clock / (4 x bit rate) - 1 |
| `4C` | SPI_CFG | RW | bits 0-15 clock / (2 x bit rate) - 1, 16 CPHA, 17 CPOL. The divider is at least 2 |
| `50` | JTAG_CFG | RW | bits 0-15 clock / (2 x bit rate) - 1 (at least 2), 16 pull TRST low, 17 pull SRST low |
| `60` | LA_CTRL | RW | write: 1 arm, 2 stop, 4 trigger now. Read: 0 idle, 1 filling, 2 waiting for trigger, 3 capturing, 4 done |
| `64` | LA_DIV | RW | clock / sample rate - 1 |
| `68` | LA_LEVEL | RW | bits 0-15 which pins must match, 16-31 the level each must have |
| `6C` | LA_EDGE | RW | bits 0-15 rising edges that trigger, 16-31 falling edges |
| `70` | LA_LEN | RW | samples to keep, 1 to LA_DEPTH |
| `74` | LA_PRE | RW | samples to keep from before the trigger, less than LA_LEN |
| `78` | LA_COUNT | R | samples ready to read once done |

CONVERTER and BATTERY come from the ESP32, which measures them 5 times a second. Both read 0 if it has stopped sending.

A trigger happens when every pin chosen in LA_LEVEL matches and, if any edges are chosen, at least one of them occurs. With nothing
chosen, it triggers as soon as the pre-trigger samples are filled.

If both ports are set to the same bus mode, port A is used and port B stays off.

## Pins in each mode

| Port pin | UART | I2C | SPI | JTAG |
|---|---|---|---|---|
| IO0 (3) | TX, out | SCL | CLK, out | TCK, out |
| IO1 (5) | RX, in | SDA | MOSI, out | TMS, out |
| IO2 (7) | | | MISO, in | TDI, out |
| IO3 (9) | | | CS, out | TDO, in |
| IO4 (11) | | | WP, out high | TRST, open drain |
| IO5 (13) | | | HOLD, out high | SRST, open drain |

Pins 1 and 19 are the port supply, and every even pin is ground.

## Turning a port on

The hardware expects this order. The app does it for you.

1. Set the port's DAC (address 60 on its internal I2C bus): code = (5.153 - volts) / 1.0493 / 3.3 x 4095. Read it back.
2. Turn the converter on (POWER bit 0 or 2) and wait until CONVERTER shows the right voltage. After a higher voltage this can take a
   minute, because the converter only drains slowly.
3. Turn the output switch on (bit 1 or 3) and check the voltage on the port with the INA226 (address 40, register 2, 1.25 mV per count).
4. Release the pull-resistor chip from reset (bit 4 or 5) and set the pulls (TCA6416A at address 20).
5. Set MODE.

If the target has its own supply, leave the converter and the switch off, check the INA226 reads 1.2 to 5.4 V, then go on from step 4.
Never turn the converter on with the switch off while a powered target is connected: the switch then drains the port through 150 ohms.

## Safety

A separate timer runs from the board's own 25 MHz clock, not the USB clock. If 3 seconds pass without a complete command, port power
turns off, every pin becomes an input, and STATUS bit 3 is set. This covers a pulled cable, a crashed app or a sleeping PC. The driver
sends a command every second while the device is in use. A USB reset does the same straight away.

The device also starts in this state. Until a register has been read, every other command is refused with status 4. This means a program
that was cut off cannot carry on as if its settings were still in place: it has to read STATUS and set everything up again.
