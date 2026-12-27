# Suite gaps, diagram window input and small parity records

Design for slice `emaki-suite-gaps`: parts 1, 9 and 13 of the parity audit of
2026-12-27. Base commit `5c88a7e7e0fd9a9417c51823aed3a9e067fda99b`. Rust reference
`6937479572a8e8fa83aecd514469fa73a44d409d`, read through `git show`.

The code below was compiled and run in a scratch copy. The whole change is the patch
`notes/emaki-suite-gaps/prototype.patch` in the run directory `opus.KmMAFyIX` (18 files,
SHA-256 `b03ca46c3332906d776c8637a9d23b117fabb19459329211f0cc312e2e67ef37`), and it applies
cleanly to the base commit. [What was run](#what-was-run) separates checked from unchecked.

## Current gap

### Checks that `mise run test` does not reach

- `mise.toml` declares 219 tasks. `test` (line 326) reaches 174 of them: 172 through
  `depends`, plus `verify:space` and `verify:reader-guard` through its `run` list.
  45 are outside, as the audit says.
- No task runs `odin/document_host/check.py`. Run unmodified, it fails:
  1. **Import list out of date.** `native_extra` (line 501) misses 13 directories that
     `document_host/native` imports today. The gate stops at
     `deps native: directories outside allowlist`.
  2. **Test count out of date.** `native_render` (line 940) expects 26 native tests.
     There are 38.
  3. **Tests disturb each other.** `client_window` (`native/client_test.odin:97`) creates a
     regular application. The unattended test `refusal_keeps_published_scroll_state` runs
     later in the same process and gets `Bad_Config`. It passes alone.
  4. **The window smoke shows a window.** `native/smoke/main.odin:530` sets
     `activate = false`, which does not take the focus but still orders the window in.
- `verify:media-playback` and `verify:ffmpeg-source` pass and are not in the suite.
- `test:sprite-cache` runs 3 of the 10 package stages of `odin/sprite_cache/check.py`.
  The others run only in `verify:sprite-cache`, which starts `mise run test` itself.

These are faults of the checks. No fault in production behaviour was found.

### Diagram window

- `odin/diagram_window/host.odin:839` (`host_pointer`) sends only `.Left`.
- `odin/diagram_window/run.odin:222` names no view installer, so `otherMouse*` and
  `magnifyWithEvent:` never reach the host.
- The controller is ready: `diagram_input` `press` starts a pan for `.Middle`, and `Pinch`
  zooms by `exp(delta)`.
- Rust (`kit/diagram_canvas/mod.rs:275-366`): middle press pans, moves follow the drag,
  release ends it, a release outside drops it, and pinch passes `ln_1p(delta)`.

### Small records

- **Fill rule.** `diagram_view/geometry_gpu_test.odin:118` reads back the even-odd hole
  only. Nothing shows nonzero filling the same contours.
- **Backgrounds.** `rich_layout/build.odin:912-936` emits line background, highlight and
  mark. The pixel tests in `rich_paint` use synthetic views for them.
- **Base colour.** `rich_layout/runs.odin:48` falls back to the base colour. Rust
  (`text_rows.rs:102`) uses `palette.text`. Two tests in
  `tests/rich_layout_integration/tab_style_test.odin` pin it, but no document accepts it.
- **Export map.** `workspace_host/exports.md:162` still maps `media::FfmpegFrameSource` to
  `!formats`, although `ffmpeg_source.source` exists.

## User journey

A reader opens a diagram and holds the middle button over a shape. The canvas follows the
hand and the shape stays where it is in the document. Pinching zooms around the fingers.
Both work in a read-only document and neither creates an undo step.

A developer adds a mise task and forgets the suite. `mise run test` fails and names it.

## Invariants

1. Every task is reached by `test` or listed once with a reason, never both.
2. No task reached by `test` shows a window or takes the focus.
3. One gesture owns the pointer, and `Host.button` names its button. Only that button's
   release ends it. A press of the other button cancels it first, without an edit.
4. Pan and pinch change the camera only: no revision, no history, no unsaved mark.
5. A pinch of magnification `m` scales by `1 + m`, and the world point under the pointer
   stays there. `m <= -1`, a nonfinite `m` or an unusable point changes nothing.
6. An event that reaches a closed or unbound view does nothing.

### Differences from Rust, kept on purpose

- Rust ends a drag on the release of *any* button. Here the other button's release is
  ignored, which is the existing contract of `diagram_input` (`apply_up`).
- Rust replaces a running drag on a second press. The result is the same here, through an
  explicit `Pointer_Exit`.

## Package boundaries and API

`emaki_diagram_window` gains no package dependency. New file
`odin/diagram_window/extra_input.odin`, because `host.odin` already has 1,140 lines:

```odin
install_extra_input :: proc(cls: NS.Class) -> bool      // window.Config.installer
host_pinch :: proc(h: ^Host, x, y, magnification: f64)  // logical canvas points
```

In existing files:

```odin
// host.odin: the body of host_pointer, with the button as a parameter
host_button :: proc(h: ^Host, button: input.Mouse_Button, e: window.Pointer)
// Host gains the field `button: input.Mouse_Button` next to `capture`

// translate.odin: pure
plan_pinch :: proc(x, y, magnification: f64) -> (p: input.Pinch, ok: bool)

// run.odin: taken out of run_host, so that the hidden test opens the same configuration
host_window_config :: proc(mode: Mode) -> window.Config
```

**Why selectors are added outside Gekko.** The pinned Gekko has no middle button or pinch
hook. `window.Config.installer` is its public extension point, and `strip_window` and
`workspace_host` already use it. Decoding stays in Gekko (`responder_input`,
`event_point`). The new file reads no field of a native event.

## Ownership and failure paths

- `w.user` is the `Host`. `run_host` owns it, and it outlives `window.run`. After unbinding,
  `bound_window` returns nil and the selector returns.
- The selector sets `context = w.ctx` before any Odin call that needs it, brackets the work
  with `dispatch_begin` and `dispatch_end`, and keeps no event.
- If `class_addMethod` refuses, the installer returns false, Gekko rejects the class and the
  window does not open. There is no half-equipped window.
- While `h.busy`, `host_button` counts the event in `nested_dropped` and changes no flag.
  `dispatch` does the same for a pinch.
- `Smoke` and `Journey` runs ignore these events, because none of them is synthetic.
- Focus loss, reload and replacement already clear `capture`. `button` has no meaning
  without `capture`, so those places need no change.
- No allocation, thread or timer is added. The document smoke loses its timer.

## Lean and Quint

Nothing new. The added state is one enum stored with `capture`. `diagram_input` checks the
button and the token itself, and its tests cover that. The arithmetic is one `log1p`, which
the tests compare with hand-computed zoom and pan. The document host models and proofs stay
as they are and now run in the suite.

## Suite membership

### New tasks, exact content

```toml
[tasks."verify:suite-tasks"]
description = "Reject a task that mise run test neither reaches nor lists with a reason"
run = "python -B tests/suite_tasks/check.py"

[tasks."verify:document-host"]
description = "Verify the document host: proofs, vectors, model replays, mutation controls, native tests, offscreen readback and the hidden window smoke"
depends = ["build:port-raven"]
run = "python -B odin/document_host/check.py"
```

Append to `[tasks.test]` `depends`: `verify:suite-tasks`, `verify:document-host`,
`verify:media-playback`, `verify:ffmpeg-source`, `verify:paint-pixels`, `verify:lean`,
`model`, `parity:router`, `parity:diagram-edit`, `parity:diagram-jsonl`,
`parity:diagram-svg`, `parity:diagram-command`, `parity:drawing-metal`.

The last 11 existed and passed here. `verify:ffmpeg-source` needs `ffmpeg` and `ffprobe` on
`PATH`, so the whole suite does from now on.

### Tasks left outside

`tests/suite_tasks/check.py` holds this table. It is the only copy in code.

| Tasks | Reason |
|---|---|
| `smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop`, `smoke:diagram-watch`, `smoke:diagram-window`, `smoke:drawing-window`, `smoke:strip-window`, `smoke:chart-metal`, `smoke:terminal-native`, `smoke:bento-view`, `live:rich-editor`, `manual:workspace-host` | show a window or take the focus |
| `build:mac-check`, `build:strip-window-check` | only build the program of such a task |
| `odin`, `build`, `run`, `prove`, `replay`, `verify`, `builds:migrate`, `build:ir`, `build:mac`, `build:drawing-window`, `build:strip-window`, `example:rich-editor`, `reference:strip` | commands or wrappers for people, check nothing themselves |
| `bench:sprites`, `bench:diagram-interleave`, `bench:drawing-metal` | measurements, the result depends on the load of the machine |
| `test:release`, `verify:sprite-cache` | run `test` themselves |
| `oracle:vim` | writes reference replies, `parity:vim` compares them |
| `verify:video-region` | repeats `verify:video-source`, which runs its stages |

The check follows `depends` and `mise run NAME` inside run scripts. It fails for a task that
is neither reached nor listed, for a listed task that is reached and for a listed name that
no longer exists. Three planted cases test exactly these failures.

### No work twice

- `verify:viewer-blocks` runs 7 `owner_*` tests of `document_host/native` in a separate
  build. The new task runs all 38. Drop `native_tests` and its `odin test` line, and depend
  on `verify:document-host` instead.
- `test:document-host-contracts` keeps `test_gate.py` and the unit test of the smoke
  package. The new task does not repeat them.
- `document_pdf`, `markup_styles`, `gekko_geometry` and `viewer_source` each run a few of the
  native tests as part of their own evidence. Leave them.
- `test:sprite-cache` runs `check.py package`: every stage except the nested repository
  tasks. This replaces the mode `selections`.

## Implementation instructions

Apply the patch, or make the edits by hand in this order. After every edit run the
type check named in the task. Do not touch `vendor/`.

1. **`odin/document_host/check.py`**
   - Add to the literal set `native_extra`: `odin/font_catalog`, `odin/markup`,
     `odin/markup_view`, `odin/media_layout`, `odin/page`, `odin/page_images`,
     `odin/rich_images`, `odin/viewer_blocks`, `odin/viewer_source`,
     `vendor/gekko/image_codec`, `vendor/gekko/image_codec/container`,
     `vendor/gekko/images`, `vendor/gekko/ime`. It must stay a literal, because
     `test_gate.py:962` reads it with `ast.literal_eval`.
   - Add `native_test_count()`, which counts `^@(test)` in `NATIVE/*_test.odin`, and use it
     in place of `26` in `native_render`. Remove "26" from the comment and the docstring.
2. **`odin/document_host/test_gate.py`**: add `native_test_count=lambda: 38` to `native_ns`.
3. **`odin/document_host/native/client_test.odin`**: at the top of `client_window`, call
   `sharedApplication` and `setActivationPolicy:` with 1 (Accessory).
4. **`odin/document_host/native/smoke/main.odin`**
   - Replace `activate = false` with `unattended = true`.
   - Set `unattended_service = tick` in the hooks and change the signature to
     `tick :: proc(_: ^window.Window, user: rawptr)`.
   - Remove the field `timer`, its start in `h_init` (return true), and its invalidation and
     both releases.
   - In `send_input`, before the Command-C event, send `makeFirstResponder:` with the client
     view to `window.native_window(w)` and fail if it is refused. A hidden window has no
     first responder, and Gekko handles key equivalents only for the first responder.
5. **`odin/sprite_cache/check.py`**: move the ten stages from `main` into
   `package_stages()`. `main` calls it and then `main_checks()`. Replace `selections()` with
   `package_only()`, chosen by the argument `package`.
6. **`tests/suite_tasks/check.py`**: new, with the table above and its controls.
7. **`mise.toml`**: the two new tasks, the `depends` additions, the `verify:viewer-blocks` and
   `test:sprite-cache` changes, and this line after the first `odin test` line of
   `test:diagram-window`:

   ```toml
   "MTL_DEBUG_LAYER=1 odin test tests/diagram_window_input -vet -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/diagram-window-input",
   ```

8. **`odin/diagram_window/translate.odin`**: add `plan_pinch` before `finite64`:

   ```odin
   plan_pinch :: proc(x, y, magnification: f64) -> (p: input.Pinch, ok: bool) {
   	if !point_ok(x, y) || !finite64(magnification) || magnification <= -1 {
   		return {}, false
   	}
   	return input.Pinch{pos = {x, y}, delta = math.log1p(magnification)}, true
   }
   ```

9. **`odin/diagram_window/host.odin`**: `host_pointer` becomes one line,
   `host_button((^Host)(user), .Left, e)`. Its old body becomes `host_button`, with these
   changes only:
   - a press while captured sends `Pointer_Exit{button = h.button, ...}`
   - only `.Left` with `click_count >= 2` is a double click
   - `Pointer_Down`, `Pointer_Up` and the exit outside the canvas use `button`
   - a successful press stores `h.button = button`
   - on release, `swallow` applies to `.Left` only, and `!h.capture || button != h.button`
     returns
10. **`odin/diagram_window/extra_input.odin`**: new.

    ```odin
    @(private = "file")
    extra_selector :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) {
    	w := window.bound_window(self) // nil once the window is unbound
    	if w == nil || event == nil {
    		return
    	}
    	context = w.ctx
    	if !window.dispatch_begin(w) {
    		return
    	}
    	defer window.dispatch_end(w)
    	NS.scoped_autoreleasepool()
    	h := (^Host)(w.user) // lifetime: owned by run_host, freed after window.run returns
    	view := window.native_view(w)
    	in_ := window.responder_input(w, view, sel, event)
    	#partial switch in_.kind {
    	case .Pointer:
    		if in_.button == MIDDLE_BUTTON {
    			host_button(h, .Middle, in_.pointer)
    		}
    	case .Magnify:
    		if x, y, ok := window.event_point(view, (^AK.Event)(event)); ok {
    			host_pinch(h, x, y, in_.magnification)
    		}
    	}
    }
    ```

    `install_extra_input` adds this procedure for `otherMouseDown:`, `otherMouseDragged:`,
    `otherMouseUp:` and `magnifyWithEvent:` with the types `v@:@`. `host_pinch` returns when
    the host is not accepting or runs `Smoke` or `Journey`, and otherwise dispatches the plan.
11. **`odin/diagram_window/run.odin`**: move the configuration into `host_window_config` and
    add `installer = install_extra_input`.
12. **Tests**: add the four files listed under [Acceptance tests](#acceptance-tests).
13. **Export map**
    - `exports.md:162` becomes `media::FfmpegFrameSource ffmpeg_source.source`. Correct the
      paragraph under "Open behavior".
    - `exports_test.odin`: `EXPORT_GAPS := [?]Export_Gap{}`.
    - `export_witness_test.odin`: import `ff "emaki:ffmpeg_source"`, add the alias
      `{"ff", "ffmpeg_source"}` and `value(l, "media::FfmpegFrameSource", ff.source)`.
14. **`ODIN-MIGRATION.md`**: add at the end of "Rich text and playback":

    > Accepted difference: text without a colour of its own takes the base colour of the
    > caller, where Rust took `palette.text`. A caller that wants the Rust result passes
    > `palette.text` as the base colour. `tests/rich_layout_integration/tab_style_test.odin`
    > pins both cases.

15. **`ODIN-PARITY.md`**: update the rows as listed below, then run
    `python3 -B scripts/check_odin_parity.py`.
16. Run the independent gate's tasks, `verify:suite-tasks`, `verify:check-modes`,
    `verify:safety`, `verify:viewer-blocks` and `test:sprite-cache`.

### Parity rows

Tick a box only after the named tasks have passed in the checkout.

| Line | File | Change |
|---|---|---|
| 128 | `diagram_canvas/mod.rs` | Input gap closed. Stays open: the title bar views and the modal prompt have not been observed in a real window. |
| 129 | `diagram_canvas/render.rs` | Nested nonzero readback exists. Tick if the reviewer accepts that scale is checked offscreen at 1x and 2x only. |
| 131 | `document_view.rs` | Suite membership closed. Stays open: a forced Busy refusal in the running viewer and the refusal of rich elements are untested. |
| 133 | `document_view/interaction.rs` | Counts and visual mode now run in the suite. Tick. |
| 152 | `media/ffmpeg_extra_tests.rs` | Both cases run in the suite with the original formats. Tick. |
| 154 | `media/mod.rs` | Suite membership closed. Stays open: no program selects `ffmpeg_source`, and only Matroska is read. |
| 155 | `media/tests.rs` | All cases run in the suite. Tick. |
| 157 | `kit/mod.rs` | Map complete. Tick; behaviour gaps stay on their own rows. |
| 170 | `rich_editor/rich_text_element.rs` | Pixel case exists. Remove it from the open list. Stays open for the host decoration inputs, delegated decoration geometry and host lifecycle that the row names. |
| 177 | `rich_editor/text_rows.rs` | Accepted difference recorded. Tick. |
| 185 | `lib.rs` | Closes with line 157. Tick. |

## Acceptance tests

Expected values come from the definitions, not from the implementation.

**`tests/diagram_window_input/main_test.odin`**: a real, never shown window with the
production configuration and hooks.

- A middle drag from (90, 90) to (120, 70) at zoom 1 changes `pan` by exactly
  (-3000, +2000), because pan is stored in hundredths of a point.
- The same drag with the fourth button changes nothing.
- A magnification of 0.25 gives zoom 12500, stored in 1/10000.
- The window is neither visible nor key.

Middle button events come from CoreGraphics. No public constructor makes a magnify event, so
a local `NSEvent` subclass answers `locationInWindow`, `phase` and `magnification`.

**`odin/diagram_window/extra_input_test.odin`**: four headless tests.

- A drag over a shape pans, also when read-only, and leaves the document clean.
- A double middle click opens no label.
- The other button takes over, and its loser's release is ignored.
- Pinch at (200, 100) by 0.25 moves pan by (4000, 2000): 200 - 200/1.25 = 40 and
  100 - 100/1.25 = 20 points. A following -0.2 returns to zoom 10000, since 1.25 * 0.8 = 1.
  Six unusable samples and a busy host change nothing.

**`odin/diagram_view/fill_rule_gpu_test.odin`**: two nested squares wound the same way, through
the production `fill_path`, prepare and encode, at 1x and 2x. The inner winding number is 2,
so nonzero gives red in the middle and even-odd the clear colour. The ring is red in both.

**`odin/rich_paint/build_backgrounds_test.odin`**: one real `rl.build` with opaque line, highlight
and mark colours, read at 1x and 2x. An "a" in Helvetica 16 advances 8.9 points, which
places the seven samples. It shows the line colour, highlight over line, mark over
highlight, mark over line, and the clear colour below the row.

### Mutation controls

Each was applied to a scratch copy and made the named test fail.

| Mutation | Test that fails | Seen |
|---|---|---|
| `extra_selector` sends `.Left` instead of `.Middle` | hidden window | pan (0, 0) instead of (-3000, 2000) |
| `plan_pinch` returns `m` instead of `ln(1 + m)` | pinch | zoom 12840 instead of 12500 |
| release ignores which button owns the gesture | other button takes over | capture lost, pan 0 |
| `fill_path` always uses even-odd | fill rules | middle clear under nonzero |
| `bg_less` sorts in reverse | backgrounds | highlight over the mark |

The last row replaces a first attempt that gave marks the order numbers of highlights. That
mutant survived, because equal keys happened to keep their order.

## What was run

All in this session, on a machine under load. "Scratch" is a copy with the patch.

| Check | Result |
|---|---|
| `odin/document_host/check.py`, unmodified checkout | fails, as described above |
| the same gate with steps 1 to 4, scratch | complete: 12 groups, 131 commands, 209 s |
| `odin/document_host/test_gate.py`, scratch | pass |
| `odin/diagram_window`, scratch | 209 of 209 |
| `odin/diagram_view`, scratch | 84 of 84 |
| `odin/rich_paint`, scratch | 103 of 103 |
| `tests/diagram_window_input`, scratch | pass |
| 3 `exports_*` tests of the workspace consumer, scratch | pass |
| the ten stages of `sprite_cache/check.py`, called directly in the checkout | pass, 221 s |
| `tests/suite_tasks/check.py`, scratch | 187 reached, 34 listed; before the change it named exactly the 11 existing tasks to add |
| `tests/check_modes/check.py`, `tests/gekko_boundary.py`, scratch | pass |
| the 11 existing tasks to add, checkout | pass |

After the full scratch gate ran, the smoke edit was tidied: `tick` became the service hook
directly and the timer field went away. The final smoke program and its unit test were built
and passed again. The full gate was not repeated.

**Not run:** the complete `mise run test`; the patched `mise.toml` tasks through mise;
`check.py package` as an entry; `verify:viewer-blocks` with its new dependency; the tasks
`test:diagram-window`, `test:diagram-view`, `test:rich-paint`, `test:workspace-host`,
`verify:packages` and `verify:safety`; every excluded window task. That the excluded smokes
show a window was read from their configurations, not observed. `verify:video-region` was
judged a repeat by comparing its stages with `verify:video-source`. Its region part was run
alone and passed in 137 s.

## Scope

Everything above fits in one pass. Deliberately left open:

- Observing the diagram window's title bar and prompt in a real window (line 128).
- A program that selects `ffmpeg_source`, and containers other than Matroska (line 154).
- Changing the smokes that show a window into hidden ones. They have the same shape as the
  document smoke and could follow step 4 later.
- Running the groups of the document gate at the same time. It adds a long serial task to
  the suite, but splitting it is a separate change.

## Gekko gaps

Nothing here blocks this slice.

1. **Other buttons and pinch have no hook.** Three Emaki packages now install the same
   selectors: `strip_window/native.odin`, `workspace_host/text_selectors.odin` and
   `diagram_window/extra_input.odin`. Needed: `Hooks.button(w, user, Pointer, button: int)`
   and `Hooks.magnify(w, user, x, y, magnification: f64, began: bool)`.
2. **`Responder_Input` has no point for `.Magnify`.** Callers need a second call to
   `event_point`. Needed: fill `pointer.x` and `pointer.y`.
3. **No synthetic middle button or magnify event.** Tests build their own, one with an
   `NSEvent` subclass. Needed: `send_synthetic_mouse` with a button, and
   `send_synthetic_magnify`.
4. **No call for the first responder.** Hosts send `makeFirstResponder:` themselves. Needed:
   `window.focus_view(w) -> bool`, which also works in an unattended window.

### Code duplicated between Emaki and Bukko

Found by searching for names, not by a full comparison. Bukko was read at `4a72b6db`.

| Code | Emaki | Bukko | Better place |
|---|---|---|---|
| `makeFirstResponder:` after opening | `diagram_window`, `drawing_window`, `strip_window`, `mac`, `rich_editor`, `terminal/app` and others | `reader_window/host.odin`, `reader_window/find_driver.odin` | gap 4 |
| reading `characters` of a key event | `diagram_window`, `strip_window`, `mac/hop_host.odin`, `composer/native`, `terminal/app` | `canvas_window/host.odin` | Gekko `window` |
| `ns_string` | `diagram_window`, `drawing_window`, `mac`, `file_window` and others | `library_window/dir_sheet/native.odin` | Gekko `window` |
| `finite64` | 7 packages | `reader_window/geometry.odin`, `panes/clip.odin` | a Gekko package without native code |
