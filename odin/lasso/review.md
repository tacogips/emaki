# Document-surface lasso: independent review

## Verdict

**APPROVE (no blocking defects; 6 minor non-blocking findings).**

The headless `odin/lasso` package, its `odin/lasso/layout` adapter, Lean proofs (`proofs/Lasso.lean`), Quint model (`session.qnt`), and ITF replay (`replay/main.odin`) satisfy `design.md`, preserve full signed `i32` geometry and UTF-8 document semantics without whitespace trimming, enforce revision coherence before every read, maintain clean ownership and atomic error rollback, and keep `odin/lasso` and `odin/lasso/replay` free of `rich_layout`, Metal, and AppKit. All verification checks — including the previously uncompiled `differential_test.odin`, the Rust parity oracle (8,192 polygons and 4,520 UTF-8 ranges in both default and `-o:speed` builds), Lean axiom audit, Quint simulation, and 110 ITF trace replays — ran to completion and passed.

---

## Verification evidence

All commands ran in the foreground from the repository root with generated artifacts kept under `.raven/`.

| Check | Exit | Complete log | Key result |
| --- | --- | --- | --- |
| `mise run test:lasso` | `0` | `.raven/lasso-review/test-lasso.log` | Rust oracle matched 8,192 polygons & 4,520 UTF-8 ranges (`-o:none` & `-o:speed`); `deps.py` clean for `odin/lasso`; Lean `Lasso.lean` axiom audit ok (279 decls, 125 theorems, standard axioms only); `replay` tests 2/2; Quint `check` + 10/10 named `*_run` traces replayed (`leaks=0 bad_frees=0`); 100 generated traces replayed (`leaks=0 bad_frees=0`); 1,000 Quint simulations (`[ok] No violation found`, seed `12345`); `odin/lasso` 41/41 tests & `odin/lasso/layout` 7/7 tests in both `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` |
| `deps.py` (`odin/lasso`, `odin/lasso/replay`, `odin/lasso/layout`) | `0` | `.raven/lasso-review/extra-checks.log` | `odin/lasso` → `{odin/lasso}`; `odin/lasso/replay` → `{odin/lasso, odin/lasso/replay, vendor/raven/quint-odin}`; `odin/lasso/layout` requires `odin/rich_layout` |
| `otool -L .raven/lasso-review/replay` | `0` | `.raven/lasso-review/extra-checks.log` | Links only `/usr/lib/libSystem.B.dylib` (no Metal, AppKit, or CoreText) |
| Tamper check (`altered-selection.itf.json`) | `1` (expected) | `.raven/lasso-review/extra-checks.log` | Fails at step 3 (`release`), `STATE_MISMATCH`, `field s.ev.sel: expected 2 actual 1` |
| `-vet -strict-style` (`odin/lasso`, `odin/lasso/replay`) | `0` | `.raven/lasso-review/extra-checks.log` | 41/41 core tests and 2/2 replay tests pass cleanly |
| `-vet -strict-style` (`odin/lasso/layout`) | `1` | `.raven/lasso-review/extra-checks.log` | Fails only in pre-existing upstream packages (`odin/justify/pretty.odin:59`, `vendor/gekko/text/line.odin:196`), not in `odin/lasso/layout` |

---

## Independent audit summary

### 1. Functional parity and intentional semantic improvements

Checked against `.raven/reference/lasso/{lasso,lasso_overlay,lasso_surface}.rs` and `odin/rich_layout/{types,clip,build}.odin`:

- **Oracle contract (`geometry.odin`, `sentence.odin`):** Exports the exact fixed signatures `Point`, `Box`, `overlaps`, and `expand_sentence`.
- **Geometry (`geometry.odin`):** Matches Rust `cross`, `on_segment`, `intersects`, `inside`, and `overlaps` witness-for-witness (4 raw corners, truncating integer center via `i64`, vertex-in-closed-box, and edge-edge intersection). Operands widen to `i128` before subtraction/multiplication; orientation signs (`-1/0/1`) are multiplied rather than raw determinants. Reversed raw boxes and inclusive boundary touches match Rust verbatim; polygons with `< 3` points return `false`. O(vertices) time, O(1) scratch, zero allocations.
- **Sentence expansion (`sentence.odin`):** Matches Rust `expand_to_sentence` terminator set (`.`, `!`, `?`, `。`, `！`, `？`, `\n`), byte-flooring, reversed-span collapse at `floor(from)`, and EOF rules without trimming or normalizing whitespace. Malformed UTF-8 returns `(0, 0)` without trapping or looping. O(n) time, O(1) scratch, zero allocations.
- **Extraction (`extract.odin`):** Preserves target order, first-hit block grouping, media order and duplicates, independent text/media namespaces, crop enclosure over all hits (absent iff no hits), single-LF joining (including empty groups), and atomic failure on missing hit blocks, duplicate hit block IDs, invalid UTF-8, overflow, or OOM. Deliberately fixes Rust's raw reversed-span aggregation by collapsing each span at its start (`max(t.from, t.to)`) before merging into the block envelope.
- **Controller & input (`controller.odin`, `input.odin`):** Matches the 2-tick deadline, publish-without-tick-spend, silent replacement of `Drawing`, `Stale_Layout` cancellation on replacing `Pending`, `Invalid_Polygon` on `< 3` samples, and `Escape` cancellation. Improves on Rust by making completion (`emit`, `attempt`) private, enforcing `frame.revision == snapshot.revision` before every read (including media-only and empty selections) with explicit `Maybe` absence distinct from revision `0`, tagging delayed callbacks with monotonically increasing non-wrapping stroke tokens, and using exact `v - trunc(v)` half-away-from-zero rounding with saturation and non-finite rejection.
- **Layout adapter (`layout/adapter.odin`):** Maps `rich_layout.Target` (`.Text` → `.Text`, `.Block` → `.Media`) using `rich_layout.to_hit_box` (saturating `x+w`, `y+h`) and preserves `snapshot_to_targets` block-local byte offsets verbatim without subtracting block starts again.

### 2. Proof and model correspondence

- **Lean (`proofs/Lasso.lean`):** All 34 user-written theorems (125 audited theorem declarations total) verify with zero `sorry`/`admit` and standard axioms only. Covers `i32` difference/product/`2*D^2` determinant bounds and `i128` headroom, `D^2` attainment and `i64` insufficiency, truncating center bounds, inclusive segment endpoints/point segments, short-polygon exclusion, media provenance, crop enclosure and absence-iff-empty, reversed-span envelope, scalar boundary flooring/monotonicity, left/right scan bounds and byte-level enclosure, and a reduced `publish`/`tick`/`start` controller model (revision agreement, publish-miss state preservation, obsolete-token silence, emit-once, `ticks <= 1`, token monotonicity). See Finding 4 for scope boundaries.
- **Quint & replay (`session.qnt`, `replay/main.odin`):** `session.qnt` encodes `Idle`/`Drawing`/`Pending`, `safe` invariants (`phase_ok`, `idle_clean`, `draw_ok`, `pend_ok`, `hist_exact`, `ev_shape`, `emit_coherent`, `tok_isolated`, `old_silent`, `only_pending_cancels_on_start`), and all 10 required named `*_run` scenarios. `replay/main.odin` drives the production controller solely from decoded action inputs, exercises real extraction over two revision fixtures (`"One."` vs `" Dos."`), checks every observable field and per-token terminal history, and rejects tampered expected states (`altered-selection.itf.json`).

### 3. Ownership, allocator discipline, and package boundaries

- All allocations use explicit checked allocators (`alloc_n`, `make` with overflow checks). No implicit `temp_allocator` is used in production code.
- `Selection` stores its allocator and frees all owned slices in `selection_destroy` (idempotent zeroing); `Controller` frees `points` on every terminal `retire`, replacement, and `controller_destroy`; `lasso_layout` frees converted target buffers via `defer` before returning.
- Allocation-failure sweeps (`extract_test.odin`, `controller_test.odin`, `layout/adapter_test.odin`) fail every allocation index once and assert zero leaks (`live == 0`), atomic prior-state preservation (including release endpoint rollback so retry appends once), and clean resubmission.
- Package boundaries verified with `deps.py` and `otool -L`: headless core and replay have zero dependency on `rich_layout`, `vendor/gekko`, Metal, or AppKit.

---

## Actionable findings (all minor / non-blocking)

1. **`lasso_layout.tick` is untested (`odin/lasso/layout/adapter_test.odin`)**
   - `layout/adapter.odin` exports `tick` (`adapter.odin:127-146`), but `adapter_test.odin` only calls `release` and `publish`. Duplicate `release` zero-allocation behavior (`adapter.odin:93-95`) is also not directly asserted.
   - **Action:** Add adapter tests exercising `lasso_layout.tick` (emission on tick 1/2, `Stale_Layout` on second unavailable tick, obsolete-token zero-allocation guard, and OOM retry preserving tick budget) and duplicate `release` with a fail-at-1 allocator.

2. **Differential extraction test does not verify text group IDs or order (`odin/lasso/differential_test.odin:240`)**
   - `extraction_matches_reference_hits` states it checks "hit membership, order, media identifiers and crop", and `tests.md:42` repeats this, but line 240 only asserts `(texts > 0) == (len(sel.ranges) > 0)` rather than checking the distinct hit text block IDs and their first-hit order in `sel.ranges`. (Block order `9, 2` is still covered by `extract_test.odin:interleaved_blocks_media_gaps_and_crop`.)
   - **Action:** Compute the reference first-hit distinct text block ID list in `extraction_matches_reference_hits` and assert `len(sel.ranges)` and `sel.ranges[k].id` match it.

3. **Minor test-coverage gaps against `design.md` acceptance matrix**
   - `sentence_test.odin:158-174` (`long_adversarial_scans_are_linear_and_terminate`) does not wrap `context.allocator` in a counting/failing allocator to assert zero allocations during `expand_sentence` (confirmed zero-alloc by inspection).
   - `controller_test.odin:493-498` and `token_exhaustion_is_atomic` test failed `controller_start` replacement only from `Idle` and `Drawing`, not from `Pending` (verifying no premature `Stale_Layout` event is returned and the `Pending` stroke remains intact).
   - No test destroys `Controller` *before* inspecting an emitted `Selection` to exercise independent output lifetime (`controller_test.odin` destroys `ev.selection` first due to LIFO `defer`).
   - **Action:** Add those three focused assertions in `sentence_test.odin` and `controller_test.odin`.

4. **Lean proof scope boundaries (`odin/lasso/proofs/Lasso.lean`)**
   - In §4 (`Lasso.lean:369-393`), `rightScan_bounds` proves `i ≤ rightScan ... ≤ m` (sufficient for `expand_bounds` and `expand_bytes`), but does not prove the terminator-stop / EOF-reachability property analogous to `leftScan_clean` (`Lasso.lean:345-362`).
   - In §5 (`Lasso.lean:436-594`), the controller model is reduced to `publish`, `tick`, and a simplified `start`; it omits `release`, `escape`, and `start`'s `Stale_Layout` cancellation of `Pending` (those transitions are verified in `session.qnt` + ITF replay).
   - **Action:** Optionally add `rightScan_stops_at_terminator_or_eof` and extend §5 with `release`/`escape` if stronger static coverage is desired; otherwise document the exact scope in `implementation.md` (mostly already noted).

5. **Minor defensive-coding and allocation-avoidance improvements (`extract.odin`, `layout/adapter.odin`)**
   - `extract.odin:153-157` counts `media_hits` in an `else` branch of `if t.kind == .Text`, whereas `extract.odin:254` fills `media` only for `t.kind == .Media`. Using an exhaustive `switch t.kind` (or rejecting invalid enum values as `.Invalid_Data`) eliminates any possible mismatch on corrupted input.
   - `layout/adapter.odin:70-80` (`surface_for`) allocates and converts `src.targets` even when `snap` is `nil` or `src.revision != snap.revision` (or `release` has `< 3` samples), work that `controller` immediately discards as unavailable. Short-circuiting conversion on absent/mismatched snapshots avoids unnecessary allocations on retry storms.

6. **Stale documentation (`odin/lasso/tests.md`, `odin/lasso/implementation.md`)**
   - `tests.md:5-11` still states "No test was compiled or run" and lists `odin test odin/lasso/layout -vet -strict-style` (`tests.md:55`), which fails on pre-existing upstream packages (`odin/justify/pretty.odin:59`, `vendor/gekko/text/line.odin:196`) rather than `odin/lasso/layout`.
   - `implementation.md:14` reports 38 core tests; after `differential_test.odin` was added there are 41 core tests.
   - **Action:** Update `tests.md` and `implementation.md` with the verified run status, updated test count (41 core + 7 layout + 2 replay), and the working `layout` test invocation (without `-strict-style`, matching `mise.toml`).
