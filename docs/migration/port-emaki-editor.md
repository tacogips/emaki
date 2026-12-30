# Source editor: line numbers, long lines and a strip

Slice `port-emaki-editor`, base `fd5ab4d7`. The joined check passed its offscreen tests and four mutation controls.

## 1. What exists (read in the code)
Bukko opens its source editor with `rich_editor`: `init_source`, then `run_layer_window` (its theme, colour and find layers) or `run_window`.
It calls none of `odin/mac`, `odin/code_editor`, `odin/code_input`, `odin/editor`. This slice does not own `rich_editor`.

| Part | State |
| --- | --- |
| Line numbers | **Exist**: `Style.gutter` (`rich_editor/panel.odin:56`), painted by `rich_paint/plan.odin:257`, outside text, hit test and copy. Limits: fixed at 40 pt (`types.odin:165`), wider numbers are clamped and cut; it sits at the left of the panel bounds, so it moves away when the bounds move |
| No wrap | **Half**: `Style.wrap = false` lays out one row per line. `State` has only `scroll_y`, `Event` only `dy`, and `host_scroll` (`window.odin:597`) drops `dx`. The end of a long line cannot be reached |
| Strip | **Exists without a layer**: `Window_Chrome` and `run_chrome_window` (`window_chrome.odin`) give drawing, pointer, keys and service. `run_layer_window` takes no chrome and `host_encode` returns before it. Bukko's themed editor windows use a layer |

## 2. Decision
New package `odin/source_editor` over the public API of `rich_editor`. No existing Odin file changes, so existing callers are untouched.
It cannot live below `odin/code_editor`: `tests/code_editor/check.py` refuses Gekko GPU and window imports there.

Horizontal scrolling moves the panel, not the text. `Viewport` has `bounds` and `clip`; paint, hit test, caret and IME rectangles all use
`bounds.x` as origin and `clip` as limit. The package gives wide bounds that start left of the clip. The panel's own gutter would move too, so this
package draws its own, as wide as the numbers need.

**Two things need a change in `rich_editor` and stay blocked here:** a horizontal wheel or trackpad movement (`dx` never reaches a client),
and a strip in a window that has a layer, which is what Bukko's themed editor windows have.
The patch is in the notes as `rich_editor.patch`: `Client.scroll`, an optional `chrome` for `run_layer_window`, and `retired` for a chrome whose
layer frame turned stale. It was type checked in a scratch copy with `rich_editor`, `pdf_bridge` and `workspace_host`, not run.
Whoever joins the slices decides on it. **The implementer does not apply it.** Until then `scroll_by` and the caret move the text sideways.

## 3. Behaviour
1. Numbers count logical lines from 1, right aligned, once per line; wrapped rows and picture rows have none. The width fits the last number, at least three digits.
2. A press on the gutter does nothing. Numbers are never in the text, selection, copy, find or IME.
3. Without wrap, typing or moving the caret past an edge scrolls just enough to show it with a margin of 24 pt. Scrolling away by hand stays until the caret or text changes.
4. The offset is 0 with wrap on, never below 0, never beyond the longest line plus the margin, and lies on device pixels.
5. `set_wrap` works while open. The line at the top stays at the top. Text, selection and undo history do not change. It is refused with `Busy` during a composition.
6. The strip is above gutter and text. A press belongs to where it began: its drags and release go to the same side, wherever the pointer is.

## 4. Public API (`package emaki_source_editor`, all files `#+build darwin`)
```odin
import ed "../rich_editor"  // gpu, window, text from ../../vendor/gekko
Config :: struct {
	line_numbers: bool,
	family:       string,  // of the numbers; lifetime: outlives Source
	size:         f64,     // > 0, finite
	background, foreground: [4]f32,
	strip:        f64,     // height, whole points, 0: no strip
}
Source :: struct { /* config, painter, ten digit sprites, measures, scroll_x, press owner */ }
Frame  :: struct { strip, gutter, text, bounds: gpu.Rect, scroll_x, max_x: f64 }

init         :: proc(s: ^Source, p: ^ed.Panel, config: Config) -> ed.Error
set_config   :: proc(s: ^Source, config: Config) -> ed.Error       // theme or switch while open
viewport     :: proc(s: ^Source, area: gpu.Rect, metrics: window.Metrics, focused: bool) -> ed.Viewport
frame        :: proc(s: ^Source) -> Frame                          // of the last viewport call
set_wrap     :: proc(s: ^Source, wrap: bool) -> ed.Result
scroll_by    :: proc(s: ^Source, dx: f64) -> ed.Result             // positive shows text further right
scroll       :: proc(s: ^Source, e: window.Scroll) -> (owned: bool, result: ed.Result)
open_paint   :: proc(s: ^Source, r: ^gpu.Renderer) -> bool         // close_paint(s) releases
paint_gutter :: proc(s: ^Source, cmd: ^gpu.Command, target: ^gpu.Target, logical: [2]f64) -> bool
Strip :: struct {
	user:    rawptr,
	open:    proc(user: rawptr, r: ^gpu.Renderer) -> bool,
	draw:    proc(user: rawptr, cmd: ^gpu.Command, target: ^gpu.Target, rect: gpu.Rect, logical: [2]f64) -> bool,
	pointer: proc(user: rawptr, event: ed.Event) -> ed.Result,
	service: proc(user: rawptr) -> ed.Result,
	pending: proc(user: rawptr) -> bool,
	close:   proc(user: rawptr),
}
// For a window without a layer. client.viewport may be nil: the whole window is then the area.
run :: proc(s: ^Source, config: window.Config, client: ed.Client, strip := Strip{}) -> (window.Result, ed.Error)
// The same controls as a chrome, for run_layer_window once the patch is in.
Controls :: struct { source: ^Source, strip: Strip, client: ed.Client }
chrome   :: proc(c: ^Controls) -> ed.Window_Chrome
```

Pure arithmetic is in `geometry.odin`, without panel or GPU:
`gutter_width(lines, digit)`, `place(area, strip, gutter, content, scroll_x, scale, wrap) -> Frame`, `reveal_x(caret, visible, scroll_x, margin)`,
and `press_route(owner: ^Press_Owner, kind: ed.Kind, inside: bool) -> (strip: bool)`.

## 5. Rules inside
- `gutter_width = ceil(max(3, digits(lines)) * digit + 12)`; 0 without numbers. `digit` is the widest advance of `0`..`9`.
- `place`: strip, then gutter, then `text` as the clip. `max_x = 0` with wrap, else `max(0, content + 24 - text.width)`.
  `bounds = {text.x - scroll_x, text.y, text.width + ceil(max_x / 256) * 256, text.height}`. The 256-point step keeps the width stable until the next bucket;
  a new width means a new layout. Clamp `content` to 4e6: `rich_editor` refuses coordinates of 1e7.
- Sizes never become negative. With an empty `text` rectangle the panel draws nothing.
- `viewport` runs in `Client.viewport`, where the panel is not busy. If the panel has a valid viewport and no current view, call `ed.layout` first; on
  an error keep the old measures, the host reports it itself. Measure once per `view.inputs.content_key`: the largest `positions[last].x` of text rows, and the
  number of lines. Before the first layout count the line feeds of `ed.state(p).content.text`.
- Reveal only when `selection.head`, `revision` or text length changed since the last call. The caret x is that of the `Position` whose offset is the head, in the row found by binary search.
- `scroll` owns an event only without wrap, inside gutter or text, and with `abs(dx) > abs(dy)`. The new offset is `scroll_x - dx`, times `size` when not precise. Not finite: owned, `Invalid`, no change.
- `scroll_by`, `scroll` and `set_wrap` call `ed.configure` and return its `Result`, so a host redraws and asks for the IME rectangle again.
- `set_wrap`: `Busy` when `ed.marked_range` is present; lay out; take the line of the first row with `y + height > 0`; configure with the new style and offset 0; lay out; `ed.scroll_to_line`; lay out.
  If rebuilding or restoring the line fails, restore the old style and viewport and attempt to restore the old scroll. Return the original error.
- `paint_gutter`: background quad, then per numbered visible row one draw per digit from the ten sprites, baseline by `text.baseline_y` with the line height of the style. Clip is the gutter.
  Use `overlay_pass`, `begin_overlay`, `emit_quads`, `emit_draws`, `end_overlay` like Bukko's `text_vim/strip.odin`. No direct Metal.
- Digit sprites are rebuilt when colour, size, family or scale changed. This is only safe while no frame is outstanding: layer and chrome windows have a single frame slot (`window.odin:170`) and encode when it is free.

## 6. Ownership and failure
- `Source` borrows the panel and never frees it. It must not move while a window is open. `run` returning does not end either.
- The panel's own `Style.gutter` must be off. `init` returns `Invalid` when it is on, for a nil or unready panel, or for invalid config. Use a positive Gekko font size, RGBA in [0,1], and a nonnegative whole-point strip.
- `open_paint` builds the painter and primes enabled digit sprites; `close_paint` frees sprites first, then the painter, and may be called twice or after a partial open.
- If a digit cannot be drawn, `paint_gutter` returns false and the window fails with `Paint`, like every other control.
- In a quarantined window everything stays allocated. `run` cannot report quarantine, as `run_chrome_window` cannot: a caller keeps panel and source when `p.adapters != 0`.

## 7. What Bukko does
1. `init` after `init_source`; call `viewport` in its own viewport proc with the area left over by its find and Vim bars.
2. In its layer: `open_paint` in `open`, `paint_gutter` after the panel is encoded, `close_paint` in `close`. Its layers already read `p.vp.bounds` and `p.vp.clip`.
3. Theme change: `set_config`, then redraw so the viewport samples the new config. Menu item for wrap: `set_wrap`, then make the layer pending so the window redraws.
4. After the patch: `client.scroll` calls `scroll`, and `chrome` goes into `run_layer_window`.

## 8. Tests (`odin/source_editor`)
| Test | Expectation, worked out by hand |
| --- | --- |
| `gutter_fits_the_last_number` | digit 9: 1 and 999 lines give 39, 1000 gives 48, 100000 gives 66 |
| `place_by_hand` | area {10,20,300,200}, strip 30, gutter 40, content 500, offset 100, scale 2: text {50,50,260,170}, max 264, bounds {-50,50,772,170} |
| `offset_stays_in_range` | -5 gives 0; 900 gives 264; 10.3 at 2x gives 10.5; wrap gives 0 and bounds equal to text |
| `reveal_moves_only_as_needed` | visible 260: caret 500 from 0 gives 264; caret 100 from 90 gives 76; caret 200 from 90 stays 90 |
| `press_keeps_its_owner` | down in strip, drag and up in text: all strip; the reverse: none |
| `caret_past_the_edge_scrolls` | real panel, one long line, `End`: `bounds_for_range` was absent and is now inside the clip; `Home` gives 0 |
| `hit_after_sideways_scroll` | a press at the drawn x of a `Position` selects its offset, at offset 0 and at 137 |
| `numbers_stay_out_of_copy` | select all and copy returns the source bytes; a press in the gutter changes no selection |
| `wrap_switch_keeps_place` | line 40 at the top before and after; text, revision and selection equal; `Busy` while marking |
| `manual_scroll_is_kept` | `scroll_by(80)` then three `viewport` calls: still 80; one typed letter reveals the caret |
| `wheel_axis` | dx -30, dy 5: owned, +30; dx 5, dy -30: not owned; NaN: `Invalid`, offset unchanged |
| `gutter_pixels` (1x, 2x) | foreground ink beside rows 1 to 3; at offset 200 the gutter pixels are equal and no text colour is in them |
| `failed_allocation` | each allocation refusal in `open_paint` leaves no live sprites, painter, or allocations. A clean retry opens |
| `strip_chrome_delivers_a_whole_press` | the application callback receives the whole strip gesture and never receives a gesture that began in text |

Controls, each a one-line replacement in a copy that must fail the named test: reveal always 0 (`caret_past_the_edge_scrolls`);
`bounds.x = text.x` (`hit_after_sideways_scroll`); clip widened to the area (`gutter_pixels`); owner taken from the current point (`press_keeps_its_owner`).
No Lean or Quint: the state is one clamped number and one press owner, both covered by the tables.

## 9. Gate task
`verify:source-editor` runs in `mise run test`. It checks the production dependency closure,
builds the package tests in the modes selected by `scripts/check_modes.py`, and checks four
isolated controls. The joined run passed all 14 clean tests and rejected all four controls.
The tests use offscreen rendering. Layered chrome and wheel forwarding remain open.

## 11. Open
- The patch of section 2. After it: `c.scroll` in `run`, and tests in `rich_editor` for wheel order, chrome after layer, and `retired` on a stale layer.
- Selection does not scroll by itself when a drag leaves the text; the panel ignores points outside the clip, also vertically today.
- A wheel over the gutter at offset 0 does nothing: the panel only takes points inside its bounds.
- Pictures in source text take the width of the bounds, so without wrap they can be wider than the window. Long-line performance at 100 KB and above has no runtime measurement.

Gekko gaps: none. Duplicate: Bukko's `text_vim/strip.odin` and `find_bar` each build their own text labels, as this gutter does; a cached label belongs in Gekko.
