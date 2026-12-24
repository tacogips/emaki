# Decode images through Gekko

Status: implemented for slice `emaki-adopt-image-codec` on base `bbd7bf78`, Gekko pin `20a58d6`,
on 2026-12-24. Results are under [Results](#results); the gaps and open items below remain open.
"measured" means measured with the prototype patch that the implementation started from.

Reference: the Emaki rows of `vendor/gekko/docs/migration/gekko-image-codec.md`.

## Current gap

| Site | Private code that Gekko now provides |
| --- | --- |
| `odin/page_images/native_darwin.odin:13-20`, `:92-128` | CoreFoundation, ImageIO and CoreGraphics bindings |
| `native_darwin.odin:130-211` | Bitmap constants, native counters, fault injection, dictionary builder |
| `native_darwin.odin:316-428` | `uti_allowed`, `cf_integer`, `open_source`, `probe_image` |
| `odin/page_images/render_darwin.odin:106-227` | Source, thumbnail request, colour space, context and draw |
| `odin/page_images/arith.odin:80-87`, `:99-108`, `:184-200` | `source_admit`, `thumbnail_edge`, `thumbnail_dims_ok` |
| `odin/mac/imageio/keys.odin` | ImageIO key globals. `page_images` is the only importer. |

The user-visible defect is in the status checks at `native_darwin.odin:398` and
`render_darwin.odin:161`. ImageIO reports success for a file that ends early. Measured on the old code:
PNG, JPEG and TIFF files cut at 25, 50 or 90 percent, or by one byte, all open as decks and render without
an error. The PNG and JPEG cuts, and a GIF cut by one byte, also produce an inline thumbnail.

## User journey

1. The user opens a folder of page images or a document with inline images.
2. A complete image appears as before.
3. A half-downloaded page is refused when the deck opens, with `Invalid_Image` and the page index. A
   damaged inline image is no longer shown as a picture.

## Behaviour changes

Everything not listed here must stay the same.

| Change | Reason |
| --- | --- |
| Truncated files give `Invalid_Image` at open, or no thumbnail. This includes a JPEG without its end marker and a GIF without its trailer. | The intended improvement |
| Data of a type Gekko does not know (HEIC, AVIF, BMP, PSD, JP2, PDF) gives `Invalid_Image` instead of `Unsupported_Type`. A complete GIF in a deck still gives `Unsupported_Type`. A truncated GIF gives `Invalid_Image`. | Gekko does not distinguish a known but unsupported type from garbage; see [gap 1](#gekko-gaps) |
| BigTIFF and JPEG with a height of 0 are refused. | Gekko's scan refuses them |
| Resized pages with EXIF orientation 2 to 8 have different pixels. | The old result was wrong; see below |
| 16-bit RGBA and gray with alpha PNGs differ slightly where alpha is below 255. | Gekko uses a full decode at full size; see below |
| When the target needs the full source size, Gekko decodes the image instead of asking for a full-size thumbnail. | Same decoded size, so no more memory than before |
| Cancelling while the pixel allocation fails returns `Cancelled` instead of `Out_Of_Memory`. | Cancellation already beats every other failure |
| Backend error texts are shorter: `image data incomplete`, `image decode failed`, `image decoder unavailable`. | One text per Gekko error. No code compares them. |

### Measured pixels

The old and new decoders were compared on generated files, at six sizes each: PNG in gray, palette,
RGB and alpha, 8 and 16 bit; JPEG in sRGB, Display P3, CMYK and gray; TIFF; and all eight
orientations. WebP was not in this comparison; `test_formats_decode` covers its pixels.

- Upright files without the two exceptions above: 0 bytes differ, at every size and format.
- Every orientation at full size: 0 bytes differ.
- Resized orientations 2 to 8: the old output differed from its own upright render by up to 125 per
  channel. The new output is the upright render with its pixels moved, exactly, for every reduction.
  At 53x40 from 160x120, the largest error against an area mean falls from 124.3 to 7.5 and the
  average from 2.80 to 0.97. An enlargement to 200x90 differs from upright by at most 1.
- RGBA16: the largest error against the file's own values, after premultiplying, is 1.41 of 255; it
  was 0.95. Gray with alpha: 1.00; it was 1.86.

One odd file also improves: a JPEG whose only orientation is an XMP value of 6.5 opened but failed to
render, and now renders.

The integrity scan runs at open and on every render. It takes about 4 ms for a 48 MB PNG.

## Invariants

1. Only Gekko calls ImageIO. No production file under `odin/` binds it.
2. A deck page is accepted only if its container is complete.
3. Limits stay: 64 MiB per page and 16 MiB inline; stored axis 32768 and 64 Mi pixels; target axis
   16384 and 16 Mi pixels; inline edge 1 to 4096; output within the caller's budget.
4. Render precedence stays: cancelled, bad page, zero axis, overflow, then decoding.
5. A cancel is honoured at every old checkpoint, including before each row, and wins over a failure.
6. Pixels are sRGB, straight RGBA8, top row first, at exactly the target size.
7. On any failure nothing is owned by the caller and no native object is live.

## Packages and API

`odin/page_images` imports `vendor/gekko/image_codec` and `vendor/gekko/image_codec/container`. Its
public API does not change: `deck_*`, `thumbnail`, the OCR procedures and the statuses keep their
signatures. The public constants `MAX_SRC_AXIS` and `MAX_SRC_PIXELS` go; nothing used them outside
the package.

| Use | Gekko call |
| --- | --- |
| Open a page | `probe(bytes, {formats = DECK_FORMATS})`, then `info.displayed` |
| Render a page | `decode` with `DECK_FORMATS`, `Exact{w, h}`, premultiplied RGBA and the cancel token |
| Inline thumbnail | `decode` with `INLINE_FORMATS`, `limits.encoded = 16 MiB`, `limits.output = min(budget, MAX_OUTPUT)`, `Fit{edge, edge}`, straight alpha |

`DECK_FORMATS` is PNG, JPEG, WebP and TIFF. `INLINE_FORMATS` is PNG, JPEG, WebP and GIF.

**Page rendering asks for premultiplied pixels on purpose.** Gekko polls every 64 rows while it
converts alpha. Emaki polls before every row, and `test_cancellation_at_every_barrier` cancels at rows
3 and 7. So `render_page` keeps its row loop over `page.unpremultiply_rgba8`. This differs from the
migration table's "straight RGBA" setting; the pixels are the same.

### Checkpoints

| Old stage | New poll |
| --- | --- |
| `Entry` | Emaki `Entry`, then Gekko `Entry` |
| `After_Source` | Gekko `After_Source` |
| `After_Decode`, `Before_Alloc` | Gekko `After_Decode`, directly before the allocation |
| `After_Draw` | Gekko `After_Draw`, then `Publish` |
| `Row` | Emaki, before every row |
| `Before_Transfer` | Emaki |

### Error mapping

| Gekko error | `probe_image` | `render_page` |
| --- | --- | --- |
| `Too_Large` | `Overflow` | `Overflow` |
| `Unsupported` | `Unsupported_Type` if `container.scan` accepts the bytes, else `Invalid_Image` | Backend |
| `Truncated`, `Malformed`, `Native`, `Invalid_Argument` | `Invalid_Image` | Backend |
| `Out_Of_Memory` | not returned | `Out_Of_Memory` |
| `Cancelled` | not returned | `Cancelled` |

`thumbnail` returns false for every error.

### Ownership

- Encoded bytes are borrowed for each call. The deck keeps its own copy, as now.
- `bitmap_from_image` moves the pixels from `codec.Image` to `page.Rgba_Bitmap`. Both hold the
  allocator and are freed with `delete`. The image must not be destroyed after the move.
- `render_page` destroys the image on every exit between `decode` and the move.
- Gekko opens its own autorelease pool, so a plain worker thread is enough.

### Traps

- **A zero limit means "the ceiling" in Gekko.** `rich_images` passes the remaining budget, which can
  be 0. `thumbnail` must refuse a budget of 0 itself.
- **A limit above Gekko's ceiling is `Invalid_Argument`**, so the budget is capped with `min`.
- **Importers compile these tests without Gekko's hooks.** `odin test odin/rich_images` type-checks
  `page_images/*_test.odin`. The test files must therefore build with `IMAGE_CODEC_TEST_HOOKS` off,
  which is why `helpers_test.odin` has both branches of a `when`.
- **Two incompatible Odin declarations of one framework procedure can crash the pinned compiler.**
  Measured: a private `CGContextDrawImage` with its own rectangle type, linked with Gekko, stops
  with "Invalid type conversion". `pdf_source` declares `CGContextConcatCTM` with its own matrix
  type and links today. The new gate builds both packages together to keep it that way.

## Files

| File | Change |
| --- | --- |
| `odin/page_images/native_darwin.odin` | Keep file reading; `probe_image` calls Gekko |
| `odin/page_images/render_darwin.odin` | Rewritten over `codec.decode` |
| `odin/page_images/arith.odin` | Remove the three procedures and `MAX_SRC_*` |
| `odin/page_images/deck_darwin.odin` | `render_page` no longer takes the displayed size |
| `odin/mac/imageio/keys.odin` | Emptied to a package line and a comment |
| `odin/page_images/proofs/{Verified,Oracle}.lean` | Remove the source and edge parts |
| `odin/page_images/{arith,helpers,native,thumb,threads}_test.odin` | Use Gekko's hooks |
| `odin/page_images/codec_test.odin` | New |
| `odin/page_images/fixtures/fixtures.odin` | Add `png_header` |
| `odin/page_images/check.py`, `tests/scan_reader/check.py` | New dependencies, hooks flag, removed audit |
| `tests/gekko_image_codec/{check.py,coexist/main.odin}` | New gate |
| `mise.toml` | New task, and its entry in `[tasks.test]` |
| `.riela/workflows/page-images/verify.py` | Add the hooks flag to its direct test command |
| `odin/page_images/{implementation,tests}.md` | Describe the new structure |

`keys.odin` stays as an empty file because the workflow gate rejects deleted tracked files. The new
gate fails if anything is declared in it or imports it.

Measured production change (`native_darwin`, `render_darwin`, `arith`, `deck_darwin`, `keys`):
96 lines added, 447 removed.

`odin/pdf_source` is unchanged. Its bitmap context is Gekko's own documented gap 1.

## Lean and Quint

There is no new proof and no model change. Seven theorems leave with the code they describe:

| Removed from `Verified.lean` | Gekko `image_codec/Plan.lean` |
| --- | --- |
| `sourceAdmit_fits` | `pixelsOk_iff`, `bytes_fit` |
| `ceilDiv_mul_ge`, `ceilDiv_le` | same names |
| `thumbEdge_bounds`, `thumbEdge_sufficient`, `thumbEdge_least` | `edge_bounds`, `edge_sufficient`, `edge_least` |
| `thumbEdge_u64` | No counterpart. Gekko widens to `u64` in `plan.odin` but does not prove the bound; see [gap 3](#gekko-gaps). |

27 audited theorems remain; `check.py` requires at least 25.

## Tests

No existing test procedure is removed, and expected values stay the same. These parts change:

| Changed part | Where the case is covered |
| --- | --- |
| Oracle rows `edge` and `srcadmit` | Gekko `plan_rows`. `test_thumbnail_edge_directed` keeps its values and calls `container.thumbnail_edge`. |
| `BLEND_COPY == 17` in `thumb_test` | Gekko `copy_blend` and its `multiply-blend` control. The pixel check over a prefilled buffer stays. |
| Nth-acquisition injection | The same tests loop over every Gekko site that the call reaches. Open: 5 sites, 4 objects. Render: 9 sites, or 10 when reduced. |
| `native_float_props` in `test_floating_metadata_is_rejected` | Gekko has no such test. The gate runs the same test, with the same expected status, against a private Gekko copy whose float check always answers true. A normal run expects the file to open. |
| `audit_native_source` in `check.py` | The boundary check below |

### New tests in `codec_test.odin`

| Test | Independent expectation |
| --- | --- |
| `test_truncated_files_are_damaged` | PNG, JPEG, WebP and TIFF of 32x24 open whole. Cut at 25, 50, 75 and 90 percent and by one byte: `Invalid_Image` at index 0 and no thumbnail. |
| `test_open_error_mapping` | A complete GIF is `Unsupported_Type`; unknown data is `Invalid_Image`. The GIF's thumbnail is its colour table entry (10, 20, 30). Headers of 32769x1 and 8193x8192 overflow; 32768x1 and 8192x8192 do not. |
| `test_thumbnail_limits` | 30x10: edge 7 gives 7x2 (7*10/30 = 2.33), edge 2 gives 2x1. A budget of exactly 4*w*h passes, one byte less fails, and 0 fails. 16 MiB encoded passes, one byte more fails. |
| `test_scaled_orientations_match_upright` | Each orientation equals the upright render with pixels moved by the EXIF definition: exact for reductions, within 1 for an enlargement. |
| `test_cancellation_beats_allocation_failure` | `Out_Of_Memory` without a cancel, `Cancelled` with one |

`test_codec_hooks_are_enabled` in `helpers_test.odin` fails a package run without the hooks flag. The package
then has 61 tests.

### Boundary check

`tests/gekko_image_codec/check.py` fails if a production `.odin` file under `odin/`:

- names `ImageIO.framework`, `CGImageSource*`, `CGImageDestination*` or an ImageIO `kCGImage*` key;
- imports `mac/imageio`, or declares anything in it;
- in `odin/page_images`, has a foreign import other than `system:System`, imports
  `core:sys/darwin`, or names a CoreFoundation, `CGContext` or `CGColorSpace` symbol.

It also fails if `native_darwin.odin` or `render_darwin.odin` stops importing Gekko's codec. Four
planted violations on private copies must each be reported against the edited file.

### Mutation controls

| Control | Edit in a private copy | Test that must fail | Text in the failure |
| --- | --- | --- | --- |
| `shown-truncated` | A truncated probe opens as 1x1 | `test_truncated_files_are_damaged` | `damaged png cut` |
| `empty-budget` | Drop the zero-budget check | `test_thumbnail_limits` | `budget case` |
| `deck-gif` | Accept GIF in decks | `test_open_error_mapping` | `open_status(&s, gif)` |
| `ignored-orientation` | Render with `.Ignore` | `test_scaled_orientations_match_upright` | `scaled orientation` |
| `no-row-poll` | Poll every 64 rows | `test_cancellation_at_every_barrier` | `row 3: barrier never reached` |

A build failure does not count as detection.

## Gate

Insert before `[tasks."verify:page-catalog"]`:

```toml
[tasks."verify:gekko-image-codec"]
description = "Verify that images decode only through Gekko: boundary, damaged files, limits, orientation, linking and mutation controls"
depends = ["builds:prepare"]
run = "python -B tests/gekko_image_codec/check.py"
```

In `[tasks.test]` depends, add `"verify:gekko-image-codec"` directly after `"verify:page-images"`.

The gate runs at most four builds at once: the boundary check and planted violations, all package tests at
`-o:none` and `-o:speed`, the float-property run, the coexistence program at both levels, and the five
controls.

### Results

Run on the implemented checkout on 2026-12-24. All exit 0.

| Check | Result |
| --- | --- |
| `verify:gekko-image-codec` | Pass; every planted violation and mutation control detected |
| `verify:page-images` | Pass: 61 package tests at both levels, 27 audited theorems |
| `test:rich-images` | 5 of 5 pass |
| `test:page`, `test:pdf-source`, `verify:markup`, `verify:packages` | Pass |
| `tests/scan_reader/check.py` stages | All pass, run as two foreground halves because of the tool time limit, not as one `mise run verify:scan-reader` |
| Test builds of `rich_editor`, `document_host/native`, `workspace_host/consumer`, `scan_reader` | Compile (`scan_reader` has no test procedures of its own) |
| Full `mise run test` | Not run |

## Implementation steps

`$N` is the notes directory. Do not run the prototype's build outputs; only its patch is input.

1. Run `git apply --check "$N/prototype.patch"`, then `git apply "$N/prototype.patch"`. It contains
   steps 2 to 9. Read each file against this design; the patch is a draft, not a reviewed result. If
   it does not apply, write the files from the steps.
2. `arith.odin`: delete `source_admit`, `thumbnail_edge`, `thumbnail_dims_ok`, `MAX_SRC_AXIS` and
   `MAX_SRC_PIXELS`.
3. `native_darwin.odin`: keep the libc bindings, `Stat`, `read_file`, `fd_opened`, `fd_closed` and
   `fs_after_read_hook`. Delete the rest. Write `probe_image(bytes)` from the error table.
4. `render_darwin.odin`: write `codec_poll`, `poll`, `backend_result`, `bitmap_from_image`,
   `render_page` and `thumbnail`. `Render_Stage` keeps `Entry`, `Row` and `Before_Transfer`. The test
   seams `render_barrier` and `poll_hook` are called only under `when ODIN_TEST`; `poll_hook` runs
   before each read of the token.
5. `deck_darwin.odin`: drop the displayed size from the `render_page` call. Empty `keys.odin`.
6. Lean: remove the theorems above with both of their `#print axioms` lines, the `edge` and
   `srcadmit` rows, and the matching cases in `arith_test.odin`.
7. Tests: add the `Native_Obs` helpers with both `when` branches, port the five test files, and add
   `codec_test.odin` and `png_header`. In `threads_test.odin` a checkpoint is either a `Render_Stage`
   or a `codec.Stage`.
8. `odin/page_images/check.py`: allow the two Gekko imports and only `system:System`; expect the two
   Gekko directories in the closure; pass the hooks flag; allow `libobjc` and Foundation, which
   Gekko's autorelease pool links; remove `audit_native_source`; list the new tests.
   `tests/scan_reader/check.py`: replace `odin/mac/imageio` in the closure with the two Gekko
   directories, and in the copied trees with `vendor/gekko/image_codec` and
   `vendor/gekko/tests/image_codec/fixtures`.
9. Add the new gate, the mise task and the flag in the Riela workflow.
10. The patch does not touch the notes. Update `implementation.md` (lines 11-15, 26, 38-48, 75-76,
    106-114) and `tests.md` (lines 33, 43-52, 81) in `odin/page_images`. Leave `design.md` and the
    reviews as history.
11. Run `verify:gekko-image-codec`, `verify:page-images`, `test:rich-images`, `test:page`,
    `test:pdf-source`, `verify:markup`, `verify:packages` and `verify:scan-reader`. Independent tasks
    may run together, at most two at a time.
12. Update the status line and results here. Record unrelated failures; do not repair them. If a
    measured fact does not reproduce, report it instead of loosening a test.

## Gekko gaps

1. **Known but unsupported types.** `Unsupported` covers both garbage and recognised files such as
   HEIC. Needed: a separate error, or the detected type name in the result.
2. **Property type check has no test.** Needed: a hook that makes a property look like a float, and
   a test that expects `Malformed`. The private-copy run here can then go.
3. **Edge arithmetic bound.** `Plan.lean` has no counterpart to `thumbEdge_u64`.
4. **Row polling interval.** Alpha conversion polls every 64 rows. An option to poll every row would
   let Emaki drop its own loop.
5. **Bitmap context for `pdf_source`.** Already gap 1 in Gekko's document.

Duplicated between Emaki and Bukko: in-place unpremultiply (`odin/page/rgba.odin`, Bukko
`cover_cache`), already Gekko gap 3; and the decoders that Bukko still has, listed in the Gekko
migration table.

## Left open

- Deleting `odin/mac/imageio` once the workflow allows deleted files.
- A PNG with valid checksums but too few rows still opens. Gekko's `verify = .Stream` detects it at the
  cost of inflating twice; the old code accepted such files too.
- The status name `Invalid_Image` is not specific to truncation. A separate status would change the
  public enum and is not needed for this slice.
- Intel Macs are not checked.
