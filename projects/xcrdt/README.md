# xcrdt

An early Automerge-compatible document library in native XSH. It reads and writes Automerge's binary changes for documents of nested maps, lists and text with the plain value types. It writes a document to a file as its changes, which Automerge loads. It does not read the file that Automerge's own `save` writes, marks or compressed changes, and is not a complete Automerge implementation. PARITY.md says what is compared and what is missing.

## Modules

`replica` holds whole documents. Actors have ids of 1 to 128 bytes, written as lowercase hex.

- `edit` makes one change from any number of edits on one or more objects. An edit names its place by a path of keys and positions. `Put` writes a value or a new empty map, list or text, deletes, or increments a counter. `Insert` puts values and new objects into a list or text. As in Automerge, an edit that changes nothing makes no operation, and writing the value that a place in conflict already shows deletes the other values there. An edit without operations is an error, but changes without operations made elsewhere are accepted.
- `deliver` applies changes in any order, with repeats, and returns those that still lack a dependency. `changes_since` returns the changes that a replica with given heads lacks.
- `save` writes a document as its changes one after another, up to 64 MiB, and `load` reads such a file, whatever the order of its changes.
- `show` returns the document as plain values, for documents of moderate nesting depth (see Limits), `conflicts` the values at one path, and `objects` every object with all its conflicting values.
- `decode` and `encode` convert single changes without a history.
- `validate` checks a state that was built or altered by hand. It applies all its changes again and compares the result, so it also finds a wrong hash and a change whose dependencies do not lead to something it refers to. The other functions trust the state they are given.

`demo/offline.xsh` shows two offline branches of a small plan that exchange changes, converge and are saved.

`wire` holds the number, column and frame encoding that `replica` and `change` share.

The two older modules cover root strings and root lists of strings, with one-byte actors.

`document` holds the merge rules and knows nothing about bytes.

- A register (`Document`) keeps every write. `conflicts` returns the writes that no later write replaced, and `winner` the one with the highest counter, then actor.
- A list (`ListDocument`) keeps every insertion, update and deletion. Siblings that follow the same element are ordered by descending operation id, depth first. `list_elements` returns the visible elements, each with all its conflicting values. `list_values` returns the value Automerge shows for each. `list_order` returns all insertions, those of deleted elements included.
- An update that is concurrent with a deletion keeps its element, because an operation replaces only the values it names.

`change` encodes, decodes and imports changes for `document`.

- `create_list`, `insert_at` and `edit_list` make local list changes. They take a state, an actor, a key and a time in seconds, and return the change bytes with the state after them. The change depends on the state's heads, takes the actor's next sequence number and starts at the operation counter after the highest one in the state, as Automerge does. `edit_list` puts any mix of insertions, updates and deletions in one change. An update to the value an element already shows deletes the values in conflict with it, and makes no operation if there are none.
- `encode_operation` encodes one operation from an explicit record. `encode`, `encode_first` and `encode_overwrite` do so for register writes, where the actor may only replace its own writes.
- `decode` reads one change without looking at any history.
- `import_change` and `import_changes` apply changes whose dependencies are already there. `import_unordered` takes changes in any order, with repeats, and returns those that still lack a dependency.
- `register`, `list`, `list_values` and `heads` read a state.

## What is checked

The record types are exported, so a caller can build a wrong one. Every function that adds to a document or state checks the one it is given first. `change.validate` checks a state alone: its records, sequences, dependencies, heads, registers and lists have to describe the same operations. Every change's dependencies must also lead to the author's previous change and to all operations it refers to. This takes time in proportion to the state and its number of actors, once per call. It cannot show that a change hash is genuine. The read-only functions of `document` do not report errors; they leave out list elements without a valid identity and parent.

Encoding checks counters, actors, dependency order and the age of references. Whether a reference exists in the history is known only at import, which refuses a change when

- its operation counters do not follow those of all its dependencies,
- its dependencies do not cover the author's previous change, the list, or an element or value it names, in a list or a register,
- it forks an actor's sequence, repeats a dependency or reuses an operation id,
- it updates or deletes an element without naming a value it replaces,
- it writes a string to a key that holds a list, or creates a list at a key that holds anything.

Automerge 3.6.0 applies some of these. `reference/list_check.cjs` lists which, and which of them leave a document it cannot reload.

## Limits

`replica`: 65536 operations and 16 MiB per change, 262144 predecessors per change, 1024 dependencies, 256 other actors per change, 65535 actors per document, 4096 UTF-8 bytes per key, 65536 changes per delivery. These return an error: compressed changes and columns, trailing extra bytes, marks, tables, unknown value types, NaN, unsigned integers from 2^63, an update of a list element that names no predecessor, and a local increment that takes a counter out of the range of 64-bit integers. Increments that arrive from elsewhere are added modulo 2^64, as in Automerge, so that every order of arrival gives the same total and no change is refused for it; such a total has the wrong sign. The message of a change is kept and may be as long as the change. Positions in text count Unicode scalars; Automerge's JavaScript library counts UTF-16 units. The time `show` takes grows with the square of the nesting depth: about 0.06 s for 1000 levels, 0.6 s for 4000 and 5 s for 8000 on a busy machine. XSH walks a nested value whenever it is stored in another one. `objects` grows in proportion.

`document` and `change`: one byte per actor. 256 operations, 1024 dependencies, 32 columns and 1 MiB per change. 256 writes per register; 256 insertions and 256 updates and deletions per list; 16 predecessors per operation; 4096 UTF-8 bytes per value or key. 4096 changes per unordered delivery. Operation counters up to 4294967294, the highest one from which Automerge 3.6.0 can still list its changes.

These return an error in `change`: changes without operations, compressed chunks and columns, trailing extra bytes, overlong LEB128, columns, actors or predecessors in a form Automerge would not write itself, messages when encoding, more than one key or list per change, map creation, nested lists, text, counters, marks, map deletions, and any value that is not a string. A message in an imported change is dropped, and so is its time.

## Tests

From this directory, with the pinned tools on `PATH` and `XSH_MODULE_PATH='' XSH_PREPARED_CACHE=off`: `xsht test`, `xsht check .`, `xsht lint .`, `xsht fmt --check .` and `xsh ../../dev/test.xsh`.

`fixtures/changes/` holds changes that Automerge 3.6.0 made. PARITY.md describes the disposable `node_modules` directory; with `NODE_PATH` pointing at it, `node reference/generate.cjs` verifies the fixtures (`--write` regenerates them), and `node reference/encode_check.cjs` compares XSH and Automerge both ways. The latter also runs `reference/list_check.cjs` and `reference/replica_check.cjs`. Both take `[HISTORIES] [SEED]` and can be run alone. `dev/oracle xcrdt` in the repository root does all of it offline once the package is cached.
