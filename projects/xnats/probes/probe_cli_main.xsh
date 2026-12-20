##! Probe: `cli main` runs exactly once; top-level `print ${fn()?}` re-runs.
##
## A plain script whose top level calls a fallible proc and propagates with
## `?` executes its top level twice (the second run observes the first run's
## effects, e.g. a second listener). A `cli main` entry runs exactly once.
## Server and client entry points in this lane therefore use `cli main`.
cli main probe() -> Int {
  0
}
