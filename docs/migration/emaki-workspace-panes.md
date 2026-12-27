# Draw and Diagram editing, and Hop in the Document pane

Design for slice `emaki-workspace-panes`, base `617aecd0`. Line numbers refer to that commit and paths are relative to `odin/` unless they start with `docs/`, `tests/` or a file at the root. "Rust" is commit `6937479`.

What was run while writing this: the Quint model in section 6 (type check, 8 scenarios, 2,000 random traces of 40 steps, and two broken copies that were rejected; the second one keeps a drag on Undo when the history is empty), `deps.py` on the workspace, and a scratch program that measured the label widths in section 4.3. No production code was changed and no Odin test or build of the slice was run.

Revised after the design review: both blocking findings were confirmed in the code and are corrected in section 4.5 (`canvas_undo` and `canvas_escape` for Diagram), with a scenario, a test case and a mutation control each. Its two notes are corrected in sections 4.5 (viewport) and 5 (close).

## 1. Verified gap

| Fact | Evidence |
| --- | --- |
| The Draw pane knows only Pen (`1`) and Select (`0`). No shapes, colours, width, undo, zoom, pan or toolbar | `workspace_host/sketch.odin:60-77` |
| Its samples are ordinary edits, so an undo key alone would erase them step by step | `sketch.odin:22-31` (`add_shape`) |
| The Diagram pane is read-only by construction | `workspace_host/diagram_pane/pane.odin:71` (`controller_set_editable(..., false)`) |
| It reacts to Space+drag, the wheel and `F`. A plain press is refused and it gets no text | `workspace_host/events.odin`, `.Diagram` key case, `diagram_pointer`, `Text_Event` case |
| Edits through `&p.session.ed` would break `cmd.Session`, whose `scene` must always describe the current revision | `diagram_command/session.odin:3-13`, `pane.odin:15-16` |
| Losing pane focus cancels a gesture for Diagram, Reader, Catalog and Scans, not for Draw | `workspace_host/pane.odin`, `pane_focus` |
| Both controllers already do all the editing | `drawing_input/input.odin`, `diagram_input/` |
| The standalone windows hold the control lists, key plans and names that the panes need | `drawing_window/layout.odin`, `plan.odin`, `toolbar.odin`; `diagram_window/translate.odin`, `actions.odin` |
| Command-J reaches a child only when it is a Code editor. In Document the strip moves the focus down | `strip_window/routing.odin:402-419` |
| `document_host` can run Hop, but the workspace never paints its labels. They are drawn only by `surface_overlay_draw`, which the workspace encoder does not call | `document_host/hop.odin:80`, `document_host/native/overlay.odin:244`, `workspace_host/document.odin:144-180` |
| Document Command chords ignore the keyboard layout | `document.odin`, `document_key` (`rune_for_code(ev.code)`) |

Rust behaviour: `kit/draw_canvas.rs` 148-240 (tools, three colours, width, undo, redo, zoom; middle-button pan; no wheel), `kit/diagram_canvas/mod.rs` (Select, one button per catalog shape, Straight, Orthogonal, Flip H/V, Undo, Redo, −, +, Fit; label editing on double click), `kit/document_view/interaction.rs:136` (Command-J). `app.rs:283-300` mounts both canvases editable, without saving and without change subscriptions.

## 2. User journey

1. Focus **Draw**. A tool band sits under the title: Select, Pen, Rect, Ellipse, Line, Arrow, Cyan, Green, Red, Width −/+, Undo, Redo, Zoom −/+. The active tool and colour are highlighted. Undo and Redo are dimmed when there is nothing to do.
2. Click **Rect**, drag: a rectangle appears. Command-Z removes it and Shift-Command-Z restores it. Undo stops at the sample drawing.
3. Hold Space and drag: the canvas pans. Release Space: the tool is back.
4. Focus **Diagram**. The band shows Select, the eleven catalog shapes by name in catalog order (Arrow, Cloud, Cylinder, Diamond, Document, Ellipse, Hexagon, Parallelogram, Rect, Rounded Rect, Triangle), Straight, Orthogonal, Flip H, Flip V, Undo, Redo, −, +, Fit. Pick a shape and drag to insert. Click to select, drag to move, drag handles to resize or rotate, Delete removes. Double click an element, type a label and press Return.
5. Drag in Draw and press Command-5 before releasing. The unfinished stroke is gone, Diagram has the focus, and the rest of the drag does nothing anywhere.
6. Command-Z in Diagram never changes Draw, and the reverse.
7. Focus **Document** and press Command-J. Amber labels appear on the visible words. Typing a label moves the caret there. Escape, focus loss or scrolling the pane away ends it. Command-J in Rich, Draw, Diagram and the others still moves the focus down.

**Unsaved changes.** The workspace has one rule: edits live in memory and closing the window discards them (`workspace_host/README.md:13`). Draw and Diagram follow it. Edits survive scrolling away, focus changes and resizing. There is no Save control, no prompt, and Command-S is left unhandled.

## 3. Invariants

- **P1 One owner.** A pane has a live gesture only if it got the Down and still has the focus. After blur, offscreen, close, Escape, undo or a body resize the gesture is `None`, and later Move and Up events of that press change nothing in any pane.
- **P2 Isolation.** Every input changes the document of at most one pane: the focused pane for keys, the capturing pane for the pointer. Each pane owns its document, history and controller.
- **P3 Space.** Space is armed only in the focused pane. Its release goes to the pane that armed it.
- **P4 Tools.** A tool acts on release over the same tool, and only if the band layout has not changed since the press. Disabled tools do nothing.
- **P5 Undo.** Undo and Redo first end a canvas or pan gesture of that pane. The opening content of a pane is not an undo step.
- **P6 Geometry.** `b.body` is the canvas without the band. Camera, hit test, clip, fit and paint all use `b.body`.
- **P7 Damage.** An event reports damage only when the document, overlay, camera, tool state or pressed tool may have changed. Nothing here starts a timer.
- **P8 Hop.** Command-J belongs to a focused, mounted Code or Document pane in Normal mode, and to the strip otherwise. Hop ends on blur and when the pane goes offscreen; the selection stays.

## 4. Packages and API

### 4.1 `drawing_tools` (new, `package emaki_drawing_tools`)

Imports `../drawing`, `../drawing_input`, `gekko/window` (key names only). No state, no window, no Metal.

`tools.odin`, moved unchanged from `drawing_window/layout.odin`: `Ctl`, `CTL_COUNT`, `ctl_label`, `ctl_cell_width`, `Ctl_Action`, `Save_Request`, `ctl_action`, `ctl_mutating`, `Facts`, `Ctl_State`, `swatch_rgba`, `ctl_swatch`, `swatch_matches`, `ctl_state`; and from `toolbar.odin`: `tool_name`, `color_name`.
`keys.odin`, moved unchanged from `plan.odin`: `Intent`, `Key_Plan`, `RELEVANT`, `plan_key`.

`drawing_window` keeps every old name as an alias (`Ctl :: tools.Ctl`, `plan_key :: tools.plan_key`, …), so its callers and tests do not change. **Do not move** `Box`, `box_contains`, `Layout`, `layout_compute`, `layout_hit`, `canvas_bounds`, `size_ok`, `point_ok` or the constants: `tests/drawing-layout/check.py:267-312,667-713` reads and mutates `layout.odin`, and `tests/gekko_geometry/check.py:39,119` names both `layout.odin` and `plan.odin`. Both files must stay.

### 4.2 `diagram_tools` (new, `package emaki_diagram_tools`)

Imports `../diagram`, `../diagram_catalog`, `../diagram_input`, `gekko/window`.

`keys.odin`, moved unchanged from `diagram_window/translate.odin`: `Plan_Kind`, `Key_Plan`, `text_printable`, `command_plan`, `plan_key`. Scroll, point and metric helpers stay in the window.

`actions.odin`, replacing the lists inside `diagram_window/actions.odin`:

```odin
Action_Kind :: enum u8 {Select, Shape, Straight, Orthogonal, Flip_H, Flip_V, Undo, Redo, Zoom_Out, Zoom_In, Fit}
Action :: struct {kind: Action_Kind, shape: int} // shape indexes the catalog, for .Shape only
Facts  :: struct {tool: input.Tool_Kind, shape: string, can_undo, can_redo: bool}
State  :: struct {enabled, active: bool}
DEFAULT_SHAPE :: "flowchart/rect"

action_count  :: proc(c: ^cat.Catalog) -> int                  // 10 + shapes
action_at     :: proc(c: ^cat.Catalog, i: int) -> Action        // toolbar order of section 2
action_key    :: proc(k: Action_Kind) -> string                 // "select", "flip_h", …; "" for .Shape
action_label  :: proc(c: ^cat.Catalog, a: Action) -> string     // display name; the ID if the name is empty
action_plan   :: proc(a: Action) -> Key_Plan                    // .Shape and .Select give kind = .Tool
action_state  :: proc(c: ^cat.Catalog, f: Facts, a: Action) -> State
default_shape :: proc(c: ^cat.Catalog) -> int
cycle_shape   :: proc(index, delta, count: int) -> int
```

`diagram_window` builds its menu by looping over `action_at`, resolves a key by `action_key`, runs `action_plan`, and uses `default_shape` and `cycle_shape`. It keeps its menu labels (shape IDs), epochs, read-only rules and results. `BUILTIN_DEFAULT_SHAPE` becomes an alias.

### 4.3 `workspace_host/tool_band` (new, `package workspace_tool_band`)

Imports only `gekko/layout` and `../decision` (for `Rect`). It uses the wrapping row of Gekko, as `drawing_window` does, so there is no new layout arithmetic to prove.

```odin
MAX_TOOLS :: 32; CELL_H :: 20.0; GAP :: 4.0; CANVAS_MIN_H :: 120.0
// Cells are relative to the band. Returns 0, with zero cells, when the size is not positive
// or the canvas would get less than CANVAS_MIN_H. A cell wider than the band is zero.
layout :: proc(widths: []f64, w, h: f64, cells: []dec.Rect) -> (height: f64)
```

A `Row` with insets 4, gap 4 and `wrap = true`; viewport width `floor(w)`; `r` rows give height `24r + 4`. A cell width is `ceil(measured label at 11 pt) + 16`, plus 14 for a colour chip. Measured advances give these row counts at the two pane widths that the offscreen tests use. The tightest row (Diagram at 490, first row) has 3 pt to spare, so a different system font could move a break:

| Pane width | Draw rows / band | Diagram rows / band |
| --- | --- | --- |
| 320 (window 520) | 3 / 76 | 5 / 124 |
| 490 (window 980) | 2 / 52 | 3 / 76 |

### 4.4 `workspace_host/diagram_pane`

- `Pane.session` becomes `edit.Session`. `init` seeds a **local** `cmd.Session` exactly as today, then calls `edit.session_init(&p.session, cmd.session_doc(&seed), cat.view(&p.catalog.catalog), allocator)` and destroys the seed. This removes the stale index and makes the flowchart the undo baseline (P5).
- `controller_set_editable(&p.ctrl, true)`. New field `shape_index: int`, set from `default_shape`.
- `event` returns `changed = probe_of(p) != before`, where `Probe` is `{generation, controller_revision, controller_camera}`. The rules for `manual_camera` stay on `out.camera_changed`.
- New: `run :: proc(p: ^Pane, plan: tools.Key_Plan) -> (ok, changed: bool)` for Command, Text, Tool and Cycle; `.Save` and `.None` return false. `activate :: proc(p: ^Pane, a: tools.Action) -> (ok, changed: bool)` sets `shape_index` for a shape and runs its plan. `facts :: proc(p: ^Pane) -> tools.Facts`. `drafting :: proc(p: ^Pane) -> bool`.

### 4.5 `workspace_host/canvas.odin` (new)

```odin
Canvas_Route :: enum u8 {None, Canvas, Pan, Button}
Canvas_Gesture :: struct {route: Canvas_Route, token: u64, pressed: int, revision: u64}
Canvas_Tools :: struct {
	widths: [tool_band.MAX_TOOLS]f64, // measured once in canvas_tools_init
	cells:  [tool_band.MAX_TOOLS]dec.Rect,
	count: int, height: f64, laid: [2]f64, revision: u64,
}
```

`Pane_Box` gets `gesture: Canvas_Gesture`, `tools: Canvas_Tools`, `tool_rect: dec.Rect` and loses `pan_token` (now `gesture.token`).

- `canvas_tools_init(b) -> bool`: counts and measures labels. Draw uses a constant list in the order of section 2, step 1, which is Rust's. It leaves out `.Save` and puts Undo and Redo before Zoom, unlike the `Ctl` order of the window. False when there are more than `MAX_TOOLS`.
- `canvas_bands(b)`: called in `compute_bands` after `b.body` is set and before `b.body_clip`. It lays out only when the body size differs from `laid`, and then increments `revision`. It takes the band off the top of `b.body`.
- `canvas_tool_at(b, point) -> int`: index or −1, clipped to `placement.clip`.
- `canvas_pointer`, `canvas_cancel`, `canvas_settle`, `canvas_activate`, `canvas_undo`, `canvas_escape`, `canvas_key`, `canvas_text`, `canvas_tools_paint`.

`canvas_pointer` decides first and calls the pane only for canvas input:

```odin
switch ev.phase {
case .Down:
	if g.route != .None {canvas_cancel(b)}
	if i := canvas_tool_at(b, ev.window); i >= 0 {
		g^ = {route = .Button, pressed = i, revision = b.tools.revision}
		return {handled = true, damage = true, capture = .Acquire}
	}
case .Move:
	if g.route == .None || g.route == .Button {return {handled = true}}
case .Up:
	if g.route == .Button {
		held := g^
		g^ = {}
		if held.revision == b.tools.revision && canvas_tool_at(b, ev.window) == held.pressed {canvas_activate(b, held.pressed)}
		return {handled = true, damage = true, capture = .Release}
	}
	if g.route == .None {return {handled = true, capture = .Release}}
}
```

Canvas input per pane:

| | Draw (`sketch.odin`) | Diagram (`diagram_edit.odin`, new) |
| --- | --- | --- |
| Down, Space armed | `Down{.Middle}`; route Pan, token `state().middle` | as today; route Pan |
| Down otherwise | `Down{.Left}`; route Canvas if `state().left != 0`, else release | `Pointer_Down{shift}`; route Canvas |
| Physical Down, `click_count >= 2`, no Space | as a normal press | `Double_Click`; reply handled and Acquire, route None, so its Up does nothing |
| Move | `Move{token}` | `Pointer_Move{token, shift}` |
| Up | `Up{button of the route, token}` | inside `b.body`: `Pointer_Up{pos, shift, token}`; outside: `Pointer_Exit`. If the controller refuses the release, send `Pointer_Exit` |

A replayed click (`.Synthetic`) is accepted by both panes. A Diagram press with `space.pending != 0`, or with Space and any modifier, is still refused.

**Ending a gesture.** Three procedures, used by both kinds:
- `canvas_cancel(b)` ends the route, whatever it is, and nothing else. `None`: no call. `Button`: only the gesture is cleared. `Canvas` or `Pan`: Draw gets `Cancel`, Diagram gets `Pointer_Exit{.Left, token}` as `pane_cancel_local` sends today; then the gesture is `{}`. It keeps Space and a label draft.
- `canvas_undo(b, redo) -> (changed: bool)` starts with `if b.gesture.route != .Button {canvas_cancel(b)}` and then runs the history step of the pane. It is the only way to Undo and Redo, for keys and tools, in both kinds. The explicit cancel is needed in Diagram because `history_step` drops a drag only when the history changed (`diagram_input/edit_ops.odin:253-258`): with an empty stack the drag, and with it the route, would survive Command-Z, and `canvas_settle` would not see an ended drag.
- `canvas_escape(b)` calls `canvas_cancel(b)`, then for Diagram runs `.Escape` so that a label draft ends too, then `space_disarm(b, false)`. The Diagram controller knows nothing of a pressed tool, so its own `.Escape` cannot end a `Button` route.

`canvas_settle` runs after each Diagram key and event: if the route is Canvas or Pan and `ctrl.drag.kind == .None`, the gesture becomes `{}`. It never ends a `Button` route.

**Keys.** `canvas_key` converts `sw.Key_Event` to `window.Key`. It notes `b.gesture.route` on entry, and reports damage when the pane reports a change or the route is now different. Without the second part a cancelled preview or a released tool highlight would stay on screen, because the cancel runs before the probe of the next call.
- Draw: `1` and `0` as today, ignored during a gesture; otherwise `drawing_tools.plan_key`. Undo and Redo go through `canvas_undo`, Cancel through `canvas_escape`. Save and Close return `{}`.
- Diagram: a repeated Space returns `{}` (pinned by `space_test.odin:28-30`). While drafting, a key without Command or Control whose plan is `.None` returns `{}`, so that its text follows as `Text_Event`. `F` without modifiers and without a draft is Fit. Everything else is `diagram_tools.plan_key(k, "", drafting, b.space.active)`. Of its plans, `.Space_Down` goes through `space_arm`, `.Undo` and `.Redo` through `canvas_undo`, `.Escape` through `canvas_escape`, and the rest to `diagram_pane.run`. While drafting, `plan_key` swallows Command-Z, so a draft is never undone from under the user.
- Diagram viewport: `pane_layout_cb` does not set it. `canvas_key`, `canvas_activate` and a Diagram Down therefore call `graph.layout(&b.graph, {b.body.w, b.body.h})` first, as the key case does today (`events.odin`, `.Diagram`), and return `{}` when it fails. Otherwise Fit is refused, and Zoom takes the wrong anchor, in a pane that has not been drawn yet.
- `canvas_text`: only a Diagram draft takes text, and only if `text_printable`.

**Space** (`space.odin`): `diagram_arm`, `diagram_disarm` and `diagram_space_up` become `space_arm`, `space_disarm` and `space_up`. For Draw they change only `b.space`; for Diagram they also send the controller events as today. The serial and pending protocol does not change.

**Wheel.** Unchanged: vertical wheel zooms Diagram, horizontal and Shift belong to the strip, Draw ignores it.

### 4.6 Document Hop

- `strip_window/routing.odin`: `code_claims_cmd_j` becomes `child_claims_cmd_j` with `case .Code_Editor, .Document_View:` as the admitted kinds. No package outside `workspace_host` registers `.Document_View`.
- `document_key`: a Command chord uses `ev.shortcut` when it is not zero. For `j`: a repeat returns `{handled = true}`; otherwise call `document_prepare(b)` first, because Hop needs current rows.
- `document_host/native/overlay.odin`: move the body of the label loop into
  `surface_hop_label :: proc(s: ^Surface, index: int, buf: []u8) -> (label: string, x, y0, y1: f64, ok: bool)` and use it in `surface_overlay_prepare`. There is one copy of the placement.
- `workspace_host/document_hop.odin` (new): `document_hop_paint(b, c) -> bool` builds `code_editor.Badge` values from `surface_hop_label`, offset by `{body.x + DOC_PAD, body.y}` and clipped to `b.body_clip`, and paints them with `ce.hop_paint_badges`, `ce.hop_style_default` and the existing `code_badge_fill` and `code_badge_text`. Size 14; height `y1 - y0`, or 18 when that is not positive. `document_draw` calls it after `draw_ranges`.
- `document_hop_end(b)`: `Focus(false)`, then `Focus(true)` if `b.focused`. `pane_visibility(.Offscreen)` calls it for a ready Document pane. Blur already sends `Focus(false)`, which clears Hop and keeps the selection.

## 5. Ownership and failure paths

- `Pane_Box` owns gesture, tools and controllers by value. `diagram_pane.Pane` stays at one address: controller and presenter borrow `&p.session`. Destroy order stays View, Painter, Presenter, Controller, Session, Catalog. Give `session` a `// lifetime:` comment naming those borrowers.
- The local seed session is destroyed on every path of `init`, after `edit.session_init` has copied its document. `defer cmd.session_destroy(&seed)` is safe on a zero value.
- `draw_init` uses `drawing.canvas_restore` with the three shapes (ids 1 to 3, stroke `drawing_tools.swatch_rgba(.Cyan)`, the width a fresh canvas uses) in place of `canvas_init` and `add_shape`. The history then starts empty.
- No cell, label or plan text is kept across a call. Labels are borrowed from constants or from the pane's catalog.
- A failed label measurement (`measure_text` returns 0) gives a 16 pt cell; paint then fails like any other canvas text.
- A Draw controller error keeps today's rule: cancel, then `fail(.Component)`. A Diagram status other than Ok never fails the workspace: the controller keeps its state, the pane settles its gesture and reports what changed.
- `pane_cancel_local` uses `canvas_cancel` for both kinds and then `space_disarm`, with the blur argument it computes today.
- Close: when a pane is removed the strip cancels its capture and then blurs it (`strip_window/host.odin:613-621`). `cancel_capture` and `pane_focus` both reach `pane_cancel_local`, so the gesture is over before `pane_destroy_cb`. That callback does not call `pane_cancel_local` itself: it sets `b.dead`, which refuses later events, and disarms Space if it is still active. This stays as it is, apart from the rename.
- A body size change with a live gesture calls `canvas_cancel` in `pane_layout_cb` before new bounds are set.
- There is no thread, no foreign callback and no GPU resource in this slice.

## 6. Formal work

**Quint: yes.** Focus, capture, Space and two histories interleave, and P1 to P3 are about order. The model is `workspace_host/canvas.qnt`:

```quint
// Two canvas panes of one workspace and a third pane without a canvas.
// `held` is the pane that got the last Down and has not seen its Up. A cancelled
// gesture has route "none" while `held` still names its pane, so the rest of the
// press reaches nobody. `undo` counts committed edits, `redo` undone ones.
module canvas {
  type Pane = { undo: int, redo: int, route: str, space: bool }
  var panes: str -> Pane
  var focus: str
  var held: str
  var op: str
  var arg: str
  var actor: str
  var changed: Set[str]

  pure val PANES = Set("draw", "diagram")
  pure val IDLE = { undo: 0, redo: 0, route: "none", space: false }
  pure def dropGesture(p: Pane): Pane =
    if (p.route == "canvas" or p.route == "pan") p.with("route", "none") else p
  pure def undone(p: Pane): Pane =
    if (p.undo > 0) p.with("undo", p.undo - 1).with("redo", p.redo + 1) else p
  pure def redone(p: Pane): Pane =
    if (p.redo > 0) p.with("undo", p.undo + 1).with("redo", p.redo - 1) else p
  pure def added(p: Pane): Pane = p.with("undo", p.undo + 1).with("redo", 0)
  pure def edits(a: Pane, b: Pane): bool = a.undo != b.undo or a.redo != b.redo

  action init = all {
    panes' = PANES.mapBy(_ => IDLE), focus' = "draw", held' = "none",
    op' = "init", arg' = "", actor' = "none", changed' = Set(),
  }
  action publish(name: str, a: str, who: str, result: str -> Pane): bool = all {
    op' = name, arg' = a, actor' = who, panes' = result,
    changed' = PANES.filter(p => edits(panes.get(p), result.get(p))),
  }
  // Blur ends the gesture and Space of the pane that loses the focus.
  action focusOn(p: str): bool = all {
    p != focus,
    focus' = p, held' = held,
    publish("focus", p, "none", PANES.mapBy(q =>
      if (q == p) panes.get(q) else panes.get(q).with("route", "none").with("space", false))),
  }
  action down = all {
    PANES.contains(focus), held == "none", panes.get(focus).undo < 3,
    focus' = focus, held' = focus,
    publish("down", focus, focus, panes.setBy(focus, p => p.with("route", if (p.space) "pan" else "canvas"))),
  }
  // A press on the Undo tool. It acts on release, over the same tool.
  action press = all {
    PANES.contains(focus), held == "none",
    focus' = focus, held' = focus,
    publish("press", focus, focus, panes.setBy(focus, p => p.with("route", "button"))),
  }
  action move = all {
    held != "none", focus' = focus, held' = held, publish("move", held, held, panes),
  }
  action up(over: bool): bool = all {
    held != "none",
    focus' = focus, held' = "none",
    publish("up", if (over) "same" else "away", held, panes.setBy(held, p =>
      val rest = p.with("route", "none")
      if (p.route == "canvas") added(rest)
      else if (p.route == "button" and over) undone(rest)
      else rest)),
  }
  action key(name: str): bool = all {
    focus' = focus, held' = held,
    publish("key", name, focus, if (not(PANES.contains(focus))) panes else panes.setBy(focus, p =>
      if (name == "undo") undone(dropGesture(p))
      else if (name == "redo") redone(dropGesture(p))
      else if (name == "space") p.with("space", true)
      else p.with("route", "none").with("space", false))),
  }
  // The release of Space belongs to the pane that armed it.
  action spaceUp = all {
    focus' = focus, held' = held,
    publish("spaceUp", "", "none", panes.keys().mapBy(q => panes.get(q).with("space", false))),
  }
  action step = any {
    nondet p = oneOf(Set("draw", "diagram", "other"))
    focusOn(p),
    down, press, move, up(true), up(false),
    key("undo"), key("redo"), key("space"), key("escape"), spaceUp,
  }

  val owned = PANES.forall(p => panes.get(p).route != "none" implies (held == p and focus == p))
  val armed = PANES.forall(p => panes.get(p).space implies focus == p)
  val isolated = changed.subseteq(Set(actor))
  val counted = PANES.forall(p => panes.get(p).undo >= 0 and panes.get(p).redo >= 0)
  val safe = owned and armed and isolated and counted

  run blurTest = init.then(down).then(move).then(focusOn("diagram")).then(up(true))
    .expect(panes.get("draw").undo == 0 and panes.get("diagram").undo == 0 and held == "none")
  run isolationTest = init.then(down).then(up(true)).then(focusOn("diagram")).then(key("undo"))
    .expect(panes.get("draw").undo == 1 and panes.get("diagram").redo == 0)
    .then(down).then(up(true)).then(key("undo"))
    .expect(panes.get("draw").undo == 1 and panes.get("diagram").redo == 1)
  run undoInDragTest = init.then(down).then(up(true)).then(down).then(move).then(key("undo"))
    .expect(panes.get("draw").undo == 0 and panes.get("draw").redo == 1 and panes.get("draw").route == "none")
    .then(move).then(up(true)).expect(panes.get("draw").undo == 0 and panes.get("draw").redo == 1)
  run toolTest = init.then(down).then(up(true)).then(press).then(up(false)).expect(panes.get("draw").undo == 1)
    .then(press).then(up(true)).expect(panes.get("draw").undo == 0 and panes.get("draw").redo == 1)
  run panTest = init.then(focusOn("diagram")).then(key("space")).then(down).then(spaceUp)
    .expect(panes.get("diagram").route == "pan").then(up(true)).expect(panes.get("diagram").undo == 0)
  // Undo and Redo end a drag and a pan even when there is nothing to undo or redo.
  run emptyUndoTest = init.then(focusOn("diagram")).then(down).then(move).then(key("undo"))
    .expect(panes.get("diagram") == IDLE).then(up(true)).expect(panes.get("diagram") == IDLE)
    .then(key("space")).then(down).then(key("redo"))
    .expect(panes.get("diagram") == IDLE.with("space", true)).then(up(true))
    .expect(panes.get("diagram") == IDLE.with("space", true))
  // Escape also ends a pressed tool, so its release does nothing.
  run escapeTest = init.then(focusOn("diagram")).then(down).then(up(true)).then(press).then(key("escape"))
    .expect(panes.get("diagram").route == "none").then(up(true)).expect(panes.get("diagram").undo == 1)
  run otherTest = init.then(down).then(up(true)).then(focusOn("other")).then(key("undo"))
    .expect(panes.get("draw").undo == 1)
}
```

**Replay** `workspace_host/canvas_replay/main.odin` drives the real workspace: three panes `[.Draw, .Diagram, .Rich]`, a headless strip host as in `registration_test.odin:39-65` (`ops.draw = nil`, private text stubs), and one published frame after each focus change. It reads only `op` and `arg` to act and compares after each step.

| Model | Real call |
| --- | --- |
| `focus` | `host.focus(ws, key, now)`; "other" is Rich |
| `down`, `move`, `up` | `host.route_pointer` at `body_clip + {30,16}`, `+{102,48}`, `+{121,68}`; fresh token per Down |
| `press`, `up same`, `up away` | Undo tool cell centre; release there, or on the canvas |
| `key` | `sw.host_key`: Command-Z, Shift-Command-Z, Space, Escape |
| `spaceUp` | `host.space_up(ws)` |

At `init` the replay selects Pen in Draw and the shape `flowchart/rect` in Diagram, so each canvas drag adds one shape. Compare for each pane: undo and redo depth (`drawing.history_depths`, `edit.history_info`), `gesture.route`, `space.active`; and the focused key. `held` is model bookkeeping and is not compared, because the strip may end its capture earlier. A tool cell centre must come from `b.tools.cells` and `b.tool_rect`.

**Lean: no new proof.** The band uses Gekko's proven wrapping layout and one comparison. Existing proofs still run.

## 7. Acceptance tests

Expected values are worked out by hand here, not read from the code.

**`drawing_tools`** (4): `every_control_has_one_action`, `state_follows_facts`, `swatches_by_hand` (136,192,208 / 163,190,140 / 191,97,106 over 255), `keys_by_hand`.

**`diagram_tools`** (4): `actions_in_order` (21 entries: 0 "Select", 1 "Arrow", 4 "Diamond", 9 "Rect", 12 "Straight", 20 "Fit"; the catalog keeps shapes sorted by ID), `keys_by_hand`, `drafting_swallows_chords`, `cycle_wraps` (`cycle_shape(0,-1,11) == 10`, `(10,1,11) == 0`).

**`tool_band`** (3): `rows_by_hand` (widths 50,50,50 in 120: cells x 4, 58, 4; y 4, 4, 28; height 52. In 166 all fit on one row, since 4+50+4+50+4+50 = 162 = 166−4; height 28), `short_pane_has_no_band` (one row: height 148 gives 28, height 147 gives 0), `wide_cell_is_hidden`.

**`diagram_pane`** (3 new): `edits_undo_and_redo` (6 elements, insert gives 7, undo 6, redo 7), `seed_is_not_undoable` (undo depth 0 after `init`, Undo leaves 6), `damage_only_on_change`. The four existing tests stay; `flowchart` reads `edit.snapshot(&p.session)`.

**Workspace, no window and no GPU** (12), in `canvas_test.odin` and `document_hop_test.odin`:

| Test | Expectation |
| --- | --- |
| `sketch_tools_and_history` | Seed 3 shapes, depth (0,0). Rect tool, drag: 4 and (1,0). Command-Z: 3 and (0,1). Shift-Command-Z: 4. Width +: 2.5 becomes 3.5 |
| `sketch_space_pan_and_zoom` | Space, drag by (40,20) at zoom 1: pan changes by (−40,−20), still 3 shapes. Zoom +: 1.2. Drag by (36,0): pan x changes by −30 within 0.001 |
| `diagram_tools_insert_and_undo` | Click the Diamond tool, drag: 7 elements, the new one has shape `flowchart/diamond` |
| `diagram_label_draft` | Double click on "Start", Command-A is swallowed, type "f0", Return: label "Startf0", camera unchanged, one undo step |
| `undo_of_one_pane_leaves_the_other` | One edit in each pane; Command-Z in Diagram leaves Draw at 4 shapes |
| `gesture_ends_on_blur` | Down and Move in Draw, `focus` Diagram, Move, Up: both documents unchanged, route None, no preview. The same the other way round |
| `gesture_ends_offscreen_and_on_close` | As `stroke_and_cancel`, for both kinds and for a Button press |
| `undo_ends_the_drag_first` | Pan in Draw, Command-Z: `gesture.route == .None` at once, later Move leaves the pan alone. In Diagram, with depth (0,0): a canvas drag and Command-Z, then a pan and Shift-Command-Z. Each time route None, `ctrl.drag.kind == .None` and damage at once; Move and Up leave 6 elements and the camera alone; Space is still armed after the pan |
| `tool_needs_the_same_cell` | Press Undo, release on Redo, on the canvas, and after a width change that relayouts: nothing happens. Press Undo, Escape (route None, damage), release on Undo: nothing happens, in Draw and in Diagram. Press and release on Undo: one step |
| `idle_moves_do_not_redraw` | A second Move at the same point, a Move after cancel and a Move over a pressed tool return `damage == false` |
| `document_hop_from_cmd_j` | "select this document text": word starts 0, 7, 12, 21, caret 0. Command-J, `a`: 7. From 0 again, `s`: 12. Focus never moves. With `shortcut = 'j'` and code 8 it also works |
| `document_hop_ends_on_blur_and_hide` | No targets after `focus` elsewhere and after `pane_visibility(.Offscreen)`; the selection is unchanged |

**Pixels, offscreen** (4), in `consumer/canvas_test.odin` with `stage_open`:
- `canvas_tools_pixels_at_1x`, `_at_2x`: pane origin `ox` from `placement.bounds.x`. Pen (cell x 58 to 94, y 52 to 72) is selected: at least half of its pixels are (10,61,130) ± 4. Click (118,62) in pane coordinates (Rect, x 98 to 138): the colour moves there and leaves Pen.
- `document_hop_labels_at_1x`, `_at_2x`: no pixel of (250,199,41) ± 6 in the body before Command-J, at least 60 per scale² after it, none after Escape.

**Changed existing tests.** The band moves the canvas down. No assertion is weakened.

| File | Change | Reason |
| --- | --- | --- |
| `consumer/regions.odin` | Add `band(kind, span)` with the four literals of section 4.3, 0 for other kinds. `r.y == 48+band`, `r.h == bottom-48-band`; Draw ink at `y = 50+band`; `mid = int(344+band/2-75z)` | Canvas centre was 48+592/2 = 344 |
| `consumer/offscreen_test.odin` `connector_gap` | `y` 316→378, 313→375, 319→381, and 240→302 in the last line | Span 320: 344 + 124/2 − 75·272/750 = 378.8 |
| `consumer/offscreen.odin` `verify_edit` | Draw: `at.y = 64+band`, region y `62+band`. Diagram: `at.y = 64+band`, region y `240+band/2` | as above |
| `space_test.odin:41` | Assert `b.graph.ctrl.drag.kind != .Pan`, then cancel | A plain press now starts a selection |
| `consumer/live_input.odin`, `space_probe.odin` | `pan_token` → `gesture.token`; step "zoom" expects `{down=1,up=1,zoom=1}` | A plain click now reaches the controller |
| `consumer/interaction.odin:89` | `space_up` | Rename |
| `tests/workspace_live.py` "zoom" row | `1,0,1,1,0,0,0` | Same click |
| `code_hop_test.odin` `non_code_cmd_j_…` | First pane `.Draw` in place of `.Document` | Document now owns the chord |
| `strip_window/host_test.odin:719` | Add a `.Document_View` stack with the claims of the `.Code_Editor` case; keep `.Custom` | New rule |
| `diagram_pane/pane_test.odin` | `edit.snapshot` | Session type |

`manual:workspace-host` shows a window and must not be run in this slice. Say in the report that the two live-driver edits were only type checked, plus whatever covers `workspace_live.py` without a window.

## 8. Mutation controls

`tests/workspace_panes/check.py`, modelled on `tests/stream_pane/check.py`: a clean baseline first, one changed line per private copy, exactly one match, the build must succeed and the named test must fail.

| Name | File | Change | Test |
| --- | --- | --- | --- |
| `stroke-survives-blur` | `workspace_host/pane.odin` | `(b.kind == .Draw \|\| b.kind == .Diagram` → `(b.kind == .Diagram` | `gesture_ends_on_blur` |
| `document-loses-the-chord` | `strip_window/routing.odin` | `case .Code_Editor, .Document_View:` → `case .Code_Editor:` | `document_hop_from_cmd_j` |
| `undo-keeps-the-drag` | `workspace_host/canvas.odin` | in `canvas_undo`: `if b.gesture.route != .Button {canvas_cancel(b)}` → without the call | `undo_ends_the_drag_first` |
| `diagram-undo-skips-the-cancel` | `workspace_host/canvas.odin` | in the Diagram part of `canvas_key`: `plan.cmd == .Undo \|\| plan.cmd == .Redo` → `false` | `undo_ends_the_drag_first` |
| `escape-keeps-the-press` | `workspace_host/canvas.odin` | in `canvas_escape`: `canvas_cancel(b) // also a pressed tool` → without the call | `tool_needs_the_same_cell` |
| `any-release-activates` | `workspace_host/canvas.odin` | `canvas_tool_at(b, ev.window) == held.pressed` → `>= -1` | `tool_needs_the_same_cell` |
| `always-damage` | `workspace_host/diagram_pane/pane.odin` | `probe_of(p) != before` → `true` | `damage_only_on_change` |
| `band-in-a-short-pane` | `workspace_host/tool_band/band.odin` | `h - height < CANVAS_MIN_H` → `h - height < 0` | `short_pane_has_no_band` |
| `hop-survives-hide` | `workspace_host/pane.odin` | remove the `document_hop_end(b)` call | `document_hop_ends_on_blur_and_hide` |

Write those source lines exactly as shown, so that each pattern matches once.

## 9. mise task

Insert after `verify:stream-pane`, and add `"verify:workspace-panes"` directly after `"verify:stream-pane"` in `[tasks.test]` `depends`.

```toml
[tasks."verify:workspace-panes"]
description = "Verify editing in the workspace Draw and Diagram panes and Hop in Document: model replay, pixels and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
d="$RAVEN_RUN_DIR"
p=odin/workspace_host
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" odin/drawing_tools --require odin/drawing_input --forbid odin/drawing_window --forbid odin/workspace_host --forbid vendor/gekko/ui --forbid vendor/gekko/gputest --forbid-tests-under odin
python3 -B "$deps" odin/diagram_tools --require odin/diagram_input --forbid odin/diagram_window --forbid odin/workspace_host --forbid vendor/gekko/gputest --forbid-tests-under odin
python3 -B "$deps" "$p/tool_band" --require vendor/gekko/layout --forbid vendor/gekko/ui --forbid vendor/gekko/window --forbid-tests-under odin
python3 -B "$deps" odin/drawing_window --require odin/drawing_tools
python3 -B "$deps" odin/diagram_window --require odin/diagram_tools
python3 -B "$deps" "$p" --require odin/drawing_tools --require odin/diagram_tools --require vendor/gekko/layout --forbid odin/drawing_window --forbid odin/diagram_window --forbid vendor/gekko/gputest
mkdir -p "$d/traces"
.raven/raven quint check "$p/canvas.qnt"
quint test "$p/canvas.qnt" --backend rust --seed=12345 --match 'Test$' --out-itf "$d/traces/{test}.itf.json"
test "$(ls "$d/traces" | wc -l)" -eq 8
quint run "$p/canvas.qnt" --invariant=safe --max-samples=2000 --max-steps=40 --seed=12345 --backend rust
export RAVEN_RUNNER="$p/canvas_replay"
.raven/raven quint replay "$d/traces"/*.itf.json
.raven/raven quint test "$p/canvas.qnt" safe 100 40 12345
suite() {
  count=$1; log=$2; binary=$3; package=$4; tests=$5; shift 5
  if ! odin build "$package" -build-mode:test "$@" -out:"$binary" >"$log" 2>&1; then cat "$log"; exit 1; fi
  if ! "$binary" -tests:"$tests" >>"$log" 2>&1; then cat "$log"; exit 1; fi
  cat "$log"
  grep -Eq "Finished $count tests? in" "$log"
}
drawing=emaki_drawing_tools.every_control_has_one_action,emaki_drawing_tools.state_follows_facts,emaki_drawing_tools.swatches_by_hand,emaki_drawing_tools.keys_by_hand
diagram=emaki_diagram_tools.actions_in_order,emaki_diagram_tools.keys_by_hand,emaki_diagram_tools.drafting_swallows_chords,emaki_diagram_tools.cycle_wraps
band=workspace_tool_band.rows_by_hand,workspace_tool_band.short_pane_has_no_band,workspace_tool_band.wide_cell_is_hidden
graph=workspace_diagram.edits_undo_and_redo,workspace_diagram.seed_is_not_undoable,workspace_diagram.damage_only_on_change
w=emaki_workspace_host
pane=$w.sketch_tools_and_history,$w.sketch_space_pan_and_zoom,$w.diagram_tools_insert_and_undo,$w.diagram_label_draft,$w.undo_of_one_pane_leaves_the_other,$w.gesture_ends_on_blur,$w.gesture_ends_offscreen_and_on_close,$w.undo_ends_the_drag_first,$w.tool_needs_the_same_cell,$w.idle_moves_do_not_redraw,$w.document_hop_from_cmd_j,$w.document_hop_ends_on_blur_and_hide
stage=main.canvas_tools_pixels_at_1x,main.canvas_tools_pixels_at_2x,main.document_hop_labels_at_1x,main.document_hop_labels_at_2x
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
  set -- -collection:emaki=odin -vet -o:$mode -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
  suite 4 "$d/drawing-$mode.log" "$d/drawing-$mode" odin/drawing_tools "$drawing" "$@"
  suite 4 "$d/diagram-$mode.log" "$d/diagram-$mode" odin/diagram_tools "$diagram" "$@"
  suite 3 "$d/band-$mode.log" "$d/band-$mode" "$p/tool_band" "$band" "$@"
  suite 3 "$d/graph-$mode.log" "$d/graph-$mode" "$p/diagram_pane" "$graph" "$@"
  suite 12 "$d/pane-$mode.log" "$d/pane-$mode" "$p" "$pane" "$@"
  suite 4 "$d/stage-$mode.log" "$d/stage-$mode" "$p/consumer" "$stage" "$@"
done
python3 -B tests/workspace_panes/check.py "$d/check"
'''
```

At this commit `mise.toml` has no `verify:suite-tasks`. The entry in `[tasks.test]` satisfies its rule once it lands.

## 10. Implementation instructions

After each numbered step run `typecheck.py "$PWD" 617aecd07da7597534f69299eaa529e11001e6b1 prebuild`. Build only what you then run, once, with `-o:none`.

1. Read the safety `SKILL.md` and `GUIDE.md` sections 2, 3, 5 and 6.
2. Create `odin/drawing_tools/{tools,keys,tools_test}.odin` by moving the declarations of 4.1. Leave aliases in `drawing_window/{layout,toolbar,plan}.odin`. In `plan.odin` only aliases and the package comment remain.
3. Create `odin/diagram_tools/{keys,actions,tools_test}.odin` (4.2). Leave aliases in `translate.odin`. Rewrite `host_action_menu` and the `switch key` of `host_action_invoke` over the shared list, and use `default_shape` and `cycle_shape` in `host.odin`. No `diagram_window` test may need an edit.
4. Run `odin/drawing_window` and `odin/diagram_window` tests once, and `tests/drawing-layout/check.py`. Its mirror (`stage_mirror`) may need a `drawing_tools` symlink next to `drawing_input` if the compiler asks for it. If so, add that single line and nothing else.
5. Create `workspace_host/tool_band/{band,band_test}.odin` (4.3).
6. Change `diagram_pane/pane.odin` and its test (4.4).
7. `pane.odin`: replace `pan_token`, add the fields of 4.5, call `canvas_bands` in `compute_bands` and `canvas_tools_init` in `box_new` for both kinds, cancel on a body size change, add `.Draw` to the blur condition, use one `case .Draw, .Diagram:` in `pane_cancel_local`, call `document_hop_end` when offscreen, and change the Draw hint to `drag draw · Space + drag pan · ⌘Z undo`. The file has 764 lines and must stay under 1,000.
8. Write `canvas.odin`. Move `diagram_pointer` from `events.odin` to `diagram_edit.odin` and extend it. Rewrite `sketch_pointer`, `sketch_key` and `draw_init` in `sketch.odin`. Generalise `space.odin` and rename its callers in `native.odin:263`.
9. `events.odin`: add `|| canvas_tool_at(b, point) >= 0` to `pointer_hit`; route `.Draw` and `.Diagram` to `canvas_pointer`, `canvas_key` and `canvas_text`. A wheel over the band already does nothing, because `body_hit` uses `body_clip`.
10. `draw.odin`: call `canvas_tools_paint` in `pane_draw` after `paint_chrome`. It fills the band with `CHROME_BG` and cells with `TOOL_BG`, `TOOL_SELECTED` or `TOOL_PRESSED`, paints a 10 pt chip for colours, and uses `CHROME_TEXT`, or `HINT_TEXT` when disabled. Only `sw.canvas_fill` and `sw.canvas_text`. Restore `c.clip`.
11. Implement 4.6 in `routing.odin`, `overlay.odin`, `document.odin` and `document_hop.odin`.
12. Update the existing tests of section 7, then add the new ones.
13. Add `canvas.qnt` exactly as in section 6 and `canvas_replay/main.odin`. If the real workspace disagrees with the model, find out which one is wrong before changing either.
14. Add `tests/workspace_panes/check.py` and the mise task.
15. Update `workspace_host/README.md` (Draw, Diagram and Document rows, and the tool band), invariant I3 and scenario 2 of `code_hop_cmdj_design.md`, and `ODIN-PACKAGES.md` for the two shared packages.
16. `ODIN-PARITY.md`: add this evidence to rows 95, 128, 129, 133 and 137. Rows 95, 128, 129 and 133 stay open for the gaps named there and in section 11. Row 137 stays ticked.
17. Run the safety checker with `--base`, `verify:safety`, `verify:gekko-geometry`, `test:drawing-window`, the gate tasks and `verify:workspace-panes`. Report every task that was not run or failed.

Do not touch `rich.odin`, `video_pane.odin`, `workspace_host/video/`, `vendor/` or the gate.

## 11. Left open on purpose

- Middle-button pan and pinch in both panes. The workspace decision protocol models only the left button, and the strip owns pinch. Row 128 also lacks them in the standalone window.
- Rust pans the Diagram on a plain wheel. The workspace keeps its documented wheel zoom, which existing drivers pin.
- Undo cannot remove the sample flowchart. In Rust it can.
- Marked text (input methods) in a Diagram label. The standalone window lacks it too.
- Shape libraries and their reload in the workspace Diagram pane, saving, and a close prompt.
- Below 120 pt of canvas the band disappears. The keys still work.
- Hop label placement scans the text once per label, as the native viewer does. Not measured on large documents.
- No real window was observed.

## 12. Gekko gaps

None blocks the slice.

- **Wrapping tool strip.** Needed: layout, hit test, press and release over the same item, and paint for a row of buttons in a clip. Today `drawing_window/layout.odin`, `workspace_host/book_tools.odin`, `lasso_control.odin` and this slice each hold a part. `odin/widgets` owns a frame of its own and cannot paint into a strip canvas. Suggested: `strip_layout(widths, width, metrics, cells)` and `press_step(state, event, hit) -> (state, activated)`.
- **Inline text field** with marked text at a transformed position, for Diagram labels.
- **`window.Key` from plain values.** The workspace builds one from the strip event. A constructor in Gekko would replace the reverse modifier mapping.

**Shared by Emaki and Bukko.** Bukko does not import `drawing_input` or `diagram_input`, so the two new packages duplicate nothing there. It does have its own toolbar layout and hit routing in `library_window/controller/layout.odin` and `zoom_pill.odin`, which the first gap would replace. I read only the start of `zoom_pill.odin` and searched imports, so treat this as a lead for the later cleanup and not as an audit.
