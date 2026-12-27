# Emaki workspace on macOS

The example opens one native Gekko window with five editor panes and a stacked
Reader and Catalog column. From the Emaki checkout, build and run it with

```sh
mise run build:port-raven
d=$(mktemp -d "$(.raven/raven home)/workspace-example.XXXXXXXX")
mise exec -- odin run odin/workspace_host/consumer -collection:emaki=odin -vet -out:"$d/workspace" -- --focus Rich
```

Pass an optional UTF-8 source file of at most 16 MiB to populate Code.
The example edits in memory. Closing the window discards changes.
Draw and Diagram keep separate histories, and their sample content is not an
undo step. A gesture ends when its pane loses focus, scrolls away, is resized
or closes. A pane with less than 120 points of canvas hides its tool band;
the keys still work.

| Pane | Interaction |
| --- | --- |
| Code | Press i to insert text and Escape to return to Vim normal mode. |
| Document | Drag to select text and scroll with the wheel. Command-J labels the visible words; type a label to move the caret, or press Escape. Command-C copies the selection. The Lasso button turns drags into strokes; Command-C copies the pick and Escape clears it. |
| Rich | Type text and use Command-Z to undo an edit. |
| Draw | Pick Select, Pen, Rect, Ellipse, Line, Arrow, a colour, width, Undo, Redo or zoom in the tool band. 0 selects and 1 draws with the pen. Command-Z and Shift-Command-Z undo and redo, Escape cancels, and Space with drag pans. |
| Diagram | The tool band inserts catalog shapes and connectors, flips, undoes and zooms. Drag to move, resize or rotate, double click to edit a label and press Return. Keys: 1 to 4 select a tool, [ and ] change the shape, H and V flip, Delete removes, - = 0 and F zoom or fit, Command-Z and Shift-Command-Z undo and redo, Escape cancels. Space with drag pans and the wheel zooms. |
| Reader | Command-6 focuses the reader. Scroll or use Up and Down to navigate. Choose Browse, Text or Lasso (B, T or L). Command-C copies selected text and Escape clears the selection. |
| Catalog | Command-7 focuses the thumbnails. Click a page or use arrows and Enter. |
| Stream | The last pane of the interactive window. Type in the lower half, Command-Return sends, and the wheel scrolls the half under the pointer. A local echo streams the reply after 300 ms. |

The example embeds a five-page PDF. Reader and Catalog borrow the same source
and bitmap cache until the last render retires. Document and Rich use the
same open document through an exact-name grant for `demo.pdf`. Each physical
frame slot retains its embedded textures until GPU completion. The Document
sample shows a cropped first page and an embedded range. Click the arrows
above the range to move between pages 2 and 3. Moving off the button
before release cancels the change. Scrolling preserves the selection.
Invalid crops and fenced references stay literal. Both editors mark missing
pages with a tinted block. When opening the sample fails,
interactive startup retains the five editors. The smoke and offscreen drivers
keep their original five-pane routes and exercise the PDF column separately
with `--focus Reader`. The PDF offscreen run checks text and checkerboard pixels
at both display scales. Set `WORKSPACE_PDF_EVIDENCE` to a private directory
under the Raven build directory to retain the raw BGRA frames.

In Code, press Command-Shift-F or enter `:format` in Vim mode to format
the entire buffer. The Ex command takes no arguments. The host
uses the filename to select Rust, TypeScript, JSON, Markdown or plain text.
Command-Z restores the previous text and selection. Formatting an unchanged
buffer creates no undo entry. Invalid JSON leaves the document untouched
and shows a zero-based UTF-8 byte offset in the header when space permits.

Code and Rich share Control-A/E for line boundaries, Control-B/F and
Control-P/N for movement, Control-H/D for character deletion and Control-W
for backward word deletion. Control-K and Control-U delete from the caret
towards the end or start of the line. In Code these bindings apply while
typing is enabled. Vim normal mode keeps its own bindings.

The host maps Command-1 through Command-9 to the pane order.
The handler rejects repeats and suppresses focus changes during active
Rich composition. The focused Rich pane attaches its native text session
after the host publishes matching layout and window metrics. A focus loss
or resize invalidates queries immediately, including during key delivery.

## Inline video

`--video PATH` adds one movie block after the first line of the Rich pane.
Build the consumer as above, then run it with an absolute path to your own file.

```sh
"$d/workspace" --video /absolute/clip.mov --focus Rich notes.rs
```

Click the triangle below the picture to play or pause. Click the bar to seek.
The picture area shows a plain matte until the first play or seek. Command-Z
removes the block and Command-Shift-Z restores it. Add `--offscreen` to play,
seek and exit without a window.

The path must name a local regular file ending in `.mov` or `.mp4`. A symlink
is refused as the final component and allowed in parent directories. A usage
error exits with status 2 and an unreadable file exits with status 1.
`--video` cannot be combined with `--smoke`, or with offscreen Reader or
Catalog focus.

Limitations

* Only H.264 video that AVFoundation decodes from a local MOV or MP4 works.
  There is no audio.
* The file and its volume must stay unchanged while the workspace is open.
* The pane border clips 2 points from each side of the block. A click in that
  strip does nothing, so the bar stops just short of the exact end.
* The movie is hidden while the strip animates or other content covers it.
  A window too large for the 64 MiB scratch capture shows the matte.
* A video frame that cannot be submitted abandons that window frame. A paused
  movie then shows the matte until the next seek or other change to the pane.
* A decode failure in an interactive window prints one diagnostic and keeps
  the block. It is not retried.

`mise run verify:workspace-video` generates its own color frame clip. It does
not cover an activated window, physical input, allocation failure injection,
two video frames held in flight at once, renderer replacement, rotated movies
or MP4 playback. The replay checks the shape of each trace itself and does not
use generated decoders.

## Integration dependencies

The [design review](design-review.md) records the historical Gekko pin
`3172f6a`. The workspace now uses `674b69d` through Emaki's submodule.
Update the checkout with `git submodule update --init --recursive`.

* The text client installs its own responder methods. Ordinary pointer
  callbacks omit the button number, pressed-button mask and magnification.
  [Gekko's responder adapter](../../vendor/gekko/window/responder_input.odin)
  reads these synchronously. [Emaki](pointer_native.odin) decides when
  loss of the primary button ends a capture. The adapter never redispatches
  an event that already entered through the text client.
* A submitted frame can outlive its draw callback. Gekko attaches the
  completion handler on commit. The strip tracks each slot incarnation
  through completion or discard. The workspace releases the pane only
  after the last lease, text session and input callback have retired.
* [Strip cancellation](../strip_window/host.odin) records which capture
  returned from the outer dispatch. A missing callback alone cannot
  authorize cleanup. The host compares the prepared and returned receipts
  before clearing the drag. [StripReturn.lean](proofs/StripReturn.lean)
  extends the original proof without changing the reviewed contract.
* Document depends on [published composition](document_composition.md)
  so the text, selection and hit positions use one measured layout.

## Verification

* `mise run test:workspace-host` checks Lean proofs, Quint scenarios and
  Odin tests. In both build modes the native Document fixture sends a mouse
  press through the installed selector. It checks missing and wrong replies,
  resize during dispatch, a withheld cancellation and scrolling the pane
  offscreen. Each run must release all panes and finish every submitted frame.
  The offscreen consumer uses fresh workspaces at widths of
  520 and 980 points at both 1× and 2×. It checks the focused pane against
  independently calculated bounds, samples header and border pixels, and
  inspects syntax colors, Vim status, article text, Rich text, sketch ink
  and the first flowchart connector. It compares the affected pixels after
  insertion, selection, scrolling, drawing and zoom. Intermediate animation
  frames complete on the GPU without a CPU pixel readback.
* `mise run manual:workspace-host` opens and closes the actual window.
  Its driver exercises AppKit key equivalents and the strip input handlers.
  It sends Japanese marked text through native text selectors, tests cancellation,
  replacement, commit, undo and malformed UTF-16, and checks that six queries
  reject stale state during focus loss and resize inside key delivery.
  With marked text active, the driver also shrinks the drawable by one pixel
  and restores automatic sizing without changing the logical bounds. Before
  each replacement frame, the old hit point and all six text queries must be
  invalid. The same point and marked text must recover after GPU completion.
  It checks the resulting editor text, selection, undo, shape selection and drawing,
  diagram navigation, GPU completions and pane destruction.
  The driver moves Diagram away from its fitted view before pressing F
  with Draw focused. It checks the native key count, zero Diagram dispatches
  and unchanged cameras through the next completed frame.

The replay executable drives the same decision.apply function as the
host. It compares the state before each input, the new state and the
effects for all named traces and 100 seeded random traces. Negative
controls first replay an unmodified trace and then check that altering
each of these three observations fails at the expected step. They also
reject early, missing, misdirected and repeated release decisions.
[Retirement tests](retirement_test.odin) independently watch the allocation
holding the committed text and the pane box during IME and frame overlap.

The design describes the full migration target. The checks above do not
establish that AppKit emits the right observation in every interleaving.
Physical keyboard input and the system IME candidate window still need manual verification.

The decision controls compile isolated copies with one change apiece.
They allow a key to reach an unfocused pane, allow an offscreen draw,
or allow destruction with an outstanding GPU lease. Each copy must
fail only the corresponding assertion. The unchanged source must pass
both before and after those runs.
