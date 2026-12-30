---
name: raven-lean
description: Prove Lean 4 functions, maintain scalar Odin bindings and test native calls.
---

State the theorem at the design stage, before the Odin code. Prove it when that
part is finished; the other proofs wait for the final `mise run test`.

Define the full mathematical contract first. Prove it in proofs/Verified.lean
without sorry, admits or new axioms. Run `raven lean prove FILE`. Export a raven_ symbol
with unsigned fixed-width parameters and return type. Use
`mise exec -- raven-lean bindings` and inspect the generated ABI diff.
Call raven_initialize once from main before invoking exports. Exercise zero,
boundary and maximum inputs with the package's native integration test. Review assumptions at the C
boundary separately from Lean theorems.

For Odin-first proofs build the native CLI with `mise run build:cli`. Inspect
`raven-ir obligations PACKAGE`, then run `raven-ir extract-lean PACKAGE -o proofs/Model.lean`
and `raven-ir check-lean PACKAGE proofs/Model.lean`. Import proofs.Model from
a separate proof file. State the mathematical contract independently, include
failure and state preservation cases, and run `raven-lean prove proofs/Contract.lean`.
Repeat the check after changing the Odin source. Document the extraction and
compiler assumptions separately from the proved Lean statements.

For mutation tests, prove the fresh, unmodified extraction first in the same
run. Require exit 0 and a successful axiom audit. A missing, skipped or failed
baseline invalidates the comparison. Re-extract the mutated Odin into a
separate directory and reuse the identical proof text. Require exit 1 and
check the Lean diagnostic against the expected proof file, named theorem and
reason for failure. Reject unrelated diagnostics, build or import errors,
timeouts and crashes. Keep both logs. Test the verdict with both proofs
failing, the wrong theorem failing, and a surviving mutant. Only the intended
failure after a clean pass demonstrates detection.
