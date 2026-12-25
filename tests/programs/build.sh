#!/usr/bin/env bash
# Assembles the small programs for the tests again: tests/programs/build.sh
# Needs clang and ld.lld. The results are in the repository, so that the tests need neither.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
for source in *.S; do
    name=${source%.S}
    clang --target=riscv32 -march=rv32imac_zicsr -mabi=ilp32 -c "$source" -o "$work/$name.o"
    "${LLD:-ld.lld}" -m elf32lriscv -T link.ld --no-relax -z norelro -z max-page-size=16 "$work/$name.o" -o "$name.elf"
done
