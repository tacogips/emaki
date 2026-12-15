# Protocol implementation

Run `mise run test:protocol` for the Rust comparison and debug and optimized
native tests. The coordinator verified 130 snapshots and 120 independent
EMP/1 frames, including rejection of all truncated prefixes. All 35 native
tests passed in both modes.

Run `mise run verify:protocol` for the independent consumer, Raven Lean
audit and Quint replay. The audit covered 85 theorems. Seven named traces
and 100 generated traces (6,000 steps) ran against the direct and encoded
engines with no leaks or bad frees. Quint found no violation in 1,000
samples. Injecting a wrong ID and an extra patch group produced the
expected field differences in both engines.

## Files

| File | Purpose |
|---|---|
| `types.odin` | Package `emaki_protocol`: limits, `Error`, the 20 named payload structs, `Command` union, `Media`/`Lasso_Hit` unions, `Group`/`Groups`, `Patch`, `Issued`, `Result`, `command_tag`. |
| `codec.odin` | `Encoded`, `Decoded`, `command_size` (direct validation = encode validation), `encode`, `decode`. Two-pass strict decoder over one reader (`parse_frame`). |
| `engine.odin` | `Engine`, `engine_init/destroy`, `dispatch`, `dispatch_encoded`, `run_direct`, `run_encoded`, `snapshot`, `snapshot_entry`, and one handler per command. |
| `helpers_test.odin`, `codec_test.odin`, `engine_test.odin` | Native tests. |
| `consumer/main.odin` | Separate importing `main` package using only exported names. |
| `protocol.qnt` | Independent Quint model with `*_run` witnesses and the `safe` invariant. |
| `replay/main.odin` | ITF replay against the real public API (direct and coded engines). |
| `proofs/Protocol.lean` | Lean model and proofs (scope in its header). |

## Design decisions realized

* One owner per concern, reused packages: `rich_commands` owns text,
  selection, rich store and the only undo/redo history; `drawing`, `stream`,
  `lasso` supply their operations; `editor` supplies the line height and
  viewport defaults (20 and 600). No second editor, history or backend clone,
  no Gekko/GPU import.
* Canonical bytes (design table) are implemented exactly: `EMP` + version 1 +
  tag, little-endian scalars, `S` = u32 length + UTF-8. Limits: frame
  1,048,576, string 262,144, lasso counts 4,096. Direct commands go through
  `command_size`, which applies the same field checks as `encode`, so direct,
  coded and encoded size agree. No legal field combination can reach the
  frame limit (at most two strings, or the maximal lasso product of 200,717
  bytes), so the outer bound is exercised only with oversized garbage; it is
  checked before any scan.
* Decode: pass one (`parse_frame` without arrays) consumes the whole frame and
  allocates nothing; pass two re-runs the same reader over an owned frame copy
  filling typed lasso arrays. The result replaces the destination only after
  success, so `decode`/`encode` may alias their own destination and a failure
  leaves it untouched.
* Errors: `Invalid_Command` (nil union, unknown tag), `Malformed_Frame`
  (truncation, trailing bytes, bad flag/magic/version, nested tag),
  `Invalid_Utf8`, `Limit_Exceeded`, `Missing_Block`, `Invalid_Data`,
  `Id_Exhausted`, `Overflow`, `Out_Of_Memory`. Errors return a zero `Result`.
* Patches are derived from effects, not from a single-change classification:
  each handler reports exactly the groups it changed (Document, Selection,
  Scroll, Rich, Canvas, Composer, Entries, Lasso). The test harness recomputes
  the expected set by comparing serialized groups field by field before and
  after each step and requires equality on both the direct and the coded path.
* Fixes made at the source: stale history (rc owns the one paired history; no
  parallel `rich_done`/`rich_undone`), identity (engine-owned monotone rich
  counter, never derived from a restored store; seeks kept per ID in a small
  side table and re-applied after each undo/redo, only to a live video),
  no-ops (empty cut with empty insertion is skipped before rc can advance the
  revision; an identical nonempty replacement is a real edit; a repeated
  seek/lasso/finish/navigation reports an empty patch; scrolling and clearing a
  lasso are reported).
* Inline insertion (`do_insert_element`) is the single adapter around rc: it
  prepares a whole store for the post-insertion text with `rich.store_restore`,
  calls `rc.edit` once for `[p,p)` with `U+FFFC` while the original directed
  selection is live (so undo restores it exactly), then exchanges the prepared
  store for the mapped live one. It writes `c.store` (a public field of
  `rc.Rich_Commands`) and nothing else private.
* Undo/redo predict the Selection and Rich deltas before the commit from
  `document.history_*_at` and the top rich image (`c.undos[...].image`),
  with the seek overlay, then call `rc.undo/redo`; after success only
  infallible work remains (seek re-application, scroll settle).
* Scroll: uniform rows. Effective top is clamped to
  `[0, max(0, lines*20-600)]` after every document change and the head row is
  revealed on text edits and history traversal with the editor's top/bottom
  rule. Deliberate difference from `editor.Engine`: the editor leaves a stale
  scroll beyond the new maximum when a shrink keeps the caret visible; the
  protocol clamps it (the differential test compares against the clamp).

## Reference suite coverage

`every_variant_roundtrips` -> `test_every_tag_matches_literal_bytes` (typed
fixture, literal bytes, decode and encode both directions);
`fixed_seed_roundtrips_and_execution` -> `test_fixed_seed_direct_and_coded_agree`
(xorshift 0x12345678, 500 steps, every step checked on both paths);
`malformed_rejected` -> `test_strict_refusal`, `test_error_classes`;
`stream_scenario` -> `test_stream_scenario`;
`unicode_whitespace_and_rich_undo` -> `test_video_seek_survives_undo_and_dies_with_deletion`
plus `test_unicode_text_round_trip`;
`identical_replacement_then_undo_keeps_element` -> the same-named test (all in
`engine_test.odin`). Additional: branch/ID retirement, reversed-selection undo,
stacked anchors and raw-marker replacement, canvas independence, lasso
atomicity and historical result, selection flooring over interior bytes,
Unicode corpus, 1,100-push entry cap, ID/revision exhaustion, aliasing of live
views and of encoded/decoded buffers, sequence runners, and allocation-failure
sweeps (init, encode, decode, direct and coded dispatch of 80 random commands
each, comparing to a control engine).

Not implemented from the acceptance matrix (honest gaps): maximum-U sweep for
every offset command beyond `Set_Selection`; byte-budget eviction of core
history (only the 1,000-entry cap is exercised); a regression trace under
`tests/` (no failing trace has been observed); counting allocations of a
rejected frame scan (the scan has no allocation call by construction);
`otool -L` and transitive-source inspection (commands below).

## Proofs and model

`proofs/Protocol.lean` proves, for an abstract model (header lists scope and
premises): uniqueness and `< counter` of live and saved identities under
insert/edit/undo/redo/seek, retirement of abandoned IDs, deletion removing
covered identities, redo cleared and revision advanced once by a nonempty cut
(including an identical replacement) and an empty cut being skipped, exact
undo/redo restoration and selection, seek survival and absence, fresh stream
issuance, append/finish isolation and empty-append no-op, patch
reconstruction and exact emptiness, and the codec-conditional prefix
agreement. Lean proves nothing about native decoding, allocation, aliasing,
f32 conversion or the 1,000-entry/byte trimming (premises). Not machine-checked.

`protocol.qnt` models tokens with byte widths, marker identities, paired
images, directed selection, branching, seek map, canvas order/history, stream
rows, composer, navigation and derives `res.groups` by comparing model
projections. `safe` checks identity uniqueness and bounds over live and saved
images, and per-operation facts (including exact group sets for misses). Seven
`*_run` witnesses cover tags, stale IDs, misses, repeated commands and a
divergent branch. Scroll and lasso never change inside the model bounds and
are covered only by native tests; lasso is not modeled.

`replay/main.odin` feeds only decoded inputs to two engines (direct and
coded), converts token indices to byte offsets from the ACTUAL text, and
compares every modeled field plus result, issued ID, groups and revision for
`st` and the pre-state. `PROTOCOL_TAMPER=id|patch` perturbs one expected value
to demonstrate detection. It prints per-op counts of changes, misses and
errors and the maximum history depth after the run (seeds come from the quint
invocation). Failure preservation under `.raven` is whatever `q.run_cli` and
`raven quint test` already do.

## Checks to run (from the checkout root, pinned environment)

Scratch: `$HOME/.builds/odin/emaki/tmp` (never the home root); outputs: `.raven`.

```sh
odin test odin/protocol -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-debug
odin test odin/protocol -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-speed
odin build odin/protocol/consumer -vet -out:.raven/protocol-consumer
.raven/protocol-consumer
otool -L .raven/protocol-consumer
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/protocol/consumer --require odin/protocol --forbid vendor/gekko
.raven/raven lean prove odin/protocol/proofs/Protocol.lean
.raven/raven quint check odin/protocol/protocol.qnt
odin build odin/protocol/replay -o:speed -vet -vet-packages:main -out:.raven/protocol-replay
traces=$(mktemp -d .raven/protocol.XXXXXXXX)
quint test odin/protocol/protocol.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
.raven/protocol-replay "$traces"/*_run.itf.json
PROTOCOL_TAMPER=id .raven/protocol-replay "$traces"/*_run.itf.json   # must FAIL
PROTOCOL_TAMPER=patch .raven/protocol-replay "$traces"/*_run.itf.json # must FAIL
RAVEN_RUNNER=odin/protocol/replay .raven/raven quint test odin/protocol/protocol.qnt safe 100 60 12345
```
