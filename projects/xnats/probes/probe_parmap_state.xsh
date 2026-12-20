##! Probe: par-map workers cannot share mutable state.
##
## A captured var write inside a par-map callback is a compile error
## (check.par-map-captured-write). Each worker runs on its own copy. A broker
## that wants parallel connection handling therefore cannot keep a shared
## subscription registry in a mutable var; it needs either a single-threaded
## poll loop or a different sharing primitive (none exists at this pin).
cli main probe() -> Int {
  let xs = [1, 2, 3] |> par-map(jobs: 2) { |x| x * 2 } |> collect()
  if xs.len() == 3 { 0 } else { 1 }
}
