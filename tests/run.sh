#!/usr/bin/env bash
# Everything that can be tested with a database: tests/run.sh
# Needs PostgreSQL 16 or later, found with the variables that psql knows, Python 3, and
# `cargo build --release --workspace --examples --bins`.
# It replaces the schemas "undisturbed", "crash1" to "crash3", "swapped", "flipped", "tampered", and those with the names of tests/programs.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
export PGOPTIONS="-c jit=off -c client_min_messages=warning"
failed=0

ask() { # SCHEMA QUERY
    PGOPTIONS="$PGOPTIONS -c search_path=$1,riscv" psql --no-psqlrc -qAtX -v ON_ERROR_STOP=1 -c "$2"
}
run() { # SCHEMA FILE [psql options]
    PGOPTIONS="$PGOPTIONS -c search_path=$1,riscv" psql --no-psqlrc -qAtX -v ON_ERROR_STOP=1 "${@:3}" -f "$2"
}
agree() { # SCHEMA: does the computer in SQL do what was recorded? Prints how many moments it did, and in how many it did something else.
    run "$1" tests/computer.sql -v "moments=${2:-100000}" | tail -1 | cut -d'|' -f1,4
}
expect() { # WHAT WANTED GOT
    if [[ $2 == "$3" ]]; then echo "ok       $1"; else printf 'FAILED   %s\n--- wanted\n%s\n--- got\n%s\n' "$1" "$2" "$3"; failed=1; fi
}
record() { # NAME OPTIONS
    # Without radiation and without the defences against it, and always the same landing
    target/release/record programs/lander.elf --set 0x87000000=1 --set 0x87000008=1 "${@:2}" --out "$work/$1" 2>/dev/null
    sql/load.sh "$work/$1" "$1"
}
small() { # NAME PROGRAM OPTIONS: one of tests/programs
    target/release/record "tests/programs/$2.elf" "${@:3}" --out "$work/$1" 2>/dev/null
    sql/load.sh "$work/$1" "$1"
}
tamper() { # WHO_NOTICES TABLE CHANGE: a program in awk that changes the first row of traps/TABLE.copy that it likes
    rm -rf "$work/tampered" && cp -R "$work/traps" "$work/tampered"
    awk -F '\t' -v OFS='\t' "!done && $3 { done = 1 } { print }" "$work/traps/$2.copy" >"$work/tampered/$2.copy"
    sql/load.sh "$work/tampered" tampered
    expect "another $2: that is noticed by the check of $1" t "$(ask tampered "select wrong > 0 from checked where what = '$1'")"
}
follow() { # SCHEMA MOMENT...: do effects() and changes() find the same as a program that goes through the recording?
    local starts="${*:2}"
    expect "$1: what depends on moment ${starts// /, } is the same in a replay" "$(python3 tests/replay.py "$work/$1" "${@:2}")" \
        "$(ask "$1" "select start, decisions::text, e.*, c.*
                     from unnest(array[${starts// /,}]) with ordinality s(start, n) cross join (values (false), (true)) d(decisions)
                          cross join (select max(t) as last from step) l
                          cross join lateral (select count(*), md5(coalesce(string_agg(t::text, ',' order by t), '')) from effects(start, last, decisions)) e
                          cross join lateral (select count(*), md5(coalesce(string_agg(t || ':' || place, ',' order by t, place), '')) from changes(start, last, decisions)) c
                     order by n, decisions")"
}

record undisturbed --for 12
for what in "instructions of the program" steps "values read" "next instructions" traps; do
    expect "$what: PostgreSQL finds $(ask undisturbed "select checked from checked where what = '$what'") as they should be" 0 \
        "$(ask undisturbed "select wrong from checked where what = '$what'")"
done

expect "nobody can change the recording without being noticed" "$(printf '%s|100|0\n' result a b address loaded 'loaded and result' stored pc
        printf '%s|84|0\n' cause value)" \
    "$(run undisturbed tests/tamper.sql -v tries=100)"

target/release/examples/decode "${WORDS:-100000}" >"$work/words"
expect "both decoders say the same about every compressed instruction and ${WORDS:-100000} others" 0 \
    "$(run undisturbed tests/decoders.sql <"$work/words" | tail -1 | cut -d'|' -f4)"

moments=${MOMENTS:-60000}
last=$(ask undisturbed "select max(t) from step")
((moments < last)) || moments=$last
expect "the computer in one query does the same as the recorded one for $moments moments" "$moments|0" "$(agree undisturbed "$moments")"
expect "six of the seven tasks had a turn, and the kernel" 7 "$(ask undisturbed "select count(distinct stack) from turn")"

# A flipped bit makes a loop run too often, one makes a pointer wrong, one moves a stack into that of another task.
record crash1 --from 33 --for 8 --flip esc_context+252:3@33.6342
record crash2 --from 34 --for 9 --flip esc_context+545:1@34.9382
record crash3 --from 33 --for 9 --flip esc_context+392:6@33.5344
for n in 1 2 3; do
    expect "crash $n is explained" "$(cat "tests/crash$n.txt")" "$(run "crash$n" questions/crash.sql)"
    expect "crash $n: nothing is wrong with the recording" 0 "$(ask "crash$n" "select sum(wrong) from checked")"
done

lines=$(run crash1 questions/flip.sql | wc -l)
expect "questions/flip.sql has an answer" yes "$( ((lines > 0)) && echo yes || echo no)"

unset=$(run undisturbed questions/unset.sql)
expect "this program never reads memory that nobody has written" "" "$unset"

for question in time shared depth waste; do
    lines=$(run undisturbed "questions/$question.sql" | wc -l)
    expect "questions/$question.sql has an answer" yes "$( ((lines > 0)) && echo yes || echo no)"
done
expect "questions/waste.sql counts an instruction once each time" 0 "$(run crash1 questions/waste.sql | while IFS='|' read -r at _ times _; do
    ask crash1 "select $times - count(*) from step join listing using (pc) where at = '$at'"
done | grep -cv '^0$')"

# What a value goes to. The bit is in a register that the kernel loads into mscratch, where the value of another task takes its place.
record swapped --from 33 --for 8 --flip esc_context+52:0@33.6342
follow swapped 1
for n in 1 2 3; do
    # shellcheck disable=SC2046 # a list of numbers
    follow "crash$n" $(ask "crash$n" "select min(t) from outside") 1000 9000 17000
done
expect "a control register was last written by the latest trap" 0 \
    "$(ask crash1 "select count(*) from flow f where via = 'control' and place = 834 and source < (select max(t) from trap where t < f.t)")"

# Small programs, about what the lander does not do
for name in atomics devices jumps nohandler traps values; do
    small "$name" "$name"
    expect "$name: nothing is wrong with the recording" 0 "$(ask "$name" "select sum(wrong) from checked")"
    expect "$name: the computer in one query does the same" "$(ask "$name" "select greatest((select max(t) from step), (select max(t) from trap))")|0" "$(agree "$name")"
done
at() { ask values "select min(t) + ${2:-0} from step where pc = (select address from symbol where name = '$1')"; }
origin() { ask jumps "select o.via, s.at, s.text, s.what from (select t from trap order by t offset $1 - 1 limit 1) crash cross join lateral origin(crash.t) o
                      join story s on s.t = o.t order by o.t"; }

expect "a pointer to nowhere is explained" "|9|_start+30|addi a0, zero, 0| -> a0 = 0x00000000
a0|12|_start+40|lw a1, 8(a0)|a0 = 0x00000000 -> load access fault at 0x00000008" "$(run traps questions/crash.sql)"
expect "a pointer to a routine that is null is explained, with who made it so" "|14|reset+8|sw zero, 0(t0)|t0 = 0x80001000 -> callback = 0x00000000
callback|16|_start+44|lw a1, 0(s0)|s0 = 0x80001000 -> a1 = 0x00000000 from callback
a1|17|_start+46|jalr ra, 0(a1)|a1 = 0x00000000 -> ra = 0x80000030
decided by that|18|0x00000000|illegal| -> instruction access fault at 0x00000000" "$(run jumps questions/crash.sql)"
expect "a return address that was written over is explained, with who did it" "|careless+4|lui t2, 90000| -> t2 = 0x90000000
t2|careless+12|sw t2, 0(t0)|t0 = 0x8000120c, t2 = 0x90000000 -> stack+508 = 0x90000000
stack+508|careless+24|lw ra, 12(sp)|sp = 0x80001200 -> ra = 0x90000000 from stack+508
ra|careless+28|jalr zero, 0(ra)|ra = 0x90000000
decided by that|0x90000000|illegal| -> instruction access fault at 0x90000000" "$(origin 2)"
expect "a word that is there to fail is explained, with the number that led there" "|third+8|addi a0, zero, 3| -> a0 = 0x00000003
a0|below_two+2|bltu a0, t0, below_two+8|a0 = 0x00000003, t0 = 0x00000002 -> goes on
decided by that|below_two+6|jal ra, failed| -> ra = 0x80000096
decided by that|failed|illegal| -> illegal instruction, word 0x00000000" "$(origin 3)"
expect "an atomic instruction at an odd address is explained" "|4|_start+12|auipc a0, 1| -> a0 = 0x8000100c
a0|5|_start+16|addi a0, a0, -12|a0 = 0x8000100c -> a0 = 0x80001000
a0|22|_start+70|addi a5, a0, 2|a0 = 0x80001000 -> a5 = 0x80001002
a5|23|_start+74|lrw a4, (a5)|a5 = 0x80001002 -> load address misaligned at word+2" "$(run atomics questions/crash.sql)"
expect "what is read from a device was not written by the program" "|1" \
    "$(ask devices "select source, count(*) from flow join step using (t) where pc = (select address from symbol where name = 'read') and via = 'memory' group by 1")"
expect "questions/unset.sql finds memory that nobody has written" "nobody|unset|lw t5, 0(t0)|1" "$(run values questions/unset.sql)"

# shellcheck disable=SC2046
follow values $(ask values "select t from step")
expect "origin() only names causes" "0|0|0" "$(for name in atomics jumps values; do
    ask "$name" "select sum((select count(*) from origin(s.t) o where o.t not in (select t from causes(s.t)))) from step s"
done | paste -sd'|')"
expect "causes(), effects() and chain() agree about any two moments" 0 "$(ask values "
    select count(*) from step a join step b on a.t < b.t, (values (false), (true)) d(decisions)
    where (a.t in (select causes(b.t, 1, decisions))) <> (b.t in (select effects(a.t, b.t, decisions)))
       or (a.t in (select causes(b.t, 1, decisions))) <> exists (select from chain(a.t, b.t, decisions))")"
expect "a control register was written by the last one who did, though it stayed the same" "$(at second)" \
    "$(ask values "select source from flow where t = $(at second 1) and via = 'control'")"
expect "sc.w without lr.w stores nothing" "|$(at take)" \
    "$(ask values "select (select stored from step where t = $(at again)), (select min(source) from flow where t = $(at look) and via = 'memory')")"
for what in swap exchange add call; do
    expect "$what: the old value does not depend on the new one" 0 "$(ask values "select count(*) from chain($(at $what -1), $(at $what 1), false)")"
done

small flipped values --flip "word:1@$(ask values "select ns / 1e6 from step where t = $(at exchange)")"
expect "questions/flip.sql counts only what was computed from the bit, and not all that an instruction wrote" "word|1|$(at exchange)" "$(run flipped questions/flip.sql)"

# One number of a recording changes, and everything is loaded again. Each part of the check finds what no other can.
# shellcheck disable=SC2016 # $3 is for awk.
{
    tamper "instructions of the program" instruction '($3 += 16)'
    tamper steps step '$6 + 0 > 100 && ($6 += 1)'
    tamper "values read" step '$8 + 0 > 100 && $6 == $8 && ($6 += 1) && ($8 += 1)'
    tamper "next instructions" step 'NR > 100 && ($3 += 2)'
    tamper traps trap '$3 == 5 && ($3 = 7)'
    tamper traps trap '$5 + 0 > 100 && ($5 += 4)'
}
exit $failed
