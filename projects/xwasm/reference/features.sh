#!/bin/sh
# Check that xwasm names the feature that makes it refuse a valid module, and names
# none for an invalid one. `accepted` marks a feature that is supported now. WABT's wasm-validate decides which modules are valid.
# Run from projects/xwasm with xsh and wasm-validate on PATH.
# Usage: reference/features.sh SCRATCH-DIRECTORY
set -eu
out=$1/features
mkdir -p "$out"
XSH_MODULE_PATH=$PWD/src xsh reference/features.xsh reference/features.txt "$out" > "$out/actual"
while IFS='|' read -r verdict name feature _; do
    status=0
    wasm-validate --enable-all "$out/$name.wasm" 2> "$out/message" || status=$?
    case "$verdict $status $feature" in
        'invalid 1 -') ;;
        'valid 0 '[!-]*) ;;
        *) echo "$name: listed as $verdict, wasm-validate exits $status" >&2; exit 1 ;;
    esac
    echo "$name|$feature"
done < reference/features.txt > "$out/expected"
diff "$out/expected" "$out/actual"
test "$(wc -l < "$out/actual")" -eq 57
# The inspector prints the same answers.
for row in 'load-from-second-memory unsupported: multiple memories' \
    'passive-data valid' \
    'size-of-missing-memory decode error'; do
    test "$(xsh src/main.xsh "$out/${row%% *}.wasm" | tail -n 1)" = "${row#* }"
done
echo "features: 57 verdicts match, $(grep '^valid|' reference/features.txt | grep -vc '|accepted|') of them named features"
