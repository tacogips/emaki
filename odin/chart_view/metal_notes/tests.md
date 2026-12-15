# Tests and verification status

The coordinator ran the following from the repository root on macOS.

- `mise run test:chart-painter` passed 7 painter, 4 renderer and 4 example tests in each build mode with Metal API validation. The pixel checks compare Japanese labels with blank controls at 1x and 2x.
- `mise run verify:chart-lifetime` checked Lean proofs, 7 fixed and 100 generated replay traces, a tampered trace, and 1,000 samples.
- `mise run smoke:chart-metal` completed 14 frames with no failures. The resize check records completion of a changed-size frame even when a window manager restores the previous bounds before the next timer tick.

## Written tests

| Where | Covers |
| --- | --- |
| `painter_test.odin` | Exhaustive depth-4 walk of the lifetime machine against a transcription of `Lifetime.lean`; named schedules (success, abandon, delayed failure, stale token, timeout, close); allocation-failure sweep of `painter_init`; double init/destroy; Japanese and combining-kana measurement; sprite pin/evict. |
| `example/adapter_test.odin` | Control press and release, focus cancel, same hits at 1x and 2x, vertical wheel propagation. |
| `tests/render_consumer/render_test.odin` | Real offscreen Metal render at 1x and 2x, dark and light: background, chart ink, clip sentinel, Japanese width, Busy while a frame is unretired and discard, zero heap calls over warm frames. |
| `Lifetime.lean`, `lifetime.qnt` | Proofs and model of the lifetime state (safe, generation, no reuse before retirement, retire once, stale no-op, sticky fault) plus seven named runs. |
| `example --smoke` | Hover, legend toggle, click, wheel, drag, four controls, theme, resize, then exit. Coordinator only. |

Not written (planned in design): 1,000 vs 100,000 row cost comparison, held-command
lifetime test across chart replacement, per-glyph ink probes against missing-glyph controls,
gauge and tooltip pixel probes. These remain open.
