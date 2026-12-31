# bitjig rev 0.1 main board: JLCPCB order settings

Files, all in `fab/jlcpcb_main/`:
- `bitjig_main_JLC_gerbers.zip`: upload on the PCB page
- `bitjig_main_JLC_BOM.csv` and `bitjig_main_JLC_CPL.csv`: upload on the assembly page

## PCB page

| Field | Value |
|---|---|
| Base Material | FR-4 |
| Layers | 6 |
| Dimensions | 80 x 150 mm |
| PCB Qty | 5 |
| Product Type | Industrial/Consumer electronics |
| Deburring/Edge rounding (if shown) | Yes |
| Different Design | 1 |
| Delivery Format | Single PCB |
| PCB Thickness | 1.6mm |
| PCB Color | Green |
| Silkscreen | White |
| **Material Type** | **FR4 TG155** |
| **Surface Finish** | **ENIG** |
| Gold thickness (if shown) | 1 U" (or the lowest offered) |
| Outer Copper Weight | 1 oz |
| **Inner Copper Weight** | **1 oz** |
| **Specify Stackup** | **Yes, if a 2116 option is offered with 1 oz inner copper. Otherwise No** |
| **Layer Stackup** | **The code ending 2116B. It has one 2116 sheet (about 0.12 mm) between layers 1 and 2** |
| Impedance Control | No requirement |
| Via Covering | Epoxy Filled & Capped |
| **Min via hole size/diameter** | **0.2mm/(0.3/0.35mm)** |
| Board Outline Tolerance | +/-0.2mm (Regular) |
| **Confirm Production file** | **Yes** |
| Mark on PCB | Remove Mark |
| Electrical Test | Flying Probe Fully Test |
| Gold Fingers | No |
| Castellated Holes | No |
| Press-Fit Hole | No |
| Edge Plating | No |
| Blind Slots | No |
| UL Marking | No |
| Backdrill | No |
| Humidity Indicator Card | No |
| 4-Wire Kelvin Test | No |
| Paper between PCBs | No |
| Appearance Quality | IPC Class 2 Standard |
| Silkscreen Technology | Ink-jet Printing Silkscreen |
| Package Box | With JLCPCB logo |
| Inspection Report | No |

PCB Remark:

> Unused inner-layer via pads were removed on purpose. Please do not add them back.

## Assembly page

| Field | Value |
|---|---|
| PCB Assembly | On, Assemble top side |
| PCBA Type | Standard |
| Assembly Side | Top Side |
| **PCBA Qty** | **2** (Custom Qty) |
| Edge Rails/Fiducials | Added by JLCPCB |
| **Confirm Parts Placement** | **Yes** |
| Stencil Storage | No |
| Fixture Storage | No |
| Parts Selection | By Customer (Self-Service) |
| **Bake Components** | **Yes, unless the fee is large** |
| **Photo Confirmation** | **Yes** |
| Board Cleaning | No |
| Conformal Coating | No |
| Special stencil | No |
| Packaging | Antistatic bubble film |
| **Depanel boards & edge rail before delivery** | **Yes** |
| Solder Paste | High temp. |
| Flying Probe Test | No |
| Nitrogen reflow soldering | No |
| Function test | No |
| Other requirements | No |

## After uploading the BOM and CPL

1. The parts list should show 95 lines and 536 placements per board, all matched. Tick every line: an unticked line is not fitted.
2. J1101 (adapter socket, bottom side) is left out on purpose. Solder it by hand later: Amphenol 20021311-00080T4LF.
3. R504 is left out on purpose. Leave it empty.
4. In the placement preview, check that pin 1 matches the silkscreen on U601, U1001, U802, U901, U501 and J801, and that D901 and
   every other diode has its line at the marked end.
5. J601, J901, J902, J101, J201, J1102 and J701 are through-hole. J601 and J901 had no JLCPCB drawing to compare with, so check that
   they sit over their holes.
6. Set the shipping country to the UK before comparing the price.

Rotations were calculated by matching each part's pads to JLCPCB's own footprint. Nothing has been tested in hardware.
