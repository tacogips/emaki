# diagram-11-gpui-part-input

- **planId**: `diagram-11-gpui-part-input` · **planPath**: `impl-plans/active/diagram-11-gpui-part-input.md` · **Wave** 5 · **dependsOn**: `diagram-09-command-api`, `diagram-10-gpui-render-watcher`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §8.1–§8.3. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Implement the pure headless-testable gesture state machine (`crates/emaki-gpui/src/kit/diagram_canvas/input.rs`) and the composable `DiagramCanvasPart` GPUI entity (`crates/emaki-gpui/src/kit/diagram_canvas/mod.rs`). Every mutating user gesture executes strictly through `DiagramSession::execute` (1 gesture = 1 atomic undo step). Integrates the background 250ms hot-reload polling loop and `cx.stop_propagation()` event ownership so `CarouselStripView` does not hijack pan/zoom/pinch gestures.

## Non-goals
- Do NOT edit `crates/emaki-gpui/src/kit/draw_canvas.rs`, `crates/emaki-gpui/src/kit/mod.rs`, or `crates/emaki-gpui/src/app.rs` (owned by plan 12).
- Do not add any MCP server or network code.
- Tests must NOT require a display.

## File-level changes
1. `crates/emaki-gpui/src/kit/diagram_canvas/input.rs`:
   - `#[derive(Debug, Clone, PartialEq, Eq)] pub enum DiagramTool { Select, Insert(String), ConnectStraight, ConnectOrthogonal }`
   - `pub enum DragKind { Pan { last_screen: (f64, f64) }, Marquee { start_world: (f64, f64), cur_world: (f64, f64) }, Move { start_world: (f64, f64), delta: (f64, f64), ids: Vec<String> }, Resize { id: String, handle: ResizeHandle, orig: Element, cur: Element }, Rotate { id: String, center: (f64, f64), start_angle_deg: f64, orig_rot: f64, cur_rot: f64 }, Adjust { id: String, handle_idx: usize, cur_adj: BTreeMap<String, i64> }, InsertShape { shape_id: String, start_world: (f64, f64), cur_world: (f64, f64) }, Connect { routing: RoutingKind, from_el: Option<(String, String)>, from_pt: (f64, f64), cur_world: (f64, f64), snap_target: Option<(String, String)> } }`
   - `pub struct GestureController`:
     - Pure state machine (zero `gpui::Window` dependency!) owning `tool: DiagramTool`, `selected: BTreeSet<String>`, `drag: Option<DragKind>`, `editing_label: Option<(String, String)>`, `space_held: bool`.
     - Pure transition methods taking `&DiagramSession` (read-only) and returning `Option<DiagramCommand>` (to be dispatched via `session.execute`):
       - `pointer_down(session, screen_pt, viewport, shift, middle_or_space, click_count)` -> starts pan, handle drag (adjust / rotate / resize), move, marquee, insert, connector drag (snapping to nearest port within `12.0 / zoom`), or inline label edit on double-click (`click_count >= 2`).
       - `pointer_move(session, screen_pt, shift)` -> updates transient drag preview (or emits `SetCamera` for pan), snaps rotation to 15° when `shift` held, preserves resize aspect ratio when `shift` held, solves `eval::drag_adjust_handle` live during adjust-handle drag, updates nearest-port snap highlight during connector drag.
       - `pointer_up(session, screen_pt)` -> clears drag and returns ONE atomic `DiagramCommand::ApplyOps` (move, resize, rotate, adjust, insert, or connect) so every gesture is exactly 1 undo step!
       - `wheel(session, screen_pt, dx, dy, ctrl_or_cmd)` -> returns `DiagramCommand::ZoomAt` (when `ctrl_or_cmd`) or `DiagramCommand::SetCamera` (pan).
       - `pinch(session, screen_pt, delta)` -> returns `DiagramCommand::ZoomAt` anchored at `screen_pt`.
       - `flip_selected(session, horizontal: bool)` -> returns `DiagramCommand::ApplyOps` toggling `flip_x` or `flip_y` on selected elements.
       - `delete_selected(session)` -> returns `DiagramCommand::ApplyOps` deleting selected elements/connectors.
       - `commit_label_edit(session)` -> returns `DiagramCommand::ApplyOps` (`UpdateElement` or `UpdateConnector`) and clears `editing_label`.
       - `to_overlay_state(session) -> RenderOverlayState` (builds previews for `render::paint_diagram`).
   - Headless unit tests in `input.rs`: click select + shift multi-select, marquee select, move drag -> single `ApplyOps` + single undo restores position, resize drag, rotate drag (with 15° shift snap), flip H/V, adjust-handle drag -> `ApplyOps` updating `adj`, connector port-to-port drag -> `ApplyOps` `AddConnector`, double-click label edit -> `ApplyOps`, wheel pan & Cmd+wheel/pinch `ZoomAt`, read-only rejection of mutations while still allowing pan/zoom.
2. `crates/emaki-gpui/src/kit/diagram_canvas/mod.rs`:
   - `pub mod input; pub mod render; pub mod watcher;`
   - `#[derive(Debug, Clone)] pub enum DiagramCanvasEvent { Changed, LibrariesReloaded { count: usize }, LibraryError(String) }`
   - `pub struct DiagramCanvasPart`:
     - Holds `session: DiagramSession`, `controller: GestureController`, `watcher: LibraryWatcher`, `editable: bool`, `focus: FocusHandle`, `bounds: Option<Bounds<Pixels>>`, `status_warning: Option<String>`, `_watch_task: Option<gpui::Task<()>>`.
     - Constructors:
       - `pub fn new(doc: DiagramDoc, editable: bool, cx: &mut Context<Self>) -> Self` (loads bundled flowchart library).
       - `pub fn with_library_paths(doc: DiagramDoc, library_paths: Vec<PathBuf>, editable: bool, cx: &mut Context<Self>) -> Self` (loads bundled + external paths and spawns the 250ms `cx.background_executor().timer` hot-reload polling loop via `cx.spawn`).
     - Public API: `session(&self) -> &DiagramSession`, `execute_command(&mut self, cmd: DiagramCommand, cx: &mut Context<Self>) -> Result<CommandResponse, CommandError>`, `execute_json(&mut self, json: &str, cx: &mut Context<Self>) -> Result<String, CommandError>`, `reload_libraries(&mut self, cx: &mut Context<Self>) -> Result<usize, Vec<String>>`, `set_editable(&mut self, editable: bool)`, `set_tool(&mut self, tool: DiagramTool, cx: &mut Context<Self>)`.
     - Implements `EventEmitter<DiagramCanvasEvent>`, `Focusable`, `Render`:
       - Toolbar (`kit::widgets`): Select, dynamic shape insert buttons populated from `session.catalog().list(None, None)`, Straight Connector, Orthogonal Connector, Flip H, Flip V, Undo, Redo, Zoom `-`, Zoom `+`, Fit, plus non-blocking status warning badge if hot reload reported an error or stale port.
       - Interactive canvas `div()` wiring `on_mouse_down`, `on_mouse_move`, `on_mouse_up`, `on_scroll_wheel` (or `.on_scroll` matching `carousel_strip/view.rs`), `on_pinch`, `on_key_down`, `on_key_up` (Space pan, Delete/Backspace, Escape, Cmd/Ctrl+A, Cmd/Ctrl+Z, Cmd/Ctrl+Shift+Z, inline label typing), calling `cx.stop_propagation()` on handled scroll/pinch/drag/key events so `CarouselStripView` does not intercept canvas controls!
       - Paints via `gpui::canvas` calling `render::paint_diagram(...)`.

## Existing code to imitate
- `crates/emaki-gpui/src/kit/draw_canvas.rs` (`EventEmitter`, `Focusable`, `Render`, `widgets::toolbar`, `canvas` bounds capture).
- `crates/emaki-gpui/src/kit/carousel_strip/view.rs` (`on_scroll`, `on_pinch`, `cx.stop_propagation()`, `cx.spawn` + `background_executor().timer`).

## Pitfalls
- Verify the exact scroll event handler method name on `gpui::Div` in `gpui-pre 0.3.14` (`on_scroll_wheel` vs `on_scroll` — check `crates/emaki-gpui/src/kit/carousel_strip/view.rs:529`!).
- Ensure read-only mode (`editable == false`) blocks all mutating gestures and toolbar edit buttons while still allowing pan, zoom, pinch, and Fit!
- Keep `input.rs` and `mod.rs` each strictly under 1000 lines.

## Acceptance Criteria

Status: implementation complete with scoped verification; independent review and serial integration are pending downstream.
1. `mise run check-gpui` exits 0.
2. `mise x -- cargo nextest run -p emaki-gpui diagram_canvas` exits 0 (all `input`, `render`, and `watcher` headless tests pass with no display).
3. `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` exits 0.
4. Both `input.rs` and `mod.rs` are under 1000 lines.

## Verification
- `mise run check-gpui` → exit 0.
- `mise x -- cargo nextest run -p emaki-gpui diagram_canvas` → exit 0.
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-11-gpui-part-input.md`
