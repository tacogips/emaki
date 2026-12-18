# Independent Bento View Review

> Initial review. The [subsequent review](review-loop.md) records approval after the fixes.

**Verdict: REQUEST CHANGES**

The `odin/bento_view` architecture is cleanly partitioned (`interaction`, Metal painter, `example`, `replay`, external consumers), integrates `odin/bento_grid` strictly through its public API without duplicating grid logic, and passes compilation (`odin check -vet` across all 6 packages), dependency-boundary checks (`deps.py` + `otool -L`), `proofs/View.lean` (160 declarations, 94 theorems, standard axioms only), `view.qnt` typecheck + 13/13 directed runs + 1000×60 `safe` simulation + 13/13 directed and 100×60 random ITF replay (plus 6/6 live ITF tamper rejections), and all 92 existing unit/consumer/render/replay tests in both `-o:none` and `-o:speed` with `MTL_DEBUG_LAYER=1` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (zero leaks/bad frees).

However, live verification and independent source inspection against `.raven/bento-reference/{bento.rs,bento_icons.rs,icon_button.rs,bento_grid.rs}` (commit `6937479`) and `odin/bento_view/design.md` found **three High**, **three Medium**, and **three Low** actionable findings that block acceptance:

- **`F1` (High):** `example/smoke.odin` constructs toolbar chip keys without `has_panel/panel`, guaranteeing runtime failure at `Smoke_Step.Chip_Remove`; animation ticks are not frozen during `--smoke`; and several required `--smoke` steps/settled-frame checks from `design.md` are missing.
- **`F2` (High):** `example/app.odin` ignores all non-toolbar `.Activated` effects, and clicking an in-panel removable chip hides the entire panel because `interaction/route.odin:fire` sets `Effect.id = key.panel` while `example/app.odin` calls `view_set_visible` without checking scope; toolbar chips also show both `Chip` and `Add_Chip` simultaneously instead of reflecting live panel visibility.
- **`F3` (High):** `odin test odin/bento_view` and `odin test odin/bento_view/example` both fail (`exit=1`, no `@(test)` procedures), breaking the planned acceptance script in `design.md`, and major acceptance-matrix suites are missing or unmeasured (visual discrimination for 20/21 icons + all non-`Icon_Button` controls + `bi.View` rendering, painter allocation-failure sweeps and GPU lifetime tests, adapter unit tests, mutation controls, and 1,000-paint warm-cost/culling benchmarks).
- **`F4` (Medium):** `replace_content` frees `old.order_a` and zeroes `v.n_order_a` before `ensure_layout`, disabling next/previous focus repair on every `view_update`/`view_load`; `counterpart` also fails to resolve panel-hide or distinct-ID toolbar restore actions.
- **`F5` (Medium):** `Pointer_Kind.Leave` clears hover without calling `mark(v)` when `v.tooltip_on` is false, leaving `Result.redraw == false` and `snap.stamp` unchanged (causing stale hover frames).
- **`F6` (Medium):** `icon_prims` dispatches the five `bento_icons.rs` icons before checking empty/negative bounds (`side <= 0`), and `spinner_prims` omits an empty-bounds check, violating `design.md` ("Empty bounds emit nothing").
- **`F7` (Low):** `Capture` does not save the grid revision at drag begin (passing live `bg.grid_revision(&v.grid)` instead), and `.No_Target`/error drag cancellations defer `ensure_layout` until a subsequent `view_snapshot`.
- **`F8` (Low):** `view_clip_rect` omits `v.viewport` intersection for panel slots.
- **`F9` (Low):** `make_key` overwrites `k.panel` with `it.target` even in `.Panel` scope, permitting cross-panel key collisions.

---

## Independent verification evidence

All non-GUI checks from `odin/bento_view/design.md` ("Planned foreground commands") were executed live in the foreground from the repository root with `MISE_OFFLINE=1` and `ODIN_BUILD_ROOT="$PWD/.raven/odin-build"`. No GUI `--smoke` launch was executed (coordinator owns GUI execution and `mise run test`).

Note: During our first pass (`.raven/bento-review.NwPn0yR6`), files `interaction/route.odin`, `interaction/geom_diff_test.odin`, `view.qnt`, `example/data.odin`, `example/smoke.odin`, and `replay/main.odin` had newer mtimes on disk mid-run; all affected checks were re-executed cleanly in `.raven/bento-review-v2.UYjTA7uq` on the final files.

| Check | Command (repo root) | Exit | Log path | Result |
| --- | --- | --- | --- | --- |
| Toolchain | `odin version` | 0 | `.raven/bento-review.NwPn0yR6/01_odin_version.log` | `odin version dev-2026-12-nightly:709b1cf` |
| Static check + vet (all 6 pkgs) | `odin check <pkg> [-no-entry-point] -vet` | 0 (6/6) | `.raven/bento-review.NwPn0yR6/03_check_*.log` .. `08_check_*.log` | Clean across `interaction`, `.`, `example`, `replay`, `tests/consumer`, `tests/render_consumer` |
| Boundary: `interaction` | `python .agents/skills/odin-package-design/scripts/deps.py odin/bento_view/interaction --require odin/bento_grid --forbid vendor/gekko --forbid vendor/raven` | 0 | `.raven/bento-review.NwPn0yR6/09_deps_interaction.log` | Closure: `odin/bento_grid`, `odin/bento_view/interaction` |
| Boundary: `replay` | `python .agents/skills/odin-package-design/scripts/deps.py odin/bento_view/replay --require odin/bento_view/interaction --forbid vendor/gekko` | 0 | `.raven/bento-review.NwPn0yR6/10_deps_replay.log` | Closure: `bento_grid`, `interaction`, `replay`, `vendor/raven/quint-odin` |
| Boundary: painter (`.`) | `python .agents/skills/odin-package-design/scripts/deps.py odin/bento_view --require vendor/gekko/metal --forbid vendor/gekko/window --forbid vendor/raven` | 0 | `.raven/bento-review.NwPn0yR6/11_deps_painter.log` | Excludes `vendor/gekko/window` and `vendor/raven` |
| Boundary: `example` | `python .agents/skills/odin-package-design/scripts/deps.py odin/bento_view/example --require vendor/gekko/window --require odin/bento_view/interaction` | 0 | `.raven/bento-review.NwPn0yR6/12_deps_example.log` | Clean closure |
| Lean proof + axiom audit | `"$d/raven" lean prove odin/bento_view/proofs/View.lean` | 0 | `.raven/bento-review.NwPn0yR6/13_lean_prove.log` | `axiom audit ok` (160 declarations, 94 theorems, standard axioms only) |
| Quint typecheck | `"$d/raven" quint check odin/bento_view/view.qnt` | 0 | `.raven/bento-review-v2.UYjTA7uq/quint_check.log` | Clean |
| Quint directed tests | `quint test odin/bento_view/view.qnt --match 'Test$' --backend rust --seed=12345 --out-itf "$d/{test}.itf.json"` | 0 | `.raven/bento-review-v2.UYjTA7uq/quint_directed.log` | 13/13 passing (`1641ms`), all 7 required + 6 extra ITF traces generated |
| Quint invariant sim (1000×60) | `quint run odin/bento_view/view.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust --verbosity=1` | 0 | `.raven/bento-review.NwPn0yR6/23_quint_sim_1000x60.log` | `[ok] No violation found` |
| `odin test odin/bento_view` (`none`, `speed`) | `odin test odin/bento_view -vet -o:<mode> -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | **1** | `.raven/bento-review.NwPn0yR6/18_test_bento_view_{none,speed}.log` | **FAIL:** `Cannot test package; no procedures with @(test) attribute found.` (`F3`) |
| `odin test odin/bento_view/interaction` (`none`, `speed`) | `odin test odin/bento_view/interaction -vet -o:<mode> -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 0 | `.raven/bento-review-v2.UYjTA7uq/test_interaction_{none,speed}.log` | 53/53 passed (`2.156ms` none), 0 leaks / bad frees |
| `odin test odin/bento_view/tests/consumer` (`none`, `speed`) | `odin test odin/bento_view/tests/consumer -vet -o:<mode> -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 0 | `.raven/bento-review.NwPn0yR6/18_test_consumer_{none,speed}.log` | 22/22 passed (`16.562ms` none), 0 leaks / bad frees |
| `odin test odin/bento_view/tests/render_consumer` (`none`, `speed`, `MTL_DEBUG_LAYER=1`) | `odin test odin/bento_view/tests/render_consumer -vet -o:<mode> -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 0 | `.raven/bento-review.NwPn0yR6/18_test_render_consumer_{none,speed}.log` | 7/7 passed (`772.534ms` none) with Metal API Validation Enabled, 0 leaks / bad frees |
| `odin test odin/bento_view/example` (`none`, `speed`) | `odin test odin/bento_view/example -vet -o:<mode> -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | **1** | `.raven/bento-review.NwPn0yR6/18_test_example_{none,speed}.log` | **FAIL:** `Cannot test package; no procedures with @(test) attribute found.` (`F3`) |
| `odin test odin/bento_view/replay` (`none`, `speed`) | `odin test odin/bento_view/replay -vet -o:<mode> -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 0 | `.raven/bento-review-v2.UYjTA7uq/test_replay_none.log`, `.raven/bento-review.NwPn0yR6/18_test_replay_speed.log` | 10/10 passed (`1.07ms` none), 0 leaks / bad frees |
| Replay build + linkage | `odin build odin/bento_view/replay -vet -vet-packages:main -out:"$d/runner" && otool -L "$d/runner"` | 0 | `.raven/bento-review.NwPn0yR6/20_otool_replay.log` | Links only `/usr/lib/libSystem.B.dylib` |
| Directed ITF replay | `"$d/runner" "$d"/*Test.itf.json` | 0 | `.raven/bento-review-v2.UYjTA7uq/replay_directed.log` | `Replayed 13 traces (bento_view) leaks=0 bad_frees=0` |
| Random ITF replay (100×60) | `RAVEN_RUNNER=odin/bento_view/replay "$d/raven" quint test odin/bento_view/view.qnt safe 100 60 12345` | 0 | `.raven/bento-review.NwPn0yR6/22_replay_random_100x60.log` | `Replayed 100 traces (bento_view) leaks=0 bad_frees=0` (`3247ms`) |
| Live ITF tamper check | Mutated 6 fields (`init.h`, `init.maxs`, `late.foc`, `late.eff`, `extra_field`, `noncanonical_inp`) on Quint-generated `captureTest.itf.json` | 0 (all 6 exit 1) | `.raven/bento-review-v2.UYjTA7uq/tamper.log` | All 6 rejected with exact step, kind, and field diagnostics |
| Example build + linkage | `odin build odin/bento_view/example -vet -o:speed -out:"$d/bento" && otool -L "$d/bento"` | 0 | `.raven/bento-review-v2.UYjTA7uq/build_example.log`, `.raven/bento-review.NwPn0yR6/25_otool_example.log` | Links only Apple system frameworks + `libSystem.B.dylib` |
| `--smoke` GUI run | Not executed (coordinator only, no GUI launches in review) | — | — | Predicted to fail at `Smoke_Step.Chip_Remove` due to `F1` |

---

## Actionable findings

### F1 (High) — `--smoke` is guaranteed to fail at `Chip_Remove`, does not freeze animation time, and omits required `design.md` smoke assertions

- **Location:** `odin/bento_view/example/smoke.odin:107-109, 131-141, 248-265`, `odin/bento_view/example/data.odin:115-118`, `odin/bento_view/example/app.odin:285-292`
- **What happens:**
  1. `example/data.odin:116-117` builds toolbar `Chip` and `Add_Chip` items with `has_target = true, target = u64(k + 1)`. Inside `interaction/layout.odin:45-59`, `make_key` therefore produces `Key{scope = .Toolbar, has_panel = true, panel = 5, role = .Chip_Remove, local = ID_CHIP_BASE + 4}` (and `.Chip_Add` with `local = ID_ADD_BASE + 4`). However, `smoke.odin:107-109, 249, 258` queries `tool_key(.Chip_Remove, ID_CHIP_BASE + 4)` which has `has_panel = false, panel = 0`. Because `find_slot` (`interaction/route.odin:394`) compares full `Key` equality, `bi.view_slot_rect` always returns `ok = false` and `--smoke` will always fail with `"smoke Chip_Remove: chip remove has no slot"`.
  2. `example/app.odin:285-292` advances `a.phase` and sets `a.need_display = true` on every 50 ms tick whenever `a.data.spin_on` is true (which `data_init` initializes to `true`). `design.md:271` requires freezing animation time during `--smoke` checks; otherwise background spinner ticks increment `a.encoded` and can satisfy `a.encoded > s.frames_seen` (`smoke.odin:138`) before a step's own frame is encoded and settled.
  3. `smoke.odin` does not wait for a settled initial frame (`smoke.odin:132` checks `submitted > 0`, not `settled`) or per-step committed+settled frames tagged with the step's input/metrics revision (`design.md:270-271`), and omits checks for selection, disabled click, pointer drag cancel, keyboard reorder, and deterministic spinner phase (`design.md:266-269`).
- **Actionable fix:**
  1. Pass `has_panel = true, panel = 5` (or use a helper `tool_panel_key(role, panel, local)`) for the toolbar chip keys in `smoke.odin`, and update toolbar chip generation per `F2`.
  2. Freeze timer-driven spinner animation when `a.smoke` is true (driving spinner phase explicitly via `bi.view_set_phase` in a dedicated smoke step).
  3. Gate initial start and each smoke step on a newly encoded, committed, and settled frame (`snap.settled && snap.submitted >= want_seq && bv.painter_idle(&a.painter)`), and add smoke steps for selection (pill/selected button), disabled click (no effect), pointer drag cancel (Escape or outside release), keyboard drag reorder (Space + Arrow + Space), and spinner phase change.

### F2 (High) — In-panel controls do nothing in `example/app.odin`, clicking an in-panel removable chip hides the entire panel, and toolbar chips do not reflect visibility

- **Location:** `odin/bento_view/example/app.odin:132-168`, `odin/bento_view/example/data.odin:115-118`, `odin/bento_view/interaction/route.odin:553-565`
- **What happens:**
  1. `example/app.odin:133-135` returns early on `if e.key.scope != .Toolbar { continue }` for `.Activated`, so none of the interactive controls inside panels (`Controls` panel buttons/toggles/header/sidebar toggle, `Activity` panel Day/Week pills) update state or show visible action results (`design.md:263`).
  2. In `interaction/route.odin:553-565`, `fire()` sets `owner = key.panel` whenever `key.has_panel` is true. Because `make_key` (`interaction/layout.odin:47-50`) sets `k.has_panel = true, k.panel = c.pid` for every item in a panel, an in-panel `.Chip` or `.Add_Chip` without `has_target` emits `Effect.id = panel_id` instead of `key.local`. In `example/app.odin:156-167`, `case .Chip_Remove` and `case .Chip_Add` call `bi.view_set_visible(&a.view, e.id, ...)` without checking `e.key.scope == .Toolbar`, so clicking the `"alpha"` chip's `×` inside the `"Badges and chips"` card (Panel 3) hides the entire card!
  3. `example/data.odin:115-118` always puts both a removable `Chip` and an `Add_Chip` for every panel in the toolbar simultaneously and never refreshes toolbar chips when panel visibility changes, instead of showing removable chips for visible panels and restore `Add_Chip`s for hidden panels in all-items order (`design.md:77-80`).
- **Actionable fix:**
  1. In `interaction/route.odin:fire`, use `it.target` (when `it.has_target`) or `key.local` (when `!it.has_target`) for `.Chip_Remove`/`.Chip_Add` `Effect.id` (instead of blindly overriding with `key.panel` inside `.Panel` scope).
  2. In `example/app.odin`, scope panel-visibility chip handling to toolbar chips (and refresh the toolbar chip list via `bi.view_all_items` + `bi.view_visibility` + `app_update_content` after visibility/reorder changes, keeping restore actions reachable even when all panels are hidden), and wire interactive panel controls (sidebar toggle, toggles, pills, header/icon buttons, in-panel chips) to host state so clicking them produces visible updates.

### F3 (High) — Planned test script fails (`odin/bento_view` and `odin/bento_view/example` have zero `@(test)` procedures) and major `design.md` acceptance-matrix obligations are missing

- **Location:** `odin/bento_view/` (no `*_test.odin`), `odin/bento_view/example/` (no `*_test.odin`), `odin/bento_view/tests/render_consumer/render_test.odin`, `odin/bento_view/tests/consumer/consumer_test.odin`, `odin/bento_view/replay/replay_test.odin`
- **What happens:**
  1. Running `design.md:315-319` (`odin test "$pkg"` for each of the 6 packages) fails immediately on `odin/bento_view` and `odin/bento_view/example` with `exit=1` (`Cannot test package; no procedures with @(test) attribute found`).
  2. **Visual discrimination & native readback (`design.md:254-255`):** `tests/render_consumer/render_test.odin` only tests standalone `.Icon_Button` with `.Search` (`view = nil` in all 7 tests). Missing: rendering a real `bi.View` (cards, headers, scroll, drag placeholder, floating drag chip, tooltip), landmark + negative-space masks for all 21 icons (including mirrored `Back`/`Forward`, `Settings` vs `Settings_Gear`, `Close` vs `Close_X`), 6 grip dots, toggle knob ends (both sizes, on/off), sidebar fill (expanded/collapsed), badge, selected border, `Icon_Label_Button` label ink vs icon-only, `Stat_Tile` optional detail, opaque tooltip over translucent backdrop, spinner at two arc phases, 3 skeleton bars, clipped text glyphs, and omit/swap negative controls proving oracle failure.
  3. **Painter allocation-failure sweeps & GPU lifetime tests (`design.md:256`):** `Painter.heap.fail_at` (`painter.odin:101`) is completely untested. Missing: painter init OOM unwind, CoreText `Measure_Failed` recovery & retry, sprite cache OOM and pinned working-set `.Limit` / eviction, instance buffer growth & `max_instances` limit, native Metal attachment/encode failures, delayed completion / abandonment / stale token / timeout / faulted close / `.Busy` destroy on a real `Painter`, and holding frame A outstanding while mutating `View` for frame B and verifying A's rendered pixels and frozen handles before retiring.
  4. **Adapter & mutation sensitivity (`design.md:251, 253`):** Zero tests inject real `window.Pointer`/`Scroll`/`Key`/`Metrics` structs through `example/adapter.odin` and verify `app_apply_effects`. `tests/consumer` and `replay/replay_test.odin` lack explicit negative-control mutants (dropped up, removed clip/disabled guard, stale target commit, duplicate action, early retirement, and initial/late ITF JSON field tamper diagnostics).
  5. **Cost measurements (`design.md:257`):** No test or benchmark exercises 1,000 warmed fixed-content paints (including changing hover and spinner phase), verifies zero per-item heap churn across context/temp/supplied allocators and zero offscreen instance growth with increasing offscreen card counts, or reports actual hardware, mode, workload, samples, and median/p95 CPU prepare/encode (and valid GPU timestamps if reported).
- **Actionable fix:** Add `odin/bento_view/painter_test.odin` (allocation sweeps, CoreText/sprite cache limits, real `Painter` lifetime & frame-A-while-mutating-B, 1,000-paint warm cost & offscreen-culling checks), `odin/bento_view/example/adapter_test.odin` (real `window.*` event injection + `app_apply_effects` + negative controls), expand `tests/render_consumer/render_test.odin` to cover all 21 vectors, every control kind, `bi.View` rendering, and omit/swap oracle failure controls, and add ITF JSON tamper tests to `replay/replay_test.odin`.

### F4 (Medium) — `replace_content` discards `old.order_a` before `ensure_layout`, breaking next/previous focus repair on `view_update`/`view_load`, and `counterpart` misses panel-hide restore actions

- **Location:** `odin/bento_view/interaction/view.odin:501-512`, `odin/bento_view/interaction/route.odin:199-203, 243-254, 280-300`
- **What happens:**
  1. `replace_content` swaps `v.store = ns`, frees `old`, and zeroes `v.n_order_a, v.n_order_b = 0, 0` before calling `ensure_layout(v)`. Inside `relayout` (`route.odin:199-201`), `n_old := v.n_order_a` is always `0`, so `v.n_order_b` is `0` and `repair_focus` (`route.odin:284-300`) can never search the old order for the next or previous surviving key after any `view_update` or `view_load`; it always falls back to `v.store.order_a[0]`. For example, with `[A, B, C]` focused on `B`, removing or disabling `B` via `view_update` jumps focus backward to `A` instead of advancing to `C` (violating `design.md:120-122`). `view_test.odin:867-873` missed this because the surviving key happened to be index 0 and `_ = rm2` was unused.
  2. `counterpart` (`route.odin:243-254`) only flips `.Chip_Remove <-> .Chip_Add` while keeping the exact same `scope` and `local`. Hiding a panel via its `.Hide` button (or removing a toolbar chip when the matching `Add_Chip` has a distinct `local` ID, as in `example/data.odin:116-117`) never resolves to "the same panel's restore action" (`design.md:121`).
- **Actionable fix:**
  1. Preserve `old.order_a[:old_n_order]` until `relayout`/`repair_focus` finishes (passing the old order slice to `repair_focus` before `store_free(&old, a)`), rather than zeroing `v.n_order_a` and freeing `old` before `ensure_layout`.
  2. In `repair_focus`, when `cur.has_panel` is true and `cur` disappeared, search `order_a` for a matching restore/remove counterpart by panel ID (`has_panel && panel == cur.panel` with role `.Chip_Add` when hiding/removing, or `.Chip_Remove` when restoring), falling back to next/previous in old order, then first enabled, then none. Add regression tests with 3+ items focusing the middle item and removing/disabling it via `view_update`, plus hiding a panel via its `.Hide` button with a toolbar restore chip present.

### F5 (Medium) — `Pointer_Kind.Leave` clears hover without calling `mark(v)` when tooltip is off, leaving stale hover visuals

- **Location:** `odin/bento_view/interaction/route.odin:732-743`
- **What happens:** In `route_pointer` `case .Leave:`, clearing `v.has_hover` pushes `.Hover_Changed`, but `mark(v)` is only called inside `if v.tooltip_on`. When the pointer leaves any hovered control that does not have a tooltip description (`v.tooltip_on == false`), `v.visual_rev` does not increment: `Result.redraw` returns `false` (so hosts skip redrawing) and `snap.stamp` (`route.odin:1278`) is unchanged (so `painter_prepare` at `prepare.odin:162` hits the frame-key cache and repaints the stale hovered appearance).
- **Actionable fix:** Call `mark(v)` whenever `v.has_hover` was true in `case .Leave:` (lines 734-738). Add a regression test asserting `r.redraw == true` and `snap_after.stamp != snap_before.stamp` on `.Leave` from a tooltip-less hovered control.

### F6 (Medium) — `icon_prims` does not suppress empty/negative bounds for the five `bento_icons.rs` icons (and `spinner_prims` lacks an empty-bounds guard)

- **Location:** `odin/bento_view/interaction/icons.odin:165-179, 373-383`
- **What happens:** `icon_prims` dispatches `icon >= .Settings_Gear` to `bento_icon_prims` on lines 172-174 *before* checking `if min(bounds.w, bounds.h) <= 0 { return true }` on lines 176-179. Calling `icon_prims` for `.Settings_Gear`, `.Close_X`, `.Refresh`, `.Sliders`, or `.Warning_Triangle` with zero or negative width/height still emits primitives, violating `design.md:60` ("Empty bounds emit nothing") and its own docstring (`icons.odin:163`). Likewise, `spinner_prims` computes `r := max(min(bounds.w, bounds.h) * 0.5 - 2.0, 4.0)` without checking `bounds.w <= 0 || bounds.h <= 0`, emitting radius-4 arcs for empty bounds.
- **Actionable fix:** Move the `if min(bounds.w, bounds.h) <= 0 { return true }` guard above the `if icon >= .Settings_Gear` branch in `icon_prims`, and add the same empty-bounds guard to `spinner_prims`. Extend `test_icon_empty_bounds_and_invalid` to cover all 21 icons and `spinner_prims`.

### F7 (Low) — `Capture` does not store begin revision and error/no-target drag cancellations defer `ensure_layout`

- **Location:** `odin/bento_view/interaction/types.odin:377-386`, `odin/bento_view/interaction/route.odin:495, 828-835, 880, 891-901, 1153, 1171`
- **What happens:**
  1. `Capture` does not save the grid revision observed at drag begin; instead, `route.odin` passes live `bg.grid_revision(&v.grid)` to `grid_move_*`, `grid_commit_*`, and `grid_cancel`, contradicting `design.md:133-134` ("Save revision, returned token and modality") and `route.odin:8-9`.
  2. In `finish_pointer_drag` (`.No_Target` and `.Grid_Rejected` branches, lines 891-901) and `pointer_drag` error branch (lines 831-835), `cancel_capture` is not followed by `ensure_layout(v)` (unlike `.Released_Outside` at line 874). A subsequent `view_snapshot` then triggers `relayout` + `retarget`, mutating hover and appending effects without `begin_dispatch`.
- **Actionable fix:** Store `rev: u64` in `Capture` at `pointer_down`/`key_begin_drag` and pass `c.rev` to all grid session calls; call `ensure_layout(v)` immediately after `cancel_capture` on `.No_Target`/`.Grid_Rejected` paths.

### F8 (Low) — `view_clip_rect` omits `v.viewport` intersection for panel slots

- **Location:** `odin/bento_view/interaction/route.odin:427-439`
- **What happens:** For panel slots (`s.panel >= 0`), `view_clip_rect` returns `to_screen(v, s.clip)` without intersecting `v.viewport`. Scrolled-out panel slots therefore return non-empty offscreen rectangles instead of empty rectangles, disagreeing with the docstring (`route.odin:426`), `hit_test`, and `ctl_from_slot`.
- **Actionable fix:** Return `rect_intersect(to_screen(v, s.clip), v.viewport), true` for `s.panel >= 0` and add a scrolled-out slot assertion.

### F9 (Low) — `make_key` overwrites `k.panel` with `it.target` in `.Panel` scope

- **Location:** `odin/bento_view/interaction/layout.odin:45-59`
- **What happens:** In `.Panel` scope, `make_key` sets `k.panel = c.pid`, then overwrites `k.panel = it.target` whenever `it.has_target` is true. Two different panels containing items with the same `id`, `kind`, and `target` therefore produce identical `Key` values, breaking global key uniqueness for focus/hover/capture.
- **Actionable fix:** Only populate `k.panel = it.target` when `c.scope == .Toolbar` (keeping `k.panel = c.pid` in `.Panel` scope and reading `it.target` from the `Item_Rec` when constructing effects).

---

## Audit summary against sources

| Area | Verification against `.raven/bento-reference` (6937479) & `design.md` | Status |
| --- | --- | --- |
| **Themes & `IconTheme` (`interaction/theme.odin`)** | All 14 dark + 14 light HSLA literals, geometry tokens (12/8/14), all 4 `Appearance` mappings, `opaque_hsla`, 10-token `icon_theme_default`, `icon_theme_from_bento`, `button_colors`, and straight-alpha `hsla_to_rgba` match `bento.rs` and `icon_button.rs` verbatim. | Holds |
| **Vector icons & spinner (`interaction/icons.odin`)** | All 16 `IconKind` vertex/stroke/dot/18-gon definitions (`icon_button.rs`) and all 5 `bento_icons.rs` vectors + 2×3 grip + spinner track/arc match source geometry. **Defect `F6`** (empty bounds not suppressed for 5 `bento_icons.rs` icons and spinner). | Partial (`F6`) |
| **Grid integration (`interaction/`)** | Uses only public `odin/bento_grid` procedures (`grid_committed` for hits/scroll, `grid_view` for paint/preview, single `grid_load`, `grid_set_visible`, drag session APIs). `odin/bento_grid` sources untouched. **Defect `F7`** (live revision passed instead of saved begin revision). | Partial (`F7`) |
| **Layout, clipping, focus & routing (`interaction/{geom,layout,route,view}.odin`)** | Half-open rectangles, pixel-center `device_edge`/`device_box` (`ceil(scale*e - 0.5)` in `f64`), scroll clamp, staged `view_load`/`view_update` rollback, exclusive capture, disabled absorption, keyboard drag navigation/wrapping. **Defects `F2` (`fire` id for in-panel chips), `F4` (focus repair after `view_update`/`view_load` + `counterpart`), `F5` (`.Leave` missing `mark`), `F7`, `F8`, `F9`.** | Partial (`F2`, `F4`, `F5`, `F7`–`F9`) |
| **Metal painter (`bento.metal`, `painter/prepare/encode/build/draw/sprites/measure.odin`)** | Clean single-pipeline SDF instancing (96-byte `Inst`), persistent shared buffer, viewport card culling before instance/sprite work, CoreText shaping/measurement with `Measure_Failed` recovery, pinned LRU sprite cache, straight source-over blending matching Gekko, attachment validation, viewport/scissor restoration, and checked `Life` transitions. **Gap `F3`** (zero unit/OOM/lifetime/cost tests in package `bento_view`, minimal pixel oracle in `tests/render_consumer`). | Partial (`F3`) |
| **Interactive example & `--smoke` (`example/`)** | Real `vendor/gekko/window` hooks, service timer reconciliation, drain-checked `host_close`, clean Apple framework linkage. **Defects `F1` (`--smoke` key bug, unfrozen spinner, missing checks), `F2` (panel controls ignored, in-panel chip hides card, static toolbar chip list), `F3` (zero tests in `example/`).** | Fails (`F1`, `F2`, `F3`) |
| **Lean proofs (`proofs/View.lean`)** | Passes `raven lean prove` (160 declarations, 94 theorems, zero `sorry`/`admit`, standard axioms only). Accurately models `device_edge`/`device_box` pixel-center iff + ancestor intersection + emptiness/monotonicity/adjacency + 2D lift, `scroll_clamp`/inverse translation, and `Life` occupancy/retirement induction. | Holds (`N3`) |
| **Quint model & replay (`view.qnt`, `replay/`)** | Passes `quint check`, 13/13 directed runs, 1000×60 `safe` simulation, 13/13 directed + 100×60 random ITF replay (`leaks=0 bad_frees=0`), and 6/6 live ITF tamper checks. Links only `libSystem.B.dylib`. | Holds (`N2`) |
| **Package boundaries (`odin-package-design`)** | All 4 `deps.py` boundary checks pass cleanly: headless excludes Gekko/Raven, painter excludes window/Raven, replay excludes Gekko. | Holds |

---

## Non-blocking informational notes

- **`N1` (Info — Stale docs):** `odin/bento_view/implementation.md` and `odin/bento_view/tests.md` still state that nothing has been compiled, run, or measured; update them after fixing `F1`–`F9` and running the full acceptance script and cost benchmarks.
- **`N2` (Info — Replay encapsulation & model scope):** `replay/main.odin:465, 472` reads `v.has_ptr` and `v.metrics.height` directly instead of public queries, and `replay/replay_test.odin:275` mutates `s.view.scroll`. `view.qnt` also does not model keyboard arrow navigation/commit, toolbar chips, or pointer hits under nonzero scroll (`ptrOk` requires `maxs == 0`).
- **`N3` (Info — `View.lean` `no_premature_retire` statement):** `proofs/View.lean:366-368` only concludes `s'.phase = 0` from `s.phase = 4` and `s'.ret = s.ret + 1`; strengthening it to state the exact retiring constructors (`complete` or `closeDrained`) would match its docstring more tightly.
- **`N4` (Info — `encode.odin:96-99` `life_encode_aborted`):** On an `emit_frame` failure after earlier spans were encoded, `painter_encode` retires immediately to `.Idle` rather than requiring caller proof of command-buffer abandonment (`design.md:202`), relying on the host (`example/app.odin` / Gekko) to abandon the command buffer.
