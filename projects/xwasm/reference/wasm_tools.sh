#!/bin/sh
# Compare xwasm with wasm-tools: its verdicts on the modules that malformed.sh wrote, and what
# it reads in modules that xwasm encoded again. Only the features xwasm has are enabled.
# Run from projects/xwasm with xsh and wasm-tools on PATH.
# Usage: reference/wasm_tools.sh SCRATCH-DIRECTORY
set -eu
malformed=$1/malformed
out=$1/wasm-tools
mkdir -p "$out/named" "$out/copies" "$out/raw"
features=wasm1,sign-extension,saturating-float-to-int,multi-value,bulk-memory
while read -r _ name _; do
    if wasm-tools validate --features="$features" "$malformed/$name.wasm" 2> "$out/message"; then
        echo "$name accepted"
    else
        test "$?" -eq 1 || { cat "$out/message" >&2; exit 1; }
        echo "$name rejected"
    fi
done < reference/malformed.txt > "$out/verdicts"
# Without 64-bit memories wasm-tools reads offsets and limits as 32-bit numbers, and without
# multiple memories it wants the byte 0 for a memory. It counts parameters as locals, needs all
# reference types for element expressions, and has no limit for the locals of a module.
cat > "$out/differences" <<'END'
< element-expressions-active accepted
< element-expressions-declarative accepted
< element-expressions-named-table accepted
< element-expressions-passive-null accepted
< limits-min-six-bytes accepted
< locals-50000-and-a-parameter accepted
< memory-size-padded-index accepted
< module-locals-1050000 rejected
< offset-six-bytes accepted
< offset-ten-bytes accepted
END
diff "$malformed/actual" "$out/verdicts" > "$out/changes" || test "$?" -eq 1
sed -n '/^</p' "$out/changes" > "$out/unsorted"
LC_ALL=C sort "$out/unsorted" > "$out/found"
diff "$out/differences" "$out/found"
rows=$(wc -l < "$out/verdicts")
echo "wasm-tools: $((rows - 10)) verdicts match, 10 differ for the reasons listed"

# wasm-tools writes names and producers as custom sections. xwasm gives back the same bytes.
for name in calls state bulk blocks choose integers words float_bits; do
    wasm-tools parse "reference/$name.wat" -o "$out/parsed.wasm"
    wasm-tools metadata add "$out/parsed.wasm" --name "$name" --language XSH=1 -o "$out/named/$name.wasm"
done
XSH_MODULE_PATH=$PWD/src xsh reference/reencode.xsh "$out/copies" "$out"/named/*.wasm
set -- "$out"/named/*.wasm
for module in "$@"; do cmp "$module" "$out/copies/${module##*/}"; done
echo "wasm-tools: $# modules with custom sections come back byte for byte"

# Raw modules may spell numbers in longer forms, so their copies are compared as text.
XSH_MODULE_PATH=$PWD/src xsh reference/reencode.xsh "$out/raw" "$malformed"/*.wasm fixtures/*.wasm
set -- "$out"/raw/*.wasm
for module in "$@"; do
    name=${module##*/}
    original=$malformed/$name
    test -f "$original" || original=fixtures/$name
    # xwasm writes a segment that names table 0 in the short form that leaves it out.
    wasm-tools print "$original" > "$out/printed.wat"
    sed 's/^\(  (elem (;[0-9]*;) \)(table 0) /\1/' "$out/printed.wat" > "$out/original.wat"
    wasm-tools print "$module" > "$out/copy.wat"
    cmp "$out/original.wat" "$out/copy.wat"
done
echo "wasm-tools: $# copies of raw modules and fixtures read the same"
