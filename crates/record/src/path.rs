//! Which decision made the program come here? For every instruction this knows the moment of the last branch, call, trap or
//! jump without which it would not have been executed.
//!
//! An instruction depends on a branch if one side of the branch leads to it and the other may not. That ends where both sides
//! meet again (the immediate postdominator of the branch), so a stack of open decisions is enough, as Xin and Zhang showed
//! ("Efficient online detection of dynamic control dependence", 2007). Every task has a stack of its own here, and tasks are
//! told apart by their stack pointers.

use machine::{Bus, Instruction, Op, decode};
use std::collections::{HashMap, HashSet, VecDeque};

struct Decision {
    t: i64,
    /// Where it no longer matters; `None` for a branch whose sides only meet when the function returns.
    until: Option<u32>,
    /// For calls: the address after the call. They end with the return.
    back: Option<u32>,
}

type Open = Vec<Decision>;

fn call(t: i64, back: u32) -> Decision {
    Decision { t, until: None, back: Some(back) }
}

#[derive(Default)]
pub struct Path {
    open: Open,
    /// The tasks that are not running: stack pointer, address at which each was interrupted, open decisions
    waiting: HashMap<u32, (u32, Open)>,
    meet: HashMap<u32, Option<u32>>,
}

fn is_branch(op: Op) -> bool {
    matches!(op, Op::Beq | Op::Bne | Op::Blt | Op::Bge | Op::Bltu | Op::Bgeu)
}

/// Jumps here leave their address: ra, or t0 for the small routines that save registers.
fn is_link(register: u8) -> bool {
    register == 1 || register == 5
}

impl Path {
    /// The moment on which the instruction at `pc` depends. Call it before the instruction is executed.
    pub fn because(&mut self, pc: u32) -> Option<i64> {
        while self.open.last().is_some_and(|d| d.back.is_none() && d.until == Some(pc)) {
            self.open.pop();
        }
        self.open.last().map(|d| d.t)
    }

    pub fn executed(&mut self, t: i64, pc: u32, i: Instruction, next: u32, bus: &Bus) {
        if is_branch(i.op) {
            let until = *self.meet.entry(pc).or_insert_with(|| meeting_point(pc, bus));
            // The next round of a loop takes the place of the last one, on which it depends.
            if self.open.last().is_some_and(|d| d.back.is_none() && d.until == until) {
                self.open.pop();
            }
            self.open.push(Decision { t, until, back: None });
        } else if matches!(i.op, Op::Jal | Op::Jalr) && is_link(i.rd) {
            self.open.push(call(t, pc.wrapping_add(u32::from(i.length))));
        } else if i.op == Op::Jalr {
            self.back_to(t, next);
        }
    }

    /// A return ends everything since the call. If nobody was called from there, all that follows depends on this jump.
    fn back_to(&mut self, t: i64, next: u32) {
        match self.open.iter().rposition(|d| d.back == Some(next)) {
            Some(n) => self.open.truncate(n),
            None => self.open.push(call(t, 0)),
        }
    }

    pub fn trapped(&mut self, t: i64, pc: u32, stack: u32, from_kernel: bool) {
        if from_kernel {
            self.open.push(call(t, pc));
        } else {
            self.waiting.insert(stack, (pc, std::mem::replace(&mut self.open, vec![call(t, 0)])));
        }
    }

    pub fn resumed(&mut self, t: i64, next: u32, stack: u32, to_kernel: bool) {
        if to_kernel {
            return self.back_to(t, next);
        }
        match self.waiting.remove(&stack) {
            // After a call to the kernel a task goes on behind it.
            Some((pc, open)) if next == pc || next == pc.wrapping_add(4) => self.open = open,
            // A new task, or one that goes on somewhere else than it stopped
            other => {
                self.open = other.map(|(_, open)| open).unwrap_or_default();
                self.open.push(call(t, 0));
            }
        }
    }
}

/// Where the program can go from here without leaving the function. Calls are taken to come back.
fn successors(pc: u32, bus: &Bus) -> Vec<u32> {
    let i = decode(bus.peek_word(pc));
    let after = pc.wrapping_add(u32::from(i.length));
    let there = pc.wrapping_add(i.imm as u32);
    match i.op {
        op if is_branch(op) => vec![after, there],
        Op::Jal if !is_link(i.rd) => vec![there],
        Op::Jalr if !is_link(i.rd) => Vec::new(),
        Op::Mret | Op::Illegal | Op::Ebreak => Vec::new(),
        _ => vec![after],
    }
}

/// The first place that both sides of a branch reach whatever happens; `None` if there is none before the function ends.
fn meeting_point(branch: u32, bus: &Bus) -> Option<u32> {
    let mut graph = HashMap::new();
    let mut queue = VecDeque::from([branch]);
    while let Some(pc) = queue.pop_front() {
        graph.entry(pc).or_insert_with(|| {
            let next = successors(pc, bus);
            queue.extend(&next);
            next
        });
    }
    // Tasks often are endless loops, and never return. Then the end of a round counts as the end.
    let mut ends: HashSet<u32> = graph.iter().filter(|(_, next)| next.is_empty()).map(|(pc, _)| *pc).collect();
    let endless = ends.is_empty();
    if endless {
        ends = rounds(&graph);
    }
    let way = way_to(branch, &ends, None, &graph)?;
    let candidates = &way[1..way.len() - usize::from(!endless)];
    let meet = candidates.iter().copied().find(|&without| way_to(branch, &ends, Some(without), &graph).is_none());
    // All ways can lead to the same end.
    meet.or_else(|| (ends.len() == 1).then(|| way[way.len() - 1]).filter(|end| *end != branch))
}

/// Where the rounds of the loops begin that nothing leaves. Other loops may come before them, and have an end.
fn rounds(graph: &HashMap<u32, Vec<u32>>) -> HashSet<u32> {
    let mut back: HashMap<u32, Vec<u32>> = HashMap::new();
    for (&pc, next) in graph {
        next.iter().for_each(|to| back.entry(*to).or_default().push(pc));
    }
    let mut targets: Vec<u32> = graph.iter().flat_map(|(pc, next)| next.iter().copied().filter(move |to| to <= pc)).collect();
    targets.sort_unstable();
    let (mut rounds, mut known) = (HashSet::new(), HashSet::new());
    for start in targets {
        if !known.contains(&start) {
            let (ahead, behind) = (reach(start, graph), reach(start, &back));
            if ahead.is_subset(&behind) {
                rounds.insert(start);
                known.extend(ahead);
            }
        }
    }
    rounds
}

/// Everything to which there is a way from `start`
fn reach(start: u32, graph: &HashMap<u32, Vec<u32>>) -> HashSet<u32> {
    let (mut found, mut queue) = (HashSet::from([start]), vec![start]);
    while let Some(pc) = queue.pop() {
        queue.extend(graph.get(&pc).into_iter().flatten().filter(|to| found.insert(**to)));
    }
    found
}

/// The shortest way from `start` to one of the ends, with at least one step, that does not touch `without`
fn way_to(start: u32, ends: &HashSet<u32>, without: Option<u32>, graph: &HashMap<u32, Vec<u32>>) -> Option<Vec<u32>> {
    let mut from = HashMap::new();
    let mut queue = VecDeque::from([start]);
    while let Some(pc) = queue.pop_front() {
        for &next in &graph[&pc] {
            if Some(next) == without {
                continue;
            }
            if ends.contains(&next) {
                let mut way = vec![next, pc];
                while way[way.len() - 1] != start {
                    way.push(from[&way[way.len() - 1]]);
                }
                way.reverse();
                return Some(way);
            }
            if next != start && !from.contains_key(&next) {
                from.insert(next, pc);
                queue.push_back(next);
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use machine::{Machine, RAM};

    fn machine(words: &[u32]) -> Machine {
        let mut machine = Machine::new(4096, 6);
        for (at, word) in (RAM..).step_by(4).zip(words) {
            assert!(machine.poke(at, &word.to_le_bytes()));
        }
        machine
    }

    const NOTHING: u32 = 0x13;
    const RETURN: u32 = 0x8067;

    fn beq(distance: u32) -> u32 {
        (distance >> 12 & 1) << 31 | (distance >> 5 & 0x3f) << 25 | (distance >> 1 & 0xf) << 8 | (distance >> 11 & 1) << 7 | 0x63
    }

    fn jump(distance: u32) -> u32 {
        (distance >> 20 & 1) << 31 | (distance >> 1 & 0x3ff) << 21 | (distance >> 11 & 1) << 20 | (distance >> 12 & 0xff) << 12 | 0x6f
    }

    #[test]
    fn both_sides_of_an_if_meet_behind_it() {
        let m = machine(&[beq(12), NOTHING, jump(8), NOTHING, NOTHING, RETURN]);
        assert_eq!(meeting_point(RAM, &m.bus), Some(RAM + 16));
    }

    #[test]
    fn a_loop_ends_behind_its_branch() {
        let m = machine(&[NOTHING, NOTHING, beq(-8_i32 as u32), NOTHING, RETURN]);
        assert_eq!(meeting_point(RAM + 8, &m.bus), Some(RAM + 12));
    }

    #[test]
    fn an_early_return_never_meets_the_rest() {
        let m = machine(&[beq(8), RETURN, NOTHING, RETURN]);
        assert_eq!(meeting_point(RAM, &m.bus), None);
    }

    #[test]
    fn in_an_endless_loop_the_next_round_is_the_end() {
        let m = machine(&[NOTHING, beq(8), NOTHING, NOTHING, jump(-16_i32 as u32)]);
        assert_eq!(meeting_point(RAM + 4, &m.bus), Some(RAM + 12));
        let m = machine(&[NOTHING, beq(-4_i32 as u32), NOTHING, jump(-12_i32 as u32)]);
        assert_eq!(meeting_point(RAM + 4, &m.bus), Some(RAM));
    }

    #[test]
    fn a_loop_before_the_endless_one_has_an_end() {
        let m = machine(&[NOTHING, beq(-4_i32 as u32), NOTHING, NOTHING, NOTHING, jump(-4_i32 as u32)]);
        assert_eq!(meeting_point(RAM + 4, &m.bus), Some(RAM + 8));
    }

    #[test]
    fn a_choice_of_two_endless_loops_never_meets() {
        let m = machine(&[beq(12), NOTHING, jump(-4_i32 as u32), NOTHING, jump(-4_i32 as u32)]);
        assert_eq!(meeting_point(RAM, &m.bus), None);
    }

    #[test]
    fn what_a_branch_decides() {
        // if (..) { nothing } nothing, return
        let m = machine(&[beq(8), NOTHING, NOTHING, RETURN]);
        let mut path = Path::default();
        assert_eq!(path.because(RAM), None);
        path.executed(1, RAM, decode(beq(8)), RAM + 4, &m.bus);
        assert_eq!(path.because(RAM + 4), Some(1));
        path.executed(2, RAM + 4, decode(NOTHING), RAM + 8, &m.bus);
        assert_eq!(path.because(RAM + 8), None);
    }

    #[test]
    fn a_return_to_nowhere_explains_what_follows() {
        let m = machine(&[NOTHING, RETURN]);
        let mut path = Path::default();
        path.executed(1, RAM + 4, decode(RETURN), RAM + 400, &m.bus);
        assert_eq!(path.because(RAM + 400), Some(1));
    }

    #[test]
    fn a_task_goes_on_with_its_own_decisions() {
        let m = machine(&[beq(8), NOTHING, NOTHING, RETURN]);
        let mut path = Path::default();
        path.executed(1, RAM, decode(beq(8)), RAM + 4, &m.bus);
        path.trapped(2, RAM + 4, 0x100, false);
        assert_eq!(path.because(RAM + 12), Some(2));
        path.resumed(3, RAM + 8, 0x200, false);
        assert_eq!(path.because(RAM + 12), Some(3), "a new task");
        path.trapped(4, RAM + 12, 0x200, false);
        path.resumed(5, RAM + 4, 0x100, false);
        assert_eq!(path.because(RAM + 4), Some(1));
    }
}
