# Drawing fixture migration: implementation

Basis: Emaki HEAD `ccc40e6`, Gekko `7c92b72` (includes `6ad2288`, the real `.Array_2D` diagnostic kind),
macOS, Odin dev-2026-12. Design: `tests/drawing-fixtures/design.md` (approved, `design-review.md`).
Scope: the six harness files plus the documents in this directory. No write to git, vendor, production
sources, other tests, models, gate scripts, inventory, mise or workflows.

## What changed

| File | Change |
|---|---|
| `odin/drawing_view/harness_test.odin` | `#+test`, `#+build darwin`. `Rig` embeds `gt.Fixture` (`using fixture`), keeps `pp`, `tp`, adds `t` and three in-place `Slot{color, cmd, used}` for A, B and the Busy probe. `rig_init` checks `.Ok`, `gt.renderer(&r.fixture) == &r.renderer` and `gpu.ready`, unwinds in reverse. `rig_destroy(&r)` discards and releases each outstanding slot with `.Ok` checks, destroys painters, then `gt.destroy`. `pass_begin` returns a `Pass` holding only borrows; owners never move. `pass_finish`: end, `stage_bgra`, commit, wait through `.Pending`, `take_bgra`, close, release, RGBA decode; every path discards or settles. `render_frame` retires `sub` with `frame_done` whenever `sub.frame != nil`, even if finishing failed. Oracle, allocator and pixel helpers are unchanged apart from `gpu.Rect`. |
| `odin/drawing_view/acceptance_test.odin` | `#+test`. Bad attachments are borrowed from live `gt.make_diagnostic_pass` children (`.RGBA`, `.Sample_Only`, and a real `.Array_2D`) through a separate recording command and color, then discard, release color, release child. The array case requires rejection before any setter and a successful subsequent render. Nil encoder case unchanged. |
| `odin/drawing_view/interleave_test.odin` | `#+test`. `render_observed` does begin, `gt.pass`, `gt.handle`, `gt.target`, `text.validate_pass_descriptor`, then `gt.observe` with a callback that uses only the supplied command (`gpu.begin_overlay`, `frame_encode`, `gpu.end_overlay`), then stage, commit, wait, `take_bgra` (temp allocator), close. False callback, imbalance or any pre-submit failure discards before `frame_done`. Coalescing pairs: positive draws and instances and equal measured `Counts` with and without preview. Empty, omitted-only and off-ink: exactly `{opens=1, ends=1}`. Sprite capacity: fresh `[256]gt.Event` per observation and the exact event prefix from the design. The 4x4 handoff clip uses `gpu.set_clip`. |
| `odin/drawing_window/gpu_test.odin` | `#+test`. Each test owns a stack `gt.Fixture` destroyed after every host. `render_offscreen` uses direct fixture operations: partial compose or recoverable staging failure still commits, waits and closes, then reports failure; any live `enc_sub` is retired on every failure; the ticket transfers only after the image is built. Wrong attachments: observed `compose_encode` on a `.BGRA` width-1 and a full-size `.RGBA` diagnostic pass requires `invoked && !callback_ok && status == .Ok`, error, nil submission, zero events and all-zero `Counts`. |
| `tests/drawing_roundtrip/main.odin` | Fixture in `run`, painters bound to its renderer, fixture destroyed last with a checked status. `encode_readback` settles every GPU obligation (discard before ticket retire, close, release) before `render` asserts. `take_bgra`'s owned slice is returned and deleted by `check`. Same asserts, same output line. |
| `odin/drawing_view/bench_interleave/main.odin` | No native imports. `Host` embeds `gt.Fixture`. Two persistent private colors per scale. Parity per camera: both routes prepared from identical inputs, read back with `stage_bgra`/`take_bgra`, exact BGRA compare with first differing coordinate, then one `gt.observe` per route (`nil` events) requiring one open, one end and positive measured draws and instances. Memory audit uses `gt.memory` plus the tracking allocator. Timed samples follow the design protocol (observation never used for timing). Scenes, PRNG, hashes, CLI, CSV columns and workloads are the original text. |

Manual `NS.AutoreleasePool.alloc()->init()` and `drain` are gone. Lexical `NS.scoped_autoreleasepool()`
blocks surround only external painter or encode work, never `gt.begin`..`gt.close` or `gt.init`..`gt.destroy`.

## Retry 2: review findings resolved

1. **Missing observed-count check on the invalid-tail pair.** In
   `interleave_text_cull_preserves_limits_invalid_tails_and_special_lines` both renders now call
   `render_observed` directly and keep their `Obs`. The test asserts `expect_drawn` on the before and
   after observations and `expect_same_counts(after, before)` next to `expect_bgra_identical`. The
   `render_bgra` wrapper, which discarded `obs`, is deleted. The unused `f` parameter of `obs_abandon`
   is removed with it.
2. **Stale evidence.** This document and `tests.md` are rewritten. The Retry 1 failure sections, the
   "stays untagged" claim for `harness_test.odin` (it carries `#+test`), the old basis and the dangling
   "one exception" are gone. No exception remains.
3. **Non-blocking notes, also done.** `measure_memory` now keeps the `rf_prepare` code and fails the
   report with the error name if it is not `Error.None` (after the frame is still destroyed). The deferred
   `rf_destroy` in `run_parity_one` sets `ok = false` when teardown is refused.

## Preserved invariants

Independent oracle, real rendering, all negative controls, tolerances, ticket histories, allocation
limits and lifetime assertions are kept. Observation checks were added where the design asks for real
counts; none are synthetic. No check was skipped, weakened, mocked or hardcoded.

## Build boundaries

The array case passes a private two-slice, single-sample BGRA8Unorm render target, so the test fails to
compile against a Gekko without `.Array_2D`. All drawing view and window test files use `#+test`. The
benchmark driver is staged by `tests/drawing_bench/check.py` (frozen baseline sibling, four blob hashes);
a bare `odin build` of `bench_interleave` needs that staged sibling.

## Verification status (honest record)

- The last passing run is `.raven/drawing-fixtures-check.log` (completed 2026-12-15 23:07:32, all gates
  exit 0, `Remaining native references []`). It was taken **before** the Retry 2 source edits above.
- In Retry 2 my shell permissions refused every `odin build`, `odin test` and `mise` invocation, so the
  edited `interleave_test.odin` and `bench_interleave/main.odin` are **unverified by me**. The edits are
  small and local (a call-site change, one extra assertion trio, a removed wrapper and parameter, two
  added failure paths), but they have not been compiled.
- Coordinator action: rerun the four verifier commands and regenerate `.raven/drawing-fixtures-check.log`.
  Pay attention to `-vet` unused-variable errors in the two edited files first.
