#!/bin/sh
# Assemble one shape of the memory workload from projects/xwasm.
# Usage: fixtures/memory_work.sh PAGES COUNT STRIDE OUTPUT.wasm
set -eu
sed "/^;;/d; s/PAGES/$1/g; s/COUNT/$2/g; s/STRIDE/$3/g; s/HALF/$(($1 * 32768))/g" \
    reference/memory_work.wat > "$4.wat"
wat2wasm "$4.wat" -o "$4"
