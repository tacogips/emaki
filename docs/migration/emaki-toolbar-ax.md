# The Rich toolbar for VoiceOver

Slice `emaki-toolbar-ax`, base `9df55080`, designed 2026-12-31.

## 1. The gap, checked against the current code

**The finding holds.** No Odin file of Emaki imports `gekko/accessibility`, so no pane attaches the bridge yet.

| Fact | Where |
|---|---|
| The workspace leaves the bridge out, for a reason that no longer applies | `odin/workspace_host/rich_tools.odin:8-11` |
| The example does the same | `examples/rich_editor/tools.odin:7-8` |
| The names exist but only tests can read them | `odin/rich_tools/tools.odin:95`, `name` |
| `press` is described as the path of accessibility, and nothing calls it from there | `odin/rich_tools/tools.odin:384`, `press` |
| Outdated Gekko gaps 5 and 6 | `docs/migration/emaki-rich-blocks.md:534-537`, `:610` |
| The parity row says that VoiceOver does not see the buttons | `ODIN-PARITY.md:178` |

A prototype in a scratch copy closed the gap in both hidden windows. It is evidence and a starting point, not reviewed code: `prototype.patch`, `prototype-view_access.odin.txt`, `design-probe-workspace.log` and `design-probe-example.log` in the notes directory of this slice.

| Measured in the prototype | Result |
|---|---|
| Buttons read from the native view | 10 `AXButton` elements below one group |
| "Bold" on screen | (4, 586), 24 high. The content area starts at y 62 and is 600 high, the button is at top 52: 62 + 600 - 52 - 24 = 586 |
| Press "Bold" with all text selected | one history entry, then the same native object reports selected |
| Marked text with the bridge attached | composes and commits; a button refuses a press meanwhile |
| Rich panned out of view | the group is gone, and returns with the pane |
| Window made 400 points wide | "Insert drawing" moved to the second row, at y 558 |
| Close during a composition | no leak in the tracked allocator, GPU work settled |
| `examples/rich_editor`, hidden | "Align center" pressed once and then reports selected |

The prototype widened both panes of the fixture to the full window. That is needed to hide Rich.

## 2. What the user gets

1. VoiceOver enters the Rich pane and finds the group "Formatting toolbar".
2. It reads "Bold, button", "Align left, selected, button", "Insert image, button". A button that cannot be used now is dimmed.
3. Control-Option-Space runs the command of a click. The text keeps the keyboard focus and the VoiceOver cursor stays on the button.
4. Moving the strip, resizing the window or closing the pane moves or removes the elements.

## 3. Decisions

**Canvas elements instead of `accessibility.publish`.** Steps 1, 2 and 5 of section 4 in `gekko-design.md` stay: attach, wake, detach. Steps 3 and 4 use `canvas_*` of the same Gekko package, for these reasons:

| | `publish` | `canvas_*` |
|---|---|---|
| Element after a state change | every native object is replaced (`view_darwin.odin`, `native_publish`) | keeps its identity |
| Press queued just before a redraw | carries an old generation and is to be ignored, so it is lost | names a button and is checked again when taken |
| Equal input | needs a comparison in Emaki | `nodes.put` returns early, without allocation |
| Several panes on one view | must be merged into one list of 64 | one canvas per pane, up to 4 |
| Objects when nobody asks | created on every publication | created on the first query |

With `publish`, pressing "Bold" would replace the button under the VoiceOver cursor.

**Pressed state.** A momentarily held mouse button means nothing to VoiceOver. The element is *selected* when the format applies:

- a style: the selected text is not empty and the newest span that covers all of it and sets this style says yes. This is the value that `toggle_style` negates.
- an alignment: that of the line with the caret.
- Insert buttons: never.

The painted toolbar does not show this state. That stays as it is, see section 11.

**A press on an unfocused Rich pane** focuses that pane first, as a click does. A pane that has the focus keeps it.

**Failure to attach** is not fatal. The toolbar works without elements and one line goes to standard error. A bridge that cannot detach is fatal, because the view is about to go away.

**During a strip animation** the elements keep their last place. They are updated when the last frame of the animation is published.

## 4. Invariants

1. Every visible button is exactly one element. A hidden or fully clipped button is none.
2. A press runs `rich_tools.press` at most once, for the button with that id, and only if it is visible and enabled when the press is taken.
3. A press never edits inside the native call. It only asks for a service turn.
4. Equal input to `sync` allocates nothing and replaces no element.
5. A failed `sync` hides the region. It never leaves half of an update.
6. The bridge is open only between a successful attach and one successful detach. The detach happens before the view and the renderer go away, also when pane setup is refused.
7. The text session stays bound to the view while the bridge attaches, updates and detaches.

## 5. Packages and API

`odin/view_access` is new. It is the reusable piece: the adapter between Gekko's bridge and any painted controls of one window. It knows no pane or toolbar. It imports only `vendor/gekko/accessibility`, `vendor/gekko/window` and `base:runtime`.

```odin
package view_access

REGIONS  :: ax.MAX_CANVASES // 4
CAPACITY :: 32              // least number of nodes of a region

Node    :: ax.Canvas_Node
Rect    :: ax.Canvas_Rect
Request :: #type proc(user: rawptr)

Access :: struct {
	bridge:    ax.Bridge,
	regions:   [REGIONS]ax.Canvas,
	shown:     bit_set[0 ..< REGIONS; u8],
	up:        bool,
	waiting:   bool,   // a press was accepted and not yet taken
	request:   Request,
	user:      rawptr, // lifetime: owned by the host until close succeeds
	allocator: runtime.Allocator,
}

open    :: proc(a: ^Access, w: ^window.Window, request: Request, user: rawptr, allocator: runtime.Allocator) -> bool
close   :: proc(a: ^Access) -> bool // repeatable; false: a native call is on the stack
is_open :: proc(a: ^Access) -> bool
pending :: proc(a: ^Access) -> bool
sync    :: proc(a: ^Access, region: int, name: string, clip: Rect, nodes: []Node) -> bool
hide    :: proc(a: ^Access, region: int) -> bool
next    :: proc(a: ^Access) -> (region: int, id: u64, ok: bool)
```

- `Access` is zero initialized and keeps its address from `open` to a successful `close`.
- `sync` takes view points with a top-left origin. It makes the region exactly `nodes`. An empty clip or no nodes hides it. A region has room for `max(len(nodes), CAPACITY)` nodes, fixed when it is shown.
- `next` clears `waiting` when no region has a press left. A press of a region that was hidden meanwhile is dropped.

Additions to existing packages:

```odin
// odin/rich_commands/commands.odin. toggle_style uses style_on, so there is one definition.
style_on   :: proc(c: ^Rich_Commands, style: Inline_Style) -> bool
head_align :: proc(c: ^Rich_Commands) -> rich.Block_Align

// odin/rich_editor/editing.odin
Format :: struct {styles: bit_set[rc.Inline_Style], align: rich.Block_Align}
format :: proc(p: ^Panel) -> Format // zero for a closed panel

// odin/rich_tools/access.odin, new
TOOLBAR_NAME :: "Formatting toolbar"
nodes      :: proc(t: ^Tools, out: ^[ACTIONS]ax.Canvas_Node) -> int
press_node :: proc(t: ^Tools, id: u64) -> re.Result
```

`nodes` reads the published boxes: `id` is the box id (action + 1), `frame` is `box.rect`, `name` is `name(action)`, `order` is the index. `press_node` does what the release of a click does: it leaves keyboard mode, calls `press` and sets `handled` and `redraw`. For an unknown, invisible or disabled button it returns the zero result.

## 6. How it runs

**Workspace**, in the new file `odin/workspace_host/access.odin`:

1. `workspace_setup` calls `access_open(ws, app)` *before* `attach`, so that a refused pane setup closes a live bridge. It does nothing without `cfg.rich_editing`, a Rich pane or a window. Offscreen stages have no window.
2. `access_dirty` is set where a frame is published (`frame_end`, unless `h.anim`), in `pane_visibility` and in `kit_close`.
3. `service_needed` includes `access_demand`: open, and dirty or a waiting press.
4. `access_service` runs after `rich_tools_service`. It takes the presses first, then clears `access_dirty` and syncs. It returns at once while the host is busy. Presses wait while `dec.blocked`.
5. The nodes come from `kit_layout` with the clip of `kit_band_clip`. The region is hidden unless the pane has a kit, is not `Offscreen`, and has a visible placement.
6. The wake calls `service_ensure`. In a hidden run Gekko's service hook sees the demand by itself.
7. `workspace_close` calls `va.close` after the check that no IME is attached and before `sw.native_close`. On false: `close_fatal("accessibility still attached")`. `session_clear` also requires a closed `Access`.

**Example**, in `examples/rich_editor/tools.odin`:

1. `open` opens the access as its last step.
2. `encode` sets `access_dirty`. `pending` includes it and a waiting press.
3. `service` first runs `rt.service`. If that changed nothing it takes one press, and the editor settles the result like that of a click. Then it syncs.
4. The wake calls `window.request_display`. The draw starts the service timer when needed. `rich_editor` needs no change for this.
5. `close` closes the access first. It also runs after a partial open. On false it reports and exits, as for the video.

A theme change alters colours only. It leads to a new frame and an equal `sync`.

## 7. Ownership and failures

| Object | Owner | Released |
|---|---|---|
| Bridge and canvases | `Access` in `Workspace` or `Toolbar`, both at a stable address | `va.close` |
| Names of nodes | copied by Gekko with `Access.allocator` | with the node |
| Native elements | Gekko; a client may retain one | revoked on removal; afterwards it refuses every press |
| `user` of the wake | the host | after `va.close` |

| Failure | Result |
|---|---|
| Attach refused | no elements, message on standard error, window runs |
| Allocation fails in `sync` | region hidden, `sync` returns false, next published frame tries again |
| Detach refused | process ends before the view is released |
| GPU frames never drain in the example | the editor already skips `chrome.close` and reports failure, and the program exits. The bridge is not detached on this path |

## 8. Formal checks

None new. The queue and the acceptance of a press are Gekko's and have a model there. What Emaki adds is one flag for a waiting press and one for a changed frame, both on the main thread. `style_on` replaces a loop in `toggle_style` and must not change its result. The existing checks of `rich_commands` cover that.

## 9. Acceptance tests

Expected values come from the arithmetic given here. No test starts VoiceOver.

**`odin/view_access/access_test.odin`**, on a bare view through `ax.test_attach_view`:

| Test | Expectation |
|---|---|
| `equal_input_is_quiet` | Two equal syncs give the same native object and an unchanged allocation count. A changed `selected` keeps the object. |
| `press_comes_back_once` | A press asks for service once, `pending` is true, `next` returns region and id once, then `pending` is false. A disabled button refuses. A press followed by `hide` returns nothing, and the retained old element refuses. |
| `close_is_exact` | `close` inside the request returns false. Afterwards it returns true, the class of the view is the original one, a second `close` is true, and the access opens again. |
| `failed_sync_hides` | With an allocator that fails at the 1st, 2nd and every later allocation, `sync` returns false and the view has no group. The next sync with memory works. No leak. |

**`odin/rich_tools/tools_test.odin`**, every label 40 by 20 points, so a button is 56 by 28, in an area 400 wide:

| Test | Expectation |
|---|---|
| `nodes_follow_rows` | Usable width 392. Six buttons need 6 x 56 + 5 x 4 = 356 and a seventh 416, so rows of 6 and 4. "Bold" at (4, 4), "Align right" at (4, 36). Names as in the table of `emaki-rich-blocks.md`. With a clip 32 high there are 6 nodes. "Align left" is selected in new text; after a press on "Align center" only that one is. |
| `node_press_is_a_click` | "Bold" on selected text adds one history entry and `nodes` reports it selected; again, and it is not. While composing every node is disabled and `press_node` returns `handled = false` without a history entry. An unknown id does nothing. |

**`odin/rich_commands/commands_test.odin`**, `test_style_on_follows_toggle`: false for an empty selection, true after a toggle over it, false for a wider selection, false after a second toggle.

**`odin/rich_editor/blocks_test.odin`**, `format_of_selection`: styles and alignment of a panel, zero for a closed one.

**`tests/rich_blocks/main.odin`**, native window that is never shown, read through Objective-C calls. Both panes get `strip.proportion(1, 1)`. New scenarios, placed before `close_while_composing`:

| Scenario | Expectation |
|---|---|
| `toolbar_elements` | One group "Formatting toolbar" with the ten names in order, role `AXButton`, enabled. Screen rectangle of each: x = content.x + left, y = content.y + content.height - top - height, from the box and from `contentRectForFrameRect:` of the window. |
| `toolbar_press` | Text selected, "Bold" pressed. No history entry inside the call and exactly one after service. The same object is now selected, and the text session is still bound. |
| `toolbar_marked_text` | During a mark every button is disabled and refuses. The mark commits, and the buttons are enabled again. |
| `toolbar_quiet` | Ten forced frames keep all ten native objects. |
| `toolbar_hidden` | With Code focused there is no group. A retained old button refuses. After focusing Rich the group is back. |
| `toolbar_resized` | At 400 points width "Insert drawing" is on the second row: 28 points lower than "Bold". |

The verdict also requires `!va.is_open(&ws.access)`. Closing while composing now covers the bridge too.

**`odin/workspace_host/startup_fixture`**: the `partial` case sets `rich_editing`. `Startup_Probe` gets `access_seen`, set in `workspace_close` if the access is open before `va.close`. The case requires it and a closed access after the run.

**`examples/rich_editor/access_test.odin`**, `toolbar_press_in_hidden_window`: an unattended run with `Client.driver` finds "Align center", presses it, sees one more history entry and the button selected, and closes the window. No leak.

### Mutation controls

Added to `MUTATIONS` in `tests/rich_blocks/controls.py`. Each must fail its own test for its own reason.

| Name | Change | Rejected by |
|---|---|---|
| `access-name` | `nodes` uses `label(a)` instead of `name(a)` | `rich_tools.nodes_follow_rows`: expected "Bold", got "B" |
| `access-disabled` | `press_node` no longer looks at `disabled` | `rich_tools.node_press_is_a_click`: `handled` is true while composing |
| `access-wake` | the wake does not set `waiting` | `view_access.press_comes_back_once`: `pending` is false |

Once by hand, noted in the report: without the call of `access_open` the fixture fails at `toolbar_elements`.

## 10. The task `verify:rich-blocks`

The task exists (`mise.toml:2687`) and is in `[tasks.test] depends`. Keep both. Change only these lines:

```sh
# after the other dependency checks; replaces the existing odin/rich_tools line
python3 -B "$deps" odin/view_access --require vendor/gekko/accessibility --forbid odin/rich_tools --forbid odin/rich_editor --forbid odin/workspace_host --forbid odin/strip_window --forbid vendor/gekko/gputest --forbid-tests-under odin
python3 -B "$deps" odin/rich_tools --require odin/widgets --require odin/rich_editor --require vendor/gekko/accessibility --forbid odin/view_access --forbid odin/strip_window --forbid odin/workspace_host --forbid odin/rich_media --forbid vendor/gekko/dialogs --forbid vendor/gekko/gputest

# lists: a new one, and names appended to existing ones
access=view_access.equal_input_is_quiet,view_access.press_comes_back_once,view_access.close_is_exact,view_access.failed_sync_hides
tools=...,rich_tools.nodes_follow_rows,rich_tools.node_press_is_a_click
editing=...,rich_editor.format_of_selection
commands=rich_commands.test_style_on_follows_toggle,rich_commands.test_toggle_style_whole_cover_and_negation,rich_commands.test_toggle_style_empty_selection_keeps_redo
example=...,main.toolbar_press_in_hidden_window

# in the loop: two new suites, and new counts
suite 4 "$d/access-$mode.log" "$d/access-$mode" odin/view_access "$access" "$@"
suite 3 "$d/commands-$mode.log" "$d/commands-$mode" odin/rich_commands "$commands" "$@"
suite 8 ... odin/rich_tools ...      # was 6
suite 6 ... odin/rich_editor ...     # was 5
suite 3 ... examples/rich_editor ... # was 2
```

`tests/rich_blocks/check.py`: `SCENARIOS` gets the six new names before `close_while_composing`.

## 11. Left open

- **A hand run with VoiceOver** in a shown window. Row 178 stays open for it.
- **Painting the selected state.** Sighted users still do not see that Bold applies. Rust does not show it either.
- **Other controls**: the Lasso button, the tools of Draw, Diagram and Reader, and the text itself. They can use regions 1 to 3.
- **More than four panes** with controls at once need more than `MAX_CANVASES`.

## 12. Gekko gaps

- `ime.slot_ptr` checks only the exact class (`gekko-design.md`, section 3). Emaki is not affected.
- `accessibility.publish` replaces all elements on every change. Not needed here.
- No missing primitive, and no new Metal or framework binding in Emaki.
- Duplicates with Bukko were not looked for, because that repository is outside this checkout.

## 13. Implementation

Stay out of `odin/rich_layout` and `odin/code_editor`. Run the type check after every edit.

1. `odin/rich_commands/commands.odin`: add `style_on` and `head_align`. Let `toggle_style` call `style_on` for `current`, after its test for an empty selection. Add the test. Run `odin test odin/rich_commands` once, since the gate has no `test:rich-commands`.
2. `odin/rich_editor/editing.odin`: add `Format` and `format`, with the test.
3. `odin/rich_tools/access.odin`: add `TOOLBAR_NAME`, `nodes`, `press_node`, with the two tests. Correct the comment of `press` only if it no longer fits.
4. `odin/view_access/access.odin`: section 5. Start from the prototype, and pass the allocator to `open` instead of using `context.allocator`. Split `open` into the attach and a private `adopt`, so tests can attach a bare view. Add the four tests.
5. `odin/workspace_host/workspace.odin`: fields `access: va.Access` and `access_dirty: bool` in `Workspace`. Set `access_dirty` at the end of `frame_end` unless `h.anim`.
6. `odin/workspace_host/access.odin`: `access_open`, `access_wake`, `access_demand`, `access_service`, `kit_press`, as in section 6. The wake sets `context = ws.app.ctx` and returns if `ws.app` is nil. `access_open` takes `app`, because `attach` has not set `ws.app` yet.
7. `odin/workspace_host/native.odin`: call `access_open` before `attach` in `workspace_setup`. Close in `workspace_close` and extend `session_clear`. Differs from the prototype, which opened after `attach`.
8. `odin/workspace_host/schedule.odin`: demand in `service_needed`, `access_service` after `rich_tools_service`. `pane.odin`: set `access_dirty` in `pane_visibility`. `rich_tools.odin`: set it in `kit_close`, and replace the outdated part of the header comment.
9. `examples/rich_editor/tools.odin`: section 6, and its header comment. Add `access_test.odin`.
10. Extend `tests/rich_blocks/main.odin` and `check.py`, and the startup fixture with its probe field.
11. Add the three controls, and change the task as in section 10.
12. Documents:
    - `ODIN-PARITY.md` row 178: remove "The buttons are not visible to VoiceOver. The Rust file set no labels either, so this is not a gap of the port." Write instead that each button is an accessibility element with name, state and rectangle, tested in hidden windows, and add VoiceOver to the hand run. Link this design. Keep `[ ]`.
    - `emaki-rich-blocks.md`: mark gaps 5 and 6 and the note at line 610 as closed by this slice.
    - `examples/rich_editor/README.md`: one sentence on VoiceOver.
    - `ODIN-PACKAGES.md`: a short entry for `view_access`.
13. Run `verify:rich-blocks` once with `ODIN_CHECK_CONTROLS=1`, then `test:workspace-host`, `test:rich-editor`, `verify:packages` and `verify:safety`. Run the tests of `view_access` once more with `-sanitize:address`. Report what was not run. The complete `mise run test` is left for the merge.
