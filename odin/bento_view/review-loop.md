# Bento View Loop Review

**Verdict: APPROVE** (`approved: true`)

## Evidence reviewed

- **Verification log:** `.raven/port-check.log` (exit `0`, mtime `2026-12-15 17:11:02`, artifacts `.raven/bento-view.x_986ufs`). Verified `0` files under `odin/bento_view` are newer than `.raven/port-check.log`.
  - `mise run build:port-raven`: exit `0`.
  - `odin test odin/bento_view/interaction -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: 66/66 passed (`42.268ms`).
  - `odin/bento_view/check.py`:
    - **Package boundaries (`deps.py`, 4/4 passed):**
      - `odin/bento_view/interaction`: closure `odin/bento_grid`, `odin/bento_view/interaction` (`--require odin/bento_grid --forbid-tests-under odin --forbid vendor/gekko --forbid vendor/raven`).
      - `odin/bento_view/replay`: closure `odin/bento_grid`, `odin/bento_view/interaction`, `odin/bento_view/replay`, `vendor/raven/quint-odin` (`--forbid vendor/gekko --forbid-tests-under odin`).
      - `odin/bento_view`: closure excludes `vendor/gekko/window`, `vendor/raven`, and test sources (`--forbid-tests-under odin/bento_view`).
      - `odin/bento_view/example`: closure includes `vendor/gekko/window` and `odin/bento_view/interaction` (`--forbid-tests-under odin`).
    - **Static check:** `odin check odin/bento_view -no-entry-point -vet` passed.
    - **Quint & replay:**
      - `.raven/raven quint check odin/bento_view/view.qnt`: passed.
      - `quint test odin/bento_view/view.qnt --match Test$ --backend rust --seed=12345`: 13/13 directed runs passed.
      - `odin/bento_view/replay` on 13 directed ITF traces: `Replayed 13 traces (bento_view) leaks=0 bad_frees=0`; `otool -L` links only `/usr/lib/libSystem.B.dylib`.
      - `check.py` `check_mutations`: rejected 12/12 tampered traces (`hov`, `hovk`, `ptr`, `maxs`, `ordk`, `ret`, `cons`, `stat`, `initial-off`, `middle-hovk`, `effs-capture`, `extra-field`).
      - `.raven/raven quint test odin/bento_view/view.qnt safe 100 60 12345`: 100/100 traces replayed (`leaks=0 bad_frees=0`).
      - `quint run odin/bento_view/view.qnt --backend rust --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345`: `[ok] No violation found`.
    - **Test suites (`-o:none` and `-o:speed`, `MTL_DEBUG_LAYER=1`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`):**
      - `odin/bento_view`: 10/10 passed in both modes (`Metal API Validation Enabled`).
      - `odin/bento_view/interaction`: 66/66 passed in both modes.
      - `odin/bento_view/tests/consumer`: 22/22 passed in both modes.
      - `odin/bento_view/tests/render_consumer`: 24/24 passed in both modes (`Metal API Validation Enabled`); 1,000-sample warm-paint cost measurements recorded for `panels=8` and `panels=400` (`visible/frame=2`, `instances=47`, `spans=7`, `draws(inst/text)=4000/5000`, `uploads/bytes=1000/4512000`, `buffers=0`, `growth=0`, `sprites(miss/evict)=0/0`, `nativeMeasures=0`, `allocations(context/temp/painter)=0/0/0`).
      - `odin/bento_view/example`: 10/10 passed in both modes.
      - `odin/bento_view/replay`: 10/10 passed in both modes.
    - **Example build & linkage:** `odin build odin/bento_view/example -vet -o:speed` passed; `otool -L` links only Apple system frameworks (`CoreFoundation`, `CoreGraphics`, `CoreText`, `Foundation`, `AppKit`, `Metal`, `MetalKit`, `QuartzCore`) plus `libobjc.A.dylib` and `libSystem.B.dylib`.
    - **Lean proof & axiom audit:** `.raven/raven lean prove odin/bento_view/proofs/View.lean` passed (`axiom audit ok: 160 declarations, 94 theorems, only propext/Classical.choice/Quot.sound`).

## Resolution of previous findings

- **Previous `review-loop.md` Finding 1 (stale `.raven/port-check.log`):** Resolved. `.raven/port-check.log` (`2026-12-15 17:11:02`) is strictly newer than all files under `odin/bento_view` and exits `0` across all checks in both `-o:none` and `-o:speed`.
- **Previous `review-loop.md` Finding 2 (ghost-layering probe & cleanup):** Resolved.
  - `odin/bento_view/tests/render_consumer/visual_test.odin:574-598` now positions the drag chip so `(probe_x, probe_y) = (g.x + 8, g.y + 16)` lands inside the toolbar button's flat interior (`tool.x + 4, tool.y + 10`), asserts bounds containment inside `tool`, and compares `pixel(over_tool, probe_x, probe_y, scale)` against `over(base_px, th.surface_elevated)` (tol `2`, with `!near(actual, base_px, 2)`), distinguishing ghost-over-toolbar from inverted draw order across both themes and scales.
  - `odin/bento_view/tests/render_consumer/visual_test.odin:239` now probes `164, 25` (`ctrls[3]`), and `odin/bento_view/implementation.md:129-145` no longer contains stale pre-verify status text.
- **Earlier `review.md` findings `F1`–`F9`:** All verified resolved across `odin/bento_view/interaction/{icons,layout,route,view}.odin`, `odin/bento_view/example/{app,data,smoke,adapter_test}.odin`, `odin/bento_view/{painter_test,painter_life_test}.odin`, `odin/bento_view/tests/render_consumer/{render_test,icon_test,cost_test,visual_test}.odin`, and `odin/bento_view/check.py`.

## Parity, proof correspondence, concurrency & leak audit

- **Reference parity (`.raven/bento-reference/{bento.rs,bento_icons.rs,icon_button.rs,bento_grid.rs}` at `6937479`):** All dark/light HSLA literals, geometry tokens (`12`/`8`/`14`), `Appearance` mappings, `opaque_hsla`, `Icon_Theme` defaults/derivation, `button_colors`, all 16 `IconKind` vectors, all 5 `bento_icons.rs` vectors, 2×3 grip, rotating spinner, toggles (`40×22`/`30×17`), pills, header/disabled/sidebar buttons, icon/icon-label buttons, badges, chips, stat tiles, tooltips, drag placeholder/skeleton bars, and floating drag chip match the archived reference and `odin/bento_view/design.md`.
- **`odin/bento_grid` integration:** Uses only the public grid API (`grid_committed`, `grid_view`, single `grid_load`, `grid_set_visible`, drag session procedures with begin revision `c.rev`) with no duplicated layout or projection logic.
- **Proof correspondence:**
  - `odin/bento_view/proofs/View.lean` proves `device_edge`/`device_box` pixel-center iff, ancestor intersection, emptiness/monotonicity/adjacency, 2D lift, `scroll_clamp`/inverse translation, and `Life` occupancy/retirement induction with zero `sorry` and standard axioms only.
  - `odin/bento_view/view.qnt` and `odin/bento_view/replay/main.odin` drive public `bento_interaction` transitions directly, check `life_safe` and routing invariants independently, and reject 12/12 tampered ITF traces.
- **Metal lifetime, concurrency & leaks:** Single-writer ownership, 1-in-flight `Life` transitions verified in `painter_life_test.odin` and `test_encoded_view_survives_content_replacement`, fail-closed allocation sweeps in `painter_test.odin`, CoreText failure unwind/retry, sprite LRU/pinned `.Limit`, zero warm heap/buffer/sprite/measure churn over 1,000 paints, zero leaks/bad frees under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `MTL_DEBUG_LAYER=1`.
- **Example & `--smoke`:** Real `vendor/gekko/window` hooks, frozen spinner time and per-step submitted+settled+metrics-revision gating across all 18 checks plus resize; GUI execution remains with the coordinator.

## Specific repairs

None. All acceptance criteria are satisfied.
