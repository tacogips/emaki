# Image Deck Design Review

## Verdict

**APPROVE (`approved: true`)** — All five blocking findings from the prior review have been resolved cleanly in `odin/page_images/design.md`, and a full re-audit across Rust parity, `odin/page` alignment, macOS/Odin feasibility, bounds, ownership/concurrency, Lean proofs, Quint/ITF replay, and verification isolation finds no remaining blocking issues.

## Verification of Prior Blocking Repairs

1. **Aspect-preserving thumbnail `MaxPixelSize` (Resolved — lines 64–73, 101, 115)**:
   - Replaced the under-decoding formula with widened `u64` ceiling arithmetic (`req_w = (min(w, D) * M + D - 1) / D`, `req_h = (min(h, E) * M + E - 1) / E`, `max_pixel_size = clamp(max(req_w, req_h), 1, M)`).
   - Verified mathematically: for all positive `u32` axes, `min(w, D) * M + D <= (2^32 - 1) * 2^32 < 2^64` (no overflow even before subtracting 1, no underflow on `- 1`), `1 <= max(req_w, req_h) <= M`, and the value is the exact least positive `k` satisfying `k*D >= min(w, D)*M` and `k*E >= min(h, E)*M`.
   - Verified all fixture expectations: `4000×3000 -> 32×24` (`32`), `400×100 -> 100×100` (`400`), `2000×40 -> 40×40` (`2000`), `12×16 -> 120×160` (`16`), and `7×3 -> 2×2` (`5`), plus Lean proof coverage and native returned-dimension checks.

2. **`.raven` run-directory isolation, dependency audit, `otool -L`, and `-vet` (Resolved — lines 109, 120, 147–161)**:
   - Every Lean prove, olean, and oracle step isolates outputs via `RAVEN_LEAN_SRC=odin/page_images/proofs`, `RAVEN_LEAN_OLEAN=$run/olean`, `RAVEN_LEAN_OUT=$run/lean`, and `LEAN_PATH=$run/olean`.
   - `check.py` keeps `ODIN_BUILD_ROOT` beneath the unique `.raven` run directory, resolves `scripts/odin_paths.py` before any `HOME` change, and scopes `TMPDIR`/`TMP`/`TEMP` cleanup to its private `run.XXXXXXXX` scratch directory.
   - Replaces `deps.py` (which creates shared `.raven/deps.*` directories) with direct `odin build ... -vet -o:$mode -build-mode:obj -no-entry-point -out:$prefix.o -export-dependencies:json -export-dependencies-file:$prefix.json` audits inside `$run`, comparing inherited `odin/page/*_test.odin` against the `odin/page` baseline while rejecting any `*_test.odin` under `odin/page_images` or unexpected local packages.
   - Runs `otool -L` on each linked consumer executable requiring only `CoreFoundation`, `ImageIO`, `CoreGraphics`, and `/usr/lib/libSystem.B.dylib`, and enforces `-vet` on every Odin build and test (including audit objects and the replay runner).

3. **Quint 0.35.0 flags, mutant invariant diagnostic, replay reclamation oracle, and negative controls (Resolved — lines 124–143, 163–170)**:
   - Explicit `--max-samples=2000 --max-steps=40 --n-traces=50 --seed=165` for random runs, `--max-samples=1 --seed=165` for directed `quint test` runs, and standalone `--invariant=leaseStable` on both clean baseline and run-local mutant so Quint 0.35.0 reliably exits `1` reporting `[violation]` and `leaseStable`.
   - Public-API reclamation oracle is concretely specified using a dedicated per-serial tracking allocator on `deck_open` (with separate allocators for ITF, inputs, tokens, results, and tracker state) attributing frees via the live address map, checking exact per-step zero-free / exact-free invariants and end-of-trace `live_allocs == 0`, `live_bytes == 0`, `bad_frees == 0`.
   - All four negative controls mutate isolated copies inside `$run` (verified to differ at exactly the intended field), keep clean baselines passing before and after, and require exit `1` with exact `(case|trace, step, field, expected, actual)` diagnostics from the unchanged compiled comparator/replay binaries.

4. **Error precedence, zero-handle semantics, and uniform OCR validation (Resolved — lines 27–43, 79–83, 102, 114)**:
   - Explicit left-to-right precedence tables for render entry (`.Cancelled` -> `.Page_Out_Of_Range` -> `Zero_Axis` mapped to `.Backend` -> `.Overflow` -> `Ok`, matched by a multi-way Lean theorem) and `deck_attach_ocr` (nil state `.Invalid_Deck` -> `.Bad_Page` -> shared typed validation -> `.Dimension_Mismatch`, all before allocation).
   - Zero/destroyed `Deck` behavior is defined (`deck_source` returns a zero source with nil table; `deck_attach_ocr` returns `.Invalid_Deck`; destructors tolerate and clear zero handles).
   - Single allocation-free typed validator shared across `parse_ocr_sidecar`, `serialize_ocr_sidecar`, `ocr_to_text_layer`, and `deck_attach_ocr`, with complete domain-vs-`page.Resource_Error` mapping, strict RFC 8259 JSON rules (rejecting raw `0x00..0x1F`, non-integer `1.0`/`1e0` for version/dimensions, lone surrogates), `-0.0 -> 0` canonicalization, and `strconv.write_float(..., flags = {})` (verified against Odin `core:strconv` default `{ .Plus }`).

5. **Native ImageIO / POSIX / Lean-oracle feasibility (Resolved — lines 58, 62–64, 74, 101, 103, 109, 116, 120)**:
   - `deck_open` opens with `O_RDONLY | O_NONBLOCK | O_CLOEXEC`, checks `S_ISREG` via `fstat`, uses a 4097-byte NUL-terminated path scratch buffer, and validates 4096/4097-byte budgets independently of macOS `PATH_MAX`.
   - Exact UTI allowlist (`public.png`, `public.jpeg`, `org.webmproject.webp`, `public.tiff`), strict `CFNumber` non-float `i64` extraction, `kCGImageSourceShouldCache = kCFBooleanFalse` only on open probe, and `kCGImageSourceShouldCacheImmediately = kCFBooleanTrue` (omitting `kCGImageSourceShouldCache`) on render thumbnail decode.
   - Grayscale PNG fixture carries an explicit `sRGB` chunk before `IDAT` for deterministic exact-byte checks.
   - `proofs/Verified.lean` stays strictly pure (including the unpremultiply theorem with `255*255 + 255/2 = 65152 <= max(u32)` and identity at `a = 255`), while `proofs/Oracle.lean` handles IO separately.

## Full Audit Summary

- **Parity & `odin/page` Alignment**: Matches `.raven/page-images-reference/crates/emaki-page-images/{src,tests}` (`6937479`) and `odin/page/{model,coords,search,selection}.odin` (`Page_Source_Table`, `source_kind_scanned`, `find_bytes` absolute-index return, `norm_rect_from_unit`/`norm_format`/`norm_rect_is_well_formed`, `text_layer_validate_words`, `bitmap_init`, `render_error_backend`, `find_text`, `select_lasso`, and exact Japanese UTF-8 ranges for `猫 猫` and `猫です。犬です。`). Deliberate design differences (immutable encoded-byte snapshots, EXIF display orientation, CoreGraphics scaling/rounding, strict positive/exact OCR dimensions) are explicitly documented.
- **Bounds, Ownership & Concurrency**: All budgets are checked in widened/remaining-capacity arithmetic before allocation or traversal; move-only ownership, rollback on failure, post-close lease survival via checked atomic `u64` retain and `.Acq_Rel` drop, and lock-free foreign/free execution are consistent and sound.
- **Checkable Invariants & Proof/Test Distinction**: All five top-level invariants map directly to Lean theorems, Quint invariants/witnesses, native/allocation/concurrency tests, and negative controls, while clearly separating universal proof scope from sampled implementation checks.

## Non-Blocking Implementation Notes

- **Lean toolchain under `mise exec`**: Bare `lean` in the default shell fails via `elan` without a default toolchain, whereas `mise exec -- lean --version` resolves Lean `4.36.0`. Because `check.py` runs under `mise exec -- python -B odin/page_images/check.py`, inheriting `os.environ` (adding only `RAVEN_LEAN_*` and `LEAN_PATH`) ensures both `.raven/raven lean` and `lean --run odin/page_images/proofs/Oracle.lean` invoke the pinned Lean toolchain consistently.
- **ImageIO minor-axis rounding**: Confirm during implementation that all required non-uniform aspect and ceiling fixtures (`4000×3000 -> 32×24`, `400×100 -> 100×100`, `2000×40 -> 40×40`, `12×16 -> 120×160`, `7×3 -> 2×2`, and swapped axes) satisfy the post-decode axis checks on macOS ImageIO across all four accepted formats.
