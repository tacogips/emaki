# Measure all caret positions on the existing shaped line

Use odin-coding, odin-package-design, raven-lean and raven-quint. Edit only
odin/rich_layout and tests/rich_layout_integration. Preserve existing checks,
tooling and submodule pins. Only use the reviewed pinned gekko_text API.
No network. Follow AGENTS.md for isolated builds. Never write to HOME.

Profile evidence in Bukko: native_row spends most of a sampled long-line
layout enumerating Core Text offsets inside the per-stop query. Keep existing
line shaping, font fallback, ownership and the caret boundary pass. Batch
positions on that same borrowed CTLine. Translate segment UTF-16 boundaries
to the exact coordinate convention of Gekko, including wrapped rows with a
nonzero range location. Join by ordinal to segment byte offsets. Preserve
primary and secondary offsets and ambiguity, including RTL and soft edges.
Validate before narrowing. Bound temporary memory and release all resources
on every failure. Use no second line, private framework ABI or renderer.
Preserve the public layout API and the existing allocation error semantics.

Design a Lean proof of valid local indices, strict order, parent round trip
and byte join, plus a Quint model of build, failure, rollback and retry.
Follow verify.py for names. Include safe, real action coverage, and the
production Odin ITF replay in odin/rich_layout/row_offsets/replay.

The checker odin/rich_layout/row_offsets/check.py receives a fresh Raven
output directory as argv[1]. Run real debug and speed tests with tracking.
Build independent oracle comparisons with the original scalar Core Text
calls against the same line. Include sparse and full lattices, both ends,
nonzero starts, wrap, combining and supplementary sequences, styled text,
bidirectional primary/secondary offsets and hit tests. Do not use the new
API for expected values. Emit pairs.json as an array of observed records
matching verify.require_pairs. Each record describes one actual compared
row. Use 4096 single-unit ASCII letters with 4097 stops for ascii4096.
Instrument entry into the new path only in tests. Verify byte positions,
row geometry, glyphs and affinity. Exercise allocation failures and retry.
In isolated copies prove that wrong range origin, corrupted secondary
offset and bypass of bulk dispatch each fail the intended comparison,
between passing clean and restored runs. Build failures are not detections.
Measure paired wall time in speed mode for representative short, long and
mixed lines, with warmup and alternating order. Log raw samples and ratios.
Investigate regressions. Do not infer frame rate. Print ROW_OFFSETS_OK
exactly once only after success. Preserve raw logs for Neon review.
