# hop implementation

Package `hop` (Odin dev-2026-12, macOS Metal). Written against [design.md](design.md).
Only files under `odin/hop` were added; no existing package, `mise.toml`, dependency or
git state was touched.

## Verification status (read first)

**Round 1** was independently executed by the reviewer (see `review.md`): clean
`odin check -vet`, 41/41 Odin tests (real 1x/2x Metal readback, `MTL_DEBUG_LAYER=1`,
`-disable-assert`, `-o:speed`, zero leaks or bad frees), Lean axiom audit
(85 declarations, 67 theorems), Quint typecheck, 22/22 named cases, 22 replayed ITF
traces and 100x60 seeded replays.

**Round 2 passed** the independent review in `review-r2.md` and the
coordinator's `mise run verify:hop`. Both builds matched 4,099 Rust queries
and passed 52 native tests with Metal validation. Raven audited 103 theorem
declarations. Quint passed 22 named runs and 1,000 simulations. The production
replay passed the named cases, the regression and 100 seeded traces.

## Round 2 resolution of review.md

| Finding | Resolution |
| --- | --- |
| 1 Placement misses viewport and logical size | `Placement` now also holds `clip`, `clip_ok`, `viewport` and `logical`. `snapshot_now(c, params)` captures them at start; `controller_stale(c, params)` compares them, so a re-`prepare` with a narrowed or shifted viewport, or a smaller logical target, over unchanged `bounds` cancels with `.Stale` in feed, sync and encode. `controller_stale`, `controller_start`, `controller_feed`, `controller_sync` keep their signatures. Test: `test_viewport_logical_and_clip_changes_across_prepare_invalidate`. |
| 2 Lean omissions | `Verified.lean` adds `interval_equiv`, `prefix_interval` (full-key interval equivalence incl. `min n`), `suffix_of`, `run_some`, `jump_sound`, `jump_in_bounds` (converse bounds), `missing_prefix`, `alpha_labels_unique`, `alpha_labels_prefix_free`, `typed_label_selects`. Native mirror: `test_live_set_equals_brute_force_prefix_filter_for_every_prefix`, `test_completed_code_jumps_to_its_owner_inside_the_document`. |
| 3 Untested Metal items | `test_overlay_aligns_below_heightmap_block_gaps`, `test_overlapping_badges_nearest_wins_across_flushes`, `test_badge_only_control_isolates_glyph_ink_with_custom_style_and_multibyte_keys`. |
| 4 Allocation collapsed into Overlay | `controller_init`, `glyph_create`, `overlay_emit`/`overlay_flush` return `.Allocation` for `text.Error.Allocation`. Tests: allocation sweep and `test_controller_init_reports_allocation_distinctly`. |
| 5 Weak Quint invariants | `await_clean` also requires empty `lv`/`sf`, `dp == us == 0`; `live_member` requires membership and rank order; `jump_member` requires membership in the fixture's targets. 22 named runs unchanged. |
| 6 Hygiene | `scan_targets` checks `out == nil` before `clear`; `collect` drops `s.scan` once choosing; `session_start` documents the retained `filter.user`; `controller_encode` cancels any stale active session; `label_encode` guards empty keys. |
| 7 Docs | This file and `tests.md` refreshed. |

### Round 2 test design notes

- **Overlap / nearest wins.** Harness A has 8 targets, harness B is the same text
  truncated to 5 targets at the same depth, so ranks 0..4 have identical codes and
  positions. A draws 3 far badges first (overlapping the near ones, asserted), then the 5
  nearest. The interior of each nearest badge must be pixel-identical between A and B,
  which fails if the overlap flush ever lets a far badge or its ink land on top.
- **Badge-only control.** Two harnesses, same text and keys: one with black ink, one with
  ink equal to the fill (invisible), so the second frame is badges only. The inked frame
  may differ only by darker pixels inside predicted badges; the control's unobstructed
  badge interiors are pure fill; both agree with the base outside badges. Custom fill and
  multibyte keys (`éñü`) are used.
- **Block gap.** Row 1 gets `above = 20`; row bands are asserted against
  `row * height_px + 20`, the gap pixel rows are asserted unchanged, and badges are
  checked with `check_overlay`.

## Files

| File | Contents |
| --- | --- |
| `values.odin` | Aliases that keep this package's public names for the value package `session/`. |
| `session/labels.odin` | constants, `Error`, `valid_scalar`, `keys_validate`, `label_depth`, `label_pow`, `label_encode`, `label_layout`. |
| `session/scan.odin` | `Kind`, `Target`, `Filter`, `Scan`, `scan_targets`, `char_matches`. Bounded max-heap ranking. |
| `session/session.odin` | IO-free `Session` reducer: `session_init/destroy/start/feed/cancel` and read accessors. |
| `controller.odin` (darwin) | `Controller` binding one `editor.Engine` and one prepared `metalview.View`: start, feed, cancel, sync, staleness, jump. |
| `overlay.odin` (darwin) | Label sprite cache, badge geometry, second Load/Store pass, `controller_encode`, `controller_frame_complete`. |
| `proofs/Verified.lean` | generator, depth and reducer proofs. |
| `session.qnt` | Quint model with named cases and invariants. |
| `replay/main.odin` | typed ITF replay driver over the production session. |
| `replay/replay_test.odin` | replay self-tests, including the deliberately altered row. |
| `tests/*.itf.json` | retained ITF regression traces (good trace and altered selection). |
| `*_test.odin` | portable tests (`labels`, `scan`, `session`, `differential`, `interval`, `helpers`) and darwin tests (`controller`, `overlay_metal`, `metal_harness`). |

## Behavior as implemented

- **Labels.** Keys are validated (strict UTF-8, at least two scalars, no repeats anywhere,
  including keys beyond the radix limit) and the first at most 4096 are copied as the radix.
  Fixed width `d` is the least `d >= 1` with `k^d >= n`, computed by dividing `n-1`. Rank
  `i` is its base-`k` code, most significant first. The default alphabet gives at most 3
  keys; radix 2 gives at most 12. All `n * d` digits are one contiguous `[dynamic]rune`.
- **Narrowing.** Two rank bounds, a consumed depth and a numeric prefix. A key outside the
  alphabet, or one whose interval starts at or past `n`, cancels. A complete code jumps.
  One survivor with an incomplete suffix stays pending. Narrowing allocates nothing.
- **Scan.** Per row, one decode pass over `document_line_text` records byte index and an
  independent scalar ordinal; offset is `document_line_range.from + index`. Rows run over
  `[row_from, min(row_to, line_count))`; the head is clamped with
  `document_clamp_char_boundary`. The final CR of a CRLF row is not searchable (rows that
  are followed by an LF); an isolated CR, including a CR ending the last row, is kept. Word
  uses `vim.is_word_char`, Line uses `vim.is_white_space` (both are the Rust-oracle
  classifiers already in the repo). Smart case matches uppercase ASCII for a lowercase ASCII
  query. Ranking is row distance, scalar-column distance, forward before backward,
  byte offset, with a heap of at most 4096 entries and a final in-place heap sort, so a
  nearest match found late is never dropped.
- **Session.** `Idle`, `Await_Query`, `Choosing`; results `Pending`, `Jump(byte)`,
  `Cancel(reason)`. Start Word/Line collects immediately (zero cancels, one jumps, many
  choose); start Char waits for one valid scalar. A caller-supplied `generation` must change
  on every mutation; a mismatch cancels with `.Stale`. Invalid scalars (surrogates, out of
  range) cancel. Feeding while idle returns `Cancel(.Idle)` and does nothing else.
- **Controller.** The host calls `controller_start(kind, params)`, `controller_feed(scalar,
  params)` (unhandled when idle), `controller_cancel` for Escape/blur/invalidate and
  `controller_sync(params)` after edits. Start requires `metalview.geometry_fresh`. A
  snapshot of engine revision, selection and placement (scroll, committed content,
  font size and generation, heightmap revision, resident window) is compared before every
  feed, before `controller_encode` draws and before a jump is applied. Only a fresh jump
  calls `editor.engine_set_selection` with both endpoints at the byte. No edit, no history.
- **Visibility.** The controller's row filter keeps rows whose f32 band
  (`metalview.row_band`) intersects content ∩ viewport ∩ target, and anchors whose
  `content.left + caret.x` lies in the half-open horizontal clip. `caret.x` comes from one
  `metalview.display_map_init` per scanned row (source row text, CRLF flag), the display
  byte from `display_of_source`, and `text.caret_at` on the view's own `row_line`. The
  stop is never converted back to a jump byte. Partial rows qualify; Word predecessors
  are evaluated outside the clip.
- **Overlay.** `controller_encode` calls `metalview.encode`, then (only while `Choosing`)
  builds badges for the live targets and opens a second Load/Store pass on the same
  command buffer and target. Targets are emitted farthest first, so the nearest wins any
  overlap; non-overlapping runs are batched, an overlap flushes the batch so text is never
  hidden under a later fill. Quads and glyph clips are the row intersection. Sprites are
  cached by suffix text (heap `Glyph`, stable `text.Line` address) and retired, not freed,
  while frames are outstanding. An overlay failure completes the base token with
  `ok = false` (metalview requests a redraw) and the host must discard the command
  buffer. `controller_frame_complete` pairs every returned token.
- **Ownership.** Callers own stable, non-copied `Session`/`Controller` values and supply the
  allocator; keys are copied; targets are `{byte, row, col, x}` values with no document
  pointer; `controller_destroy` cancels, drains the renderer queue, then frees the cache.
  Destroy before destroying or rebinding the engine or view.

## Proof scope

`proofs/Verified.lean` proves, for every `k >= 2` and every count `1 <= n <= 4096`
(`Hop.supported`): capacity `n <= k^depth`, `depth <= 12`, uniqueness of the codes, that no
code is a prefix of another (`prefix_free`, `no_proper_prefix`), and reachability
(`reach`): typing the code of rank `r` from the initial state never misses and ends in
`(d, r)` (the jump returns exactly rank `r`). Also: `decode ∘ encode = id`, digit bounds,
code length, minimal depth, the default-radix bound (`depth <= 3` for `k >= 16`), a digit
outside the alphabet always misses, and the zero/singleton cases.

Round 2 additions (written, unchecked by Lean in this session):

- `prefix_interval`: for any digit string the reducer accepts (`run ... = some (u, pre)`),
  `u` is its length, `pre` its decoding, and for every `r < n`, "the typed digits are a
  prefix of `enc k d r`" holds exactly when
  `pre*k^(d-u) <= r < min n (pre*k^(d-u) + k^(d-u))`. This is the identity that lets
  `session.odin` narrow with two bounds. `interval_equiv` is the `min`-free core and
  `suffix_of` shows the remaining suffix is the last `d-u` digits (length `d-u`, nonempty
  while `u < d`).
- `run_some`: everything `run` accepts has digits below `k`, depth not exceeded, and a
  nonempty prefix's first rank below `n`.
- `jump_sound` / `jump_in_bounds`: `run ... = some (d, r)` with `d >= 1` implies `r < n`
  and `keys = enc k d r`; indexing any target vector with bound `B` yields a member `<= B`.
- `missing_prefix`: no rank below `n` has the keys as a code prefix implies `run = none`.
- `alpha_labels_unique`, `alpha_labels_prefix_free`: uniqueness and prefix freedom hold
  for the displayed labels under any alphabet injective on `[0, k)`.
  `typed_label_selects`: typing the code of target `i` of an arbitrary vector selects it.

Not proved: native `uint` arithmetic, UTF-8 validation, scan semantics, freshness,
allocation and GPU behavior. The Odin counterparts of the reducer theorems are
`interval_test.odin` (brute-force prefix filter for every prefix over three alphabets and
many counts) and the Quint model, which computes live sets by filtering digits.

## Model and replay coverage

`session.qnt` is bounded: 5 fixture documents, head byte 0, alphabet `abc`, scalar ids 0..6
(6 is a surrogate), revision bumps up to 3. It covers init, restart, Word/Line/Char, query,
partial and complete matches, miss, idle feed, cancel, revision change in both active
phases, invalid scalar, a surviving singleton with an incomplete suffix, an immediate jump
and depth 1, 2 and 3. 22 named `run` cases and the `safe` invariant (Round 2 strengthened
`await_clean`, `live_member` and `jump_member`; the state variables, action inputs and
ITF layout are unchanged, so `tests/*.itf.json`, including the coordinator-fixed
`docFourCTest.itf.json`, still replay).

The replay drives the real `Session` plus a real `document.Document` only from the decoded
inputs and compares phase, kind, doc, generation, query, ranked targets, live targets,
suffix digits, depths, result and selection after init and every action. It does not drive
the Metal controller; controller behavior is covered by `controller_test.odin`.

## Known gaps

- `Placement` now includes viewport and logical size, so a host that changes only
  those (for example a split pane) cancels an active session even when the visible labels
  would not move. That is deliberate and conservative.
- The overlay test region prediction reuses the view's own row line and a freshly shaped
  suffix; it does not re-rasterize with an independent CPU renderer.
- `engine_set_doc` with equal text is asserted to bump the engine revision (design
  requirement); if the engine does not, `test_edits_scroll_resize_and_invalid_input...`
  reports it.
- `Style` keys that are control or hard-break scalars fail at sprite shaping with
  `.Overlay`, not at `session_init`.
- IME composition and host shortcut routing are the host's responsibility.

## Commands to run (from the repository root)

```sh
mise exec -- odin check odin/hop -vet -no-entry-point
mise exec -- odin test odin/hop -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/hop-tests
mise exec -- .raven/raven lean prove odin/hop/proofs/Verified.lean
mise exec -- .raven/raven quint check odin/hop/session.qnt
mise exec -- quint test odin/hop/session.qnt --backend typescript --out-itf '.raven/hop-session-{test}.itf.json'
mise exec -- quint run odin/hop/session.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345
mise exec -- odin build odin/hop/replay -vet -vet-packages:main,hop -out:.raven/hop-replay
mise exec -- odin test odin/hop/replay -vet -vet-packages:main -out:.raven/hop-replay-tests
.raven/hop-replay .raven/hop-session-*.itf.json odin/hop/tests/jump-immediate.itf.json odin/hop/tests/docFourCTest.itf.json
RAVEN_RUNNER=odin/hop/replay mise exec -- .raven/raven quint test odin/hop/session.qnt safe 100 60 12345
```

The replay uses `package main`; the `odin test` for it needs `-vet-packages:main` as shown.
Record each foreground exit status and complete log path under `.raven`. Metal tests need a
GPU; run them on the macOS host, not in a sandbox without a Metal device.
