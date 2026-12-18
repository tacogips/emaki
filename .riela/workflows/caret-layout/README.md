# Avoid shaping a disposable line during rich layout

Use odin-coding, odin-package-design, raven-lean and raven-quint. Work inside
odin/rich_layout and tests/rich_layout_integration only. Leave submodules, git,
existing tests, workflows and tooling unchanged. No user data or network.
Build under Raven home and use only private scratch directories as in AGENTS.md.
Read verify.py, native.odin, cache.odin, layout tests, Gekko text/line.odin,
text/boundaries.odin and the approved boundary contract. Inspect the actual
pinned Gekko before implementing. Do not duplicate Gekko's boundary algorithm.

A sampled Bukko replay spent time computing CTLine offsets both in Gekko
build_stops and Emaki native_row. native_segment_begin uses only UTF-16 offsets
of a disposable line. Consume the owned caret_boundaries slice for that step.
Keep the styled row shaping, primary and secondary positions, font resolution,
and hit testing intact. Map hard controls replaced by U+200B back through the
original scalar table. Preserve errors and all-or-nothing publication. Observe
the new work separately from line_init in the cache probes. Do not relabel a
boundary extraction as a shaped line. No app logic or custom Metal in layout.

Under odin/rich_layout/boundary_layout write design.md, proofs/BoundaryLayout.lean
and mapping.qnt before implementation. Prove the actual UTF-16 to original byte
mapping with exact endpoints, monotonicity and rejected interior positions.
Use a finite Quint model (safe, init, step) for reuse after success, invalidation,
allocation failure and retry. Replay 100 traces of 60 steps through production.
Preserve design and proof hash on retries. Provide implementation.md and tests.md.

Add independent tests comparing every legal position with the old uniform
line for Japanese, emoji, ZWJ, combining marks, bidi, controls, empty lines,
tabs, styled fragments and wrap boundaries. Check rendered geometry, cursor
affinity, selection and hit tests. Include fault injection with bounded lifetimes.
check.py takes a fresh evidence directory. Compare Lean vectors to production,
reject a targeted projection mutation between clean passes, and compare optimized
before/after builds on the same machine and pins. Use the pre-change native.odin
from revision 91708e1 as a test-only baseline in an isolated tree. Require equal
outputs on all pairs. Measure cold layouts of long wrapped ASCII and Japanese
lines with distinct warmups and at least 11 alternating-order pairs, a warm cache
control and a separate measurement for the first pass. Keep raw values and
report median and p95. Require removal of the redundant shaping and improvement
of the first-pass median on both long corpora. Record any end-to-end regression.
Print BOUNDARY_LAYOUT_OK exactly once after all checks pass. Preserve existing
rich-layout and Rust oracle suites. Give evidence paths relative to Raven home.
