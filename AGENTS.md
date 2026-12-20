# Big Pile of XSH

Read [the roadmap](docs/roadmap.md), [feedback index](docs/feedback-index.md), [Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md), [XSH charter](https://github.com/laputa-systems/xsh/blob/master/docs/charter.md), and current fleet ready/claim instructions. This is Tier 2 dogfood, not a new Tier 1 priority.

Work in a disjoint projects/<lane>/ subtree. The coordinator owns shared pins, Buildlib, module configuration and CI. Keep production native XSH; foreign goldens are dev-only. Use an exact admitted XSH/xsht pair and pinned reference tips, run real tests, and record external proof and measured performance. No live external services or credentials; use local synthetic fixtures and controlled reference corpora.

The primary outcome is a reusable, reproduced XSH improvement. Deduplicate upstream findings, coordinate with the producer owner, consume qualified releases, and rerun affected lanes. Never bypass the feature freeze or create a permanent runtime shim. Do not widen scope to other fleet repositories, production deployment or additional research candidates without authorization. Follow the roadmap's lane acceptance gates; record blockers rather than inventing qualification.
