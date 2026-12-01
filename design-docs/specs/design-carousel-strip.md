# Design Specification: Niri-Style Horizontal Carousel Strip (`emaki-strip`)

> **Revision 2 (2026-11-30, implementation contract).** §1–§3 keep the Revision 1 intent; §0 lists what
> Revision 2 corrects. §4–§10 are the binding contract for TASK-STRIP-001..003
> (`impl-plans/active/carousel-strip-00-overview.md`). Where they disagree, §4–§10 win. WASM is deferred.
>
> **Revision 3 (2026-11-30, drag-pan).** Adds the host-configurable, iPhone-direction continuous drag-pan
> with momentum (§6.6) and the wheel direction setting (§6.4). It is view-only: no reducer command, Lean
> definition or oracle family changes (it commits only through the existing `SetCameraX` / `FocusColumn`).
>
> **Revision 3.1 (2026-11-30, design review).** §6.6 repairs PAN-DESIGN-01..04: release ownership is
> separated from motion cancel (`owned_up`); Overview placement uses a camera-independent basis with the full
> camera displacement applied after interpolation; release evaluates the real up position against the
> threshold; deactivation cancels on the activation-observer edge.
>
> **Revision 3.2 (2026-11-30, design review round 2).** §6.6 adds a window-wide down observer for
> cancellation (claims stay strip-local), converts the transition cache basis on mode changes, estimates
> release velocity from move history only (and corrects test 2 to 200 → 190), and adds the strip's
> window-space origin to replay validity.
>
> **Revision 3.3 (2026-11-30, design review round 3).** §6.6 moves the claim to the first-child window-wide
> down listener, gated by a non-blocking sentinel hitbox painted last (`Hitbox::is_hovered_at`). This makes
> claims work over occluding hosted panes while foreground overlays and strip chrome keep precedence.
>
> **Revision 3.4 (2026-11-30, design review round 4).** The sentinel hitbox is inserted in the last-child
> canvas's **prepaint**, not paint, as GPUI's phase assertion requires. The claim listener stays in the
> first-child paint. The occlusion probe and overlay move out of the shipped demo into an uncommitted
> verification fixture in a scratch worktree (§7), and a first-debug-frame check is added.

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

crates/emaki-gpui/src/kit/carousel_strip.rs (+ carousel_strip/{spring,input,overview,gesture}.rs)
  ├── CarouselStripView, CarouselStripEvent, PaneKind, VisibilityTier, StripPaneEntry
  ├── SpringCamera (critically damped; f32; tested-only)
  ├── input: wheel/trackpad pan (+ wheel direction), pinch → overview, keyboard actions
  ├── gesture: pure drag-pan state machine, 1:1 mapping, velocity, momentum glide (§6.6; display-free)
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
- `CarouselStripView::new(config: StripConfig { gap, min_col_w, center_mode, snap: SnapMode::{Free, SnapToColumn} (default SnapToColumn), overscan_cols: 1, pan_triggers, pan_threshold, pan_release, wheel_direction }, cx)`. The last four fields are Revision 3 additions, with defaults in §6.6. **Compatibility effect** (user-qa Q1, **resolved: Option A**, 2026-11-30):
- `StripConfig::default()`, struct-update literals (`StripConfig { gap: 4, ..Default::default() }`) and `CarouselStripView::new(config, cx)` keep compiling unchanged, with unchanged behaviour for the existing five fields.
- An *exhaustive* five-field literal written by a downstream host does **not** compile and must add `..Default::default()`. The repository has no such literal (the only construction is `StripConfig::default()` in `crates/emaki-gpui/src/app.rs:235`).
- This follows the intake's own definition of compatibility ("StripConfig gains fields with Default values; existing constructors keep working").

`snap` governs only the wheel/trackpad commit and keeps its default.
- `add_pane(entry: StripPaneEntry, width: WidthSpec, cx) -> PaneId` registers the entry and applies `InsertColumnAfter`. `StripPaneEntry { kind: PaneKind, title: SharedString, view: AnyView, on_visibility: Option<Box<dyn Fn(VisibilityTier, &mut Window, &mut App)>> }`. `remove_pane(id)` applies `ClosePane` and drops the entry.
- `dispatch(cmd: StripCommand, window, cx)` is the single mutation path. It calls `apply` with the current viewport width, re-emits each `StripEvent` as `CarouselStripEvent::Strip(event)`, and notifies.
- `state(&self) -> &StripState` is read-only.

### 6.2 Rendering & virtualization
- Each frame computes `visible = visible_columns(cols, vw, min, gap, cam − overscan_px, cam + vw + overscan_px)`, where `overscan_px` is the widest of the adjacent `overscan_cols` columns, and `cam` is `round(visual_camera_x)`. Only those columns are mounted. Each column is absolutely positioned at `col_left − visual_camera_x` (Revision 3: the unrounded f32 offset, shared by panes, dividers and headers; see §6.6 *Fractional display placement*) with width `col_width` and full height. Culling and tiers keep the integer `cam`.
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
- **Wheel direction** (`StripConfig::wheel_direction: WheelDirection::{System, Inverted}`, default `System`): the pan delta `d` chosen above (Normal and Overview, including Shift+vertical) goes through the pure helper `input::wheel_delta(d, direction)`. `System` returns `d` unchanged. `Inverted` returns `−d`. macOS already applies the user's natural-scrolling setting to the deltas it delivers, so under `System` with natural scrolling on (the macOS default) a two-finger swipe left moves the content left, the same direction as drag-pan. `Inverted` is for hosts that want the opposite. That the OS setting is honoured can only be checked by manual observation on macOS. Drag-pan (§6.6) does **not** read this setting.
- **Lasso suppression**: the strip records left-button down/up with `capture_any_mouse_down` / a capture-phase mouse-up and ignores wheel pans while the button is held, so a freehand lasso stroke never slides the strip. A press claimed by drag-pan (§6.6) does not set `left_down`; its replayed click does. This Left-held suppression is unchanged and takes precedence. Otherwise, wheel handling during drag-pan follows the §6.6 phase rules (*Interruptions* 2–3), and they are the only ones:
- `Pending` / `Panning`: wheel events are ignored.
- `Gliding`: a qualifying wheel event takes over from the glide position and commits only through the wheel path. A non-qualifying event leaves the glide running.
- `Idle`: unchanged.
- **Pinch**: `PinchEvent` with a cumulative scale < 0.85 enters Overview and > 1.15 leaves it (`ToggleOverview { zoom_pct: 45 }`). `ToggleOverview` is also bound to a key.

### 6.5 Overview mode
- **Two separate domains** (pure helper `overview_geometry(state, vw, zoom_pct, overview_cam) -> OverviewGeometry`, tested-only):
  - *Layout basis*: column widths and lefts come from `col_width`/`col_left` with the **Normal** `vw` (§5.2). They are then scaled for display: `display_x = (col_left − overview_cam) × z` and `display_w = col_width × z`, where `z = zoom_pct / 100`. At 1200 px and 45%, a `1/1` column is 1200 logical px and displays at **540 px**.
  - *Culling/camera extent*: `E = vw × 100 / zoom_pct` logical px. Mounted columns are `visible_columns(…, overview_cam, overview_cam + E)`, using the Normal `vw` for widths.
  - `overview_cam` is view-local presentation state. Revision 3 stores it as `overview_pos: f32`, and `overview_cam = floor(overview_pos)` is what the helpers receive (§6.6). On entering Overview it is `clamp(camera_x − (E − vw)/2, 0, strip_width − E)` (saturating), which centres the Normal viewport. While in Overview, wheel or trackpad pans move only `overview_cam`, never `camera_x`.
- gpui-pre 0.3.14 has no general element scale transform, so Overview does **not** scale bitmaps. Each pane view is mounted in its scaled box and lays itself out again at that size. PDF views choose their LOD from the displayed size (design-pdf-viewer §9), so in Overview they request Thumbnail tiles, and their highlights keep painting through `NormRect::to_px` (positive area is preserved by `toPx_pos_area`).
- **Click to exit**: clicking column `i` dispatches `ToggleOverview` first (the mode becomes Normal), then `FocusColumn(i)`. `FocusColumn` recenters with the Normal `vw` (Lean `step`, which recenters every command except `setCameraX`/`toggleOverview`), and the spring camera is retargeted to the new `camera_x`. Its starting position is the Normal-domain position of the current Overview view, `overview_cam + (E − vw)/2`, so the zoom-out is visually continuous.
- **Drag to reorder**: dragging a column header horizontally past half of a neighbour's displayed width dispatches `FocusColumn(i)` followed by `SwapColumns { right }`, repeated for each neighbour crossed. These are reducer commands, so they recenter in Normal geometry, but the Overview presentation keeps `overview_cam` fixed while in Overview.
- **Required regressions**:
  - `overview_geometry` at vw = 1200, zoom 45 gives a `1/1` column a display width of 540 (±0.5) and E = 2666;
  - starting from `camera_x = 0`, gap 0, three `Fixed(600)` columns and vw = 1200, the sequence `ToggleOverview{45}`, then `ToggleOverview`, then `FocusColumn(2)` ends with `camera_x = 600` and column 2 (`[1200, 1800)`) fully inside `[camera_x, camera_x + 1200)`. This sequence is also added as an oracle fixture in the `strip` family (Lean `step` already defines it, so no Lean change is needed).

### 6.6 Drag-pan gesture (Revision 3; tested-only)

A continuous, iPhone-direction pointer swipe. The content follows the pointer 1:1 for the whole drag, and on release it glides with momentum. There is **no** discrete "advance one column" action, and nothing steps or snaps per move.

**Configuration**: four new `StripConfig` fields. The new types are defined in `kit/carousel_strip.rs` (or `pub use`d there from `gesture`) and are imported through the existing public path `emaki_gpui::kit::carousel_strip::{PanTrigger, PanButton, PanModifiers, PanRelease, WheelDirection}`. `kit/mod.rs` is **not** changed. The compatibility choice is user-qa Q1 in `design-docs/user-qa/carousel-strip-drag-pan-qa.md`, resolved as Option A (fields directly on `StripConfig`; no `PanConfig` type and no `set_pan_config`).

| Field | Type | Default |
| --- | --- | --- |
| `pan_triggers` | `Vec<PanTrigger>`, where `PanTrigger { button: PanButton::{Left, Right, Middle}, modifiers: PanModifiers { alt, shift, control, platform: bool } }` | `[Right + none, Left + alt]` |
| `pan_threshold` | `f32` logical px | `4.0` |
| `pan_release` | `PanRelease::{Free, SnapToColumn}` | `Free` |
| `wheel_direction` | `WheelDirection::{System, Inverted}` (§6.4) | `System` |

- **Trigger matching** (`gesture::match_trigger(triggers, button, modifiers) -> Option<usize>`): a press matches the first trigger whose button is equal and whose four modifier flags (alt, shift, control, platform) are **exactly** equal to those pressed. `function` is ignored.
  - So `Right + none` does not fire on Cmd+Right, and `Left + alt` fires on neither plain Left nor Alt+Shift+Left.
  - An empty list never matches, which disables drag-pan: every press then flows to the panes exactly as before Revision 3.
  - Buttons other than Left/Right/Middle never match.

**Eligibility (applied before trigger matching; pure helper `gesture::press_eligible`).** A press may start a gesture only when all of the following hold. Otherwise it is `Pass`: it propagates exactly as before Revision 3, and the strip does nothing.
1. **No other mouse button is down.**
   - The view keeps `buttons_down`, a set of `MouseButton`s.
   - Adds: the **window-wide** capture `MouseDownEvent` listener (see *GPUI adaptation*) adds every press anywhere in the window, including claimed presses and presses outside the strip, before making its claim decision.
   - Removes:
     - the window-wide capture `MouseUpEvent` listener removes the released button. It runs on every up and never stops propagation for buttons the strip does not own;
     - a `MouseMoveEvent` with `pressed_button == None` clears the set;
     - window deactivation clears the set.

   A child drag that is already running (for example a Left pen stroke in `DrawCanvas`, `draw_canvas.rs:88–128`) therefore cannot be interrupted by a trigger press on another button.
2. **The press is not on strip chrome.** The press position is not inside a column header or a stack divider, using window-space rects recorded during the previous frame's layout (the measuring canvas's `bounds.origin` plus the header and divider rects already computed in `render`; helper `gesture::hits_chrome(pos, rects)`). Header click, header drag-to-reorder and divider drag (`view.rs:561–565`, `:595–613`) therefore always keep precedence, even when a host configures plain Left as a trigger.
3. No gesture is already `Pending` or `Panning`.

**Release ownership is separate from motion (Revision 3.1, PAN-DESIGN-01).** Cancelling the *motion* of a gesture never releases ownership of the claimed physical press.
- On `Claim` the view sets `owned_up = Some(trigger_button)`. This flag is independent of the `DragPan` state.
- The window-wide capture up listener stops a `MouseUpEvent` **iff** `owned_up == Some(e.button)` and not `replaying`, whatever the gesture state (`Pending`, `Panning`, `Gliding` or `Idle` after a cancel). It then clears `owned_up`. If the gesture is still `Pending` or `Panning`, the up drives `release` (below). Otherwise it has already been cancelled, so the up is consumed with no replay, no glide and no second `Settle`.
- Ups of every other button propagate untouched.
- `owned_up` is also cleared by these recovery conditions, which establish that the matching up is missing: a `MouseMoveEvent` with `pressed_button == None` (no button is held any more), or a new down of the same button. Window deactivation does **not** clear it (PAN-DESIGN-04), because the up may still arrive after reactivation.
- Moves are stopped only while `Pending` or `Panning`. After a cancel, a second button's down, moves and up all propagate normally.

**Concurrent buttons during a gesture (Revision 3.2, PAN-DESIGN-01).** *Claiming* and *cancelling* are separate:
- **Claiming stays strip-local.** A new gesture starts only when the claim gate (*GPUI adaptation*, Revision 3.3) finds the press over the strip's visible input region. That gate uses the sentinel hitbox, not the hover-gated root hook.
- **Cancellation is window-wide.** A window-wide capture `MouseDownEvent` listener, registered with the same `window.on_mouse_event` mechanism as the move/up listeners, observes **every** down in the window. It stops propagation only for a press it claims.
- A down of any **other** button during `Pending` or `Panning`, inside or outside the strip, first cancels the motion (*Cancel*: `Pending` → no replay; `Panning` → `Settle`) and then propagates normally. The gesture is then `Idle`, so the window-wide move listener stops nothing, and the second button's moves reach their target (for example a sibling control's drag outside the strip).
- `owned_up` is kept, so the trigger's later up is still consumed whichever button is released first.
- **Single decision point.** Claiming and cancel observation both happen in that one listener, so every down is evaluated exactly once. `gesture::observe_down(state, button, over_strip)` guarantees one cancel and one `Settle` per gesture.
- A window-wide down of the **owned** button is the "new down of the same button" recovery that clears `owned_up`.
- *Trigger first, trigger released first*: Right down (claimed) → pan → Left down (cancel and settle, Left propagates) → Right up (consumed by `owned_up`) → Left up (propagates). A GPUI click control under the pointer sees only the Left down/up pair. Its pending-click bookkeeping (`div.rs:3192–3229` consumes the pending down on *any* up) never sees the Right up.
- *Trigger first, other released first*: Right down → pan → Left down (cancel) → Left up (propagates) → Right up (consumed).
- *Trigger first, second down outside the strip* (both release orders): Right claimed in the strip → pan → pointer moves over a sibling control outside the strip → Left down there. Only the window-wide listener sees it: it cancels (one `Settle`) and Left propagates. The Left drag moves are not stopped, so the sibling gets its full drag. Then Right up and Left up in either order: Right up consumed, Left up propagates.
- *Child first* (unchanged): Left held by a child drag → Right press → `Pass` by eligibility rule 1. Nothing is claimed.

So the strip never holds a move stream or a release that a child drag needs. It only ever consumes the up of a down it already consumed.

**Event ownership (one rule for every eligible trigger press: claim at press, replay a valid click).** This applies to triggers with or without modifiers, including host-configured plain Left or Middle. The deviation from the intake wording "below the threshold nothing is claimed" is user-qa **Q2, resolved: Option A** (authorized amendment, 2026-11-30).

| Phase | Strip action | What panes receive |
| --- | --- | --- |
| Press matching a trigger | The gesture enters `Pending`, the original `MouseDownEvent` is stored, and the press is stopped in the capture phase | nothing |
| Any move while `Pending` (including the move that crosses the threshold) or `Panning` | Updates the gesture; stopped in the capture phase | nothing |
| Release of the trigger button while `Pending` (below the threshold: a click) | Stops the real up, then replays the click (below) | the original down, then the up, in order: a complete click |
| Release while `Panning` | Release outcome (below); stopped in the capture phase | nothing (no down, no up, no click) |
| Cancel | See *Cancel* | nothing, except that a `Pending` cancel replays nothing |

- **Click replay** (source-backed in gpui-pre 0.3.14): the strip calls `window.defer(cx, …)` (`window.rs:2975`), which runs after the current dispatch has returned and restored its mouse listeners. The deferred closure:
  1. sets the view flag `replaying = true`;
  2. calls `window.dispatch_event(PlatformInput::MouseDown(stored_down), cx)` and then `window.dispatch_event(PlatformInput::MouseUp(real_up), cx)` (`Window::dispatch_event` is `pub`, `window.rs:6110`);
  3. clears `replaying`.

  While `replaying` is set, the strip's own listeners do no gesture work and do not stop propagation. Everything else runs as for a real click: hit-testing, `left_down` bookkeeping, header `on_click`, Overview click-to-exit, and the panes' down/up/click handlers. `dispatch_event` sets `mouse_position` from each event's `position`, so the down hit-tests at the press point and the up at the release point. `click_count` and `first_mouse` come from the original event, so double-clicks keep working. The release is at most `pan_threshold` away from the press.
- **Replay validity** (prevents retargeting; pure helper `gesture::click_still_valid(snapshot_at_press, snapshot_at_release)`). At press the view records a placement snapshot:
  - the mode (Normal, or Overview with `zoom_pct`);
  - the visual camera (`camera.position` in Normal, `overview_pos` in Overview);
  - the viewport size;
  - `origin` (Revision 3.2, PAN-DESIGN-05): the strip's measured window-space origin, the measuring canvas's `bounds.origin` (`view.rs:620–629`). A parent layout can translate the strip without changing its size, camera or `PaneId`s;
  - `layout_epoch`, a view counter that is incremented by every `dispatch` that emits any `StripEvent`, and by every pane-bounds transition start.

  - `target`: the `PaneId` whose **rendered** rect contains the press position. It is computed by `gesture::pane_at(pos, rendered_rects)`. `rendered_rects` are the window-space pane rects the view actually placed in the last frame, including the interpolated rects of a running pane-bounds transition (`view.rs:513–536`) and the fractional camera offset.
  - `animating`: whether a pane-bounds transition (`transition_start.is_some()`) or an unsettled spring/glide was active at press.

  On every frame while `Pending`, the view ORs into a sticky `placement_moved` flag: any active pane-bounds transition, any unsettled spring, any glide, any `layout_epoch` change, or any measured `origin` that differs from the snapshot. The flag stays set even if the origin returns to its press value before release.

  The click is replayed only if **all** of the following hold at release:
  1. the mode, viewport, `origin` and `layout_epoch` equal the snapshot;
  2. `animating` was false at press **and** `placement_moved` is false;
  3. the visual camera is unchanged. Because nothing animated and nothing was dispatched, this is an exact equality, not a tolerance;
  4. **target identity**: `pane_at(press_pos, rendered_rects_at_release) == target`, and `pane_at(release_pos, rendered_rects_at_release) == target`. Both replayed events (down at `press_pos`, up at `release_pos`) therefore hit-test the same pane the press was over. GPUI hit-tests the latest rendered frame (`window.rs:6457–6458`), and rule 2 guarantees that frame equals the identity frame.

  Otherwise the click is **dropped**: no replay, and the gesture goes to `Idle`. Pane identity, not a distance tolerance, decides the target. Rule 3 removes subpixel boundary ambiguity, because any camera motion voids the click.

  The cost: a short click on a trigger button that is pressed or held while the strip is animating (a pane transition, a camera spring or a glide) is dropped. Plain Left clicks are unaffected, because plain Left is not a default trigger.

  An invalidated `Pending` gesture is still `Pending`. If the pointer then crosses the threshold it becomes a normal pan, rebased at the crossing; only its click is void. Example (pane-content case, which goes through replay): Normal, vw 1200, gap 0, camera 0, two 600 px columns, A focused. `CycleWidthPreset` starts A's width transition from 600 to 400. Alt+Left down at x=500 below the header at 10% progress, then release without moving at 60%. `animating` is true at press and `placement_moved` is true, so the click is dropped, even though mode, viewport, camera and epoch are equal and the A/B boundary moves from 545.8 to 412.8 across the pointer.
- **Consequence (user-qa Q2, resolved: Option A)**: for a trigger button, a pane sees the press at release time instead of at press time. This applies, for example, to the right-click context menu and to an Alt+Left click. A plain Left press is never delayed under the defaults, because plain Left is not a default trigger. Panes never see any part of a gesture that became a pan, so no editor selection, canvas stroke or pan, lasso, catalog drag or stale per-button state can result.
- **Header and divider drags** are never displaced (eligibility rule 2). A host-configured plain Left trigger turns plain-Left drags over **pane content** into strip pans, while headers and dividers keep their own behaviour. That is the documented trade-off of that configuration (README). It is not a default.
**State machine** (`gesture::DragPan`, pure). Times are `f32` seconds supplied by the caller. Pointer positions are window logical px. Cameras are `f32` logical px.
- States:
  - `Idle`;
  - `Pending { trigger, press_pos }`;
  - `Panning { trigger, scale, max, anchor_x, anchor_cam, samples }`;
  - `Gliding(Glide)`.
- `press(button, mods, pos, eligible: bool, snapshot)`: `Idle` → `Pending` when the press is eligible and matches a trigger, and returns `Claim`. Otherwise it returns `Pass`. A press of a non-trigger button while `Pending`/`Panning` returns the cancel outcome followed by `Pass`. A press while `Gliding` is handled by the view first (*Interruptions* 4).
- `move_to(pos, t, cam_now, scale, max)`: in `Pending`, once `|pos − press_pos| ≥ pan_threshold` (Euclidean), it becomes `Panning`.
  - The anchor is **rebased at the crossing**, not captured at press: `anchor_x = press_pos.x`, and `anchor_cam` = the *current* visual camera of the *current* mode (`cam_now`, `scale`, `max` supplied by the view at that moment). Any camera, spring or mode change while `Pending` therefore cannot leave a stale start.
  - The threshold distance is not lost: the first `SetVisual` already includes `press_pos.x − pos.x`.
- `release(button, pos, t, cam_now, scale, max, click_valid)` (Revision 3.1, PAN-DESIGN-03): `pos` is the **real** `MouseUpEvent` position. The macOS up carries its own position, independent of the last move (`gpui-pre-macos` `events.rs:180–200`). A release of a non-trigger button returns `Pass`. For the trigger button the order is:
  1. *Cancellation conditions first*: an up outside the strip's bounds (up-out) cancels (see *Cancel*). From `Pending` that means `Idle` with no replay, whatever the distance.
  2. *From `Pending`, with the same threshold predicate as `move_to`* (Euclidean `|pos − press_pos| ≥ pan_threshold`):
     - **below** the threshold: `ReplayClick` when `click_valid` (`click_still_valid`), otherwise `DropClick`. Becomes `Idle` either way;
     - **at or above** the threshold: never a click. The release is a crossing: the anchor is rebased exactly as in `move_to` (`anchor_x = press_pos.x`, `anchor_cam = cam_now`), the camera is set to `clamp(anchor_cam + (press_pos.x − pos.x)·s, 0, max)` (emitted as `SetVisual`), and the configured release outcome below applies. There is no movement history (a `Pending` gesture records no samples), so the velocity rules give `v = 0`, and therefore `Free` → `Settle(cam)` (one `SetCameraX(round(cam))`), `SnapToColumn` → `CommitSnap(snap_target(cam))`, and Overview → `Settle(cam)` with no commit.
  3. *From `Panning`* (Revision 3.2): `v` is first estimated from the **movement history only**, meaning the samples recorded by `move_to`, checked against the up time `t` with the pause rule. The up is **never** appended as a sample. Then the up position sets the final camera (`SetVisual(clamp(anchor_cam + (anchor_x − pos.x)·s, 0, max))`), and the release outcome uses that camera as the start position with the history velocity `v`. So a stationary up after a hold longer than 50 ms has `v = 0` and settles where it is.
  4. *From `Idle`* (cancelled earlier; only reached through `owned_up`): `None`.
- `cancel()`: becomes `Idle` and returns the cancel outcome.
- Outcomes: `Pass`, `Claim`, `SetVisual(f32)`, `ReplayClick`, `StartGlide`, `CommitSnap(usize)` (SnapToColumn release only), `Settle(f32)` (commit the given position as is) and `None`.

**1:1 natural mapping**: while `Panning`, `cam = clamp(anchor_cam + (anchor_x − x) · s, 0, max)`. Positions stay `f32` and are never rounded during the drag.
- Normal: `s = 1` and `max = strip_width − vw`.
- Overview: `s = 100 / zoom_pct` and `max = strip_width − E` (the same bound as `clamp_overview_cam`).
- Dragging left increases the camera, so content moves left and columns to the right come into view. This holds regardless of the OS setting and `wheel_direction`.
- The camera is computed from the anchor, not by accumulating deltas, so N small moves give exactly the same camera as one move of the summed distance.
- When the raw value clamps, the anchor is reset to `(x, clamped)`, so reversing at an end responds immediately. There is no rubber-band.
- Only the horizontal component pans.
- Normal: `SetVisual(x)` calls `camera.set_position(x)` (no spring lag). Overview: it sets `overview_pos = x`. No reducer command is dispatched per move.

**Fractional display placement** (required so that 1:1 tracking is visible):
- *Normal*: one per-frame offset `off = camera.position` (f32, **unrounded**) is subtracted from every column's `col_left`. The same `off` is used for pane rects, dividers and headers. This replaces the three `self.camera.position.round()` uses in `view.rs` (pane rect, divider, header). Culling and tiers keep using the integer `cam = round(camera.position)` (§6.2), so tier semantics do not change.
- *Overview* (Revision 3.1, PAN-DESIGN-02): the view keeps `overview_pos: f32` as the authoritative Overview camera. The integer `overview_cam = floor(overview_pos)` is what `overview_geometry`, `clamp_overview_cam`, culling and tiers receive, so `overview.rs` is unchanged.
  - **Camera-independent layout basis.** `overview_geometry` returns camera-relative display x, `(col_left − overview_cam)·z` (`overview.rs:18–27`). Today `view.rs:332–373` stores those values in `rects`/`bounds` and uses them as transition endpoints. Under Revision 3.1, the Overview `rects` are built in a camera-independent basis, `basis_x = g.columns[i].0 + overview_cam·z` (= `col_left·z`), via the helper `gesture::overview_basis_x(geom_x, overview_cam, zoom_pct)`. The Normal `rects` are already camera-independent (strip coordinates). `bounds`, `transitions` and `interpolate_rect` therefore always operate in the camera-independent basis of the current mode, and both endpoints of every transition share it.
  - **Full camera displacement applied once, after interpolation.** At placement, after `interpolate_rect` (or the current rect), `display_x = basis_x − overview_pos·z` via `gesture::overview_display_x(basis_x, overview_pos, zoom_pct)`. This is the full camera displacement, integer and fractional parts together. The same function is used for pane rects, dividers and headers, and for the window-space `rendered_rects` used by `pane_at`/`hits_chrome` (replay hit-testing and eligibility). Normal is the same pattern with `normal_display_x(basis_x, camera.position) = basis_x − camera.position`.
  - Culling with the floor can only differ by < 1 logical px at the right edge, which the overscan tier already covers.
  - Wheel pans set `overview_pos` to their integer result (unchanged behaviour).
  - Entering Overview sets `overview_pos = initial_overview_cam(..)`.
  - Exit-overview's spring start becomes `exit_spring_start(floor, vw, E) + frac(overview_pos)`.
  - **Cache boundary at mode changes (Revision 3.2, PAN-DESIGN-02).** The reducer emits `ModeChanged` separately from `LayoutChanged` (`emaki-core/src/strip.rs:270–284`), and `view.rs:161–182` sets `layout_changed` only for the latter, so an in-flight transition survives a mode switch. The view therefore stores `basis_mode` (`Normal` or `Overview { zoom_pct }`) alongside `bounds` and `transitions`. At the start of `render`, before any rect is built, interpolated or placed, a `basis_mode` that differs from the current mode causes every cached rect to be **converted** to the incoming basis, with `gesture::convert_basis(rect, from, to)`:
    - this applies to every `bounds` entry and to both endpoints of every running transition;
    - Normal → Overview(z): `x·z`, `w·z`;
    - Overview(z) → Normal: `x/z`, `w/z`;
    - `y` and `h` are unchanged, because stack heights use the same `self.height` in both modes (`view.rs:353`).

    Then `basis_mode` is updated. The transition keeps its start time and progress, so within-mode behaviour is unchanged. The placement transform only ever receives rects in the incoming basis, so panes, dividers, headers and the replay `rendered_rects` stay coherent across the switch.
  - Both bases are linear in `col_left` (Normal `col_left`, Overview `col_left·z`), so the conversion is exact.
- Pure helpers `gesture::normal_display_x(basis_x: f32, camera_pos: f32) -> f32`, `gesture::overview_basis_x(geom_x: f32, overview_cam: u64, zoom_pct: u32) -> f32` and `gesture::overview_display_x(basis_x: f32, overview_pos: f32, zoom_pct: u32) -> f32` are the only placement path used by the view.
- **Production-geometry regression** (display-free, test 11):
  - *Normal*: four successive 0.25 px leftward pointer moves from camera 104 give display x values that each decrease by exactly 0.25.
  - *Overview at 45%, static*: it starts from `overview_pos = 104` and combines `overview_geometry(state, 1200, 45, floor(pos))`, `overview_basis_x` and `overview_display_x`. Four successive 0.25 display-px moves (0.25/0.45 logical each) each move the column's display x by 0.25 (±1e-4), including across the integer boundary of `overview_pos`.
  - *Overview at 45%, interpolated*: a pane transition whose endpoints are built at `overview_cam = 104` is held at a fixed progress, and the same four moves are applied across the 104 → 105 boundary through the production path (`overview_basis_x` → `interpolate_rect` → `overview_display_x`). Each step moves the pane by 0.25 (±1e-4). The reviewer's case is camera 104 → 105 at a fixed progress with interpolated display x 436.95, which must become 436.50 (a 0.45 shift).
  - *Mode switch during a live transition, both directions at nonzero camera*:
    - setup: vw 1200, Normal camera 1000, a transition with cached Normal basis x 1100, then switch to 45% Overview before 180 ms (`overview_pos = 267`);
    - Normal → Overview: the converted basis is 495, and the pane displays at `495 − 267·0.45 = 374.85`. That is the same as the column chrome for the same strip point, `(1100 − 267)·0.45`, so the reviewer's 120.15 px offset is absent;
    - Overview → Normal: basis 495 at zoom 45 converts back to 1100 and, with camera 1000, displays at 100;
    - in both directions, at progress 1 the pane x equals its header x;
    - the same-mode 436.95 → 436.50 case and the existing Overview exit regression still pass.
  - Tier results for the same frames equal the existing integer-camera tiers.

**Velocity estimate**: `Panning` keeps the **move** samples `(t, cam)` from the last 100 ms (a ring of at most 16). Only `move_to` (including the crossing move) appends samples; `release` never does. At release, `v = (cam_last − cam_oldest)/(t_last − t_oldest)` logical px/s, computed before the up position is applied.
- `v = 0` when there are fewer than 2 samples, the span is 0, or the newest **move** sample is more than 50 ms older than the up time `t`.
- Example: samples `(0 ms, 200)` and `(20 ms, 220)`, then a stationary up at 80 ms. The newest move is 60 ms old, so `v = 0` and the gesture settles once at 220 with no glide. Appending the up first would wrongly give 250 px/s and a rest at 282.5.
- `|v| ≤ 8000`, and `|v| < 50` is treated as 0.

**Momentum glide** (`gesture::Glide { pos, vel, min, max }`, `k = GLIDE_DECAY = 4.0 s⁻¹`):
- `projected_rest() = clamp(pos + vel/k, min, max)`. The exact exponential step keeps this invariant until a bound is hit.
- `step(dt)`, with `dt = min(frame_dt, 1/30)`:
  - `pos += vel·(1 − e^{−k·dt})/k`, then `vel *= e^{−k·dt}`;
  - if `pos` leaves `[min, max]` it is clamped and `vel = 0`.
- **Settlement (distance-based)**: the glide is at rest when `vel == 0` or the remaining travel `|vel|/k < 0.25` px (that is, `|vel| < 1 px/s`). At rest it performs one **terminal advance** `pos = projected_rest()` (≤ 0.25 px, same direction, so the path stays monotone) and returns `Settle(pos)`.
- The pre-rounding position therefore equals `projected_rest()` at release up to float error, which is well within the 0.5 px tolerance. The reviewer's example, `x = 200, v = 100, k = 4` at 60 Hz, settles at 225.0 and commits `SetCameraX(225)`.
- **Single commit point**: `Settle(pos)` is the only place a Free release reaches the reducer, as `SetCameraX(round(pos))`, exactly once. `v = 0` at release returns `Settle(release_pos)` immediately. A bound hit settles at the bound.

**Release outcome**:
- *Normal, `Free`* (default): `StartGlide`. Frames step the glide and call `camera.set_position(glide.pos)`, and `Settle` commits once (above). Nothing is snapped.
- *Normal, `SnapToColumn`* (host opt-in): no glide. It returns `CommitSnap(tiers::snap_target(state, vw, projected_rest))`, where the projected rest comes from the release position and `v`. The view dispatches `FocusColumn(i)`, and the existing spring animates to its recentered camera. **This is the only path that snaps or changes focus.**
- *Overview*: `StartGlide` over `[0, strip_width − E]` on `overview_pos`. `Settle` commits nothing, because the Overview camera is presentation-only. `pan_release` does not apply.

**Cancel** (deterministic, never snaps, never changes focus): it is triggered by any of:
- a release of the trigger button outside the strip's bounds (up-out; the window-wide listener sees it);
- a move with `pressed_button == None` (a missed release; with two buttons held GPUI reports only one `pressed_button`, so a different button is not treated as a missed release);
- **the window-deactivation edge** (Revision 3.1, PAN-DESIGN-04). The view retains `activation_sub: Option<Subscription>` for its lifetime, created through `cx.observe_window_activation(window, …)` (`gpui-pre 0.3.14 app/context.rs:409–422`). Because `CarouselStripView::new(config, cx)` has no `Window` and must stay source-compatible, the subscription is created once on the first `render` (when `activation_sub.is_none()`). No gesture can exist before the first render. The callback runs synchronously when the active flag changes, before any redraw (`window.rs:2227–2241`). When `!window.is_window_active()`, it calls `DragPan::deactivate()`, which is identical to `cancel()`, applies the outcome, and clears `buttons_down`. It does **not** clear `owned_up`. An inactive→active pair with no frame or gesture event in between therefore still cancels the gesture, and the later trigger up is consumed through `owned_up` with no replay. Polling `is_window_active()` is not used.

Outcomes:
- From `Pending`: `Idle`. Nothing is replayed (the press never became a click) and nothing is committed.
- From `Panning`: stop without momentum and return `Settle(cam)`. Normal → `SetCameraX(round(cam))` regardless of `pan_release`. Overview → nothing.
- From `Gliding`: `Settle(glide.pos)`, with the same commit rule.

**Interruptions** (one camera owner at a time, no double commit):
1. *Outstanding wheel commit at press*: if the wheel path has a scheduled 150 ms commit (Normal), a trigger press first **flushes** it. The view bumps `wheel_serial`, which invalidates the timer, and calls the existing `commit_scroll` with the wheel `SnapMode` unchanged. Only then does it enter `Pending`. The timer can therefore never fire during `Pending` or `Panning`. Any spring motion that the flush starts is absorbed by the rebase at threshold crossing.
2. *Wheel during `Pending` or `Panning`*: ignored.
3. *Wheel during `Gliding`*: only a wheel event that qualifies under §6.4 (it passes `wheel_axis`, or any event in Overview) transfers ownership. The glide is dropped **without** commit, and the existing wheel path continues from the current position: it pans, schedules its own 150 ms or `TouchPhase::Ended` commit, and commits through `commit_scroll`. A non-qualifying wheel event leaves the glide running.
4. *Mouse-down over the strip during `Gliding`* (trigger or not): first `Settle(glide.pos)` (Normal `SetCameraX`, Overview none), then process the press normally.
5. *External `dispatch`* (keys, header click, pinch, `add_pane`/`remove_pane`, viewport recenter) while `Panning` or `Gliding`: it first ends the gesture with its cancel or settle commit, then applies the command. A `Pending` gesture is **not** ended by a dispatch. The rebase at threshold crossing handles any camera or mode change for a pan, and the replay-validity snapshot voids the click (the dispatch bumps `layout_epoch` or changes the mode). If the mode flipped while `Pending`, a later pan simply starts in the new mode.
6. *Mode change* (pinch or key `ToggleOverview`) is an external dispatch, so case 5 applies: it ends a `Panning` or `Gliding` gesture in the old mode before the mode flips.

**GPUI adaptation** (`view.rs` only forwards events and applies outcomes; it must stay under 1000 lines):
- *Press: the claim gate* (Revision 3.3, PAN-DESIGN-06). The root's `capture_any_mouse_down` cannot be the claim point. It is hover-gated (`div.rs:146–154`), and a hosted descendant with `.occlude()` (`HitboxBehavior::BlockMouse`) stops the hit test before it reaches the root (`window.rs:1181–1202`), so a press over occluding pane content would never be claimed. Instead:
  1. **Sentinel hitbox (prepaint-order gate; Revision 3.4, PAN-DESIGN-06).** GPUI inserts hitboxes only during **prepaint**: `Window::insert_hitbox` asserts the prepaint phase (`window.rs:5784–5803` → `:287–292`) and panics in debug builds if called during paint. Mouse listeners are registered during **paint**. The two orders are separate, and the gate uses each one in its own phase:
     - *Insertion*: a canvas placed as the **last** child of the strip root, absolutely positioned over the strip's full bounds, calls `window.insert_hitbox(bounds, HitboxBehavior::Normal)` in its **prepaint** closure (`canvas(prepaint, paint)`). Here `bounds` is the canvas's measured strip bounds, and `insert_hitbox` records the active content mask (clip) in `Hitbox::content_mask`. The prepaint closure returns the `Hitbox` as prepaint state. Its paint closure only stores that state into a shared `Rc<RefCell<Option<Hitbox>>>` held by the view (`sentinel`, replaced every frame), and inserts and registers nothing.
     - *Order*: prepaint runs children in order, so the sentinel's hitbox is inserted after every pane, divider and header hitbox. Deferred and foreground elements (popovers, overlays) are prepainted **after** the main tree, and the frame's hit test is computed before Paint starts (`window.rs:4124–4159`), so their hitboxes come after the sentinel's. A host overlay laid out after the strip is also prepainted after it. The rendered hit test walks hitboxes in reverse insertion order (`window.rs:1181–1202`).
     - Inserted after every pane, divider and header, it is above all strip-owned content in the hit-test order.
     - Being `Normal`, it blocks nothing, so pane hover, cursors, clicks and scrolling are unchanged.
     - A blocking hitbox inserted **after** the strip (an unrelated foreground overlay, popover or modal) ends the hit test before the sentinel, so the sentinel is not hovered there.
     - Hence `sentinel.is_hovered_at(e.position, window)` (pub, `window.rs:881–888`; it uses `rendered_frame.hit_test` and ignores input modality) is true **iff** the press lands on the strip's visible, unclipped input region and no foreground blocker covers it. Hosted occluders do not affect it, because their hitboxes are inserted before the sentinel.
  2. **Claim listener registered before every pane (paint phase).** The zero-size **first**-child canvas (the one that already registers the window-wide move/up listeners) registers, in its **paint** closure, a window-wide capture `MouseDownEvent` listener with `window.on_mouse_event`, which is not hover-gated. Children paint in order and capture runs in registration order (`window.rs:6470–6478`), so this listener runs before any pane listener, including occluding ones. It holds a clone of the shared `sentinel` cell, and inserts no hitbox. Input is dispatched only after a frame completes and becomes the rendered frame, so at dispatch the cell holds the sentinel of exactly the frame whose hit test `is_hovered_at` uses. A `None` cell (no frame rendered yet) means no claim.
  3. **Decision** (pure helper `gesture::claim_gate(over_strip, on_chrome, eligible, matched) -> bool`, where `over_strip = sentinel.is_hovered_at(pos)` and `on_chrome = hits_chrome(pos, rects)`): claim iff `over_strip && !on_chrome && eligible && matched`. Strip chrome keeps precedence through `hits_chrome`, because the strip paints chrome above its own panes. Unrelated overlays keep precedence through the sentinel's paint order, not through a raw rectangle test.
  4. On `Claim` the listener calls `cx.stop_propagation()`, so no pane listener, occluding or not, sees the down.
  5. When the press is not claimed, the same listener performs the window-wide observation below (`observe_down`). There is therefore one down listener and one decision per press, and the idempotence question from Revision 3.2 no longer arises.

  The root `capture_any_mouse_down` keeps only its existing `left_down` bookkeeping (lasso suppression, §6.4). It runs before the claim listener, because the root registers before its children. When the claim listener claims a Left press it resets `left_down = false`, so "a claimed press does not set `left_down`" still holds. The replayed click sets `left_down` as before. *Interruptions* 4 ("mouse-down over the strip during `Gliding`") uses the same `over_strip` test.
- *Moves and releases*: div has no capture-phase move API (`div.rs:303` is bubble-only). The strip adds a zero-size `canvas` as its **first** child. Its paint closure registers window-wide `window.on_mouse_event::<MouseMoveEvent>` and `::<MouseUpEvent>` listeners holding a `WeakEntity`. In the capture phase, and never while `replaying`:
  - while `Pending` or `Panning`, moves update the gesture and are stopped;
  - an up is stopped **iff** `owned_up == Some(button)`, in any gesture state (see *Release ownership*). The up routing is a pure helper, `gesture::UpOwnership { owned: Option<PanButton> }`, with `claim(button)`, `on_down(button)` (a new down of the owned button clears it), `on_move(pressed_none)` and `on_up(button) -> bool` (stop). The view only applies its answer.

  The window-wide capture `MouseDownEvent` listener (the claim listener above; Revision 3.2/3.3, PAN-DESIGN-01) handles every down in the window in this order:
  1. it adds the button to `buttons_down`;
  2. it calls `UpOwnership::on_down(button)`, which clears stale ownership of the same button (recovery);
  3. it evaluates the claim gate;
  4. on `Claim` it calls `UpOwnership::claim(button)` and stops propagation;
  5. otherwise it calls `gesture::observe_down(state, button, over_strip)`, which cancels a `Pending`/`Panning` gesture on a non-trigger down, inside or outside the strip, and never stops propagation.

  Because recovery (step 2) runs before the claim (step 4), a fresh claim is never cleared by its own down.

  Every up, stopped or not, updates `buttons_down`. Because the first-child listeners stop claimed events in capture before any pane listener, panes' capture-phase click bookkeeping (`div.rs:3192–3213`) never sees a claimed down or up, so no stale pending click state is created.
- Animation frames are requested while `Gliding`, alongside the existing spring and transition conditions.

**Required pure tests** (`gesture.rs`, plus the `wheel_delta` table in `input.rs`; `#[cfg(test)]`, no display):
1. *Natural direction sign*: a leftward drag increases the camera, and a rightward drag decreases it.
2. *Threshold*:
   - a move of `threshold − ε` then a release returns `ReplayClick` and `Idle` with no commit;
   - a move `≥ threshold` enters `Panning` with the camera offset by the full press-to-pointer distance;
   - *release-only displacement* (PAN-DESIGN-03), with no crossing move before the up:
     - an up at `threshold − ε` → `ReplayClick`;
     - an up **exactly at** `threshold` → no replay, `Settle(cam)` with `cam` offset by the full distance (Free), or `CommitSnap` (SnapToColumn);
     - an up above `threshold` → the same as exactly at it;
   - the reviewer's case (Revision 3.2 correction): Normal, camera 200 with room to pan both ways. Down (100,100), move (102,100) (still `Pending`), up (110,100) at threshold 4. Result: no `ReplayClick`, camera `200 + (100 − 110) = 190` (a rightward drag decreases the camera), and `Settle(190)` → `SetCameraX(190)` under Free;
   - an up-out at any distance from `Pending` → `Idle` with no replay.
3. *Trigger matching*:
   - the defaults match plain Right and Alt+Left;
   - they reject plain Left, Cmd+Right and Alt+Shift+Left;
   - an empty list never matches (`Pass`);
   - a configured plain Middle or plain Left claims at press, and a sub-threshold release replays the click.
4. *Clamp at both ends*, with immediate reversal after a clamp.
5. *1:1 continuous tracking*: N small moves equal one move of the summed distance exactly, and the camera is not at a column edge.
6. *Free glide*:
   - monotone travel;
   - pre-rounding settle within 0.5 px of the projected rest at release (the example `200/100/4` settles at 225 and commits 225);
   - exactly one `Settle`;
   - `v = 0` settles at the release position;
   - a bound hit settles at the bound.
7. *SnapToColumn release*: `CommitSnap(i)`, with `i` the column nearest the projected rest. For a fast flick it differs from the column nearest the release position.
8. *Overview pan*: scale `100/zoom_pct`, clamp at `strip_width − E`, and the glide settles with no commit.
9. *Cancel on up-out*:
   - `Pending` → `Idle` with no replay and no commit;
   - `Panning` with `SnapToColumn` configured → `Settle(cam)`, never `CommitSnap` (no snap, no focus change). With the reviewer's case (vw 600, `Fixed(600)` columns, cam 250) the commit is `SetCameraX(250)`;
   - `Gliding` → `Settle(pos)`.
10. *Velocity*: a pause (> 50 ms) gives 0; the cap and the minimum are applied. Release (PAN-DESIGN-03):
    - *stationary up after a 60 ms pause*: move samples `(0 ms, 200)` and `(20 ms, 220)`, then the up at 80 ms at the same position → `v = 0`, exactly one `Settle(220)`, no `StartGlide`;
    - *moving release still glides*: move samples at 0, 10 and 20 ms with the camera rising 10 px per sample, then the up at 25 ms → `v` comes from the move history (1000 px/s), the glide starts from the camera given by the up position, and `release` appends no sample.
11. *Fractional placement*: the Normal, Overview 45% static and Overview 45% interpolated-transition regressions above, through `normal_display_x`, `overview_geometry`, `overview_basis_x`, `interpolate_rect` and `overview_display_x`. This includes 436.95 → 436.50 across camera 104 → 105 at a fixed progress.
12. *Eligibility and concurrent buttons*:
    - a Right trigger press while Left is in `buttons_down` → `Pass`;
    - a press inside a header or divider rect with plain Left configured → `Pass`;
    - during `Pending`/`Panning`, a non-trigger release → `Pass` and a non-trigger press → cancel then `Pass`;
    - both release orders of Left-held + Right leave `buttons_down` empty and no gesture active (child first);
    - *trigger first* (PAN-DESIGN-01, through `DragPan` + `UpOwnership`): Right claimed → pan → Left down (cancel, `Settle` once, Left `Pass`):
      - Right up then Left up → Right up stopped, Left up not stopped;
      - Left up then Right up → Left up not stopped, Right up stopped;
      - in both orders there is exactly one `Settle`, no `ReplayClick` and no `StartGlide`, and `owned` ends `None`;
    - *trigger first, second down outside the strip* (PAN-DESIGN-01, Revision 3.2, through `gesture::observe_down(state, Left, over_strip = false)`): Right claimed → `Panning` → Left down outside the strip → cancel, exactly one `Settle`, Left not stopped. Subsequent Left drag moves are not stopped (the gesture is `Idle`). Then both release orders: Right up stopped, Left up not stopped;
    - an in-strip second down yields exactly one cancel and one `Settle`;
    - *claim gate* (PAN-DESIGN-06, `gesture::claim_gate`, decision table): `over_strip ∧ ¬on_chrome ∧ eligible ∧ matched` → claim. Each single false input → no claim, specifically:
      - `over_strip = false`, which stands for a foreground overlay or a press outside the strip;
      - `on_chrome = true` for a header or divider;
      - not eligible;
      - no trigger matched.
      Ordering: in the down-listener sequence, a claim right after `on_down` leaves `owned` set.
    - `UpOwnership` recovery: a move with `pressed_button == None`, or a new down of the owned button, clears `owned`, and a later up of that button is not stopped.
13. *Replay validity*:
    - a stable press/release over one pane → `ReplayClick` with target identity;
    - each of the following → `DropClick`:
      - a mode change;
      - a `layout_epoch` bump;
      - any camera change;
      - `animating` at press;
      - `placement_moved` during `Pending`;
      - `pane_at` differing at release for either the press or the release position;
    - the width-transition example above (boundary 545.8 → 412.8 across x=500) → `DropClick`;
    - an invalidated `Pending` that then crosses the threshold still pans;
    - *host translation* (PAN-DESIGN-05): the viewport size, camera, mode, epoch and `PaneId` under both points are unchanged, but the measured `origin` moves by 20 px during `Pending` → `DropClick`. The same holds when the origin moves and returns to its press value before release (sticky `placement_moved`). A stable origin still gives exactly one `ReplayClick`, and an origin-invalidated `Pending` still crosses into `Panning`.
14. *Rebase at crossing*: `Pending`, then a camera change from 0 to 300 (a simulated wheel-flush spring or a dispatch), then crossing the threshold yields `anchor_cam = 300`. A `Pending` gesture whose mode switched to Overview before crossing uses the Overview scale and bound.
15. *Deactivation edge* (PAN-DESIGN-04):
    - `Pending` on stable content → `deactivate()` → reactivation (no frame and no gesture event in between) → trigger up at the press point. Result: `Idle` and no `ReplayClick`; the up is stopped by `UpOwnership`.
    - `Panning` → `deactivate()` → exactly one `Settle(cam)`, never `CommitSnap`, even with `SnapToColumn`. `Gliding` → `deactivate()` → exactly one `Settle(pos)`. A later up does not produce a second `Settle`.
    - After reactivation, a fresh trigger press is `Claim`ed normally.

`input::wheel_delta` gets a table test for `System` and `Inverted`. The click replay and the capture ordering are GPUI integration behaviour. They are tested by manual demo observation (§7), not by display-free tests.

**Documentation** (`README.md`, GPUI kit section): the four `StripConfig` fields and their defaults (table above); that an empty `pan_triggers` disables drag-pan; direction semantics (drag-pan is always natural, content follows the pointer; the wheel follows `System` or `Inverted`); click delivery on release for trigger buttons and its drop cases (user-qa Q2); and the plain-Left-trigger trade-off. The demo keeps the defaults.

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
- embed fallback cards;
- drag-pan (§6.6) with the default config:
  - Right drag and Alt+Left drag over every pane kind track 1:1 and glide to a free rest;
  - a plain left click reaches the pane immediately;
  - a plain right click and an Alt+Left click reach the pane as a replayed click on release;
  - Alt+Left and Right drags over the editor, canvas, lasso, catalog and reader leave no selection, stroke, lasso or drag state;
  - header click, Overview click-to-exit, header drag-to-reorder and divider drag still work;
  - a drag that ends outside the window, or during window deactivation, stops without snapping;
  - DrawCanvas: start a Left stroke, press and release Right, then release Left (and the reverse order); no strip pan starts and the stroke ends normally;
  - with plain Left configured, header click and drag-to-reorder and divider drag still work;
  - stationary pane-content click during a running transition: two 600 px columns at vw 1200 with A focused. Press `Mod-r` (A goes 600 → 400), then Alt+Left down at x=500 inside pane content (not the header) during the transition, and release without moving after the boundary has crossed x=500. Expected: no down, up or click reaches B or A;
  - *first debug frame* (PAN-DESIGN-06): the debug build produced by `mise run build` renders its first frame with the strip and no GPUI phase assertion (sentinel inserted in prepaint);
  - stationary pane-content click across a mode change: Alt+Left down inside A's content, pinch or `Mod-o` into Overview, release without moving. Expected: no click reaches any pane, and Overview is not exited;
  - a stable Alt+Left and Right short click on idle pane content reaches that pane exactly once;
  - wheel direction follows the macOS natural-scrolling setting.

The demo keeps `StripConfig::default()`. The shipped demo gains **no** probe pane or overlay: `git diff 5dbd45e -- crates/emaki-gpui/src/app.rs` must be empty, because `app.rs:235` already uses `StripConfig::default()`.

**Isolated occlusion verification fixture (Revision 3.4, PAN-DESIGN-06/07; not shipped, never committed).**
- *Why it exists*: no hosted kit part uses `.occlude()` or `block_mouse_except_scroll` (a grep of `crates/` finds none), so occlusion cannot be observed in the shipped demo.
- *Where it lives*: the verifier applies a throwaway local patch in a scratch git worktree, removed afterwards with `mise run worktree-clean <path>`. It is not on `feat/gpui-migration`, it is not part of any plan's write set, and it adds no dependency.
- *What the patch adds* to the demo host in that worktree:
  1. one `Custom` pane, "occlusion probe": a full-size div with `.occlude()` that counts its own Right and Left downs, ups, clicks and drag moves;
  2. a foreground overlay: an `.occlude()` box with its own click counter, laid out after the strip so it is prepainted after it, covering part of the strip.
- *Procedure*: build and run with `mise run build` (debug) in that worktree, then record the observations below in the verification log as observed, or as "not observed" when no native window is available. The fixture is manual; it is not an automated or display-dependent test. Expected:
  - the first debug frame renders without a phase assertion;
  - Right drag and Alt+Left drag over the probe pan the strip 1:1 and glide, and the probe records no down, move or up;
  - a short Right click and a short Alt+Left click on the probe are replayed exactly once each (counter +1);
  - a Right drag and a Right click on the overlay go to the overlay (counter +1), and the strip neither claims nor pans;
  - header click and drag, and divider drag, next to the probe still work.

## 8. Cross-Pane Routing (host-level, demo only)

The strip does not interpret pane events. The demo subscribes to `PageReaderEvent::SelectionExtracted`, inserts `"> " + expanded_text + "\n"` into the `RichEditorPart`, and then dispatches `OpenAdjacent` for the note pane. That insertion needs one additive, compatible method, `RichEditorPart::insert_text(&mut self, text: &str, cx)`. It inserts at the caret through the existing `EditorEngine` edit path and records history like typed text. This is the only routing-related API change. The strip itself gets no routing API.

## 9. Proved vs Tested

| Behaviour | Status |
| --- | --- |
| Geometry, culling soundness, per-op `Wf`, `step_wf`, focused-column visibility after `step` | **Proved** (§2, §4) + **oracle** `strip` |
| Overview exit focus (`ToggleOverview` then `FocusColumn` in Normal geometry) | Covered by Lean `step` + **oracle** fixture + Rust regression |
| Event derivation, spring camera, gesture/snap routing, tier notifications, Overview display geometry, stack splitter weights, pane-bounds transitions | Tested-only (pure helpers) |
| Drag-pan (§6.6): trigger matching, threshold state machine, natural 1:1 mapping, clamp, velocity, momentum glide, release/cancel outcomes; `wheel_delta` direction | Tested-only (`gesture.rs`, `input.rs`). Not Lean-modelled. Its only reducer effects are the existing `SetCameraX`/`FocusColumn`, which are already proved and oracle-covered |
| Rendering, Overview visuals, pinch/trackpad feel, capture-phase claiming against live panes, OS natural-scrolling direction | `mise run build` + manual demo observation |

## 10. Verification

- Inner loop: `mise run check`, `mise run verify:fast` (core strip), `mise run check-gpui`.
- Gate (every wave): `mise run verify`. Final: `mise run verify && mise run formal:verify && mise run build`, plus `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose`. The oracle log must contain `lean_oracle: COMPARED family=strip … mismatches=0` and no `SKIPPED` line. (This is the Revision 2 baseline. For Revision 3 work the gate below replaces it.)
- **Revision 3 (drag-pan) gate**: only the authorized mise tasks are used, each in the foreground from the repository root. Each is run as `<cmd> > <log> 2>&1; echo "exit=$?"`, and both the terminal exit status and the absolute log path are recorded. A run that is truncated or still in progress is not a pass.
  1. `mise run formal:verify` (it builds the Lean oracle binary that the next step consumes);
  2. `EMAKI_REQUIRE_ORACLE=1 NEXTEST_SUCCESS_OUTPUT=immediate mise run verify`. `NEXTEST_SUCCESS_OUTPUT=immediate` overrides `success-output = "never"` in `.config/nextest.toml` for this run only, so passing oracle tests print their records. `.config/nextest.toml` and `mise.toml` are not edited;
  3. `mise run build`.

  Steps 1–3 must each exit 0. The step 2 log must contain a `lean_oracle: COMPARED family=<f> … mismatches=0` line for **every** registered oracle family, including `strip`, and must contain no `SKIPPED` oracle line. Step 2 also serves as the `mise run verify` gate. `mise run test-verbose` is not used, because it is outside the authorized task list. `proofs/` and `emaki-core::strip` are not changed. `view.rs` must stay under 1000 lines.
- V-STRIP-2's wasm32 check is dropped (deferred). `mise run check-wasm` stays available but is not gated.
