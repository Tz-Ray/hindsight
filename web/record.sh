#!/usr/bin/env bash
# Makes the three recordings for the page: web/recordings/crash1 to crash3, the same as in tests/run.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
cargo build --release --package record
record() { # NAME OPTIONS
    target/release/record programs/lander.elf --set 0x87000000=1 --set 0x87000008=1 "${@:2}" --out "web/recordings/$1"
}
mkdir -p web/recordings
record crash1 --from 33 --for 8 --flip esc_context+252:3@33.6342
record crash2 --from 34 --for 9 --flip esc_context+545:1@34.9382
record crash3 --from 33 --for 9 --flip esc_context+392:6@33.5344
