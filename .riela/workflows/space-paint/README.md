# Projected document painting

Use Odin coding, package design, Raven Lean and Quint skills. Work only in
odin/space_paint. Keep GPU implementation inside Gekko. Do not edit the
host, vendor, workflows, other packages or git metadata. No network or
new dependencies. Use Raven home for generated files.

Read odin/space_editor/{implementation,design}.md, its frame, input,
consumer and snapshot code, design-docs/specs/design-space.md, the space
QA and plans, rich_editor, rich_paint, video_pass and vendor/gekko/projected
(including the actual pixel consumer). This is the GPU handoff after the
headless editing stage. The next stage owns native window events and IME.

- Build a reusable, bounded compositor driven by actual space_editor
  frames and panel data. Consume work priorities separately from paint
  order. Use the existing editor layout and paint path. No synthetic
  replacement documents, duplicated text engine or per-frame CPU readback.
  Keep host borrows synchronous and checked. Handle camera motion, clips,
  DPI, scroll, selection, composition and caret changes, load and key reuse.
- Use Gekko public gpu and projected APIs. No Metal calls, shaders, Apple
  rendering imports or private backend access. Use a borrowed frame and
  real textures. Preserve perspective, premultiplied coverage, depth and
  connector visibility. Define transparent body margins. Reject nonfinite
  or invalid inputs and bound raster dimensions, bytes and resident count.
- Specify every acquire, encode, abort, submit, GPU failure, completion,
  stale callback and teardown path. Never reuse a live pin. Avoid CPU waits
  in the hot path. Demonstrate cache reuse on unchanged panels and selective
  invalidation on edits. Do not claim measured speedups without data.
- Prove pin and capacity invariants and checked raster arithmetic in Lean.
  Model reachable competing completions, stale handles, pressure, resize,
  cancellation, failure and drain in Quint. Replay the production reducer.
  No sorry or extra axioms. Neon reviews proofs and design before coding.
- The consumer must render actual overlapping editable documents into a
  real Gekko GPU target. Read back independent pixel probes after completion
  in test code only. Check front and back placement, clipped or transparent
  margins, links, and changes after a real edit, camera move, and resize.
  Exercise rejection and recovery, cache reuse, flight exhaustion and
  zero live resources after drain. No mock substitutes or skipped GPU runs.
  Metal validation is required for both builds. Report probe coordinates,
  expected values or ranges and actual observations in evidence logs.

## Evidence and review

Astra writes design.md, proofs/SpacePaint.lean and paint.qnt first.
A failed proof or rejected review goes to design-revision (gemini-4-neon on
antigravity-agent), and the result passes the proof command and review again.
A changed contract requires a new proof gate and design review.

Ember writes production Odin, consumer/main.odin, replay/main.odin,
controls.py and implementation.md. A separate Ember step writes tests
and tests.md. Follow the adjacent space package for the replay interface.
Use relative package imports in the replay. The workflow runs verify.py
in the repository root. It checks both compilation modes, dependency edges,
100 Quint traces and controls. The consumer must check actual production
effects, including the pixel and lifetime checks above, before printing
SPACE_PAINT_CONSUMER_OK on its own line. Exit nonzero on any failure.
controls.py receives one fresh output directory. Require directed witnesses,
independent vectors, allocation failures, and rejection of a corrupted replay
at its intended field. Demonstrate a correct baseline, a targeted mutation
that fails for the intended reason, and the restored baseline. Preserve
full subprocess logs. Print SPACE_PAINT_CONTROLS_OK only after all checks.

Inspect .raven/space-paint-verify.log on retries. Neon reviews the actual
diff, consumer, proof correspondence and fresh evidence. Require explicit
approval. Keep review.md and reports free of machine-specific paths.
