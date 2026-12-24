#!/usr/bin/env bash
# Everything that can be tested with a database: tests/run.sh
# Needs PostgreSQL 16 or later, found with the variables that psql knows, and `cargo build --release --workspace --examples`.
# It replaces the schemas "undisturbed" and "crash1" to "crash3".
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
expect() { # WHAT WANTED GOT
    if [[ $2 == "$3" ]]; then echo "ok       $1"; else printf 'FAILED   %s\n--- wanted\n%s\n--- got\n%s\n' "$1" "$2" "$3"; failed=1; fi
}
record() { # NAME OPTIONS
    # Without radiation and without the defences against it, and always the same landing
    target/release/record programs/lander.elf --set 0x87000000=1 --set 0x87000008=1 "${@:2}" --out "$work/$1" 2>/dev/null
    sql/load.sh "$work/$1" "$1"
}

record undisturbed --for 12
for what in "instructions of the program" steps "values read" "next instructions"; do
    expect "$what: PostgreSQL finds $(ask undisturbed "select checked from checked where what = '$what'") as they should be" 0 \
        "$(ask undisturbed "select wrong from checked where what = '$what'")"
done

expect "nobody can change the recording without being noticed" "$(printf '%s|100|0\n' result a b address loaded stored pc)" \
    "$(run undisturbed tests/tamper.sql -v tries=100)"

target/release/examples/decode "${WORDS:-100000}" >"$work/words"
expect "both decoders say the same about every compressed instruction and ${WORDS:-100000} others" 0 \
    "$(run undisturbed tests/decoders.sql <"$work/words" | tail -1 | cut -d'|' -f4)"

moments=${MOMENTS:-60000}
expect "the computer in one query does the same as the recorded one for $moments moments" 0 \
    "$(run undisturbed tests/computer.sql -v "moments=$moments" | tail -1 | cut -d'|' -f4)"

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

expect "this program never reads memory that nobody has written" "" "$(run undisturbed questions/unset.sql)"

for question in time shared depth waste; do
    lines=$(run undisturbed "questions/$question.sql" | wc -l)
    expect "questions/$question.sql has an answer" yes "$( ((lines > 0)) && echo yes || echo no)"
done
exit $failed
