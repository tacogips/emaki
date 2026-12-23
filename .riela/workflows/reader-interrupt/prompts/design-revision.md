# Design revision

Read .riela/workflows/reader-interrupt/README.md and the Emaki source packages it names. Revise the existing design after a failed proof or a rejected review. Inspect .raven/reader-interrupt-prove.log and design-review.md, address each actual finding and preserve the fixes from earlier rounds.

Work only in odin/media_playback/reader_guard. Edit only design.md, proofs/ReaderGuard.lean and interrupt.qnt. Author any of these that does not exist yet. Keep executable proof dependencies, public API and ownership, numerical domain, explicit error policy, evidence plan and the consumer handoff. Do not write production code or tests, and do not claim results you have not seen. This is an editing step. Never approve the design; the proof command and the separate design-review step decide.
