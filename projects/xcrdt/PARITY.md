# Parity and qualification

Initial denominator: a root map string register with single-byte actors, explicit operation IDs, concurrent writes, predecessor-based overwrites, deterministic visible winner, duplicate delivery and input limits. All entries are preliminary and need independent comparison with the pinned reference.

| Feature | Status | Evidence or gap |
| --- | --- | --- |
| Concurrent writes and deterministic winner | Native experiment | Local tests include opposite arrival orders; Automerge 3.6.0 matched both orders and the visible conflict set |
| Explicit predecessor overwrite | Native experiment | Missing and duplicate predecessors rejected; causal histories and visibility not validated |
| Bounds | Partial | Write count, predecessor count and value bytes checked through `apply`; direct record construction bypasses checks |
| Reference-generated changes and state | Open | Pinned tip and official binary fixtures remain open |
| Map/list documents and bidirectional change import | Open | Required for C1; not implemented |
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
