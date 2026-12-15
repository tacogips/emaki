# Metal painter implementation

The coordinator compiled and ran the painter, example and renderer tests with Metal API validation. See tests.md for the commands and coverage.

Parent contract: `../design.md` (reviewed) and `design.md` here. No existing file outside
`metal_notes`, the root painter files, `example` and `tests/render_consumer` was edited.

## Files

Root `package chart_view` (Darwin only, no Gekko window import):

| File | Role |
| --- | --- |
| `lifetime.odin` | Pure lifetime state machine: one in-flight frame, tokens with generation, phases Idle, Reserved, Prepared, Encoded, Submitted, Faulted; `life_verify` checks the invariant. Mirrors `metal_notes/Lifetime.lean` and `lifetime.qnt`. |
| `painter.odin` | Public types, `painter_init/close/destroy`, stats, counting allocator wrapper (`Heap`), measurer attach/detach. |
| `measure.odin` | CoreText width and fit through Gekko text stops, hashed bounded cache, latched failure. |
| `sprites.odin` | Text sprite cache keyed by text, size, color, scale. Pinned while a frame references them, LRU eviction of unpinned entries. |
| `build.odin` | Frame builder: aligned instance runs, spans, path pooling (256), checked appends, text with ellipsis. |
| `draw_chart.odin` | Chart order: grid, hover wash, segments (rounded tops), empty text, Y ticks, X labels, legend, tooltip. Visible range only, taken from the scene. |
| `draw_gauge.odin` | Host fills and text, donut (stroked arcs), quota pill, using the interaction color and threshold rules. |
| `prepare.odin` | `painter_prepare`: reserve, stage (reuses the frame when the key is equal), upload instances. |
| `encode.odin` | `painter_encode_pass/encode/discard/observe/complete/timeout`; always ends the encoder. |
| `painter_test.odin` | Lifetime differential walk against a transcription of the Lean model, failing allocator sweep, measurer and sprite tests. |

`example` (`package main`): `app.odin` (hooks, timer, frame discipline), `adapter.odin`
(native events to the interaction chart), `data.odin` (Japanese demo data), `smoke.odin`
(finite script), `main.odin` (`--smoke`, exit codes), `adapter_test.odin`.

`tests/render_consumer/render_test.odin`: external consumer with a real offscreen renderer.

## Lifetime protocol

At most one frame per painter. `painter_prepare` reserves and stages under a token;
`painter_encode_pass` freezes it as Encoded with the Gekko sequence number. Draw success
does not prove submission, so the host reconciles after the hook unwinds using
`gpu_snapshot` (`submitted`, `settled`, `failed`): `painter_observe` moves Encoded to
Submitted, then Idle once settled, or abandons it when the sequence was never submitted
(the content is flagged dirty and redrawn). Stale tokens are no-ops. A failure is a sticky
Faulted state. `painter_destroy` returns Busy while a frame is occupied and the example
keeps the painter alive (and says so) when the GPU did not drain.

## Rendering notes

- Instances are 32-byte `Quad_Constants` records in a persistent shared buffer; runs start
  at 256-byte aligned offsets and are drawn instanced with `setVertexBuffer` offsets.
- Everything is clipped by span in painter order; tooltip last.
- After warmup no heap calls are expected: all frame arrays, caches and the scratch arena
  are sized at init. `painter_heap(p).calls` is the audit counter.
- Text is shaped and measured by CoreText stops; truncation uses the largest stop that
  fits plus an ellipsis.

## Coordination gaps (interaction and geometry not edited)

1. Single font weight: the interaction measurer API carries no weight.
2. Path geometry changes rebuild native path buffers (counted in `path_rebuilds`).
3. The 256-path pool cap draws overflow rounded tops as plain quads (`unrounded_tops`).
4. `text_break`'s no-fit fallback advances by rune; CoreText may join sequences (combining
   kana), so a wrapped line can differ from the scene by one cluster. `Wrap_Mismatch` is
   reported, not hidden.
5. Formatter output beyond the interaction stack buffer allocates inside interaction.
6. A measurer failure latches in the painter; the example reinstalls the measurer and
   redraws. The chart cannot signal this itself.

`chart.qnt` replay is left to the interaction workflow.
