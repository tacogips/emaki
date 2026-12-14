# Document and history test evidence

Baseline `6937479572a8e8fa83aecd514469fa73a44d409d`. Design: [design.md](design.md). Record: [implementation.md](implementation.md).

## Verification after the ownership changes

The coordinator ran `mise run test` with Odin dev-2026-12. The suite passed
(local log `.raven/editor-integration-suite.log`). The additional checks
`python odin/document/check.py guards quint-verify` passed separately.

- All 44 document and history tests passed with allocation tracking.
- All twelve invalid ownership operations trapped with assertions disabled.
- TLC exhausted the bounded history model with 1,944 distinct states and no violation.
- `tests/history_oracle` compared 220 sequences of 12 operations with the
  executed Lean model, including undo and redo depths, byte charge and reduction.
- The history ITF driver replayed 100 traces, up to 60 steps per trace,
  seed 12345. The tracking allocator reported zero leaks and zero bad frees.
- Raven audited the imported Doc definitions and History theorems.
- `tests/document_oracle` exhaustively covers 15 valid edit ranges,
  five query positions and four insertions for the Rust fixture. All 300
  cases agreed with the executed Lean model. This explicitly converts
  the Odin byte positions to Unicode scalar counts for comparison.

The simulation is sampled. UTF-8 validation, allocation failures and machine
integer bounds remain test obligations outside the pure Lean model.

## Tests present in the target

- **Rust ports (5):** `test_edit_length_and_map_pos`, `test_replacement_endpoints_ignore_association`,
  `test_line_indexing_and_utf8`, `test_readonly_filter_matches_spec`, `test_undo_redo_roundtrip_and_budget`.
- **Boundary tests:** UTF-8 boundary table for `a漢😀b`, interior-byte endpoints, malformed UTF-8,
  overlongs and surrogates, NUL and U+FFFD, overflow never wraps, budget equal to, zero and above the charge,
  saturation at `UINT_MAX`.
- **Differential tests:** `test_utf8_bridge_differential` (Lean `Char` offsets against Odin byte offsets),
  `test_oracle_doc_rows` (240 rows) and the history oracle (220 rows). These compare against references
  restated in Odin, not against the compiled Lean oracle.
- **Failure injection:** the n-th allocation fails in init, apply, clone, push, undo and redo,
  checking unchanged state, caller ownership and no leaks.
