//! The small programs in tests/programs.

use machine::{Machine, Stop, elf::Program};

fn machine(name: &str) -> Machine {
    let path = format!("{}/../../tests/programs/{name}.elf", env!("CARGO_MANIFEST_DIR"));
    let program = Program::read(&std::fs::read(&path).expect("the program can be read")).expect("a program");
    let mut machine = Machine::new(48 * 1024, 6);
    machine.load(&program).expect("it fits");
    machine
}

/// Among them accesses to addresses where nothing is, from machine mode.
#[test]
fn failures_are_the_same_as_in_qemu() {
    let mut machine = machine("traps");
    assert_eq!(machine.run(1_000_000), Stop::Exit(0));
    assert_eq!(String::from_utf8_lossy(&machine.bus.uart.output), include_str!("../../../tests/programs/traps.txt"));
}

#[test]
fn a_handler_that_cannot_run_is_the_end() {
    let mut all_at_once = machine("nohandler");
    assert_eq!(all_at_once.run(1_000_000), Stop::NoHandler(0));
    let mut machine = machine("nohandler");
    machine.log = Some(Vec::new());
    let stop = (0..100).map(|_| machine.one()).find(|stop| *stop != Stop::Time);
    assert_eq!(stop, Some(Stop::NoHandler(0)));
    let causes: Vec<u32> = machine.log.iter().flatten().map(|trap| trap.cause).collect();
    assert_eq!(causes, [2, 1], "an illegal instruction, and then there is nothing to fetch");
}

/// The program adds up what sc.w puts into its register and the causes of all exceptions.
#[test]
fn atomic_instructions_fail_as_the_manual_says() {
    assert_eq!(machine("atomics").run(1_000_000), Stop::Exit(0));
}

#[test]
fn the_alarm_can_be_turned_off_and_a_failed_store_leaves_no_trace() {
    for name in ["devices", "values"] {
        assert_eq!(machine(name).run(1_000_000), Stop::Exit(0), "{name}");
    }
}
