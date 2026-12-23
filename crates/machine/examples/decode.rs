//! What the decoder makes of every compressed instruction and of a number of random others, for PostgreSQL to compare.
//!
//!     decode [HOW_MANY] | psql -f tests/decoders.sql

use machine::{Op, decode};
use std::io::{BufWriter, Write, stdout};

fn main() -> std::io::Result<()> {
    let count = std::env::args().nth(1).and_then(|n| n.parse().ok()).unwrap_or(100_000);
    let short = (0..=u16::MAX).filter(|half| half & 3 != 3).map(u32::from);
    // Most random words are not instructions, so take one of the opcodes that are, most of the time.
    const OPCODES: [u32; 11] = [0x37, 0x17, 0x6f, 0x67, 0x63, 0x03, 0x23, 0x13, 0x33, 0x0f, 0x2f];
    let mut seed = 1_u64;
    let mut random = move || {
        // SplitMix64
        seed = seed.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let z = (seed ^ seed >> 30).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        let z = (z ^ z >> 27).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ z >> 31
    };
    let long = (0..count).map(move |_| {
        let (word, choice) = (random() as u32, random());
        let opcode = match choice % 16 {
            n @ 0..=10 => OPCODES[n as usize],
            11..=13 => 0x73,
            _ => (word & 0x7f) | 3,
        };
        let word = word & !0x7f | opcode;
        // The upper seven bits are mostly 0 or 0x20 in real programs.
        match choice >> 8 & 3 {
            0 => word & 0x01ff_ffff,
            1 => word & 0x01ff_ffff | 0x4000_0000,
            2 => word & 0x03ff_ffff,
            _ => word,
        }
    });
    let special = [0x73, 0x10_0073, 0x3020_0073, 0x1050_0073, 0x1200_0073, 0x1020_0073];
    let mut out = BufWriter::new(stdout().lock());
    for word in short.chain(special).chain(long) {
        let i = decode(word);
        let op = format!("{:?}", i.op).to_lowercase();
        let rd = if i.rd < 32 && i.op != Op::Illegal { i.rd } else { 0 };
        writeln!(out, "{word}\t{}\t{op}\t{rd}\t{}\t{}\t{}", i.length, i.rs1, i.rs2, i.imm)?;
    }
    out.flush()
}
