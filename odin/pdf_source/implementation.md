# Native PDF source: implementation record

Implements `design.md` for Odin dev-2026-12 on macOS. Only Odin and public system frameworks
(CoreFoundation, CoreGraphics, Foundation, PDFKit) are used: no C shim, Rust, Hayro, private
selectors or new dependency. `mise.toml`, git state and other packages are untouched.

## Round 2 (review.md B1, B2, N1-N4)

Round 1 was compiled and run by the reviewer (59/59 tests, Lean, Quint, replay, oracle). Round 2
edits were made **without being able to run any command** (the shell required approval), so
nothing below is measured. Run the commands in the next section and the coordinator's
`mise run test:pdf-source`.

* **B1 fixed** (`text.odin`): `text_layer_lease` now checks the `make([dynamic]Block_Meta, ...)`
  result (`.Overflow` guard, then `page.resource_from_alloc`). Regression tests: the new
  `expect_sweep_class` helper (`testutil_test.odin`) is asserted in every text sweep; a call
  that reached the refused ordinal must be `Out_Of_Memory`, so a swallowed refusal can no
  longer end a sweep early. New `sweep_test.odin` opens a **fresh source for every ordinal**
  (so lazy PDFKit creation is inside the swept call) for text layer, page text, match
  locations and region text, checks nothing is published and the source still works after a
  refusal (OOM is not cached as PDFKit unavailability), and shows the designed fallback:
  with `hooks.fail_kit_create` every ordinal gives absence with no error and zero allocator
  requests.
* **B2 fixed** (`replay/main.odin`): `fail` must be exactly `"none"` or `"oom"` in `acquire`
  and `act_render` (else diagnostic and nonzero exit). `--mutate` now corrupts the observed
  token count on the first row after `init`, so it works on every trace, including
  `lease_close_run`. Manual regression checks (coordinator, with a copy of a trace under
  `.raven` whose `fail` is edited to `"bogus"`): `.raven/pdf-replay <copy>` must exit 1.
* **N2**: the documented replay build is `-vet -vet-packages:main` (vendor Raven code is not
  vet-clean).
* **N3 done**: unused `st` removed from `scan_images`; Form `/BBox` corners are normalized
  with min/max; `u32` region-count guard; `span_words` range guard.
* The coordinator covered N1 and N4 after review. See [tests](tests.md).
  `Scan.rejected` stays private.

## Verification

Run `mise run test:pdf-source` for the native tests, Lean audit, Quint
traces, corruption checks and Swift differential. The independent review
records the earlier 59-case suite. Subsequent additions bring it to 64 cases.

Commands to run, from the repository root, in the foreground, each with its own complete log
under `.raven/` (an incomplete log is not a pass):

```sh
mise exec -- odin check odin/pdf_source -vet -no-entry-point
mise exec -- odin test odin/pdf_source -vet -out:.raven/pdf-test
mise exec -- odin test odin/pdf_source -vet -o:speed -out:.raven/pdf-speed
mise exec -- .raven/raven lean prove odin/pdf_source/proofs/Pdf.lean
mise exec -- .raven/raven quint check odin/pdf_source/pdf.qnt
mise exec -- quint test odin/pdf_source/pdf.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/pdf-{test}.itf.json'
mise exec -- odin build odin/pdf_source/replay -vet -vet-packages:main -out:.raven/pdf-replay
.raven/pdf-replay .raven/pdf-*_run.itf.json
.raven/pdf-replay --mutate .raven/pdf-lease_close_run.itf.json   # must exit 0 (mutant rejected)
RAVEN_RUNNER=odin/pdf_source/replay mise exec -- .raven/raven quint test odin/pdf_source/pdf.qnt safe 100 60 12345
```

Shrink any divergence reproducibly (keep the seed and failing ITF under `.raven`) before
accepting it as a regression trace.

## Files

| File | Role |
|---|---|
| `source.odin` | Public surface (frozen in design.md), `State`, open/close, table callbacks, private `hooks` |
| `geometry.odin` | Pure box, rotation, transform and normalization arithmetic |
| `utf.odin` | UTF-16 decode with checked boundary map, case-insensitive UTF-16 match ranges, FNV-1a |
| `native.odin` | CoreFoundation/CoreGraphics foreign declarations, PDFKit selectors via `intrinsics.objc_send` |
| `render.odin` | sRGB RGBA raster, cancellation, limits, diagnostics |
| `text.odin` | Page text, region text, match boxes, word-level text layer lease |
| `images.odin` | CGPDFScanner image placements, form recursion, image lease |
| `fixture/fixture.odin` | Package `pdf_fixture`: deterministic in-memory PDF generation (shared by tests and replay) |
| `*_test.odin` | Native tests (geometry, utf, source/lifetime/injection, render, text, images) |
| `proofs/Pdf.lean` | Lean obligations |
| `pdf.qnt` | Quint lifecycle model, invariant `safe`, four fixed `*_run` tests |
| `replay/main.odin` | ITF replay against the real package, with `--mutate` demonstration |

Non-API files carry `#+private`; the public names are exactly those in design.md.

## How the design is realized

* **Open.** The caller bytes are copied once with `CFDataCreate`; that snapshot backs the
  `CGDataProvider`, the `CGPDFDocument` and the lazily created `PDFDocument` (CFData is
  toll-free bridged to the NSData that `initWithData:` expects). `source_id` is FNV-1a 64 over
  the original bytes. Per-page metadata (box, rotation, displayed size, drawing transform) is
  cached at open; a page whose geometry is unusable has present zero-size metadata.
* **Locks.** `cg_mu` serializes scanning and drawing, `kit_mu` serializes lazy PDFKit creation,
  pages and selections. Neither is taken while holding the other. PDFKit rejection (nil
  document or locked) is cached as unavailable.
* **Leases.** Text layers own one byte backing buffer, one block array and one word array;
  image leases own one region array. Each lease has its own allocator reference and release
  procedure. Empty image lists have no allocation and a nil release (a legal no-op).
* **Autorelease.** `NS.scoped_autoreleasepool()` at the top of every public operation and an
  inner pool per match and per span.
* **Word boxes.** Words come from `CFStringTokenizer` (word units) extended to composed
  character boundaries, plus whole composed sequences for uncovered nonspace clusters. Each
  span is mapped to a PDFKit range; real geometry comes from `selectionsByLine`,
  `boundsForPage:` and `rangeAtIndex:onPage:`, intersected with the span and converted to
  block-relative UTF-8 offsets through the boundary map.
* **Images.** `CGPDFScanner` callbacks for `q`, `Q`, `cm` and `Do` (see images.odin).

## Deviations from design.md and parity limits

1. **Word segmentation uses CoreFoundation's `CFStringTokenizer`**, not
   `-[NSString enumerateSubstringsInRange:options:usingBlock:]`: the latter needs Objective-C
   blocks, which Odin cannot create without private runtime tricks. Both are public Foundation
   segmentation; boundaries can differ from Foundation's block API. The tokenizer locale is
   NULL (system default), so word splits of ambiguous text may depend on the machine locale.
2. **The test hooks are `@(thread_local)`** so tests that inject failures cannot disturb tests
   running in parallel threads. Injection therefore only affects calls made on the injecting
   thread (all injected tests run the call on their own thread).
3. **Cancellation while waiting for the CG lock** is tested by holding `cg_mu` from the test
   thread rather than with a barrier primitive; the outcome is deterministic either way.
4. **Form BBox clipping** is applied as the axis-aligned bounds of the transformed box in page
   space. Rotated forms therefore over-approximate the clip. Image placements are reported as
   the bounds of the transformed unit square clipped to that box and to the display.
5. **Rejected scanner operands** (malformed `cm`, unmatched `Q`, unknown or non-stream
   `Do` targets, cycles, depth over 32) are counted in the private `Scan.rejected` field and
   skipped; the count is not exposed through the public surface, so callers cannot yet
   distinguish "no images" from "unsupported construct". Closing this gap needs an API
   decision for the coordinator.
6. **Cycle detection** compares `CGPDFStreamRef` identity. If CoreGraphics ever returned a
   fresh reference for the same stream object, only the depth limit (32) would stop a cycle.
7. **x86_64.** Struct returns (`CGRect`, `NSRange`) go through `objc_msgSend`, correct on
   arm64. The x86_64 `objc_msgSend_stret` path is not provided or tested.
8. **PDFKit text with non-embedded CID fonts** (the Japanese fixtures) relies on the ToUnicode
   map. If PDFKit supplies no selection geometry for such text, the text stays searchable but
   has no word boxes (by design); the native text test asserts at least one word and would
   then fail, which is the intended signal.

Parity gaps with the Rust implementation (all tracked, none hidden): no Hayro text and no CJK
preference heuristic (PDFKit only); extraction, segmentation, ligatures and missing font
mappings can differ; no OCR; the strict sRGB requirement replaces the device-RGB fallback;
inline images, patterns, arbitrary clip paths, soft masks and occlusion have no coverage
guarantee; the region helper now corrects rotation (the Rust helper assumed an unrotated raw
crop box); the Rust `extract_pdf_region_text(path, ...)` path entry point has no equivalent
(bytes only).

## Tests that exist but are not exhaustive

* Present: identity and independent FNV vectors; caller overwrite before lazy use; multipage;
  invalid inputs and count policy; box selection and rotation; ink geometry for four rotations
  and two crops; raster orientation, padding, enlargement, downscale, bleed, opacity; limits,
  precedence and overflow; cancellation (waiting for the lock, after drawing); text, region
  inverse, word boxes, Emaki search and validation; Japanese and multi-scalar text; images
  (single, repeated, nested, cropped, rotated, unused, cyclic, vector-only); concurrency;
  allocation-failure sweeps per operation with live-block accounting.
* **Gaps:** exact
  policy limits (8192 x 8192) are not rendered because that allocates 256 MiB; the multi-hit
  Japanese counts use `>=` because PDFKit line fragmentation was not observed; worker pools run
  with the default allocator (balance is checked in the single-thread sweeps and replay);
  repeated pool creation is not stress tested; `Missing_Page` is only reached through the
  count hook.

## Known risk areas for the first build

* `intrinsics.objc_send` usage with locally declared `@(objc_class)` types and by-value
  `NS.Range`/`Rect` arguments; the import is `core:sys/darwin/Foundation` (matching the other
  packages in this repository).
* `-vet`: shadowing and unused-variable checks were followed by hand; unused procedures were
  avoided.
* `proofs/Pdf.lean`: written without running Lean 4.36. The riskiest steps are the `rw` that
  may or may not auto-close with `rfl`, `show` goals that must be definitionally equal to the
  statement, and `omega` over `min`/`max`. A reviewer edited `interBox_axes` and two `ite`
  rewrites on disk during the session; those edits were kept.
* `pdf.qnt`: `if` expressions as record field values and the `run` expectations were not
  executed.
* `replay/main.odin`: `q.Model` with a map literal requires `#+feature dynamic-literals` (set).

## Proof and model scope

`proofs/Pdf.lean` covers exact-integer interval intersection (iff, containment, greatest),
its two-axis lift and the crop/media choice, the four rotation maps (bounds, inverses, extent
preservation under corner extrema), and UTF-16 prefix progress (consumed units, bound,
strict increase, termination, disjoint ranges, empty-needle guard). It does not cover floating
point, FFI, checked arithmetic or framework behaviour and is not linked to the Odin code.

`pdf.qnt` covers lifecycle, lease independence, cancellation and the render result contract
for two fixtures. Pixel values, geometry and text content are not in the model; the replay
runner checks known fixture facts for text, image bounds and pixel samples separately. Report
sampled (traces) and proved (Lean) coverage separately.
