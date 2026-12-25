# Parity and qualification

**Accepted 2026-12-25 on XSH `93f6b993`; from here on maintained on demand.** Core: the rows below. Local use: `demo/offline.xsh` edits two copies offline, keeps one as a file and merges them. Limits: See [what stays out](#what-stays-out).

Initial denominator: a root map string register with single-byte actors, explicit operation IDs, concurrent writes, predecessor-based overwrites, deterministic visible winner, duplicate delivery and input limits. Whole documents, files of changes and offline exchange were added since.

| Feature | Status | Evidence or gap |
| --- | --- | --- |
| Whole documents (`replica`) | Compared both ways | Changes with many operations over nested maps, lists and text; actors of 1 to 128 bytes; predecessors by several actors; null, booleans, int, uint below 2^63, float64, strings, bytes, timestamps, and counters with increments; changes without operations. See "Document comparison" below. Refused: marks, tables, compressed changes and columns, trailing extra bytes, unknown value types, NaN, uint from 2^63. The document chunk of `A.save` and the sync protocol's messages are not implemented; see "What stays out" |
| Files and offline exchange | Compared both ways | `save` writes the changes of a document one after another, and Automerge's `load` gives the same state and changes for 30 histories. `load` reads the same form made of Automerge's changes in any order. `changes_since` gives what a replica with other heads lacks; `demo/offline.xsh` compares both ends of such an exchange |
| Concurrent writes and deterministic winner | Compared | Local tests cover opposite arrival orders and three-actor counter/actor tie-breaks; Automerge 3.6.0 matched both orders and the visible conflict set |
| Explicit predecessor overwrite | Native; the results are compared through `replica` | Missing, duplicate, self, nonpositive, out-of-range and non-decreasing predecessors rejected; causal branch overwrites, partial overwrite and branch merge covered; visibility not validated |
| Bounds | Native | Entry counts, predecessor counts, value bytes, counters, references and duplicate ids are checked for the document given and for what is added; change import also caps chunk bytes, operations, dependencies and columns; `change.validate` checks that all parts of a state agree and that the dependencies of every change lead to all it refers to. Tests build 34 wrong states and 26 wrong list edits or documents by hand |
| Reference-generated changes and state | Bounded native subset | 19 actual release 3.6.0 `getChanges` fixtures cover single root scalar string writes, competing branches, a resolved three-actor change, a multi-operation change, an empty string value, four concurrent changes whose `x` and `y` conflicts stay in independent per-key registers, a root list creation, two concurrent actor insert changes into that list (multi-op actor 05 and actor 06), an actor 07 insertion after an existing element, two concurrent changes that update and delete elements, and a change that mixes updates, insertions and a deletion; `generate.cjs` and `check.cjs` verify both list merge orders and replay against release 3.6.0, native tests consume the fixture bytes, while pinned tip and official fixtures remain open |
| Automerge binary change import | Bounded native subset | Uncompressed change chunks with root map scalar string puts (one property key per change), root map list creation (no predecessors), or scalar string insertions, updates and deletions in one existing root list and single-byte actors decode through real header/checksum and column decoders into keyed map import state with independent per-key registers and list sequences plus a list-object-to-key map; full dependency hashes and actor sequence continuity are verified, duplicate replay is idempotent and actor-sequence forks are rejected; list siblings and descendants converge to deterministic order across arrival/merge orders and replay; overlong signed/unsigned LEB, non-empty `extra_bytes`, malformed encodings, unsupported actions, value types, insertions with predecessors, edits without them, unknown list objects, elements and predecessors are rejected; compressed chunks, map/text/counter/mark objects, map deletions and nested objects remain unsupported |
| Automerge binary change encoding | Bounded native subset | `change.encode`, `change.encode_first` and `change.encode_overwrite` encode single-byte-actor uncompressed root map scalar string changes with one property key, contiguous counters, same-actor sorted predecessors, empty message and lowercase hex dependencies (at least one dependency after sequence 1). Encoding shares the chunk digest helper with decoding, rejects out-of-subset actors, counters, keys, values, predecessors, dependencies and 1 MiB overflow, and validates every output through `decode`; native tests match actual Automerge 3.6.0 fixture bytes for first writes, empty strings, concurrent actors, overwrites and a multi-write change; `reference/encode_probe.xsh` and `reference/encode_check.cjs` independently compare six XSH-encoded first/overwrite pairs (including UTF-8, actor `ff`, empty overwrite and negative timestamp) byte-for-byte with equivalent Automerge changes and import them with `loadIncremental`; map creation export, other object/value forms, other actors, messages and compressed columns remain unsupported |
| List export: creation, insertion, update, deletion | Bounded native subset | `change.create_list`, `change.insert_at` and `change.edit_list` derive dependencies, sequence, counters and predecessors from the state; `change.encode_operation` takes explicit records. `reference/list_check.cjs` compares them with release 3.6.0 as described below. Changes match byte for byte. Creation on a key that already holds something, and changes that touch two lists or a list and a register, are refused |
| Map/list documents and bidirectional change import | Bounded native subset | One-way bounded root list creation and concurrent scalar string insertions are imported alongside keyed root map scalar string registers; bounded single-actor root map scalar string change export covers first writes and overwrites; root list edits go both ways, conflict sets included; `replica` covers map creation, nested objects, register writes by several actors and the other value types |
| Performance and resource measurement | Measured | `replica`: see "Cost of edits" below. `change`: One unpaired smoke run on a shared 4-core Linux x86_64 VM, release fefd5975: 256 appends in one change took 29 ms to make and 15 ms to import; as 256 single changes, 5.4 s to make (each edit checks the whole state) and 1.1 s to import; peak RSS 36 MB for each. No paired baseline and no allocation profile |
| Producer feedback | Done | `docs/feedback-index.md` in the repository root |

The pinned upstream source is inventoried in `reference.lock.json`; a source hash is not an executable oracle. No full Automerge compatibility or upstream performance claim is made.

For the independent register probe, verify the sample_oracle tarball
against the lock integrity value and unpack it under a disposable
node_modules/@automerge/automerge with one leading component stripped.
Use NODE_PATH pointing at that node_modules directory and run
`node reference/check.cjs` offline. Release 3.6.0 chose actor 02 for
concurrent counter-1 writes in both orders and retained both values.
A causal overwrite removed the conflict. The release is a secondary
reference, separate from the source tip.

The probe also checks multi-actor causal branch overwrites in both
merge orders, overwriting one branch while retaining the other, three
concurrent actors, actor 03 resolving both branches, a higher-counter
lower-actor win and root list creation with concurrent scalar string
insertions plus duplicate-change replay. Those cases use immutable scalar
strings so each write is one operation and counters align with the native
model. Release 3.6.0 matched them, including list order `[a2, b1, a1]`
in both merge orders and stable heads/order after replay, and kept
conflicts and heads stable after replaying a duplicate branch change.
Invalid causal histories remain a native `apply` boundary because
Automerge's public API constructs valid changes; no malformed-change
oracle is claimed.

`fixtures/changes/` holds binary change chunks generated by the locked
release 3.6.0 `getChanges` with a fixed clock. Run with the same NODE_PATH
from this directory:

```sh
node reference/generate.cjs --write
node reference/generate.cjs
node reference/encode_check.cjs
```

The generator also makes `everything`, one change with every kind of value
and object, and the four changes of `demo/offline.xsh` (`plan_*`), whose
edits are in `reference/plan.cjs`. It writes or verifies single_first, single_second,
branch_left, branch_right, resolved, multi, blank, text, four
concurrent map fixtures (`x`-left, `x`-right, `y`-left, `y`-right) and
seven list fixtures (`list_create`, `list_left`, `list_right`,
`list_after`, `list_update`, `list_delete`, `list_mixed`), checking the release version, branch conflict semantics,
separate `x`/`y` conflicts, both list merge orders, list replay, the
after-element insertion and that `blank.bin` forks actor 01 sequence 1
relative to `single_first.bin` while regenerating exact bytes. Native
`change.decode`, `change.empty`, `change.import_change`,
`change.import_changes`, `change.register`, `change.list`,
`change.list_values`, `change.encode`, `change.encode_first` and
`change.encode_overwrite` consume those actual bytes. The encoding
reference invokes `xsh reference/encode_probe.xsh chain` from this
directory, compares first and overwrite bytes with equivalent Automerge
3.6.0 changes (including the fixture pairs), and imports the XSH bytes
with `loadIncremental`. The keyed import state
retains independent per-key scalar registers and list sequences plus a
list-object-to-key mapping, verifies actor sequence continuity with the
previous actor change reachable from dependencies, verifies full 32-byte
dependency hashes (so `[blank.bin, branch_left.bin]` fails missing
dependency despite matching actor/counter), accepts duplicate hash replay
and rejects forks of an actor sequence. List import verifies the list
object was created, orders concurrent siblings by descending operation id
(counter, then actor), depth-first, rejects missing element parents and
keeps list and scalar keys separate. Malformed chunks reject bad magic,
chunk type, declared length, checksum, truncated or overflowing columns,
overlong signed and unsigned LEB, compressed columns, invalid actor
framing, invalid UTF-8, non-empty `extra_bytes`, unsupported value types,
unsupported actions, insertions with predecessors, unknown list objects and missing
list parents. Tests re-sign structurally mutated bodies with a valid
SHA-256 checksum so LEB and column decoding paths are exercised.
Limitations: one property key or list per change, list creation only at
an unused root key, and only strings as values. Register export covers
one actor that replaces its own writes. README.md lists what returns an
error.

## List comparison

`reference/list_check.cjs [HISTORIES] [SEED]` makes 40 histories by
default from a fixed seed. Each has 2 to 4 replicas with random actors
and one or two lists. A replica either makes a change of one to four
insertions, updates and deletions, or receives a random part of all
changes in shuffled order, some of them twice. Half of the histories keep
to the first elements, so that replicas change the same element at once.
At the end every replica receives everything. The script then checks that

- XSH, given the same edits and deliveries, makes the same bytes for every
  change, and after every step holds the same heads, element order,
  operation ids and conflict sets, and the same number of changes that
  wait for a dependency;
- Automerge reaches the same state from the XSH bytes, with
  `loadIncremental` one at a time and with `applyChanges` at once, both
  shuffled with repeats;
- XSH reaches the same state from Automerge's bytes, one at a time,
  shuffled with repeats;
- 24 updates of an element with two or three conflicting values make the same
  bytes and state, 12 of them to the value it already shows, which Automerge
  turns into a deletion of the others;
- both sides treat 22 crafted list changes as the script's table says. It
  records where Automerge applies what XSH refuses, and whether Automerge
  can then reload its own document. XSH takes one that Automerge cannot
  reload: the highest operation counter, which makes it run out of memory;
- both sides treat 34 small histories as a second table says: register
  writes with various predecessors, and changes whose columns, other
  actors or predecessors are not written as Automerge would. XSH gives
  the same answer for all 790 orders in which these can arrive;
- of 4500 damaged changes with the checksum made right again, Automerge
  takes each one that XSH takes, shows the same result, and still does
  after a save and a reload. In 1500 list changes one to three bytes are
  replaced. In 1500 list and 1500 register changes, column bytes are
  inserted, deleted or replaced, runs split, or other actors changed. With
  the default seed XSH takes 99, 128 and 95 of them.

These differences are deliberate. Automerge applies a register write that
names a predecessor its dependencies do not cover if that write is already
there, and panics if it is not; XSH refuses it either way. Automerge also
applies most unusual spellings, such as a single value written as a run of
one, an empty column, or a column of nulls, but it writes the
usual form when it saves, so the document it saved no longer loads. XSH
refuses them when it decodes the change.

Change bytes are comparable because both sides sort dependencies and
other actors, chain values that are inserted together, and use the same
run-length encoding. Documents saved with `A.save` are not read.

## Document comparison

`reference/replica_check.cjs [HISTORIES] [SEED]` makes 30 histories by
default from a fixed seed. Each has 2 to 4 replicas, most with 16-byte
actors, some of which share their first bytes. A replica makes a change of
up to twelve edits anywhere in the document, or receives a random part of
all changes in shuffled order with repeats. Automerge's core makes the same
edits. The script checks that

- XSH makes the same bytes for every change, and after every step holds the
  same heads and the same objects, each with all conflicting values and
  their operation ids; `show` gives the same plain document, and `validate`
  accepts the state. The plain document is that of a reloaded Automerge
  document, because the JavaScript object of an edited one can miss an
  increment that the document holds;
- Automerge reaches the same state from the XSH bytes, also after a save and
  a reload;
- XSH reaches the same state from Automerge's bytes, and writes each change
  again unchanged from what it decoded;
- XSH reads a file of each history's changes in shuffled order, and Automerge loads
  the file that XSH writes, to the same state and the same changes;
- 536 writes to places in conflict make the same bytes and state: eleven
  values of nine types over each other, with one or two losing values, in a map and
  a list, also with an increment or a second write in the same change. 58 write
  the value shown, which is a deletion of the other values. Type and value
  have to be equal; a counter compares with its increments, and -0.0 equals 0.0;
- increments whose sum leaves 64 bits give Automerge's total after every step
  of all 24 orders;
- three changes without operations among six are accepted in all 120 orders of
  the first five, and an edit on top of them has the same bytes;
- both sides treat 38 crafted changes as the script's table says;
- of 3000 damaged changes with the checksum made right again, Automerge
  takes each one that XSH takes, shows the same result, and still does after
  a reload. With the default seed XSH takes 114 of 1500 with replaced bytes
  and 108 of 1500 with damaged columns;
- `demo/offline.xsh` prints the documents, heads and conflicts that
  Automerge has for the same edits.

XSH refuses some changes that Automerge applies and can reload: a
predecessor that the dependencies do not cover, an increment of a value that
is no counter, an increment as a predecessor, an update of an element without
a predecessor, an element in a map, a repeated dependency, a mark, NaN and an unsigned value from 2^63. It
also refuses what exceeds the limits in README.md, such as a key of more than
4096 bytes, an actor of more than 128 bytes, or more than 65536 operations in
one change. A document that contains one of them cannot be read here.

A negative control: ordering operations with equal counters by the order in
which actors were first seen, instead of by actor id, fails the comparison
in the first five histories.

## What stays out

- **The document chunk of `A.save` and compressed changes.** Their columns are raw
  DEFLATE, which XSH only inflates from one file into another and without a limit on the
  result ([FB-63](../../docs/feedback-index.md)). Reading one from another party needs a limit.
- **Automerge's sync messages.** The roadmap asks for incremental exchange, which
  `heads` and `changes_since` give. The Bloom filter protocol saves a round trip; no
  program here needs it.
- **Marks, tables, tree sequences and the wider Loro surface.** The roadmap excludes the last
  two and any general CRDT framework. A mark is refused by name.

## Cost of edits

`fixtures/edits.xsh MODE COUNT` edits one list at scattered places. Release
fefd5975, Linux x86_64, instructions counted by callgrind, start-up
subtracted. Times are user time on a shared, busy machine.

| Work | 250 edits | 1000 edits | 4000 edits |
| --- | ---: | ---: | ---: |
| One change with all edits, per edit | 2.5 M | 2.6 M | 2.9 M (2.0 s in all) |
| One change per edit, per edit | 15.6 M | 21.9 M | not counted (34 s in all) |
| Delivery of all those changes in one call, per change | not counted | 8.8 M | 8.9 M (3.6 s in all) |

10,000 edits, the workload the roadmap asks for, on Threadripper with XSH 93f6b993: 3.1 s of user time
and 67 MB in one change, and 90 s and 81 MB for one change per edit with their delivery to a
second replica.

The first and the last grow in proportion to the edits. One change per edit
is quadratic: XSH walks every entry of a state whenever a function returns
it or it is assigned to a variable, about 43 instructions for each entry of
a plain map. Only a runtime change can remove that. The store into a shared
map, which copies it, is kept small by splitting the maps by operation
counter.
