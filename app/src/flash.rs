// SPDX-License-Identifier: AGPL-3.0-or-later
//! SPI flash: identify and read.
use crate::link::*;

pub struct Id {
    pub raw: [u8; 3],
    pub size: Option<u64>,
}

pub fn id(d: &Device) -> Res<Id> {
    d.xfer(op::SPI, 0, &[0xAB], 1)?; // wake it if it is in deep power-down
    let r = d.xfer(op::SPI, 0, &[0x9F, 0, 0, 0], 4)?;
    let raw = [r[1], r[2], r[3]];
    if raw == [0xFF; 3] || raw == [0; 3] {
        return Err(format!("no flash chip answered (read {:02x} {:02x} {:02x}). Check CS, CLK, MOSI, MISO and the supply", raw[0], raw[1], raw[2]));
    }
    // the capacity byte is a power of two for nearly every maker
    let size = matches!(raw[2], 0x10..=0x1C).then(|| 1u64 << raw[2]);
    Ok(Id { raw, size })
}

pub fn maker(m: u8) -> &'static str {
    match m {
        0xEF => "Winbond",
        0xC8 => "GigaDevice",
        0xC2 => "Macronix",
        0x20 => "Micron or XMC",
        0x01 => "Infineon (Spansion)",
        0x1F => "Renesas (Adesto)",
        0x9D => "ISSI",
        0xBF => "Microchip (SST)",
        0x85 => "Puya",
        0x5E => "Zbit",
        0x68 => "Boya",
        _ => "unknown maker",
    }
}

/// `slot` is the most bytes per command, so that a slow clock cannot make one last too long.
pub fn read(d: &Device, at: u64, len: u64, slot: usize, mut put: impl FnMut(&[u8]) -> Res<()>) -> Res<()> {
    let a = (at as u32).to_be_bytes();
    if at + len > 1 << 24 {
        d.xfer(op::SPI, 1, &[0x13, a[0], a[1], a[2], a[3]], 5)?;
    } else {
        d.xfer(op::SPI, 1, &[0x03, a[1], a[2], a[3]], 4)?;
    }
    let mut left = len;
    while left > 0 {
        let n = left.min(slot as u64) as usize;
        left -= n as u64;
        put(&d.xfer(op::SPI, (left > 0) as u32, &vec![0; n], n)?)?;
    }
    Ok(())
}
