# Review: `odin/pdf_source` (Round 2)

## Verdict: Approved (with Non-Blocking Follow-ups: N1, N4)

Round 2 resolves **both blocking findings (B1, B2)** as well as **N2** and **N3**, preserves the frozen public surface and coordinator oracle compatibility, and passes every native, formal, replay, mutation, tamper, and cross-framework check cleanly:

- `odin check odin/pdf_source -vet -no-entry-point` and `odin check odin/pdf_source/fixture -vet -no-entry-point` pass cleanly (exit 0).
- `odin test odin/pdf_source -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` passes **62/62 tests** (up from 59 after adding `sweep_test.odin`) across 10-thread debug, 1-thread debug, and 10-thread `-o:speed` runs with zero leaks and zero bad frees.
- `proofs/Pdf.lean` verifies cleanly (`177 declarations, 102 theorems`, standard axioms only).
- `pdf.qnt` typechecks cleanly; all 4 fixed `*_run` scenarios pass and replay cleanly; `--mutate` exits 0 (mutant rejected) on **every** `*_run` trace including `lease_close_run`; malformed `fail` inputs (`"bogus"` / `"invalid"`) are rejected with nonzero exit in `acquire_text`, `acquire_images`, and `render`; and 100 seeded 60-step Raven traces (`seed=12345`) pass `safe` and replay against the real package.
- `mise run test:pdf-source` passes end-to-end (exit 0), including the coordinator's Swift/Odin oracle (`tests/pdf_oracle/check.py`, matching 8 native CoreGraphics rasters byte-for-byte in `-o:none` and `-o:speed`), `test:pdf-replay` (rejecting 4 state corruptions and 3 invalid failure modes plus 100 seeded traces), Lean proof audit, and debug/speed Odin test suites.
- `otool -L` confirms linkage strictly to Apple system frameworks (`CoreFoundation`, `CoreGraphics`, `Foundation`, `PDFKit`, `libobjc`, `libSystem`), with no C shim, Hayro, Rust runtime, Lean runtime, or external dependency.

**N1** (encrypted/locked PDF fixture + `Open_Error.Locked` test) and **N4** (four targeted test tightenings) remain open as **non-blocking** follow-ups and are explicitly tracked below as well as in `implementation.md` and `tests.md`.

No code, proof, test, or build file was edited during this review; only `odin/pdf_source/review.md` was written (all generated binaries, traces, and complete logs are under `.raven/`).

---

## Round 2 Finding-by-Finding Recheck

### B1 — Resolved & Verified: Swallowed `.Out_Of_Memory` in `text.odin` and fresh-source text initialization sweeps

- **Status:** **Resolved & Verified**
- **Recheck against current files:**
  - `odin/pdf_source/text.odin:481-490`: `text_layer_lease` now starts `words` at capacity 0 (`make([dynamic]page.Word_Box, 0, 0, allocator)`), checks `len(lines) > max(int) / size_of(Block_Meta)` returning `.Overflow`, and binds and checks `metas, merr := make([dynamic]Block_Meta, 0, len(lines), allocator)` returning `{}, false, page.resource_from_alloc(merr)` on failure.
  - Audited every `make`, `new`, and `append` across all 7 production files (`source.odin`, `geometry.odin`, `utf.odin`, `native.odin`, `render.odin`, `text.odin`, `images.odin`): every non-zero-capacity `make`, every `new`, and every `append` checks and propagates `Allocator_Error`.
  - `odin/pdf_source/testutil_test.odin:87-93`: `expect_sweep_class` asserts `Resource_Error.Out_Of_Memory` whenever `counting.count >= fail_at` and `.None` below `fail_at`, preventing swallowed refusals from silently terminating a sweep early. Applied in `source_test.odin:330, 345, 360, 375` and `differential_test.odin:519`.
  - `odin/pdf_source/sweep_test.odin:15-146`: adds 3 new tests exercising fresh-source text initialization and fallback vs failure classification:
    - `text_layer_sweep_every_ordinal_on_a_fresh_source`: opens a fresh `Source` per `fail_at` (`1..=400`), so lazy PDFKit creation runs inside the swept call; asserts `expect_sweep_class`, zero published state on `.Out_Of_Memory`, zero live allocations (`counting.live == 0`), subsequent recovery on the same source (confirming OOM is never cached as `KIT_UNAVAILABLE`), `finished`, and `last > 8` (confirming the sweep reaches `Block_Meta`, `word_spans`, `span_words`, `Layer_Owner`, `backing`, `blocks`, and `words`).
    - `page_and_match_text_sweeps_every_ordinal_on_a_fresh_source`: sweeps `extract_page_text`, `locate_text`, and `extract_region_text` on a fresh `Source` per ordinal with `expect_sweep_class` and zero leaks.
    - `pdfkit_unavailability_is_a_fallback_not_a_failure_at_every_ordinal`: sets thread-local `hooks.fail_kit_create = true` across `fail_at in 0..=12` on fresh sources and confirms `page_source_text_layer`, `extract_page_text`, and `locate_text` return absence with `Resource_Error.None` and `counting.count == 0` (cleanly separating designed fallback from allocation failure).
  - All 62 tests pass in 10-thread debug, 1-thread debug, and 10-thread `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- **Minor non-blocking polish:** `source_test.odin` (`open_bytes`, `render`) and `differential_test.odin` (`image_region_allocation_failures_leave_no_partial_owner`, `open_allocation_failures_across_a_multipage_document`) do not yet call `expect_sweep_class`, `source_test.odin:326` does not assert `finished`, and `pdfkit_unavailability_is_a_fallback_not_a_failure_at_every_ordinal` does not also call `extract_region_text` alongside the other three text calls (though `region_text` returns `"", false, .None` immediately on `pg == nil` before any allocation).

### B2 — Resolved & Verified: Replay runner `--mutate` and malformed `fail` rejection

- **Status:** **Resolved & Verified**
- **Recheck against current files:**
  - `odin/pdf_source/replay/main.odin:343-349, 375-377, 495-497`: `valid_fail` strictly accepts only `"none"` or `"oom"` in both `acquire` (`acquire_text`, `acquire_images`) and `act_render` (`render`), printing `malformed fail input <val>` and returning `false` (exit 1) on any other string. Non-`acquire`/non-`render` actions always set `s.fail = "none"`, so `str_is(rs, "fail", s.fail)` (`replay/main.odin:660`) rejects malformed `fail` values on all other operations too.
  - `odin/pdf_source/replay/main.odin:668-673, 719-726`: `--mutate` corrupts observed `tok_n` (`tok_n += 1`) on the first row after `init`, ensuring every non-trivial trace exercises mutation rejection.
  - Verified directly:
    - `.raven/pdf-r2-replay --mutate` exits **0** (`mismatch tok expected map[#bigint=0] actual 1` -> `The mutated expected value was rejected`) on all 4 named runs: `lease_close_run`, `reopen_run`, `cancel_bounds_run`, and `failed_open_run`.
    - Direct malformed-`fail` traces (`fail = "bogus"` in `acquire_text` and `render`) exit **1** with `malformed fail input bogus`.
    - `mise run test:pdf-source` runs the coordinator's `tests/pdf_oracle/replay.py`, reporting `Rejected 4 state corruptions and 3 invalid failure modes` (`acquire_text`, `acquire_images`, `render`).

### N1 — Open (Non-Blocking): Missing test coverage for `Open_Error.Locked` (`design.md:276`)

- **Status:** **Open (Non-Blocking)** — openly disclosed in `implementation.md:33` and `tests.md:115`.
- `source.odin:164-167` implements `CGPDFDocumentIsEncrypted(st.doc) && !CGPDFDocumentIsUnlocked(st.doc)` returning `.Locked, .None` with full cleanup (matching `cg_pdf.rs:160`), but no deterministic encrypted/locked in-memory PDF fixture exists yet in `fixture/fixture.odin`.
- **Optional follow-up:** Add a minimal `/Encrypt` Standard security handler fixture (verified against CoreGraphics) and assert `Open_Error.Locked`, `res == .None`, `s.state == nil`, and `counting.live == 0`.

### N2 — Resolved & Verified: Replay build `-vet` flag and documentation alignment

- **Status:** **Resolved & Verified** (with minor doc note).
- `design.md:301` and `implementation.md:58` now document `mise exec -- odin build odin/pdf_source/replay -vet -vet-packages:main -out:.raven/pdf-replay`, matching `mise.toml:437` and the Round 2 direction. Both `-vet -vet-packages:main` and `-vet -vet-packages:main,pdf_source,pdf_fixture` compile cleanly with exit 0.
- `implementation.md` and `tests.md` were updated with Round 2 sections honestly noting that their authoring/test turns could not execute shell commands; the Verification Evidence table below provides the measured Round 2 logs and exit statuses.

### N3 — Resolved & Verified: Defensive improvements in `images.odin` and `text.odin`

- **Status:** **Resolved & Verified**
- **`images.odin:274, 362`:** Unused `st: ^State` parameter removed from `scan_images`.
- **`images.odin:219-224`:** Form XObject `/BBox` corners are now normalized with `min`/`max` per PDF 1.7 §7.9.5 before checking `box[2] > box[0] && box[3] > box[1]`.
- **`images.odin:125-128`:** Explicit `len(scan.regions) >= int(max(u32))` `.Overflow` guard added before `u32(len(scan.regions))`.
- **`text.odin:342, 345-347, 422`:** Explicit `abs_start < 0 || abs_end <= abs_start || abs_end > unit_count` guard added in `span_words` before `kit_page_selection_range`.
- **`images.odin:39` (`Scan.rejected`):** Remains unexposed to preserve the frozen public API; explicitly tracked in `implementation.md:36, 123-127` and `tests.md:67-68`.

### N4 — Open (Non-Blocking): Targeted test tightening

- **Status:** **Open (Non-Blocking)** — openly disclosed in `implementation.md:33-36` and `tests.md:115-117`.
- The four non-blocking test tightenings from Round 1 remain optional follow-ups:
  1. `source_test.odin:472-516` (`cancellation_while_waiting_for_the_cg_lock`): still uses `time.sleep(30 * time.Millisecond)` while holding `cg_mu` rather than deterministic atomic signaling right before `draw_locked`.
  2. `text_test.odin`: exercises `page.text_layer_validate_words` and `page.find_text`, but not yet `page.select_lasso` (`design.md:281`). Port mapping: `lasso_selects_extracted_words_under_rotation` and `lasso_on_cropped_page_selects_only_visible_words` now feed the real extracted text layer into `page.select_lasso` for rotations 0, 90, 180 and 270 and for a cropped page, mirroring `crates/emaki-pdf-hayro/tests/backend.rs` `text_selection_and_regions`. The fea363f versions passed 83 of 83 in both `test:pdf-source` configurations under page-pdf-r2, with `test:page`, `test:pdf-reader`, `test:pdf-cache` and `test:pdf-viewport`, and received an independent Neon review. The current versions expect paragraph blocks and are not yet part of a recorded run.
  3. `images_test.odin` / `fixture/fixture.odin`: no Form XObject fixture with a non-identity `/Matrix` and clipping (or reversed-corner) `/BBox` to directly exercise `images.odin:193-231`.
  4. End-to-end unusable page geometry: no generated PDF exercises `/Rotate 45` or degenerate `[0 0 0 0]` MediaBox through `open_bytes` -> `page_meta` `(0, 0)` -> `render` `.Backend` (covered in isolation in `geometry_test.odin:92-100`).

---

## Round 2 Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/bukko` with complete stdout/stderr logs saved under `.raven/`.

| Check | Command | Exit Status | Complete Log | Summary |
| --- | --- | --- | --- | --- |
| Package `-vet` check | `mise exec -- odin check odin/pdf_source -vet -no-entry-point` | **0 (PASS)** | `.raven/pdf-r2-check.log` | Clean compile/vet, zero warnings or errors. |
| Fixture `-vet` check | `mise exec -- odin check odin/pdf_source/fixture -vet -no-entry-point` | **0 (PASS)** | `.raven/pdf-r2-fixture-check.log` | Clean compile/vet, zero warnings or errors. |
| Odin tests (`-vet`, bad-memory fail, 10 threads) | `mise exec -- odin test odin/pdf_source -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-r2-test` | **0 (PASS)** | `.raven/pdf-r2-test.log` | `Finished 62 tests in 198.11ms. All tests were successful.` (seed `211952882903452`, 0 leaks, 0 bad frees). |
| Odin tests (`-vet`, bad-memory fail, 1 thread) | `mise exec -- odin test odin/pdf_source -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/pdf-r2-test-t1` | **0 (PASS)** | `.raven/pdf-r2-test-t1.log` | `Finished 62 tests in 536.828ms. All tests were successful.` (seed `211969844538856`, 0 leaks, 0 bad frees). |
| Odin tests (`-vet -o:speed`, bad-memory fail, 10 threads) | `mise exec -- odin test odin/pdf_source -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-r2-speed` | **0 (PASS)** | `.raven/pdf-r2-speed.log` | `Finished 62 tests in 108.383ms. All tests were successful.` (seed `211984975135173`, 0 leaks, 0 bad frees). |
| Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/pdf_source/proofs/Pdf.lean` | **0 (PASS)** | `.raven/pdf-r2-lean.log` | `axiom audit ok: odin/pdf_source/proofs/Pdf.lean (177 declarations, 102 theorems, only propext/Classical.choice/Quot.sound)`. |
| Quint typecheck | `mise exec -- .raven/raven quint check odin/pdf_source/pdf.qnt` | **0 (PASS)** | `.raven/pdf-r2-quint-check.log` | Clean typecheck, exit 0. |
| Quint named `*_run` tests | `mise exec -- quint test odin/pdf_source/pdf.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/pdf-r2-{test}.itf.json'` | **0 (PASS)** | `.raven/pdf-r2-quint-runs.log` | `4 passing (26ms)` (`lease_close_run`, `reopen_run`, `cancel_bounds_run`, `failed_open_run`). |
| Replay build (`-vet-packages:main`) | `mise exec -- odin build odin/pdf_source/replay -vet -vet-packages:main -out:.raven/pdf-r2-replay` | **0 (PASS)** | `.raven/pdf-r2-replay-build.log` | Clean build, zero diagnostics. |
| Replay build (strict package `-vet`) | `mise exec -- odin build odin/pdf_source/replay -vet -vet-packages:main,pdf_source,pdf_fixture -out:.raven/pdf-r2-replay-strict` | **0 (PASS)** | `.raven/pdf-r2-replay-build-strict.log` | Clean build of `main`, `pdf_source`, and `pdf_fixture` with zero `-vet` errors. |
| Named trace replay (4 traces) | `.raven/pdf-r2-replay .raven/pdf-r2-*_run.itf.json` | **0 (PASS)** | `.raven/pdf-r2-replay-runs.log` | `Replayed 4 traces`. |
| Replay `--mutate` (`lease_close_run`) | `.raven/pdf-r2-replay --mutate .raven/pdf-r2-lease_close_run.itf.json` | **0 (PASS)** | `.raven/pdf-r2-mutate-pdf-r2-lease_close_run.log` | `mismatch tok expected map[#bigint=0] actual 1` -> `The mutated expected value was rejected`. |
| Replay `--mutate` (other 3 `*_run` traces) | `.raven/pdf-r2-replay --mutate .raven/pdf-r2-{reopen,cancel_bounds,failed_open}_run.itf.json` | **0 (PASS × 3)** | `.raven/pdf-r2-mutate-pdf-r2-{reopen,cancel_bounds,failed_open}_run.log` | Every trace exits 0 with `The mutated expected value was rejected`. |
| Replay malformed `fail="bogus"` (`acquire_text`) | `.raven/pdf-r2-replay .raven/pdf-r2-badfail-acquire.itf.json` | **1 (EXPECTED FAIL)** | `.raven/pdf-r2-badfail-acquire.log` | `malformed fail input bogus` at step 2 (`acquire_text`). |
| Replay malformed `fail="bogus"` (`render`) | `.raven/pdf-r2-replay .raven/pdf-r2-badfail-render.itf.json` | **1 (EXPECTED FAIL)** | `.raven/pdf-r2-badfail-render.log` | `malformed fail input bogus` at step 2 (`render`). |
| Raven Quint + Odin 100-trace replay | `RAVEN_RUNNER=odin/pdf_source/replay mise exec -- .raven/raven quint test odin/pdf_source/pdf.qnt safe 100 60 12345` | **0 (PASS)** | `.raven/pdf-r2-quint-replay.log` | `[ok] No violation found (3603ms at 28 traces/second). Replayed 100 traces` (`.raven/traces.8751603010`, seed `12345`). |
| Full coordinator suite (`test:pdf-source`) | `mise run test:pdf-source` | **0 (PASS)** | `.raven/pdf-r2-mise-test.log` | Passes `parity:pdf` (8 native Swift rasters matched in `-o:none` and `-o:speed`, Japanese search & geometry), `test:pdf-replay` (4 runs, 4 corruptions + 3 invalid fail modes rejected, 100 traces), Lean proof, and 62/62 debug + speed Odin tests. |
| Dynamic linkage audit | `otool -L .raven/pdf-r2-replay` | **0 (PASS)** | `.raven/pdf-r2-otool.log` | Links strictly to `libobjc`, `CoreFoundation`, `CoreGraphics`, `Foundation`, `PDFKit`, `libSystem`. |

---

## Independent Audit Summary

### 1. Frozen Public Surface & Packaging
- Every exported declaration in `source.odin` (`Source`, `Open_Error`, `MAX_RASTER_SIDE`, `MAX_RASTER_PIXELS`, `open_bytes`, `close`, `page_source`, `extract_page_text`, `extract_region_text`, `locate_text`) matches `design.md:15-44` verbatim and remains unchanged in Round 2.
- All other declarations in `source.odin` are `@(private)`, and every non-API file (`native.odin`, `geometry.odin`, `utf.odin`, `render.odin`, `text.odin`, `images.odin`) carries `#+private`.
- Uses Emaki's `vendor/emaki/odin/page` types directly with zero duplicated page types.

### 2. Functional Parity vs Rust Sources (`cg_pdf.rs`, `pdfkit_text.rs`, `cg_pdf_text_tests.rs`)
- **Document identity & bytes:** `fnv1a_64` matches `cg_pdf.rs:47-51`; `CFDataCreate` snapshots caller bytes before returning.
- **Boxes, rotation, transforms & normalization:** `geometry.odin` matches and tightens `cg_pdf.rs:55-139` (finiteness/strict-order validation, `f32` range checks, non-quarter-turn rejection, and rotated/cropped inverse region mapping via `page_from_norm`).
- **Rendering:** `render.odin` enforces exact check precedence, strict `kCGColorSpaceSRGB`, 8-bpc premultiplied-last big-endian RGBA, white fill, high interpolation, antialiasing, font smoothing, subpixel positioning, centered uniform scaling, clipping, and cached `info.t`. Matches Swift CoreGraphics byte-for-byte across all 8 rasters in `tests/pdf_oracle`.
- **PDFKit text & UTF-16:** `utf16_decode` rejects isolated surrogates without replacement and preserves embedded NULs; `fold_scalar` matches Rust's `c.to_lowercase().next()`; `text_layer_lease` emits trimmed nonempty line blocks with consecutive 0-based IDs and real PDFKit selection geometry passing Emaki's `text_layer_validate_words` with zero removals.
- **Native image regions:** `images.odin` tracks `q`/`Q`/`cm`/`Do` via `CGPDFScanner`, recurses into Form XObjects with inherited resources, `/Matrix`, normalized `/BBox`, cycle detection, depth limit 32, and `u32` overflow protection.
- **Tracked parity limits:** Explicitly documented in `design.md:211-218` and `implementation.md:108-143` (PDFKit-only without Hayro/CJK heuristic, no OCR, no file-path helper, arm64-only Objective-C struct returns, axis-aligned form BBox clipping, unexposed `Scan.rejected`).

### 3. Ownership, Concurrency & Resource Safety
- **Locks:** `cg_mu` and `kit_mu` are never nested; immutable per-page metadata and `info.t` are read lock-free after open.
- **CoreFoundation / CoreGraphics / Objective-C balance:** Every Create/alloc is balanced once in reverse dependency order; Get-rule objects are borrowed; scoped autorelease pools wrap all public entry points and inner selection loops.
- **Odin allocations & leases:** Independent leases own their backing storage and allocator, survive `close`, and release cleanly on worker threads. Every production allocation site now checks and propagates `Allocator_Error` (B1 resolved), verified across fresh-source fault sweeps (`sweep_test.odin`) and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` with zero leaks.

### 4. Proof Scope vs Sampled Model Scope (Reported Separately)
- **Proved (`proofs/Pdf.lean` — mathematical contracts only, unlinked to Odin):**
  - Exact `Int` interval intersection, two-axis lift, and CropBox/MediaBox fallback (`inter_some_iff`, `inter_none_iff`, `inter_contained`, `inter_greatest`, `positive_inter_iff`, `interBox_greatest`, `interBox_axes`, `select_crop_iff`, `select_media_fallback`, `select_crop_box`).
  - Quarter-turn display maps `rot0..rot270` and inverses `unrot0..unrot270` (extent bounds, bidirectional inverses, corner-extrema width/height preservation).
  - UTF-16 prefix sums over positive scalar widths (`∀ w ∈ ws, 1 ≤ w`), strict step advance, decreasing remaining-scalar termination, empty-needle guard, and disjoint nonempty hit ranges.
  - Does **not** prove floating-point rounding/clamping, Darwin FFI ABI, checked integer arithmetic, framework behavior, or equivalence with Odin code; those are covered by native tests and `tests/pdf_oracle`.
- **Sampled & replayed (`pdf.qnt` + `replay/main.odin` — bounded lifecycle model):**
  - Verifies publication, close, independent lease survival across close/reopen, out-of-order release, monotone cancel tokens, render error precedence, and OOM non-publication across 4 named scenarios, 4 `--mutate` checks, 3 invalid-`fail` rejections, and 100×60 seeded traces against the real package with independent text, image-bound, and pixel checks.

---

## Port mapping for the Hayro rows (page-pdf-port capability audit)

This section records a mapping and adds no verdict. The fea363f two-column tests passed 83 of 83 in both `test:pdf-source` configurations under page-pdf-r2, with `test:page`, `test:pdf-reader`, `test:pdf-cache` and `test:pdf-viewport`, and received an independent Neon review. That snapshot established line selection only. The paragraph changes and the tests in `paragraph_test.odin` named below passed in the pdf-paragraphs run at 184fe50 (102 `pdf_source`, 79 `pdf_reader` and 32 `pdf_viewport` tests in each of the checked and speed configurations, 68 `page` tests once in the default configuration, and `Pdf.lean` with 209 theorems). That pass covers only the cases they exercise. The Round 2 verdict above is a snapshot of the earlier text layer and is left as it was.

| Rust file | Odin owner and test | Mapping |
| --- | --- | --- |
| `crates/emaki-pdf-hayro/src/document.rs` | `source.odin`, `source_test.odin`, `differential_test.odin` | Identity is the FNV of the bytes and `trailing_byte_changes_identity_not_content` checks it independently. Page count and size come from `open_reports_identity_and_metadata`. Text and image leases replace the shared `Arc` and `leases_are_independent_and_outlive_close` plus `independent_opens_agree_exactly` cover them. A failed open returns `Open_Error` in place of `PdfError`. |
| `crates/emaki-pdf-hayro/src/raster.rs` | `render.odin`, `render_test.odin`, `source_test.odin` | Cancellation before, while waiting and after drawing is covered by `cancellation_while_waiting_for_the_cg_lock` and `cancellation_after_drawing_discards_pixels`. An absent page, a zero size and an unusable media box are covered by `render_precedence_and_limits` and `unusable_media_box_cannot_produce_a_raster`. White paper is covered by `padding_enlargement_and_downscale`. Four threads share one source in `concurrent_calls_share_one_source`. Documented replacement. Odin returns the exact requested size with white padding where Rust fitted the page and returned a smaller bitmap. The side cap is 32768 and the total cap is 64 Mi pixels in place of 8192 per side. |
| `crates/emaki-pdf-hayro/src/lib.rs` | `source.odin` | The module list is replaced by the package surface `open_bytes` and `page_source`. |
| `crates/emaki-pdf-hayro/src/extract.rs` | `text.odin`, `images.odin`, `geometry.odin` | Recorded at 184fe50. `line_runs` splits each PDFKit line into runs where a span leaves the row, jumps back by more than its own height or follows a gap wider than the larger height. A span with no visible fragment becomes a boxless run. `build_paras` joins a run to the latest paragraph whose last line it continues, with a downward step in [0.5 H, 1.6 H] and half of the narrower width overlapping the union. A boxless run closes every earlier paragraph. `text_layer_lease` joins runs with one space unless both adjoining scalars are in the Rust CJK ranges and translates each word offset to the block. Geometry uses the unrotated PDFKit rectangles and their native heights. These replace Hayro glyph boxes and baselines. The gutter limit of one height has no Rust counterpart because Rust relied on content stream order. Mapped by `paragraph_test.odin`. Image placements, clipping and repeated draws are covered by `images_test.odin`. |
| `crates/emaki-pdf-hayro/src/sample.rs` | `fixture/fixture.odin` | `text_page`, `WRAPPED_CONTENT`, `WRAPPED_STOP_CONTENT`, `mixed_cid`, `MIXED_CONTENT`, `UNMAPPED_ONLY_CONTENT`, `WRAPPED_CJK_CONTENT` and `demo` recreate the English page with a same baseline column, the mixed and unmapped CID page and the five page demo from generated bytes. The Rust embedded 8 by 8 pixel image is replaced by a 2 by 2 ASCII hex image. `two_columns` keeps column two on its own baseline. The Hayro outline bounds in the Rust comments have no equivalent. These fixtures were used by the tests in the run recorded at 184fe50. |
| `crates/emaki-pdf-hayro/tests/backend.rs` | `text_test.odin` | New tests mirror `text_selection_and_regions`. `first_word_box_matches_the_rust_reference_positions` uses the Rust tolerances for the first word box unrotated and with CropBox [30 40 570 760] and Rotate 90. `lasso_expands_to_the_sentence_in_rotated_and_cropped_columns` checks the expanded text, the raw hit, the sentence rectangles as word rectangles of the block and their union against boxes computed from the PDF coordinates, at four rotations and three crops. `whole_page_lasso_keeps_each_paragraph_a_separate_block` checks that no expansion crosses a block, that pieces join with one LF and that block ids differ. The expected text is now the sentence of one paragraph, so a wrapped sentence is selected whole. `paragraph_test.odin` adds `wrapped_prose_is_one_block_with_exact_ranges_under_rotation_and_crop` for hits on Alpha [0,5) and continues [31,40) expanding to [0,46), `a_sentence_stop_splits_the_wrapped_paragraph_by_sentence`, `a_word_repeated_across_lines_keeps_distinct_offsets_and_positions`, `latin_lines_join_with_one_space_and_cjk_lines_without` `combined_demo_document_pages_in_order` and `a_cropped_out_middle_line_leaves_visible_lines_one_paragraph`, which covers a cropped-out middle line, partial clipping and the absence of cropped-out text from search, layer and lasso on a real cropped PDF. PDFKit removes such text from the page text, so bridging of a boxless run stays covered by the build_paras unit tests only. Recorded at 184fe50. Raster size limits follow the documented replacement and shared object identity is replaced by independent leases. |
| `crates/emaki-pdf-hayro/tests/spike.rs` | `source_test.odin`, `images_test.odin`, `render_test.odin`, `paragraph_test.odin` | Raster clamp, cancellation points, concurrent use and image placements map as above. Interpreter glyph bounds are a retired Hayro detail. `mixed_and_unmapped_cids_never_invent_text` covers the mapped and unmapped CID runs through PDFKit output and passed in the run recorded at 184fe50. Glyph counts and the clip stack are retired Hayro internals. |
