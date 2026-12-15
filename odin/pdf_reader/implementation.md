# odin/pdf_reader: implementation status

Step: implement (Riela execution `pdf-reader-session-87`). Everything is confined to
`odin/pdf_reader`; no dependency, `mise.toml`, git state or network was touched.

## Round 2 update (see `review-r2.md`)

Production: `push_stroke` checked allocation; `build_map`
rejects a nonfinite total after fallible `hm.try_init_heights`; `reader_scroll` clamps
`top = min(line, end-1)`; guards in `gpu_init`, `reader_prepare`, `ticket_encode`,
`ticket_submit`; `reader_init` refuses a live reader. Formal: `reader.qnt` rewritten (bounds,
zoom, wheel, demand, degenerate mouse_up, unmasked `INIT.dirty`, ghost-counter `notify_ok`,
13 `*_run` traces), `replay/main.odin` compares the new fields and has 13 negative controls,
`proofs/Reader.lean` extended. Additional commands: the mutation script
`tests/pdf_viewport_oracle/reader_mutations.py` and `MTL_DEBUG_LAYER=1` for the Metal tests.

## Verification

`MTL_DEBUG_LAYER=1 mise run test:pdf-reader` passed 73 tests per build,
13 fixed traces, 100 generated replays and 19 expected trace rejections.
The task supplies the trace directory and replay executable to
`tests/pdf_viewport_oracle/reader_mutations.py`. The [second review](review-r2.md)
records the device and coverage limits. After review, Raven audited 109
theorems, including membership derived from slot lookup bounds and the
minimum width of a projected positive span.

## Files

| File | Role |
|------|------|
| `geometry.odin` | Pure geometry: range normalization, slot heights, visible window, page rect, LOD width, colors |
| `registry.odin` | Owner-thread subscription registry: tokens never reused, one poll fans out, counters |
| `reader.odin` | `Reader`: lifecycle, setters, scroll/keys, drag/lasso/text selection, events, demand |
| `frame.odin` | Tickets (`reader_prepare`, `ticket_encode`, `ticket_submit`, `ticket_abort`, retirement), Gpu |
| `vendor/gekko/images` | Sampled page image shader (straight alpha source-over, scissor clipped) |
| `proofs/Reader.lean` | Range and geometry facts over `Nat` (omega only) |
| `reader.qnt` | Interactive transitions and release/unsubscribe, `safe` invariant, `*_run` cases |
| `replay/main.odin` | Replays ITF traces against the real reader, registry, tickets and a headless cache |
| `geometry_test.odin`, `reader_test.odin`, `cache_test.odin`, `rollback_test.odin`, `metal_test.odin`, `helpers_test.odin` | Tests |

The reader is a port of `crates/emaki-pdf-gpui/src/reader_view.rs` and `overlay.rs` at
`6937479572a8e8fa83aecd514469fa73a44d409d`, built on `odin/page`, `odin/heightmap`,
`odin/pdf_cache`, `odin/pdf_viewport` and `vendor/gekko`.

## Design decisions worth reviewing

* A nil `Gpu` gives a headless ticket that only holds leases. `ticket_complete_manual` stands
  in for the Metal completion handler, so the replay and the lifetime tests run without a GPU.
* Image leases are held by the ticket until the command buffer is terminal, independent of the
  reader and of cache eviction (`test_metal_lease_survives_release`).
* The registry polls the cache once and notifies every subscriber when `processed > 0`, also if
  the poll reports an error. Notification only sets a dirty flag.
* Prefetch is an extension (visible pairs first, then missing neighbors clipped to `[lo, hi)`);
  it is on by default and `reader_set_prefetch(false)` restores the Rust demand.
* The fallible heightmap constructor stages sparse entries and prefix sums before publication.
  Rollback tests cover all three zoom allocations, the registry, cache and ticket arrays.

## Model coverage vs proof scope

* `proofs/Reader.lean`: unbounded `Nat` facts about `normalize_range`, `in_range`, prefetch
  clipping, half-open tiling, the visible end line, scroll clamping and counter balance. It does
  NOT cover `f32` arithmetic, allocation, threads, the cache or Metal.
* `reader.qnt`: a bounded model (3 pages, at most 3 tickets, 4 moves) of layout, tool, range,
  current page, visibility, drag, dirty/notification, tickets (prepare, submit, complete, retire,
  abort), unsubscribe and release. Its `safe` invariant covers: range and current-page bounds,
  drag only on a live reader with a tool, one consumer release, release implies no
  subscription/consumer/drag, and ticket conservation (`prepared = aborted + live + retired`,
  `submitted = retired + live submitted`). Pixels, `f32`, allocation and threads are not modeled.
  The model leaves out the highlight, zoom, wheel and Single/Continuous scroll paths; these are
  Odin tests only.
* Model assumptions the replay will confirm or refute: a Lasso polygon after two fixed moves
  and a TextDrag rectangle after one move are valid (one `SelectionExtracted`); `warm` makes all
  visible pages resident so a prepared ticket holds `hi - cur` leases (Continuous) or 1 (Single).

## Commands (run from the repository root; outputs under `.raven`)

```sh
out=.raven/pdf_reader; mkdir -p "$out"
.raven/raven lean prove odin/pdf_reader/proofs/Reader.lean
.raven/raven quint check odin/pdf_reader/reader.qnt
odin build odin/pdf_reader/replay -vet -vet-packages:main -out:"$out/replay"
quint test odin/pdf_reader/reader.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$out/{test}.itf.json"
# replay each trace with "$out/replay" (see the raven quint replay convention)
RAVEN_RUNNER=odin/pdf_reader/replay .raven/raven quint test odin/pdf_reader/reader.qnt safe 100 60 12345
quint run odin/pdf_reader/reader.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
odin test odin/pdf_reader -vet -debug -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/debug"
odin test odin/pdf_reader -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/speed"
```

The coordinator owns `mise run test`; `mise.toml` is unchanged. A machine without a Metal
device must FAIL `metal_test.odin` (`renderer_init` is asserted), never skip it.
