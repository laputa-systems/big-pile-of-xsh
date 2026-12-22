#!/bin/sh
# Compare hierarchy, grid, distance, coverage and boundary results and the example with a
# built H3 library.
# Usage: reference/topology.sh H3_BUILD_DIR WORK_DIR, both absolute, from the lane directory.
# WORK_DIR must be empty or new. CC picks the compiler and defaults to cc. On Linux use
# musl-gcc, which matches the libm of the XSH release.
set -eu
[ "$#" -eq 2 ] || { echo 'usage: reference/topology.sh H3_BUILD_DIR WORK_DIR' >&2; exit 2; }
h3=$1
out=$2
mkdir -p "$out"
static=
if [ "$(uname -s)" = Linux ]; then static=-static; fi
compile() {
    "${CC:-cc}" $static -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O3 -I"$h3/src/h3lib/include" \
        "reference/$1.c" "$h3/lib/libh3.a" -lm -o "$out/$1"
}
for name in hierarchy grid distance coverage; do
    compile "$name"
    "$out/$name" generate > "$out/$name.queries"
    test -s "$out/$name.queries"
    "$out/$name" < "$out/$name.queries" > "$out/$name.expected"
    xsh "reference/$name.xsh" check "$out/$name.queries" > "$out/$name.actual"
    cmp "$out/$name.expected" "$out/$name.actual"
    echo "$name: $(wc -l < "$out/$name.actual") rows identical to H3"
done

compile aggregate
"$out/aggregate" generate 20000 > "$out/points"
for levels in '9 5' '15 0' '4 4' '0 0'; do
    # shellcheck disable=SC2086 # Two arguments.
    "$out/aggregate" $levels < "$out/points" > "$out/aggregate.expected"
    # shellcheck disable=SC2086
    xsh examples/aggregate.xsh count "$out/points" $levels > "$out/aggregate.actual"
    cmp "$out/aggregate.expected" "$out/aggregate.actual"
    echo "aggregate at $levels: $(wc -l < "$out/aggregate.actual") rows identical to H3"
done

compile boundary
"$out/boundary" generate > "$out/boundary.queries"
xsh reference/boundary.xsh check "$out/boundary.queries" > "$out/boundary.actual"
"$out/boundary" "$out/boundary.queries" < "$out/boundary.actual"
