# odin/pdf_reader: test status

Step: test (Riela execution `pdf-reader-session-87`). Scope is `odin/pdf_reader` only; no git
write, network, dependency, `mise.toml` or GUI action was taken.

## Verification status: NOTHING HAS BEEN COMPILED OR RUN

Every shell command that would run `odin`, `mise`, `quint`, `lean` or even `odin version` was
refused ("requires approval") in this session, so no check has executed, no failing test was
found by running, and none was fixed by running. The only work possible was reading the
production code and writing tests. Treat all of it as untested; expect compile errors first
(`-vet` rejects unused imports, variables and shadowing).

## Added: `differential_test.odin`

Independent oracles, headless, no Metal. Names start with `test_diff_`.

| Test | What it checks | Oracle |
| --- | --- | --- |
| `test_diff_visible_pages_against_linear_scan` | `visible_pages` over n ∈ {0,1,2,5}, h ∈ {1,7,100}, scrolls at every slot start ±1, viewports around h and total | linear scan with `f32(i)*h`, plus the design theorem: slot i is in the window iff `S(i) < t` and `y < S(i+1)` |
| `test_diff_visible_pages_mixed_heights` | non-uniform slots (10, 1, 25, 3) through `set_text_heights` | the membership theorem with explicit starts |
| `test_diff_normalize_range_exhaustive` | all `count ≤ 4`, `start, end ≤ 6`, `u32` extremes | the definition `hi=min(end,N)`, `lo=min(start,hi)`; sentinel never in range |
| `test_diff_lod_pixels_properties` | LOD sweep over w, h, scale | `min(page_lod_width, max(trunc(cap),1))`, bounds 1..4096 |
| `test_diff_set_bounds_validation` | NaN, negative, infinite, overflowing sums rejected with state unchanged; zero area yields no demand | direct |
| `test_diff_wheel_sequence_model` | 400 pseudo-random pixel/line wheel steps | consumption rule, clamp to `[0, total-h]`, top slot by scan, `Page_Changed` only on change |
| `test_diff_single_keys_exhaustive_ranges` | every `[lo,hi)` and page, keys `pageup`, `pagedown`, `PageUp`, `Down`, empty | expected navigation from the range definition; key always propagates |
| `test_diff_released_reader_is_inert` | every entry point after release returns `Released`; late notify and second release do nothing | direct counters |
| `test_diff_hide_cancels_drag_and_blocks_input` | hide cancels drag, keeps subscription, empties demand; hidden press focuses only; show starts no demand | direct |
| `test_diff_range_change_cancels_excluded_drag` | drag survives a range that keeps its anchor, is cancelled when excluded | direct |
| `test_diff_highlight_replacement_is_atomic` | deep copy after caller mutation; bad colors (1.5, -0.1, NaN) leave the old set | direct |
| `test_diff_zoom_clamps_and_keeps_anchor` | 10→25, 999→400, anchor offset scales with zoom, setters silent | slot 0 at 200% is 1616 |
| `test_diff_allocation_denied_everywhere` | all injected allocation denied for `build_map` and `reader_init`: `Allocation`, no consumer, no subscription | tracking allocator + counters |
| `test_diff_repeated_lifecycle_has_no_leaks` | 12 reader lifecycles with zoom, highlights, drag, events, tickets, release mid-drag | tracking allocator leak and bad-free check, counters |

Pre-existing tests (not rewritten): `geometry_test`, `reader_test`, `cache_test`,
`rollback_test` (fail-n-th allocation sweeps for init, prepare, request, zoom, highlights, drag
growth, selection) and `metal_test` (1x/2x offscreen pixels, lease lifetime, injected
failures). The design gate "Overlay pixels at both scales" and "two tickets completing
independently" remain only as far as `metal_test.odin` covers them; I did not add to them
because no Metal run was possible to calibrate expected pixels.

## Code review findings (static, nothing run)

* No defect was found that I could prove without running. Items I could not settle:
  `visible_pages` when the scroll equals the total height exactly (my linear oracle expects the
  last slot; it depends on `hm.line_at_height` at `y == total`); this is exercised by the sweep
  (`y = total`) and will show up as a failure there if the heightmap returns N.
* `reader_init` reports `Allocation` for a failing staging array; the heightmap's own
  allocation is fail-fast by design and is not injectable.
* Test assumptions made without running: `reader_prepare` accepts a nil `Gpu` with
  `std_params()` and a zero-area reader yields a ticket with zero leases;
  `registry_pending` returns the subscription count first; `Env.reg.consumer_releases` counts
  reader releases.

## Commands to run (repository root, outputs under `.raven`)

```sh
out=.raven/pdf_reader; mkdir -p "$out"
odin test odin/pdf_reader -vet -debug -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/debug" 2>&1 | tee "$out/test-debug.log"
odin test odin/pdf_reader -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/speed" 2>&1 | tee "$out/test-speed.log"
# focused run of the new file
odin test odin/pdf_reader -vet -debug -define:ODIN_TEST_NAMES=pdf_reader.test_diff_visible_pages_against_linear_scan,pdf_reader.test_diff_wheel_sequence_model -out:"$out/focus"
```

The formal and replay commands are listed in `implementation.md`; none of them has run.
A host without a Metal device must fail `metal_test.odin`, not skip it.
