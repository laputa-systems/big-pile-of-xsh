#!/bin/sh
# Run official specification scripts through xwasm and through WABT's
# spectest-interp: the core scripts of the pinned test suite except its 57 simd_*
# files, the memory64 scripts in the WABT archive, and the pinned memory.wast.
# The proposal scripts of both archives are left out, wide-arithmetic.wast included.
# The expected results are the scripts' own.
# Usage: reference/spec.sh SCRATCH-DIRECTORY ORACLE-DIRECTORY SUITE-DIRECTORY, from
# projects/xwasm with xsh, wast2json and spectest-interp on PATH. ORACLE-DIRECTORY
# is where dev/oracle unpacked WABT (source/) and put the pinned memory.wast;
# SUITE-DIRECTORY is the unpacked WebAssembly/testsuite archive.
set -eu
# The ledger has the scripts in byte order. A Mac's locale sorts them another way.
export LC_ALL=C
out=$1
oracle=$2
core=$3
suite=$2/source/test/old-spec/proposals/memory64
mkdir -p "$out"
convert() {
    mkdir -p "$out/$1"
    if (cd "$out" && wast2json "$1.wast" -o "$1/$1.json" 2> "$1/message"); then
        ran="$ran $1"
    else
        unreadable="$unreadable $1"
    fi
}
ran=
unreadable=
for file in "$suite"/*.wast; do
    name=$(basename "$file" .wast)
    cp "$file" "$out/$name.wast"
    convert "$name"
done
for file in "$core"/*.wast; do
    name=core-$(basename "$file" .wast)
    case "$name" in core-simd_*) continue ;; esac
    cp "$file" "$out/$name.wast"
    convert "$name"
done
cp "$oracle/memory.wast" "$out/memory-pinned.wast"
convert memory-pinned
# Three lines about a table with 64-bit indices keep the main module of this
# script from loading. Make that table 32-bit and run the rest.
sed 's/(table \$t64 i64 funcref/(table $t64 funcref/
s/(call_indirect \$t64 \(.*\)(i64\.const 0))/(call_indirect $t64 \1(i32.const 0))/' \
    "$suite/call_indirect.wast" > "$out/call_indirect-derived.wast"
test "$(diff "$suite/call_indirect.wast" "$out/call_indirect-derived.wast" | grep -c '^<')" -eq 3
convert call_indirect-derived
# WABT has to pass the same commands. It does not count `register`. It accepts some
# modules the core scripts call malformed or invalid, because it enables multiple
# memories and 64-bit memories. The ledger lists each of those lines as disputed.
: > "$out/disputed"
for name in $ran; do
    # Its exit status is the number of commands that did not pass.
    spectest-interp "$out/$name/$name.json" > "$out/$name/wabt" || :
    sed -n 's/^[^ ]*\.wast:\([0-9]*\): expected module to be .*/\1/p' "$out/$name/wabt" > "$out/$name/disputed"
    sed "s/^/$name disputed by WABT: line /" "$out/$name/disputed" >> "$out/disputed"
    echo "$name $(sed -n 's/ tests passed\.$//p' "$out/$name/wabt") $(($(wc -l < "$out/$name/disputed")))"
done > "$out/wabt"
awk '{ split($2, n, "/"); if (n[1] + $3 != n[2] || n[2] == 0) { print "WABT: " $0; exit 1 } }' "$out/wabt"
status=0
(cd "$out" && XSH_MODULE_PATH=$OLDPWD/src xsh "$OLDPWD/reference/spec.xsh" $ran) > "$out/actual" || status=$?
grep '^[^ ]*:[0-9]* ' "$out/actual" || :
test "$status" -eq 0
sed 's/ [0-9]*\// /; s/ [0-9]*$//' "$out/wabt" > "$out/expected-counts"
awk '$1 != "total" && $3 != "register" { n[$1] += $2; if (!($1 in seen)) { seen[$1] = 1; order[++k] = $1 } }
    END { for (i = 1; i <= k; i++) print order[i], n[order[i]] }' "$out/actual" > "$out/actual-counts"
diff "$out/expected-counts" "$out/actual-counts"
cat "$out/disputed" >> "$out/actual"
echo "not readable by wast2json:$unreadable" >> "$out/actual"
# The stored ledger fails the run when a command moves from passed to unsupported.
diff reference/spec.expected "$out/actual"
awk '$1 == "total" { if ($4 == "passed") p += $2; else u += $2 } END { print "spec: " p " commands pass, " u " unsupported, 0 failed" }' "$out/actual"
