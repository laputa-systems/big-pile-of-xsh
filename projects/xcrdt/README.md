# xcrdt

A preliminary native XSH single-register experiment for the Automerge document lane. It retains concurrent string writes, selects the largest counter and then single-byte actor ID, and removes writes named by a subsequent write's predecessors. Use `empty` and `apply` to construct documents; the exported record types do not prevent callers from constructing invalid documents directly.

The experiment permits at most 256 writes, 16 predecessors per write and 4096 UTF-8 bytes per value. It rejects absent predecessors; deliver dependencies first and retry. It does not establish causal histories, verify that predecessors were visible to their writer, encode changes or provide an Automerge document API. Conflict enumeration follows insertion order, so compare sets rather than list order. Tests cover causal branch overwrites, conflict resolution, replay and rejected invalid causal histories. A release-level comparison covers two merge orders, causal overwrite, multi-actor branch overwrites, conflict resolution and replay. See PARITY.md.

Run from this directory with the pinned tools and `XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off`: `xsht check .`, `xsht lint .`, `xsht fmt --check .`, and `xsh ../../dev/test.xsh`.
