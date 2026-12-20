# Parity and qualification

Initial denominator: a root map string register with single-byte actors, explicit operation IDs, concurrent writes, predecessor-based overwrites, deterministic visible winner, duplicate delivery and input limits. All entries are preliminary and need independent comparison with the pinned reference.

| Feature | Status | Evidence or gap |
| --- | --- | --- |
| Concurrent writes and deterministic winner | Native experiment | Local tests include opposite arrival orders; no Automerge oracle run |
| Explicit predecessor overwrite | Native experiment | Missing and duplicate predecessors rejected; causal histories and visibility not validated |
| Bounds | Partial | Write count, predecessor count and value bytes checked through `apply`; direct record construction bypasses checks |
| Reference-generated changes and state | Open | No admitted reference executable or official fixtures; no binary change codec |
| Map/list documents and bidirectional change import | Open | Required for C1; not implemented |
| Performance and resource measurement | Open | No paired baseline, no measured allocation or RSS |
| XSH API inventory and producer feedback | Open | No comprehensive `xsht api` inventory or verified producer finding |

C0 and C1 are not accepted. The pinned upstream source is inventoried in `reference.lock.json`; a source hash is not an executable oracle. No full Automerge compatibility or upstream performance claim is made.
