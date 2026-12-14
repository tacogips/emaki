# Diagram presenter implementation

Package `emaki_diagram_presenter` in `odin/diagram_presenter`, Odin dev-2026-12, macOS only (`#+build darwin`, because the bundle holds `diagram_view.Prepare_Input`). Design and invariants are in `design.md`. This note records what was built, the decisions the design left open and the verification status.

## Verification status (read first)

**Nothing in this change was compiled, proved or replayed.** Every shell command that runs a toolchain (`mise exec -- odin ...`, `odin ...`, `.raven/raven ...`) was refused with "requires approval" in this session, and `sed -i` was refused too. All files were written with Read/Write/Edit only and reviewed by hand. Treat every file below as unbuilt until the commands in "Commands to run" pass. Expect to fix small compile errors (the Odin code was checked against the sibling packages' real signatures but not by the compiler) and possibly tactic-level errors in the Lean file.

| Check | Status |
| --- | --- |
| `odin test odin/diagram_presenter -vet` | not run |
| `raven lean prove Presenter.lean` | not run |
| `raven quint check presenter.qnt` | not run |
| `raven quint test ... safe` with the real replay | not run |
| native Metal `view_prepare` case | not run; the test logs and returns when no Metal device exists |

## Files

| File | Content |
| --- | --- |
| `presenter.odin` | production adapter and cache |
| `presenter_test.odin` | native tests (allocation fault harness, offscreen Metal rig) |
| `Presenter.lean` | proofs of the cache decision |
| `presenter.qnt` | bounded model of the cache transitions |
| `replay/main.odin` | real replay of the ITF traces |
| `design.md` | unchanged |

No other package and no `mise.toml` entry was edited.

## Public API

```odin
presenter_init(p, allocator, revision_floor = 0) -> Status
presenter_assemble(p, Source, Frame_Params, ^Bundle) -> Status
presenter_destroy(p)                       // zeroes, safe when repeated
presenter_revision(p), presenter_key(p), presenter_published(p), presenter_retained(p)
dash_preset_of(Opaque) -> view.Dash_Preset, cap_of, join_of   // exported converters
```

`Source{session, catalog, session_epoch, catalog_epoch}` carries the host-owned identities. `Frame_Params` carries the scene selector, UI font family and the per-call frame inputs (camera, origin, size, clip, target, overlay, overlay revision, SVG padding and background). `Bundle{snapshot, prepare, options, revision, reused}` is borrowed: pass `prepare` to `view.view_prepare` and `snapshot` plus `options` to `svg.export_svg`. `Presenter` must stay at one address after init because `bundle.prepare.sidecar` points at a field of it.

Statuses: `Invalid_Argument` (nil presenter/output, uninitialized presenter), `Invalid_Binding` (nil or zero source, `snap.catalog != catalog.view(c)`, metadata and shape lengths differ, shape default misaligned with the geometry definition), `Capacity`, `Revision_Exhausted`, `Allocation`. On any non-`Ok` status the bundle is zeroed.

## Decisions

- **Key and reuse.** `K = (session_epoch, snapshot.generation, catalog_epoch)`. An exact hit (same K, scene and family bytes) does no allocation or source traversal and keeps the revision. The binding check (including the stale catalog pairing) runs on hits too.
- **Revision.** Starts at `revision_floor`. Every non-hit success advances it once with a checked successor; exhaustion is checked before any allocation. `revision_floor` lets a replacement presenter continue above every revision the view already saw.
- **Same key, new scene or family.** Rows are reused, only the two descriptor copies are replaced, the revision advances once. `bundle.reused` is true.
- **Build atomicity.** A candidate `Entry` is heap allocated (stable address) with its own `edit.Region` over the presenter allocator. Counts and byte products are checked before allocation (`count_fits`, `add_count`). The class de-duplication set reserves capacity with a checked call. Any failure destroys the candidate and the fresh descriptor copies. Commit is a handful of pointer swaps followed by freeing the displaced owners once.
- **Projection.** One converter (`fields_of`) serves shapes, classes, elements and connectors. Rows are emitted in source order across all scenes, including hidden and off-scene items. Class IDs de-duplicate with first occurrence winning. Shape defaults also yield a complete `svg.Shape_Style` through `edit.cl_style` (width, font fields, opaque values, extras). Presence and optional width are checked against the aligned geometry definition on every rebuild.
- **Dash.** `dash_preset_of` decodes the opaque JSON value: only a JSON string whose decoded text equals `dashed` or `dotted` (escaped spellings included) selects a preset; every other present value is `Solid`.
- **No duplicate rendering or style resolution.** Inheritance, validation, XML restrictions and dash precedence stay in `diagram_view` and `diagram_svg`.

## Open points the host must honour

- Epochs are nonzero, fresh per owner and never recycled. The presenter cannot detect address reuse without them (`session_replacement_needs_a_fresh_epoch` documents this).
- Install a new catalog with `edit.replace_catalog` before presenting it, and keep the old catalog alive until its last consumer is done.
- Serialize mutation, assembly, consumption and teardown. The bundle expires at the next presenter call, destruction, successful session mutation or source destruction.

## Test coverage (by test)

| Test | Covers |
| --- | --- |
| `native_end_to_end` | builtin load, JSONL parse, real session, parse result released, assemble, sidecar rows and the view's own `sidecar_build` lookups, `export_svg` twice (deterministic bytes, escaped text, inherited fill), Metal `view_prepare`, rejected frame then retry of the same revision, edit then scene rebuild |
| `fidelity_every_field` | presence versus empty, every field and enum, escaped dash, explicit empty array, zero opacity, negative phase, duplicate classes, unknown shape, hidden and off-scene rows, full SVG default (width, font, extras), deep copy independent of the catalog |
| `arbitrary_ids_and_nul_pairs` | `("a","b\0c")` versus `("a\0b","c")` through the real sidecar, empty slot and text, Unicode, same ID in the class, element and shape namespaces, `Invalid_XML` leaving the cache intact |
| `reuse_without_work` | zero allocation on hits, stable row pointers, camera, overlay and SVG option changes keep the revision, scene and family changes advance once, catalog epoch alone changes K |
| `edits_undo_redo_and_failed_edit` | real label, style and geometry edits, undo and redo with newer revisions, failed edit keeps reuse |
| `session_replacement_needs_a_fresh_epoch`, `catalog_replacement_and_stale_pairing` | same-address re-init, catalog replacement with changed paint, stale pairing rejected, failed `replace_catalog` then retry |
| `fault_sweep_cold_build`, `fault_sweep_replacement_and_descriptor` | one-shot allocation failure sweep: zero output, unchanged key, revision and bytes, successful retry |
| `survivor_cache_outlives_dead_source` | failure after the old source died |
| `revision_ceiling_and_continuation`, `checked_counts_and_revisions` | max revision, hit at max, advance rejected, continuation floor, synthetic count overflow |
| `invalid_bindings`, `empty_document_and_catalog`, `dash_preset_decoding`, `cap_and_join_names` | argument and binding rejection, empty loaded catalog, converters |

`env_check` fails a test on any leaked allocation or invalid free of the presenter allocator.

## Proof scope (`Presenter.lean`)

Proved over `Nat` with the explicit u64 ceiling: structural equality of the key and the label pair is componentwise; the two NUL pairs stay distinct while a delimiter join collides; under the injective-epoch assumption equal keys mean the same owners and generation; an exact hit (also at the ceiling) preserves state and revision; a successful non-hit advances once, without wrap, and stores key and descriptor; the ceiling rejects advances; every failure preserves state; the revision is monotone and bounded; frame-only changes cannot move the revision. Not covered: row projection, style conversion, allocation, ownership and the host's epoch freshness (assumed). No `sorry`, no axiom.

## Model scope (`presenter.qnt`)

Host: one session (edit, undo, redo, replacement with a fresh epoch and generation 1) and one catalog (swap with a fresh epoch, or failed replacement). Presenter: one entry, descriptor selectors (0 is the empty string, which needs no storage, so a same-key change to it cannot fail an allocation), revision, injected failures. Every post-state records `op`, `input` and pre-state witnesses, including `init`. `safe` checks bounds, epoch freshness, "an equal key never serves other content", coherence after success, hit, advance, reuse, rebuild, rollback, host-step isolation and init. Three `run` scenarios cover replacement, a no-op undo followed by a hit and failure followed by retry.

The replay (`replay/main.odin`) builds a fresh real catalog, session and presenter per trace, drives only the decoded `op` and `input`, injects real allocation failures through a fault allocator (presenter allocation for `present`, session allocation for a failing `swap_catalog`) and compares after init and every step: status, hit, reuse, generation, epochs, content, undo and redo stacks read from the real revision chains, cached key, revision, descriptor selectors, and the published label and default paint. Expected values are never copied into the implementation.

## Commands to run

From the repository root, in the foreground, with complete logs under `.raven` (record exit status and path per command):

```sh
mise exec -- odin check odin/diagram_presenter -no-entry-point -vet
mise exec -- odin check odin/diagram_presenter/replay -vet
mise exec -- odin test odin/diagram_presenter -vet -out:.raven/diagram-presenter-tests
.raven/raven lean prove odin/diagram_presenter/Presenter.lean
.raven/raven quint check odin/diagram_presenter/presenter.qnt
RAVEN_RUNNER=odin/diagram_presenter/replay .raven/raven quint test odin/diagram_presenter/presenter.qnt safe 100 60 12345
```

Suggested `mise.toml` task for the coordinator (not added here):

```toml
[tasks."test:diagram-presenter"]
depends = ["build:port-raven"]
run = [
  "odin test odin/diagram_presenter -vet -out:.raven/diagram-presenter-tests",
  ".raven/raven lean prove odin/diagram_presenter/Presenter.lean",
  ".raven/raven quint check odin/diagram_presenter/presenter.qnt",
  "RAVEN_RUNNER=odin/diagram_presenter/replay .raven/raven quint test odin/diagram_presenter/presenter.qnt safe 100 60 12345",
]
```

## Known risks to check first

- Compile: struct fields named like imported packages (`Source.catalog`), `-vet` shadowing in `dash_preset_of`, and generic `is_val` in the test.
- Test assumptions about sibling behaviour: `view_item_count > 0`, SVG containing the escaped label text, and the NaN canvas size being rejected by `view_prepare`.
- Lean: the `split`-based proofs assume `split` picks the outermost `if` first.
- Replay: `q.check_field` is used with `int`, `bool` and `string` only; `presenter.qnt` has not been typechecked by Quint.
