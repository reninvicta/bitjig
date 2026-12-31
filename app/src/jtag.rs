// SPDX-License-Identifier: AGPL-3.0-or-later
//! JTAG chain scan.
use crate::link::*;

/// Clocks TMS and TDI bits out and returns TDO. `slot` limits each command to a safe length at slow clocks.
pub fn shift(d: &Device, bits: &[(bool, bool)], slot: usize) -> Res<Vec<bool>> {
    let mut out = Vec::with_capacity(bits.len());
    for part in bits.chunks(slot) {
        let pack = |f: fn(&(bool, bool)) -> bool| part.chunks(8).map(move |b| b.iter().enumerate().fold(0u8, |a, (i, x)| a | (f(x) as u8) << i));
        let bytes: Vec<u8> = pack(|x| x.0).zip(pack(|x| x.1)).flat_map(|(m, i)| [m, i]).collect();
        let r = d.xfer(op::JTAG, part.len() as u32, &bytes, part.len().div_ceil(8))?;
        out.extend((0..part.len()).map(|i| r[i / 8] >> (i % 8) & 1 == 1));
    }
    Ok(out)
}

#[derive(Debug, PartialEq)]
pub enum Tap {
    Id(u32),
    /// present, but has no ID code
    NoId,
}

/// After a reset every chip puts its ID code, or a single 0, in the chain. Ones were shifted in behind them.
pub fn decode(bits: &[bool]) -> Res<Vec<Tap>> {
    if bits.iter().all(|&b| b) {
        return Err("TDO never went low. Check that the target is powered, and the TDO, TCK and TMS wires".into());
    }
    if bits.iter().all(|&b| !b) {
        return Err("TDO is stuck low. Check the TDO wire, and that TDI and TDO are not swapped".into());
    }
    let (mut v, mut i) = (Vec::new(), 0);
    loop {
        let rest = &bits[i..];
        if rest.len() < 32 {
            return Err("the chain is longer than this scan, or TDO is picking up noise".into());
        }
        if rest[..32].iter().all(|&b| b) {
            return Ok(v);
        }
        if rest[0] {
            v.push(Tap::Id((0..32).fold(0, |a, k| a | (rest[k] as u32) << k)));
            i += 32;
        } else {
            v.push(Tap::NoId);
            i += 1;
        }
    }
}

pub fn scan(d: &Device, slot: usize) -> Res<Vec<Tap>> {
    let go = |s: &str| -> Vec<(bool, bool)> { s.bytes().map(|b| (b == b'1', true)).collect() };
    shift(d, &go("111110100"), slot)?; // reset, idle, select DR, capture, shift
    let bits = shift(d, &vec![(false, true); 1056], slot)?;
    shift(d, &go("11111"), slot)?;
    decode(&bits)
}

pub fn maker(id: u32) -> &'static str {
    match id >> 1 & 0x7FF {
        0x23B => "ARM core",
        0x021 => "Lattice",
        0x049 => "AMD (Xilinx)",
        0x06E => "Intel (Altera)",
        0x020 => "STMicroelectronics",
        0x01F => "Microchip (Atmel)",
        0x029 => "Microchip",
        0x017 => "Texas Instruments",
        0x015 => "NXP",
        0x612 => "Espressif",
        0x144 => "Nordic",
        0x40D => "Gowin",
        0x489 => "SiFive",
        _ => "unknown maker",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn chain(parts: &[Tap]) -> Vec<bool> {
        let mut v = Vec::new();
        for p in parts {
            match p {
                Tap::Id(x) => v.extend((0..32).map(|k| x >> k & 1 == 1)),
                Tap::NoId => v.push(false),
            }
        }
        v.resize(1056, true);
        v
    }
    #[test]
    fn chains() {
        let c = [Tap::Id(0x41111043), Tap::NoId, Tap::NoId, Tap::Id(0x4BA00477)];
        assert_eq!(decode(&chain(&c)).unwrap(), c);
        assert!(decode(&[true; 1056]).is_err());
        assert!(decode(&[false; 1056]).is_err());
        assert_eq!((maker(0x41111043), maker(0x4BA00477)), ("Lattice", "ARM core"));
    }
}
