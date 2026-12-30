---
name: raven-lean
description: Prove Lean 4 functions, maintain scalar Odin bindings and test native calls.
---

State the theorem at the design stage, before the Odin code. Prove it when that
part is finished; the other proofs wait for the final `mise run test`.

Define the full mathematical contract first. Prove it beside the package
without sorry, admits or new axioms. Run `.raven/raven lean prove PATH`. Export a raven_ symbol
with unsigned fixed-width parameters and return type. Use
`mise exec -- raven-lean bindings` and inspect the generated ABI diff.
Call raven_initialize once from main before invoking exports. Exercise zero,
boundary and maximum inputs with the package's native checks. Review assumptions at the C
boundary separately from Lean theorems.
