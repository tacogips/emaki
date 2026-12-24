# Test inventory and evidence

## Verified on 2026-12-15

The macOS gate passed all 55 package and 5 external consumer tests in both
build modes. Raven audited 34 named theorems. The oracle matched 69,873
rows, including all 65,536 channel and alpha pairs. Rust Quint produced
50 random and 5 directed traces. Both builds replayed all 55 traces and
rejected the targeted negative controls. See [review](review.md) for the
repair checks, including actual ImageIO thumbnail dimensions, copy blending,
cancellation, concurrent replacement and reclamation.

## Verified on 2026-12-24 (decoding through Gekko)

`mise run verify:page-images` passed with 61 package tests in both modes, 27 audited theorems,
67,740 oracle rows (all 65,536 channel and alpha pairs) and 55 replayed traces per mode.
`mise run verify:gekko-image-codec` passed: the boundary check and its four planted violations,
the package tests, the float-property run, the image and PDF link program and five mutation
controls.

## Reproducible commands (from the repository root)

| Purpose | Command |
| --- | --- |
| Whole gate (the only evidence source) | `mise run verify:page-images` |
| Gate summary | The gate prints its unique run directory and `manifest.json` path. |
| Package tests, one mode | `mise exec -- odin test odin/page_images -vet -o:none -define:IMAGE_CODEC_TEST_HOOKS=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/page-images-test` (repeat with `-o:speed`) |
| Decoder boundary and controls | `mise run verify:gekko-image-codec` |
| Consumer tests | `mise exec -- odin test odin/page_images/consumer -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/page-images-consumer-test` |
| Proofs | `RAVEN_LEAN_SRC=odin/page_images/proofs .raven/raven lean prove odin/page_images/proofs/Verified.lean` |
| Model | `quint typecheck odin/page_images/images.qnt` then `quint run … --backend=rust --invariant=safe` |

`check.py` writes one log per step plus `manifest.json` (argument arrays, exit codes, seeds, tool
versions, counts, absolute log paths) under `.raven/page-images-check-<time>-<id>/`. It fails on a
missing tool, nonzero or unexpected exit, timeout, truncated log, a test count that differs from the
`@(test)` count in the sources, or missing evidence.

## Proof scope versus sampled evidence

| Kind | What it establishes | Where |
| --- | --- | --- |
| Proved (universal over `Nat` with stated machine bounds, no `sorry`, no custom axioms, axiom report audited per theorem) | size, offset, capacity, word-step and reference-count decisions | `proofs/Verified.lean` via `raven lean prove`, plus `lean -o` for the audit |
| Sampled comparison | production `arith.odin` equals the Lean definitions on every oracle row (`ORACLE OK rows=…`); an exact mismatch names case, field, expected and actual | `proofs/Oracle.lean` → `test_lean_oracle` |
| Sampled model | publication, leases, failed replacement, cancellation, release, close under random (50 traces, seed 165) and 5 directed runs | `images.qnt` with `--backend=rust` |
| Sampled replay | the same ITF traces driven through the public API with a per-serial tracking allocator | `replay/` |
| Sampled tests | everything else below; none of it is a proof | `*_test.odin` |

## Package tests (`odin test odin/page_images`, `-o:none` and `-o:speed`, `-vet`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`)

| File | Covers |
| --- | --- |
| `arith_test.odin` | directed arithmetic, Gekko's thumbnail edge, exhaustive unpremultiply, retain/drop, path key, `test_lean_oracle` |
| `ocr_test.odin` | 20,002-case round trip, reference validation, strict JSON grammar, depth 63/64, caller-view validation, confidence text, budgets, ranges, Japanese and two-column selection, buffer independence, allocation-failure sweeps, zero-value destroy |
| `native_test.odin` | deck search and selection (incl. Japanese), EXIF orientations 1–8 with exact pixels, alpha/gray/scaling, PNG/JPEG/WebP, render precedence, open failures, FIFO, symlink, duplicates, in-place change, replacement after open, native fault injection at every Gekko site reached by open and render, float metadata (expected to open here; the Gekko gate repeats it against a copy that reports floats), attach precedence and failed replacement, exact lease reclamation, allocation-failure sweeps |
| `thumb_test.odin` (retry 3) | real-ImageIO thumbnail requests through Gekko's hooks: requested edge and returned size for 4000×3000→32×24, 400×100→100×100, 2000×40→40×40, 12×16→120×160, 7×3→2×2 and swapped axes, with exact pixels; per-format request; no decode on rejected renders; copy blend over a nonzero destination |
| `threads_test.odin` (retry 3) | cancellation at every Emaki and Gekko checkpoint from a second thread with a retained token; cancellation beating an injected native failure at every site; allocation-failure sweep of OCR replacement with the old layer published and leased; seven-thread barrier-coordinated readers, writers, failing writer and renderers, leases held across swaps and close and released in interleaved orders on three threads |
| `malformed_test.odin` (added by the independent pass) | truncation of PNG, JPEG and WebP at every sixteenth plus the first 23 bytes and the last byte; single-byte inversion over the first 64 bytes of each format; 64 bytes of trailing garbage; Unicode, emoji, space, newline and combining-character path names with an exact first-pixel check. Contract per input: open fails with `Invalid_Image`, `Unsupported_Type` or `Overflow` and no deck state; or it opens and a render returns exactly `w*h*4` bytes or fails with no pixels. Tracking allocator, native object balance and descriptor balance are checked |
| `codec_test.odin` | truncated PNG, JPEG, WebP and TIFF are damaged; open error mapping and source limits; thumbnail budget and size limits; reduced orientations match upright; cancellation beats allocation failure |
| `helpers_test.odin` | shared helpers, and `test_codec_hooks_are_enabled`, which fails a run without the hooks flag |

The truncation and corruption tests intentionally do not assert which side of the contract each
input lands on, because that is ImageIO behaviour. They assert only that every outcome stays inside
the contract, and the complete file must render. If a divergence is found, minimize it and check it
in under `tests/`.

## Consumer (`consumer/`)

A separate executable and `consumer_test.odin`, using only the public API. `check.py` additionally runs
the compiled consumer, in both modes, on: no arguments (exit 2); an empty file, a junk file, an
8-byte PNG header, a 3-byte prefix (each `Invalid_Image` at the right index); a directory and a FIFO
(`Not_Regular`); a missing path (`IO`); a valid page followed by junk (index 1); and a Unicode and
space file name that must render. It also checks `otool -L` against the three allowed frameworks,
`libSystem`, and the `libobjc` and Foundation that Gekko's autorelease pool links.

## Gate additions from the independent pass

* `audit_test_inventory`: fails when any required `@(test)` procedure is absent.
* `stress_repeats`: runs each compiled package test binary 3 times (`-o:none`) and 5 times (`-o:speed`)
  to expose flaky concurrency or lease tests.
* `malformed_consumer_runs`: the compiled-consumer cases above.
* `replay_regressions`: replays every `tests/*.itf.json` in both modes. The gate also fails when the
  Lean step produced no oracle, rather than silently skipping the package tests.
* The lease control now requires the exact line `field leases[0].content_is_gen_4: expected true actual false`.

## Negative controls (driven by `check.py`, each with a clean baseline afterwards in both modes)

1. Oracle row `admit 32 24 = ok 3072` changed to `3073`: expects `ORACLE MISMATCH … field=bytes expected=3073 actual=3072`.
2. ITF lease content generation altered in one held lease: expects step, action `publish` and the lease field diff.
3. ITF render status `cancelled` changed to `ok`: expects the status diff.
4. Quint mutant that overwrites a held lease on publication: expects a `leaseStable` violation.
5. (retry 3) Mutant replay builds (`-define:PAGE_IMAGES_REPLAY_MUTANT=`): 5a `partial_free` (a still-leased displaced generation loses one allocation) expects `serial[N].leased_unchanged.*`; 5b `failed_leak` (a failed attach leaves a live allocation) expects `serial[N].failed_attach.live_allocs: expected 0 actual 1`; 5c `close_leak` (close leaves a base allocation) expects `serial[0].close_base.live_allocs: expected 0 actual 1`. Each in both modes, then clean baselines.
6. Decoder boundary: `tests/gekko_image_codec/check.py` replaces the earlier static audit of the private ImageIO code.

## Original Rust tests

| Rust test | Odin |
| --- | --- |
| `exhaustive_round_trip_and_validation` | `test_exhaustive_round_trip`, `test_reference_validation` |
| `deck_search_and_selection` | `test_deck_search_and_selection`, `test_two_column_through_deck`, `test_text_layer_ranges`, `test_two_column_selection_on_layer` |

Differences are recorded in `implementation.md`.
