# hindsight

**[Ask a crash why it happened, in the browser](https://tz-ray.github.io/hindsight/)**

A debugger in SQL. It records everything a program does, instruction by instruction, puts it into PostgreSQL, and then every question
about the program is a query.

The most useful one is **why?** Here a single bit in memory flips while a spacecraft lands on Mars, and 7 milliseconds later its software
crashes somewhere else. This is what [questions/crash.sql](questions/crash.sql) says about it:

```
       via       |   t   |         at         |               text               |                               what
-----------------+-------+--------------------+----------------------------------+------------------------------------------------------------------
                 |     1 | esc_context+252    | (from outside)                   | 00000111 -> 00001111
 esc_context+252 | 15700 | resume+118         | lw t6, 124(a0)                   | a0 = 0x80007570 -> t6 = 0x0000000f from esc_context+252
 t6              | 15743 | trap+110           | sw t6, 124(a0)                   | a0 = 0x80007570, t6 = 0x0000000f -> esc_context+252 = 0x0000000f
 esc_context+252 | 16052 | resume+118         | lw t6, 124(a0)                   | a0 = 0x80007570 -> t6 = 0x0000000f from esc_context+252
 t6              | 16098 | trap+110           | sw t6, 124(a0)                   | a0 = 0x80007570, t6 = 0x0000000f -> esc_context+252 = 0x0000000f
 esc_context+252 | 16418 | resume+118         | lw t6, 124(a0)                   | a0 = 0x80007570 -> t6 = 0x0000000f from esc_context+252
 t6              | 16435 | run_supervisor+148 | beq a5, t6, run_supervisor+286   | a5 = 0x00000003, t6 = 0x0000000f -> goes on
 decided by that | 16809 | run_supervisor+148 | beq a5, t6, run_supervisor+286   | a5 = 0x00000004, t6 = 0x0000000f -> goes on
 ...
 decided by that | 19048 | run_supervisor+148 | beq a5, t6, run_supervisor+286   | a5 = 0x0000000a, t6 = 0x0000000f -> goes on
 decided by that | 19408 | run_supervisor+168 | bne a0, zero, run_supervisor+138 | a0 = 0x00000000 -> goes on
 decided by that | 19409 | run_supervisor+170 | lw a1, 0(s1)                     | s1 = 0x8000af04 -> load access fault at 0x8000af04
```

The flipped bit was in the saved register `t6` of a task that slept. It held 7, the number of tasks, and now it is 15. The kernel saves
and loads it each time the task calls it. Then a loop over the tasks compares its counter with it, does not stop at 7, and at 10 it
reads memory that this task may not touch.

No wrong value ever got into the address of that last load: `s1` is what it has to be in round 10. That there was a round 10 is
what went wrong. So the recording also knows for each instruction *which decision led there*, and a chain of causes can go through both.

[![The page: what ran when, the chain of causes from the flipped bit to the crash, and all registers at one moment](docs/images/page.jpg)](https://tz-ray.github.io/hindsight/)

[The page](https://tz-ray.github.io/hindsight/) has three such crashes. PostgreSQL itself runs in it, with the same SQL as here, so one can go
to any moment, see where each value came from, and ask whatever one likes.

## Is the recording right?

PostgreSQL works everything out again. [sql/processor.sql](sql/processor.sql) says what each instruction of a RISC-V processor does, and
[sql/decode.sql](sql/decode.sql) what the bits of an instruction mean, both written from the manual. Then five views look for
[anything that is not so](sql/check.sql):

```
            what             | checked | wrong
-----------------------------+---------+-------
 instructions of the program |    3076 |     0
 steps                       |  187500 |     0
 values read                 |  351329 |     0
 next instructions           |  187511 |     0
 traps                       |      84 |     0
```

Together they are a proof by induction. The state at the start is known. Each step reads what was last written, does with it what the
manual says, and is followed by the right one. Where a step fails, the handler is told why. [A test](tests/tamper.sql) changes numbers in
the recording itself, 100 each of what the steps read, compute and write, of where they are, and all that the traps say, and every
change is noticed. A few things [are not checked](#limits). The views have also found a real mistake: after a fault, the recorder had
left out the first instruction of the handler.

## A computer in one query

Once SQL knows what a processor does, it can be one. [`computer(n)`](sql/computer.sql) is a recursive query in which a row is a whole
computer: 32 registers in an array, 48 KB of memory in a byte string, control registers, a clock with an alarm. Each round makes the next
row out of it. It has user mode, memory protection, and interrupts, which is enough for the real-time kernel in the recording. It
starts it, switches between six of its seven tasks (the seventh has its first turn after 15 ms), and does exactly what was recorded for
all of the 187 512 moments.

```sql
select * from computer(30000);
```

That is some thousand instructions a second.

## How it works

1. `record` runs a RISC-V program on an emulator that is exactly repeatable and writes what every instruction read and wrote.
   ([crates/record](crates/record), Rust. The [machine](crates/machine) is from [upset](https://github.com/Tz-Ray/upset), where it is
   compared with QEMU. New here are the faults where no memory is.)
2. [sql/load.sh](sql/load.sh) puts it into a schema of its own, so that recordings can be compared.
3. [sql/flow.sql](sql/flow.sql) finds out where each value came from. Registers, control registers and bytes of memory are all *places*, and
   their numbers do not collide. So one table, `written (place, t, value)`, is the state of the whole computer at every moment. One pass
   with a window function finds the last write before every read. An instruction can write to two places, as when it swaps a register
   with memory, so each read also says for which of them it matters.
4. Questions are queries on that. [sql/questions.sql](sql/questions.sql) has the building blocks:

| | |
|---|---|
| `registers(t)`, `word_at(address, t)`, `state(t)` | what was where at any moment, and since when |
| `chain(cause, effect)` | the shortest way from one to the other |
| `origin(t)` | where the value came from with which moment `t` failed |
| `causes(t)`, `effects(t, until)` | everything on which a moment depends, and everything that depends on it |
| `changes(t, until)` | every value that depends on it, and where it was written |
| `story`, `listing` | what happened, and the program, in readable form |
| `turn` | which task ran when |

And [questions](questions) has some to start with: why a program [crashed](questions/crash.sql), also without a flipped bit, what such a
bit [has changed](questions/flip.sql), what the processor [spends its time on](questions/time.sql), what
[tasks share](questions/shared.sql), [how deep their stacks get](questions/depth.sql), who
[reads memory that nobody has written](questions/unset.sql), and which [work was for nothing](questions/waste.sql).

## Try it

It takes Rust 1.88 or later and PostgreSQL 16, which `psql` has to find:

```sh
cargo build --release
target/release/record programs/lander.elf --set 0x87000000=1 --set 0x87000008=1 --from 33 --for 8 \
    --flip esc_context+252:3@33.6342 --out /tmp/crash
sql/load.sh /tmp/crash crash
PGOPTIONS="-c search_path=crash,riscv" psql -f questions/crash.sql
```

`programs/lander.elf` is the Mars lander of [escapement](https://github.com/Tz-Ray/escapement). The words at `0x87000000` tell it which
landing to fly. Other programs for RV32IMAC work if they run on QEMU's `virt` board without an operating system, and need no more of it
than 48 KB of memory (`--memory` gives more), the UART, the timer and the interrupt controller. Where nothing is, an access fails, as it
does in QEMU.

The page needs Node.js 22.18 or later as well:

```sh
cd web
npm ci
npm run record   # the three crashes
npm run build    # into web/dist, for any web server
```

## Limits

- **Short recordings.** A millisecond of this program is 16 000 instructions, or about 10 MB with all tables and indexes. So one records the
  time around a crash and not the whole landing, which takes half a minute.
- **What the check leaves out:** whether an interrupt or a refused access should have come when none did, or the other way round, what
  devices answer, what goes into `mstatus` and the registers of memory protection, the clock, and which decision led to a step. All but
  the last, `computer` works out as well, but only for recordings that begin with the start of the program. It has no interrupt
  controller and no counters, and is not exact about what lies across the border of two areas of memory protection.
- **Causes are those of this one run.** That an instruction depends on a branch is known from the program's structure. That something would
  have been different *without* a cause is not proven: to know that, record again without it and compare.
- **Without a flipped bit, the answer is one way back from the crash.** Where two values were added or compared, it follows the older
  one, because the other one often is only a constant. `causes(t)` has them all.
- **Some causes are not followed:** that memory protection allows an access, that `sc.w` needs the `lr.w` before it, and what traps and
  `mret` take from `mstatus` and `mtvec`.
- **No program that changes its own code**, and no flipped bits in the code while it is recorded.

Others did this before in other ways. Microsoft's [Time Travel Debugging](https://github.com/microsoft/WinDbg-Samples/blob/master/TTDQueries/README.md)
records real Windows programs and answers queries in LINQ, and [Time-Traveling Queries](https://inria.hal.science/hal-03463047/document)
do it for Pharo. How to follow decisions while a program runs is from Xin and Zhang, "Efficient online detection of dynamic control
dependence" (2007).

## License

[MIT](LICENSE). The page contains [PGlite](https://pglite.dev), which is PostgreSQL for browsers, under the Apache License 2.0.
[What is in it](web/public/licenses.txt), PostgreSQL first of all, has licenses of its own.
