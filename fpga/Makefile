# SPDX-License-Identifier: AGPL-3.0-or-later
# Needs yosys, nextpnr-ecp5 and ecppack (OSS CAD Suite), or: pip install yowasp-yosys yowasp-nextpnr-ecp5; make PREFIX=yowasp-
PREFIX ?=
SRC = $(filter-out rtl/top.v,$(wildcard rtl/*.v)) rtl/top.v usb/usb_core.v
SEED ?= 1
build/bitjig.bit: build/bitjig.config
	$(PREFIX)ecppack --compress $< --bit $@
build/bitjig.config: build/bitjig.json constraints/bitjig.lpf
	$(PREFIX)nextpnr-ecp5 --25k --package CABGA256 --speed 7 --json $< --lpf constraints/bitjig.lpf --textcfg $@ --seed $(SEED) --report build/report.json --detailed-timing-report -q -l build/nextpnr.log
build/bitjig.json: $(SRC)
	mkdir -p build
	$(PREFIX)yosys -q -l build/yosys.log -p "read_verilog $(SRC); synth_ecp5 -abc9 -top top -json $@"
clean:
	rm -rf build
.PHONY: clean
