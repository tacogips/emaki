# Reporting changes to marked-text geometry

Slice `emaki-candidates-follow`, base `608c3108`, designed 2026-12-31. Line numbers are those of the base.

Evidence: `report.md`, `positions.log` and `shots/` in the notes directory of this slice (second hand run with the real Japanese input method), and a probe in scratch space (section 1.4). Only this file was added to the checkout.

## 1. Gap

### 1.1 Cause

AppKit keeps the answer of `firstRectForCharacterRange:actualRange:` until the view's context receives `invalidateCharacterCoordinates`. Gekko sends that with `ime.invalidate_coordinates(view)` (`vendor/gekko/ime/geometry.odin:75`). Emaki calls it on attach, edit and selection change. Nothing calls it because a presented frame moved the text.

| View | Calls today | Missing |
|---|---|---|
| Code | `odin/workspace_host/code_text.odin:44, 97, 107, 177, 191` | scroll, resize, pane slide, scale |
| Rich pane | `text_route.odin:215`, `rich.odin:219` | same |
| Stream | `text_client.odin:154`, `stream_pane.odin:403` | same |
| Rich window | `odin/rich_editor/window.odin:387` in `settle`, `native.odin:341` through `Bridge.invalidate` | a scroll that only asks for a redraw |
| mac editor | `odin/mac/host.odin:367, 369, 509, 658`, `commands.odin:180, 203, 373`, `vim_native.odin:184` | nothing for scroll and resize, but the calls come before the frame and two come from inside a text transaction |
| Terminal | none | everything |
| Composer window | none | everything |

The workspace calls go through `text_invalidate` (`text_client.odin:183`). Several run inside an input method delivery (`text_route.odin:215`, `stream_pane.odin:403`, `code_text.odin:177, 191`, `native.odin:341`).

No view reacts to a window move. Gekko's window delegate has no `windowDidMove:` (`vendor/gekko/window/classes.odin:305-313`) and a move presents no frame.

### 1.2 Hidden marked text reports a place outside the window

A refused query becomes a zero rectangle at the origin of the screen (`vendor/gekko/ime/appkit.odin:598`).

| View | Behaviour when the text is out of sight |
|---|---|
| Code | `code_caret_rect` refuses (`code_text.odin:225-254`) |
| Rich, pane and window | `clip_to_text` refuses (`odin/rich_editor/panel.odin:613`) |
| Stream | `stream_caret` refuses an empty intersection (`stream_pane.odin:411`) |
| mac | refuses with Vim (`odin/mac/geometry.odin:163`), reports a place outside the content without Vim |
| Terminal | `proj_caret` never clips (`odin/terminal/view/ime_view.odin:299`) |
| Composer window | Code mode never clips. Rich mode refuses (`odin/composer/native/draft_geometry.odin:118`) |

### 1.3 Views that need nothing

- **Diagram and Draw labels.** They take typed characters through the key route (`diagram_window/run.odin:203`, `drawing_window/run.odin:171`, `workspace_host/canvas.odin:252`). There is no text client, so no marked text and no candidate window can exist. Input method support for labels is a separate feature.
- **Document viewer.** Its client is read-only and never has marked text. It can lend its view to an application's field (`Area.takes_view`, `odin/document_host/native/viewer_chrome.odin:88`). That is the only route for a single line field in Emaki, and it is covered.
- **Examples.** `rich_editor`, `file_editor` and `source_editor` use the window of `odin/rich_editor` and are covered by it. `file_window` is read-only.

### 1.4 Reproduction

A scratch copy of the `tests/stream_pane` fixture, with a counting input context and a forced backing scale factor, passed its own journey at 1x and 2x. With marked text in the Stream draft, a scroll of 5 points moved the reported rectangle from y = 312 to y = 317. The invalidation count stayed at 31. The scroll was set directly and no frame was presented in between, so the tests of section 8 must repeat it through the real wheel path.

## 2. User journey

1. The user composes Japanese text in any Emaki view and opens the candidate window.
2. They scroll, resize or move the window, change its scale, slide the pane, or an edit above moves the line. When the reported marked-text rectangle changes, Emaki tells the input context to invalidate its character coordinates.
3. They scroll the marked text out of sight. A geometry query reports the nearest visible pane edge when one is available.
4. They scroll back. A geometry query reports the visible marked text again. The composition stays active.

In the 2027-01-01 comparison recorded in `apple.md` for `emaki-gekko-input`,
macOS left the open Japanese candidate list stationary in both Apple's NSTextView
and Emaki Code during scrolling, window moves and resizing. Both runs observed
zero movement in both applications.

## 3. Invariants

1. **Once per change.** A committed frame tells the context at most once, and only if an anchor rectangle differs from the one last told.
2. **Only with marked text.** Without a mark nothing is sent and nothing is remembered.
3. **Never inside a callback.** Nothing is sent while the session is busy, pinned, delivering or in `keyDown:`, or while an earlier notification is still on the stack.
4. **Same answer as AppKit gets.** The compared rectangles come from the public client messages of the view, including every gate and permit.
5. **Never outside the pane.** A query inside the mark is answered with a rectangle inside the visible part of the text area. If no part of the pane is visible, the query is refused as today and nothing is sent.
6. **Unmarked text is unchanged.** A hidden range outside the mark still misses. `tests/code_ime` and `odin/mac/hop_native_test.odin:1178-1206` assert this.
7. **One owner.** `ime.invalidate_coordinates` is called in one Emaki file only.

The first frame that shows a new mark tells once. AppKit may have asked before the view scrolled the caret into sight. That is the only call without an earlier rectangle to compare with.

## 4. Package and API

New package `odin/caret_follow`, package name `emaki_caret_follow`. It imports `vendor/gekko/ime`, `base:intrinsics` and `core:sys/darwin/Foundation`. It must not import the window, GPU or any Emaki package. Pure code is in `follow.odin`, AppKit messages in `caret_follow_darwin.odin`.

```odin
Look :: enum {Busy, Unanswered, Unmarked, Marked}

// Screen rectangles of the empty range at the start of the mark and at the start of the selection.
Anchors :: [2]ime.Rect

// Zero value is ready. The owner is the host of the view. Main thread only.
Follow :: struct {
	seen:    Anchors,
	origin:  ime.Rect, // screen place of the view's top left corner at the last look
	valid:   bool,     // seen was told and the mark still exists
	telling: bool,
}

step :: proc(f: ^Follow, look: Look, at: Anchors) -> (tell: bool)
presented :: proc(f: ^Follow, view: rawptr) -> (told: bool) // after a committed frame
moved :: proc(f: ^Follow, view: rawptr) -> (told: bool)     // from a service tick
inside_mark :: proc(v: ime.View, lo, hi: int) -> bool
clamp_visible :: proc(r, visible: ime.Rect) -> (ime.Rect, bool)
```

**`step`** is the whole decision:

| Look | Effect |
|---|---|
| `Busy`, `Unanswered` | no change, false |
| `Unmarked` | `valid = false`, false |
| `Marked`, `valid` and `seen == at` | false |
| `Marked` otherwise | `seen = at`, `valid = true`, true |

**`presented`** returns false at once for a nil view or while `telling`. Then:

1. `s := ime.bound_session(view)`. A nil session is `Unmarked`. `s.busy > 0 || s.pins > 0 || s.delivering || s.in_key_down` is `Busy`.
2. Send `hasMarkedText`. False is `Unmarked`.
3. Send `markedRange` and `selectedRange`. A location of `NSNotFound` is `Unanswered`.
4. Send `firstRectForCharacterRange:actualRange:` for the empty range at each start. An actual location of `NSNotFound` is `Unanswered`.
5. Store `origin` from `ime.view_to_screen(view, {})`. A failure is `Unanswered`.
6. If `step` returns true, set `telling`, call `ime.invalidate_coordinates(view)`, clear `telling`. The state is stored before the call, because AppKit may ask for the rectangle synchronously.

After step 6 `f` must still be alive. Hosts own it in the struct that outlives their window.

**`moved`** returns false unless `valid` and the origin differs from `f.origin`. Otherwise it does what `presented` does. It costs one conversion per tick.

**`inside_mark`** is `v.has_mark && v.mark_lo <= lo && lo <= hi && hi <= v.mark_hi`.

**`clamp_visible`** works on each axis with the interval `[a, a+n]` and the visible interval `[p, p+m]`:

| Case | Result |
|---|---|
| `m <= 0` or any value not finite, or `n < 0` | not ok |
| `n == 0` and `p <= a <= p+m` | unchanged |
| positive intersection | the intersection |
| otherwise, at or before `p` | start `p`, length `min(1, m)` |
| otherwise | length `min(1, m)`, ending at `p+m` |

It works in view points with a top-left origin, before the conversion to the screen.

## 5. Caret queries

Every hook keeps its present path. Only when that path misses because of clipping, and `inside_mark(v, lo, hi)` holds, it returns the unclipped caret at `lo` passed through `clamp_visible`. The actual end is `hi`, because Gekko refuses a non-empty request with an empty answer (`route.odin:191`). A miss for any other reason (stale text, bad range, no layout) stays a miss.

| Hook | Unclipped caret | Visible area |
|---|---|---|
| `code_caret_rect` | `{content.x + x, top, 0, lh}`. `x` of `code_layout_caret` is measured from the start of the row, while `top` and `clip` are in view points (`code_fragment` adds the same origin, `code_text.odin:264`) | `clip` |
| `bridge_caret` | new private `edge_caret(p, unit)` in `odin/rich_editor/follow.odin`: the first non-secondary position with this unit in `rl.view(&p.plan).rows`, plus `window_origin(p)`; height of its row | `p.text_clip` |
| `stream_caret` | the caret of `draft_caret_rect` | `input` intersected with `b.body_clip` |
| `host_caret_hook` | `x0`, `top`, `hh` | `metalview.committed_content(&h.view)`, with and without Vim |
| `proj_caret` | `x`, `y`, `w`, `h` before `to_screen` | `view_content(v)` |
| `route_caret` | the caret of `draft_caret_rect` | the editor pane that `sync_panes(a)` returns |

mac without Vim, the terminal and the composer's Code mode do not miss today. There the clamp applies to every query inside the mark. Queries outside the mark keep their present answer.

In Rich mode `rich_caret_rect` clips by itself. Split it: a private procedure returns the unclipped position, `rich_caret_rect` clips it as before, and new `draft_mark_rect(a, offset_utf16) -> (Draft_Rect, bool)` returns the clamped one for both modes. `stream_caret` and `route_caret` use it when the query lies in the mark, so a hidden Rich draft works in Stream too.

## 6. Call sites

| Host | Field | After a committed frame | On a tick |
|---|---|---|---|
| Workspace | `Workspace.follow` | new `workspace_disposition`, set in `native.odin` next to the other hooks, before the teardown override at `:446` | `schedule_dispatch` |
| Rich window | `Host.follow` | new `host_disposition`, set in `run_window_impl` only when `read_key == nil && run == nil` | `service_body` |
| mac | `Host.follow` | new `host_disposition`, which does nothing in `.Smoke` and otherwise calls `host_follow(h)` | `host_tick` |
| Terminal | `Host.follow` | new `host_disposition` | `host_tick` |
| Composer window | `Adapter.caret_follow` | end of `route_disposition` when `committed` | none |
| Viewer | `Viewer.follow` | new `viewer_disposition` | none |

Each disposition returns at once unless `committed`, and when its host is closing or has no view. The workspace has one view for all panes, so one `Follow` is enough: a pane change ends the mark or moves the anchors.

The composer's field cannot be called `follow`: `Adapter` has `using history: sh.State` (`adapter.odin:55`), and `State.follow` (`odin/stream_history/selection.odin:17`) is the scroll state of the history. Odin refuses the second name.

A tick is needed only while a mark is followed. Each host needs both a condition that keeps its timer and a place that starts it:

| Host | Keeps the timer | Starts the timer |
|---|---|---|
| Workspace | `\|\| ws.follow.valid` in `service_needed` | `workspace_draw`, as today: its deferred `service_ensure` sees the occupied frame slot (`host_needs_service`). The disposition follows in the same turn, so the next tick already sees `valid` |
| Rich window | `if h.follow.valid {return true}` in `timer_needed`, after its closing check | `host_draw`, as today: its deferred `timer_ensure` sees the occupied frame slot |
| mac | `&& !h.follow.valid` in the condition of `host_tick` that invalidates the timer | **new:** `host_disposition` |
| Terminal | nothing to add | runs from `init` to close |

In mac nothing else starts it. `timer_start` is called only by `retain_damage` (`host.odin:329`, when the GPU is at capacity) and for `.Smoke` in `host_init` (`:430`). An ordinary draw, key or text event leaves the timer off, and a window move would never be seen. So:

```odin
// mac, after a committed frame. The caller holds the dispatch, no tick is on the stack.
host_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	h := (^Host)(user)
	if !committed || h.mode == .Smoke || h.failed || .Attached not_in h.up {return}
	host_follow(h)
	if h.follow.valid {_ = timer_start(h)}
}
```

`host_follow(h)` only calls `cf.presented(&h.follow, rawptr(h.native.view))`. Starting here is safe:

- Gekko calls the disposition on the main thread, from the display cycle (`vendor/gekko/window/session.odin:725`). `request_display` only marks the view, so no draw runs inside a tick.
- `timer_start` returns true for an active timer and releases an invalidated one first (`host.odin:688`). It never makes a second timer.
- The check of `.Attached` keeps a closing host from starting a timer. `host_close` invalidates and releases it as today and sets `h.follow = {}`.
- A refused start does not fail the host. The next committed frame tries again. Until then only a window move is missed.

`host_tick` calls `cf.moved` after `drain_slots`, not in `.Smoke`, and before the condition that invalidates the timer. When the mark ends, the next frame clears `valid` and the next tick stops the timer.

Remove every other call: `text_invalidate` and its callers, `invalidate_input` and `bridge_invalidate` in `rich_editor/window.odin`, `invalidate_input_context` and its callers in mac. Keep the field `Bridge.invalidate`: Bukko sets it and `round2_test` counts it. Emaki's own hosts leave it nil. `native.odin:341` already accepts nil.

## 7. Ownership and failure

- `Follow` holds no pointer and no resource. It needs no cleanup.
- Closing or detaching while a mark exists: `bound_session` is nil, the next look is `Unmarked`, and `service_needed` becomes false. A host that stops ticking first clears `follow = {}` where it detaches the session, so no timer stays needed.
- An abandoned frame changes nothing. The next committed frame compares again.
- A view that cannot answer keeps the old rectangle. The next frame that can answer tells.
- A refused screen conversion never fails the host.
- No allocation of its own. The hooks use the allocations they use now.

## 8. Proof and tests

### 8.1 Quint

The order of marks, callbacks, refusals and frames is a small state machine with re-entrancy, so it gets a model, `odin/caret_follow/follow.qnt`. `place` stands for the anchors. A window move is a `move` followed by the same `present`.

```quint
module follow {
  // place: the rectangle the view would report now. seen: the one last told, -1 for none.
  type State = { marked: bool, busy: bool, open: bool, place: int, seen: int, tells: int }
  var st: State
  var before: State
  var op: str
  var at: int
  pure val empty: State = { marked: false, busy: false, open: true, place: 0, seen: -1, tells: 0 }
  pure def presented(s: State): State =
    if (s.busy) s
    else if (not(s.marked)) { ...s, seen: -1 }
    else if (not(s.open) or s.seen == s.place) s
    else { ...s, seen: s.place, tells: s.tells + 1 }

  action update(name: str, n: int, sample: State): bool = all {
    op' = name, at' = n, before' = st, st' = sample,
  }
  action init = all { op' = "init", at' = 0, before' = empty, st' = empty }
  action mark = update("mark", 0, { ...st, marked: true })
  action unmark = update("unmark", 0, { ...st, marked: false })
  action enter = update("enter", 0, { ...st, busy: true })
  action leave = update("leave", 0, { ...st, busy: false })
  action close = update("close", 0, { ...st, open: false })
  action open = update("open", 0, { ...st, open: true })
  action move(n: int): bool = update("move", n, { ...st, place: n })
  action present = update("present", 0, presented(st))
  action step = any {
    mark, unmark, enter, leave, close, open, present,
    nondet n = Set(0, 1, 2).oneOf() move(n),
  }
  val told = st.tells != before.tells
  val safe = all {
    // One notification at most, only for a frame, a mark, an idle client and a new place.
    told implies all {
      op == "present", st.tells == before.tells + 1, before.marked, not(before.busy),
      before.open, before.seen != before.place,
    },
    // After a frame that could look, the input method knows the current place.
    (op == "present" and st.marked and not(st.busy) and st.open) implies st.seen == st.place,
    // Nothing is remembered from an ended composition.
    (op == "present" and not(st.marked) and not(st.busy)) implies st.seen == -1,
  }
  run scrollTest = init.then(mark).then(present).then(move(1)).then(present).then(present)
    .expect(st.tells == 2 and st.seen == 1 and safe)
  run callbackTest = init.then(mark).then(present).then(enter).then(move(2)).then(present)
    .expect(st.tells == 1).then(leave).then(present).expect(st.tells == 2 and st.seen == 2)
  run unansweredTest = init.then(mark).then(present).then(close).then(move(1)).then(present)
    .expect(st.tells == 1 and st.seen == 0).then(open).then(present).expect(st.tells == 2)
  run unmarkedTest = init.then(move(1)).then(present).then(move(2)).then(present)
    .expect(st.tells == 0 and st.seen == -1)
  run againTest = init.then(mark).then(present).then(unmark).then(present).then(mark).then(present)
    .expect(st.tells == 2 and safe)
  run backTest = init.then(mark).then(present).then(move(1)).then(move(0)).then(present)
    .expect(st.tells == 1)
}
```

Results of this design pass:

| Check | Result |
|---|---|
| the 6 runs `*Test` | pass |
| `quint run --invariant=safe`, 1000 samples of 60 steps, seed 12345 | no violation |
| `quint verify --invariant=safe --max-steps=10` | no violation up to 10 steps |
| fault: ignores `busy` | violation found |
| fault: tells in every frame | violation found |
| fault: keeps `seen` after the mark ended | violation found |
| fault: tells only once per mark | violation found |

The default sample count of `quint run` did not find the first fault. Use the numbers above.

`odin/caret_follow/replay` drives the real `step` with these traces. Copy the shape of `odin/draw_gate/replay`. `present` maps to `Busy` if `busy`, else `Unmarked`, else `Unanswered` if not `open`, else `Marked` with both anchors at `{f64(place), 0, 0, 1}`. Compare `seen` (-1 if not `valid`) and `tells`.

No Lean. `clamp_visible` is minimum and maximum on two axes; test 2 enumerates it.

### 8.2 Package tests, `odin/caret_follow`

1. `step_table`: every look from both `valid` states, with equal and different anchors. Expected values are the table of section 4.
2. `clamp_grid`: all integer intervals with `a` in -4..8, `n` in 0..4, `p` in 0..3, `m` in 0..4. The oracle enumerates: the result lies in the visible interval, equals the set of common unit cells when there is one, and otherwise no point of the visible interval is nearer to the input. Add NaN and infinity.
3. `native_counts`: a view class made with `ime.install_routed` whose `inputContext` returns a counting object. Mark, look, look again, move the answer, look: counts 1, 1, 2. `selectedRange` differs from `markedRange` in one case, and only the second anchor moves: +1.
4. `native_callback`: `presented` called from inside `deliver` and from inside the counting `invalidateCharacterCoordinates` adds nothing and does not recurse.
5. `native_move`: `setFrameOrigin:` by (30, 20) on a hidden window, then `moved`: count +1. Called again: +0.

### 8.3 Hidden workspace, `tests/candidates_follow/main.odin`

Model it on `tests/stream_pane/main.odin` (hidden smoke window, `smoke_installer`, one-shot `authorize`, `inert_required`). Override `inputContext` on the view class with an object that counts `invalidateCharacterCoordinates` and accepts `discardMarkedText`. Force `backingScaleFactor` of the window to 1 or 2. Both techniques worked in the probe. Assert the pixel size to prove the scale is in effect.

For each of Code, Rich and Stream, at 1x and at 2x. The draft or document has enough lines to scroll:

| Step | Expected count | Expected rectangle |
|---|---|---|
| frames without a mark, with a scroll | +0 | |
| mark, frame | +1 | inside the pane |
| frame without movement | +0 | same |
| scroll by d points through the wheel path, frame | +1 | screen y changes by exactly d, x equal |
| two scrolls before one frame | +1 | sum of both |
| scroll by d and back before one frame | +0 | same |
| scroll until half the row is hidden, frame | +1 | full row height minus the hidden part |
| scroll far away, frame | +1 | on the nearest edge, height 1, inside the pane's rectangle on the screen, x as before |
| scroll further away, frame | +0 | same |
| scroll back, frame | +1 | as before |
| resize that moves the pane, frame | +1 | inside the pane |
| move the window by (30, 20), service turn, no frame | +1 | moved by (30, 20) |
| remove the mark, scroll, frame | +0 | |

The screen has y upwards, so scrolling down by d raises y by d. d is a whole number of points, so both scales give the same values. The pane rectangle comes from the pane placement and the window frame, not from the caret code. Also:

- Code and Rich: an edit through the engine that adds one line above the mark, if the pane keeps the mark: +1 and one row height lower. If the pane ends the composition, assert that and +0.
- Stream: scrolling the history does not move the draft: +0.
- A slide of the strip that moves the pane by whole frames: at most +1 for each committed frame, and the last answer equals a fresh query.

If a frame scrolls the caret back into view by itself, the far-away step cannot be reached through the wheel in that pane. Report this instead of writing the scroll offset directly.

### 8.4 Hosts with their existing rigs

| Package | New test | Rig |
|---|---|---|
| `odin/rich_editor` | `follow_scroll_and_edge` at 1x and 2x | `win_rig_init` (`window_test.odin:135`), counting context of `route_test.odin:49` |
| `odin/mac` | `follow_scroll_and_edge`, with and without Vim; `follow_window_move` | `hop_native_test.odin`, counting context of `arm_input_context`; calls `host_disposition` in mode `.Edit` |
| `odin/terminal/app` | `follow_scroll_and_edge` at 1x and 2x | `route_test.odin` |
| `odin/composer/native` | `follow_scroll_and_edge`, Code and Rich mode | `routed_candidate_rect` in `route_test.odin` |
| `odin/document_host/native` | `follow_lent_field`: a Gekko field on the viewer's view, scrolled | `client_test.odin` |

Each does: mark, disposition +1, again +0, scroll and disposition +1 with the exact shift, hide and disposition +1 on the edge, unmark +0, disposition with `committed = false` +0.

`follow_window_move` in mac covers the start of the timer. Set `h.native` and `h.win` (a zero `window.Window`, as in `timer_test.odin:21`; otherwise `host_tick` returns at once), and use mode `.Edit`:

1. A disposition without a mark leaves the timer inactive.
2. Mark, disposition: the timer is active. `host_tick` without a move: +0, and the timer stays active.
3. `setFrameOrigin:` by (30, 20) without a frame, then run the main run loop for a few intervals, as `timer_test.odin:27` does: +1 in total, from the real timer.
4. Unmark, disposition, `host_tick`: +0 and the timer is inactive.
5. In `.Smoke` a disposition with a mark starts nothing.

Release the timer before the fixture frees the host.

`tests/candidates_follow` is unattended and has no native timer. So the rich package also gets `follow_keeps_timer`: `timer_needed` is true with `follow.valid` alone and false after closing. The workspace gets the same check for `service_needed` in `schedule_test.odin`.

The Code edge test in section 8.3 uses a pane with a gutter that is not at x = 0 and checks that the caret keeps its column on the top and bottom edge. That fails if `content.x` is missing.

### 8.5 Mutation controls

Add to `MUTANTS` in `tests/gekko_text_input/check.py`. The needle is the message of the named expectation.

| Label | Edit | Must fail |
|---|---|---|
| `follow-every-frame` | `step` drops the comparison with `seen` | `step_table` |
| `follow-in-callback` | `presented` drops the busy check | `native_callback` |
| `follow-no-edge` | `clamp_visible` returns not ok when the interval is disjoint | `rich_editor` `follow_scroll_and_edge` |
| `follow-no-call` | terminal disposition does not call `presented` | `terminal/app` `follow_scroll_and_edge` |
| `follow-abandoned` | rich disposition ignores `committed` | `rich_editor` `follow_scroll_and_edge` |
| `follow-no-timer` | mac disposition does not call `timer_start` | `mac` `follow_window_move` |

New scan rule `follow`: `\binvalidate_coordinates\b` in production Odin, allowed once in `odin/caret_follow/caret_follow_darwin.odin`. Add a planted violation in `odin/mac/host.odin`. The scan always runs. The mutants run with `ODIN_CHECK_CONTROLS=1`.

## 9. The task `verify:gekko-text-input`

It exists (`mise.toml:307`) and is in `[tasks.test]`. Replace it with:

```toml
[tasks."verify:gekko-text-input"]
description = "Keep text client plumbing in Gekko and the candidate window next to the marked text"
depends = ["build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
python -B "$deps" odin/caret_follow --collection emaki=odin --require vendor/gekko/ime --forbid vendor/gekko/window --forbid vendor/gekko/gpu --forbid vendor/gekko/gputest --forbid odin/workspace_host --forbid odin/rich_editor --forbid-tests-under odin
for p in composer/native document_host/native mac rich_editor terminal/app; do
  python -B "$deps" "odin/$p" --collection emaki=odin --require vendor/gekko/ime --require odin/caret_follow --forbid vendor/gekko/gputest --forbid-tests-under odin
done
python -B "$deps" odin/workspace_host --collection emaki=odin --require vendor/gekko/ime --require odin/caret_follow --forbid vendor/gekko/gputest
python -B scripts/formal_part.py odin/caret_follow/follow.qnt
python -B tests/gekko_text_input/check.py
'''
```

`check.py` also builds `tests/candidates_follow` once per selected mode and runs it with the arguments `1` and `2`.

## 10. Files

| File | Change |
|---|---|
| `odin/caret_follow/follow.odin`, `caret_follow_darwin.odin`, `follow_test.odin`, `native_test.odin` | new |
| `odin/caret_follow/follow.qnt`, `replay/main.odin`, `replay/replay_test.odin` | new |
| `odin/workspace_host/follow.odin` | new: `workspace_disposition` |
| `odin/workspace_host/schedule_test.odin` | the check of `service_needed` |
| `odin/workspace_host/{workspace,native,schedule,text_client,text_route,code_text,stream_pane,rich}.odin` | field, hook, tick, edge answers, old calls removed |
| `odin/rich_editor/follow.odin` | new: `host_disposition`, `edge_caret`. `window.odin` has 1448 lines and must not grow |
| `odin/rich_editor/{window,native}.odin` | field, hook, tick, edge answer, old calls removed |
| `odin/mac/{host,geometry,commands,vim_native}.odin` | same |
| `odin/terminal/app/{host,hooks}.odin`, `odin/terminal/view/ime_view.odin` | field, hook, tick, clamp |
| `odin/composer/native/{adapter,render,draft_geometry}.odin` | field, call, `draft_mark_rect` |
| `odin/document_host/native/viewer.odin` | field, hook |
| `tests/candidates_follow/main.odin` | new |
| `tests/gekko_text_input/check.py`, `mise.toml`, `raven.json`, `scripts/formal_parts.json` | section 8 and 9 |
| `tests/workspace_drain.py`, `tests/test_workspace_drain_probe.py` | read the UUID of the built image before the supervised child starts. A cold `dwarfdump` took longer than its 5 s inside the child's 48 s deadline and failed `test:workspace-host`. This is a defect of the check at base, not of the caret code |

## 11. Gekko gaps

1. **Window move.** `vendor/gekko/window` needs `windowDidMove:` and an optional hook `moved: proc(w: ^Window, user: rawptr)`. Then the tick of section 6 goes away, and the composer window and the viewer follow a move too.
2. **The answer AppKit would get.** `ime.query_rect(view: rawptr, r: Range) -> (rect: Rect, actual: Range, ok: bool)`. Until then this package sends the public messages.
3. **The mechanism itself.** `caret_follow` depends only on `gekko/ime` and belongs there, as `ime.Follow`, `ime.follow_presented`, `ime.follow_moved`, `ime.clamp_visible`. Gekko's `text_field` (`layout.odin:375, 515`, `field.odin:428`, `slot.odin:157`) and `text_panes` (`native.odin:136`) call at once and could use it. The package is written so that it can move without a change in its API.

A lent Gekko field already tells the context by itself on layout and scroll. The viewer's disposition can add one call for the same change. That is harmless and ends with gap 3.

## 12. Bukko

Read at commit `44d50b4b`, without a change there.

- **Through Emaki, after a new pin:** hosts that use `ed.run_window` or `run_viewer_with` (`library_app/cmd/text.odin:513, 251`).
- **Own call needed**, because they have their own `win.run`: `split_window`, `text_vim`, `epub_reader`, `reader_window`, `library_window`, `canvas_window`, `find_bar`, `formatted_window`, `typeset_view`. Each needs a `Follow`, `presented` in its disposition and `moved` in its tick. The edge answer of `bridge_caret` reaches those that use Emaki's bridge.
- **Not checked:** how `code_window` runs its window.
- **Duplicated code:** `split_window` repeats the screen conversion, pasteboard, `bridge_invalidate`, unbind and discard wiring of `odin/rich_editor/window.odin`.

## 13. Open

- Window move in the composer window and the viewer without a frame (Gekko gap 1).
- A pane that is completely outside the window has no visible edge. The query is refused and the candidate window stays where it was.
- Input method support for Diagram and Draw labels.
- Bukko's own hosts.
- The hidden tests cover the invalidation and rectangle. The Japanese comparison covers Code and NSTextView. Rich, Stream, the terminal and the accent popup of a held key remain unmeasured in that comparison.

## 14. Implementation instructions

Work only in this checkout. Do not edit `vendor/`, submodule pins or the gate. No commits, pushes, stashes, resets or branch changes. Run commands in the foreground. No visible window, no focus change, no `.command` file. Scratch goes to `$TMPDIR`. Do not delete tracked files or remove tasks.

After each step run

```sh
mise exec -- python3 -B typecheck.py "$PWD" 608c31089feb3ffa0aa53de105fa17ac7194113c prebuild
```

Use `odin check` to find compile errors. Build a package once, with `-o:none`. Record an exception in `needs-build.txt` in the notes directory as `package: reason`. Follow the odin-coding skill and `.agents/odin-safety/GUIDE.md`, with `// lifetime:` and `// safety:` comments where they are due.

1. Add `follow.qnt` from section 8.1, the replay, the row `"odin/caret_follow/follow.qnt": {"runs": "Test$"}` in `models` and `"odin/caret_follow/replay": {"inputs": []}` in `replays` of `raven.json`, and in `scripts/formal_parts.json` the replay path, the 6 run names and `"min_runs": 6`.
2. Write `follow.odin` with tests 1 and 2. Run `python -B scripts/formal_part.py odin/caret_follow/follow.qnt`.
3. Write `caret_follow_darwin.odin` with tests 3 to 5.
4. Rich editor: `follow.odin`, the field, the hook, the tick and the edge answer. Remove `invalidate_input` and `bridge_invalidate`. Add both tests.
5. Workspace: the field, `workspace_disposition`, `service_needed` with its test, `schedule_dispatch`, and the edge answers of Code and Stream. Remove `text_invalidate` and all callers.
6. Composer: the field `caret_follow`, `draft_mark_rect`, `route_caret`, the call in `route_disposition`. Add its test. Then use `draft_mark_rect` in `stream_caret`.
7. mac: the field, `host_follow`, `host_disposition` with the start of the timer, the call and the condition in `host_tick`, the clamp. Remove `invalidate_input_context`. Add both tests.
8. Terminal: the field, the hook, the tick, the clamp. Add its test.
9. Viewer: the field, the hook and its test.
10. Write `tests/candidates_follow/main.odin`. Before step 5 is in effect the scroll row must fail; show this once by running the fixture against a private copy without the call in `workspace_disposition`, and record the output.
11. Extend `check.py`: the tests in `TESTS`, the scan rule with its planted violation, the fixture and the six mutants. Replace the task in `mise.toml`.
12. Search for leftovers: `grep -rn invalidate_coordinates odin` must show one production call.
13. Run the package tests of every changed package, then `verify:gekko-text-input` once with `ODIN_CHECK_CONTROLS=1`. Then `test:workspace-host`, `test:rich-editor`, `verify:code-ime`, `verify:packages`, `verify:safety` and `verify:check-modes`, plus `verify:stream-pane`, `test:mac` and `test:composer`. Repeat only what failed. Leave the complete suite to the merge.
14. Report each check with its result. Name what did not run.

## 15. Design review

The first review asked for three corrections. Each was checked against the code and is right.

| Finding | Evidence | Correction |
|---|---|---|
| The mac timer never starts on ordinary draws | the two callers of `timer_start` | section 6, `host_disposition`; test `follow_window_move`; mutant `follow-no-timer` |
| Wrong origin of x in `code_caret_rect` | `code_layout.odin:241-247`, `code_text.odin:247, 264` | section 5; the edge test checks the column |
| `Adapter.follow` collides with the history | `odin check` of a small copy: "Redeclaration of 'follow' in this scope" | `Adapter.caret_follow` |

The other hooks of section 5 were checked for the same mistake in the origin: `host_caret_hook`, `proj_caret`, `bridge_caret` with `window_origin` and the draft already work in view points. The rich window and the workspace were checked for the same timer problem: their draws start the timer.

## 16. Implementation

The rich editor's fallback uses the primary IME stops and integer row bounds
from the published layout. The visible query already uses those stops.
Using the separate fractional hit-test positions would move the candidate
column as the marked row crossed the clip.

The mac editor's committed row table contains visible rows. For a hidden marked
row, `metalview.measure_caret` uses the committed font and the same display
map as the renderer to shape that row through Gekko. The query does its
work on the CPU alongside the existing committed frame.

The composer intersects a marked caret with its editor pane, its Gekko scene
clip when present, and the current view dimensions. A visible candidate keeps
the original range coverage. A fully clipped range uses the edge fallback.

The workspace fixture checks backing pixel sizes and the logical screen
rectangle at 1x and 2x. It checks coalescing on single frames and bounds each
notification across the frames of an animated resize. The strip slide uses a
completed wheel burst with the column left focused. The vertical wheel events
go through Gekko's native synthetic wheel helper.

At a forced 1x backing factor, a hidden AppKit window move can enqueue a draw.
The workspace fixture checks the translated answer and the notification count
at either scale and records how many moves complete without a frame. The mac
timer fixture requires a move to be serviced with a zero Gekko window, which
keeps the test independent of AppKit's frame delivery.

### Verification

The focused task passed 42 selected package tests and both hidden workspace
journeys. The 2x journey observed three moves without a frame. At 1x each
move submitted a frame, and the fixture verified one notification with the
correct translation. The mac run-loop test independently verified a move
without a frame. The scan rejected seven planted violations, and the
controlled checks rejected all 16 source mutations, including the stale
workspace caret on scroll.

Raven passed the six named runs, its 1,000 samples of 60 steps, and replay
against the Odin transition. AddressSanitizer and ThreadSanitizer passed
the three AppKit coordinator tests. The build and run logs are indexed in
the slice's implementation notes. The open items in section 13 and the
independent gate remain pending.

The workspace drain probe now reads the linked image UUID once before
starting either supervised case. All 28 probe tests passed, and the native
check completed both the late and permanent cases within their existing
deadlines. The independent gate will rerun the full workspace-host task.
