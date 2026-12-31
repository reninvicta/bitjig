# bitjig documentation

| If you want to | Read |
|---|---|
| Know what works, what is only simulated and what is missing | [Status and known limits](STATUS.md) |
| Avoid breaking your target, the bitjig or yourself | [Safety](SAFETY.md) |
| Use it from the command line | [App](APP.md) |
| Build the app, driver, FPGA design and firmware | [Building](BUILDING.md) |
| Understand the board, its connectors and pins | [Hardware](HARDWARE.md) |
| Know what the three add-on boards do | [Adapters](ADAPTERS.md) |
| Print and assemble the case | [Case](CASE.md) |
| Order boards | [Order files](../hardware/fab/README.md) |
| Power up a new board for the first time | [First power-on](../bringup/FIRST_POWER_ON.md) |
| Change the FPGA design | [FPGA](FPGA.md) |
| Use or change the Linux driver | [Driver](DRIVER.md) |
| Know what the ESP32 does | [Firmware](FIRMWARE.md) |
| Write your own software for it | [USB protocol](PROTOCOL.md) |
| Run the tests, or see what they cover | [Testing](TESTING.md) |

## The whole thing in one picture

```mermaid
flowchart LR
  subgraph PC
    app[bitjig app] --> drv[kernel driver]
    tools[picocom, i2cdetect...] --> drv
  end
  subgraph bitjig
    phy[USB PHY] <--> fpga[ECP5 FPGA]
    fpga <--> a[Port A: level shifters, supply, protection]
    fpga <--> b[Port B: the same]
    esp[ESP32-S3] -- loads at power-up --> fpga
    esp -- voltages, battery --> fpga
    esp --- ui[screen, buttons, charger]
  end
  drv <-- USB-C, 480 Mbit/s --> phy
  a <--> target[your target]
  b <--> target
```

One command at a time goes from the PC to the FPGA, and each gets one reply. The FPGA does everything that needs exact timing. The
ESP32 only starts the FPGA and looks after the battery and screen.
