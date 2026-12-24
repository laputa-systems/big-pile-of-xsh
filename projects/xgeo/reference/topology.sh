#!/bin/sh
# Compare hierarchy, grid, distance, coverage and boundary results and the example with a
# built H3 library.
# Usage: reference/topology.sh H3_BUILD_DIR WORK_DIR, both absolute, from the lane directory.
# WORK_DIR must be empty or new. JOBS native processes run at a time, 4 by default. CC picks the compiler and defaults to cc. On Linux use
# musl-gcc, which matches the libm of the XSH release.
set -eu
[ "$#" -eq 2 ] || { echo 'usage: reference/topology.sh H3_BUILD_DIR WORK_DIR' >&2; exit 2; }
h3=$1
out=$2
mkdir -p "$out"
static=
if [ "$(uname -s)" = Linux ]; then static=-static; fi
compile() {
    "${CC:-cc}" $static -std=c11 -ffp-contract=off -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O3 -I"$h3/src/h3lib/include" \
        "reference/$1.c" "$h3/lib/libh3.a" -lm -o "$out/$1"
}
# Print a line with the seconds since the last one.
since=$(date +%s)
finish() {
    now=$(date +%s)
    echo "$1, $((now - since)) s"
    since=$now
}
# Answer every query with reference/NAME.xsh. JOBS processes work through 32 pieces of the file,
# and their output is joined in the order of the queries.
answer() {
    awk -v total="$(wc -l < "$out/$1.queries")" -v piece="$out/$1.piece." \
        '{ print > sprintf("%s%02d", piece, int((NR - 1) * 32 / total)) }' "$out/$1.queries"
    # shellcheck disable=SC2016 # Expanded by the inner shell.
    printf '%s\n' "$out/$1.piece".[0-9][0-9] |
        xargs -P "${JOBS:-4}" -I{} sh -c 'xsh "$1" check "$2" > "$2.actual"' sh "reference/$1.xsh" {}
    cat "$out/$1.piece".[0-9][0-9].actual > "$out/$1.actual"
}
for name in hierarchy grid distance coverage; do
    compile "$name"
    "$out/$name" generate > "$out/$name.queries"
    if [ "$name" = distance ]; then "$out/distance" search 250000 >> "$out/distance.queries"; fi
    test -s "$out/$name.queries"
    "$out/$name" < "$out/$name.queries" > "$out/$name.expected"
    answer "$name"
    cmp "$out/$name.expected" "$out/$name.actual" || {
        # Show the first queries that differ and both answers.
        paste -d '\n' "$out/$name.queries" "$out/$name.expected" "$out/$name.actual" |
            awk 'NR % 3 == 1 { q = $0 } NR % 3 == 2 { e = $0 }
                NR % 3 == 0 && $0 "" != e "" { print substr(q, 1, 1500); print "H3:  " substr(e, 1, 1500); print "XSH: " substr($0, 1, 1500); if (++n == 5) exit }'
        exit 1
    }
    finish "$name: $(wc -l < "$out/$name.actual") rows identical to H3"
done

compile aggregate
"$out/aggregate" generate 20000 > "$out/points"
pids=
for levels in 9-5 15-0 4-4 0-0; do
    "$out/aggregate" "${levels%-*}" "${levels#*-}" < "$out/points" > "$out/aggregate.$levels.expected"
    xsh examples/aggregate.xsh count "$out/points" "${levels%-*}" "${levels#*-}" > "$out/aggregate.$levels.actual" &
    pids="$pids $!"
done
for pid in $pids; do wait "$pid"; done
for levels in 9-5 15-0 4-4 0-0; do
    cmp "$out/aggregate.$levels.expected" "$out/aggregate.$levels.actual"
    echo "aggregate at $levels: $(wc -l < "$out/aggregate.$levels.actual") rows identical to H3"
done
finish "aggregate: finished"

compile boundary
"$out/boundary" generate > "$out/boundary.queries"
answer boundary
"$out/boundary" "$out/boundary.queries" < "$out/boundary.actual"
finish "boundary: finished"
