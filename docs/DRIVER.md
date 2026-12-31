# Linux driver

`driver/bitjig.c`, one kernel module. It gives each bitjig:

| | For |
|---|---|
| `/dev/bitjigN` | raw commands, used by the app |
| `/dev/ttyBJN` | a normal serial port |
| `/dev/i2c-N` | a normal I2C bus. `dmesg` shows its number, and so does `bitjig info` |

The serial port and I2C bus only do something while a port is powered and in the right mode, for example with `bitjig uart --tty` or
`bitjig i2c bus`. All three can be used at once.

## Your own programs

`driver/bitjig.h` has two ioctls. `BITJIG_XFER` sends one command from the [protocol](PROTOCOL.md) and returns its reply. `BITJIG_INFO`
returns the numbers of the serial port and I2C bus. A successful ioctl only means that the device answered, so also check `status`.

Keep each command under 3 seconds, for example by sending fewer SPI bytes at a very slow clock. Otherwise the device's safety timer
turns the ports off halfway.

## Behaviour worth knowing

- **Keeping ports on.** While `/dev/bitjigN` or `/dev/ttyBJN` is open, the driver sends the device a command every second. When the last
  one closes, however the program ended, it drains and turns off both ports.
- **Unplugging** is safe at any time. Open programs get an error.
- **If the device stops answering** for 4 seconds, the driver resets it. The ports are off afterwards.
- **Sleep.** The driver turns the ports off before the PC sleeps, and does not turn them on again.
- **Serial settings:** 8 data bits, any parity, 1 or 2 stop bits, 916 baud to 7.5 Mbaud. No modem or flow control lines.
- The device needs a High Speed port.
