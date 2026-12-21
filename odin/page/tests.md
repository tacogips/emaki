# Page core checks

Commands (run from the Emaki checkout, all in the foreground, logs under `.raven/`):

```
mise exec -- odin check odin/page -no-entry-point -vet
mise exec -- odin test odin/page -vet -out:.raven/page-test
RAVEN_LEAN_SRC=odin/page/proofs .raven/raven lean prove odin/page/proofs/Verified.lean
```

## Results

| Pass | State |
| --- | --- |
| Review baseline (before the corrective pass) | Verified by the reviewer: `odin check -vet` exit 0; 57/57 tests, 0 leaks, 0 bad frees, also under `-o:speed` and `-disable-assert`; `raven lean prove` exit 0 (77 declarations, 54 theorems, standard axioms only). Logs: `.raven/review-page-*.log`. |
| Independent review after the corrective pass | Recorded in `review.md`. `odin check -vet` exit 0, 65/65 tests in default, `-o:speed` and `-disable-assert` builds with no leaks, and `raven lean prove` exit 0. The two rows below describe the earlier turns that could not run commands. |
| Corrective pass (findings 1-5) | **Not run.** The shell denied `odin` and `raven` in this session, so the edits below were made with file tools only and are unchecked. The coordinator must run the three commands above; expected 65 tests. `proofs/Verified.lean` was not changed. |
| Test pass (after the corrective pass) | **Not run.** `mise exec -- odin check ...` and `mise run test` both required approval and were not granted, so there is still no compile or test evidence for the corrective edits. No logs exist for this pass. |

## Test inventory (counted with `grep -c '^@(test)'`)

| File | `@(test)` procs |
| --- | --- |
| `coords_test.odin` | 9 |
| `embed_spec_test.odin` | 12 |
| `model_test.odin` | 17 |
| `search_test.odin` | 11 |
| `selection_test.odin` | 16 |
| `helpers_test.odin` | 0 (shared helpers) |

Total: 65 test procedures (57 before the corrective pass). They cover the design's
boundary examples, the 260-case differential against a u128 oracle, exhaustive
small-domain cases and allocation-failure injection.

## Added in the corrective pass

- **Finding 1 (`selection_test`):** reversed raw box `{20,20,10,10}` still hits an edge-crossing
  sliver but misses a polygon strictly inside it (Rust `HitBox` semantics, no swap); the
  normal box hits it; polygons with 0, 1 or 2 vertices never overlap.
- **Finding 2 (`embed_spec_test`):** invalid UTF-8 `src` (lone `0xff`, truncated sequence,
  surrogate, overlong, above U+10FFFF) is `.Invalid` for page, book and named parsing with
  zero allocations; valid multibyte `src` is kept verbatim.
- **Finding 3 (`model_test`):** zero or released `Cancel_Token`: cancel is a no-op,
  `is_cancelled` is false (documented in `model.odin`); `retain` still traps.
- **Finding 5:** full `120..=4000` projection sweep for `Norm_Rect{1,1,2,2}`; `expand_sentence("One. Two.", 0, 4) == (0, 4)`;
  Japanese `猫です。犬です。` through `select_lasso`; ` `, ` `, `　` escapes instead of literal characters;
  two empty expanded spans join to `"\n"`; `-1e-400` crop edge is `0`; `render_error_backend` empty message and OOM;
  static (`release == nil`) leases; 8-thread `Cancel_Token` retain/cancel/release; allocation failure inside
  `page_source_text_layer` after earlier pages matched; `Match_List` survives invalidated lease buffers.

## Straight RGBA8 rows

The in-place conversion runs over all 65,536 channel and alpha pairs for
each of the three color positions. A separate quotient and remainder oracle
checks the half-up rule. Partial final pixels must fail before any write.
The Lean proof establishes rounding equivalence, saturation, zero and opaque
cases and the numerator bound. Slice mutation and channel order are covered
by the Odin tests.
