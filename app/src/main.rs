// SPDX-License-Identifier: AGPL-3.0-or-later
mod capture;
mod flash;
mod jtag;
mod link;
mod port;

use clap::{Args, Parser, Subcommand, ValueEnum};
use link::*;
use port::{Mode, Port, Supply};
use std::fs::File;
use std::io::{self, IsTerminal, Read, Write};
use std::path::PathBuf;
use std::thread::sleep;
use std::time::{Duration, Instant};

/// Command-line app for the bitjig USB hardware debugger.
///
/// Every command turns its port off again when it ends. Pin 1 and 19 of a port are its supply, even pins are ground,
/// and IO0 to IO7 are pins 3, 5, 7, 9, 11, 13, 15 and 17.
#[derive(Parser)]
#[command(version)]
struct Cli {
    /// Which device to use, if more than one is connected: 0, 1... or a path
    #[arg(short, long, global = true)]
    device: Option<String>,
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Args)]
struct Power {
    /// Power the target from the port at this voltage, 1.7 to 5.1
    #[arg(short, long, required_unless_present = "external", conflicts_with = "external")]
    volts: Option<f64>,
    /// The target has its own supply, connected to pin 1 or 19
    #[arg(short, long)]
    external: bool,
}
impl Power {
    fn supply(&self) -> Supply {
        self.volts.map_or(Supply::External, Supply::Volts)
    }
}
#[derive(Args)]
struct PortArgs {
    #[arg(short, long, value_enum, ignore_case = true, default_value = "a")]
    port: Port,
    #[command(flatten)]
    power: Power,
    /// Leave the built-in pull-up resistors off
    #[arg(long)]
    no_pulls: bool,
}
impl PortArgs {
    fn on(&self, d: &Device, mode: Mode) -> Res<()> {
        let v = self.port.on(d, self.power.supply(), mode, !self.no_pulls)?;
        eprintln!("Port {:?} on, {v:.2} V", self.port);
        Ok(())
    }
}

#[derive(Subcommand)]
enum Cmd {
    /// Show the connected devices, battery and port state
    Info,
    /// Power a target until Ctrl-C, showing its current
    Power {
        #[arg(short, long, value_enum, ignore_case = true, default_value = "a")]
        port: Port,
        #[arg(short, long)]
        volts: f64,
        /// Stop after this many seconds
        #[arg(long)]
        seconds: Option<f64>,
    },
    /// Record pins with the logic analyser
    Capture {
        /// Ports to record
        #[arg(short, long, value_enum, ignore_case = true, value_delimiter = ',', default_value = "a")]
        port: Vec<Port>,
        #[command(flatten)]
        power: Power,
        /// Samples per second, up to 60M. k and M are understood
        #[arg(short, long, default_value = "10M", value_parser = hertz)]
        rate: f64,
        /// How many samples, up to 32768
        #[arg(short = 'n', long, default_value_t = 32768)]
        samples: u32,
        /// When to start, for example a0=fall or a0=rise,a1=1
        #[arg(short, long, default_value = "")]
        trigger: String,
        /// Percentage of samples to keep from before the trigger
        #[arg(long, default_value_t = 10, value_parser = clap::value_parser!(u32).range(0..=99))]
        before: u32,
        /// Give up waiting for the trigger after this many seconds
        #[arg(long)]
        timeout: Option<f64>,
        /// Output file: .vcd (PulseView, GTKWave) or .csv
        #[arg(short, long)]
        output: PathBuf,
    },
    /// Serial terminal. IO0 is TX, IO1 is RX
    Uart {
        #[command(flatten)]
        port: PortArgs,
        #[arg(short, long, default_value = "115200", value_parser = hertz)]
        baud: f64,
        #[arg(long, value_enum, default_value = "none")]
        parity: Parity,
        /// Two stop bits
        #[arg(long)]
        stop2: bool,
        /// Only power the port, and leave /dev/ttyBJ* for another program such as picocom
        #[arg(long)]
        tty: bool,
    },
    /// I2C. IO0 is SCL, IO1 is SDA
    I2c {
        #[command(flatten)]
        port: PortArgs,
        /// Clock rate
        #[arg(short, long, default_value = "100k", value_parser = hertz)]
        rate: f64,
        #[command(subcommand)]
        what: I2cCmd,
    },
    /// List the chips on a JTAG chain. IO0 TCK, IO1 TMS, IO2 TDI, IO3 TDO
    Jtag {
        #[command(flatten)]
        port: PortArgs,
        #[arg(short, long, default_value = "1M", value_parser = hertz)]
        rate: f64,
    },
    /// Read an SPI flash chip. IO0 CLK, IO1 MOSI (DI), IO2 MISO (DO), IO3 CS, IO4 WP, IO5 HOLD
    Flash {
        #[command(flatten)]
        port: PortArgs,
        #[arg(short, long, default_value = "5M", value_parser = hertz)]
        rate: f64,
        /// Save the contents here. Without it, only the chip's ID is shown
        #[arg(short, long)]
        output: Option<PathBuf>,
        /// First address
        #[arg(long, default_value = "0", value_parser = number)]
        start: u64,
        /// Bytes to read. The default is the rest of the chip
        #[arg(long, value_parser = number)]
        length: Option<u64>,
        /// Read everything twice and compare
        #[arg(long)]
        verify: bool,
    },
}
#[derive(Subcommand)]
enum I2cCmd {
    /// Find which addresses answer
    Scan,
    /// Read bytes, optionally after writing a register address
    Read {
        #[arg(value_parser = number)]
        address: u64,
        #[arg(value_parser = number)]
        count: u64,
        /// Bytes to write first, for example the register to read
        #[arg(long, value_parser = number, num_args = 1.., value_delimiter = ',')]
        register: Vec<u64>,
    },
    /// Write bytes
    Write {
        #[arg(value_parser = number)]
        address: u64,
        #[arg(value_parser = number, required = true)]
        bytes: Vec<u64>,
    },
    /// Only power the port, and leave the Linux I2C bus for other programs such as i2cdetect
    Bus,
}
#[derive(Clone, Copy, ValueEnum)]
enum Parity {
    None,
    Even,
    Odd,
}

fn hertz(s: &str) -> Result<f64, String> {
    let (n, k) = match s.char_indices().last() {
        Some((i, 'k' | 'K')) => (&s[..i], 1e3),
        Some((i, 'M')) => (&s[..i], 1e6),
        _ => (s, 1.0),
    };
    n.parse::<f64>().ok().map(|v| v * k).filter(|v| *v > 0.0 && v.is_finite()).ok_or_else(|| "not a rate, use for example 400k or 1M".into())
}
fn number(s: &str) -> Result<u64, String> {
    match s.strip_prefix("0x") {
        Some(h) => u64::from_str_radix(h, 16),
        None => s.parse(),
    }
    .map_err(|_| format!("{s:?} is not a number, use for example 80 or 0x50"))
}
fn byte(v: u64, max: u64) -> Res<u8> {
    if v <= max {
        Ok(v as u8)
    } else {
        Err(format!("{v:#x} is too large, at most {max:#x}"))
    }
}
fn save(path: &PathBuf, data: &[u8]) -> Res<()> {
    std::fs::write(path, data).map_err(|e| format!("cannot write {}: {e}", path.display()))
}

fn main() {
    if let Err(e) = run(Cli::parse()) {
        eprintln!("bitjig: {e}");
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Res<()> {
    if let (Cmd::Info, None) = (&cli.cmd, &cli.device) {
        let all = devices();
        if all.len() > 1 {
            return all.iter().try_for_each(|p| info(&Device::open(Some(p))?));
        }
    }
    let d = Device::open(cli.device.as_deref())?;
    match cli.cmd {
        Cmd::Info => info(&d),
        Cmd::Power { port, volts, seconds } => power(&d, port, volts, seconds),
        Cmd::Capture { port, power, rate, samples, trigger, before, timeout, output } => {
            let (level, edge) = capture::trigger(&trigger)?;
            let ext = output.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
            if ext != "vcd" && ext != "csv" {
                return Err("the output file must end in .vcd or .csv".into());
            }
            let depth = d.read(reg::LA_DEPTH)?;
            if samples == 0 || samples > depth {
                return Err(format!("the number of samples must be 1 to {depth}"));
            }
            let channels: Vec<u32> = (0..16).filter(|c| port.contains(&if *c < 8 { Port::A } else { Port::B })).collect();
            if let Some(c) = (0..16).find(|c| (level | edge | edge >> 16) >> c & 1 == 1 && !channels.contains(c)) {
                return Err(format!("the trigger uses {}, but that port is not being recorded. Add it with --port", capture::name(c)));
            }
            for p in &port {
                let v = p.on(&d, power.supply(), Mode::Off, false)?;
                eprintln!("Port {p:?} on, {v:.2} V");
            }
            let (div, actual) = d.divider(rate, 1.0, 0, u32::MAX)?;
            let pre = (samples as u64 * before as u64 / 100) as u32;
            for (r, v) in [(reg::LA_DIV, div), (reg::LA_LEVEL, level), (reg::LA_EDGE, edge), (reg::LA_LEN, samples), (reg::LA_PRE, pre), (reg::LA_CTRL, 1)] {
                d.write(r, v)?;
            }
            eprintln!("Recording {samples} samples at {actual:.0} Hz{}", if trigger.is_empty() { "" } else { ", waiting for the trigger" });
            let start = Instant::now();
            while d.read(reg::LA_CTRL)? != 4 {
                if d.read(reg::STATUS)? & TRIPPED != 0 {
                    return Err("the bitjig switched itself off because it heard nothing from the PC for 3 seconds. Start again".into());
                }
                if timeout
                    .is_some_and(|t| start.elapsed().as_secs_f64() > t + if d.read(reg::LA_CTRL).unwrap_or(0) == 3 { samples as f64 / actual } else { 0.0 })
                {
                    return Err("the trigger did not happen in time".into());
                }
                sleep(Duration::from_millis(5));
            }
            let s = capture::fetch(&d, d.read(reg::LA_COUNT)?)?;
            let text = if ext == "vcd" { capture::vcd } else { capture::csv }(&s, &channels, div as u64 + 1, d.clock);
            save(&output, text.as_bytes())?;
            println!(
                "Saved {} samples to {}{}",
                s.len(),
                output.display(),
                if trigger.is_empty() { String::new() } else { format!(", trigger at {:.3} us", pre as f64 / actual * 1e6) }
            );
            Ok(())
        }
        Cmd::Uart { port, baud, parity, stop2, tty } => {
            let ticks = d.clock as f64 / baud;
            if !(8.0..=65536.0).contains(&ticks.round()) {
                return Err(format!("the baud rate must be {:.0} to {:.0}", (d.clock as f64 / 65536.0).ceil(), d.clock as f64 / 8.0));
            }
            let actual = d.clock as f64 / ticks.round();
            let bits = match parity {
                Parity::None => 0,
                Parity::Even => 1 << 16,
                Parity::Odd => 3 << 16,
            } | (stop2 as u32) << 18;
            d.write(reg::UART_CFG, (ticks.round() as u32 - 1) | bits)?;
            if (actual - baud).abs() / baud > 0.01 {
                eprintln!("The nearest rate is {actual:.0} baud");
            }
            port.on(&d, Mode::Uart)?;
            if tty {
                let n = d.info()?.tty;
                hold(&d, port.port, &format!("Serial port ready: /dev/ttyBJ{n}. For example: picocom -b {baud:.0} /dev/ttyBJ{n}"))
            } else {
                terminal(&d)
            }
        }
        Cmd::I2c { port, rate, what } => {
            let (div, actual) = d.divider(rate, 4.0, 14, 65535)?;
            d.write(reg::I2C_DIV, div)?;
            port.on(&d, Mode::I2c)?;
            eprintln!("I2C at {actual:.0} Hz");
            i2c(&d, port.port, what)
        }
        Cmd::Jtag { port, rate } => {
            let (div, actual) = d.divider(rate, 2.0, 2, 65535)?;
            d.write(reg::JTAG_CFG, div)?;
            port.on(&d, Mode::Jtag)?;
            let taps = jtag::scan(&d, ((actual as usize) / 8 * 8).clamp(8, 4096))?;
            println!("{} chip{} on the chain, nearest to TDO first:", taps.len(), if taps.len() == 1 { "" } else { "s" });
            for (i, t) in taps.iter().enumerate() {
                match t {
                    jtag::Tap::Id(x) => println!("  {i}: {x:08x}  {} part {:04x} revision {}", jtag::maker(*x), x >> 12 & 0xFFFF, x >> 28),
                    jtag::Tap::NoId => println!("  {i}: no ID code"),
                }
            }
            Ok(())
        }
        Cmd::Flash { port, rate, output, start, length, verify } => {
            let (div, actual) = d.divider(rate, 2.0, 2, 65535)?;
            d.write(reg::SPI_CFG, div)?;
            port.on(&d, Mode::Spi)?;
            let id = flash::id(&d)?;
            let size = id.size.map_or("unknown size".into(), |s| if s >= 1 << 20 { format!("{} MB", s >> 20) } else { format!("{} kB", s >> 10) });
            println!("{} flash, ID {:02x} {:02x} {:02x}, {size}", flash::maker(id.raw[0]), id.raw[0], id.raw[1], id.raw[2]);
            let Some(path) = output else { return Ok(()) };
            let len = match (length, id.size) {
                (Some(l), Some(s)) if start.checked_add(l).is_none_or(|e| e > s) => return Err(format!("the chip only holds {s} bytes")),
                (Some(l), _) => l,
                (None, Some(s)) if start < s => s - start,
                (None, Some(_)) => return Err("the start address is past the end of the chip".into()),
                (None, None) => return Err("the chip's size is unknown: give --length".into()),
            };
            if start.checked_add(len).is_none_or(|e| e > 1 << 32) {
                return Err("the address is out of range".into());
            }
            let slot = ((actual / 8.0) as usize).clamp(1, 1024);
            let mut file = File::create(&path).map_err(|e| format!("cannot write {}: {e}", path.display()))?;
            let (mut first, mut second) = (Sum::new(), Sum::new());
            let mut bar = Bar::new(if verify { 2 * len } else { len });
            flash::read(&d, start, len, slot, |b| {
                first.add(b);
                bar.step(b.len());
                file.write_all(b).map_err(|e| format!("cannot write {}: {e}", path.display()))
            })?;
            if verify {
                flash::read(&d, start, len, slot, |b| {
                    second.add(b);
                    bar.step(b.len());
                    Ok(())
                })?;
            }
            bar.end();
            if verify && first.0 != second.0 {
                return Err("the two reads differ, so the file is not reliable. Use shorter wires or a lower --rate".into());
            }
            println!("Saved {len} bytes to {}{}", path.display(), if verify { ", read twice and identical" } else { "" });
            if first.1 {
                println!("Every byte is the same. If the chip should hold data, check the wiring");
            }
            Ok(())
        }
    }
}

/// FNV-1a over everything added, and whether every byte was the same.
struct Sum(u64, bool, Option<u8>);
impl Sum {
    fn new() -> Self {
        Sum(0xcbf29ce484222325, true, None)
    }
    fn add(&mut self, b: &[u8]) {
        for &x in b {
            self.0 = (self.0 ^ x as u64).wrapping_mul(0x100000001b3);
            self.1 &= *self.2.get_or_insert(x) == x;
        }
    }
}
struct Bar {
    done: u64,
    total: u64,
    shown: u64,
    on: bool,
}
impl Bar {
    fn new(total: u64) -> Self {
        Bar { done: 0, total, shown: 101, on: io::stderr().is_terminal() }
    }
    fn step(&mut self, n: usize) {
        self.done += n as u64;
        let p = self.done * 100 / self.total.max(1);
        if self.on && p != self.shown {
            eprint!("\rReading {p}%");
            self.shown = p;
        }
    }
    fn end(&self) {
        if self.on {
            eprintln!();
        }
    }
}

fn info(d: &Device) -> Res<()> {
    let i = d.info()?;
    println!("{}: gateware {}.{}.{}, /dev/i2c-{}, /dev/ttyBJ{}", d.path, i.version >> 16 & 255, i.version >> 8 & 255, i.version & 255, i.i2c_bus, i.tty);
    let b = d.read(reg::BATTERY)?;
    if b >> 31 == 1 {
        println!("  battery {:.2} V, {}%{}", (b & 0xFFFF) as f64 / 1000.0, b >> 16 & 255, if b >> 24 & 1 == 1 { ", charging" } else { "" });
        println!("  expansion adapter: {}", if b >> 26 & 1 == 1 { "fitted" } else { "none" });
    } else {
        println!("  battery: no report from the bitjig's controller");
    }
    let (p, m, pins) = (d.read(reg::POWER)?, d.read(reg::MODE)?, d.read(reg::PINS)?);
    for port in [Port::A, Port::B] {
        let n = port as u32;
        let mode = ["off", "GPIO", "UART", "I2C", "SPI", "JTAG"].get((m >> (4 * n) & 15) as usize).copied().unwrap_or("?");
        println!(
            "  port {port:?}: {:.2} V, supply {}, mode {mode}, pins {:08b}",
            port.volts(d)?,
            if p >> (2 * n + 1) & 1 == 1 { "on" } else { "off" },
            pins >> (8 * n) & 255
        );
    }
    if d.read(reg::STATUS)? & TRIPPED != 0 {
        println!("  the ports were switched off earlier, because the PC stopped talking to it");
        d.write(reg::CLEAR, TRIPPED)?;
    }
    Ok(())
}

fn power(d: &Device, port: Port, volts: f64, seconds: Option<f64>) -> Res<()> {
    port.on(d, Supply::Volts(volts), Mode::Off, false)?;
    eprintln!("Port {port:?} on. Ctrl-C turns it off");
    let (start, live) = (Instant::now(), io::stdout().is_terminal());
    while seconds.is_none_or(|s| start.elapsed().as_secs_f64() < s) {
        let (v, a) = (port.volts(d)?, port.amps(d)?);
        print!("{}{v:.2} V  {:.1} mA{}", if live { "\r" } else { "" }, a * 1000.0, if live { "   " } else { "\n" });
        let _ = io::stdout().flush();
        if v < volts * 0.9 {
            return Err(format!("the voltage fell to {v:.2} V, so the port was turned off. The target draws too much, or is shorted"));
        }
        sleep(Duration::from_millis(200));
    }
    if live {
        println!();
    }
    Ok(())
}

/// Keeps the port on while another program uses it.
fn hold(d: &Device, port: Port, message: &str) -> Res<()> {
    println!("{message}\nCtrl-C turns the port off");
    let _ = io::stdout().flush();
    loop {
        sleep(Duration::from_millis(500));
        if d.read(reg::POWER)? >> 4 >> port as u32 & 1 == 0 {
            return Err("the port was switched off".into());
        }
    }
}

fn i2c(d: &Device, port: Port, what: I2cCmd) -> Res<()> {
    let dump = |b: &[u8]| b.chunks(16).map(|r| r.iter().map(|x| format!("{x:02x}")).collect::<Vec<_>>().join(" ")).collect::<Vec<_>>().join("\n");
    match what {
        I2cCmd::Scan => {
            let mut found = Vec::new();
            for a in 0x08..0x78 {
                // some memories take a bare write as the start of one, so read a byte where that is the safer choice
                let r = if matches!(a, 0x30..=0x37 | 0x50..=0x5F) { d.i2c(0, a, &[], 1)? } else { d.i2c(0, a, &[], 0)? };
                if r.is_some() {
                    found.push(format!("{a:#04x}"));
                }
            }
            println!(
                "{}",
                if found.is_empty() { "Nothing answered. Check SCL, SDA, ground and the supply".into() } else { format!("Found: {}", found.join(", ")) }
            );
            Ok(())
        }
        I2cCmd::Read { address, count, register } => {
            let w = register.iter().map(|&b| byte(b, 255)).collect::<Res<Vec<_>>>()?;
            if count == 0 || count > 65536 {
                return Err("read 1 to 65536 bytes".into());
            }
            let r = d.i2c(0, byte(address, 0x7F)?, &w, count as usize)?.ok_or(format!("nothing answers at {address:#04x}"))?;
            println!("{}", dump(&r));
            Ok(())
        }
        I2cCmd::Write { address, bytes } => {
            let w = bytes.iter().map(|&b| byte(b, 255)).collect::<Res<Vec<_>>>()?;
            d.i2c(0, byte(address, 0x7F)?, &w, 0)?.ok_or(format!("nothing answers at {address:#04x}"))?;
            println!("Wrote {} bytes", w.len());
            Ok(())
        }
        I2cCmd::Bus => {
            let n = d.info()?.i2c_bus;
            hold(d, port, &format!("I2C bus ready: /dev/i2c-{n}. For example: i2cdetect -y {n}"))
        }
    }
}

/// Puts the keyboard in raw mode while it exists.
struct Raw(Option<libc::termios>);
impl Raw {
    fn new() -> Self {
        // SAFETY: plain termios calls on stdin with valid pointers
        unsafe {
            let mut t: libc::termios = std::mem::zeroed();
            if !io::stdin().is_terminal() || libc::tcgetattr(0, &mut t) != 0 {
                return Raw(None);
            }
            let old = t;
            libc::cfmakeraw(&mut t);
            t.c_oflag |= libc::OPOST | libc::ONLCR;
            libc::tcsetattr(0, libc::TCSANOW, &t);
            Raw(Some(old))
        }
    }
}
impl Drop for Raw {
    fn drop(&mut self) {
        if let Some(t) = &self.0 {
            // SAFETY: restores the settings read in new()
            unsafe { libc::tcsetattr(0, libc::TCSANOW, t) };
        }
    }
}

fn terminal(d: &Device) -> Res<()> {
    const QUIT: u8 = 0x1D;
    let raw = Raw::new();
    let keyboard = raw.0.is_some();
    eprint!("Connected. {}\r\n", if keyboard { "Ctrl-] ends" } else { "Ends when the input does" });
    let (tx, rx) = std::sync::mpsc::sync_channel::<Vec<u8>>(16);
    std::thread::spawn(move || {
        let mut b = [0u8; 512];
        while let Ok(n @ 1..) = io::stdin().read(&mut b) {
            if tx.send(b[..n].to_vec()).is_err() {
                return;
            }
        }
    });
    let mut out = io::stdout();
    let mut pending: Vec<u8> = Vec::new();
    let mut ended: Option<Instant> = None;
    let mut checked = Instant::now();
    loop {
        while pending.len() < 4096 {
            match rx.try_recv() {
                Ok(b) => pending.extend(b),
                Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                    ended.get_or_insert_with(Instant::now);
                    break;
                }
                Err(_) => break,
            }
        }
        let quit = pending.iter().position(|&b| keyboard && b == QUIT);
        pending.truncate(quit.unwrap_or(pending.len()));
        let mut idle = true;
        let level = d.read(0x44)?;
        let n = pending.len().min(1024).min(2047 - (level >> 16).min(2047) as usize);
        if n > 0 {
            d.xfer(op::UART_TX, 0, &pending[..n], 0)?;
            pending.drain(..n);
            idle = false;
        }
        if quit.is_some() {
            return Ok(());
        }
        let r = d.xfer(op::UART_RX, 1024, &[], 1024)?;
        if !r.is_empty() {
            out.write_all(&r).and_then(|_| out.flush()).map_err(|e| e.to_string())?;
            idle = false;
        }
        if checked.elapsed() > Duration::from_secs(1) {
            checked = Instant::now();
            let s = d.read(reg::STATUS)?;
            if s & TRIPPED != 0 {
                return Err("the bitjig switched itself off because it heard nothing from the PC for 3 seconds. Start again".into());
            }
            if s & 0x30 != 0 {
                eprint!("\r\n[{}]\r\n", if s & 0x10 != 0 { "some received data was lost" } else { "framing error: is the baud rate right?" });
                d.write(reg::CLEAR, s & 0x30)?;
            }
        }
        // after piped input ends, wait for the last of it to be sent and answered
        if !idle || !pending.is_empty() || level >> 16 != 0 {
            ended = ended.map(|_| Instant::now());
        }
        if ended.is_some_and(|t| t.elapsed() > Duration::from_millis(500)) {
            return Ok(());
        }
        if idle {
            sleep(Duration::from_millis(3));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn cli_is_consistent() {
        use clap::CommandFactory;
        Cli::command().debug_assert();
    }
    #[test]
    fn numbers() {
        assert_eq!((hertz("400k").unwrap(), hertz("1.5M").unwrap(), hertz("9600").unwrap()), (400e3, 1.5e6, 9600.0));
        assert!(hertz("fast").is_err() && hertz("-1").is_err() && hertz("0").is_err() && hertz("").is_err());
        assert_eq!((number("0x50").unwrap(), number("80").unwrap()), (80, 80));
        assert!(byte(0x80, 0x7F).is_err());
    }
}
