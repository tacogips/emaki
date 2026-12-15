# Metal painter implementation

See [tests.md](tests.md) for the executed acceptance checks and known gaps.

Round 4 changes: `example/adapter.odin` now propagates `Outcome.failed` from `chart_event` on
`.Enter`/`.Move`/`.Leave` of `adapter_pointer` (R3-M1) and clears `hot`/`press` on a `.Leave`
that hits the measurement-failure early exit. New `example/adapter_failure_test.odin`
(countdown allocator sweep over every allocation of a hover rebuild for Move, Enter and Leave;
`failed == (errors grew)`, and at least one injected failure must surface) and
`tests/render_consumer/acceptance_test.odin` (the R3-H1 acceptance matrix, see `tests.md`).
`adapter_test.odin`'s `fixture` takes an optional allocator and is no longer file-private. No
painter code changed.

Parent contract: `../design.md` (reviewed) and `design.md` here. No existing file outside
`metal_notes`, the root painter files, `example` and `tests/render_consumer` was edited.

## Files

Root `package chart_view` (Darwin only, no Gekko window import). The builder, measurement,
sprite and chart drawing files carry `#+private`: they are package internals. Only the
painter API, the scene input items, the lifetime state machine and `quota_height` are
exported.

| File | Role |
| --- | --- |
| `lifetime.odin` | Pure lifetime state machine: one in-flight frame, tokens with generation, phases Idle, Reserved, Prepared, Encoded, Submitted, Faulted; `life_verify` checks the invariant. Mirrors `metal_notes/Lifetime.lean` and `lifetime.qnt`. Public (the ITF replay imports it). |
| `painter.odin` | Public types, `painter_init/close/destroy`, config bounds, stats, counting allocator wrapper (`Heap`), measurer attach/detach. |
| `measure.odin` | CoreText width and fit through Gekko text stops, hashed bounded cache, latched failure. `fit` rechecks the independently shaped prefix. |
| `sprites.odin` | Text sprite cache keyed by text, size, color, scale. Pinned while a frame references them, LRU eviction of unpinned entries. Bounds are checked before the GPU upload. |
| `build.odin` | Frame builder: aligned instance runs (padding counted against the limit), spans, path pooling (256), `b_required`, checked appends, text with ellipsis. |
| `draw_chart.odin` | Chart order: grid, hover wash, segments (rounded tops), empty text, Y ticks, X labels, legend, tooltip. Visible range only, taken from the scene. |
| `draw_gauge.odin` | Host fills and text, donut (filled annulus and annular-sector outlines with butt/square/round caps, no strokes, so clamped widths at 2x stay inside the path band limits), quota pill (fill intersected with the track silhouette), using the interaction color and threshold rules. Exports `Align`, the item types and `quota_height`. |
| `prepare.odin` | `painter_prepare`: reserve, stage (reuses the frame when the key is equal), reject measurement failures, upload instances. |
| `encode.odin` | `painter_encode_pass/encode/discard/observe/complete/timeout`; always ends the encoder; counts `draw_runs`. |
| `painter_test.odin` | Lifetime differential walk against a transcription of the Lean model, failing allocator sweeps of `painter_init` and `painter_prepare`, measurer, fit property, config bounds, instance limit with padding, sprite pin and eviction. |
| `lifetime_boundary_test.odin` | `u64`/`u32` boundary behavior of the lifetime counters. |

`example` (`package main`): `app.odin` (hooks, timer, frame discipline, per-App gauge
storage), `adapter.odin` (native events to the interaction chart, status and measurement
failure handling), `data.odin` (Japanese demo data, retry-contract formatter), `smoke.odin`
(finite script with per-step effect assertions), `main.odin` (`--smoke`, exit codes),
`adapter_test.odin`.

`tests/render_consumer/render_test.odin`: external consumer with a real offscreen renderer.

`metal_notes/replay`, `Lifetime.lean`, `lifetime.qnt`: the lifetime proof, model and ITF
replay (named traces, random traces, deliberate tamper); see the handoff in `design.md`.

## Lifetime protocol

At most one frame per painter. `painter_prepare` reserves and stages under a token;
`painter_encode_pass` freezes it as Encoded with the Gekko sequence number. Draw success
does not prove submission, so the host reconciles after the hook unwinds using
`gpu_snapshot` (`submitted`, `settled`, `failed`): `painter_observe` moves Encoded to
Submitted, then Idle once settled, or abandons it when the sequence was never submitted
(the content is flagged dirty and redrawn). Offscreen callers retire with
`painter_complete` after `waitUntilCompleted` (or fault with `painter_timeout`). Stale
tokens are no-ops. A failure is a sticky Faulted state. `painter_destroy` returns Busy while
a frame is occupied and the example keeps the painter alive (and says so) when the GPU did
not drain.

In `.Submitted`, `life_reconcile` does not re-check `submitted == seq`: the count was
verified at the Encoded to Submitted step, and a later larger count is another frame of the
same window, not a protocol error. Changing this would have to move `Lifetime.lean`,
`lifetime.qnt` and the replay together; it was deliberately left unchanged.

## Rendering notes

- Instances are 32-byte `Quad_Constants` records in a persistent shared buffer; runs start
  at 256-byte aligned offsets and are drawn instanced with `setVertexBuffer` offsets.
  `max_instances` is bounded at `painter_init` so every byte-size product fits in `int`.
- Everything is clipped by span in painter order; tooltip last. The background obeys a
  caller sub-viewport clip.
- The quota fill is one polygon: the fill rounded rectangle (corner radius `h/2` clamped to
  `fw/2`) intersected with the track stadium, sampled by angle on every cap and at cosine
  spacing elsewhere. For `fw >= h` it is exactly a pill of width `fw`.
- Required curved primitives (donut track and arc, quota track and fill, tooltip border) fail
  the frame with `Limit` when the 256-path pool is exhausted instead of dropping or
  degrading them. Rounded swatches, rounded host fills, the tooltip background and rounded
  tops fall back to plain fills, counted in `fallback_fills` / `unrounded_tops`; every
  refused slot is counted in `pool_exhausted`.
- Capacities of the frame arrays, the measurement cache and the sprite cache start at zero
  and grow during warmup; they are kept between frames. After warmup a rebuild makes no heap
  call through the painter allocator. `painter_heap(p).calls` is the audit counter and
  `stats.growth_events` counts capacity changes. The scratch arena for path geometry is
  sized at init.
- Text is shaped and measured by CoreText stops; truncation uses the largest stop whose
  prefix, measured on its own, fits, plus an ellipsis.
- A measurement failure anywhere in a build rejects the frame with `Measure_Failed` before
  anything is published and reinstalls the measurer.

## Coordination gaps (interaction and geometry not edited)

1. Single font weight: the interaction measurer API carries no weight.
2. Path geometry changes rebuild native path buffers (counted in `path_rebuilds`).
3. The 256-path pool cap: see above for what degrades and what fails.
4. `text_break`'s no-fit fallback advances by rune; CoreText may join sequences (combining
   kana), so a wrapped line can differ from the scene by one cluster. `Wrap_Mismatch` is
   reported, not hidden.
5. Formatter output beyond the interaction stack buffer allocates inside interaction.
6. A measurer failure latches in the painter; the chart cannot signal this itself. The
   example adapter and `painter_prepare` observe the latch and reinstall the measurer.
7. `interaction.Chart.data` remains reachable from other packages; this workflow does not
   touch it.

`chart.qnt` replay is left to the interaction workflow.
