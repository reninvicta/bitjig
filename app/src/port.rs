// SPDX-License-Identifier: AGPL-3.0-or-later
//! Turns a port's supply on and off in the order the board needs.
use crate::link::*;
use std::thread::sleep;
use std::time::{Duration, Instant};

#[derive(Clone, Copy, PartialEq, Eq, Debug, clap::ValueEnum)]
pub enum Port {
    A,
    B,
}
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Supply {
    /// bitjig powers the target at this voltage
    Volts(f64),
    /// the target has its own supply, which bitjig measures
    External,
}
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Mode {
    Off = 0,
    Uart = 2,
    I2c = 3,
    Spi = 4,
    Jtag = 5,
}

const DAC: u8 = 0x60;
const MONITOR: u8 = 0x40;
const PULLS: u8 = 0x20;

/// Volts to DAC code: Vport = 0.5 (1 + 511/61.9 + 511/487) - (511/487) Vdac, and the DAC's reference is 3.3 V.
pub fn dac_code(volts: f64) -> u16 {
    let (top, slope) = (0.5 * (1.0 + 511.0 / 61.9 + 511.0 / 487.0), 511.0 / 487.0);
    ((top - volts) / slope / 3.3 * 4095.0).round().clamp(0.0, 4095.0) as u16
}

impl Port {
    fn n(self) -> u32 {
        self as u32
    }
    fn bus(self) -> u32 {
        2 + self.n()
    }
    fn chip(self, d: &Device, addr: u8, tx: &[u8], n: usize) -> Res<Vec<u8>> {
        d.i2c(self.bus(), addr, tx, n)?
            .ok_or_else(|| format!("port {self:?}: internal chip {addr:#04x} does not answer. This is a fault in the bitjig, not in your target"))
    }
    pub fn volts(self, d: &Device) -> Res<f64> {
        let r = self.chip(d, MONITOR, &[2], 2)?;
        Ok(u16::from_be_bytes([r[0], r[1]]) as f64 * 1.25e-3)
    }
    pub fn amps(self, d: &Device) -> Res<f64> {
        let r = self.chip(d, MONITOR, &[1], 2)?;
        Ok(i16::from_be_bytes([r[0], r[1]]) as f64 * 2.5e-6 / 0.1)
    }
    pub fn off(self, d: &Device) -> Res<()> {
        let (en, sw) = (1 << (2 * self.n()), 2 << (2 * self.n()));
        d.change(reg::MODE, 15 << (4 * self.n()), 0)?;
        if d.read(reg::POWER)? & sw != 0 {
            // with the converter on and the switch off, the switch drains what is left on the port
            d.change(reg::POWER, sw, 0)?;
            sleep(Duration::from_millis(50));
        }
        d.change(reg::POWER, en | sw | 16 << self.n(), 0)
    }

    pub fn on(self, d: &Device, supply: Supply, mode: Mode, pulls: bool) -> Res<f64> {
        let r = self.try_on(d, supply, mode, pulls);
        if r.is_err() {
            let _ = self.off(d);
        }
        r
    }

    fn try_on(self, d: &Device, supply: Supply, mode: Mode, pulls: bool) -> Res<f64> {
        let (en, sw, run) = (1 << (2 * self.n()), 2 << (2 * self.n()), 16 << self.n());
        self.off(d)?;
        let got = match supply {
            Supply::Volts(v) => {
                if !(1.7..=5.1).contains(&v) {
                    return Err("the port voltage must be 1.7 to 5.1 V".into());
                }
                sleep(Duration::from_millis(20));
                let before = self.volts(d)?;
                if before > 0.7 {
                    return Err(format!("port {self:?} already has {before:.2} V on it. If the target powers itself, use --external. If its cable was just pulled, wait a few seconds"));
                }
                let code = dac_code(v);
                self.chip(d, DAC, &[(code >> 8) as u8, code as u8], 0)?;
                let r = self.chip(d, DAC, &[], 3)?;
                if (r[1] as u16) << 4 | (r[2] as u16) >> 4 != code {
                    return Err(format!("port {self:?}: the voltage setting did not stick. Not turning it on"));
                }
                d.change(reg::POWER, 0, en)?;
                self.wait_converter(d, v)?;
                d.change(reg::POWER, 0, sw)?;
                let start = Instant::now();
                loop {
                    let got = self.volts(d)?;
                    if (got - v).abs() <= v * 0.05 {
                        break got;
                    }
                    if got > v * 1.08 || start.elapsed() > Duration::from_millis(500) {
                        return Err(format!(
                            "port {self:?} is at {got:.2} V instead of {v:.2} V, so it was turned off. Is the target shorted or drawing too much?"
                        ));
                    }
                }
            }
            Supply::External => {
                sleep(Duration::from_millis(20));
                let got = self.volts(d)?;
                if !(1.2..=5.4).contains(&got) {
                    return Err(format!("the target's supply on port {self:?} reads {got:.2} V. It must be 1.2 to 5.4 V on pin 1 or 19"));
                }
                got
            }
        };
        d.change(reg::POWER, 0, run)?;
        sleep(Duration::from_millis(1));
        if pulls {
            // expander outputs: bit n is a 10k pull on IOn, bit 8 + 2n a 2.2k one on IOn (IO0 to IO3)
            let up: u16 = match mode {
                Mode::Uart => 1 << 1,          // RX
                Mode::I2c => 1 << 8 | 1 << 10, // SCL, SDA
                Mode::Spi => 1 << 2,           // MISO
                Mode::Jtag => 1 << 3,          // TDO
                Mode::Off => 0,
            };
            self.chip(d, PULLS, &[2, up as u8, (up >> 8) as u8], 0)?;
            self.chip(d, PULLS, &[6, !up as u8, (!up >> 8) as u8], 0)?;
        }
        d.change(reg::MODE, 15 << (4 * self.n()), (mode as u32) << (4 * self.n()))?;
        Ok(got)
    }

    /// The converter keeps an earlier, higher voltage for a while. Never connect it until it has reached the new one.
    fn wait_converter(self, d: &Device, v: f64) -> Res<()> {
        let start = Instant::now();
        let mut told = false;
        loop {
            if d.read(reg::BATTERY)? >> 31 == 0 {
                if start.elapsed() > Duration::from_secs(2) {
                    return Err("the bitjig's own controller is not reporting voltages, so the port cannot be checked. Not turning it on".into());
                }
            } else {
                let got = (d.read(reg::CONVERTER)? >> (16 * self.n()) & 0xFFFF) as f64 / 1000.0;
                // the first good reading may be from just before the change, so give it time to be replaced
                if (got - v).abs() <= v * 0.04 && start.elapsed() > Duration::from_millis(450) {
                    return Ok(());
                }
                if got < v && start.elapsed() > Duration::from_secs(2) {
                    return Err(format!("port {self:?}: the converter only reached {got:.2} V"));
                }
                if start.elapsed() > Duration::from_secs(90) {
                    return Err(format!("port {self:?}: the converter is stuck at {got:.2} V"));
                }
                if !told && start.elapsed() > Duration::from_secs(1) {
                    eprintln!("Waiting for port {self:?} to drain from {got:.1} V to {v:.1} V...");
                    told = true;
                }
            }
            sleep(Duration::from_millis(50));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn dac() {
        assert_eq!(dac_code(5.1526), 0);
        assert!(dac_code(5.1) > 0 && dac_code(1.7) < 4095);
        let back = |c: u16| 0.5 * (1.0 + 511.0 / 61.9 + 511.0 / 487.0) - 511.0 / 487.0 * 3.3 * c as f64 / 4095.0;
        for v in [1.8, 2.5, 3.3, 5.0] {
            assert!((back(dac_code(v)) - v).abs() < 0.001);
        }
    }
}
