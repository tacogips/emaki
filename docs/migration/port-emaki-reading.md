# Reading window options, outline positions and supplied page text

Design for slice `port-emaki-reading`, base fd5ab4d7. The joined run passed the reading, PDF source and reader test suites and rejected all four mutation controls.
## 1. Verified gap
| Fact | Evidence |
| --- | --- |
| `run_reader` takes a handler and media only. It has no start offset, scroll hook, pointer, paint hook, controls or test backend | `odin/rich_editor/reading.odin:92`; `window.odin:196` sets `hooks.pointer = nil` |
| A wheel at an edge is clamped and the rest of the delta is lost | `dispatch.odin:588`, `:608` |
| A pointer selection needs `p.focused`, and a reading window never has it | `dispatch.odin` `pointer_down`, `window.odin:350` |
| `Window_Chrome` draws application controls over a panel, but only for the editor; it does not reduce the text area | `window_chrome.odin`, `run_chrome_window` |
| Bukko copied the host for its colours, the private `reading_key` and a fake backend | Bukko `odin/epub_reader/host.odin`; gaps K3 and K5 in its `docs/migration/bukko-theme.md` |
| `pdf_source.outline` already gives title, depth and page from the retained document without a copy. It has **no position** | `outline.odin:120`; `vendor/odin-pdf/outline_darwin.odin:175` "View and coordinate operands are never read" |
| Page text, region text, find and the text layer come from PDFKit only, so a scanned page has none | `source.odin:243`, `:262`, `:271`, `:280` |
| `page.find_text` and `reader_selection` read text only through `page_source_text_layer` | `odin/page/search.odin`, `odin/pdf_reader/reader.odin` |
| Words with boxes already convert to a `page.Text_Layer`, and image decks accept them; only PDF sources do not | `odin/page_images/ocr.odin` `ocr_to_text_layer`, `deck_attach_ocr` |
## 2. User journey
A reader opens a book where it was left. A push past the end of a chapter opens the next one, once per gesture. Dragging selects text, Command-C copies it, and an application key or panel acts on it. A find strip and a contents pane sit beside the text. In a scanned PDF, recognised words can be found, selected and copied, and a contents row jumps to its heading.
## 3. Reading window: `odin/rich_editor/reading_window.odin`, `reading_model.odin`
```odin
Reading_Insets :: struct {top, left, right, bottom: f64}
Reading_Areas :: struct {body, top, left, right, bottom: gm.Rect}
READING_BODY_MIN :: [2]f64{160, 120}
reading_areas :: proc(size: [2]f64, insets: Reading_Insets) -> Reading_Areas

Reading_Edge :: enum u8 {Start, End}
Reading_Push :: struct {edge: Reading_Edge, points: f64, event: window.Scroll} // points > 0: beyond the edge
Reading_Action :: enum u8 {Released, Copied, Copy_Refused, Key}
Reading_Selection :: struct {
	text: string, from, to: uint, units: rc.UTF16_Range, // UTF-8 bytes; text borrows the panel
	bounds: rl.Rect, visible: bool, // first visible fragment, window points
}
Reading_Options :: struct {
	user: rawptr, handler: Reading_Handler, media: rp.Media_Provider,
	size: [2]f64, start_y: f32, // zero size: 820 x 720
	edge: proc(user: rawptr, p: ^Panel, push: Reading_Push) -> (turned: bool, err: Error),
	select: bool, action: proc(user: rawptr, p: ^Panel, action: Reading_Action, key: string, sel: Reading_Selection) -> Error,
	clipboard: Clipboard, // write == nil: the system pasteboard
	insets: proc(user: rawptr, size: [2]f64) -> Reading_Insets, // asked at every sample and draw
	chrome: Window_Chrome, // zero, or complete; draws the strips and panes
	pane_scroll: proc(user: rawptr, event: window.Scroll) -> (owned: bool, result: Result),
	paint: proc(rawptr, ^Panel, ^rp.Painter, ^gm.Command, ^gm.Pass, [2]f64, rp.Media_Provider) -> Layer_Result, // nil: encode_frame
	backend: ^window.Backend, // tests only; the window is then not activated
}
Reading_Exit :: struct {ok, safe: bool, err: Error, scroll_y: f32}
run_reader_with :: proc(p: ^Panel, title: string, o: Reading_Options) -> Reading_Exit
reading_selection :: proc(p: ^Panel) -> (Reading_Selection, bool)
reading_clear_selection :: proc(p: ^Panel) -> Error
```
`reading_key` becomes public. `run_reader`, `run_reading_session` and `reading_viewport` keep their code paths.
- **R1 Offset in.** `start_y` is applied once, after the first valid layout, clamped by `scroll_to_offset`. Negative and non-finite values mean 0. A key, edge or action call before that layout first tries to place; after the call the offset is spent, so it never lands in other content.
- **R2 Offset out.** `scroll_y` is the final panel offset, or `start_y` if nothing was placed. During the run hooks read `state(p).scroll_y`.
- **R3 Edge.** With `next = before - delta` (lines times line height), the hook runs iff `next < 0` (Start, `-next`) or `next > limit` (End, `next - limit`). Landing exactly on an edge is no push. A document that fits pushes in both directions. The clamped scroll is applied first.
- **R4 One turn per gesture.** After `turned`, pushes are dropped until an event with the Began phase bit (1), or one with neither phase nor momentum (a wheel notch).
- **R5 Selection.** With `select`, a press inside the text starts at `hit_byte`; Shift extends. A drag clamps the point into `text_clip`. The panel stays unfocused, so there is no caret and no text input. Any key, edge or action call ends the drag: the anchor may name replaced text.
- **R6 Actions.** `Released`: a drag ended non-empty. Command-C writes the clipboard, then reports `Copied` or `Copy_Refused`. `Key`: an unmapped key without Command, Control, Option or repeat, while text is selected; `key` is its lower-case character. Mapped reading keys always go to `handler`.
- **R7 Areas.** The five rectangles tile the window: top and bottom have full width, left and right lie between them. Bad or negative insets are 0. The body keeps `READING_BODY_MIN` where the window allows it; right yields before left, bottom before top. The text margin of `reading_viewport` is computed from the body, so zero insets give today's viewport.
- **R8 Input order.** A running text drag, then `chrome.pointer`, then the body. Keys go to `chrome.key` first. Wheel: `pane_scroll`, then the text.
- **R9 Redraw.** After a hook call a display is requested if the panel is dirty or there is chrome. Focus changes always request one, so a new theme appears.
- **R10 Failure.** A hook error closes the window and is returned in `err`. Bad options (no handler, partial chrome) give `.Invalid`, `safe`, and no window.

**Ownership.** `Reading_Run` holds a copy of the options and is allocated with `p.allocator`. `// lifetime:` it is freed only when `safe`. Otherwise it, the panel, `user`, media and chrome must stay alive. `safe` means not quarantined and `result.failure` neither `.Gpu` nor `.Drain_Timeout`. Hooks run on the main thread with `h.busy` and `h.in_handler` set, like the handler today; they may call `replace_reading`, `layout` and `scroll_to_offset`. `paint` returns an open frame that the host then owns; `park` is refused.

**Shared lines** (list them in the notes):
- `window.odin`: `Host.reading: ^Reading_Run`; the parameter `run: ^Reading_Run = nil` last in `run_window_impl`; `when run is present, set `h.reading` and install the reading input hooks. Mark supplied test backends offscreen, skip first-responder negotiation when there is no native window, and skip native timers offscreen. Defer resize resampling inside reading callbacks and route reading chrome service through its hook error guard.
- `window_layer.odin`: `if h.reading != nil {return reading_encode(h, f, logical)}` first in `host_encode`.

**Bukko then deletes `host.odin`:** `show` calls `run_reader_with` with a `paint` that calls its `text_ink.encode` (it already returns `Layer_Result`), an `edge` that calls `step_chapter`, and its `Trail` offset as `start_y`. The pinned checkout remains read-only.
## 4. PDF outline with positions: `odin/pdf_source/outline_position.odin`
```odin
Outline_Entry :: struct {
	title: string, level: u16, // zero at the top
	has_page: bool, page: u32, // one-based, as in Outline_Item
	has_position: bool, position: page.Norm_Pt, // top-left of the displayed page
}
Outline_List :: struct {items: []Outline_Entry, allocator: runtime.Allocator}
outline_list :: proc(source: Source, work_budget := OUTLINE_UNLIMITED, allocator := context.allocator) -> (Outline_List, Outline_Status)
release_outline_list :: proc(list: ^Outline_List)
```
- **O1** Rows, order, levels and pages are exactly those of `outline`. The document stays borrowed from the Source.
- **O2** Under the same `cg_mu` hold, a second `outline_policy` walk with the same limits and `load` facts records an operand in `resolve`. The policy calls `resolve` once per admitted row, in order, so row k gets operand k. A different row count is `Invalid_Document`.
- **O3** Operands: `/XYZ` (2, 3), `/FitH` and `/FitBH` (y 2), `/FitV` and `/FitBV` (x 2), `/FitR` (x 2, y 5). A null or missing coordinate takes the left or top of the page box. None present, `/Fit`, `/FitB` or a non-finite number: no position. `/Dest` wins over `/A` as in the vendor walk, and only `/GoTo` counts.
- **O4** Named destinations are collected like the vendor does (`/Dests`, then the `/Names` tree, last binding wins) into a `Name_Table` whose value indexes an operand array. Every step is charged to the walker.
- **O5** A position is kept only if operand 0 is the dictionary of the row's page. Disagreement gives no position, never a wrong one.
- **O6** The point goes through `Page_Info.t` (crop and rotation), is flipped once, clamped to the page and put on the 10000 grid with `norm_axis(.., false)`.
- **O7** Any failure releases everything and returns an empty list. The budget applies to each walk. The titles move from the vendor result into the list; the caller releases it once.
- **Reader.** In `odin/pdf_reader/position.odin`: `reader_go_to_point :: proc(r: ^Reader, p: u32, y: u16) -> Error`. It takes a zero-based page, computes the offset with `page_rect`, and applies it silently through `reader_restore_position`. Convert outline pages from one-based before calling. A y above 10000 returns `Bad_Input`.
## 5. Supplied text layer: `odin/pdf_source/supplied.odin`
```odin
Supply_Status :: enum u8 {Ok, Closed, Bad_Page, Invalid_Layer, Out_Of_Memory, Overflow}
set_text_layer :: proc(source: Source, index: u32, layer: page.Text_Layer) -> Supply_Status
clear_text_layer :: proc(source: Source, index: u32) -> bool // true if one was removed
has_supplied_text :: proc(source: Source, index: u32) -> bool
text_revision :: proc(source: Source) -> u64 // grows with each set or clear, for find caches
```
- **T1** A supplied layer replaces the PDF text of that page until cleared. The application chooses the pages: it tests `extract_page_text` first, because Emaki cannot know whether poor embedded text should win.
- **T2** All four readers use it: `cb_text_layer`, `extract_page_text`, `extract_region_text`, `locate_text`. So find, lasso, copy and Bukko's `find_scan` follow without a change.
- **T3** The input is only borrowed. It is refused whole if it has no blocks, block ids do not increase strictly, text is not UTF-8, a word fails the rule of `text_block_validate_words`, or a box fails `norm_rect_is_well_formed` (the rule of `ocr_to_text_layer`, whose output is therefore accepted). A refusal or failed allocation keeps the previous layer.
- **T4** Leases are deep copies made with the caller's allocator (`Layer_Owner`), like PDF leases. They survive replacement, clearing and `close`.
- **T5** Page text joins blocks with LF. Region text takes words whose centre lies in the half-open region: consecutive words keep the text between them, separate runs join by `needs_separator`, blocks by LF; blank is absent. `locate_text` uses `utf16_match_ranges` inside each block and merges following words into one box while they overlap vertically by half the smaller height and do not go back in x. Boxes are whole words.
- **T6** `State` gains `text_mu`, `supplied: []^Layer_Owner` (made on the first set, so `open_bytes` allocates as before) and an atomic `text_rev`. The copy is built before acquiring the lock. The old one is freed after releasing it with `st.allocator`. Text queries and lease copies allocate under `text_mu`, so their allocators must not reenter the Source. `text_mu` is never held together with `cg_mu` or `kit_mu`. `state_destroy` frees the rest.
## 6. Tests
Expectations are worked out by hand here, not taken from the code. No Lean or Quint: these are short total functions and one latch, covered by tables.

| Test | Expectation |
| --- | --- |
| `reading_areas_tile` | 1000x800, top 40, left 260: body {260,40,740,760}, left {0,40,260,760}, viewport bounds {292,72,676,696}. 300x200 with left 260: left is 140 wide. NaN is 0 |
| `reading_edge_table` | limit 100: 90 and dy -30: End 20; 10 and +25: Start 15; 100 and -28: End 28; 90 and -10: none. Limit 0: both edges |
| `reading_one_turn_per_gesture` | Began and turned, three momentum pushes: 1 call; the next Began: 2; two wheel notches: 4 |
| `reading_start_offset_once` | placed at 30; not applied after a hook replaced the text; exit before a layout returns 30 |
| `reading_select_copy_act` | a drag over 第一章 gives bytes 0..9 and units 0..3; `Released` once; Command-C passes the text to the injected clipboard; a refused write gives `Copy_Refused`; `h` gives `Key`; the panel never has focus |
| `reading_replace_ends_drag` | a key replaces the text during a drag; later drag events select nothing |
| `reading_refuses_bad_options` | partial chrome, no handler: `.Invalid`, `safe`, no allocation left |
| `outline_positions` | 300x200: XYZ 75 150 is (2500,2500); FitH 50 is (0,7500); FitR 30 40 90 100 is (1000,5000); Fit has none. Rotate 90, XYZ 75 150: (7500,2500). Crop [50 20 250 180], XYZ 100 140: (2500,2500). By name and by string: the same point |
| `outline_list_matches_outline` | rows equal `outline` on `fx.outlined`; allocation sweep; budget 0 is `Work_Limit` |
| `reader_point_jump` | y 5000 lands at slot start plus half the page height; the last page clamps; y 10001 is refused |
| `supplied_find_select_copy` | on `hello_scan`, below |
| `supplied_refusals_and_leases` | each T3 case keeps the old layer; a lease survives replace, clear and close; allocation sweep; revision grows only on success |
| `supplied_concurrent` | leases on workers while the owner replaces; every lease is wholly old or wholly new |

Fixture for `supplied_find_select_copy`: block 0 "Hello world" with [0,5) at {1000,1000,3000,2000} and [6,11) at {3200,1000,5200,2000}; block 1 "猫です。" with one word at {1000,3000,2500,4000}. Page text is "Hello world\n猫です。"; `locate_text("hello WORLD")` gives the single box {1000,1000,5200,2000}; `page.find_text("world")` gives bytes 6..11; the region {900,900,3100,2100} gives "Hello"; a lasso on 猫です。 gives that text; after clearing, the page has no text again.
Mutation controls, `tests/emaki_reading/controls.py` (private copy of the sources, unique anchor, only the named test must fail): M1 drop the gesture latch: `reading_one_turn_per_gesture`. M2 flip `>` to `>=` at the end edge: `reading_edge_table`. M3 skip the y flip: `outline_positions`. M4 let `locate_text` ignore the supplied layer: `supplied_find_select_copy`.
## 7. mise task
```toml
[tasks."verify:emaki-reading"]
description = "Verify reading window options, outline positions and supplied page text with mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { RAVEN_KEEP_TEST_SCRATCH = "1", MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
d="$RAVEN_RUN_DIR"
python -B .agents/skills/odin-package-design/scripts/deps.py odin/pdf_source --forbid vendor/gekko/window --forbid odin/page_images
python -B tests/emaki_reading/controls.py "$d"
'''
```
## 8. Follow-up verification
The follow-up task compiles each suite once per mode from `scripts/check_modes.py`, selects the named tests at runtime, then checks four private mutants. `scripts/check_jobs.py` supplies the worker cap and timeout.
## 9. Gaps and what stays open
- **Gekko gaps.** In `.Normal` key mode a view has no `copy:` action, so an Edit menu cannot copy from a reader; needed: an optional `Hooks.action(op)`. Named constants for the `Scroll` phase bits.
- **odin-pdf gap.** Coordinates in `Outline_Item` would remove the second walk. The catalog getters in `pdf_source/native.odin` read PDF document structure through the existing CoreGraphics binding. Gekko continues to own window and GPU primitives. **Duplicates.** Bukko `odin/epub_reader/host.odin` duplicates reader hosting and key mapping. Bukko `odin/text_ink` rewrites laid-out colours (gap K4). Bukko `reader_window/find_scan/scan_page` already reads the shared layer lease, so its scanner can consume supplied text once its host provides it.
- **Open.** Double-click word selection, scrolling while dragging past the edge, pointer links, glyph-exact boxes in supplied words, and a run in a real window.
