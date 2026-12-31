// SPDX-License-Identifier: AGPL-3.0-or-later
//! Logic analyser: triggers and output files.
use crate::link::*;
use std::fmt::Write;

/// Channel names are a0 to a7 and b0 to b7.
pub fn channel(s: &str) -> Res<u32> {
    let b = s.trim().to_ascii_lowercase().into_bytes();
    match b[..] {
        [p @ (b'a' | b'b'), n @ b'0'..=b'7'] => Ok((p - b'a') as u32 * 8 + (n - b'0') as u32),
        _ => Err(format!("unknown channel {s:?}: use a0 to a7 or b0 to b7")),
    }
}
pub fn name(ch: u32) -> String {
    format!("{}{}", if ch < 8 { 'a' } else { 'b' }, ch % 8)
}

/// "a0=fall,a1=1" to the LA_LEVEL and LA_EDGE registers.
pub fn trigger(s: &str) -> Res<(u32, u32)> {
    let (mut level, mut edge) = (0, 0);
    for part in s.split(',').filter(|p| !p.trim().is_empty()) {
        let (ch, what) = part.split_once('=').ok_or_else(|| format!("trigger {part:?} should look like a0=rise, a0=fall, a0=1 or a0=0"))?;
        let c = channel(ch)?;
        if (level | edge | edge >> 16) >> c & 1 == 1 {
            return Err(format!("the trigger names {} twice", name(c)));
        }
        match what.trim().to_ascii_lowercase().as_str() {
            "1" | "high" => level |= 0x10001 << c,
            "0" | "low" => level |= 1 << c,
            "rise" | "r" => edge |= 1 << c,
            "fall" | "f" => edge |= 0x10000 << c,
            "edge" | "e" => edge |= 0x10001 << c,
            w => return Err(format!("unknown trigger {w:?}: use rise, fall, edge, 1 or 0")),
        }
    }
    Ok((level, edge))
}

/// Reads finished samples.
pub fn fetch(d: &Device, count: u32) -> Res<Vec<u16>> {
    let mut v = Vec::with_capacity(count as usize);
    while (v.len() as u32) < count {
        let (at, n) = (v.len() as u32, (count - v.len() as u32).min(8192));
        let r = d.xfer(op::LA_READ, at | n << 16, &[], 2 * n as usize)?;
        v.extend(r.chunks(2).map(|b| b[0] as u16 | (b[1] as u16) << 8));
    }
    Ok(v)
}

/// `ticks` device clocks of `clock` Hz per sample. Times are worked out from the start each time, so rounding never adds up.
pub fn vcd(samples: &[u16], channels: &[u32], ticks: u64, clock: u32) -> String {
    let ps = |i: usize| (i as u128 * ticks as u128 * 1_000_000_000_000 / clock as u128) as u64;
    let mut o = String::from("$comment bitjig capture $end\n$timescale 1 ps $end\n$scope module bitjig $end\n");
    let id = |i: usize| (b'!' + i as u8) as char;
    for (i, &c) in channels.iter().enumerate() {
        let _ = writeln!(o, "$var wire 1 {} {} $end", id(i), name(c));
    }
    o += "$upscope $end\n$enddefinitions $end\n";
    let mut last = None;
    for (n, &s) in samples.iter().enumerate() {
        let mut stamped = false;
        for (i, &c) in channels.iter().enumerate() {
            let bit = s >> c & 1;
            if last.map(|l: u16| l >> c & 1) != Some(bit) {
                if !stamped {
                    let _ = writeln!(o, "#{}", ps(n));
                    stamped = true;
                }
                let _ = writeln!(o, "{bit}{}", id(i));
            }
        }
        last = Some(s);
    }
    let _ = writeln!(o, "#{}", ps(samples.len()));
    o
}

pub fn csv(samples: &[u16], channels: &[u32], ticks: u64, clock: u32) -> String {
    let mut o = String::from("time_s");
    for &c in channels {
        o += ",";
        o += &name(c);
    }
    o += "\n";
    for (n, s) in samples.iter().enumerate() {
        let _ = write!(o, "{:.12}", n as f64 * ticks as f64 / clock as f64);
        for &c in channels {
            o += if s >> c & 1 == 1 { ",1" } else { ",0" };
        }
        o += "\n";
    }
    o
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn triggers() {
        assert_eq!(trigger("a0=fall, a1=1,b7=0").unwrap(), (0x0002_8002, 0x0001_0000));
        assert_eq!(trigger("").unwrap(), (0, 0));
        for bad in ["a8=1", "c0=1", "a0", "a0=maybe", "=1", "a0=1,a0=0"] {
            assert!(trigger(bad).is_err(), "{bad}");
        }
    }
    #[test]
    fn files() {
        let s = [0u16, 1, 1, 0x100];
        let v = vcd(&s, &[0, 8], 1, 60_000_000);
        assert!(v.contains("$var wire 1 ! a0 $end") && v.contains("$var wire 1 \" b0 $end"));
        assert!(v.ends_with("#0\n0!\n0\"\n#16666\n1!\n#50000\n0!\n1\"\n#66666\n"), "{v}");
        assert_eq!(csv(&s[..2], &[0, 8], 60, 60_000_000), "time_s,a0,b0\n0.000000000000,0,0\n0.000001000000,1,0\n");
    }
}
