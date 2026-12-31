# Work by other people

| What | Where | Licence |
|---|---|---|
| [LUNA](https://github.com/greatscottgadgets/luna) 0.2.3, Great Scott Gadgets and Katherine J. Temkin | `fpga/usb/usb_core.v` is generated from it | BSD-3-Clause, in `LICENSES/` |
| Symbols and footprints in KiCad's own libraries | inside the KiCad files | CC-BY-SA 4.0 with KiCad's exception for designs that use them |
| Symbols and footprints made from LCSC/EasyEDA data | `hardware/kicad/libraries` (names starting with `JLC-MCP`) | no licence stated by their source. Replace them if that matters to you |

3D models from LCSC/EasyEDA are not included, so a few parts are missing from KiCad's 3D view.

The Rust app downloads its libraries when it is built. `cargo tree` lists them.
