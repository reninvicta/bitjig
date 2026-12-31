# Case

![Case, design render](../hardware/images/case.jpg)

Two shells, a battery box and a deep bay on the back that always has room for an adapter. `hardware/case/bitjig_case.3mf` has every
printed part, including the small spacers. The STL files are the larger parts one by one, in millimetres. It has not been printed yet.

**Before printing,** buy the screen and battery and measure them. The files fit:

- a 1.9 inch 170x320 ST7789 module, 29 x 62 mm, with its glass 14 mm above the board
- a battery of up to 65 x 36 x 10 mm. If yours is thicker or longer, the battery box has to change

**Printing:** PETG, not PLA, which softens in a hot car. Designed for a 0.25 mm nozzle. Print the end blank, one button and the bay cover
first, and check that they fit.

**You also need:** M2.5 screws, four 20 mm and two 6 mm, a 1.5 mm soft open-cell foam pad for the battery, and polyimide tape.

## Assembly

1. Slide the two blanks and the chip hatch into the bay cover.
2. Lay the battery in its box, leads at the bulge, with the foam on top. Nothing may press on it. Fit the shield with the 6 mm screws.
3. Lay the front shell face down and drop in the six buttons.
4. With USB and battery unplugged, plug the screen into the board. Check the order printed on it: GND VCC SCL SDA RES DC CS BLK. Some
   modules swap GND and VCC, which can destroy the screen.
5. Lower the board into the front shell and press every button.
6. Check the battery plug with a meter (BAT+, thermistor, BAT-), then plug it in. See [Safety](SAFETY.md).
7. Close the battery box, leads tucked into the bulge, and fit two 20 mm screws.
8. Put the spacers on the board, tall one first, then the thin one. With an adapter, its board takes the thin one's place.
9. Fit the bay cover and the last two 20 mm screws. Screws cut into plastic: turn slowly and stop when snug.
