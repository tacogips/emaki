# Review: `odin/document_host`

**Verdict: Approved (`approved: true`)**

## Scope, baseline, and verification evidence audited

- **Git baseline & working tree**: Audited `integration/document-host-merge` at `83cc014` (`HEAD`) against `854cd7b` (`origin/migration/odin`). Working tree is clean. The full diff (`854cd7b..83cc014`, 58 files) spans 54 files under `odin/document_host/`, 3 workflow/evidence files under `.riela/workflows/document-host/` (`README.md`, `evidence.py`, `test_evidence.py`), and 1 disclosed 10-line addition in `odin/document_view/snapshot.odin`.
- **Fresh verification transcript audited**: `.raven/document-host-workflow.log` (7,054 lines, exit `0`) runs `mise run build:port-raven` (exit `0`) followed by `mise exec -- python -B odin/document_host/check.py`, mirroring `.raven/document-host-4i26b57k/commands.log` (7,046 lines) line-for-line.
  - **Freshness**: All files under `odin/document_host/`, `odin/document_view/snapshot.odin`, and `.riela/workflows/document-host/` have modification times `<= 2026-12-18 08:28:39 +0900` (`HEAD` commit `83cc014` at `08:28:56 +0900`), strictly before `commands.log` creation (`08:29:02`) and completion (`09:04:14`).
  - **Completeness**: Trailing manifest reports `status: "complete"`, `commands: 155`, `pending: []`, `skipped: []`, and all 12 required groups in `passed` (`lean`, `vectors`, `odin test`, `example`, `deps`, `quint`, `replay`, `publication_replay`, `interaction_replay`, `mutations`, `allocation`, `native_render`). All 155 commands exited with their expected statuses, and `.riela/workflows/document-host/evidence.py` `audit()` passes on the transcript.
- **Proofs, vectors, tests, replay, mutations, allocation, and native evidence in the fresh log**:
  - **Lean & vectors**: `odin/document_host/proofs/Verified.lean` compiles with `-DwarningAsError=true`; 56 theorems audited with only `propext`, `Classical.choice`, and `Quot.sound`. `odin/document_host/proofs/Oracle.lean` emits 597 vectors across all 9 families (`checked=81`, `fit=240`, `stack=20`, `floor=13`, `count=27`, `admission=48`, `window=156`, `inter=8`, `stop=4`), cross-checked in Python and matched in Odin (`-o:none` and `-o:speed`).
  - **Headless & example**: 135 headless tests pass in both `-o:none` and `-o:speed` with `-vet`, `ODIN_TEST_TRACK_MEMORY=true`, and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. `odin/document_host/example` passes in both modes with `example: ok`, `leaks=0 bad_frees=0`, and `otool -L` within the macOS system allowlist.
  - **Dependencies & upstream reproductions**: `deps.py` passes exact directory closures for `odin/document_host` and `odin/document_host/replay`, allowlists plus required directories for `odin/document_host/native` and `odin/document_host/example`, recursive direct-import scans, `tests/gpu_boundary.py` (`0` native GPU references), and both executable upstream reproductions in `odin/document_host/upstream` (2/2 tests in both modes, memory-tracked).
  - **Quint & replay**: Rust evaluator traces replayed with `leaks=0 bad_frees=0` in both `-o:none` and `-o:speed` for `input` (110 traces, 4,090 steps, 4 invariant witnesses), `publication` (117 traces, 4,108 steps), and `interaction` (104 traces, >4,000 steps), with corrupt-trace and cross-feed rejections verified.
  - **Mutations**: All 29 mutation checks rejected with clean baselines and exact predicted diagnostics (16 single-change native/geometry/window/vim mutants, 3 input replay × 2 modes, 1 publication replay × 2 modes, 2 interaction replay × 2 modes, and 1 native selection-background GPU readback mutant).
  - **Allocation**: `allocation_fault_sweep_every_ordinal` reaches and surfaces `52/52` ordinals with `oom=52 leaks=0 bad_frees=0` in both `-o:none` and `-o:speed`.
  - **Native render & window smoke**: 17/17 native tests pass inline on the main thread with Metal API Validation Enabled and memory tracking in both `-o:none` and `-o:speed`, including settlement replay (`104` traces, `5,015` steps) and 1x (`200x100`, `ink=2923`, `highlight=732/960`) / 2x (`400x200`, `ink=9603`, `highlight=3212/3840`) readbacks. `odin/document_host/native/smoke` passes in both modes (`frames=3 submitted=3 completed=3 resizes=2`, `native callbacks=8 direct_dispatches=9 synthetic_stimuli=5`, `leaks=0 bad_frees=0`).

---

## Verification of prior rejection findings and audited boundaries

1. **Prior Finding 1 (`surface_prepare_warm` failing with `.Layout` after `host.search` / `invalidate` / `invalidate_rows`) — Resolved**:
   - `odin/document_host/native/published.odin:469-622, 659-669` gates warm fast-reuse on `host.row_ticket(s.host) == s.layout.ticket` both at entry and inside `surface_prepare_warm`, declines with `handled = false` without calling `fail_published` when `host.media_slots` or `host.scroll_top` reports unavailable, and stages owned `raw_owned`/`clip_owned` media slices locally so they swap into `Surface` only after `host.publish` succeeds (freeing them on `.Needs_Layout` fallback or error).
   - Verified by `odin/document_host/native/surface_test.odin:814-862` covering `host.search`, identical-query `host.search` no-op, `host.invalidate`, `host.invalidate_rows`, live `host.frame` stamps, unchanged `fast_reuses`, and GPU readback of searched text.

2. **Prior Finding 2 (Scale-only `surface_resize` bypassing `host.configure` and geometry-epoch retirement) — Resolved**:
   - `odin/document_host/native/surface.odin:162-175` detects `geometry_changed := s.has_metrics && (s.width != width || s.scale != scale)` and calls `dh.configure(...)` immediately for valid positive dimensions, retiring the live `Host` stamp and incrementing `s.row_revision` (`odin/document_host/publication.odin:39-46`). `odin/document_host/native/published.odin:660` requires `s.scale == s.warm_scale` for the warm fast path; the cold path retains logical line plans by exact shape key with no reshaping (`shaped_lines` unchanged).
   - Verified by `odin/document_host/native/surface_test.odin:868-917` covering `1x -> 2x` immediate retirement (`!host.frame(old_stamp)`), advancing `stamp.revision`, unchanged `shaped_lines`, 2x readback, same-scale non-retirement, `2x -> 1x` retirement + 1x readback, and width-only resize immediate retirement.

3. **Prior Finding 3 (`line_selection_backgrounds` dropping whitespace-only selections) — Resolved**:
   - `odin/document_host/native/published.odin:413-435` replaces the dead `{x, x}` stop emission with positive intervals `{min(a.x, b.x), max(a.x, b.x)}` over adjacent visual-x-ordered `row.positions` pairs whose `[min(a.offset, b.offset), max(a.offset, b.offset))` overlaps `[seg_from, seg_to)` and `hi_x > lo_x`, which then pass through the visual-interval merge loop.
   - Verified by `odin/document_host/native/surface_test.odin:923-1026` covering unforced `"a \tb"`, deterministically glyphless (`ime.glyphs = nil`) space+tab/space-only/whole-row/empty selections, and a real shaped mixed RTL/LTR row (`"abc אבג def"`) asserting strictly disjoint visual-x-ordered rects with a real gap for `0..8` and a single merged rect for `0..3`.

4. **Prior Finding 4 (O(N)/O(M) scans on warm republish) and shared row-window boundaries (`83cc014`) — Resolved**:
   - `odin/document_host/geometry.odin:101-130` provides the shared half-open binary search `row_window_yh` (`bands[mid].y + bands[mid].h > clip_top` and `bands[mid].y < clip_bottom`, returning `(0, 0)` on empty/inverted/NaN clips) used by `row_window` (`Band`), `row_window_rows` (`Stored_Row`, `odin/document_host/publication.odin:255-257`), and cold native projection (`Row`, `odin/document_host/native/published.odin:904-959`), writing directly into `geo_rows[ri2 - vf]` with no temporary band copy or visible-index slice.
   - `slot_window_rows` (`odin/document_host/publication.odin:271-295`) and `visible_slot_window` (`odin/document_host/native/published.odin:275-310`) binary-search snapped slot bands (`ceil(slot.y - scroll)`) in O(log M) with matching half-open boundary semantics; `visible_line_window` (`odin/document_host/native/published.odin:78-107`) binary-searches retained line tops/heights in O(log N); `sorted_elements_cached` (`odin/document_host/native/published.odin:246-269`) sorts rich elements once per `(source_epoch, version)` and frees on `surface_detach`/`surface_destroy`; `marker_first_after`/`marker_overlaps` binary-search markers in O(log E).
   - Verified by `odin/document_host/counterexample_test.odin:356-461` (brute-force equivalence over 600 rows, fractional-scroll snapped slots, empty/inverted/NaN/touching clips, and `Band`/`Row`/`Stored_Row` equivalence), `odin/document_host/native/surface_test.odin:1039-1115` (`warm_prepare_large_tail_zero_work` across a 600-line tail with 8 alternating scroll/selection republishes and `visible_slot_window` cut checks), Lean boundary theorems (`windowSpec_no_bands`, `windowSpec_length_le`, `window_clamp_bounds`), and four dedicated mutants in `odin/document_host/check.py:545-558` (`row_window_rows_touching_top`, `row_window_rows_touching_bottom`, `slot_window_rows_touching_top`, `slot_window_rows_touching_bottom`).

5. **`odin/document_view/snapshot.odin` (`+10` lines, `stroke_segment`) — Audited**:
   - Pure read-only value accessor returning consecutive `lasso.Point` values from `lasso.controller_points(&v.s.ctl)` without lending mutable storage.
   - Guards `v == nil || v.s == nil || index < 0` and `index >= len(points) - 1` before indexing `index + 1` (overflow-safe even at `max(int)`, and returns `false` on `0`/`1` points or after `lasso.retire` clears `points`/`count`). Explicitly disclosed in `odin/document_host/implementation.md:6-9` and covered by `odin/document_host/lasso_test.odin:17-43` and `odin/document_host/native/render_test.odin`.

---

## Non-blocking limitations and follow-ups

- **Package-scoped gate vs. repository suite**: `odin/document_host/check.py` is package-scoped and does not run repository-wide `mise run test`. Because `odin/document_view/snapshot.odin` gained `stroke_segment`, running `mise run test` during branch integration remains a standard integration check (the added proc is purely additive and exercised through `odin/document_host`).
- **`surface_set_fit` and zero-pane resize retirement (`odin/document_host/native/surface.odin:166, 181-186`)**: `surface_set_fit` clears `s.has_stamp` (so `Surface` forces a cold reconfigure on the next `surface_prepare_published`), but unlike `surface_resize` on width/scale changes it does not immediately call `dh.configure` or clear `s.prepared` to retire `host.frame(old_stamp)` before the next prepare. Similarly, resizing to a zero dimension (`width == 0 || height == 0`) suspends `Surface` publication and preserves the last positive DV viewport (`design.md:87`), without calling `dh.invalidate` on `Host`.
- **Platform query slot scan (`odin/document_host/native/published.odin:1338`)**: `surface_bounds16` scans `slots` linearly with `byte_to_units16` per slot to match exact marker ranges during AppKit `firstRectForCharacterRange:` queries (not on the warm scroll/selection/republish path).
- **Single-line height cap (`odin/document_host/native/published.odin:768`)**: Per-line `rich_layout.build` uses a local viewport height of `1 << 20` points; a single logical line exceeding that height fails closed.
- **Doc status text**: `odin/document_host/implementation.md:161-199` and `odin/document_host/tests.md:25-170` still note results as "pending verify" from before the fresh 155-command run, and `odin/document_host/review.md` reflects an older rejection until replaced with this review.

---

## Final verdict

**APPROVED** — All four prior blocking findings, the `83cc014` shared row-window boundary refactor, and the disclosed `odin/document_view/snapshot.odin` accessor are verified against `odin/document_host/design.md`, `odin/document_host/proofs/Verified.lean`, and the fresh 155-command `.raven/document-host-workflow.log` (`status: "complete"`, exit `0`). No blocking defects remain.

## Wrapped row viewer mapping for interaction.rs

This section maps a new test and records no verdict. `tests/document_viewer/wrapped_anchor_test.odin` runs the real unattended viewer on a 40 paragraph Japanese and astral document that wraps each paragraph into several rows. It finds the first two wrap starts by clicking down the left edge, then checks each `selectedRange` and copy against a UTF-16 slice cut from the fixed text.

| Rust outcome (`interaction.rs`) | Odin check |
|---|---|
| `mouse_down` anchors on the wrapped row | click at the row start reads the wrap start location |
| `mouse_move` drag, within and across wraps | row drag stays inside the row and a cross-row drag starts at 0 and reaches the next wrap |
| Shift-click extends from `engine.selection().anchor` (`mouse_down`, lines 74 to 83) | `surface_pointer` in `odin/document_host/native/surface.odin` now reads the anchor from the assigned Host selection snapshot, converted to UTF-16 units, not from the drag flag that Up clears. The test runs Down-Up on the first wrapped row, then Shift Down-Up on the second and expects the first row start as the range start and a range reaching the second wrap. It also runs a reversed Shift-click above the anchor (range ends at the anchor), a Shift-click after a keyboard Shift-Right selection (anchor kept) and a Drag phase after release that leaves the selection unchanged. Media slot Shift-clicks use the same anchor source. Copy compares each range to a UTF-16 slice |
| Shift-Right takes one scalar | copy equals the scalar at the wrapped start, one or two UTF-16 units |
| Command-J hop and label keys | the jump lands within 24 units of the wrapped caret |
| read-only edit attempts | insertText, setMarkedText, unmarkText, Delete and Return keep the range, leave no marked text and Select All copies the whole document |
| `scroll` | a scrolled top row reads a later range and scrolling back restores location 0 |

Two further tests in the same file use a real `native.Surface` without a window or GPU and a local copy sink. `surface_shift_click_extends_from_assigned_anchor_and_rejects_stale_layout` uses three fixed rows and runs Down-Up then Shift Down-Up (forward, reversed, after a keyboard Shift-Right), a Drag after Up that leaves the selection unchanged, and `invalidate_rows` between a completed click and the Shift press: the press returns `Needs_Layout`, keeps the selection and does not take focus, and after `surface_prepare_published` the same Shift press extends from the original anchor. `surface_shift_click_on_media_markers_uses_assigned_anchor` covers text then Shift on a marker slot (forward), marker then Shift on the first marker (reversed), marker then Shift on text, and a Drag after release, comparing selection and copied text with the fixed marker range.

Scrolling between a click and a Shift-click on the real Surface is not exercised here and stays unchecked. The tests were written without a run. The verification gate owns its result. Hop target choice on a wrapped row is bounded, not matched to an exact word.
