#!/bin/sh
# Compare acceptance of raw module bytes, most of them malformed, with WABT's
# wasm-validate. Each row of malformed.txt has a verdict, a name and the bytes:
#   valid    WABT and xwasm accept
#   invalid  WABT and xwasm reject
#   refused  WABT accepts, xwasm rejects a feature PARITY.md lists as unsupported
# Run from projects/xwasm with xsh and wasm-validate on PATH.
# Usage: reference/malformed.sh SCRATCH-DIRECTORY
set -eu
out=$1/malformed
mkdir -p "$out"
XSH_MODULE_PATH=$PWD/src xsh reference/malformed.xsh reference/malformed.txt "$out" > "$out/actual"
while read -r verdict name _; do
    status=0
    wasm-validate "$out/$name.wasm" 2> "$out/message" || status=$?
    case "$verdict $status" in
        'valid 0') echo "$name accepted" ;;
        'refused 0' | 'invalid 1') echo "$name rejected" ;;
        *) echo "$name: listed as $verdict, wasm-validate exits $status" >&2; exit 1 ;;
    esac
done < reference/malformed.txt > "$out/expected"
diff "$out/expected" "$out/actual"
test "$(wc -l < "$out/actual")" -eq 100
echo "malformed: 100 verdicts match, $(grep -c '^refused ' reference/malformed.txt) of them documented refusals"
