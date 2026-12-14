# Page Core Port Review (`odin/page`)

## Verdict: **APPROVED**

All three Medium findings and the functional test gaps from the prior review have been resolved and independently verified. On Odin `dev-2026-12` with `-vet`, `odin/page` compiles cleanly with zero warnings, passes all **65/65** tests with zero memory leaks and zero bad frees across default, `-o:speed`, and `-disable-assert` builds, and passes `.raven/raven lean prove` (`77 declarations, 54 theorems`, standard axioms only, zero `sorry`).

Both areas flagged by the shell-blocked `test` pass (`-1e-400` negative-zero crop edge in `embed_spec_test.odin` and multi-threaded `test_cancel_token_threads` in `model_test.odin`) compile and pass cleanly across all three build modes.

Three non-blocking **Low** comment/documentation/hygiene nits remain and are listed below for optional cleanup. No code was edited during this review.

---

## Independent Verification Evidence

Toolchain verified:
- Odin: `dev-2026-12-nightly:709b1cf` (`/Users/taco/.local/share/mise/installs/odin/dev-2026-12/odin`)
- Lean: `4.36.0` (`arm64-apple-darwin24.6.0`, commit `611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9`)
- Rust baseline compared: `.raven/emaki-baseline/crates/emaki-page-core` and `.raven/emaki-baseline/crates/emaki-core/src/{lasso,palette}.rs` (revision `6937479572a8e8fa83aecd514469fa73a44d409d`)

All checks were run in the foreground to terminal exit from the repository root, with complete combined logs stored under `.raven/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Static check / vet | `mise exec -- odin check odin/page -no-entry-point -vet` | `0` | Clean (0 errors, 0 warnings) | `.raven/review2-page-vet.log` |
| Odin test suite | `mise exec -- odin test odin/page -vet -out:.raven/review2-page-test` | `0` | 65/65 passed (30.74ms), 0 leaks, 0 bad frees | `.raven/review2-page-test.log` |
| Odin test suite (`-o:speed`) | `mise exec -- odin test odin/page -vet -o:speed -out:.raven/review2-page-test-speed` | `0` | 65/65 passed (3.773ms), 0 leaks, 0 bad frees | `.raven/review2-page-test-speed.log` |
| Odin test suite (`-disable-assert`) | `mise exec -- odin test odin/page -vet -disable-assert -out:.raven/review2-page-test-noassert` | `0` | 65/65 passed (38.613ms), 0 leaks, 0 bad frees | `.raven/review2-page-test-noassert.log` |
| Raven Lean proof & axiom audit | `RAVEN_LEAN_SRC=odin/page/proofs .raven/raven lean prove odin/page/proofs/Verified.lean` | `0` | `axiom audit ok: odin/page/proofs/Verified.lean (77 declarations, 54 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/review2-page-lean-prove.log` |

Test inventory verified via `grep -c '^@(test)' odin/page/*_test.odin`: `coords_test.odin` (9), `embed_spec_test.odin` (12), `model_test.odin` (17), `search_test.odin` (11), `selection_test.odin` (16) = **65** tests total.

Note: `mise run test` was not run because `mise.toml` does not yet wire `odin/page` and `build:cli` writes outside `.raven/`.

---

## Resolution of Prior Review Findings

| Prior Finding | Status | Verification |
| --- | --- | --- |
| **[Medium] 1.** `rect_overlaps_polygon` missing `len(poly) < 3` guard and swapping reversed raw `Norm_Rect` | **Resolved** | `odin/page/selection.odin:167-207` now guards `if len(poly) < 3 { return false }` and uses raw `(r.x0, r.y0, r.x1, r.y1)` without `min`/`max`, matching `emaki_core::lasso::overlaps` (`lasso.rs:16-20,98-131`). Covered by `selection_test.odin:432-444`. |
| **[Medium] 2.** `pdf_embed_spec_parse` missing UTF-8 validation on `src` | **Resolved** | `odin/page/embed_spec.odin:174-178` rejects `!text_is_valid(src)` with `.Invalid` before any allocation (all accepted fragment grammar tokens are strictly ASCII). Covered by `embed_spec_test.odin:391-423` with zero-allocation check. |
| **[Medium] 3.** `cancel_token_cancel` / `cancel_token_is_cancelled` nil-cell deref | **Resolved** | `odin/page/model.odin:237-252` guards `if t.cell == nil` (no-op / `false`), documented alongside `cancel_token_release` and `cancel_token_retain` (`ensure`). Covered by `model_test.odin:154-160`. |
| **[Low] 4.** Stale "NOT VERIFIED" / speculative caveats in `implementation.md` and `tests.md` | **Mostly Resolved** | Speculative caveats removed; both docs honestly note the corrective pass was shell-blocked and still need final pass rows updated with the verified evidence above (see Nit 3). |
| **[Low] 5.** Test coverage gaps vs Rust tests & `design.md` | **Mostly Resolved** | Added full `120..=4000` sweep (`coords_test.odin:104-108`), `expand_sentence("One. Two.", 0, 4) == (0, 4)` (`selection_test.odin:343-344`), `"猫です。犬です。"` lasso test (`selection_test.odin:274-292`), empty-span LF join (`selection_test.odin:296-314`), source-layer OOM after partial matches (`search_test.odin:292-336`), post-release buffer scribbling (`search_test.odin:341-366`), empty/OOM `render_error_backend` (`model_test.odin:242-265`), static nil-release leases (`model_test.odin:269-281`), 8-thread `Cancel_Token` test (`model_test.odin:297-318`), and `-1e-400` crop underflow (`embed_spec_test.odin:427-440`). Only the Unicode escape formatting nit remains (see Nit 2). |

---

## Non-Blocking Findings (Low / Info)

### [Low] 1. Stale file-header comment in `odin/page/selection.odin:10-11`

The header comment at `odin/page/selection.odin:10-11` still states:
> `Boxes are normalized with min/max so a reversed raw rectangle is read as the box between its two corners.`

This contradicts `rect_overlaps_polygon` (`odin/page/selection.odin:164-175`), which was updated in the corrective pass to match Rust `HitBox` without swapping.

**Action (optional cleanup):** Update lines 10-11 of `odin/page/selection.odin` to match the procedure doc comment on lines 164-166.

### [Low] 2. Literal invisible Unicode whitespace bytes remain in `odin/page/selection_test.odin:339,341` and `odin/page/tests.md:45`

Inspection of raw bytes confirms `selection_test.odin:339` still contains literal UTF-8 `\xe3\x80\x80` (`U+3000`) and line 341 still contains literal `\xc2\xa0\xe2\x80\x83` (`U+00A0`, `U+2003`) instead of `\u3000`, `\u00A0`, `\u2003` escapes. Likewise, `odin/page/tests.md:45` renders raw invisible bytes inside backticks rather than the escape sequences `\u00A0`, `\u2003`, `\u3000`. The test itself exercises the exact right bytes and passes, so this is a maintainability nit only.

**Action (optional cleanup):** Replace those literals with `\u3000`, `\u00A0`, `\u2003` escapes in `selection_test.odin:339,341` and `tests.md:45`.

### [Low] 3. Unverified status notes in `tests.md` / `implementation.md` and `.raven/` scratch files

- `odin/page/tests.md:16-17` and `odin/page/implementation.md:75-77` still record the corrective pass as "Not run" because the implement/test workflow steps were denied shell execution.
- `odin/page/implementation.md:42-43` still summarizes `test_projection_boundaries` as `[1,2] at sizes 1/120/1000/4000` instead of `120..=4000`.
- Scratch files `.raven/fix_ws.py` and `.raven/sel_test.tmp` from the corrective pass remain under `.raven/` (outside `odin/page`, harmless).

**Action (optional cleanup):** Update `odin/page/tests.md` and `odin/page/implementation.md` with the verified results and `.raven/review2-page-*.log` paths from this review, and remove the unused `.raven/fix_ws.py` / `.raven/sel_test.tmp` files when convenient.

### [Info] 4. Public API naming and root `mise.toml` wiring

- **Wire compatibility is intact**: `"pdf-page"`, `"pdf-book"`, fragment grammar/keys/values, `Q.RRRR` formatting, `NORM_SCALE = 10_000`, 1-based embed vs 0-based source/result page indices, half-open UTF-8 byte offsets, RGBA `[4]f32` channel order, and sentence terminators all match Rust `emaki-page-core`.
- **Cosmetic Odin symbol/field names** (documented in `design.md` / `implementation.md`): `Source_Kind`, `Page_Highlight.rgba`, `Lasso_Ctx`, `Selection_Extracted.{expanded_ranges, text, rects}`, and internal `V2` widening instead of exported `Surface_Pt`/`Hit_Box` wrappers.
- **Root test task**: Once integrated outside the `odin/page`-only scope, wire `odin check`, `odin test`, and `raven lean prove` for `odin/page` into `mise.toml`.

---

## Module-by-Module Audit Summary

| Area | Parity & Correctness | Ownership, Concurrency & Overflow | Notes |
| --- | --- | --- | --- |
| `coords.odin` | Matches `coords.rs`: `NORM_SCALE`, `is_wf`, `is_pos_area`, `to_px`, `from_local`, `from_unit` (`1e-6` scaled snap, floor/ceil), `norm_format` (`Q.RRRR`), `bbox`, `parse_decimal_f64`. | Zero heap allocations; `u64` projection intermediates proved `< 2^48` in `Verified.lean` (`widen_bound`); `local_axis` clamps before `u16` cast. | 260-case xorshift64 differential matches `tests/lean_oracle.rs` draw-for-draw; full `120..=4000` sweep passes. |
| `embed_spec.odin` | Matches `embed_spec.rs` grammar, key/duplicate/mixed-kind/empty-part checks, `+`/leading-zero `u32` parsing, `-1e-400` negative-zero underflow, pre- and post-quantization strict crop monotonicity, UTF-8 validation on `src`, and 1-based-to-0-based resolution including `max(u32)` without `B + 1`. | Clones `src` only after full validation; `pdf_embed_spec_destroy` frees cleanly and zeroes handle; OOM returns `.None` domain error + `.Out_Of_Memory` resource status. | Verified leak-free across OOM sweep and invalid UTF-8 inputs. |
| `model.odin` | Matches `model.rs` types, `Source_Kind` OCR rule, `TextLayer::validate` in-place compaction (`last` updated to retained `start` only), 6-callback `Page_Source_Table` + forwarding procs, leases, `Render_Error`, `Rgba_Bitmap`. | `bitmap_init` checks `u64(w) * u64(h) > u64(max(int)) / 4` before allocation; `Cancel_Token` uses `.Relaxed` retain/flag and `.Acq_Rel` `atomic_sub_explicit` release (data-race-free under C++11/LLVM memory model), nil-safe `cancel`/`is_cancelled`/`release`; `render_error_backend` validates UTF-8 and handles empty strings cleanly. | Verified across 8 real OS threads (`test_cancel_token_threads`), static nil-release leases, and OOM injection. |
| `search.odin` | Matches `search.rs`: literal case-sensitive non-overlapping byte search on valid UTF-8, empty query early return before any source call, `word.start < e && s < word.end` in input order keeping duplicates and 0-rect matches, single `page_count` read, no kind/meta gating. | Unwinds pending `rects` and full `Match_List` on OOM (including OOM inside `page_source_text_layer` after partial matches); releases active lease before error return; independent of invalidated lease buffers. | Verified leak-free and lease-balanced across full failure injection sweep. |
| `selection.odin` | Matches `selection.rs` + `emaki-core/src/lasso.rs`: `i128` shoelace validity, exact `i128` orientation & even-odd ray casting, raw unswapped `rect_overlaps_polygon` with `len(poly) < 3` guard, `floor_boundary` scalar rounding, `expand_sentence` terminators & all 25 Unicode `White_Space` scalars, per-block sort/merge (never across blocks), LF join including empty spans, image hits suppressing `crop_rect`. | Per-block `defer delete(spans)`, `checked_add` on join byte sum, full `selection_destroy` rollback on OOM, independent of borrowed inputs. | 22,500-case rectangular grid exhaustive check passes; minor stale header comment at lines 10-11 (Nit 1). |
| `proofs/Verified.lean` | Proves all `design.md` natural-number projection, machine-width, `Q.RRRR` digit, closed-box overlap, and span-merge obligations. | N/A | `raven lean prove` exits 0 (`77 declarations, 54 theorems`, standard axioms only). |
