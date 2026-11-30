# Design Specification: Niri-Style Horizontal Carousel Strip (`emaki-strip`)

## 1. Purpose & Concept

Provide a **niri-inspired scrollable horizontal tiling carousel (`CarouselStripView`)** inside `emaki`'s GPUI Kit so users can arrange and slide across arbitrary Emaki windows/panes — **Text/Code Editors, Markdown/Rich Document Views, PDF Readers, PDF Photo-Catalog Grids, Scanned Page-Image Viewers, and Drawing Canvases** — along an infinite horizontal strip without ever squishing existing documents to unreadable widths.

### Why Niri-Style Scrollable Tiling for Emaki?
- **No Pane Squishing**: Opening a PDF alongside a Markdown note and a Rust source file appends a new column to the right of the focused column and smoothly slides the camera, preserving readable column widths (`1/3`, `1/2`, `2/3`, `1.0`, or fixed px).
- **Multi-Format Side-by-Side Workflows**:
  - **PDF + Note-Taking**: Keep a PDF Reader or Photo-Catalog on the left column and a Markdown/Rich editor on the right; freehand-lasso a sentence or figure on the PDF and dispatch it to the adjacent note pane.
  - **Citation / Page Jump**: Clicking an embedded PDF reference (`#page=12`) in a Markdown pane opens or focuses the target PDF column immediately to the right.
  - **Vertical Stacking Within a Column**: Just like niri's `consume-window-into-column` / `expel-window-from-column`, related panes (e.g., PDF Catalog on top + PDF Reader below, or Code + Preview) can be stacked inside one column and expelled back onto the strip at any time.
- **Zoomed-Out Overview Mode**: Toggle a niri-style Overview (`20%..100%` zoom) to survey all open text, Markdown, and PDF columns at a glance, drag-reorder columns, and click any column to zoom back in — while scale-invariant `NormRect` highlights remain visible on PDF/image panes.

---

## 2. Formal Specification (`proofs/Emaki/CarouselStrip.lean`)

All layout, camera, and structural invariants are machine-checked in `proofs/Emaki/CarouselStrip.lean` (zero `sorry`/`admit`/`native_decide`/custom `axiom`):

| Invariant / Theorem | Guarantee |
| --- | --- |
| `colWidth_ge_min` | Every column width is always `≥ minColW` (never collapses to 0 px). |
| `colRight_le_colLeft_of_lt`, `colLeft_strict_mono` | Columns along the horizontal strip are strictly ordered and never overlap. |
| `colRight_le_stripWidth` | Every column lies within `[0, stripWidth]`. |
| `targetCameraX_never_visible` | Under `CenterMode.never`, any column fitting inside `viewportW` is fully visible after scrolling. |
| `targetCameraX_never_noop_when_visible` | If the focused column is already fully inside the viewport, `cameraX` does not move (zero jitter). |
| `targetCameraX_always_visible`, `targetCameraX_onOverflow_visible` | Under `always` and `onOverflow`, focused columns fitting inside `viewportW` are guaranteed fully visible. |
| `insertColumnAfter_wf`, `focusStep_wf`, `swapColumns_wf` | Inserting, stepping focus, and reordering columns preserve `StripState.Wf` (no empty columns, valid `activePane` & `focusedCol`). |
| `consumeRightIntoFocused_wf`, `expelActiveFromFocused_wf` | Niri consume/expel column stacking operations preserve `StripState.Wf` and drop emptied neighbor columns cleanly. |
| `visibleColumns_sound` | Every column index returned by viewport culling is in bounds and intersects `[camStart, camEnd)`. |

---

## 3. Architecture & Module Split

To keep `emaki-core` zero-dependency and `wasm32`-ready while optimizing rendering for GPUI:

```
crates/emaki-core/src/strip.rs        # Pure std, zero-dep state machine (1:1 port of CarouselStrip.lean)
  ├── StripState, Column, WidthSpec, CenterMode, StripMode
  ├── col_left / col_right / strip_width / target_camera_x / visible_columns
  └── StripCommand → StripEvent (insert, focus, swap, cycle_width, maximize, consume, expel, overview)

crates/emaki-gpui/src/kit/carousel_strip.rs   # GPUI Kit view (`CarouselStripView`)
  ├── PaneRegistry<AnyView>                   # Maps PaneId → Entity<CodeEditorPart | DocumentViewPart | RichEditorPart | PdfView | DrawCanvasPart | Custom>
  ├── SpringCameraAnimator                    # Critically-damped spring / easing interpolating rendered_camera_x → target_camera_x
  ├── Gesture & Input Controller              # Trackpad 2-finger horizontal swipe (with snap/momentum), keyboard nav, Overview drag-reorder
  └── Virtualized Column Renderer             # Mounts/paints only `visible_columns(cam - overscan, cam + viewport + overscan)`
```

### 3.1 Host-Agnostic Pane Slot Trait (`StripPane`)
`CarouselStripView` does not hardcode concrete document types; any GPUI view implementing `StripPane` (or wrapped in `AnyView` with metadata) can be hosted:
- **Built-in Adapters**:
  - `CodeEditorPart` (`PaneKind::CodeEditor`)
  - `DocumentViewPart` (`PaneKind::DocumentView`)
  - `RichEditorPart` (`PaneKind::RichEditor`)
  - `PdfReaderView` / `PdfCatalogView` (`PaneKind::PdfReader` / `PaneKind::PdfCatalog`)
  - `PageImagesView` (`PaneKind::PageImages`)
  - `DrawCanvasPart` (`PaneKind::DrawCanvas`)
  - Host-defined custom GPUI views (`PaneKind::Custom`)
- **Lifecycle Notifications**:
  - `on_visibility_changed(VisibilityTier)`:
    - `Active` (intersecting viewport): full interactive rendering + high-priority PDF/image rasterization.
    - `Overscan` (adjacent ±1 column): pre-warmed cache, non-focused.
    - `Offscreen`: suspends animations, hints `PageRenderCache` to lower priority / allow LRU eviction (`window.drop_image` when under memory pressure).

### 3.2 Camera Motion, Gestures & Overview Mode
1. **Camera Centering (`CenterMode`)**:
   - `Never` (default): minimal horizontal slide so the focused column enters `[camera_x, camera_x + viewport_w]` with zero movement when already visible.
   - `Always`: centers the focused column in the viewport (ideal for focused reading/writing).
   - `OnOverflow`: minimal scroll normally, centers when jumping to an off-screen column.
2. **Smooth Sliding & Trackpad Gestures**:
   - Discrete actions (`focus_left/right`, `insert_column_after`, `swap_columns`) update `StripState::camera_x` immediately to `target_camera_x` (logical source of truth), while `CarouselStripView` smoothly animates `visual_camera_x` toward `camera_x` via a critically-damped spring (interruptible at any frame).
   - **Horizontal Trackpad / Wheel Swipe**:
     - Free horizontal pan during active scroll gesture (disambiguated from inner pane horizontal scroll: when the hovered pane cannot scroll horizontally further, or when holding the strip modifier / using overview mode, scroll deltas drive `visual_camera_x`).
     - On gesture end, optional momentum + gentle snap to the nearest column boundary (configurable: `Free` vs `SnapToColumn`).
3. **Zoomed-Out Overview Mode (`StripMode::Overview(zoom_pct)`)**:
   - Scales the strip transform (`20%..100%`, default ~`45%`) so 3–6 columns fit simultaneously on screen.
   - Click a column → focuses it and animates back to `StripMode::Normal`.
   - Drag a column header/card → reorders columns via `swap_columns`.
   - PDF/Page-Image panes inside Overview automatically drop to thumbnail/card resolution while keeping `NormRect` highlights crisp (`NormRect.toPx_pos_area`).

### 3.3 Keyboard & Action Ergonomics (Niri-Inspired Defaults, Fully Remappable)
All actions are emitted as `StripCommand` (host apps bind their own keymap):
- `FocusLeft` / `FocusRight` (`Mod+H` / `Mod+L` or `Mod+Left` / `Mod+Right`)
- `FocusPaneUp` / `FocusPaneDown` (navigate vertically stacked panes within a column)
- `MoveColumnLeft` / `MoveColumnRight` (`Mod+Shift+H` / `Mod+Shift+L`)
- `CycleColumnWidth` (`Mod+R`: cycles `[1/3, 1/2, 2/3, 1.0]`)
- `ToggleMaximizeColumn` (`Mod+F`: full viewport width, restoring previous `WidthSpec` on unmaximize)
- `ConsumeRightIntoColumn` / `ExpelActiveFromColumn` (`Mod+,` / `Mod+.`)
- `ToggleOverview` (`Mod+O` or 3-finger / pinch gesture)
- `OpenAdjacent(PaneId, WidthSpec)` (e.g., clicking a PDF link in Markdown opens/focuses the PDF column immediately to the right)

### 3.4 Interaction with Shared Freehand Lasso & Persistence Policy
- **Freehand Lasso Inside Strip Panes**:
  - `LassoOverlay` operates in pane-local viewport coordinates; while a lasso drag is active, strip horizontal swipe/pan is temporarily suppressed so freehand strokes never trigger accidental carousel sliding.
  - Host apps can subscribe to `SelectionExtracted` from any pane and route the extracted sentence/image to another pane on the strip (e.g., appending a quote to a Markdown note pane and sliding it into view).
- **No Forced Persistence in Library**:
  - `StripState` derives `Serialize` / `Deserialize` (behind an optional `serde` feature) as pure data (`columns`, `width`, `center_mode`, `focused_col`, `camera_x`) so hosts can save/restore workspace layouts however they wish, without locking `emaki` into an app-specific session format.
