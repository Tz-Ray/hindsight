"""What depends on a moment? Goes through a recording once, from front to back, and keeps a set of the places that hold a value
computed from it. That is another way than effects() and changes() in SQL, which search a table of reads, and has to lead to the
same moments, and to the same places that they wrote.

    replay.py DIRECTORY MOMENT...

For each moment prints two lines, first with values only and then also with decisions:
moment|decisions|how many moments|md5 of the list|how many places|md5 of the list
"""

import collections
import hashlib
import sys

BRANCHES = {"beq", "bne", "blt", "bge", "bltu", "bgeu"}
BYTES = {"lb": 1, "lbu": 1, "sb": 1, "lh": 2, "lhu": 2, "sh": 2, "lw": 4, "sw": 4, "lrw": 4, "scw": 4}
STATUS, EPC, CAUSE, VALUE = 0x300, 0x341, 0x342, 0x343
MEMORY = 0x8000_0000


def table(directory, name):
    with open(f"{directory}/{name}.copy", encoding="utf-8") as file:
        return [[None if cell == "\\N" else int(cell) if cell.lstrip("-").isdigit() else cell for cell in line.rstrip("\n").split("\t")] for line in file]


def needs(op, imm, old, bytes_, wrote):
    """What each output is computed from, as the manual has it. `old` is the control register that is read or None."""
    if op == "jalr":
        return {"next": {"a"}, "rd": set()}
    if op in BRANCHES:
        return {"next": {"a", "b"}}
    if op == "mret":
        return {"next": {"old"}, STATUS: set()}
    if op in ("sb", "sh", "sw"):
        return {"memory": {"a", "b"}}
    if op == "scw":
        return {"rd": {"a"}} | ({"memory": {"a", "b"}} if wrote else {})
    if op == "amoswap":
        return {"rd": {"a", "memory"}, "memory": {"a", "b"}}
    if op.startswith("amo"):
        return {"rd": {"a", "memory"}, "memory": {"a", "b", "memory"}}
    if op in ("csrrw", "csrrwi"):
        return {"rd": {"old"}, imm: {"a"}} if old else {imm: {"a"}}
    if op.startswith("csrr"):
        return {"rd": {"old"}} | ({imm: {"old", "a"}} if wrote else {})
    return {"rd": {"a", "b", "memory"}} if bytes_ else {"rd": {"a", "b"}}


def replay(moments, start, decisions):
    held, decided, found, written = set(), set(), [], []  # places, moments that decided something, all moments, and what they wrote
    for t, inputs, outputs in moments:
        if t < start:
            continue
        because = inputs.get("because")
        if t == start or decisions and because in decided:
            touched = set(outputs) | {"next"}
        else:
            read = {name for name, places in inputs.items() if name != "because" and not held.isdisjoint(places)}
            touched = {output for output, (_, sources) in outputs.items() if read & sources}
        if touched:
            found.append(t)
        if "next" in touched:
            decided.add(t)
        for output, (places, _) in outputs.items():
            (held.update if output in touched else held.difference_update)(places)
        written += [f"{t}:{place}" for place in sorted(set().union(*(places for output, (places, _) in outputs.items() if output in touched)))]
    return found, written


def read(directory):
    program = {row[0]: (row[7], row[3], row[4], row[5], row[6]) for row in table(directory, "instruction")}
    kept = {row[0] for row in table(directory, "start_control")}
    traps = {row[0]: row[2] for row in table(directory, "trap")}
    of_traps = {n: ({n}, {"a"}) for n in (STATUS, EPC, CAUSE, VALUE)}
    moments = {t: ({}, of_traps) for t in traps}
    for t, _, address, _, _ in table(directory, "outside"):
        moments[t] = ({}, {"memory": ({address}, set())})
    for t, _, pc, a, b, _, address, _, stored, because in table(directory, "step"):
        op, rd, rs1, rs2, imm = program[pc]
        inputs = {"because": because}
        if t in traps:
            # The address of an access that failed is what was wrong. Otherwise the instruction itself is, or nothing.
            if 4 <= traps[t] <= 7 and rs1:
                inputs["a"] = {rs1}
            moments[t] = (inputs, of_traps | {"next": (set(), {"a"})})
            continue
        size = BYTES.get(op, 4 if op.startswith("amo") else 0)
        memory = {address + n for n in range(size)} if size and address >= MEMORY else set()
        old = EPC if op == "mret" else imm if op.startswith("csrr") and not (op.startswith("csrrw") and rd is None) else None
        for name, places in (("a", {rs1} if rs1 else set()), ("b", {rs2} if rs2 else set()), ("memory", memory), ("old", {old} & kept)):
            if places:
                inputs[name] = places
        places = collections.defaultdict(set, {"rd": {rd} if rd else set(), "memory": memory if stored is not None else set()})
        sources = needs(op, imm, old, size, stored is not None)
        moments[t] = (inputs, {output: (places[output] if isinstance(output, str) else {output} & kept, names) for output, names in sources.items()})
    return [(t, *moments[t]) for t in sorted(moments)]


def digest(items):
    return f"{len(items)}|{hashlib.md5(','.join(map(str, items)).encode()).hexdigest()}"


def main():
    moments = read(sys.argv[1])
    for start in map(int, sys.argv[2:]):
        for decisions in (False, True):
            print(start, str(decisions).lower(), *map(digest, replay(moments, start, decisions)), sep="|")


main()
