#!/bin/sh
# needs yosys, nextpnr-ecp5 and ecppack (or: pip install yowasp-yosys yowasp-nextpnr-ecp5)
set -e; P=${PREFIX-}; mkdir -p ../build
${P}yosys -q -p "read_verilog bringup.v pll.v; synth_ecp5 -top bringup -json ../build/bringup.json"
${P}nextpnr-ecp5 --25k --package CABGA256 --speed 7 --json ../build/bringup.json --lpf bringup.lpf --textcfg ../build/bringup.config --freq 100 -q --report ../build/report.json
${P}ecppack --compress ../build/bringup.config --bit ../esp32/bringup.bit
