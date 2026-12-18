# PDF bridge implementation

Public composition package `odin/pdf_bridge` (external import
`emaki:pdf_bridge`, relative imports inside the tree) plus a headless
decision subpackage and a Quint replay runner. `design.md`,
`proofs/PdfBridge.lean` and `bridge.qnt` are unchanged from the approved
contract.

## Layout

- `decision/decision.odin` — the production decision core shared by the
  bridge and replay: busy/closed guard, limits (64 keys, 4096 payload bytes,
  64 MiB retained texture bytes), staging-before-commit synchronization
  against the real `element_host.Registry`, same-revision transfers and
  tombstone restore through the registry, newer-revision retirement,
  visibility, page selection, retry, per-row persistent failure suppression
  (exact demand key match only, after membership/visibility/pre-cancel/size
  checks), pinning of exact visible hits during multi-demand preparation,
  admission by full raster charge with cropped-charge retention, eviction in
  row order (never pinned hits or newly admitted demanded rows), guarded
  `render_element` calls, result validation (tag, absolute index against the
  resolved range, crop bounds, packed bitmap, charge), cancellation
  rechecks, and saturating counters. Texture upload/release are injected
  procedures (`Upload_Proc`/`Release_Proc`); the bridge supplies Gekko
  `images.upload_rgba8`/`gpu.release_texture`, replay and tests supply
  counted fakes. No editor, GPU, file or test-hook imports.
- `bridge.odin` — Darwin composition: `init_markdown` (element_host markdown
  conversion, panel-owned clone through `rich_commands`, Markdown destroyed
  on every path), `init` (binds a ready panel, snapshots the renderer value,
  decision init with a wrapper provider, then an `images.Painter` on
  `gpu.borrow_device`; reverse unwind on failure), `sync` (candidate staging
  from the active panel owner including IME preview; first and same-revision
  syncs require `panel == b.panel`, a strictly greater revision may switch
  panels and commits the binding only after `host.report` succeeds),
  `set_visible`, `set_page`, `retry`, `status`, `stats`, `encode`, and
  idempotent `destroy` (revoke, host release and texture frees, image
  painter, registry/PDF table inside the decision core, storage zeroed with
  a Closed marker).
- `encode` pre-checks, before any sync/layout/render work: panel identity
  and committed revision (Stale), painter readiness and renderer identity
  (pointer and value snapshot), `gpu.ready`, command/pass ownership of the
  color target, `text.scale_for_target` validity, and rejection of the
  `rich_paint` routing marker as fallback. It then syncs same-epoch edits,
  lays out, builds demands with the same mask as `rich_paint.build_panel`
  (translated viewport ∩ bounds ∩ ancestor clip ∩ logical target, joined
  raw-to-published by ID, `rp.media_placement` with the actual target size),
  prepares them through the decision core, rechecks the layout, and calls
  `rich_editor.encode_frame` with a scoped provider. Nothing reusable
  escapes. The callback authorizes only a prepared exact demand, rechecks
  cancellation at draw, fits the cropped bitmap through per-axis request
  scale (uniform minimum, centered, finite-positive fit required), emits
  straight-alpha draws with `images.emit_draws`, restores the scissor to
  `req.clip_px`, forwards every non-PDF ID once to the ordinary fallback,
  and returns true with no emission for an unauthorized PDF. Emission or
  scissor failure returns false and poisons the frame; the parent aborts
  that command buffer.
- `replay/main.odin` — Quint Connect driver over `bridge.qnt`. Init performs
  the first report so the modelled state is established. Steps drive only
  `op`/`inp` through the decision core and the real registry; status,
  effects, drawn key, mounts (rows plus FIFO serials), cache charge, failed
  key/reason, revision and cumulative counters (retained across destruction
  in the replay observation record) are compared after every step. Nested
  faults fire from the controlled allocator during a newer-revision staging
  sync (Busy under the guard, outer Out_Of_Memory, state unchanged); alloc
  faults fail the first nonzero staging/report allocation only when the
  modelled condition holds. No expected values are copied into actuals.
- `consumer/main.odin` — external test executable, see `tests.md`.
- `controls.py` — isolated-mirror executable controls, see `tests.md`.

## Ownership and threading

One serial UI/render thread. The bridge guard spans each whole public
operation including allocator, provider, drop, observer and fallback
callbacks; nested calls (including `destroy` and `init`) return Busy with no
effects, before argument checks. A closed owner returns Closed (destroy
stays idempotent). The application owns stable zero-initialized `Bridge`
storage, the panel, renderer, rich painter and frame lifecycle. The bridge
borrows the renderer and `element_host.Provider`, snapshots the renderer
value at init, and releases every texture reference exactly once at
eviction or teardown, including while a frame is in flight (Gekko retained
command buffers keep encoded resources alive). CPU pixels are freed by the
host result immediately after upload. The parent submits/aborts the open
frame, completes the rich painter only on terminal GPU completion, and
acknowledges panel damage with `rich_editor.frame_finished` for the
matching generation.

## Bukko provider contract

Bukko supplies `element_host.Provider.acquire(user, src, allocator)` and
`drop(user, handle)`. It resolves only authorized document resources,
borrows `src` for acquisition, retains immutable bytes and a complete
`page.Page_Source` table through drop, with stable `source_id`, page count,
finite positive metadata and top-down packed straight RGBA8 render output
using the request allocator, honoring cancellation. The host drops every
non-nil handle even alongside an error and keeps a previously attached
mount after a later failure; the bridge never drops a mount lease itself.

## Scope and limitations

- Composition is direct `rich_editor.Panel` + `encode_frame`. Integration
  with `rich_editor.run_window`/`Client` would need a pre-encode preparation
  hook that `Client` does not currently expose; this is documented, not
  worked around with a second editor.
- `set_page` on a `pdf-page` row accepts only index zero (single-page blocks
  always use zero) and returns Out_Of_Range otherwise, with no state change.
- Excessive indices on books are stored and resolved on demand through
  `render_element` (Out_Of_Range recorded per row); no clamping, spreads or
  navigation UI, per design.
- No production codec, file resolver, native binding, observer attachment or
  backend dependency was added. The decision core is the only new
  subpackage; it exists so replay runs the production transitions without
  editor/GPU imports.
- Verification results are recorded by the controller in
  `.raven/pdf-bridge-verify.log`; see `tests.md` for what each check covers
  and remains unproven (Odin/GPU behavior is not claimed by the Lean proof).

## Repairs after the first verification run

The first controller verification failed at the dependency-check compile
stage with: an illegal declaration cycle in `Bridge` (the `dec` field
shadowed the `decision` package alias in its own type), three
`delete` calls passing an allocator to a `[dynamic]` array in the
decision core, and a stack-escape warning for `ctx_global` in the
consumer. Repairs, confined to `odin/pdf_bridge`:

- `bridge.odin` and `replay/main.odin` now name the `dec` field types
  through local aliases (`Dec_State`, `Dec_Demand`, `Dec_Outcome`,
  `DEC_MAX_KEYS`), so no `dec.` reference appears inside the struct
  declaration that the field name would shadow. All `b.dec` / `st.dec`
  accesses are unchanged.
- `decision/decision.odin` frees dynamic arrays with the one-argument
  `delete` form (`delete(s.rows)`, `delete(staged)`), which uses the
  allocator stored in the dynamic array (the staging array is created
  with the bridge allocator); slice/string frees keep their explicit
  allocator argument.
- `consumer/main.odin` keeps its context in package-level storage (`c: Ctx`)
  instead of a stack local whose address escapes through `ctx_global`.
  A defer clearing `ctx_global` is not used: with `main` ending in the
  diverging `os.exit(1)`, the compiler rejects it as an unreachable defer
  (the second verification run's dependency-check error, line 407).
- `replay/main.odin` no longer destroys the tracking allocator before
  printing the final result (matching `element_host/replay`).

`design.md`, `proofs/PdfBridge.lean` and `bridge.qnt` are unchanged.
All executable results remain pending the controller's next
`verify.py` run; the first run's complete log is in
`.raven/pdf-bridge-verify.log` (Lean axiom audit and Quint check
passed there, exit 0; the dependency check failed, exit 1). The
second run reached the same dependency check and failed only on the
unreachable-defer error above (exit 1); no later stage has run yet.
The third run reached the same dependency check and failed compiling
`consumer/main.odin` (exit 1, complete log
`.raven/pdf-bridge-verify.log`): the package-level `c: Ctx` storage
collided with the `core:c` import name, so every `c.` use in `main`
was rejected ("Use of import name 'c' not in the form of 'x.y'").
Repair: the import is now aliased `import cc "core:c"` and only the
foreign-procedure signatures and `cc.size_t`/`cc.long` conversions in
the consumer use the new alias; the package-level `c` storage and all
`c.` accesses are unchanged. No later stage has run yet; the
dependency check remains the regression gate for this class.

## Replay decoder repair after verification

The latest complete controller log, `.raven/pdf-bridge-verify.log`, records
exit 0 for the Lean audit, Quint check, dependency and GPU boundary checks,
both 27-test unit builds, and both Metal-validation consumers. Quint model
simulation found no violation, but its replay exited 1 at initial state
decode: `mounts` is an ITF `#set`, while replay requested a list. The
replay decoder now requests a set and retains order-independent comparison.
The generated trace was `.raven/traces.0027186293/0.itf.json`. This repair
has not been executed in this file-only step; the controller must rerun
verification through terminal exit. Controls and subsequent checks remain
pending, and the previous log does not establish a passing full run.

A review of `controls.py` also found an outstanding coverage gap: its Lean
vector list and production harness are checked against separate hard-coded
expectations, and the harness does not cover every Lean key field or every
ledger/admission vector. The required complete differential comparison is
not yet implemented; a successful controls marker alone would not establish
that obligation.

## Controls repair after latest verification

The latest controller run passed the Lean audit, Quint check, dependency and GPU boundary checks, both 27-test builds and both Metal consumer builds, and replayed 100 Quint traces. It also built and replayed both saved ITF regressions. The controls command exited 1 at Lean vector evaluation: the appended key literal failed to parse, and comparing Ledger values required an unavailable DecidableEq instance. The vector generator now uses a constructor for the key and compares all three ledger fields individually. It also accepts a multiline Lean list, directly compares eight shared Lean and production observations, and requires the exact named mutant assertion rather than a substring of a setup failure. The immutable proof and model are unchanged.

This repair has not been executed in the file-only step. Full controller verification, all mutation baselines/mutants/restorations, and the separate headless decision tests remain pending. The other Lean vectors still lack matching production observations; the partial comparisons do not close the reviewed complete differential-coverage gap. Controls logs are written under the private evidence directory as `controls/*.log`.
