# Image deck implementation

The deck exposes image files through the page API. It publishes OCR text
layers and holds earlier generations alive through outstanding leases.
See [verification](tests.md) and the [independent review](review.md).

## Layout

| Path | Role |
| --- | --- |
| `arith.odin` | Pure private decisions: target admission, render precedence, offsets, source admission, capacity, thumbnail edge, unpremultiply, word step, reference-count decisions, path key, thumbnail size checks. Mirrors `proofs/Verified.lean` name for name. |
| `ocr.odin` | OCR types (`Ocr_View` borrowed, `Ocr_Doc` owned), `Status`/`Error`, the one allocation-free validator `ocr_validate`, `Snapshot` (reference counted, immutable), `ocr_to_text_layer`. |
| `ocr_json.odin` | Bounded RFC 8259 reader (`parse_ocr_sidecar`) and two-pass deterministic writer (`serialize_ocr_sidecar`). |
| `native_darwin.odin` | libc file reading, CoreFoundation/ImageIO/CoreGraphics bindings (private), probing, fault-injection and balance counters. |
| `render_darwin.odin` | `render_page`: cancellable ImageIO thumbnail render with explicit sRGB RGBA8 unpremultiplication. |
| `deck_darwin.odin` | `deck_open`, `deck_source`, `deck_attach_ocr`, `deck_destroy`, the static `Page_Source_Table`. |
| `fixtures/` | Test-only byte builders (PNG, TIFF with orientation, flat-color JPEG and lossless WebP) plus libc file helpers; `fixtures/gen` writes the three deck pages for the consumer. |
| `consumer/` | Separate executable and tests using the public API only. |
| `replay/` | ITF replay runner with the per-serial reclamation tracker. |
| `images.qnt` | Quint model. |
| `proofs/Verified.lean`, `proofs/Oracle.lean` | Pure proofs and the IO driver that prints oracle rows. |
| `check.py` | Gate. |
| `tests/` | Home for minimized regression traces (empty: no genuine divergence has been observed). |

`odin/page` is untouched and independent of this package. Production imports are `base`,
`core` and `../page`, plus the `System`, `CoreFoundation`, `ImageIO` and `CoreGraphics`
foreign libraries; `check.py` audits both the imports and the compiler dependency lists.

## Decisions

1. **Reads once, decodes from owned bytes.** `deck_open` reads each file into an owned buffer
   (`read_file`) so metadata and pixels derive from the same immutable bytes. This trades
   compressed storage for consistency, unlike Rust's reopen on every render. The descriptor is
   opened `O_RDONLY|O_NONBLOCK|O_CLOEXEC`, symlinks are followed, `fstat` must report a
   regular file, size is checked before allocation, reads handle short and interrupted
   calls, EOF is probed, and device, inode, size and nanosecond mtime are compared before and
   after. A hook (`fs_after_read_hook`) lets tests mutate the file inside that window.
2. **Metadata only at open.** `probe_image` creates a no-copy CFData and an ImageIO source with
   `ShouldCache = false`, requires an allowlisted UTI, complete source and frame status,
   integer (non-float, lossless SInt64) width, height and optional orientation in 1…8, and
   applies the source admission limits. Displayed dimensions swap for orientations 5…8.
3. **Thumbnail-bounded render.** `thumbnail_edge` (proved) chooses the smallest proportional
   `kCGImageSourceThumbnailMaxPixelSize` sufficient for both capped target axes; the returned
   size is checked by `thumbnail_dims_ok`. There is no full-decode fallback. ImageIO applies
   the orientation transform exactly once. The result is drawn into a `bitmap_init` buffer
   with an sRGB colour space, premultiplied-last big-endian 32-bit layout, copy blend and high
   interpolation, then unpremultiplied per pixel with the proved formula.
4. **Cancellation.** `poll` runs at entry, after source creation, after the thumbnail,
   before allocation, after drawing, once per row and before transfer. Every native failure
   goes through `backend_result`, which checks cancellation first so cancellation wins.
5. **Snapshots.** One `Snapshot` per publication holds copies of block text and word boxes
   and an atomic `u64` reference count. The slot owns one reference; each lease owns one; the
   writer owns the displaced slot reference until after unlock. `refs_retain` is a CAS loop
   that refuses a zero or saturated count; `refs_drop` frees on the last drop with the
   snapshot's own stored allocator. The deck mutex covers slot pointer reads and swaps only;
   building, freeing and every foreign call run outside it.
6. **One validator.** `ocr_validate` is allocation free and runs before serialization,
   standalone conversion, attachment and on every parsed document, so the same malformed
   typed view produces the same status on all of them.
7. **Error channels.** `Error{status, res, index}` carries either a domain `Status` or a
   `page.Resource_Error`, never both. Budget excesses (including nesting over 64 and output
   over 16 MiB) are `.Overflow`; allocator refusal is `.Out_Of_Memory`.
8. **Reclamation oracle.** The replay runner opens the deck with its own tracking allocator.
   Each publication attempt runs under a fresh serial; addresses map to serials so frees are
   attributed to the allocating attempt. The model's `reclaimed` set is compared with the
   serials whose live allocation count returned to zero.
9. **Test seams are package-private.** `native_inject_at`, `native_float_props`,
   `fs_after_read_hook`, `render_barrier`, `native_live`, `fd_opened`, `fd_closed` are only
   touched by `_test.odin` files in the same package and are zero/nil in production.

## Differences from the Rust reference (6937479)

| Rust | Odin | Why |
| --- | --- | --- |
| `image::image_dimensions` and `image::open` on every render, stored axes | Bytes read once; ImageIO probe; **displayed** (EXIF-oriented) axes everywhere | Consistent metadata/pixels/OCR coordinates; fixes misregistered boxes on rotated scans. |
| `resize(..., Triangle)` after a full decode | ImageIO thumbnail at a proved edge, CoreGraphics high-quality draw | Avoids full-resolution decode when a thumbnail suffices; pixel values can differ from Triangle. |
| Any format `image` supports | PNG, JPEG, WebP, TIFF by exact UTI | Bounded, explicit surface. |
| `attach_ocr` overwrites a `Vec<Option<Arc<TextLayer>>>` slot (needs `&mut self`) | Concurrent, reference-counted publication under a mutex; replacement keeps prior leases alive | Matches the concurrent `Page_Source` contract. |
| No dimension check at attach | `Dimension_Mismatch` unless the sidecar size equals the displayed size | Prevents misregistered boxes. |
| `page_width`/`page_height` any `u32`, including zero | Zero is `Schema` | Zero-sized pages cannot register boxes. |
| `serde_json`: lenient numbers (`1.0` for `u32` accepted by serde? no, rejected) and unknown fields skipped | Strict RFC 8259; integers for version/size must be unsigned integer tokens; unknown fields skipped within the same budgets | Deterministic, bounded grammar. |
| Confidence checked only when present, but an unmatched word may still pass | Checked on every word (finite, in [0,1]), also on serialize | One validator for all entry points. |
| Words that are not found get an empty `cursor..cursor` range removed later by `validate()` | Skipped at placement; the layer is still validated and must remove nothing (`ensure`) | Same result, no transient invalid spans. |
| `serialize_ocr_sidecar` is infallible and uses `serde_json` | Validated, escaped-size-checked, deterministic writer; confidence shortest round-trip, `-0` as `0`, explicit nulls | Callers can build invalid models. |
| Render allocates `Vec<u8>` of any requested size | Axis, pixel and byte limits, zero axis is a Backend error with an owned message, bad page and cancellation precedence are fixed | Bounded allocation; precedence is proved. |

## Review of every original test (`tests/deck_ocr.rs`)

| Original | Odin counterpart | Preserved assertions |
| --- | --- | --- |
| `exhaustive_round_trip_and_validation`: loop 0..=10000 over both rectangle families with serialize→parse equality | `ocr_test.odin: test_exhaustive_round_trip` | 20,002 cases, 12×16, "word", confidence 0.5, full model equality. |
| same: input with `extra:true`, omitted language, `[0.00074,0,0.00074,1]` → x edges 7 and 8, serialized `0.0007,0.0000,0.0008`, reparse equal | `test_reference_validation` | Identical expectations. |
| same: reject `[-0.0001,0,1,1]`, `[0,0,1.00001,1]`, `[1,0,0,1]`, `["NaN",0,1,1]`, confidence 1.5, version 2, missing `blocks` | `test_reference_validation` | Each rejected, now with the specific status (`Geometry`, `Schema`, `Confidence`, `Version`). |
| `deck_search_and_selection`: three 12×16 pages (PNG/JPEG/WebP, RGB 12,34,56), count 3, metadata 12×16, no text support, empty `猫` search | `native_test.odin: test_deck_search_and_selection` | Same fixtures, now generated natively (WebP is lossless VP8L). |
| same: PNG render 120×160 = 76,800 bytes, pre-cancelled 1×1 → `Cancelled` | same | Plus exact pixel colour at both corners. |
| same: `repeated_words.ocr.json` → ranges `0..3`, `4..7`; attach; two ordered `猫` matches | `ocr_test.odin: test_text_layer_ranges`, `native_test.odin: test_deck_search_and_selection` | Ranges and rectangles checked. |
| same: `two_column.ocr.json` and square (1100,1100)–(1900,1900) → `"Alpha one."`; without text empty raw ranges and a crop rectangle | `ocr_test.odin: test_two_column_selection_on_layer`, `native_test.odin: test_two_column_through_deck` | Through a leased layer from the deck as well. |
| (none) Japanese selection | `test_japanese_search_and_selection_on_layer`, `test_japanese_search_and_lasso_through_deck` | `猫です。犬です。`: search `犬` → block 0, raw `[12,15)`, expanded `[12,24)`, text `犬です。`, owned results re-checked after leases and deck are gone. |

The two JSON fixtures are embedded verbatim as `REPEATED_JSON` and `TWO_COLUMN_JSON`.

## Verification map (what proves, what samples)

* **Proved** (`proofs/Verified.lean`): cell product fits `u64`; admission and
  tag equivalences; entry precedence; last-byte offset bound; source admission fits; capacity
  check equals the sum test; thumbnail edge bounds, sufficiency and leastness; unpremultiply
  range, zero alpha, `u32` fit and opaque identity; word placement ordering and bounds by
  induction; retain/drop decisions; reference-count conservation, "leased is never freed" and
  non-resurrection for the abstract ownership machine.
* **Sampled**: package and consumer tests in both modes, the Lean oracle rows (every
  `unpremul` pair, ~2,000 thumbnail cases, admission, offsets, word steps, retain/drop), the
  Quint random and directed traces, the replay, and targeted negative controls.
* **Not covered by either**: compiler correctness, atomics and memory ordering, CoreFoundation
  and ImageIO behaviour, decoder output, UTF-8 decoding and `find_bytes`, scheduler fairness.
