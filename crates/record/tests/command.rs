//! What `record` says, and what it writes when a program does not end well.

use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

struct Outcome {
    status: Option<i32>,
    said: String,
    out: PathBuf,
}

/// Runs it with these options, for not more than half a minute.
fn record(name: &str, program: &str, options: &str) -> Outcome {
    let top = concat!(env!("CARGO_MANIFEST_DIR"), "/../..");
    let out = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join(name);
    let mut child = Command::new(env!("CARGO_BIN_EXE_record"))
        .arg(format!("{top}/{program}"))
        .args(options.split_whitespace())
        .arg("--out")
        .arg(&out)
        .stderr(Stdio::piped())
        .spawn()
        .expect("it starts");
    let began = Instant::now();
    while child.try_wait().expect("it can be waited for").is_none() {
        if began.elapsed() > Duration::from_secs(30) {
            child.kill().expect("it can be stopped");
            panic!("{name}: it does not end");
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    let output = child.wait_with_output().expect("it has ended");
    Outcome { status: output.status.code(), said: String::from_utf8_lossy(&output.stderr).into_owned(), out }
}

impl Outcome {
    /// The rows of a table, as numbers; `None` for null.
    fn rows(&self, table: &str) -> Vec<Vec<Option<i64>>> {
        let text = std::fs::read_to_string(self.out.join(format!("{table}.copy"))).expect("the table is there");
        text.lines().map(|line| line.split('\t').map(|cell| cell.parse().ok()).collect()).collect()
    }

    fn refused(&self, why: &str) {
        assert_eq!(self.status, Some(2), "{}", self.said);
        assert!(self.said.contains(why), "{}", self.said);
    }
}

const LANDER: &str = "programs/lander.elf";

#[test]
fn a_program_without_a_handler_ends_when_it_fails() {
    let r = record("nohandler", "tests/programs/nohandler.elf", "--for 1");
    assert_eq!(r.status, Some(0), "{}", r.said);
    assert!(r.said.contains("the handler at 0x0 cannot run"), "{}", r.said);
    assert_eq!(r.rows("step").len(), 3);
    let causes: Vec<_> = r.rows("trap").iter().map(|row| row[2]).collect();
    assert_eq!(causes, [Some(2), Some(1)]);
    record("nohandler-late", "tests/programs/nohandler.elf", "--from 1").refused("the program ends before that");
}

#[test]
fn an_access_to_nowhere_is_a_fault_and_loads_nothing() {
    let r = record("traps", "tests/programs/traps.elf", "");
    assert!(r.said.contains("Exit(0)"), "{}", r.said);
    let trap = r.rows("trap").into_iter().find(|row| row[2] == Some(5)).expect("a load access fault");
    assert_eq!(trap[4], Some(8), "the address");
    let step = r.rows("step").into_iter().find(|row| row[0] == trap[0]).expect("the instruction");
    assert_eq!((step[5], step[7]), (None, None), "it has no result");
}

#[test]
fn flips_that_cannot_happen_are_refused() {
    // In this landing, the processor sleeps from before the flip until after the end.
    let landing = "--set 0x87000000=1 --set 0x87000008=1 --from 33 --for 1";
    record("asleep", LANDER, &format!("{landing} --flip esc_context+252:3@33.9")).refused("the recording ends before the flip at 33.9 ms");
    record("later", LANDER, "--from 33 --for 1 --flip esc_context+252:3@50").refused("the recording ends before the flip at 50 ms");
    record("nowhere", LANDER, "--from 33 --for 1 --flip 0x10:3@33.1").refused("there is no memory at 0x10");
    record("nowhere-early", LANDER, "--from 33 --for 1 --flip 0x10:3@1").refused("there is no memory at 0x10");
}

#[test]
fn a_time_has_an_end() {
    for time in ["inf", "nan", "-1", "1e300"] {
        record("time", LANDER, &format!("--for {time}")).refused("is not a time in milliseconds");
    }
    // The end would be at more nanoseconds than 64 bits can count.
    let r = record("long", "tests/programs/traps.elf", "--from 0.1 --for 18446744073709.54");
    assert!(r.said.contains("Exit(0)"), "{}", r.said);
}

#[test]
fn other_code_than_at_the_start_is_refused() {
    let flip = "--flip run_supervisor+172:6";
    record("code", LANDER, &format!("--from 33 --for 9 {flip}@33.6342")).refused("is not what it was when the recording began");
    // Before the recording begins, it is only another program.
    let r = record("other-code", LANDER, &format!("--from 33 --for 2 {flip}@32"));
    assert_eq!(r.status, Some(0), "{}", r.said);
}

#[test]
fn every_write_to_a_control_register_has_a_row() {
    let r = record("values", "tests/programs/values.elf", "");
    let mscratch: Vec<_> = r.rows("control").into_iter().filter(|row| row[1] == Some(0x340)).map(|row| row[2]).collect();
    assert_eq!(mscratch, [Some(5), Some(5), Some(6)]);
}
