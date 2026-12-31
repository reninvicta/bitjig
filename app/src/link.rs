// SPDX-License-Identifier: AGPL-3.0-or-later
//! Talks to the kernel driver. See docs/PROTOCOL.md for the operations and registers.
use std::fs::{self, File, OpenOptions};
use std::io;
use std::os::fd::AsRawFd;

pub type Res<T> = Result<T, String>;

pub mod op {
    pub const REG_READ: u8 = 0x01;
    pub const REG_WRITE: u8 = 0x02;
    pub const UART_TX: u8 = 0x10;
    pub const UART_RX: u8 = 0x11;
    pub const I2C: u8 = 0x20;
    pub const SPI: u8 = 0x30;
    pub const JTAG: u8 = 0x40;
    pub const LA_READ: u8 = 0x50;
}
pub mod reg {
    pub const CLOCK_HZ: u32 = 0x08;
    pub const LA_DEPTH: u32 = 0x0C;
    pub const STATUS: u32 = 0x10;
    pub const CLEAR: u32 = 0x14;
    pub const POWER: u32 = 0x20;
    pub const MODE: u32 = 0x24;
    pub const PINS: u32 = 0x30;
    pub const CONVERTER: u32 = 0x34;
    pub const BATTERY: u32 = 0x38;
    pub const UART_CFG: u32 = 0x40;
    pub const I2C_DIV: u32 = 0x48;
    pub const SPI_CFG: u32 = 0x4C;
    pub const JTAG_CFG: u32 = 0x50;
    pub const LA_CTRL: u32 = 0x60;
    pub const LA_DIV: u32 = 0x64;
    pub const LA_LEVEL: u32 = 0x68;
    pub const LA_EDGE: u32 = 0x6C;
    pub const LA_LEN: u32 = 0x70;
    pub const LA_PRE: u32 = 0x74;
    pub const LA_COUNT: u32 = 0x78;
}
pub const TRIPPED: u32 = 1 << 3;

#[repr(C)]
struct Xfer {
    op: u8,
    status: u8,
    tx_len: u16,
    arg: u32,
    rx_len: u32,
    reserved: u32,
    tx: u64,
    rx: u64,
}
#[repr(C)]
#[derive(Default, Debug)]
pub struct Info {
    pub i2c_bus: i32,
    pub tty: i32,
    pub version: u32,
    reserved: u32,
}
const fn ioc(dir: u32, nr: u32, size: usize) -> u32 {
    dir << 30 | (size as u32) << 16 | (b'J' as u32) << 8 | nr
}
const XFER: u32 = ioc(3, 0x40, std::mem::size_of::<Xfer>());
const INFO: u32 = ioc(2, 0x41, std::mem::size_of::<Info>());

/// An open device. The driver turns the ports off when it is dropped, or if the program dies.
pub struct Device {
    file: File,
    pub path: String,
    pub clock: u32,
}

/// Every /dev/bitjigN, in order.
pub fn devices() -> Vec<String> {
    let mut v: Vec<(u32, String)> = fs::read_dir("/dev")
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let n = e.file_name().into_string().ok()?;
            Some((n.strip_prefix("bitjig")?.parse().ok()?, format!("/dev/{n}")))
        })
        .collect();
    v.sort();
    v.into_iter().map(|x| x.1).collect()
}

impl Device {
    pub fn open(which: Option<&str>) -> Res<Device> {
        let path = match which {
            Some(p) if p.starts_with('/') => p.to_string(),
            Some(n) => format!("/dev/bitjig{n}"),
            None => match devices().as_slice() {
                [one] => one.clone(),
                [] => return Err("no bitjig found. Is it plugged in and switched on, and is the driver loaded (sudo modprobe bitjig)?".into()),
                many => return Err(format!("more than one bitjig is connected: choose with --device ({})", many.join(", "))),
            },
        };
        let file = OpenOptions::new().read(true).write(true).open(&path).map_err(|e| match e.kind() {
            io::ErrorKind::PermissionDenied => format!("not allowed to open {path}. Install driver/60-bitjig.rules, then unplug and replug the device"),
            _ => format!("cannot open {path}: {e}"),
        })?;
        let mut d = Device { file, path, clock: 0 };
        d.clock = d.read(reg::CLOCK_HZ)?;
        Ok(d)
    }

    pub fn info(&self) -> Res<Info> {
        let mut i = Info::default();
        // SAFETY: the driver writes one Info to the pointer
        if unsafe { libc::ioctl(self.file.as_raw_fd(), INFO as _, &mut i) } < 0 {
            return Err(format!("{}: {}", self.path, io::Error::last_os_error()));
        }
        Ok(i)
    }

    /// One command. `room` is the longest reply to expect.
    pub fn xfer(&self, op: u8, arg: u32, tx: &[u8], room: usize) -> Res<Vec<u8>> {
        let mut rx = vec![0u8; room];
        let mut x = Xfer { op, status: 0, tx_len: tx.len() as u16, arg, rx_len: room as u32, reserved: 0, tx: tx.as_ptr() as u64, rx: rx.as_mut_ptr() as u64 };
        // SAFETY: tx and rx outlive the call and the driver stays inside the lengths given
        if unsafe { libc::ioctl(self.file.as_raw_fd(), XFER as _, &mut x) } < 0 {
            let e = io::Error::last_os_error();
            return Err(match e.raw_os_error() {
                Some(libc::ENODEV) => "the bitjig was unplugged".into(),
                Some(libc::ETIMEDOUT | libc::EIO | libc::EPROTO | libc::EPIPE) => {
                    "the bitjig stopped answering, so it was reset. Its ports are off. Try again".into()
                }
                _ => format!("{}: {e}", self.path),
            });
        }
        match x.status {
            0 => {
                rx.truncate(x.rx_len as usize);
                Ok(rx)
            }
            1 => Err(format!("the device does not support operation {op:02x}. Its gateware may be older than this app")),
            2 => Err(format!("the device refused operation {op:02x} (argument {arg:#x}, {} bytes)", tx.len())),
            3 => Err("the device's buffer is full".into()),
            4 => Err("the bitjig switched itself off because it heard nothing from the PC for 3 seconds. Start again".into()),
            s => Err(format!("unknown status {s}")),
        }
    }

    pub fn read(&self, reg: u32) -> Res<u32> {
        let r = self.xfer(op::REG_READ, reg, &[], 4)?;
        Ok(u32::from_le_bytes(r.try_into().map_err(|_| "short register reply")?))
    }
    pub fn write(&self, reg: u32, value: u32) -> Res<()> {
        self.xfer(op::REG_WRITE, reg, &value.to_le_bytes(), 0).map(|_| ())
    }
    pub fn change(&self, reg: u32, clear: u32, set: u32) -> Res<()> {
        self.write(reg, self.read(reg)? & !clear | set)
    }

    /// Writes `tx`, then reads `n` bytes, on one I2C bus. Ok(None) means nothing answered at that address.
    pub fn i2c(&self, bus: u32, addr: u8, tx: &[u8], n: usize) -> Res<Option<Vec<u8>>> {
        #[derive(Clone, Copy, PartialEq)]
        enum K {
            Other,
            Addr,
            Read,
        }
        let mut steps: Vec<(u8, u8, K)> = Vec::new();
        if !tx.is_empty() || n == 0 {
            steps.push((0, 0, K::Other));
            steps.push((2, addr << 1, K::Addr));
            steps.extend(tx.iter().map(|&b| (2, b, K::Other)));
        }
        if n > 0 {
            steps.push((0, 0, K::Other));
            steps.push((2, addr << 1 | 1, K::Addr));
            steps.extend((0..n).map(|i| (3, (i == n - 1) as u8, K::Read)));
        }
        steps.push((1, 0, K::Other));
        let mut out = Vec::with_capacity(n);
        for chunk in steps.chunks(64) {
            let bytes: Vec<u8> = chunk.iter().flat_map(|s| [s.0, s.1]).collect();
            let r = self.xfer(op::I2C, bus, &bytes, chunk.len() + 1)?;
            let result = *r.last().ok_or("empty I2C reply")?;
            if result != 0 {
                if chunk.last().map(|s| s.0) != Some(1) {
                    self.xfer(op::I2C, bus, &[1, 0], 2)?; // let go of the bus
                }
                return match result {
                    1 => Err("I2C: the clock line stayed low. Check the wiring, the pull-ups and the target's supply".into()),
                    2 => Err("I2C: the data line was held low by something else".into()),
                    _ if chunk.iter().zip(&r).any(|(s, &a)| s.2 == K::Addr && a == 1) => Ok(None),
                    _ => Err(format!("I2C: the chip at {addr:#04x} refused a byte")),
                };
            }
            out.extend(chunk.iter().zip(&r).filter(|(s, _)| s.2 == K::Read).map(|(_, &b)| b));
        }
        Ok(Some(out))
    }

    /// Clock divider for a rate: `ticks` clocks make one period at divider 0. Never faster than asked.
    pub fn divider(&self, hz: f64, ticks: f64, min: u32, max: u32) -> Res<(u32, f64)> {
        if !hz.is_finite() || hz <= 0.0 {
            return Err("the rate must be more than 0".into());
        }
        let d = (self.clock as f64 / hz / ticks - 1e-6).ceil().max(1.0) - 1.0;
        if d > max as f64 {
            return Err(format!("{hz} Hz is too slow: the slowest is {:.0} Hz", self.clock as f64 / ticks / (max as f64 + 1.0)));
        }
        let d = (d as u32).max(min);
        Ok((d, self.clock as f64 / ticks / (d as f64 + 1.0)))
    }
}
