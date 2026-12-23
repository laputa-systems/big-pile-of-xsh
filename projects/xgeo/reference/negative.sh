#!/bin/sh
# Show that the comparisons in reference/topology.sh can fail. Each change below goes into a copy
# of the lane, which then answers a sample of the queries: every 17th pair of cells or every
# 11th set and polygon. It prints how many rows differ from H3 and fails when none do, or when
# the unchanged code differs.
# Usage: reference/negative.sh WORK_DIR, the directory a run of reference/topology.sh filled,
# from the lane directory.
set -eu
[ "$#" -eq 1 ] || { echo 'usage: reference/negative.sh WORK_DIR' >&2; exit 2; }
out=$1
copy=$out/negative
mkdir "$copy"
cp -R src reference xsht-config.ini "$copy"
sample() {
    awk -v step="$2" 'NR % step == 1' "$out/$1.queries" > "$copy/$1.queries"
    awk -v step="$2" 'NR % step == 1' "$out/$1.expected" > "$copy/$1.expected"
}
# Print how many sampled rows of comparison $1 differ.
differing() {
    (cd "$copy" && xsh "reference/$1.xsh" check "$copy/$1.queries") > "$copy/$1.actual"
    test "$(wc -l < "$copy/$1.actual")" -eq "$(wc -l < "$copy/$1.expected")"
    paste -d '\n' "$copy/$1.expected" "$copy/$1.actual" |
        awk 'NR % 2 { expected = $0; next } $0 != expected { n++ } END { print n + 0 }'
}
# Arguments: comparison, source file, sed script, what it changes.
change() {
    cp "src/$2" "$copy/src/$2"
    sed "$3" "src/$2" > "$copy/src/$2"
    if cmp -s "src/$2" "$copy/src/$2"; then echo "Nothing to change in $2: $4" >&2; exit 1; fi
    n=$(differing "$1")
    cp "src/$2" "$copy/src/$2"
    echo "$1: $n of $(wc -l < "$copy/$1.expected") rows differ after $4"
    test "$n" -gt 0
}
sample distance 17
sample coverage 11
test "$(differing distance)" -eq 0
test "$(differing coverage)" -eq 0
change distance distance.xsh '21s/5, 5,/5, 0,/' 'turning one 5 to 0 in the table of pentagon turns'
change coverage compact.xsh 's/siblings = 6$/siblings = 7/' 'giving a pentagon seven children'
change coverage polygon.xsh 's/^const CHILD_SCALE = 1.4$/const CHILD_SCALE = 1.0/' 'not stretching a cell box'
change coverage polygon.xsh 's/^const DOUBLE_EPSILON = .*/const DOUBLE_EPSILON = 0.0/' 'not stepping off a vertex'
change coverage polygon.xsh 's/ or reaches_both_meridians(vertices)$//' 'accepting loops over both meridians'
