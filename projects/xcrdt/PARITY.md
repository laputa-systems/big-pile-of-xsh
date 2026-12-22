# Parity and qualification

Initial denominator: a root map string register with single-byte actors, explicit operation IDs, concurrent writes, predecessor-based overwrites, deterministic visible winner, duplicate delivery and input limits. All entries are preliminary and need independent comparison with the pinned reference.

| Feature | Status | Evidence or gap |
| --- | --- | --- |
| Concurrent writes and deterministic winner | Native experiment | Local tests cover opposite arrival orders and three-actor counter/actor tie-breaks; Automerge 3.6.0 matched both orders and the visible conflict set |
| Explicit predecessor overwrite | Native experiment | Missing, duplicate, self, nonpositive, out-of-range and non-decreasing predecessors rejected; causal branch overwrites, partial overwrite and branch merge covered; visibility not validated |
| Bounds | Partial | Write count, predecessor count and value bytes checked through `apply`; list count, parent validity and value bytes checked through `list_apply`; change import caps chunk bytes, operations, dependencies and columns; records that a caller built are checked by every function that adds to or edits them; the read-only functions leave out list elements without a valid identity and parent |
| Reference-generated changes and state | Bounded native subset | 16 actual release 3.6.0 `getChanges` fixtures cover single root scalar string writes, competing branches, a resolved three-actor change, a multi-operation change, an empty string value, four concurrent changes whose `x` and `y` conflicts stay in independent per-key registers, a root list creation, two concurrent actor insert changes into that list (multi-op actor 05 and actor 06), and an actor 07 insertion after an existing element; `generate.cjs` and `check.cjs` verify both list merge orders and replay against release 3.6.0, native tests consume the fixture bytes, while pinned tip and official fixtures remain open |
| Automerge binary change import | Bounded native subset | Uncompressed change chunks with root map scalar string puts (one property key per change), root map list creation (no predecessors), or scalar string insertions into one existing root list (head or existing element key, empty predecessors) and single-byte actors decode through real header/checksum and column decoders into keyed map import state with independent per-key registers and list sequences plus a list-object-to-key map; full dependency hashes and actor sequence continuity are verified, duplicate replay is idempotent and actor-sequence forks are rejected; list siblings and descendants converge to deterministic order across arrival/merge orders and replay; overlong signed/unsigned LEB, non-empty `extra_bytes`, malformed encodings, unsupported actions, value types, list predecessors, unknown list objects and missing list parents are rejected; compressed chunks, map/text/counter/mark objects, list updates/deletes and nested objects remain unsupported |
| Automerge binary change encoding | Bounded native subset | `change.encode`, `change.encode_first` and `change.encode_overwrite` encode single-byte-actor uncompressed root map scalar string changes with one property key, contiguous counters, same-actor sorted predecessors, empty message and lowercase hex dependencies (at least one dependency after sequence 1). Encoding shares the chunk digest helper with decoding, rejects out-of-subset actors, counters, keys, values, predecessors, dependencies and 1 MiB overflow, and validates every output through `decode`; native tests match actual Automerge 3.6.0 fixture bytes for first writes, empty strings, concurrent actors, overwrites and a multi-write change; `reference/encode_probe.xsh` and `reference/encode_check.cjs` independently compare six XSH-encoded first/overwrite pairs (including UTF-8, actor `ff`, empty overwrite and negative timestamp) byte-for-byte with equivalent Automerge changes and import them with `loadIncremental`; map creation export, other object/value forms, other actors, messages and compressed columns remain unsupported |
| List creation and insertion export | Bounded native subset | `change.create_list` and `change.insert_at` derive dependencies, sequence and counters from the state; `change.encode_operation` takes explicit records. `reference/list_check.cjs` replays 40 seeded random histories (2 to 4 replicas, 1 or 2 lists, branches, partial, shuffled and repeated delivery) in both implementations. Every change matches byte for byte and every replica has the same elements, operation ids and heads after every step. Automerge then loads the XSH bytes with `loadIncremental` and `applyChanges` in shuffled order with repeats, and XSH imports Automerge's bytes the same way. Fifteen crafted changes compare refusals. Creation on a key that already holds something is refused |
| Map/list documents and bidirectional change import | Bounded native subset | One-way bounded root list creation and concurrent scalar string insertions are imported alongside keyed root map scalar string registers; bounded single-actor root map scalar string change export covers first writes and overwrites; list creation and insertion are exported; required C1 work still lacks map creation, list updates/deletes and full conflict normalization |
| Performance and resource measurement | Open | No paired baseline, no measured allocation or RSS |
| XSH API inventory and producer feedback | Open | No comprehensive `xsht api` inventory or verified producer finding |

C0 and C1 are not accepted. The pinned upstream source is inventoried in `reference.lock.json`; a source hash is not an executable oracle. No full Automerge compatibility or upstream performance claim is made.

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

The generator writes or verifies single_first, single_second,
branch_left, branch_right, resolved, multi, blank, text, four
concurrent map fixtures (`x`-left, `x`-right, `y`-left, `y`-right) and
four list fixtures (`list_create`, `list_left`, `list_right`,
`list_after`), checking the release version, branch conflict semantics,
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
unsupported actions, list predecessors, unknown list objects and missing
list parents. Tests re-sign structurally mutated bodies with a valid
SHA-256 checksum so LEB and column decoding paths are exercised.
Limitations: one property key per root map change, list creation only
without predecessors, list insertions only scalar strings at the head or
after an existing element, encoding only single-actor scalar string
writes to one root key, root list creation and string insertions (no
other objects, messages or compressed columns), and unsupported chunks, objects,
map creation, text, counters, marks, list updates/deletes and
`extra_bytes` return an error or remain unimplemented.
