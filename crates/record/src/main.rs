//! Runs a program and writes down everything it does, for PostgreSQL to read with COPY.
//!
//!     record PROGRAM.elf [--from MS] [--for MS] [--flip PLACE:BIT@MS ...] [--set PLACE=WORD ...] [--shift 6] [--memory KB] [--out DIRECTORY]
//!
//! A PLACE is an address or a symbol of the program, with +OFFSET if needed. `--set` puts a word into the memory before the start.
//! `--flip` changes one bit from outside, as radiation does. What happens before `--from` is executed, but not recorded.
//!
//! Every moment has a number, `t`: each instruction is one, and so is each interrupt and each change from outside. All other
//! tables refer to it.

mod copy;
mod path;

use copy::Table;
use machine::{Bus, Instruction, Machine, Op, RAM, Stop, decode, elf::Program};
use path::Path;
use std::collections::BTreeMap;
use std::path::PathBuf;

const NOTES: u32 = 0x8700_0000;
/// Control registers that keep what a program or a trap writes into them
const CONTROL: [u32; 32] = [
    0x300, 0x304, 0x305, 0x306, 0x340, 0x341, 0x342, 0x343, 0x3a0, 0x3a1, 0x3a2, 0x3a3, 0x3b0, 0x3b1, 0x3b2, 0x3b3, 0x3b4, 0x3b5, 0x3b6, 0x3b7,
    0x3b8, 0x3b9, 0x3ba, 0x3bb, 0x3bc, 0x3bd, 0x3be, 0x3bf, 0x302, 0x303, 0x106, 0x180,
];
const MSTATUS: u32 = 0x300;
const MEPC: u32 = 0x341;
/// What every trap writes: mstatus, mepc, mcause, mtval
const OF_TRAPS: [u32; 4] = [MSTATUS, MEPC, 0x342, 0x343];
/// In mcause: the instruction could not even be fetched.
const FETCH_FAULT: u32 = 1;

struct Options {
    program: PathBuf,
    from: u64,
    length: u64,
    flips: Vec<(u64, u32, u32)>,
    words: Vec<(u32, u32)>,
    shift: u32,
    memory: usize,
    out: PathBuf,
}

fn number(text: &str) -> Result<u32, String> {
    let parsed = match text.strip_prefix("0x") {
        Some(hex) => u32::from_str_radix(hex, 16),
        None => text.parse(),
    };
    parsed.map_err(|_| format!("{text} is not a number"))
}

/// Milliseconds, as nanoseconds
fn time(text: &str) -> Result<u64, String> {
    match text.parse::<f64>() {
        Ok(ms) if ms >= 0.0 && ms * 1e6 < u64::MAX as f64 => Ok((ms * 1e6).round() as u64),
        _ => Err(format!("{text} is not a time in milliseconds")),
    }
}

fn place(text: &str, program: &Program) -> Result<u32, String> {
    let (name, offset) = text.split_once('+').unwrap_or((text, "0"));
    let start = match program.symbol(name) {
        Some(symbol) => symbol.address,
        None => number(name).map_err(|_| format!("the program has no symbol {name}"))?,
    };
    Ok(start + number(offset)?)
}

fn no_memory(address: u32) -> String {
    format!("there is no memory at {address:#x}")
}

fn ending(stop: Stop) -> String {
    match stop {
        Stop::NoHandler(address) => format!("something failed, and the handler at {address:#x} cannot run"),
        _ => format!("{stop:?}"),
    }
}

fn options() -> Result<(Options, Program), String> {
    let mut args = std::env::args().skip(1);
    let path = args.next().ok_or("which program?")?;
    let program = Program::read(&std::fs::read(&path).map_err(|why| format!("{path}: {why}"))?)?;
    let mut o = Options {
        program: path.into(),
        from: 0,
        length: 10_000_000,
        flips: Vec::new(),
        words: Vec::new(),
        shift: 6,
        memory: 48,
        out: "record".into(),
    };
    while let Some(name) = args.next() {
        let value = args.next().ok_or_else(|| format!("{name} needs a value"))?;
        match name.as_str() {
            "--from" => o.from = time(&value)?,
            "--for" => o.length = time(&value)?,
            "--shift" => o.shift = number(&value)?,
            "--memory" => o.memory = number(&value)? as usize,
            "--out" => o.out = value.into(),
            "--set" => {
                let (at, word) = value.split_once('=').ok_or("--set needs PLACE=WORD")?;
                o.words.push((place(at, &program)?, number(word)?));
            }
            "--flip" => {
                let (what, when) = value.split_once('@').ok_or("--flip needs PLACE:BIT@MS")?;
                let (at, bit) = what.rsplit_once(':').ok_or("--flip needs PLACE:BIT@MS")?;
                let bit = number(bit)?;
                o.flips.push((time(when)?, place(at, &program)? + bit / 8, bit % 8));
            }
            _ => return Err(format!("unknown option {name}")),
        }
    }
    o.flips.sort_unstable();
    Ok((o, program))
}

/// Which registers an instruction reads. The decoder fills in both numbers in any case.
fn sources(op: Op) -> (bool, bool) {
    use Op::*;
    match op {
        Lui | Auipc | Jal | Fence | Ecall | Ebreak | Mret | Wfi | SfenceVma | Illegal | Csrrwi | Csrrsi | Csrrci => (false, false),
        Jalr | Lb | Lh | Lw | Lbu | Lhu | Addi | Slti | Sltiu | Xori | Ori | Andi | Slli | Srli | Srai | LrW | Csrrw | Csrrs | Csrrc => (true, false),
        _ => (true, true),
    }
}

/// The decoder gives some instructions without a result one all the same.
fn writes_register(op: Op) -> bool {
    use Op::*;
    !matches!(op, Illegal | Beq | Bne | Blt | Bge | Bltu | Bgeu | Sb | Sh | Sw | Fence | Ecall | Ebreak | Mret | Wfi | SfenceVma)
}

/// What an instruction does with memory: bytes, whether it loads, whether it stores
fn access(op: Op) -> Option<(usize, bool, bool)> {
    use Op::*;
    match op {
        Lb | Lbu => Some((1, true, false)),
        Lh | Lhu => Some((2, true, false)),
        Lw | LrW => Some((4, true, false)),
        Sb => Some((1, false, true)),
        Sh => Some((2, false, true)),
        Sw | ScW => Some((4, false, true)),
        AmoSwap | AmoAdd | AmoXor | AmoAnd | AmoOr | AmoMin | AmoMax | AmoMinu | AmoMaxu => Some((4, true, true)),
        _ => None,
    }
}

fn is_control(op: Op) -> bool {
    matches!(op, Op::Csrrw | Op::Csrrs | Op::Csrrc | Op::Csrrwi | Op::Csrrsi | Op::Csrrci)
}

fn little(bytes: &[u8]) -> u32 {
    bytes.iter().rev().fold(0, |word, b| word << 8 | u32::from(*b))
}

fn wide(value: u32) -> Option<i64> {
    Some(i64::from(value))
}

struct Recorder {
    machine: Machine,
    /// The memory as it was when the recording began
    start: Bus,
    t: i64,
    instructions: BTreeMap<u32, (Instruction, u32)>,
    controls: [Option<u32>; CONTROL.len()],
    path: Path,
    step: Table,
    trap: Table,
    control: Table,
    outside: Table,
}

impl Recorder {
    fn traps(&mut self, ns: i64, was_kernel: bool) {
        for trap in self.machine.log.replace(Vec::new()).unwrap_or_default() {
            let kernel = i64::from(was_kernel);
            self.trap.row(&[Some(self.t), Some(ns), wide(trap.cause), wide(trap.pc), wide(trap.value), Some(kernel)]);
            self.path.trapped(self.t, trap.pc, self.machine.register(2), was_kernel);
            self.controls_written(&OF_TRAPS);
        }
    }

    /// Whoever reads one of them next has the value from here, also if it is the one that was there before.
    fn controls_written(&mut self, written: &[u32]) {
        for (known, number) in self.controls.iter_mut().zip(CONTROL) {
            let now = self.machine.control_register(number);
            if *known != now || written.contains(&number) {
                self.control.row(&[Some(self.t), wide(number), now.map(i64::from)]);
                *known = now;
            }
        }
    }

    /// Executes one instruction. An interrupt may come first, and is a moment of its own.
    fn step(&mut self) -> Result<Stop, String> {
        let (ns, kernel) = (self.machine.nanoseconds(), self.machine.in_machine_mode());
        self.machine.take_interrupt();
        if self.machine.log.as_ref().is_some_and(|log| !log.is_empty()) {
            self.traps(ns as i64, kernel);
            self.t += 1;
        }

        let m = &mut self.machine;
        let kernel = m.in_machine_mode();
        let pc = m.pc();
        let because = self.path.because(pc);
        let word = m.bus.peek_word(pc);
        let i = decode(word);
        let word = if i.length == 2 { word & 0xffff } else { word };
        let at_the_start = self.start.peek_word(pc);
        if word != if i.length == 2 { at_the_start & 0xffff } else { at_the_start } {
            return Err(format!("the code at {pc:#x} is not what it was when the recording began, and the tables have no place for that"));
        }
        self.instructions.insert(pc, (i, word));
        let (reads_a, reads_b) = sources(i.op);
        let mut a = reads_a.then(|| m.register(usize::from(i.rs1)));
        let mut b = reads_b.then(|| m.register(usize::from(i.rs2)));
        let access = access(i.op).map(|(size, loads, stores)| {
            let has_offset = !(i.op == Op::LrW || i.op == Op::ScW || (loads && stores));
            (a.unwrap_or(0).wrapping_add(if has_offset { i.imm as u32 } else { 0 }), size, loads, stores)
        });
        let before = access.and_then(|(at, size, ..)| m.bus.ram(at, size)).map(little);
        let control = if i.op == Op::Mret { MEPC } else { i.imm as u32 };
        let control = (is_control(i.op) || i.op == Op::Mret).then(|| m.control_register(control)).flatten();

        let stop = m.one();
        let failed = m.log.as_ref().and_then(|log| log.first()).map(|trap| trap.cause);
        // Also a result for x0 is kept somewhere.
        let result = m.register(usize::from(i.rd));
        let (mut address, mut loaded, mut stored) = (None, None, None);
        if let Some((at, size, loads, stores)) = access {
            address = Some(at);
            let mask = u32::MAX >> (32 - 8 * size);
            // Devices leave nothing to look at.
            loaded = loads.then(|| before.unwrap_or(result & mask));
            stored = stores.then(|| m.bus.ram(at, size).map_or(b.unwrap_or(0) & mask, little));
            if i.op == Op::ScW && result != 0 {
                stored = None;
            }
        } else if i.op == Op::Mret {
            loaded = control;
        } else if is_control(i.op) {
            let replaces = matches!(i.op, Op::Csrrw | Op::Csrrwi);
            // Clocks go on while they are read. What is only replaced is not read.
            loaded = if i.rd < 32 { Some(result) } else { control.filter(|_| !replaces) };
            let writes = replaces || i.rs1 != 0;
            stored = writes.then(|| m.control_register(i.imm as u32)).flatten();
        }
        if failed.is_some() {
            (loaded, stored) = (None, None);
        }
        if failed == Some(FETCH_FAULT) {
            (a, b, address) = (None, None, None);
        }
        let result = (failed.is_none() && i.rd != 0 && i.rd < 32 && writes_register(i.op)).then_some(result);
        let cells = [a, b, result, address, loaded, stored].map(|v| v.map(i64::from));
        self.step.row(&[Some(self.t), Some(ns as i64), wide(pc), cells[0], cells[1], cells[2], cells[3], cells[4], cells[5], because]);
        if failed.is_some() {
            self.traps(ns as i64, kernel);
        } else if i.op == Op::Mret {
            let m = &self.machine;
            self.path.resumed(self.t, m.pc(), m.register(2), m.in_machine_mode());
            self.controls_written(&[MSTATUS]);
        } else {
            self.path.executed(self.t, pc, i, self.machine.pc(), &self.machine.bus);
            if is_control(i.op) {
                self.controls_written(stored.map(|_| i.imm as u32).as_slice());
            }
        }
        self.t += 1;
        Ok(stop)
    }

    fn flip(&mut self, address: u32, bit: u32) -> Result<(), String> {
        let read = |m: &Machine| m.bus.ram(address, 1).map(|b| i64::from(b[0]));
        let before = read(&self.machine);
        if !self.machine.flip(address, bit) {
            return Err(no_memory(address));
        }
        self.outside.row(&[Some(self.t), Some(self.machine.nanoseconds() as i64), Some(i64::from(address)), before, read(&self.machine)]);
        self.t += 1;
        Ok(())
    }
}

fn record() -> Result<(), String> {
    let (o, program) = options()?;
    let mut machine = Machine::new(o.memory * 1024, o.shift);
    machine.load(&program)?;
    for (address, word) in &o.words {
        if !machine.poke(*address, &word.to_le_bytes()) {
            return Err(no_memory(*address));
        }
    }
    let mut flips = o.flips.iter().copied().peekable();
    let mut stop = Stop::Time;
    // What is flipped before the record begins is not in it.
    while let Some((when, address, bit)) = flips.next_if(|(when, ..)| *when < o.from) {
        stop = machine.run(when);
        if !machine.flip(address, bit) {
            return Err(no_memory(address));
        }
    }
    if o.from > 0 && stop == Stop::Time {
        stop = machine.run(o.from);
    }
    if stop != Stop::Time {
        return Err(format!("the program ends before that: {}", ending(stop)));
    }

    std::fs::create_dir_all(&o.out).map_err(|why| why.to_string())?;
    let table = |name: &str| Table::new(&o.out.join(format!("{name}.copy"))).map_err(|why| format!("{name}: {why}"));
    let mut start = table("start_register")?;
    for n in 1..32 {
        start.row(&[Some(n), Some(i64::from(machine.register(n as usize)))]);
    }
    start.finish()?;
    let mut start = table("start_control")?;
    let controls = CONTROL.map(|number| machine.control_register(number));
    for (number, value) in CONTROL.into_iter().zip(controls) {
        start.row(&[wide(number), value.map(i64::from)]);
    }
    start.finish()?;
    let mut memory = table("start_memory")?;
    for (first, size) in [(RAM, o.memory * 1024), (NOTES, 4096)] {
        for (at, byte) in (first..).zip(machine.bus.ram(first, size).unwrap_or(&[])) {
            memory.row(&[Some(i64::from(at)), Some(i64::from(*byte))]);
        }
    }
    memory.finish()?;

    let end = machine.nanoseconds().saturating_add(o.length);
    machine.log = Some(Vec::new());
    let mut r = Recorder {
        start: machine.bus.clone(),
        machine,
        t: 1,
        instructions: BTreeMap::new(),
        controls,
        path: Path::default(),
        step: table("step")?,
        trap: table("trap")?,
        control: table("control")?,
        outside: table("outside")?,
    };
    while r.machine.nanoseconds() < end && stop == Stop::Time {
        while let Some((_, address, bit)) = flips.next_if(|(when, ..)| *when <= r.machine.nanoseconds()) {
            r.flip(address, bit)?;
        }
        stop = r.step()?;
    }
    if let Some((when, ..)) = flips.peek() {
        return Err(format!("the recording ends before the flip at {} ms", *when as f64 / 1e6));
    }
    let mut instruction = table("instruction")?;
    for (pc, (i, word)) in &r.instructions {
        let (reads_a, reads_b) = sources(i.op);
        let register = |used: bool, n: u8| used.then_some(i64::from(n));
        instruction.text_row(
            &[
                Some(i64::from(*pc)),
                Some(i64::from(i.length)),
                Some(i64::from(*word)),
                register(i.rd != 0 && i.rd < 32 && writes_register(i.op), i.rd),
                register(reads_a, i.rs1),
                register(reads_b, i.rs2),
                Some(i64::from(i.imm)),
            ],
            &format!("{:?}", i.op).to_lowercase(),
        );
    }
    instruction.finish()?;
    let mut symbol = table("symbol")?;
    for s in &program.symbols {
        symbol.text_row(&[Some(i64::from(s.address)), Some(i64::from(s.size))], &s.name);
    }
    symbol.finish()?;
    for table in [r.step, r.trap, r.control, r.outside] {
        table.finish()?;
    }
    let ms = r.machine.nanoseconds() as f64 / 1e6;
    eprintln!("{}: {} moments, up to {ms:.3} ms, {}", o.program.display(), r.t - 1, ending(stop));
    Ok(())
}

fn main() {
    if let Err(why) = record() {
        eprintln!("{why}");
        std::process::exit(2);
    }
}
