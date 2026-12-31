# Status and known limits

Last updated 31 December 2026, for hardware rev 0.1 and software 0.1.0.

**No board has been made.** Everything below was checked by tools and simulation only.

| Part | Checked how | Not checked |
|---|---|---|
| Main board | KiCad electrical and design rules, no errors, nothing unconnected. Circuits compared with datasheets | Anything in hardware. No independent review by a person yet |
| Adapters | KiCad electrical and design rules | Anything in hardware, and no software supports them yet |
| FPGA design | 230 checks in simulation, including the USB core at the PHY's pins. Meets timing in the place-and-route tool | A real USB PHY, real targets, real cables |
| Kernel driver | Runs in a virtual Linux 6.8 machine against the simulated FPGA. Kernel's static checker finds nothing | Other kernel versions, other architectures than arm64, suspend and resume |
| App | Same virtual machine, 56 checks | Real targets |
| ESP32 firmware | Simulated board | The real screen, battery and sleep mode |
| Case | Modelled and checked for fit | Printed |

## Limits by design in this version

- **High Speed only.** It needs a USB 2.0 High Speed port. The driver refuses a slower one with a clear message.
- **USB ID 1209:0001** is the shared pid.codes test ID. It must be replaced with an assigned one before boards are given to other people.
- **Logic analyser depth is 32,768 samples**, held inside the FPGA. The 8 MB memory chip on the board is not used yet.
- **SPI and JTAG run at 10 MHz at most**, because inputs are sampled by the 60 MHz system clock.
- **Flash chips can be read, not written.**
- **One of each protocol at a time.** Ports A and B can run different ones together, but not two UARTs, for example.
- **Not a galvanically isolated device.** The target's ground is connected to the PC's.
- Linux only.

## Known weak points of the hardware, rev 0.1

- Some FPGA decoupling capacitors are 8 to 9 mm from their supply pins, and the ESP32's 22 uF capacitor is about 18 mm away.
- The battery connector is rated for 3 A, but the protection circuit trips at about 5 A.
- The capture memory (W956D8MBYA5I) is not recommended for new designs. W957D8MFYA5I fits the same pads.
- The flash and serial adapters have no alignment marks for the assembly machine.
- USB PHY timing: the budgets in `fpga/timing.py` use typical figures for the PHY and the FPGA's clock-to-pin delay. They have about
  0.3 ns to spare, so check them against the datasheets, and test USB for a long time, before relying on it.

## Not done yet

Capture memory, triggers in and out on the aux port, writing flash, JTAG beyond listing chips, SWD, glitching, on-screen menus, and
software for the adapters.
