# Review notes

Self-review by source inspection only; nothing was compiled or run.

## Assumptions made without compiler confirmation

- Gekko `metal`, `paths` and `text` signatures were read from source and used from memory
  of that reading; each call site in `build.odin`, `encode.odin`, `sprites.odin` and
  `measure.odin` needs a compile pass.
- Interaction field names in `example/app.odin` and the render test (`Chart_Config` height,
  `min_slot_width`, `empty_label`, `total_label`, `Series_In`, `Bucket_In`, theme colors,
  `Donut` and `Quota` fields) were checked only by proc name, not by field.
- `window.Hooks` and `Config` match `vendor/gekko/window/types.odin`.
- The timer uses the `NS.Block_createLocalWithParam` pattern from other Gekko examples.

## Theorem and model assumptions

`Lifetime.lean` models phases and counters as Nat; real pointers and `u64` wraparound are
outside it (generation overflow is not reachable in practice and is not modelled).
`lifetime.qnt` states the same transitions with runs. The Odin test transcribes the Lean
step function; that equivalence is by differential test, not by raven-ir extraction.

## Risks

1. Compile errors are likely somewhere in ~3,000 new lines. Fix by running the handoff
   block and iterating.
2. `app_reconcile` assumes `gpu_snapshot.submitted` counts commits of this window only.
3. `host_draw` returns false (abandoning the command buffer) on encode failure; the painter
   then holds an Encoded frame that `painter_observe` must abandon on the next tick.
4. Smoke resize waits on `revision` changes; if AppKit coalesces the resize the 20 s
   deadline fails the run rather than hanging.
5. Static file-scope arrays (`quota_store`, `donut_store`) assume one window per process.

## Scope

No git writes, network, dependency changes, GUI launches, or edits to `mise.toml`,
interaction, replay, proofs, `chart.qnt` or the consumer.
