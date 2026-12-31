#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Generates usb_core.v: a USB 2.0 High Speed device with one bulk pipe each way, for the USB3320 PHY.

Needs: pip install luna-usb==0.2.3 amaranth==0.5.10, and yosys (or yowasp-yosys, with YOSYS=yowasp-yosys set)
usb_core.v is kept in the repository, so this only has to be run after changing something here.
"""
import sys
from amaranth import Elaboratable, Module, Signal, Mux, ClockDomain, ResetInserter
from amaranth.back import verilog
from amaranth.hdl.rec import Record
from usb_protocol.emitters import DeviceDescriptorCollection
from luna.gateware.interface import ulpi as luna_ulpi
from luna.gateware.usb.usb2.device import USBDevice
from luna.gateware.usb.usb2.endpoints.stream import USBStreamInEndpoint, USBStreamOutEndpoint
from luna.gateware.usb.usb2.request import StallOnlyRequestHandler
from usb_protocol.types import USBRequestType

VID, PID = 0x1209, 0x0001          # pid.codes test ID. Replace with an assigned one before giving boards to other people.


def descriptors():
    d = DeviceDescriptorCollection()
    with d.DeviceDescriptor() as x:
        x.idVendor, x.idProduct, x.bcdDevice, x.bNumConfigurations = VID, PID, 0.01, 1
        x.bcdUSB = 2.00
        x.bDeviceClass = 0xFF
        x.iManufacturer, x.iProduct, x.iSerialNumber = "bitjig", "bitjig hardware debugger", "0001"
    with d.ConfigurationDescriptor() as c:
        c.bMaxPower = 250            # units of 2 mA. The charger follows the USB-C current, not this figure.
        with c.InterfaceDescriptor() as i:
            i.bInterfaceNumber, i.bInterfaceClass = 0, 0xFF
            for address in (0x01, 0x81):
                with i.EndpointDescriptor() as e:
                    e.bEndpointAddress, e.bmAttributes, e.wMaxPacketSize = address, 2, 512
    return d


class UsbCore(Elaboratable):
    def __init__(self):
        for name, width in (("clk", 1), ("rst", 1), ("ulpi_data_i", 8), ("ulpi_data_o", 8), ("ulpi_data_oe", 1), ("ulpi_dir", 1), ("ulpi_nxt", 1),
                            ("ulpi_stp", 1), ("rx_data", 8), ("rx_valid", 1), ("rx_ready", 1), ("tx_data", 8), ("tx_valid", 1), ("tx_last", 1),
                            ("tx_ready", 1), ("configured", 1), ("high_speed", 1)):
            setattr(self, name, Signal(width, name=name))

    def ports(self):
        return [v for v in self.__dict__.values() if isinstance(v, Signal)]

    def elaborate(self, platform):
        m = Module()
        m.domains.usb = usb = ClockDomain()
        m.d.comb += [usb.clk.eq(self.clk), usb.rst.eq(self.rst)]
        ulpi = Record([("data", [("i", 8), ("o", 8), ("oe", 1)]), ("dir", [("i", 1)]), ("nxt", [("i", 1)]), ("stp", [("o", 1)])])
        m.submodules.device = dev = USBDevice(bus=ulpi, handle_clocking=False)
        control = dev.add_standard_control_endpoint(descriptors())
        control.add_request_handler(StallOnlyRequestHandler(stall_condition=lambda s: s.type != USBRequestType.STANDARD))
        out_ep = USBStreamOutEndpoint(endpoint_number=1, max_packet_size=512)
        in_ep = USBStreamInEndpoint(endpoint_number=1, max_packet_size=512)
        # Both pipes start again, with their data toggles, whenever the device is configured.
        idle = Signal(init=1)
        m.d.usb += idle.eq((in_ep.interface.active_config == 0) | control.interface.config_changed)
        for ep in (out_ep, in_ep):
            wrapped = ResetInserter({"usb": idle})(ep)
            dev.add_endpoint(Named(wrapped, ep.interface))
        m.d.comb += [
            dev.connect.eq(1),
            # The board wires VBUS to the PHY, so use the PHY's own VBUS comparators.
            dev.utmi.use_external_vbus_indicator.eq(0),
            ulpi.data.i.eq(self.ulpi_data_i), self.ulpi_data_o.eq(ulpi.data.o), self.ulpi_data_oe.eq(ulpi.data.oe),
            ulpi.dir.i.eq(self.ulpi_dir), ulpi.nxt.i.eq(self.ulpi_nxt), self.ulpi_stp.eq(ulpi.stp.o),
            self.rx_data.eq(out_ep.stream.payload), self.rx_valid.eq(out_ep.stream.valid & ~idle), out_ep.stream.ready.eq(self.rx_ready),
            in_ep.stream.payload.eq(self.tx_data), in_ep.stream.valid.eq(self.tx_valid & ~idle), in_ep.stream.last.eq(self.tx_last),
            self.tx_ready.eq(in_ep.stream.ready & ~idle),
            self.configured.eq(~idle), self.high_speed.eq(dev.speed == 0),
        ]
        return m


class RegisteredTransmit(Elaboratable):
    """Takes the place of LUNA's ULPITransmitTranslator, with the same signals.

    LUNA passes bytes to the pins through logic, which is too slow to meet the PHY's setup time in this layout. Here the byte on
    the pins always comes from a register, and the next one is fetched when the PHY accepts it.
    """
    def __init__(self):
        self.tx_data, self.tx_valid, self.tx_ready = Signal(8), Signal(), Signal()
        self.op_mode, self.bus_idle, self.busy = Signal(2), Signal(), Signal()
        self.ulpi_out_req, self.ulpi_data_out, self.ulpi_nxt, self.ulpi_stp = Signal(), Signal(8), Signal(), Signal()

    def elaborate(self, platform):
        m = Module()
        raw = self.op_mode == 0b10                              # chirps: no packet ID and no bit stuffing
        with m.FSM(domain="usb") as fsm:
            m.d.comb += self.busy.eq(~fsm.ongoing("IDLE"))
            with m.State("IDLE"):
                with m.If(self.tx_valid & self.bus_idle):
                    m.d.usb += [self.ulpi_out_req.eq(1), self.ulpi_data_out.eq(Mux(raw, 0x40, 0x40 | self.tx_data[:4]))]
                    m.d.comb += self.tx_ready.eq(~raw)
                    m.next = "SEND"
            with m.State("SEND"):
                # If the PHY takes the bus before accepting the command, the command stays here and is offered again.
                with m.If(self.ulpi_nxt & self.bus_idle):
                    m.d.comb += self.tx_ready.eq(1)
                    m.d.usb += self.ulpi_data_out.eq(self.tx_data)
                    with m.If(~self.tx_valid):
                        m.d.usb += [self.ulpi_stp.eq(1), self.ulpi_data_out.eq(Mux(raw, 0xFF, 0))]
                        m.next = "STOP"
            with m.State("STOP"):
                m.d.usb += [self.ulpi_stp.eq(0), self.ulpi_out_req.eq(0), self.ulpi_data_out.eq(0)]
                m.next = "IDLE"
        return m


class Named(Elaboratable):
    """Lets a wrapped endpoint be added to a USBDevice, which looks for .interface."""
    def __init__(self, inner, interface):
        self.inner, self.interface = inner, interface

    def elaborate(self, platform):
        m = Module()
        m.submodules.endpoint = self.inner
        return m


if __name__ == "__main__":
    luna_ulpi.ULPITransmitTranslator = RegisteredTransmit
    core = UsbCore()
    text = verilog.convert(core, name="usb_core", ports=core.ports(), strip_internal_attrs=True)
    with open(sys.argv[1] if len(sys.argv) > 1 else "usb_core.v", "w") as f:
        f.write("// Generated by gen.py from LUNA 0.2.3, Copyright (c) 2020 Great Scott Gadgets, BSD-3-Clause\n"
                "// (see LICENSES/BSD-3-Clause.txt). Do not edit.\n" + text)
