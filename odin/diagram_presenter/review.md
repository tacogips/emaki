# Diagram Presenter Review (`odin/diagram_presenter`)

## Verdict: **APPROVED** *(with non-blocking follow-ups)*

Because the preceding test turn was blocked by command-approval refusal, this review independently compiled, tested, proved, model-checked, and replayed `odin/diagram_presenter` from scratch in the foreground on macOS Metal (`Odin dev-2026-12`), and audited `presenter.odin`, `Presenter.lean`, `presenter.qnt`, `replay/main.odin`, `presenter_test.odin`, `implementation.md`, and `tests.md` against `design.md`, sibling packages (`diagram_edit`, `diagram_catalog`, `diagram_view`, `diagram_svg`), and the Rust baseline under `.raven/emaki-baseline/crates/{emaki-diagram-core/src/{model,shape,svg}.rs,emaki-gpui/src/kit/diagram_canvas/render.rs}`.

- `mise run test:diagram-presenter` exits `0` (**16/16** native Odin tests including real offscreen Metal `view_prepare`, `Presenter.lean` proof & axiom audit, `presenter.qnt` check, and **100** real ITF replay traces with `leaks=0 bad_frees=0`).
- `odin test odin/diagram_presenter -vet` passes **16/16** across default, `-o:speed`, and `-disable-assert` builds with zero memory leaks, zero bad frees, and zero `-vet` warnings (and no `Metal unavailable` skip warning).
- `odin check odin/diagram_presenter -no-entry-point -vet` and `odin check odin/diagram_presenter/replay -vet-packages:main` both exit `0`.
- `.raven/raven lean prove odin/diagram_presenter/Presenter.lean` exits `0` (`153 declarations, 50 theorems`, only `propext`/`Classical.choice`/`Quot.sound`; zero `sorry`, zero new axioms).
- `quint test --match='.*_run' odin/diagram_presenter/presenter.qnt` passes **3/3** scenarios, and `RAVEN_RUNNER=odin/diagram_presenter/replay .raven/raven quint test odin/diagram_presenter/presenter.qnt safe 100 60 12345` exits `0` with **100** traces replayed against fresh real `Catalog`/`Session`/`Presenter` objects and real allocation fault injection (`leaks=0 bad_frees=0`).
- Zero production correctness, ownership, lifetime, or proof-soundness defects were found, and no rendering, geometry projection, routing, text shaping, XML generation, or style resolution is duplicated.

Actionable non-blocking follow-ups remain around missing/duplicated test inputs in `presenter_test.odin` (most notably broken escaped-dash test literals, missing class-cycle and misaligned-catalog tests, and direct consumer assertions on `Rich`), minor alignment/guard hardening in `presenter.odin`, and refreshing the stale `NOT RUN` status and replay `-vet` command in `implementation.md` / `tests.md`. No code or build files were edited during this review (only `odin/diagram_presenter/review.md` and `.raven/diagram-presenter-*.log` files were written).

---

## Independent Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` to terminal exit, with complete logs under `.raven/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Full Mise gate | `mise run test:diagram-presenter` | `0` | 16/16 Odin tests + Lean axiom audit + Quint check + 100 replay traces (`leaks=0 bad_frees=0`, `19.60s`) | `.raven/diagram-presenter-mise.log` |
| Package static check (`-vet`) | `mise exec -- odin check odin/diagram_presenter -no-entry-point -vet` | `0` | Clean (0 errors, 0 warnings) | `.raven/diagram-presenter-check.log` |
| Replay static check (`-vet-packages:main`) | `mise exec -- odin check odin/diagram_presenter/replay -vet-packages:main` | `0` | Clean (0 errors, 0 warnings) | `.raven/diagram-presenter-replay-vet-main.log` |
| Replay static check (plain `-vet`, doc check) | `mise exec -- odin check odin/diagram_presenter/replay -vet` | `1` | Fails inside vendored `vendor/raven/quint-odin/{replay,contract,itf}.odin` only; `replay/main.odin` is clean (see Finding #3) | `.raven/diagram-presenter-replay-check.log` |
| Replay static check (no `-vet`) | `mise exec -- odin check odin/diagram_presenter/replay` | `0` | Clean | `.raven/diagram-presenter-replay-check-novet.log` |
| Odin tests (default, `-vet`) | `mise exec -- odin test odin/diagram_presenter -vet -out:.raven/diagram-presenter-tests` | `0` | 16/16 passed (`90.416ms`), 0 leaks, 0 bad frees | `.raven/diagram-presenter-test.log` |
| Odin tests (`-define:ODIN_TEST_LOG_LEVEL=debug`) | `mise exec -- odin test odin/diagram_presenter -vet -out:.raven/diagram-presenter-tests -define:ODIN_TEST_LOG_LEVEL=debug` | `0` | 16/16 passed (`68.61ms`), no `Metal unavailable` warning (Metal path executed) | `.raven/diagram-presenter-test-debug.log` |
| Odin tests (`-o:speed`, `-vet`) | `mise exec -- odin test odin/diagram_presenter -vet -o:speed -out:.raven/diagram-presenter-tests-speed` | `0` | 16/16 passed (`59.295ms`), 0 leaks, 0 bad frees | `.raven/diagram-presenter-test-speed.log` |
| Odin tests (`-disable-assert`, `-vet`) | `mise exec -- odin test odin/diagram_presenter -vet -disable-assert -out:.raven/diagram-presenter-tests-noassert` | `0` | 16/16 passed (`63.813ms`), 0 leaks, 0 bad frees | `.raven/diagram-presenter-test-noassert.log` |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/diagram_presenter/Presenter.lean` | `0` | `axiom audit ok: odin/diagram_presenter/Presenter.lean (153 declarations, 50 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/diagram-presenter-lean.log` |
| Raven Quint check | `.raven/raven quint check odin/diagram_presenter/presenter.qnt` | `0` | Clean | `.raven/diagram-presenter-quint-check.log` |
| Quint `run` scenarios | `mise exec -- quint test --match='.*_run' odin/diagram_presenter/presenter.qnt` | `0` | 3/3 passed (`replacement_run`, `hit_after_noop_undo_run`, `failure_then_retry_run`, `93ms`) | `.raven/diagram-presenter-quint-runs.log` |
| Raven Quint trace replay (`seed 12345`) | `RAVEN_RUNNER=odin/diagram_presenter/replay .raven/raven quint test odin/diagram_presenter/presenter.qnt safe 100 60 12345` | `0` | `[ok] No violation found`, `Replayed 100 traces (diagram_presenter_cache) leaks=0 bad_frees=0` | `.raven/diagram-presenter-quint-test.log` |

---

## Independent Audit Summary

### 1. Functional Parity & No Duplication (`presenter.odin`)
- **Style field projection (`presenter.odin:244-375`)**: One converter `fields_of` maps all 10 `view.Style_Fields` slots (`fill`, `stroke`, `opacity`, `cap`, `join`, `miter_limit`, `dash_preset`, `dash_array`, `dash_phase`, `font_size`) across shapes, classes, elements, and connectors while preserving absence vs explicit empty/zero values (including empty paint `""` and present empty `[]f64{}`). `cap_of`, `join_of`, and `dash_preset_of` match `emaki-gpui/src/kit/diagram_canvas/render.rs:214-243` and `diagram_view/style.odin:308-367`: present non-`"dashed"`/`"dotted"` values map to `.Solid` (so they override inherited presets), and `dash_preset_of` decodes RFC 8259 JSON strings including `\uXXXX` escapes without substring matching.
- **SVG shape defaults (`presenter.odin:469-484`)**: Each present `c.meta[i].style_defaults` produces one `svg.Shape_Style` keyed by `c.dg_catalog.shapes[i].id` with a full `edit.cl_style` deep copy (preserving `stroke_width`, `color`, `font_family`, opaque fields, and `extra`).
- **Row projection & NUL safety (`presenter.odin:382-545`)**: Rows are emitted in source order across all scenes without filtering hidden/off-scene items or unknown shapes. Class IDs deduplicate via `map[string]struct{}` with first occurrence winning (`model.rs:370`, `view/style.odin:286`, `svg/svg.odin:168`). Element labels keep separate `(id, slot, text)` fields with length-aware strings (no delimiter join or C-string conversion), and connector labels emit `slot = ""`.
- **Scene selector coherence (`presenter.odin:567-603`)**: Empty `params.scene` passes `prepare.scene_id = ""` and `options.scene = nil` (both consumers resolve `dg.doc_default_scene_id`), while non-empty `params.scene` forwards the presenter-owned copy to both consumers. Per-call frame/overlay/SVG options are forwarded freshly without affecting cached metadata or `revision`.
- **No duplication**: `presenter.odin` performs no shape evaluation, routing, paint ordering, text shaping, XML formatting, Metal encoding, or style inheritance resolution.

### 2. Cache Invariants & Binding Checks (`presenter.odin`)
- **Binding validation (`presenter.odin:553-564`)**: Validates `session != nil`, `catalog != nil`, nonzero `session_epoch` and `catalog_epoch`, `s.current != nil && s.generation != 0` before calling `edit.snapshot(s)` once, `snap.doc != nil && snap.geo != nil`, `snap.catalog != nil && snap.catalog == catalog.view(src.catalog)`, and `len(c.meta) == len(c.dg_catalog.shapes)` — even on cache hits.
- **Cache key & transitions (`presenter.odin:608-672`)**: Uses exact `K = (session_epoch, snap.generation, catalog_epoch)` plus owned byte comparisons for `(scene, font_family)`. Exact hits do zero presenter allocations and preserve `revision`; same-`K` descriptor changes reuse `p.entry` rows, replace descriptor copies, and advance `revision` once; changed `K` or cold build rebuilds both projections together and advances `revision` once; `succ_u64` permits hits at `max(u64)` and rejects required advances with `.Revision_Exhausted` before allocating.

### 3. Proof & Model / Replay Correspondence (`Presenter.lean`, `presenter.qnt`, `replay/main.odin`)
- **`Presenter.lean`**: Proves componentwise key/pair equality (`key_eq_iff`, `pair_eq_iff`), `("a", "b\0c") ≠ ("a\0b", "c")` vs delimiter-join collision (`nul_pairs_distinct`, `delimiter_join_collides`), owner identity under injective host epochs (`key_eq_same_owner`), checked u64 successor (`succ64_some_iff`), hit preservation including at `max(u64)` (`hit_preserves`, `hit_revision`, `hit_at_ceiling`, `hit_coherent`), strict single-step non-wrapping advance (`publish_advances`, `publish_stores_descriptor`), ceiling rejection (`exhausted_rejects`), failure preservation (`failure_preserves`), revision monotonicity/boundedness (`revision_bounded`), and frame-only invariance (`frame_inputs_do_not_move_revision`). Minor modeling scope notes (already documented in the file header): `step` omits telemetry counters `stats` and collapses `.Capacity`/rebuild-time `.Invalid_Binding` into failure branches, while row-reuse vs rebuild distinction is checked in Quint + replay.
- **`presenter.qnt` + `replay/main.odin`**: Models init, hit, descriptor change, rebuild, edit, undo (including no-op), redo (including no-op), same-address session replacement with fresh epoch, catalog swap (success and failed `replace_catalog`), and allocation fault + retry. `safe` checks bounds, epoch freshness, `no_stale`, coherence, hit, advance, reuse, rebuild, rollback, host isolation, and init. The replay driver initializes fresh real `Catalog`/`Session`/`Presenter` objects per trace, drives only decoded `(op, input)`, injects real OOM faults into presenter and session allocators, and reads back every compared field (including real undo/redo revision chains, cached key, revision, descriptor, label, and shape paint) without copying expected state into outputs.

### 4. Ownership, Lifetimes & Fault Atomicity (`presenter.odin`, `presenter_test.odin`)
- Retained metadata lives inside one heap-allocated `Entry` (stable address) with its own `edit.Region`; descriptor `scene`/`family` strings are independently owned `[]byte` allocations.
- `build_entry` and `alloc_rows` use checked `add_count` / `count_fits` (`<= (max(int)/4)/elem`, matching `edit.region_take`) and checked `reserve(&seen, len(doc.styles))` before inserting.
- Candidate build failure triggers `defer if st != .Ok { entry_destroy(cand, a); e = nil }` and frees transient `scene`/`family` slices; commit performs infallible pointer swaps then frees displaced owners once. `presenter_destroy` releases presenter storage only, zeroes state, and tolerates nil/zero/repeated calls.
- `fault_sweep_cold_build` and `fault_sweep_replacement_and_descriptor` terminate on `env.fault.failed == 0` (no premature break), confirming zero leaks, zero bad frees, zeroed `Bundle`, preserved key/revision/memory, and clean retry across every acquiring allocation.

### 5. Repo Hygiene
- No edits were made to sibling packages or `mise.toml` by `odin/diagram_presenter` (`mise.toml` already had `[tasks."test:diagram-presenter"]` integrated by the coordinator). All generated binaries, traces, and logs stay under `.raven/`.

---

## Actionable Non-Blocking Follow-Up Findings

### 1. [Medium] Escaped dash spellings and surrogate pairs are not actually tested (`odin/diagram_presenter/presenter_test.odin:235-240, 462, 488`)
- **Problem**: `dash_preset_decoding` repeats plain `"dashed"` three times and `"dotted"` twice (`lines 235-239`), and `Rich` (`lines 462, 488, 544`) also uses only unescaped `"dashed"`/`"dotted"`. Despite `design.md:73`, `implementation.md:65`, and `tests.md:32` claiming escaped dash spellings and surrogate pairs are tested, the `\uXXXX` positive decode path and surrogate-pair path in `dash_preset_of` (`presenter.odin:327-335`) have zero positive test coverage (only negative `\u0000` and `\u00zz` are present).
- **Action**: Replace the duplicate literals at `presenter_test.odin:237-239` with genuine JSON escapes using raw backticks or explicit backslashes, e.g. `"\u0064ashed"` -> `.Dashed`, `"\u0064\u0061\u0073\u0068\u0065\u0064"` -> `.Dashed`, `"d\u006ftted"` / `"d\u006Ftted"` -> `.Dotted`, plus surrogate-pair cases (`"\uD83D\uDE00"` -> `.Solid`, lone high surrogate `"\uD800"` -> `.Solid`, high surrogate + ASCII escape `"\uD800\u0064"` -> `.Solid`), and use an escaped dash spelling in `Rich` as well.

### 2. [Medium] Remaining Acceptance Matrix test gaps (`odin/diagram_presenter/presenter_test.odin:411-438, 458-654, 1037-1065, 1213-1239`)
- **Class inheritance cycles & direct consumer checks on `Rich` (`design.md:73`)**: `Rich` (`presenter_test.odin:458-470`) sets no `extends` on any `Style_Class`, so class inheritance and cycles are not exercised. `fidelity_every_field` also does not run `svg.export_svg` or `view.resolve_fields` / `view.resolve_dash` on `Rich` to verify end-to-end shape default `strokeWidth`/`fontFamily`/`color`, class inheritance/cycle termination, or `.Solid` / empty `dash_array` overriding an inherited preset.
- **Misaligned catalog & invalid session rejection (`design.md:9, 41`, `presenter.odin:474, 489, 558, 561-562`)**: `invalid_bindings` (`presenter_test.odin:1037-1065`) does not test a zero/destroyed `edit.Session`, a session initialized with `catalog == nil`, `len(c.meta) != len(c.dg_catalog.shapes)`, a shape default present in `c.meta` but absent in `dg_catalog.shapes` (or vice versa), or mismatched `stroke_width` between `c.meta` and `dg_catalog.shapes`.
- **Dead-source retry & Metal reuse granularity (`design.md:75, 78`)**: `survivor_cache_outlives_dead_source` (`presenter_test.odin:1213-1239`) injects one failure after releasing `s` but does not perform the subsequent successful retry against `s2`. `native_end_to_end` (`presenter_test.odin:411-438`) checks `view_prepare` reuse and edit rebuild, but does not verify camera/overlay-only changes keep `rig.v.stats.scene_builds` unchanged while scene/family changes increment `scene_builds`, nor does it assert shape/class inherited paint in the SVG bytes (`#ffffff` / class fill).
- **Action**: Add targeted assertions/tests for these cases in `presenter_test.odin`.

### 3. [Low] Update stale `NOT RUN` status and replay `-vet` command in `implementation.md` and `tests.md`
- **Problem**: Both `odin/diagram_presenter/implementation.md:5-15, 93` and `odin/diagram_presenter/tests.md:3-24` still report every check as `not run` / `NOT RUN` from the approval-blocked turn, and list `mise exec -- odin check odin/diagram_presenter/replay -vet`, which fails (`exit 1`) inside `vendor/raven/quint-odin` (`replay.odin`, `contract.odin`, `itf.odin`).
- **Action**: Refresh both docs with the verified pass results and replace `-vet` on the replay check with `-vet-packages:main` (matching `mise.toml:217`).

### 4. [Low] Minor `presenter.odin` alignment, guard, and test-teardown polish
- **Bitwise `stroke_width` alignment (`presenter.odin:474`)**: `gd.stroke_width != sd.stroke_width` treats `+0.0` and `-0.0` as equal, whereas `diagram_svg/svg.odin:231-236` (`same_f64`) requires exact `transmute(u64)` bit equality. Matching `svg.same_f64` prevents a synthetic `+0.0`/`-0.0` catalog mismatch from passing `presenter` and failing `svg.validate`.
- **Pre-allocation alignment check (`presenter.odin:388-393, 469-491`)**: Checking shape-default presence and `stroke_width` alignment in `build_entry` (before `bytes_copy` / `alloc_rows`) avoids unnecessary allocations on misaligned catalogs and ensures `.Invalid_Binding` is reported consistently even under OOM.
- **Nil/re-init guard consistency (`presenter.odin:132-136, 150-152`)**: Guard `if p == nil {return 0}` in `presenter_revision` (matching `presenter_key`/`presenter_published`/`presenter_retained`), and guard or document calling `presenter_init` on an already-initialized `Presenter` (`if p.ready {return .Invalid_Argument}`).
- **Teardown order nit (`presenter_test.odin:648-651`)**: `fidelity_every_field` destroys `s.lib` before `s.sess`, inverting the documented borrow order (benign because `edit.session_destroy` does not dereference `s.catalog`, but destroying `s.sess` first keeps the test aligned with the host contract).
