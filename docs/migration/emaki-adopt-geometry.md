# Use Gekko's geometry, panels and key names

Design for slice `emaki-adopt-geometry`, base commit `67ea33b0`, Gekko `20a58d6`. Line numbers refer to that base.

Emaki replaces its private rectangle, segment, frame, panel and key code with the shared Gekko packages and deletes the old code. It follows the Emaki rows of `vendor/gekko/docs/migration/gekko-draw-helpers.md` and the tooltip row of `gekko-popup.md`.

The slice is implemented. It started from a prototype patch (`notes/emaki-adopt-geometry/prototype/adopt.patch` in the shared notes directory); section 11 records what changed after it and what ran. Sections 1 and 6 describe the base commit and the planned order; section 7's "What ran on the prototype" is design-time evidence.

## 1. Verified gap

Gekko now has `ui.area_*`, `shapes.panel_records`, `popup.place` and `window.KEY_*`. Emaki uses none of them and keeps its own copies. A scan of production code (section 7) finds 114 such places at base and 37 after this slice. All 37 have a recorded reason.

| Private code | Where, below `odin/` |
| --- | --- |
| Overlap of two rectangles | `hop/controller.odin:227`, `metalview/frame.odin:31`, `editor_scene/scene.odin:266`, `bento_view/interaction/geom.odin:20`, `strip_window/canvas.odin:93`, `diagram_view/frame.odin:140`, `pdf_reader/frame.odin:344`, `rich_editor/layout.odin:28`, `code_editor/hop.odin:196`, `chart_view/build.odin:173`, `workspace_host/decision/decision.odin:158` |
| The same, missing from Gekko's table | `rich_paint/geometry.odin:29`, `catalog_view/view.odin:553` |
| Half-open hit test | `bento_view/interaction/geom.odin:15`, `strip_window/canvas.odin:104`, `rich_editor/canvas.odin:79`, `pdf_reader/geometry.odin:207` |
| The same, missing from the table | `rich_editor/panel.odin:625`, `rich_editor/dispatch.odin:587`, `catalog_view/view.odin:589`, `workspace_host/lasso_control.odin:73`, `workspace_host/events.odin:25`, `workspace_host/book_tools.odin:21` |
| Segment clipping | `document_host/native/overlay.odin:155` |
| Frames made of strips | `document_host/native/providers.odin:104`, `strip_window/compose.odin:452` |
| Fill and border pairs | seven pairs in `bento_view/draw.odin`, built by `bento_view/build.odin:199` |
| Tooltip placement | `bento_view/interaction/route.odin:1245` |
| Key constants | `composer/native/adapter.odin:403`, `diagram_window/translate.odin:16`, `drawing_window/plan.odin:11`, `terminal/app/host.odin:32`, `workspace_host/code_hop.odin:13`, `mac/vim_smoke.odin:37`, `bento_view/example/adapter.odin:13`, `document_host/native/smoke/main.odin:42` |
| BGRA to RGBA readback loops in tests | 15 files, section 6 step 9 |

## 2. User journey

Nothing new to learn. A person using Emaki sees the same editors, panes and shortcuts. Three details change on purpose:

1. **Bento cards, buttons, badges, chips and tooltips have crisp edges.** Their outer edges now land on device pixels. At a fractional position the old border was spread over two pixel columns.
2. **A Bento tooltip shrinks in a window under 26 points high.** Before, it ran out of the window.
3. **A tooltip is not shown when the window size is zero or not finite.**

Backspace, forward delete, Return and keypad Enter keep their meaning. Gekko names them differently: `window.KEY_DELETE` is Backspace (51) and `window.KEY_FORWARD_DELETE` is 117.

One change has no visible effect. An empty overlap is now the zero rectangle; several copies used to keep an origin or one extent. Their callers test for empty before using the rectangle. `catalog_view` is the exception: its snapshot reports `effective_clip`, and the replay model expects the non-empty extent of a zero-area clip. It keeps its own overlap (section 8).

## 3. Invariants

1. A point on a shared edge belongs to exactly one rectangle: `x0 <= x < x1`.
2. An empty overlap is the zero rectangle.
3. A frame is painted by strips that do not overlap and stay inside its bounds. A frame too small to have an inside is filled.
4. The outer edges of a Bento panel are whole device pixels, `floor(v * scale + 0.5)`.
5. A tooltip lies inside the window. It is below its control when it fits there, otherwise above, otherwise moved inside.
6. A key constant with a number exists in production only where the package may not link AppKit.
7. `editor_scene.clip_rect` still rejects invalid input and an overlap that overflows.
8. Every existing test passes with its expected values unchanged.
9. No production package reaches `gekko/gputest` or a test file.

## 4. Package boundaries and API

No new package. The only exported names removed are the ones listed here; everything else keeps its signature.

| Package | Change |
| --- | --- |
| `hop`, `metalview` | `rect_intersect` deleted. Callers use `ui.area_intersect`, which returns `(rect, ok)`. |
| `strip_window` | `rect_contains_point` deleted |
| `rich_editor` | `contains` deleted |
| `terminal/app`, `diagram_window`, `drawing_window`, `composer/native`, `workspace_host`, `mac`, `bento_view/example` | key constants deleted |
| `bento_view` | new package-internal `b_panel`, `b_inst`, `rect_f64` |
| `bento_view/interaction` | `rect_contains :: ui.area_contains`; `rect_intersect` is an adapter |
| `rich_paint`, `chart_view`, `code_editor`, `diagram_view`, `pdf_reader`, `strip_window`, `workspace_host/decision` | the local overlap name stays as a two-line adapter that drops `ok` |
| `tests/render_frame` | new `take_rgba :: proc(k: ^gt.Command, allocator := context.allocator) -> (bytes: []u8, st: gt.Status)` |

```odin
// b_panel paints a filled rounded rectangle with its border drawn inside the edge. Gekko
// snaps the outer edges to device pixels. It takes one scale and edges up to 2^20 pixels;
// anything else keeps the two unsnapped records.
b_panel :: proc(b: ^B, r: bi.Rect, radius, border: f32, fill, border_color: [4]f32, clip: bi.Rect)
```

**Two headless packages now import Gekko.** `bento_view/interaction` takes `gekko/ui` and `gekko/popup`; `workspace_host/decision` takes `gekko/ui`. Both Gekko packages import only `base` and `core`, so nothing new is linked. This is a deliberate change of the rule in `odin/bento_view/check.py:104-110`, which forbade all of Gekko. The new rule requires those two packages and forbids every other top-level one.

## 5. Ownership and failure

- All geometry calls are pure and allocate nothing. No lifetime changes.
- `b_panel` writes into the frame's existing instance list. `b_inst` keeps the old limit check: too many instances still gives `.Limit` and stops the build.
- If `panel_records` refuses its input, or the two axes have different scales, `b_panel` paints the old fill and border.
- `emit_selected_outline` still returns false at the first strip that fails.
- `take_rgba` neither commits, waits nor discards. The caller keeps its frame lifecycle.
- `finish_image` is used only in the drawing view harness. It leaves the command empty on every path.

## 6. Implementation

Work in this order. After each step run the tasks named there. Tasks that do not depend on each other may run at the same time, about four at once. Keep the exit status and the complete log of each.

If the patch applies cleanly, apply it, then review each step against the text here. The text decides if they differ. Do not edit `odin/typeset`, `odin/workspace_host/consumer/video.odin`, `tests/viewer_source` or `vendor/`. Failures that also occur at base are recorded, not repaired.

Import paths are relative, for example `import ui "../../vendor/gekko/ui"`. This adapter form is used wherever a local overlap name stays:

```odin
r, _ := ui.area_intersect(a, b)
return r
```

1. **`hop`, `metalview`, `editor_scene`.** Delete `rect_intersect` in `hop/controller.odin:227` and `metalview/frame.odin:31`. Callers, also in `hop/overlay.odin:253`, `metalview/paint.odin` and `metalview/caret_shape.odin`, call `ui.area_intersect`. `caret_shape.odin` needs the import. In `editor_scene.clip_rect` keep both validity checks and replace only the arithmetic. Run `verify:hop`, `test:metalview`, `verify:packages`.

2. **`bento_view`.**
   - `interaction/geom.odin`: the alias and the adapter from section 4.
   - `interaction/route.odin`: `view_tooltip` calls `popup.place` with the control rectangle, size `{text width + 18, 26}`, safe area `{0, 0, width, height}` and `{side = .Below, flip = .Always, gap = 4}`. Not placed means an inactive tooltip.
   - `build.odin`: move the limit check, push and note out of `b_shape` into `b_inst`; add `b_panel` and `rect_f64`.
   - `draw.odin`: use `b_panel` for the shell, knob, badge, card, placeholder, chip and tooltip. `b_rrect` and `b_border` stay for single shapes and the fallback.
   - `example/adapter.odin`, `example/smoke.odin`: `window.KEY_*`.
   - `check.py`, `design.md`: the dependency rule from section 4.
   - Run `verify:bento-view`.

3. **`strip_window`.** Adapter for `rect_intersect`. Delete `rect_contains_point`; `routing.odin:21,102` call `ui.area_contains`. `compose_border` paints `ui.area_outside(b, inner)` where `inner, _ := ui.area_inset(b, w)`. Run `verify:strip-window`.

4. **`rich_paint`, `rich_editor`, `code_editor`.** Adapters. Keep the exported name `rich_paint.rect_intersect`; `tests/rich_editor/canvas_mutations.py:32` looks for its call. Replace `contains` (four uses), the comparisons in `inside_text_clip` and at `dispatch.odin:587`. Run `test:rich-paint`, `test:rich-editor`, `verify:code-editor`.

5. **`pdf_reader`, `chart_view`, `diagram_view`, `catalog_view`.** Adapters and hit tests; `catalog_view` takes only the hit test. Keep the `pdf_reader.rect_contains` signature; its tests call it with `[2]f32`. Run `test:pdf-reader`, `test:chart-painter`, `test:diagram-view`.

   `catalog_view` now imports `gekko/ui`, so `tests/catalog-view/check.py` needs three edits. They are not in the patch:
   - `PRODUCTION_IMPORT_ALLOW` (line 69): add `"../../vendor/gekko/ui"`.
   - `allowed` in `validate_closure` (line 1002): add `"vendor/gekko/ui"`.
   - `REPLAY_VENDOR_PACKAGES` (line 1837): add `"ui"`. The replay copies these packages for its mutants and rejects any other Gekko source.

   `tests/catalog-view/pixel_controls.py` copies an exact list of packages; it now also needs `vendor/gekko/ui` and `tests/render_frame`.

   No mise task runs this script. Run `mise exec -- python -B tests/catalog-view/check.py` if the machine allows it, and record the result. If it fails, compare with base.

6. **`document_host/native`.** `clip_segment` keeps its signature and becomes an adapter over `ui.area_clip_segment`. `emit_selected_outline` uses `area_inset` and `area_outside` as in step 3. `smoke/main.odin` uses `window.KEY_ESCAPE`. Add `vendor/gekko/ui` to `native_extra` in `odin/document_host/check.py:464`; this edit is not in the patch. No mise task runs that script, and its dependency stage already fails at base: it forbids `odin/mac`, which the native package reaches through `odin/mac/imageio`, and ten more directories are missing from its list. Record that, do not repair it. Run `verify:document-view`.

7. **`workspace_host`.** Adapter in `decision/decision.odin`; hit tests in `lasso_control.odin`, `events.odin`, `book_tools.odin`. Two scripts copy the decision package and now need Gekko beside it:
   - `decision_controls.py`: copy to `odin/workspace_host/decision` below the private root, link `vendor` there, and build that path.
   - `tests/scan_reader/check.py:450`: add `"vendor/gekko/ui"` to `COPY_TREES`.
   - Run `test:workspace-host`, `verify:scan-reader`.

8. **Key names.** Delete the constants and write `window.KEY_*` in the packages of section 4, including their tests and replays. **Replace by value and in one pass.** Two passes turn Backspace into forward delete, because `KEY_DELETE` means 117 in `terminal/app` and 51 in Gekko.

   | Old | New |
   | --- | --- |
   | `KEY_BACKSPACE`, `KC_BACKSPACE` | `window.KEY_DELETE` |
   | terminal `KEY_DELETE`, `KC_FORWARD_DELETE` | `window.KEY_FORWARD_DELETE` |
   | terminal `KEY_ENTER` | `window.KEY_KEYPAD_ENTER` |
   | `KC_LBRACKET`, `KC_RBRACKET` | `window.KEY_LEFT_BRACKET`, `window.KEY_RIGHT_BRACKET` |

   `FIT_KEY_CODE` becomes `window.KEY_0`. Other names keep their suffix. Run `test:composer`, `test:diagram-window`, `verify:diagram-watch`, `test:drawing-window`, `verify:terminal-native`, `test:mac`, `test:workspace-host`.

9. **Offscreen test helpers, last.** Add `take_rgba` to `tests/render_frame/frame.odin`. These 15 files drop their swap loop and call it: `document_host/native/{render,surface,blocks,frame}_test`, `rich_editor/{gpu,blocks}_test`, `bento_view/tests/render_consumer/render_test`, `chart_view/tests/render_consumer/render_test`, `rich_paint/harness_test`, `terminal/view/gpu_test`, `pdf_reader/metal_test`, `catalog_view/gpu_test`, `strip_window/gpu_test`, `strip_window/example/gpu_test`, `document_pdf/rig_test`. `drawing_view/harness_test.odin` `pass_finish` uses `gt.finish_image`. Expected pixels do not change. Rerun the tasks of those packages and `test:drawing-view`, `verify:document-pdf`.

10. **The check.** Add the four test files and `tests/gekko_geometry/check.py` from the patch.

    `odin/document_host/native/outline_test.odin` must carry `#+test`, like the other twelve test files there. Odin does not exclude a file by its `_test` name. Without the tag, production builds of the package would include `core:testing` and `gekko/gputest`. The patch now has the tag. `key_name_test.odin` and `shared_geometry_test.odin` have it too. `panel_test.odin` is in the test-only package `bento_view/tests/render_consumer`, which nothing imports, and follows `render_test.odin` there.

    Add this to `mise.toml`, and append `"verify:gekko-geometry"` to the `depends` list of `[tasks.test]` (line 257):

    ```toml
    [tasks."verify:gekko-geometry"]
    description = "Keep rectangle, panel and key code in Gekko, with mutation controls"
    depends = ["build:port-raven"]
    env = { MTL_DEBUG_LAYER = "1" }
    shell = ".raven/raven builds run -- sh -e -c"
    run = '''
    set -eu
    deps=.agents/skills/odin-package-design/scripts/deps.py
    python -B "$deps" odin/workspace_host/decision --require vendor/gekko/ui --forbid vendor/gekko/gpu --forbid vendor/gekko/metal --forbid vendor/gekko/window --forbid-tests-under odin
    python -B "$deps" odin/document_host/native --require vendor/gekko/ui --forbid vendor/gekko/gputest --forbid-tests-under odin
    python -B tests/gekko_geometry/check.py
    '''
    ```

11. **Finish.** Run `verify:gekko-geometry`, then the full gate list: `verify:hop`, `test:metalview`, `verify:bento-view`, `test:drawing-window`, `test:drawing-view`, `test:rich-editor`, `verify:strip-window`, `test:pdf-reader`, `test:chart-painter`, `verify:code-editor`, `test:diagram-view`, `test:diagram-window`, `verify:document-view`, `test:composer`, `test:mac`, `verify:terminal-native`, `test:workspace-host`, `verify:packages`. Confirm that `git diff --numstat` shows more production lines removed than added, that no tracked file is deleted, and that `git diff --submodule vendor` is the same as before the work.

At design time `git status` already shows ` m vendor/gekko`. Its nested `vendor/raven` was checked out at `b62f5e1` when the checkout was created, which is not the commit Gekko records. Leave it alone.

## 7. Acceptance

### Boundary scan

`check.py` reads production `odin/**/*.odin`, without tests, replays and the `odin/gekko` link. It looks for four kinds of code: the near edge of an overlap (`max(a.x, b.x)`), a half-open hit test, `clip_t`, and a `KEY_` or `KC_` constant with a number. `ALLOWED` names each file and procedure that stays, with a reason. A new match fails, and so does an entry that no longer matches.

It is a text scan. It does not see a copy written with other shapes, such as `if` chains, or a bare number like `key_code == 53`.

### New tests

Expected values are written out from the rules, not read from the code.

| Test | Expectation |
| --- | --- |
| `test_tooltip_flips_above_and_fits_a_short_window` | Below while 26 points fit after a gap of 4. One point less: 30 points above the control. |
| `test_shared_edge_belongs_to_one_rectangle` | Point 40 between `[10,40)` and `[40,70)` belongs to the second only. Touching rectangles have the zero overlap. |
| `test_panel_edges_fill_whole_device_pixels` | A badge from 20.3 to 80.3: border columns 20 and 79 at 1x, 41 and 160 at 2x, full color. The columns outside are backdrop. Colors come from source-over arithmetic. Dark and light. |
| `test_key_names_match_the_physical_keys` | Ten key codes from the macOS header `Events.h`, as numbers |
| `selected_outline_covers_all_four_edges` | Pixels on all four edges and corners, and beside them; a one-point-wide clip is filled |

### Mutation controls

A mutant must build, and its failure must be reported from the named test file. A build error does not count.

| Control | Must fail |
| --- | --- |
| Overlap, hit test, `clip_t` or key constant put back (4) | the scan |
| Tooltip never flips | tooltip test |
| Right and bottom edges closed | shared edge test |
| Panel not snapped | panel pixel test |
| Forward delete named backspace | key test |
| Last outline strip missing | outline test |

### What ran on the prototype

With `-vet`, Metal validation on and bad memory as a failure:

- `check.py`: passed; all nine controls were rejected; the four test groups passed with `-o:none` and `-o:speed`.
- Package tests, `-o` default: `hop` 72, `metalview` 110, `editor_scene` 16, `bento_view` 10, its `interaction` 69, `example` 11, `tests/consumer` 22 and `tests/render_consumer` 25, `rich_editor` 164, `rich_paint` 101, `strip_window` 82, its `example` 5, `pdf_reader` 80, `pdf_embed` 64, `document_pdf` 13, `chart_view` 12, its `render_consumer` 27, `code_editor` 10, `tests/code_editor` 5, `diagram_view` 83, `diagram_window` 194, `drawing_view` 57, `drawing_window` 100, `catalog_view` 153, `document_host/native` 33, `terminal/view` 46, `terminal/app` 18, `composer/native` 43, `mac` 68, `workspace_host` 86, its `consumer` 55, `decision` 45 and `diagram_pane` 5, `tests/rich_editor` 7, both window replays 10 and 13.
- `odin check` of all 230 `main` packages: no failure that base does not also have. Twenty fail in both copies.
- `decision_controls.py` and its test: passed.

After the design review I corrected the patch and applied it to a new scratch copy:

- `deps.py` on `document_host/native`, forbidding `gputest` and test files: passed with `#+test`, failed with `forbidden vendor/gekko/gputest` without it.
- `selected_outline_covers_all_four_edges`: passed with `-o:none` and `-o:speed`.
- The import and closure rules of `tests/catalog-view/check.py`: failed with the patch alone, passed with the three edits of step 5. I called those rules directly; the whole script did not run.

### Tests of deleted code

None is deleted. The segment, overlap and hit tests now run against the adapters. Some tests only change constant names, which keeps the same numbers.

### Proofs

No Lean or Quint work. No state machine or proven algorithm changes. The proofs behind the new calls are Gekko's `ui/Areas.lean` and `popup` placement. Emaki's own proofs, for example `bento_view/proofs/View.lean` and `rich_paint/proofs/Paint.lean`, stay as they are and must still pass.

## 8. Gekko gaps

These call sites keep their code because the current API does not fit.

| Site | Reason | API needed |
| --- | --- | --- |
| `mac/vim_route/route.odin:77`, `mac/hop_route/route.odin:33` | Importing `gekko/window` for a number links AppKit. `tests/code_editor/check.py` forbids it. | A portable `gekko/keys` package that `window` re-exports |
| `composer/journey/main.odin:127`, `diagram_window/journey.odin:98`, `workspace_host/inert.odin:25-62` | They need to know now whether the window is visible. The hook reports changes only and starts from an assumed Visible, so a journey could pass on a covered window. | `window.visibility_sample(w: ^Window) -> Visibility` |
| `catalog_view/view.odin` `rect_intersect` | `area_intersect` returns the zero rectangle; the snapshot and its replay model expect the non-empty extent | An overlap that keeps the extents of an empty result |
| `diagram/spatial.odin:65` | The type is `{min_x, min_y, max_x, max_y}` | That shape in `area_*` |
| 15 test files using `take_rgba` | They check their frame between commit and wait. `finish_image` does both, and discards when staging fails. | `gputest.take_image(k: ^Command, allocator) -> (Image, Status)`. Then `take_rgba` goes away. |
| `bento_view/build.odin` `b_panel` | Bento allows a different scale per axis | `panel_records` with `scale: [2]f64`. Then the fallback goes away. |

Written in both Emaki and Bukko, not covered by Gekko today:

- integer pixel-box overlap: Emaki `rich_paint`, `widgets`, `document_view`, `document_pdf`; Bukko viewports. Overflow rules differ.
- rounded-rectangle records: Emaki `bento_view/build.odin` and `widgets/paint`.
- key code numbers in event routing.

The Bukko part is taken from Gekko's migration table. I did not read Bukko's code in this slice.

## 9. Left open

- **Kept because of a package rule:** `drawing_window/layout.odin:104` and `drawing_view/geometry.odin:120` (`tests/drawing-layout/check.py` forbids `gekko/ui`), `pdf_embed/gpu.odin:156` (fixed import list), `bento_grid/frame.odin:191,209` and `strip_gesture/placement.odin:164` (headless). The first two are rows of Gekko's table or depend on one. A reviewed change to those checks could free them.
- **Do not migrate**, as Gekko's table says: `charts/charts.odin:62`, `pdf_embed/coords.odin:52`, `document_host/geometry.odin`, `library/geometry.odin`, `document_pdf/geometry.odin`, `pdf_source/geometry.odin:54`.
- **Closed or different rules:** `diagram/spatial.odin:69`, `drawing` `bbox_contains`, `metalview/caret_shape.odin:56` and `rich_editor` `clip_to_text` (they keep a zero-width caret).
- **Bare key numbers** in `document_host/native/client.odin:207-260`, `rich_editor/reading.odin:19`, `strip_window/host.odin:1066`, `pdf_reader/tools.odin`, `strip_window/example/editor_pane.odin` and `workspace_host/{native,events,document,rich,book,sketch}.odin`. The text input slice changes much of this routing.
- **Text input.** `text_field` and the `ime` route belong to a later slice.
- **`diagram_view` readback.** Its interleave tests compare BGRA.
- **Other popups.** `list_nav`, `charts/tooltip.odin`, `hop` and `mac/hop_route` have nothing to move.

## 10. Design review

Both findings were correct.

| Finding | Correction |
| --- | --- |
| `outline_test.odin` had no `#+test` | Tag added to the patch and required in step 10. The new task also checks the closure of `document_host/native`, because the gate list does not include `verify:document-pdf`. |
| `PRODUCTION_IMPORT_ALLOW` in the catalog check was missed | Added in step 5. The same script has a third list, `REPLAY_VENDOR_PACKAGES`, which the review did not name; it is added too. |

## 11. Implementation results

Changes beyond the prototype patch: `mise.toml` (the new task), `tests/catalog-view/check.py` (three lists), `tests/catalog-view/pixel_controls.py` (two copied packages), `odin/document_host/check.py` (`native_extra`), and `catalog_view` keeping its own overlap. Production Odin changes by +218 and −327 lines.

Passed: every task in step 11 and `verify:gekko-geometry`; also `test:rich-paint`, `verify:diagram-watch`, `verify:scan-reader`, `test:pdf-window`, `verify:pdf-embed`, `verify:stream-pane`, `verify:composer`, `verify:code-ime`, `verify:viewer-blocks`, `verify:silent-editor`, `verify:editable-layout`, `verify:file-window`, `verify:djot-constructs`, `verify:markup-styles`, `verify:terminal-emphasis`, `decision_controls.py` with its test, and `tests/catalog-view/check.py`.

Still open:

- `verify:document-pdf` fails: the gate rejects seven `-vet` warnings in `vendor/gekko/window` test files. The same `odin test` on an export of the base commit prints the same seven. Its stages after that one did not run. The `document_pdf` tests pass directly with `-o:none` and `-o:speed`.
- `odin/document_host/check.py` was not run; see step 6.
- The full `mise run test` was not run.

