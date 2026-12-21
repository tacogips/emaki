# diagram_command test status

## Verification after round 2

Run `mise run test:diagram-command` from the repository root. All 30 native
tests passed in debug, speed and assertion-disabled builds. Raven audited
60 Lean theorems. Ten deterministic Quint runs passed, and the Odin replay
matched 100 generated histories at depth up to 60 (seed 12345), with zero
leaks and zero invalid frees. These checks cover the model described below.

The SVG fixture now supplies a text rectangle so invalid label content
reaches the XML encoder. The typed apply test also injects allocation
failures while copying created IDs. A separate failed JSON response copy
is followed by redo on the same session.

## Files

* `command_test.odin`: ports of `command_api.rs`, wire table, camera, queries, lifetimes and
  allocator-fault sweeps (modes Call, Session, Result, Scratch).
* `command_round2_test.odin`: avoid skip rule, exact reply bytes, encoder and `session_init`
  faults, result-only and scratch-only faults with redo pending.
* `replay/main.odin`: ITF driver; compares document, stacks, generation, catalog, camera,
  index, reply bytes, flags, touched, panX, error code and reload warnings.

## Rust differential check

Run `mise run parity:diagram-command` with the offline Cargo dependencies
for the baseline revision available. The two drivers start with the same
catalog and replay 211 requests in one session per build. Compare parsed
JSON values for success and error replies. JSON object member order varies
between serializers. The JSONL and SVG exports inside replies are strings
and must match exactly. Both Odin optimization modes passed.

## Lean oracle row mapping

`command_test.odin` ports the five tests of `crates/emaki-diagram-core/tests/command_api.rs` under the same names. `math_oracle_test.odin` adds the `diagram_formula` family of `lean_oracle_math.rs`. It runs the 510 generated rows, the 91 sine degrees, the 65 arc tangent slots and 300 xorshift rows against a bisection square root, a separate sine fold and f64 arc tangent. It also checks zero divisors, truncation of negative quotients, the tangent pole and the extreme square roots. The file sits here because this package gate runs it. Nothing in this section was run when it was written.
