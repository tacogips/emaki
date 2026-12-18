# Rich store and playback: implementation

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Status: **written, not compiled, not run.** No command could be executed in
this session: every shell invocation (including `mise exec -- odin check`, a
direct `odin` binary path and a plain `python3`) was refused with "requires
approval", and I did not try to bypass that. Everything below was produced with
Read/Write/Edit and reviewed by hand. Nothing in this file is test evidence. The
verification section lists the exact commands and everything that is
unverified.

Scope respected: only `odin/rich/` was touched. No git writes, network,
dependency changes, GUI launches, edits to `mise.toml`, generated files or
Rust fixtures. `design.md` is unchanged.

## Files

| File | Contents |
|---|---|
| `rich.odin` | Types, clamps, edit mapping, `Rich_Store`, `Text_Buffer`, registration, `apply_edit`, `append_element`, `store_restore`, `replace_elements`, legacy video controls. |
| `playback.odin` | `Media_Playback`, `Playback_View`, the slot machine, reason ownership. |
| `rich_test.odin` | Native tests (below). |
| `proofs/Rich.lean` | Self-contained Lean model and proofs. |
| `rich.qnt` | Quint model: `init`, `step`, `safe`, five `_run` directed runs. |
| `replay/main.odin` | Typed ITF replay driving the production package. |

The 47 frozen procedures are all present with the signatures from `design.md`.
Package-level names beyond the frozen list are `@(private)`: `Playback_Entry`,
`PLACEHOLDER_LEN`, `NO_FRAMES_REASON` and all helpers. The public struct fields
of `Rich_Store`, `Text_Buffer` and `Media_Playback` are package-controlled by
convention (as in `document`).

## Design decisions made while implementing

* **Layout.** `Rich_Store` holds `spans`, `blocks` (sorted by line),
  `elements`, `playbacks` (sorted by ID; one per Video) as `[dynamic]` arrays,
  plus `fixed_prefix`, `next_id` and the owning allocator. Sorted arrays
  give allocation-free removal, as the design suggested.
* **Staged growth.** `stage_room` allocates an *empty* backing array with room;
  `commit_room` copies the live (possibly compacted) contents into it after the
  last fallible step and frees the old backing. Because nothing is copied at
  stage time, the in-place mapping that happens at commit cannot be lost. A
  registration stages the cloned media, the element array and, for a video, the
  playback array before anything is changed.
* **Mapping.** The store half of an edit (`commit_map`) is allocation-free:
  preflight maps every span and element with checked arithmetic (`.Overflow`),
  then compacts survivors in place, frees dropped media and removes their
  playback. The commit uses a local `map_pos_k` that only needs `len(insert)`
  (so it is safe after `document_apply_edit` freed the insertion's source). It
  is a transcription of `document.edit_map_pos`; a native test checks them equal
  over a grid including near-`max(uint)` positions. This is a deliberate small
  deviation from "call `document.edit_map_pos`" for the commit path.
* **`begin_loading` moves the current reason into `resume_reason`** rather than
  cloning it. This is observably identical to Rust's clone, cannot fail, and
  still returns `Error` per the frozen signature (always `.None`).
* **`presented`, `failed`, `stream_ended(None)`** prepare their string copy
  before touching any field, so `.Out_Of_Memory` leaves the playback unchanged.
  `failed` may borrow from the playback itself.
* **`append_element`** appends three bytes to the buffer (staged growth, old
  buffer freed after the copy), scans spans from `fixed_prefix`, sets the prefix
  to the first grown index or the span count, and registers at the old length. It
  never touches other elements' payload allocations.
* **`replace_elements` / `store_restore`** share `validate_items`
  (UTF-8 text, checked media, no ID of `max(u64)`, `EF BF BC` at each anchor,
  unique IDs and anchors; duplicates are found by sorting scratch copies).
  `replace_elements` additionally rejects an ID that is not currently live and is
  below `next_id`. Playback is moved by ID (video to video), created for new
  videos and destroyed on exit.
* **Absent options are canonicalized to zero** (`Opt{false, x}` is stored as
  `Opt{}`), including span lanes, block background and an absent poster.

## Baseline defects and intentional corrections

| Rust baseline | Odin |
|---|---|
| `next_id += 1` panics (debug) or wraps (release) at `u64::MAX` | Registration at `max(u64)` returns `.Id_Exhausted` before any mutation; `max(u64)-1` may be issued. |
| `ascent.clamp(0.0, h)` panics when `h` is NaN | Defined: NaN height is kept, ascent gets only the lower bound. Outside differential parity. |
| Unchecked `usize` arithmetic in mapping | Checked; `.Overflow` before any mutation, even for dropped standalone spans. |
| `insert_element`/`append_element` have no failure path | Return `Error`; all failures are atomic (text, line index, store, buffer, playback, borrows). |
| Invalid UTF-8 impossible (`String`) | Every retained string (all media fields, poster, reasons, edit text) is validated: `.Invalid_Utf8`; nil media is `.Invalid_Data`. |
| `elements_mut()` allows corrupt states (duplicate IDs/anchors, orphan playback) | Replaced by checked `replace_elements`; `store_restore` is stricter than Rust persistence. |
| `playback()` returns a shared reference | `Playback_View` value whose strings borrow from the playback. |

## Native tests (`rich_test.odin`)

Baseline: `rich_elements_anchor_at_ufffc_and_map_through_edits` (6 to 14),
`rich_video_playback_side_table_tracks_removal`, `rich_playback_transitions`,
the append-versus-general-insertion test with 日本語, five appends, plain `a`
and truncate to 3, and the 256 x 16 KiB payload-address test (addresses are
compared after acquisition, never against the caller's buffer).

Also: local mapping equals `document.edit_map_pos` over a grid; map branch
table and drop rules; identical-bytes anchor replacement; tie ordering;
rejected/unaligned/reversed/past-EOF edits; literal U+FFFC, CRLF and multibyte
text; clamps (negative, fractional, limits, infinities, signed zero, NaN
extension); span/block rules; ID exhaustion and the Rust-style default store;
all media variants, absent versus empty poster, legacy toggle/seek independence;
deep clone; restore and replace validation; buffer self-append; playback
arithmetic (zero rate/duration, saturation, `max(u64)` times `max(u32)`),
reason ownership and a start-tag by event matrix; allocation-failure injection
(each ordinal until first success, with a failing allocator for the store,
document and buffer) for insert, append, apply_edit, add_span, set_block,
buffer self-append, clone, restore, replace and the three reason-copying
playback operations. Each injection compares a deep snapshot, text, buffer and
borrowed addresses before and after, then retries.

## Proofs, model and replay

* `proofs/Rich.lean` covers the clamp theorems, resolve-override, the full case
  specification of the position map, strict span order and bound, element
  bound, exclusion from the inserted interval, survivor injectivity,
  placeholder-slice preservation for edits outside the anchor, ID freshness,
  append laws for arbitrary inserted length, the closed-prefix invariant under
  tail growth, and the playback arithmetic (including the u128 fit
  facts). Not covered: f32 behaviour, implementation fidelity, allocator
  atomicity, stable order of the compaction loop.
* `rich.qnt` has `init`, `step`, `safe` and the directed runs `anchors_run`,
  `prefix_run`, `styles_run`, `playback_run` and `failure_resume_run`. It models
  text bytes, ordered records, sparse blocks, next ID, prefix, video metadata and
  keyed playback with both reasons. `safe` includes transition witnesses
  (append equals full mapping, stable survivors, rejection is a no-op, fresh
  IDs, playback retention, seek and reload effects, and the ceiling versus
  `floor((P-1)/1000)` last-slot forms).
* `replay/main.odin` drives the real package (document-paired store, append
  through a buffer built from the document text and a document refreshed from
  the buffer) and compares status/results, text, line ranges recomputed
  independently, every ordered field, prefix, next ID, membership for IDs
  0..100, reasons, resume, controls and computed times, plus the model's `pre`.

## Changes made to these files by someone else during the session

I treated both as intended and built on them.

* `proofs/Rich.lean`: the `if_pos`/`if_neg` rewrites in `mapPosGen_spec` were
  replaced by `ite_eq_left`/`ite_eq_right`, and `clampBlock_wf` now uses
  `simp only [clampBlock]`. I cannot confirm those lemma names or arguments are
  right in Lean 4.36; if the proof fails, the original rewrites were
  `rw [if_pos h]` / `rw [if_neg h]` on the same hypotheses.
* `rich.qnt`: `enabled` is now `canApply`, the `step` variable `tail` is
  `tailIndex` (the record field is still `tail`), the blocks range guards
  an empty list, and several directed-run expectations were corrected.

## Verification

Run from the repository root with the tool environment (`mise exec --` where
needed). Nothing here has been executed; the coordinator should run them and
keep the exit status and log path per gate under `.raven`.

```sh
odin check odin/rich -no-entry-point -vet
odin test odin/rich -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-tests
.raven/raven lean prove odin/rich/proofs/Rich.lean
.raven/raven quint check odin/rich/rich.qnt
odin build odin/rich/replay -vet -vet-packages:main -out:.raven/rich-replay
traces=$(mktemp -d .raven/rich.XXXXXXXX)
quint test odin/rich/rich.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
.raven/rich-replay "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/rich/replay .raven/raven quint test odin/rich/rich.qnt safe 100 60 12345
```

Suggested `mise.toml` task (not added; the coordinator owns it): `test:rich`
running the commands above, mirroring `test:diff`, and adding it to the `test`
dependency list.

### Unverified, in order of risk

1. **Compilation.** Neither `rich.odin`, `playback.odin`, `rich_test.odin` nor
   `replay/main.odin` has been through the compiler or `-vet`. Likely friction:
   `inject_at`/`resize` result handling, polymorphic `Opt($T)` helpers,
   `or_return` on multi-value assignments to fields, union `switch &v in m^`,
   nested literal elision in the tests.
2. **Lean.** Tactic usage (`rw [ite_eq_left ...]`, `omega` over the five-way
   case disjunction, `decide` on the u128 bound) is unchecked; no axiom audit.
3. **Quint.** Unparsed and unrun. Risks: the `if (...) and { ... }` chain in
   `trans_ok`, record spread of call results, `Set()` type inference in folds,
   and the directed-run expectations (hand-checked only). The bounded model's
   `step` may also disable often.
4. **Replay** field-for-field agreement with `rich.qnt` (field names are
   `In.tail`, `Span.lo/hi`, and so on) was checked by reading only.
5. **Behavioural parity** with Rust (the coordinator's differential fixtures).
6. (Superseded by Round 2 below: the `runRich` oracle is now native.) No
   `odin/rich/tests` regression traces exist because no failure was ever
   observed or minimized.

## Round 2 changes (review.md Medium 1-3 and Low 2, 4)

Public API and signatures are unchanged (codec consumers are unaffected); the
bounded-generator reset fallback and the reset pre-state replay fix are untouched.

- **Canonical absence (Medium 1).** `resolve_opt_bool` now returns
  `canon_opt(inherited)` when the override is absent. `store_restore` copies
  each `Block_Entry` and applies `canon_opt` to `layout.background`; numeric
  lanes stay raw as designed. Every other path was audited: `add_span`,
  `store_restore` spans (`canon_span`), `clamp_block`/`set_block`
  (background) and `media_clone` (`Video.poster`) already canonicalized.
  Model coverage: `rich.qnt` represents each option as a single absent value
  (`-1`/`0`), and the replay builds only canonical `Opt` values, so a ghost
  payload is not expressible there; the property is covered by the native
  test `test_absent_options_canonicalize_to_zero` and, in the proof, by the new
  `OptB`/`canonOpt`/`resolveOpt` theorems in `proofs/Rich.lean`.
- **runRich oracle (Medium 2).** `round2_test.odin:test_lean_oracle_run_rich_204`
  regenerates the 204 xorshift64 rows (seed `0x0123456789abcdef`, row 0 all
  zero) and checks `clamp_metrics`, `clamp_block` and `map_span` against an
  independent integer reference of `runRich`.
- **Allocation growth (Medium 3).** `inject` takes a `Grow_Set`; `set_block`
  runs with `blocks` full, and new `insert grown`, `append video grown` and
  `append image grown` cases fill `elements` and `playbacks` to capacity so
  `stage_room` growth, `abort_room` and grown-stage rollback fail at every
  ordinal. `inject` now also asserts that at least one failure fired.
- **Low 2.** `stage_room` rejects `want > max(int)/size_of(T)` with
  `.Overflow` and clamps the doubled capacity to that bound
  (`test_stage_room_bounds`).
- **Low 4.** `Rich.lean` gains `mapSpan_append_grow_three` and
  `mapSpan_append_keep_three` (`k = 3`). Self-borrow and reverse-destroy tests
  are still not added.

### Round 2 verification status

The shell refused every `odin`, `python3` and `raven` command in this turn
(approval required), so **none of the Round 2 changes was compiled or run**.
Unverified; run from the repository root:

1. `odin check odin/rich -no-entry-point -vet`
2. `odin test odin/rich -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-r2-tests` (also with `-o:speed` and `-disable-assert`). Risk: operations that perform zero allocations (e.g. `presented restore`) will trip the new `failures > 0` assertion and need a pre-fill.
3. `RAVEN_LEAN_SRC=odin/rich/proofs .raven/raven lean prove odin/rich/proofs/Rich.lean` (new theorems are `rfl`/`rcases` one-liners, not checked).
4. Unchanged but worth rerunning: Quint check/test/run, replay, `python3 -B tests/rich_oracle/check.py`.
