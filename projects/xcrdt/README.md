# xcrdt

An early Automerge-compatible document library in native XSH. It covers a small part of Automerge: string registers at the root of a map, and lists of strings at the root of a map. It reads and writes the binary change format for that part. It is not a complete Automerge implementation; see PARITY.md for what is compared and what is missing.

## Modules

`document` holds the merge rules and knows nothing about bytes.

- A register (`Document`) keeps every write. `conflicts` returns the writes that no later write replaced, and `winner` the one with the highest counter, then actor.
- A list (`ListDocument`) keeps every insertion, update and deletion. Siblings that follow the same element are ordered by descending operation id, depth first. `list_elements` returns the visible elements, each with all its conflicting values. `list_values` returns the value Automerge shows for each. `list_order` returns all insertions, those of deleted elements included.
- An update that is concurrent with a deletion keeps its element, because an operation replaces only the values it names.

`change` encodes, decodes and imports changes.

- `create_list`, `insert_at` and `edit_list` make local list changes. They take a state, an actor, a key and a time in seconds, and return the change bytes with the state after them. The change depends on the state's heads, takes the actor's next sequence number and starts at the operation counter after the highest one in the state, as Automerge does. `edit_list` puts any mix of insertions, updates and deletions in one change. An update to the value an element already has, without conflicts, makes no operation.
- `encode_operation` encodes one operation from an explicit record. `encode`, `encode_first` and `encode_overwrite` do so for register writes, where the actor may only replace its own writes.
- `decode` reads one change without looking at any history.
- `import_change` and `import_changes` apply changes whose dependencies are already there. `import_unordered` takes changes in any order, with repeats, and returns those that still lack a dependency.
- `register`, `list`, `list_values` and `heads` read a state.

## What is checked

The record types are exported, so a caller can build a wrong one. Every function that adds to a document or state checks the one it is given first. `change.validate` checks a state alone: its records, sequences, dependencies, heads, registers and lists have to describe the same operations. This takes time in proportion to the state, once per call. It cannot show that a change hash is genuine. The read-only functions of `document` do not report errors; they leave out list elements without a valid identity and parent.

Encoding checks counters, actors, dependency order and the age of references. Whether a reference exists in the history is known only at import, which refuses a change when

- its operation counters do not follow those of all its dependencies,
- its dependencies do not cover the author's previous change, the list, or an element or value it names, in a list or a register,
- it forks an actor's sequence, repeats a dependency or reuses an operation id,
- it updates or deletes an element without naming a value it replaces,
- it writes a string to a key that holds a list, or creates a list at a key that holds anything.

Automerge 3.6.0 applies some of these. `reference/list_check.cjs` lists which, and which of them leave a document it cannot reload.

## Limits

One byte per actor. 256 operations, 1024 dependencies, 32 columns and 1 MiB per change. 256 writes per register; 256 insertions and 256 updates and deletions per list; 16 predecessors per operation; 4096 UTF-8 bytes per value or key. 4096 changes per unordered delivery. Operation counters up to 4294967294, the highest one from which Automerge 3.6.0 can still list its changes.

These return an error: compressed chunks and columns, trailing extra bytes, overlong LEB128, columns, actors or predecessors in a form Automerge would not write itself, messages when encoding, more than one key or list per change, map creation, nested lists, text, counters, marks, map deletions, and any value that is not a string. A message in an imported change is dropped, and so is its time.

## Tests

From this directory, with the pinned tools on `PATH` and `XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off`: `xsht test`, `xsht check .`, `xsht lint .`, `xsht fmt --check .` and `xsh ../../dev/test.xsh`.

`fixtures/changes/` holds changes that Automerge 3.6.0 made. PARITY.md describes the disposable `node_modules` directory; with `NODE_PATH` pointing at it, `node reference/generate.cjs` verifies the fixtures (`--write` regenerates them), and `node reference/encode_check.cjs` compares XSH and Automerge both ways. The latter also runs `reference/list_check.cjs [HISTORIES] [SEED]`, which can be run alone. `dev/oracle xcrdt` in the repository root does all of it offline once the package is cached.
