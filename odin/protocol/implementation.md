# Protocol implementation

## Verification status

**Coordinator results on the code before review round 2** (not re-run since):
`mise run test:protocol` verified 130 snapshots and 120 independent EMP/1
frames including rejection of all truncated prefixes, and 35 native tests
passed in both modes. `mise run verify:protocol` ran the independent consumer,
the Raven Lean audit (85 theorems), seven named traces and 100 generated traces
(6,000 steps) on the direct and encoded engines with no leaks or bad frees;
Quint found no violation in 1,000 samples; injecting a wrong ID and an extra
patch group produced the expected field differences in both engines.

**Round 2 (this revision) is unverified by its author.** The shell refused
every `odin`, `quint` and `raven` command for lack of approval, so no round 2
code, proof, model or document claim has been compiled, proved or executed by
the author. The coordinator must run all gates (list at the end). Expected, not
measured: 42 native tests, 10 named Quint runs, a larger Lean theorem count.

## Review round 2 resolution

| Review item | Change |
|---|---|
| Medium 1: Lean `seek` unguarded | `seek` is guarded by `id ∈ s.cur.ids` (`seek_live`, `seek_absent`); `inv_seek`, `pos_seek`, `pos_seek_other` re-proved; new `seek_absent_pos`, `stale_seek_noop` (redo after a stale seek equals redo without it), `stale_seek_keeps_restored` (seek, undo, stale seek, redo gives the first seek), `look_cons_same`. |
| Medium 1: patch theorems were tautologies | New `Proj`/`proj` (Document: revision and both history depths; Selection; Rich: live rows with position plus the counter; Entries: stream rows), `Patch`/`patchOf`, `replay`. `replay_patchOf`, `transition_replay`, `patchOf_empty_iff`, and explicit expected group sets for real transitions: `noop_patch`, `cut_patch_doc`, `undo_empty_patch`, `redo_empty_patch`, `undo_patch_doc`, `redo_patch_doc`, `insElem_patch`, `seek_absent_patch`, `seek_repeat_patch`, `seek_hit_patch` (exactly Rich), `stale_seek_scenario`, `append_empty_patch`, `append_miss_patch`, `append_hit_patch` (exactly Entries), `finish_miss_patch`, `finish_hit_patch`, `finish_repeat_patch`. The generic `Fin 8` scaffold is kept and labeled; it proves nothing about the protocol alone. |
| Medium 1: explicit finish idempotence | `finish_idempotent`, `finish_miss`, `append_miss`, `append_ne`, `finish_ne`, plus `inv_init`, `sinv_init`, `sinv_append`, `sinv_finish`. |
| Low 1: stream exhaustion class | `do_start` and `do_submit` (nonempty draft only) check the stream counter and return `Id_Exhausted`; a full entry table still reports `Overflow`. Tests: `matrix_test.odin`. The stream package reports both as `Overflow` and is not edited. |
| Low 2: Quint and replay scope | `protocol.qnt` models all 20 tags (scroll with the editor's rows and reveal rule, seven lasso fixtures with hand-derived outcomes, a refused lasso). New runs `scroll_run`, `lasso_run`, `all_tags_run`. `replay/main.odin` drives both new ops and compares the complete public snapshot of the direct and the coded engine after every step. Tamper checks kept. |
| Low 3: test matrix | `matrix_test.odin` (7 tests) and two fixes in `oracle_test.odin`; see `tests.md`. |
| Low 4: stale documents | This file and `tests.md` rewritten; "Not machine-checked" removed (the Lean file is machine-checked by the coordinator's audit, though the round 2 additions are not yet). |

Model differences stated honestly: the Lean `seek` records the pair when the
identity is live and does not model durations, so a seek that clamps to the held
position is covered by `seek_repeat_patch` only when the table already holds the
value; the position clamp itself is covered by native tests and Quint. The
Selection projection in Lean is the offset pair (selected text is covered by
Quint and native tests).

## Files

| File | Purpose |
|---|---|
| `types.odin` | Package `emaki_protocol`: limits, `Error`, the 20 named payload structs, `Command` union, `Media`/`Lasso_Hit` unions, `Group`/`Groups`, `Patch`, `Issued`, `Result`, `command_tag`. |
| `codec.odin` | `Encoded`, `Decoded`, `command_size` (direct validation = encode validation), `encode`, `decode`. Two-pass strict decoder over one reader (`parse_frame`). |
| `engine.odin` | `Engine`, `engine_init/destroy`, `dispatch`, `dispatch_encoded`, `run_direct`, `run_encoded`, `snapshot`, `snapshot_entry`, and one handler per command. |
| `helpers_test.odin`, `codec_test.odin`, `engine_test.odin`, `oracle_test.odin`, `matrix_test.odin` | Native tests. |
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

Remaining honest gaps in the acceptance matrix: maximum-U sweep for every
offset command beyond `Set_Selection` and the extreme-scalar test; byte-budget
eviction of core history (only the 1,000-entry cap is exercised); a regression
trace under `tests/` (no failing trace has been observed); the allocation-free
refusal is now asserted for strict prefixes and trailing bytes only
(`test_rejected_frames_allocate_nothing`), not for every other malformed class;
`otool -L` and transitive-source inspection are commands for the coordinator.

## Proofs and model

`proofs/Protocol.lean` proves, for an abstract model (header lists scope and
premises): uniqueness and `< counter` of live and saved identities under
insert/edit/undo/redo/seek (and for the initial state), retirement of abandoned
IDs, deletion removing covered identities, redo cleared and revision advanced
once by a nonempty cut (including an identical replacement) and an empty cut
being skipped, exact undo/redo restoration and selection, seek guarded by
liveness with survival across undo/redo and absence for stale identities,
fresh stream issuance, append/finish isolation, empty-append, miss and
repeated-finish no-ops, patch reconstruction and exact emptiness over a real
projection with explicit group sets per transition, and the codec-conditional
prefix agreement. Lean proves nothing about native decoding, allocation,
aliasing, f32 conversion or the 1,000-entry/byte trimming (premises). The
round 2 additions to the Lean file have not been machine-checked by the author;
`.raven/raven lean prove` (the coordinator's audit) is the check.

`protocol.qnt` models tokens (including a line break) with byte widths, marker
identities, paired images, directed selection, branching, seek map, scroll with
the editor's uniform row and viewport rule, a seven-fixture lasso table, canvas
order/history, stream rows, composer, navigation, and derives `res.groups` by
comparing model projections (all eight groups). `safe` checks identity
uniqueness and bounds over live and saved images, the scroll clamp, and
per-operation facts (including exact group sets for misses and the refused
lasso). Ten `*_run` witnesses: the original seven (`identical_run`,
`branch_run`, `reversed_run`, `stacked_run`, `stream_run`, `canvas_run`,
`selection_run`) plus `scroll_run`, `lasso_run` and `all_tags_run` (all 20 tags
with a real effect). `nl5`, `nl10` and `nl40` are helper sequences, not runs.
Random simulation reaches a 31-line document only rarely; the named runs build
one on purpose.

`replay/main.odin` feeds only decoded inputs to two engines (direct and
coded), converts token indices to byte offsets from the ACTUAL text, builds the
lasso fixtures as real commands, and compares every modeled field plus result,
issued ID, groups and revision for `st` and the pre-state. After every step it
also compares the complete public snapshot of the direct and the coded engine
(`full_dump`: text, revision, history, selection and selected text, scroll,
rich rows with media payloads, shape geometry, composer, navigation, entry
rows, lasso ranges, text, media and crop). `PROTOCOL_TAMPER=id|patch` perturbs
one expected value to demonstrate detection. It prints per-tag counts of
changes, misses and errors (the refused lasso counts as an expected error) and
the maximum history depth after the run (seeds come from the quint invocation).
Failure preservation under `.raven` is whatever `q.run_cli` and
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

## For the coordinator

* New named Quint runs: `scroll_run`, `lasso_run`, `all_tags_run` (the existing
  seven keep their names). The `'_run$'` match and the `*_run.itf.json` glob
  pick them up unchanged, so no `mise.toml` edit is required for them; an
  expected total of 10 traces replaces 7 wherever a count is asserted.
* Expected native total: 42 tests (35 + the 7 in `matrix_test.odin`).
* Everything in this revision is unverified by its author (see the status at
  the top). Likeliest places for a first-run failure, in order: the Lean file
  (tactic proofs written without a checker; each uses `first | ... | ...`
  fallbacks where a lemma name or simp normal form was uncertain), the Quint
  syntax of the new runs and `if` expressions, the replay's new decoders, then
  the new native tests (the exact positions asserted in
  `test_media_edge_cases_and_field_inventory`, and that `stream.Stream.max_entries`
  and `drawing` `store.next_id` are assignable from this package).
* A Quint expectation that fails in `scroll_run`, `lasso_run` or `all_tags_run`
  means either a mistake in my hand derivation or a real engine/model
  disagreement; the replay compares the real engines to the same model, so
  check the failing field before deciding which side is wrong.
