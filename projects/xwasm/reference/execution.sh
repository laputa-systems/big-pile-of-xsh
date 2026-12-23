#!/bin/sh
# Compare the interpreter with WABT's wasm-interp on calls, loops, traps,
# bulk copies and every supported numeric and memory operation, then compare raw module bytes with
# wasm-validate (malformed.sh, features.sh) and the official scripts with spectest-interp
# (spec.sh). Run from projects/xwasm with
# xsh, wat2wasm, wasm-interp and wasm-validate on PATH. Usage: reference/execution.sh SCRATCH-DIRECTORY SUITE-DIRECTORY
set -eu
out=$1
suite=$2
mkdir -p "$out"
# WABT appends the address and limit or the instruction to some traps; the class is compared.
interp() {
    wasm-interp "$1" --run-all-exports |
        sed 's/: access at .* >= max value [0-9]*$//; s/: [a-z]*\.[a-z]* out of bounds\{0,1\}$//'
}
compare() {
    interp "$out/$1.wasm" > "$out/$1.expected"
    test "$(wc -l < "$out/$1.expected")" -eq "$2"
    xsh src/run.xsh "$out/$1.wasm" > "$out/$1.actual"
    cmp "$out/$1.expected" "$out/$1.actual"
    cmp "$out/$1.wasm" "fixtures/$1.wasm"
    cmp "$out/$1.expected" "fixtures/$1.expected"
    echo "$1: $2 results match, $(grep -c 'error: ' "$out/$1.expected" || :) of them traps"
}
wat2wasm reference/calls.wat -o "$out/calls.wasm"
compare calls 30
wat2wasm reference/state.wat -o "$out/state.wasm"
compare state 35
wat2wasm reference/bulk.wat -o "$out/bulk.wasm"
compare bulk 61
wat2wasm reference/blocks.wat -o "$out/blocks.wasm"
compare blocks 14
for part in numeric memory float; do
    xsh reference/operations.xsh "$part" > "$out/$part.wat"
    wat2wasm "$out/$part.wat" -o "$out/$part.wasm"
done
compare numeric 842
compare memory 359
compare float 2884
# PAGES COUNT STRIDE; the same shapes fixtures/memory_work.sh measures.
for shape in '1 4 8' '1 200 8' '16 200 8' '1024 200 8' '1024 200 16384'; do
    set -- $shape
    fixtures/memory_work.sh "$1" "$2" "$3" "$out/work.wasm"
    interp "$out/work.wasm" > "$out/work.expected"
    xsh src/run.xsh "$out/work.wasm" > "$out/work.actual"
    cmp "$out/work.expected" "$out/work.actual"
    echo "memory_work $shape: $(cat "$out/work.actual")"
done
reference/malformed.sh "$out"
reference/features.sh "$out"
# dev/oracle unpacks and builds WABT next to SCRATCH-DIRECTORY.
oracle=$(dirname "$out")
command -v spectest-interp > /dev/null || cmake --build "$oracle/build" -j2 --target spectest-interp > /dev/null
reference/spec.sh "$out/spec" "$oracle" "$suite"
