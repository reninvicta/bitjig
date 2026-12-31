# SPDX-License-Identifier: AGPL-3.0-or-later
RTL = $(filter-out ../fpga/rtl/top.v ../fpga/rtl/system.v,$(wildcard ../fpga/rtl/*.v))
VFLAGS = --cc --build -j 2 -O3 --x-assign fast --x-initial 0 -Wno-lint -CFLAGS "-std=c++17 -O2 -I.."
test: test_core test_usb
	./test_usb
	./test_core
test_core: test_core.cpp board.hpp $(RTL)
	verilator $(VFLAGS) --top-module bitjig_core --exe --Mdir obj_test -o ../test_core test_core.cpp $(RTL)
test_usb: test_usb.cpp $(RTL) ../fpga/rtl/system.v ../fpga/usb/usb_core.v
	verilator $(VFLAGS) --top-module system -GMS=300 --exe --Mdir obj_usb -o ../test_usb $^
# The server's timers are shortened because simulated time runs about 100 times slower than real time inside the test machine.
usbip_server: usbip_server.cpp board.hpp $(RTL)
	verilator $(VFLAGS) --top-module bitjig_core -GSAFE_CYCLES=1500000 -GSTRETCH_CYCLES=60000 --exe --Mdir obj_server -LDFLAGS "-static" -o ../usbip_server usbip_server.cpp $(RTL)
clean:
	rm -rf obj_* test_core test_usb usbip_server
.PHONY: test clean
