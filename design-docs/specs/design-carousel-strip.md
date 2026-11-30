# Design Specification: Niri-Style Horizontal Carousel Strip (`emaki-strip`)

> **Revision 2 (2026-11-30, implementation contract).** §1–§3 keep the Revision 1 intent; §0 lists what
> Revision 2 corrects. §4–§10 are the binding contract for TASK-STRIP-001..003
> (`impl-plans/active/carousel-strip-00-overview.md`). Where they disagree, §4–§10 win. WASM is deferred.

## 0. Revision 2 Corrections to Revision 1

| Revision 1 statement | Revision 2 contract | Reason |
| --- | --- | --- |
| `StripState` derives `Serialize`/`Deserialize` behind an optional `serde` feature | No serde feature. `StripState` fields are `pub` plain data, and hosts serialize through their own types | `emaki-core` stays free of third-party deps (accepted constraint) |
| `wasm32`-ready core, `cargo check --target wasm32` gate (V-STRIP-2) | std-only, but wasm32 is **not** a gate | WASM deferred |
| The reducer's command set (13 commands + `OpenAdjacent`) is "ported from Lean" | `CarouselStrip.lean` defines only insert, focusStep, swap, consume and expel, and it never updates `cameraX`. Revision 2 adds the remaining commands, a `step` function with camera recentering, and their `Wf` preservation proofs to Lean **first** (§4) | Lean-first rule: the reducer is a stated invariant |
| `PaneRegistry<AnyView>` + `StripPane` trait with built-in adapters per kind | `PaneRegistry` maps `PaneId → StripPaneEntry { kind, title, view: AnyView, on_visibility }`. There is no trait for concrete parts to implement, and existing kit parts are hosted unchanged | Smallest shape that hosts heterogeneous panes without changing accepted kit APIs |
| `PageRenderCache` cooperation | The cache is `emaki_pdf_gpui::PageBitmapCache` (design-pdf-viewer §10). Tier changes reach it through the pane's visibility callback | Name alignment |

## 1. Purpose & Concept

Provide a **niri-inspired scrollable horizontal tiling carousel (`CarouselStripView`)** inside `emaki`'s GPUI Kit so users can arrange and slide across arbitrary Emaki panes — **Text/Code Editors, Markdown/Rich Document Views, PDF Readers, PDF Photo-Catalog Grids, Scanned Page-Image Viewers, and Drawing Canvases** — along an unbounded horizontal strip without squishing existing documents to unreadable widths.

- **No Pane Squishing**: Opening a pane appends a column to the right of the focused column and slides the camera, preserving readable column widths (`1/3`, `1/2`, `2/3`, `1.0`, or fixed px).
- **Side-by-side workflows**: PDF reader/catalog next to a Markdown/Rich note; lasso a sentence on the PDF and route it to the note pane (host-level routing, §8).
- **Vertical stacking within a column**: niri `consume-window-into-column` / `expel-window-from-column`.
- **Overview mode** (`20%..100%` zoom) to survey and reorder columns.

## 2. Formal Specification (`proofs/Emaki/CarouselStrip.lean`)

Existing theorems (unchanged): `colWidth_ge_min`, `colRight_le_colLeft_of_lt`, `colLeft_strict_mono`, `colRight_le_stripWidth`, `targetCameraX_never_visible`, `targetCameraX_never_noop_when_visible`, `targetCameraX_always_visible`, `targetCameraX_onOverflow_visible`, `insertColumnAfter_wf`, `focusStep_wf`, `swapColumns_wf`, `consumeRightIntoFocused_wf`, `expelActiveFromFocused_wf`, `visibleColumns_sound`. Revision 2 additions: §4.

## 3. Architecture & Module Split

```
crates/emaki-core/src/strip.rs (+ strip/*.rs if > 1000 lines)   # std-only, 1:1 with CarouselStrip.lean
  ├── PaneId, WidthSpec, Column, CenterMode, StripMode, StripState, StripCommand, StripEvent
  ├── resolve_width / col_width / col_left / col_right / strip_width / target_camera_x / visible_columns
  └── StripState::apply(cmd, viewport_w) -> Vec<StripEvent>      # Lean `step` + event diff

crates/emaki-gpui/src/kit/carousel_strip.rs (+ carousel_strip/{spring,input,overview}.rs)
  ├── CarouselStripView, CarouselStripEvent, PaneKind, VisibilityTier, StripPaneEntry
  ├── SpringCamera (critically damped; f32; tested-only)
  ├── input: wheel/trackpad pan, pinch → overview, keyboard actions
  └── renderer: mounts only visible ∪ overscan columns
```

`PaneKind` (`CodeEditor, DocumentView, RichEditor, PdfReader, PdfCatalog, PageImages, DrawCanvas, Custom`) lives in `emaki-gpui` as pane metadata. The Lean `PaneKind` is not referenced by any strip operation, so `emaki-core::strip` does not port it.

## 4. Lean Extension (Lean-first, before the Rust port)

Added to `proofs/Emaki/CarouselStrip.lean`. `sorry`, `admit`, `native_decide` and custom `axiom` are not allowed. Existing definitions and theorems are not changed.

- `widthPresets : List WidthSpec := [.proportion 1 3, .proportion 1 2, .proportion 2 3, .proportion 1 1]`.
- New operations:
  - `closePane (st) (p : PaneId)`: if no column contains `p`, the state is returned unchanged. Otherwise `p` is erased from the first column that contains it. That column's `activePane` becomes `min(active - [removedIdx < active], len - 1)`. If the column becomes empty it is removed, and `focusedCol` is adjusted: it decrements when the removed index is below it, or when it pointed at the removed column and that column was last. It is clamped to `len - 1`, or becomes 0 when the strip is empty.
  - `focusColumn (st) (i)`: sets `focusedCol := min i (len - 1)`. No-op when the strip is empty.
  - `focusPaneStep (st) (delta : Int)`: clamps the focused column's `activePane` within `[0, panes.length - 1]`.
  - `cycleWidthPreset (st)`: for the focused column, if `width` cross-multiplication-equals preset `k`, it becomes preset `(k+1) % 4`. Otherwise (fixed or non-preset) it becomes preset 0. Clears `maximized`.
  - `toggleMaximize (st)`: flips the focused column's `maximized`. `width` is kept, so unmaximize restores it.
  - `setCenterMode (st) (m)`. `toggleOverview (st) (zoomPct)`: `normal → overview (clamp 20 100 zoomPct)`, `overview _ → normal`.
  - `setCameraX (st) (x) (viewportW)`: `cameraX := min x (stripWidth − viewportW)` (Nat truncated subtraction, so ≥ 0).
  - `openAdjacent (st) (p) (w)`: if some column contains `p`, focus that column and set its `activePane` to `p`'s index. Otherwise apply `insertColumnAfter st p w`.
- `inductive StripCommand` with one constructor per reducer command (§5.2), and `recenter (st) (viewportW)`: when `columns ≠ []`, `cameraX := targetCameraX centerMode (colLeft … focusedCol) (colRight … focusedCol) viewportW cameraX`, using `minColW`/`gap` from the state.
- `step (st) (cmd) (viewportW) : StripState` applies the operation, then `recenter` for every command except `setCameraX` and `toggleOverview`.
- Required theorems: the `*_wf` lemma for each new operation, plus
  - `step_wf : st.Wf → (step st cmd viewportW).Wf`;
  - `step_focused_visible`: for every command other than `setCameraX`/`toggleOverview`, if the result has columns and the focused column's width is ≤ `viewportW`, then `cameraX ≤ colLeft focused ∧ colRight focused ≤ cameraX + viewportW`. It follows from the three `targetCameraX_*_visible` theorems.
- **Oracle** subcommand `strip` in `proofs/Main.lean` (`runLines`). Each input line is an encoded `(viewportW, initial StripState, command list)`. The output line is the encoded state after each `step`, followed by `visibleColumns` for `[cameraX, cameraX + viewportW)`. The exact token grammar is fixed in the plan and documented next to the Lean handler. Rust: `crates/emaki-core/tests/lean_oracle/strip.rs` registered in `lean_oracle.rs` (≥ 200 seeded random command sequences of length ≤ 32, with bounded values: viewport ≤ 8000, fixed widths ≤ 8000, gap ≤ 64, minColW 1..400, ≤ 24 columns, ≤ 4 panes per column, zoom 0..150, plus fixtures for every `CenterMode`, empty strip, single column, close-last-pane and expel/consume edge cases).

## 5. Rust Core Contract (`emaki-core::strip`)

### 5.1 Types (1:1 with Lean; integer logical px as `u64`, `PaneId = u64`)
`WidthSpec::{Proportion { num: u32, den: u32 }, Fixed(u64)}`, `Column { panes: Vec<PaneId>, active_pane: usize, width: WidthSpec, maximized: bool }`, `CenterMode::{Never, Always, OnOverflow}` (default `Never`), `StripMode::{Normal, Overview { zoom_pct: u32 }}`, `StripState { columns, focused_col: usize, camera_x: u64, gap: u64, min_col_w: u64, center_mode, mode }`. The free functions `resolve_width, col_width, col_left, col_right, strip_width, target_camera_x, visible_columns` keep Lean's argument order and Nat semantics: `saturating_sub` where Lean truncates, and `den == 0 → viewport_w`. Inputs are bounded as in §4, so `u64` cannot overflow. `StripState::is_wf()` mirrors `StripState.Wf` and is debug-asserted after `apply`.

### 5.2 Reducer
`StripCommand::{InsertColumnAfter { pane, width }, ClosePane(PaneId), FocusStep(i64), FocusColumn(usize), FocusPaneStep(i64), SwapColumns { right: bool }, CycleWidthPreset, ToggleMaximize, ConsumeRightIntoFocused, ExpelActiveFromFocused, SetCenterMode(CenterMode), ToggleOverview { zoom_pct: u32 }, SetCameraX(u64), OpenAdjacent { pane, width }}`.

`StripState::apply(&mut self, cmd, viewport_w: u64) -> Vec<StripEvent>` equals Lean `step`. Events are derived by diffing the state before and after the command (they are tested-only and Lean does not model them). The variants are `FocusChanged { col, pane: Option<PaneId> }`, `LayoutChanged` (columns/widths/maximized changed), `CameraTarget(u64)` (camera_x changed), `ModeChanged(StripMode)` and `PaneRemoved(PaneId)`. A command that changes nothing yields no events.

**Width basis**: the view **always** passes the physical Normal viewport width (`viewport_w = viewport_px`), including in Overview mode. Proportional widths, `target_camera_x` and recentering are therefore always computed in Normal geometry, and `camera_x` is always the Normal camera. The Overview culling extent and the Overview camera are presentation-only state in the view (§6.5). They never reach the reducer, so Lean `step` semantics and the `strip` oracle are unchanged.

### 5.3 Tests (`emaki-core`, `mise run verify:fast`)
Exhaustive table tests per command: all three `CenterMode`s, zero-jitter (already visible → camera unchanged), width clamping to `min_col_w`, cycle order `1/3→1/2→2/3→1→1/3`, maximize/restore, consume/expel empty-column cleanup, close-pane focus repair, `visible_columns` boundaries (half-open `[start, end)` edges and gap-only intersections), plus a seeded property loop asserting `is_wf()` and the `step_focused_visible` condition after every command.

## 6. GPUI View Contract (`emaki_gpui::kit::CarouselStripView`)

### 6.1 Construction & panes
- `CarouselStripView::new(config: StripConfig { gap, min_col_w, center_mode, snap: SnapMode::{Free, SnapToColumn} (default SnapToColumn), overscan_cols: 1 }, cx)`.
- `add_pane(entry: StripPaneEntry, width: WidthSpec, cx) -> PaneId` registers the entry and applies `InsertColumnAfter`. `StripPaneEntry { kind: PaneKind, title: SharedString, view: AnyView, on_visibility: Option<Box<dyn Fn(VisibilityTier, &mut Window, &mut App)>> }`. `remove_pane(id)` applies `ClosePane` and drops the entry.
- `dispatch(cmd: StripCommand, window, cx)` is the single mutation path. It calls `apply` with the current viewport width, re-emits each `StripEvent` as `CarouselStripEvent::Strip(event)`, and notifies.
- `state(&self) -> &StripState` is read-only.

### 6.2 Rendering & virtualization
- Each frame computes `visible = visible_columns(cols, vw, min, gap, cam − overscan_px, cam + vw + overscan_px)`, where `overscan_px` is the widest of the adjacent `overscan_cols` columns, and `cam` is `round(visual_camera_x)`. Only those columns are mounted. Each column is absolutely positioned at `col_left − cam` with width `col_width` and full height.
- **Pane stacks and splitter** (view-owned state, not part of the reducer, tested-only pure helpers):
  - Each `StripPaneEntry` has a `weight: f32` (default 1.0). In a column of height `H` with `n` panes and 4px dividers, pane `k`'s height is `weight_k / Σweight × (H − 4(n−1))`, so a new stack starts out equal.
  - Dragging the divider between panes `k` and `k+1` moves weight between just those two panes. The pair's total is preserved, and the drag is clamped so both panes stay at least `MIN_PANE_H = 80 px` (when `H` is too small for that, the panes keep equal heights and the divider does not move). The divider shows a row-resize cursor.
  - When a pane joins a stack through `ConsumeRightIntoFocused`, its weight is set to the mean weight of that column, so it gets a fair share. An expelled pane keeps its weight, which has no effect while it is alone. Helper: `stack_heights(weights, H) -> Vec<f32>` and `drag_divider(weights, k, dy, H) -> Vec<f32>`.
- **Pane-bounds transitions**: the view keeps each mounted pane's last laid-out rect in strip coordinates.
  - On any `LayoutChanged` event (consume, expel, close, swap, width cycle, maximize), every pane whose target rect differs animates from its previous rect to the new one over 180 ms (ease-out cubic, `interpolate_rect(from, to, t)`). This happens **independently of the camera**, so it plays even when `camera_x` is unchanged (for example, a consume under `CenterMode::Never` with the focused column already visible).
  - A pane that newly appears (expelled into a new column) animates from its old rect in the source column. A new pane with no previous rect appears in place.
  - Animation frames are requested only while a pane transition or the spring is active. A new layout change mid-animation restarts from the current interpolated rect.
- The active pane gets a 2px accent border, and the focused column gets a header highlight.
- **Required tests**:
  - `stack_heights` gives equal initial heights and respects the minimum pane height;
  - `drag_divider` preserves the pair total, clamps, and leaves other panes unchanged;
  - the consumed pane gets the column's mean weight;
  - `interpolate_rect` returns `from` at t=0 and `to` at t=1 and is monotone;
  - a layout-change helper reports a non-empty transition set for a consume where `camera_x` is unchanged.
- **Visibility tiers**: `Active` means the column intersects `[cam, cam + vw)`. `Overscan` means it is in `visible` but not Active. `Offscreen` means everything else. The tier is computed per pane, and `on_visibility` is called **only when a pane's tier changes**. Unmounted Offscreen panes keep their `Entity` (state is preserved) but do not render. A pane that does not render cannot refresh its demand, so PDF panes **must** be withdrawn explicitly. For each PDF pane (`PageReaderView`, `PageCatalogView`), and for each `DocumentViewPart`/`RichEditorPart` pane that hosts PDF embeds, the host's `on_visibility` calls `set_visible(false)` on `Offscreen` and `set_visible(true)` on `Active`/`Overscan` (design-pdf-viewer §10). For a document host, the embed views belong to `PdfEmbedRenderer`, so the `on_visibility` closure calls `PdfEmbedRenderer::set_host_visible(host_entity_id, visible, cx)`, which forwards `set_visible` to that host's live embeds. Offscreen therefore empties the pane's cache demand at once without releasing the view, and the next render after remounting rebuilds the demand. The demo wires this for every PDF-bearing pane. A pure test of the tier-transition helper checks that exactly one `set_visible` call is made per tier change.

### 6.3 Spring camera (tested-only, f32)
- `SpringCamera { position, velocity, target }` is critically damped with ω = 28 rad/s: `a = ω²(target − x) − 2ω·v`, integrated per animation frame with `dt = min(frame_dt, 1/30 s)`. It settles when `|target − x| < 0.5 ∧ |v| < 5 px/s` and then snaps to the target. Any new target, or a gesture pan, retargets or overrides it immediately (interruptible). Frames are driven by `window.request_animation_frame()` only while the camera is unsettled.
- Tests: monotone convergence without overshoot beyond 0.5 px from rest, settling within 0.5 s for a 2000 px jump, and stability under variable `dt`.

### 6.4 Input
- **Keyboard**: gpui `actions!` (`FocusLeft, FocusRight, FocusPaneUp, FocusPaneDown, MoveColumnLeft, MoveColumnRight, CycleColumnWidth, ToggleMaximizeColumn, ConsumeIntoColumn, ExpelFromColumn, ToggleOverview`) map 1:1 to `StripCommand`s in the `CarouselStrip` key context. `bind_default_keys(cx)` installs niri-style defaults with `Mod = cmd` on macOS: `Mod-h`/`Mod-left`, `Mod-l`/`Mod-right`, `Mod-k`/`Mod-j` (pane up/down), `Mod-shift-h`/`Mod-shift-l`, `Mod-r`, `Mod-f`, `Mod-,`/`Mod-.`, `Mod-o`. Hosts may skip it and bind their own keys.
- **Wheel / trackpad pan**: the strip's container handles `ScrollWheelEvent` in the **bubble phase**, so an inner pane that scrolls horizontally consumes the event first. Events the strip receives with `|dx| > |dy|` (pixel deltas, or line deltas × 40), or any event while `Shift` is held, pan `visual_camera_x` directly (clamped to `[0, strip_width − vw]`). In Overview every wheel event pans `overview_cam` instead (clamped to `[0, strip_width − E]`, §6.5), and the commit/snap rules below do not apply. On `TouchPhase::Ended` (or 150 ms without wheel events for non-touch devices), `Free` commits `SetCameraX(round(x))`. `SnapToColumn` focuses the column whose center is nearest the viewport center (`FocusColumn`), and the camera then springs to that column's recentered target.
- **Lasso suppression**: the strip records left-button down/up with `capture_any_mouse_down` / a capture-phase mouse-up and ignores wheel pans while the button is held, so a freehand lasso stroke never slides the strip.
- **Pinch**: `PinchEvent` with a cumulative scale < 0.85 enters Overview and > 1.15 leaves it (`ToggleOverview { zoom_pct: 45 }`). `ToggleOverview` is also bound to a key.

### 6.5 Overview mode
- **Two separate domains** (pure helper `overview_geometry(state, vw, zoom_pct, overview_cam) -> OverviewGeometry`, tested-only):
  - *Layout basis*: column widths and lefts come from `col_width`/`col_left` with the **Normal** `vw` (§5.2). They are then scaled for display: `display_x = (col_left − overview_cam) × z` and `display_w = col_width × z`, where `z = zoom_pct / 100`. At 1200 px and 45%, a `1/1` column is 1200 logical px and displays at **540 px**.
  - *Culling/camera extent*: `E = vw × 100 / zoom_pct` logical px. Mounted columns are `visible_columns(…, overview_cam, overview_cam + E)`, using the Normal `vw` for widths.
  - `overview_cam` is view-local presentation state. On entering Overview it is `clamp(camera_x − (E − vw)/2, 0, strip_width − E)` (saturating), which centres the Normal viewport. While in Overview, wheel or trackpad pans move only `overview_cam`, never `camera_x`.
- gpui-pre 0.3.14 has no general element scale transform, so Overview does **not** scale bitmaps. Each pane view is mounted in its scaled box and lays itself out again at that size. PDF views choose their LOD from the displayed size (design-pdf-viewer §9), so in Overview they request Thumbnail tiles, and their highlights keep painting through `NormRect::to_px` (positive area is preserved by `toPx_pos_area`).
- **Click to exit**: clicking column `i` dispatches `ToggleOverview` first (the mode becomes Normal), then `FocusColumn(i)`. `FocusColumn` recenters with the Normal `vw` (Lean `step`, which recenters every command except `setCameraX`/`toggleOverview`), and the spring camera is retargeted to the new `camera_x`. Its starting position is the Normal-domain position of the current Overview view, `overview_cam + (E − vw)/2`, so the zoom-out is visually continuous.
- **Drag to reorder**: dragging a column header horizontally past half of a neighbour's displayed width dispatches `FocusColumn(i)` followed by `SwapColumns { right }`, repeated for each neighbour crossed. These are reducer commands, so they recenter in Normal geometry, but the Overview presentation keeps `overview_cam` fixed while in Overview.
- **Required regressions**:
  - `overview_geometry` at vw = 1200, zoom 45 gives a `1/1` column a display width of 540 (±0.5) and E = 2666;
  - starting from `camera_x = 0`, gap 0, three `Fixed(600)` columns and vw = 1200, the sequence `ToggleOverview{45}`, then `ToggleOverview`, then `FocusColumn(2)` ends with `camera_x = 600` and column 2 (`[1200, 1800)`) fully inside `[camera_x, camera_x + 1200)`. This sequence is also added as an oracle fixture in the `strip` family (Lean `step` already defines it, so no Lean change is needed).

## 7. Demo (`emaki-gpui` binary)

`app.rs` composes the existing parts on one `CarouselStripView` as the main surface:
- `CodeEditorPart`;
- `DocumentViewPart`, built through `emaki_gpui::kit::pdf_embed::markdown_document` (design-pdf-viewer §12.0) from Markdown containing a valid `pdf-page` with a crop, a valid `pdf-book`, an invalid crop and an out-of-range page, all resolved against the demo PDF;
- `RichEditorPart`, with one valid and one invalid embed inserted through `insert_custom`; `PageReaderView`, `PageCatalogView` (stacked under the reader in one column), and `DrawCanvasPart`. The existing `Mode` tab switch and lasso toggle keep working inside their panes. Activating a catalog page focuses the reader (`OpenAdjacent`) and calls `go_to_page`. The PDF comes from `emaki_pdf_hayro::sample::demo_pdf()`. Interactive behaviour is checked by manual observation and recorded as observed, or as "not observed" when no native window is available. It is never a CI criterion. The observations are:
- sliding;
- width cycling;
- consume and expel, including the pane-bounds transition while the camera stays put;
- dragging the stack splitter;
- Overview: a `1/1` column displays at zoom × width, and the clicked column is visible after exit;
- virtualization;
- embed fallback cards.

## 8. Cross-Pane Routing (host-level, demo only)

The strip does not interpret pane events. The demo subscribes to `PageReaderEvent::SelectionExtracted`, inserts `"> " + expanded_text + "\n"` into the `RichEditorPart`, and then dispatches `OpenAdjacent` for the note pane. That insertion needs one additive, compatible method, `RichEditorPart::insert_text(&mut self, text: &str, cx)`. It inserts at the caret through the existing `EditorEngine` edit path and records history like typed text. This is the only routing-related API change. The strip itself gets no routing API.

## 9. Proved vs Tested

| Behaviour | Status |
| --- | --- |
| Geometry, culling soundness, per-op `Wf`, `step_wf`, focused-column visibility after `step` | **Proved** (§2, §4) + **oracle** `strip` |
| Overview exit focus (`ToggleOverview` then `FocusColumn` in Normal geometry) | Covered by Lean `step` + **oracle** fixture + Rust regression |
| Event derivation, spring camera, gesture/snap routing, tier notifications, Overview display geometry, stack splitter weights, pane-bounds transitions | Tested-only (pure helpers) |
| Rendering, Overview visuals, pinch/trackpad feel | `mise run build` + manual demo observation |

## 10. Verification

- Inner loop: `mise run check`, `mise run verify:fast` (core strip), `mise run check-gpui`.
- Gate (every wave): `mise run verify`. Final: `mise run verify && mise run formal:verify && mise run build`, plus `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose`. The oracle log must contain `lean_oracle: COMPARED family=strip … mismatches=0` and no `SKIPPED` line.
- V-STRIP-2's wasm32 check is dropped (deferred). `mise run check-wasm` stays available but is not gated.
