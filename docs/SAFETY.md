# Safety

## Before you connect a target

- **Low voltage only.** Ports take 0 to 5.4 V. Never connect mains, or anything not isolated from it.
- **The bitjig is not isolated.** Your target's ground becomes your PC's ground. Unplug the target's own mains supply if you are unsure
  how it is grounded, or use a USB isolator.
- **Never connect RS-232, RS-485, CAN or LIN to ports A and B.** They swing to 12 V and below ground. Use the serial adapter.
- **Check which side powers the target.** `--volts` makes the bitjig power it. `--external` means it powers itself. The app refuses
  `--volts` when it already finds a voltage there.
- Pin 1 and 19 are the supply. A ribbon cable plugged in backwards can short it.
- Reading a flash chip that is still on its board also powers that board. Hold the main chip in reset, or remove the flash chip.

## What the bitjig does to protect things

| Risk | What happens |
|---|---|
| The app crashes, or is killed | The driver turns the ports off |
| The PC sleeps, crashes, or the cable is pulled | The FPGA turns the ports off, at the latest after 3 seconds. It uses its own clock, so it works even if USB stops completely |
| A target is still charged, or powered by itself | The app measures the port before turning on its supply, and refuses |
| 1.8 V is asked for just after 5 V | The app waits until the supply has really dropped before connecting it |
| The supply does not reach the right voltage, or falls | The app turns the port off and says so |
| More than about 5.6 V arrives on the supply pin | A circuit on the port cuts the connector off, without any software |
| More than about 7.4 V arrives on a signal pin | The same. The design aims to survive 24 V, but this is **untested** |
| The FPGA and a level shifter drive against each other | The FPGA turns the shifter round first, and lets go before turning it back |

## What it cannot protect against

- Negative or reversed voltages. They pass straight through the protection transistors' body diodes.
- The wrong voltage. If you ask for 5 V on a 1.8 V chip, you get 5 V.
- The expansion connector. It goes straight to the FPGA: 3.3 V at most.

## The battery

- Use a single-cell LiPo with its own protection board, at least 2000 mAh, rated for 1C charging, with a 10k NTC thermistor.
- Connector order is BAT+, thermistor, BAT-. Pack makers differ, so check with a meter first. A reversed pack can be dangerous.
- Leave R504 empty. Fitting it makes the charger believe the battery is always at a safe temperature.
- Stay with it for the first charge, and stop using any pack that is swollen, dented or hot.
