# Emaki: boxes for a text hit on a PDF page

Slice `emaki-pdf-outline`, base `40326e73`. A consumer that found text on a page asks the page
source where that text stands and gets one box for each visual line, or a clear answer why not.

## 1. Verified gap

| Fact at the base | Place |
|---|---|
| A page source has six calls. None takes a text range. | [model.odin](../../odin/page/model.odin) `Page_Source_Table` |
| `locate_text` takes a query, not a range: it returns the boxes of **every** occurrence, without saying which box belongs to which. It needs the concrete `pdf_source.Source`. | [source.odin](../../odin/pdf_source/source.odin) `locate_text`, [text.odin](../../odin/pdf_source/text.odin) `locate_matches` |
| The layer has a box for each word. A hit gets the whole box of each word it touches, never one box for a line. | [search.odin](../../odin/page/search.odin) `collect_word_rects` |
| The layer rebuilds text: paragraphs are joined runs, in another order than the page text, with added spaces. Where a run came from is known only inside `text_layer_lease` and is then lost. | `text.odin` `build_paras`, `text_layer_lease` |

The first consumer, Bukko's reader, keeps only a `page.Page_Source`. Its hits are
`{page, block_ordinal, block_id, start, end}`: **bytes of one layer block**
(`reader_window/find_scan/bank.odin`, `layer.odin`). A hit without boxes shows
"on page N, not marked" (`find_strip.odin`, test `find_states_its_bounds`). Its `rest-panes.md`,
section 10, asks for a range call on the page source. Another copy, stored at import, is
`extract_page_text` with trimmed lines, no blank lines and `\n` between them
(`pdf_inspect/policy.odin`, `summarize_physical_lines`).

So there are two texts to point into, and copies that differ from them only in white space.

### Measured PDFKit behaviour (macOS 26, probe with the package fixtures)

| Case | Result | Consequence |
|---|---|---|
| Two columns on one baseline, gap 29 to 79 pt | page text `left right\nmore text`; one PDFKit line with one box across the gutter | split a line at a gutter |
| The same page as a layer | blocks `left more` and `right text` | a block hit is several page ranges; one range from its first to its last byte would also mark `right` |
| Vertical Japanese (Identity-V), text turned by its matrix, Arabic | one PDFKit line and one correct box | take lines from PDFKit, not from the layer's row rule |
| The same in the layer | one run for each word (`same_row` is false) | join neighbouring runs again before asking PDFKit |
| Hit inside a ligature glyph (`i` of a glyph `fic`) | the box of the whole glyph; the reported range is wider than asked | clip reported ranges to the request |
| Hyphen at a line end | page text `exam-\nple`, never `example` | a copy without the hyphen cannot be mapped |
| Text outside the crop box | missing from the page text | a copy of the uncropped text cannot be mapped |
| Cost, 840 words, debug build | layer 180 to 300 ms; 60 range selections 2.5 ms | a block hit costs one layer; see section 9 |

In every native case probed each word had a box. A native hit is boxless only if PDFKit gives no
visible geometry, and then this call answers `No_Boxes` too. The gain is for holders of page
text or a stored copy, for exact ranges, and for one box a line instead of one a word.

## 2. User journey

1. A reader searches a PDF for a phrase that wraps. Both lines are outlined, each with one box
   that starts and ends at the found letters.
2. In a two-column page the outline of a phrase in the left column never touches the right one.
3. A search result comes from a stored index. The page opens and the stored range is outlined. If
   the stored text no longer matches the page, the reader still says "on page N, not marked".
4. A word that occurs five times is outlined only where the hit is.

## 3. Which text the range refers to

`Text_Place.text` is the caller's **whole copy** of one text, and `start`, `end` are half-open
UTF-8 byte offsets **in that copy**. `of` names the text:

- `.Page`: the text of `pdf_source.extract_page_text` for this page.
- `.Block`: the text of the block with id `block` in the text layer this source returns.

With a supplied layer both mean the supplied text; page text is then its blocks with `\n` between.

A copy is accepted if it holds the same characters in the same order, **white space aside**
(`unicode.is_space`). Trimmed lines, removed blank lines and changed line ends therefore map. Any
other difference gives `Text_Differs`: another case, a removed hyphen, normalised accents, a crop,
newer text, or a block id that does not exist. The source never guesses and never searches.
A character count is not needed: a caller with a character range converts it to bytes in its copy.

White space has no box. The range is reduced to its *ink*, the characters that are not white space.

## 4. Invariants

- I1 The marked ink is exactly the ink of the range: same count, same order, never another
  occurrence of the same word.
- I2 Nothing is marked unless the whole copy matches the text at this moment.
- I3 One box for each visual line, in reading order of the range. A visual line is a PDFKit line,
  cut where the layer would also see a gutter: both parts on one row and a forward gap above the
  larger height.
- I4 Boxes are in the display space of the page (after rotation, inside the crop, 0 to 10000, top
  left) and have an area. A part that is clipped away has no box.
- I5 `out[:count]` is an exact prefix. `More` means that at least one further box exists.
- I6 `Cancelled` and a resource error give `count == 0`. Nothing past `count` has a meaning, and
  nothing past `len(out)` is written.
- I7 The zero status is `Unsupported`, so a zero value never means success.
- I8 `text_layer`, `extract_page_text` and `locate_text` give the same results as before.

## 5. Packages and public API

`odin/page` (portable, new file `text_place.odin`, new import `core:unicode`):

```odin
Text_Of :: enum u8 {Page, Block}

// The caller's copy of one text and a byte range in it. Borrowed for the call.
Text_Place :: struct {
	of:         Text_Of,
	block:      u32,    // id of the block, for .Block
	text:       string, // the whole copy
	start, end: uint,   // half-open bytes of text
}

Boxes_Status :: enum u8 {
	Unsupported,  // the source has no such call
	Ok,           // at least one box, and all of them
	More,         // out is full, further boxes exist
	No_Boxes,     // the text is there, without a visible place
	Empty,        // the range holds no ink
	Bad_Range,    // reversed, past the end, inside a character, or text is not UTF-8
	Bad_Page,
	No_Text,      // the page has no text, or only white space
	Text_Differs, // the copy is not this text
	Cancelled,
}

// Optional: nil answers Unsupported. Last field of Page_Source_Table.
text_boxes: proc(state: rawptr, page: u32, place: Text_Place, out: []Norm_Rect,
                 cancel: ^Cancel_Token, allocator: runtime.Allocator) -> (int, Boxes_Status, Resource_Error)

page_source_text_boxes :: proc(s: Page_Source, page: u32, place: Text_Place, out: []Norm_Rect,
	cancel: ^Cancel_Token = nil, allocator := context.allocator) -> (count: int, status: Boxes_Status, res: Resource_Error)

// The same answer from any layer with word boxes: for OCR sources and wrappers. Never allocates.
// size is the page size in points; it decides whether a word is tall. {0, 0} means square.
layer_text_boxes :: proc(layer: Text_Layer, place: Text_Place, size: [2]f32, out: []Norm_Rect,
	cancel: ^Cancel_Token = nil) -> (count: int, status: Boxes_Status)

// Range arithmetic, shared with pdf_source. Ink = characters that are not white space.
text_ink_range :: proc(p: Text_Place) -> (first, last: int, status: Boxes_Status) // Ok, Empty, Bad_Range
ink_take :: proc(rest: ^string, part: string) -> bool // part's ink is the next ink of rest; advances rest
ink_left :: proc(rest: string) -> bool
ink_cut  :: proc(part: string, before, first, last: int) -> (lo, hi, after: int)
```

`text_ink_range` numbers the ink of the copy from 0 and returns the numbers `[first, last)` of the
range. A text made of parts is then walked twice without allocation: once with `ink_take` over all
parts and `ink_left` at the end (I2), once with `ink_cut`, where `before` is the number of ink
characters in earlier parts, `after` the same for the next part, and `part[lo:hi]` the shortest
slice that holds the selected ink of this part. `lo == hi == 0` if there is none.

`odin/pdf_source` gets no new public name. `page_source(source)` serves the call; the new private
file `text_range.odin` implements it. No Gekko, AppKit or Metal is involved.

Order of refusals: `Unsupported`, `Cancelled`, `Bad_Range`, `Empty`, `Bad_Page`, `No_Text`,
`Text_Differs`; then the result.

### How a consumer calls it

```odin
boxes: [64]page.Norm_Rect
n, status, res := page.page_source_text_boxes(view, hit.page,
	{of = .Block, block = hit.block_id, text = block.text, start = uint(hit.start), end = uint(hit.end)},
	boxes[:], &cancel, allocator)
// res == .None and status Ok or More: outline boxes[:n]. Else: "on page N, not marked".
```

Call it on a worker, as for `text_layer`. A wrapper that replaces the layer on some pages, such as
Bukko's `Words`, sets the slot: it forwards to the inner source on pages it leaves alone and calls
`layer_text_boxes` with its own layer on the others. Without the slot it answers `Unsupported`.

## 6. Implementation in `pdf_source`

Native path, under `kit_mu` and an autorelease pool, never nested with another lock:

1. Decode the page text. For `.Page` the text has one part. For `.Block` build the layer's parts
   and follow the run chain of paragraph `block`; the added separators are white space and need
   no care.
2. Match all parts, then cut them. Each cut is a byte interval of the page text.
3. Hold one pending interval. Join the next one if the page text between them is white space without
   `\n` or `\r` (or empty); otherwise mark the pending one. This rejoins vertical text, whose
   layer has a run for each word, and keeps a block's lines apart.
4. Mark an interval: `selectionForRange:`, then `selectionsByLine`. For each line clip its reported
   ranges to the interval and split the text there into ink words at white space. With fewer than
   two words the line's own bounds are the box. Otherwise take the bounds of each word and start
   a new box where `column_gap` holds; if no gap is found use the line's own bounds, else the union
   of the words of each group. Convert with the present `fragment_norm`.

PDFKit puts white space into the page text at each gutter that it bridges, so words are the only
places to cut. Right-to-left and vertical lines are not cut (section 9).

Supplied path, under `text_mu`: `page.layer_text_boxes` on the stored blocks. Existing
`supplied_matches` stays as it is.

`layer_text_boxes` takes for each block the words that overlap the cut (`word_overlaps_span`) and
joins a word to the box while it stays on the line. A block is *vertical* if, among its words with
at least two ink characters, more are taller than wide than the reverse, measured in points.
Horizontal: the present rule of `supplied_same_line`. Vertical: the same with the axes
exchanged, `b.y0 >= a.y0` and twice the horizontal overlap at least the smaller width. Boxes of
different blocks are never joined. Zero-area rectangles are skipped.

### Ownership and failure

- `place.text` and `out` are borrowed until return. The result needs no release.
- Scratch uses `allocator` and is freed on every path. A refused allocation gives `Out_Of_Memory`,
  a size that does not fit `Overflow`, both with `count == 0` and status `Unsupported`; the source
  stays usable.
- PDFKit unavailable: `No_Text`. Unusable page geometry with matching text: `No_Boxes`.
- `cancel` may be nil. It is read before the lock, after it, before each text line while a layer is
  built, and before each selection. One native selection cannot be interrupted.
- The bound on results is `len(out)`; work stops at the first box that does not fit. `len(out) == 0`
  is allowed and answers `More` or `No_Boxes`.
- If the supplied layer changes between search and call, the copy is compared with the new text.

## 7. Lean and Quint

Lean, new file `odin/page/proofs/TextPlace.lean`, over lists of `(width, ink)`:

| Theorem | Statement |
|---|---|
| `cut_count` | the ink in `[lo, hi)` of a part with `n` ink characters is `min (before+n) last - max before first` |
| `cut_edges` | if `lo < hi`, the first and the last character of the cut are ink |
| `cut_bytes` | with positive widths, `lo < hi` gives a positive byte interval inside the part |
| `parts_total` | if `first <= last <=` the total ink, the counts over all parts add up to `last - first` |
| `same_ink` | if two lists have the same ink sequence, the `k`-th ink character of one equals the `k`-th of the other, so the cut selects the characters of the range |

No `sorry`, no axiom. The proof is about this arithmetic. UTF-8 decoding, geometry and agreement
with the Odin code are covered by the tests, `ink_agrees_with_brute_force` in particular. No
Quint: the call keeps no state.

## 8. Acceptance tests

Horizontal expectations come from the Helvetica AFM widths, never from a returned box. Example:
`Alpha beta gamma delta ` is 11117 units and `epsilon` 3168, so at 16 pt from x = 60 the word spans
237.872 to 288.560, on a 600 pt page `floor` 3964 and `ceil` 4810. For heights require that a box
covers baseline to x-height and stays inside the 24 pt line pitch. Allow 1 unit on an exact edge.

`odin/page/text_place_test.odin` (package `page`, 6 tests):

| Test | Expected, by hand |
|---|---|
| `ink_range_by_hand` | `" ab\n日c"`: [1,3) gives 0..2; [3,8) gives 2..4; [3,4) and [2,2) Empty; [4,5) (inside 日), [3,2), [0,9), `max(uint)` and invalid UTF-8 Bad_Range |
| `ink_cut_by_hand` | part `"a bc"`, before 3, range 4..6: lo 2, hi 4, after 6. Range 0..3: 0, 0, 6. Range 3..5: 0, 3 |
| `copies_map_or_are_refused` | `"An exam-\nple ends."` against `"  An exam- ple\r\n\r\nends. "` matches and `ple` maps to [9,12). `example`, `an exam-`, one letter less and one more are refused |
| `ink_agrees_with_brute_force` | all texts up to 5 characters over `{a, b, space, 日}`, every range and every split into two parts, against a rune-array oracle written in the test |
| `layer_boxes_by_hand` | see below |
| `source_without_the_call` | nil slot and zero source: Unsupported, `out` unchanged |

`layer_boxes_by_hand`: words `Hello` {1000,1000,3000,2000} and `world` {3200,1000,5200,2000} in one
block and `猫です。` {1000,3000,2500,4000} in the next. The block hit [0,11) gives {1000,1000,5200,2000}.
The page hit `world\n猫` gives {3200,1000,5200,2000} and {1000,3000,2500,4000}. On 600 x 800 pt, `日本`
{8000,1000,8400,1600} above `語日` {8000,1600,8400,2200}: `本語` gives one box
{8000,1000,8400,2200}. The words `over` and `here` in wide boxes below each other give two. On
300 x 200 pt a word {1000,1000,1400,1500} is 12 pt wide and 10 pt high, so not vertical. Ids 4 and 9:
id 9 is found, id 1 is Text_Differs. A block without words is No_Boxes. A buffer of 1 for two boxes
gives More, count 1, and the element behind the buffer keeps its value. A cancelled token gives
Cancelled, 0.

`odin/pdf_source/text_range_test.odin` (package `pdf_source`, 10 tests, all through
`page.page_source_text_boxes`):

| Test | Expected, by hand |
|---|---|
| `range_lines_and_columns` | `epsilon\ncontinues` on `WRAPPED_CONTENT`: two boxes, x 3964..4810 and 1000..2142. New fixture `GUTTER_CONTENT` (`left`, `right` at 60 and 160 on y 700; `more`, `text` on y 676): page hit `left right` gives two boxes, 1000..1356 and 2666..3186. `beta gamma` on one line gives one |
| `range_block_runs` | `GUTTER_CONTENT`, block `left more`, hit [0,9): exactly two boxes, 1000..1356 and 1000..1608, on two rows; none touches x 2666 |
| `range_rotated_and_cropped` | `epsilon` at 90, 180, 270 degrees: the 0 degree box in points through the ideal maps of `design.md`. Crop [30 600 160 704]: hit `gam` starts at (140.944 - 30) / 130, 8534, and ends at 10000; the uncropped copy is Text_Differs |
| `range_vertical_and_sideways` | Identity-V, 24 pt, from (500, 700), advance 24: page hit and block hit `本語日` each give one box {8133,1550,8534,2450}. A hit across two vertical lines gives two boxes. Matrix `0 1 -1 0 100 100`: `beta gamma` gives one box with y 7071..8183 |
| `range_ligature_hyphen_repeat` | codes of 24 pt width for `of`, `fic`, `e` on 600 pt: `i` gives 1400..1800, `ffi` 1000..1800. `exam-\nple` gives two boxes, also from a copy with other white space; `example` is Text_Differs. The second of two equal lines (y 700 and 600) gives only the lower box |
| `range_refusals` | empty, only white space, reversed, past the end, inside a character, page 1 of 1 and `max(u32)`, missing block, page without text, zero source, and two faults at once in the order of section 5 |
| `range_cancel_and_limit` | cancelled before: 0. Cancelled by a hook at the second selection of three lines: Cancelled, 0. A worker that waits for `kit_mu`, cancelled by the test before it unlocks: Cancelled. Buffer 0, 1, 2 and 3 for two boxes: More 0, More 1, Ok 2, Ok 2 |
| `range_supplied_text` | the two hits of `layer_boxes_by_hand` through `set_text_layer`; a layer replaced after the search is Text_Differs; after `clear_text_layer` No_Text |
| `range_allocation_sweep` | each allocation refused in turn on a page hit and a block hit: Out_Of_Memory, count 0, no live allocation, and the next call succeeds |
| `range_through_a_wrapper` | a test source that forwards page 0 and serves its own layer on page 1 gives the right boxes for both |

The present suites of both packages run whole in the same binaries, which covers I8.

Mutation controls. Each edits one place that occurs once and must fail its named test:

| Name | Edit | Test |
|---|---|---|
| `gutter-bridged` | `column_gap` is never true | `range_lines_and_columns` |
| `block-as-one-range` | step 3 also joins across a line break or other text | `range_block_runs` |
| `copy-not-compared` | a failed `ink_take` is ignored | `range_refusals` |
| `space-counted` | `ink_cut` counts white space | `copies_map_or_are_refused` |
| `cancel-ignored` | the check before each selection is removed | `range_cancel_and_limit` |
| `vertical-ignored` | a block is never vertical | `layer_boxes_by_hand` |

### Task

```toml
[tasks."verify:pdf-hit-outline"]
description = "Verify the boxes of a text range on a PDF page: range proofs, copies of the text, lines, columns, rotation, crops, vertical text, cancel, limits and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
python -B "$deps" odin/page --forbid odin/pdf_source --forbid vendor/gekko --forbid vendor/odin-pdf
python -B "$deps" odin/pdf_source --require odin/page --forbid vendor/gekko/window --forbid odin/page_images
.raven/raven lean prove odin/page/proofs/TextPlace.lean
python -B tests/pdf_hit_outline/check.py "$RAVEN_RUN_DIR/pdf-hit-outline"
'''
```

Add `"verify:pdf-hit-outline"` at the end of `[tasks.test].depends`.

## 9. Left open

- **Bukko's side.** It must set the slot in `Words`, call this for a selected hit and keep the
  message for every status except `Ok` and `More`. That is a change in Bukko after its pin moves.
- **Cost of a block hit.** A native block hit builds the page's layer again. Good for the selected
  hit, too slow for each of 1024 hits. A batch call or a kept run table can come when a consumer
  needs it. Page hits do not have this cost.
- A gutter is not cut inside a right-to-left line or between two tiers of vertical text that PDFKit
  reports as one line. Slanted text gets its upright bounding box.
- Supplied text without word boxes stays `No_Boxes`; supplied hits mark whole words.
- `locate_text` still returns one box across a gutter, and one for each word of supplied vertical
  text.
- `page_images` decks and the crop adapter of `pdf_embed` leave the slot nil. Deck words have
  boxes already, and the crop adapter serves no text on purpose.

Gekko gaps: none. Drawing the outline exists in the consumer. Duplicated between Emaki and Bukko:
Bukko's `find_scan` and `odin/page/search.odin` both search a layer.

## 10. Files

Add: `odin/page/text_place.odin`, `odin/page/text_place_test.odin`,
`odin/page/proofs/TextPlace.lean`, `odin/pdf_source/text_range.odin`,
`odin/pdf_source/text_range_test.odin`, `odin/pdf_source/fixture/range.odin`,
`tests/pdf_hit_outline/check.py`.
Change: `odin/page/model.odin`, `odin/pdf_source/source.odin`, `odin/pdf_source/text.odin`,
`tests/pdf_embed/consumer/main.odin`, `mise.toml`, `ODIN-PACKAGES.md`, `odin/page/design.md`,
`odin/pdf_source/design.md`.

## 11. Instructions

After each step run the `prebuild` type check. Build only in steps 7 to 9, `-o:none`, at most two
builds at once.

1. **`odin/page/model.odin`.** Add `text_boxes` as the last field of `Page_Source_Table` with a
   comment that nil means Unsupported, and `page_source_text_boxes` after `page_source_render`. It
   answers a nil table or nil slot itself, then a cancelled token, else it calls the slot. If the
   slot returns a resource error it returns `0, .Unsupported, res`.
2. **`tests/pdf_embed/consumer/main.odin`**, `table`: the only literal in this repository without
   field names. Append `, nil`.
3. **`odin/page/text_place.odin`.** The types and procedures of section 5. `text_ink_range` checks
   `start <= end <= len(text)`, UTF-8, then both ends with `is_char_boundary`, and compares as
   `uint` before any cast to `int`. `ink_take` skips white space on both sides and compares
   runes. `ink_cut` compares ordinals only, no subtraction. In `layer_text_boxes` the page text
   is all blocks in order; a missing id is Text_Differs; no ink in the text is No_Text. Read
   `cancel` once for each block in both walks.
4. **`odin/pdf_source/text.odin`.** Move the part of `text_layer_lease` from `split_lines` to
   `build_paras` into
   ```odin
   Layer_Parts :: struct {words: [dynamic]Word_Rec, runs: [dynamic]Run, paras: [dynamic]Para}
   layer_parts :: proc(pg: ^PDFPage, info: Page_Info, d: Decoded, units: []u16,
   	cancel: ^page.Cancel_Token, a: runtime.Allocator) -> (parts: Layer_Parts, cancelled: bool, res: page.Resource_Error)
   layer_parts_destroy :: proc(p: ^Layer_Parts)
   ```
   Build in a local, free it on every failure, return it once. Read `cancel` before each line. No
   lines gives empty parts, and the lease then stays absent as now. Keep the order of
   allocations. `text_layer_lease` passes nil.
5. **`odin/pdf_source/text_range.odin`** (`#+private`, `#+build darwin`).
   - `column_gap(prev, next: Bounds) -> bool`: `same_row(prev, next) && next.x0 - prev.x1 >
     max(bounds_height(prev), bounds_height(next))`. Leave `run_split` alone.
   - `Marker :: struct {pg, info, d, units: int, out, count, cancel, status}`, with the page, the
     decoded text and `out` borrowed for the call (`// lifetime:` comment).
   - `marker_put(m, r: Rect) -> bool`: `fragment_norm`; false from it skips the box; a full `out`
     sets `More` and stops; else store.
   - `marker_select(m, lo, hi) -> ^PDFSelection`: the only place that asks PDFKit. It runs the test
     hook, reads `cancel` (sets `Cancelled`), maps both bytes with `boundary_of_byte`, checks the
     unit range by subtraction and calls `kit_page_selection_range`.
   - `mark_interval(m, lo, hi) -> bool`: step 4 of section 6, with its own autorelease pool. Clip
     line ranges as `span_words` does; if a clipped end is no scalar boundary, use the line's
     bounds uncut.
   - `range_boxes(st, index, place, out, cancel, a) -> (int, page.Boxes_Status, page.Resource_Error)`:
     refusals in the order of section 5, supplied path under `text_mu`, native path under `kit_mu`
     with a second look at `cancel` after the lock. Use one iterator over the parts (page text, or
     the run chain) for both walks. A `Cancelled` marker returns `0`.
6. **`odin/pdf_source/source.odin`.** Add `cb_text_boxes` and the slot in `open_bytes`; add
   `range_step: proc()` to `Hooks`; name the new call in the package comment.
7. **`fixture/range.odin`, then the tests** of section 8. The fixture holds `GUTTER_CONTENT` and one
   procedure that builds a page with a Type0 font from a content string, an encoding name
   (`Identity-H` or `Identity-V`, with `/DW2 [880 -1000]`) and the `bfchar` lines. First build
   the tests with a `range_boxes` that returns `Unsupported` and keep the failing log. Write the
   AFM sums as comments beside the numbers. In the lock test wait for an event, not for a time.
8. **`TextPlace.lean`**: the five theorems. Run `raven lean prove`.
9. **`tests/pdf_hit_outline/check.py`.** Follow `tests/emaki_rest_panes/check.py`: modes from
   `check_modes`, workers `min(2, check_jobs.workers())`, memory check and fixed random seed. Build
   the tests of `odin/page` and `odin/pdf_source` once for each mode, run each binary whole, and
   require by name that the 6 and 10 tests above exist. Then run the six mutations, each in a
   private copy of `odin` with `vendor` linked, only its package built and only its test run. The
   edit anchor must occur once, the test must pass unmutated and fail by an assertion, not by a
   crash or a compile error. Print one line for each and a final `PDF_HIT_OUTLINE_OK 6`.
10. **`mise.toml`**: the task of section 8 at the end of the file, and its name in `[tasks.test]`.
11. **Documents.** `ODIN-PACKAGES.md`, after "Mounted PDF panel": one paragraph with the two texts,
    the white space rule and the nil slot. `odin/page/design.md`: the new row of the source table.
    `odin/pdf_source/design.md`: seven slots, the last optional, and a link to this file.
12. Run `verify:pdf-hit-outline`, `verify:packages`, `verify:safety`, `test:pdf-source` and
    `test:page`. Run `verify:pdf-embed` because of step 2. Report each exit status and log path.
