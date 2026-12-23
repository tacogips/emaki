# Design revision

Revise the existing design after a rejection. Read the latest design-review.md findings and any reported proof failure first, address each one and preserve earlier fixes. Edit only the design documents and design proofs assigned below; implementation, tests and verification named there are context only. Never approve the design; the separate design-review step decides.

Read .riela/workflows/catalog-replay/README.md in full first. Write tests/catalog-view/replay-spec/design.md and tests/catalog-view/replay-spec/Replay.lean. Run mise run build:port-raven and .raven/raven lean prove tests/catalog-view/replay-spec/Replay.lean before finishing. Specify state, bounds, ownership, real APIs, failure ordering and acceptance criteria. Resolve all prior design review findings.
