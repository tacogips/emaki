# Stream composer design for independent review

## Contract and package boundary

The observable unit is one owner-thread transition. At every public boundary the history is an
append-only sequence with distinct dense IDs, the stream's internal composer is empty with selection
(0,0), and exactly one editor supplies the draft. A successful submission adds exactly one finished User
entry with the pre-transition bytes, installs a fresh empty editor of the same kind and publishes one
Submitted(id, text). Observers can already read the new state. Submit failure preserves the old logical state,
including undo, selection, scroll, input binding, history projection and outstanding events. A later
paint failure cannot turn success into a retryable submission.

The reference is all of 6937479:crates/emaki-gpui/src/kit/stream_composer.rs plus code_editor.rs key_down
and rich_editor/view.rs key_down. Both emit Submitted on platform modifier plus enter, even with
additional modifiers. Only zero byte length is empty. History starts at ID 0, assistants share that
sequence, and focus delegates to the selected editor. Rust history() clones and history_view() identifies
the live view. Keep those two use cases distinct. The two Rust tests supply mandatory independent
examples below. The explicit IME guard, error returns, bounded history projection and lifetime rules
below specify native behavior where the Rust wrapper relies on GPUI.

All new sources, consumer, proofs, reports, checker, replay and tests live under odin/stream_composer.
Proposed procedure names below without a package qualifier are new. Use one Darwin library at that root,
with private state and helpers, plus an importable decisions/ package containing only fixed-width pure
policies shared by the library, proofs' vector tests and replay. This isolates arithmetic and transition
decisions from Gekko and AppKit. Replay the integrated owner too. example/ is a separate main importing
through emaki:stream_composer. Keep test-only Odin behind #+test. No new pins, generated source edits,
workflow changes, direct Metal imports, shaders, editor forks, video-region changes or dependency
additions. No upstream hook is required for the first-pass rendering contract below. Review any expansion
before implementation.

## Public surface and ownership

Proposed API in Odin notation. A is runtime.Allocator. Composer owns its opaque state pointer,
which only this package may dereference. A zero Error is success. Optional providers are borrowed.
The host installs install_client as window.Config.installer with key_mode = .Text_Client.

```odin
Composer :: struct { state: rawptr }
Pane :: enum u8 { Editor, History }
Mode :: enum u8 { Code, Rich }
Error :: enum u8 { None, Busy, Closed, Invalid, Unsupported, Overflow, Allocation, Native, Layout, Paint, Clipboard }
Event :: struct { id: u64, text: string }
Event_Sink :: #type proc(user: rawptr, submitted: Event)
Custom_Draw :: #type proc(user: rawptr, enc: ^gpu.Encoder, req: ^rich_paint.Media_Request, value: element_host.Result) -> bool
Options :: struct {
    mode: Mode, code: editor.Config, code_wrap: bool, family: string, style: rich_editor.Style,
    initial: string, store: ^rich.Rich_Store, clipboard: rich_editor.Clipboard,
    media: rich_paint.Media_Provider, registry: ^element_host.Registry,
    custom: Custom_Draw, user: rawptr, sink: Event_Sink,
    release_frame: proc(user: rawptr, sequence: u32, executed: bool),
}
Result :: struct { handled, changed, redraw, submitted: bool, id: u64, err: Error }
Position :: struct { id, offset: u64 }
Row :: struct { entry: stream.Entry_View, base, ordinal: u64, lf: bool, selection: document.Selection }
History_View :: struct {
    rows: []Row, viewport: gpu.Rect, generation: u64, anchor: Position,
    residual, scroll_x, max_x: f64, following, selected: bool, first, last: Position,
}
Draft :: struct {
    text: string, selection: document.Selection, marked: bool, pane: Pane, focused: bool,
    scroll_y: f32, undo, redo, spans, blocks, elements: int,
}
Delivery :: enum u8 { Insert, Mark, Unmark, Cancel }
init :: proc(out: ^Composer, options: Options, allocator, map_allocator: A) -> Error
destroy :: proc(c: ^Composer) -> Error
install_client :: proc(cls: NS.Class) -> bool
attach :: proc(c: ^Composer, w: ^window.Window, native: window.Native, renderer: ^gpu.Renderer) -> Error
configure :: proc(c: ^Composer, bounds, ancestor_clip: gpu.Rect, metrics: window.Metrics, active: bool) -> Result
focus :: proc(c: ^Composer, pane: Pane) -> Result
pointer :: proc(c: ^Composer, e: window.Pointer) -> Result
scroll :: proc(c: ^Composer, e: window.Scroll) -> Result
key :: proc(c: ^Composer, name: string, mods: window.Modifiers) -> Result
deliver :: proc(c: ^Composer, op: Delivery, payload: string, selected, repl: ime.Range) -> Result
run_window :: proc(c: ^Composer, config: window.Config) -> window.Result
rich_event :: proc(c: ^Composer, e: rich_editor.Event) -> Result
draw :: proc(c: ^Composer, frame: window.Frame) -> (accept: bool, err: Error)
service :: proc(c: ^Composer) -> Error
detach :: proc(c: ^Composer) -> Error
draft :: proc(c: ^Composer) -> (Draft, Error)
history_view :: proc(c: ^Composer) -> (History_View, Error)
history_count :: proc(c: ^Composer) -> (uint, Error)
history_at :: proc(c: ^Composer, i: uint) -> (stream.Entry_View, bool, Error)
history_by_id :: proc(c: ^Composer, id: u64) -> (stream.Entry_View, bool, Error)
next_id :: proc(c: ^Composer) -> (u64, Error)
snapshot :: proc(c: ^Composer, dst: ^stream.Stream, allocator: A) -> Error
start_stream :: proc(c: ^Composer) -> (u64, Error)
append_stream :: proc(c: ^Composer, id: u64, chunk: string) -> (bool, Error)
finish_stream :: proc(c: ^Composer, id: u64) -> (bool, Error)
clone_event :: proc(e: Event, allocator: A) -> (Event, Error)
destroy_event :: proc(e: ^Event, allocator: A)
```

Row.entry.content is local segment text. first and last preserve anchor/head direction. Empty rows
slice means no visible anchor. Only a successful clone is destroyed with its matching allocator.
A deferred frame follows window.defer_frame and the hook's success path. False rejects the buffer.

* init(out, options, allocator, map_allocator) takes a zero Composer handle, allocates a stable private
  owner, initializes stream.stream_init, the row index, empty projection and one stable editor bundle. On
  any error unwind initialized parts in reverse and leave out zero. No shallow copies. Options select
  Code(editor.Config) or Rich(rich_editor.Style), optional initial UTF-8 and matching rich store,
  clipboard, media/custom providers, event sink and font settings. Default empty, editor.config_default()
  or a validated rich style. Honor language, line numbers, read-only, Vim, font, line height and palette.
  Use the native code editor's unwrapped rows. Rust's code wrap option has no editor.Config equivalent,
  so explicitly reject requested code soft wrap as Unsupported instead of silently accepting it. Rich
  wrap uses Style.wrap. Deep-own reset configuration including palette and font strings. Initial
  text/store are call borrows copied by the editor. Never seed a reset from the initial content.
* configure(bounds, ancestor_clip, metrics, active), focus, pointer, scroll, key, text/IME delivery,
  rich_event, draft, attach, draw, service and detach operate on that handle. Offer run_window as a
  convenience over the same public host adapter. Separate initialization from renderer attachment so
  input transitions can run without a drawable. Return explicit handled, changed, redraw, submitted and
  error outcomes. Distinguish inactive/no-op, Busy, Closed, invalid, overflow, allocation, native, layout
  and paint failures. Never use ID zero as absence. deliver shares native drivers and gates,
  using ime.MISSING for omitted ranges. Route rich_event through the same key/submit, focus,
  clipboard and synchronization rules. Reject raw composition or lifecycle bypasses. Public
  Result.submitted means committed, never merely the internal rich intent. run_window installs
  hooks for a detached live handle, leaves destruction to its caller.
* draft returns the current editor text, directed byte selection and mark status via
  editor.engine_text/engine_selection/engine_composition or rich_editor.state(panel).content including
  preview. Expose rich counts, history state, focus and scroll for inspection. history_count, history_at,
  history_by_id, next_id delegate to stream_count, stream_entry_at, stream_entry_by_id, stream_next_id.
  history_view exposes the current projected document_view rows, entry metadata, source offsets,
  viewport, anchor, selection and generation via read-only queries. No writable owner escapes.
  snapshot(dst, allocator) calls stream.stream_snapshot into a distinct zero stream.Stream, caller uses
  stream_destroy, even after owner disposal. Full materialization via document_view.set_source on that
  snapshot is an explicit cold operation.
* All returned strings, slices, range views and row data are read-only until the next mutation, layout
  replacement or destruction, whichever comes first. Permit call inputs to alias those borrows. Validate
  and stage dependent bytes before invalidation, especially edits sourced from the same editor, aliasing
  chunks and clipboard strings. No temp-allocator data survives a call. Store and use each owner's
  original allocator for cleanup. Allocators and callback contexts outlive the owner and any retained GPU
  use. Use a reliable separate heightmap allocator for editor and document_view. Audit trapping
  dependencies separately, including unchecked bridge queue allocations, native objects and temporary
  storage. Use reliable allocation there and inject errors at all recoverable boundaries. No blanket
  recovery claim for process OOM.
* start_stream returns (id, error), append_stream(id, chunk) and finish_stream(id) return (applied,
  error). Multiplex arbitrary interleavings on the owner thread. External producers post owned chunks to
  their host's main loop with the target handle incarnation and ID, discard stale posts on detach/close.
  No workers required. ID scope is one instance. No shared draft, focus, mutable callback target or
  sequence.
* One submitted sink fixed at init. Pass an immutable call-borrowed event backed by a separately staged
  exact byte copy. Free after callback even if no listener. Provide clone_event and destroy_event with
  caller allocator for retention. No acknowledgement, replay or retry on observer failure. The
  synchronous dispatch result carries the same ID as a receipt. During notification allow read queries
  and independent snapshots, reject same-owner mutation, nested input, draw, detach and destroy with
  Busy. During staging, native delivery, allocator/provider calls and teardown reject public reentry
  including reads of unfinished state. Only scoped internal native selector callbacks are allowed while
  interpreting a key. Do not unwind across callbacks. No callbacks after teardown.
* Lifecycle is zero → live detached ↔ live attached → closing → zero. destroy is idempotent on zero,
  refuses active calls/attachments or outstanding retirement. close stops admission, cancels captures,
  quiesces native dispatch, drains then detaches. A detach that leaves a live owner must preserve its
  draft. Track initialized parts explicitly. Release editor views before their scene/engine, bridges
  before panels, sessions after unbinding, projection/cache before storage and stream_destroy exactly
  once. Invalidate external routing before freeing the handle.

## Commit protocol

Use checked monotone u64 owner, binding, content and frame identities where needed. Check a counter only
on operations which advance it. Never wrap, recycle a live identity or derive identity solely from an
editor revision which restarts at reset. Store offsets as byte counts on 64-bit Odin. Check sums by
subtraction, lengths and capacity products against max(int), table limits against max(int)/element size,
and narrowing before conversion. Reject malformed UTF-8, invalid scalar boundaries and nonfinite
dimensions before use. No trimming, Unicode normalization, newline conversion, C-string truncation or
implicit terminator. Stream.next_id at max(u64) refuses issuance including start. Test the decision at
max−1 and max separately from reachable dense storage limits.

1. Resolve one focused submit intent outside any pinned IME dispatch. Require a live consistent binding
   and no mark, preview, pending delivery or repair. Consume a blocked shortcut without changing
   composition. Empty is a handled no-op even at exhaustion. Read exact draft bytes once. Check epochs,
   next ID, projected sizes and resource limits.
2. Allocate event bytes and stage index changes and the next visible history projection using a predicted
   Entry_View(next_id, User, bytes, false). Build an independent empty editor bundle at its final
   address. Initialize engine and sync/session or Panel with empty store and Bridge. Seed viewport,
   intended pane focus and native projection. Rich sets Viewport.focused through configure. Code
   defers scene focus as below. If attached, initialize the replacement Code scene/view against the
   existing renderer. Stage all fallible reset work and retirement space before touching the live stream. On
   failure destroy only staged resources. Keep the previous bundle alive if an encoded frame refers to
   it.
3. If bound, verify ime.bound_session(view) is the old session. Outside callbacks that pin the session,
   ime.detach then ime.attach the prepared session under the mutation guard. Busy means leave old binding
   intact. If attach fails restore old immediately. This swap is reversible until stream commit. Gekko
   attach only checks the installed slot and initialized unbound session then writes the slot/backlink.
   Restoring on the same still-installed empty slot requires no allocation. Assert these preconditions,
   prohibit run-loop turns or callbacks in this interval, fail closed on violated native invariants. Do
   not reproject or bind fallibly after commit.
4. Call stream.stream_submit_text exactly once with staged bytes. It first replaces the stream composer,
   then stream_submit_composer prepares an entry and moves the buffer. On error or unexpected !ok, if
   stream_composer is nonempty call stream_edit_composer with [0,len), empty insertion and
   selection_cursor(0). In stream.odin new_len zero skips allocation and frees the buffer. This restores
   the invariant even with a permanently failing allocator. No history or ID changed. Reverse the session
   swap, drop staged data, preserve the old editor and return failure. Never clone the transcript,
   resubmit the residual draft or write Stream internals.
5. Success is the linearization point. ID must equal the predicted ID. With no further fallible work
   publish staged index, anchor, projection and new bundle by pointer swaps, bump checked epochs, end the
   drag and mark damage. Preserve intended focus, providers and history selection. Fresh state means zero
   scroll, cursor at zero, no mark, pending style, spans, block formats, elements, preview, undo or redo.
   Undo after send cannot resurrect the sent draft. Normal undo/redo stays in the active editor.
   Invalidate candidate coordinates and request display after publication. Deliver exactly one event
   after state publication, independent of asynchronous presentation. Release old owners when safe.
   Errors during later display, retirement or input resync are separate faults.
6. Assistant start stages one empty streaming Assistant at the predicted ID, then calls
   stream_start_stream. For append validate UTF-8 even for stale IDs to preserve stream error semantics,
   look up stream_entry_by_id and require streaming Assistant. Empty live append reports applied with no
   damage. For finish apply the same live gate because stream_finish_by_id also matches users and
   repeated finishes. Unknown, user and finished targets cause no change, no allocation or event. Stage
   row deltas, visible changes and epoch checks before stream_append_by_id or stream_finish_by_id.
   Publish only on success. Stream append supports self-alias across buffer growth. Read all old slices
   for staging before calling it and never dereference them afterwards. No assistant transition touches
   the editor.

## Live history and bounds

document_view.refresh_stream rebuilds a joined generation. Keep stream.Stream as sole transcript owner.
Maintain a dense ID-indexed directory of per-entry row-start byte offsets and a Fenwick tree of row
counts. Start each entry at offset zero. Append valid scalar-aligned chunks using this same cold and
incremental rule, retaining the final segment start and its last byte across calls.

1. Process LF first regardless of length. Close [start, LF), tag it lf, start the next row just
   after LF, even at EOF. Only an lf row ending in CR suppresses its final CR in display_map_init.
   LF remains a source byte for selection and Copy. A bare CR counts toward the byte cap.
2. For any other scalar with byte width k, if current length > 256−k insert a continuation start
   immediately before it. Then consume it. Never flush a full segment just because a chunk ended.
   Thus 256 ASCII bytes + LF and 255 ASCII bytes + CR + LF each give starts [0,257] and two rows,
   even if LF arrives separately. The second displays 255 ASCII bytes. A following non-LF instead
   starts at 256. Continuations contribute no separator. Invalidate the old tail's lf/display metadata
   even if its byte range is unchanged. Test every legal chunk split and a scalar crossing the cap.

Use fixed 20-point pitch and a pinned 12-point role/status strip at the pane left. History wheel
uses unchanged window.Scroll deltas. Multiply by 1 for precise and 20 for line ticks. Subtract dx
from scroll_x and dy from vertical position after scaling. With Shift and zero dx move dy to dx and
zero dy. Reject nonfinite input or arithmetic. Preserve fractions. Clamp x to [0,max_x], with max_x
the positive excess of the widest projected text.line_metrics(line).advance over the text box width (zero for no
rows or empty box). Measure bounded lines with text.line_init on CPU even detached, with the same
font and tab map, independent of GPU upload. Recompute and reclamp on projection or width changes.
Use text box left minus scroll_x for text.Draw.baseline.x and selection/caret origin, inverse
translation for hit_test. Intersect with text box, ancestor clip and row. Never pan the strip or
accept text Down there. Publish both x values in history_view with the projection.

Reserve directory, tree and start arrays geometrically. For a new one-based tree position i seed its node
with prefix(i−1) minus prefix(i−lowbit(i)) plus new rows. For an append precheck every affected ancestor
then add only the delta. Store staged starts separately or in unused capacity and publish lengths only on
commit. Capacity growth may move private arrays, never published borrows. Check total rows, transcript
bytes including inter-entry LF, per-entry size, tree strides and addressable allocation bounds. Bound the
total row count by max(i64)/20 so even a checked integer point extent fits. Use integer row ranks plus
bounded fractional point residuals, never f32 total document height. Invert prefixes by binary lifting.
Bottom follows initially. Scroll up locks (entry ID, row-start byte, within-row offset in [0,20), split into whole points and a fraction). After growth
above or within it resolve that exact row by prefix plus local ordinal. Resize clamps to [0,max(0,total
height−viewport)] using quotient/remainder arithmetic. Reaching bottom resumes following. Empty and
suspended panes keep a well-defined anchor. Directed selection stores (id, byte) endpoints with left
affinity at append. Copy on explicit request joins crossed entries with one LF and checks size.

Project only intersecting rows plus one overscan each side, at most ceil(height/20)+3, with a supported
ceiling of 512 projected rows. Reject larger configurations explicitly. For each projected segment use a
stable document_view.View initialized with init, set_source on a one-element []stream.Entry_View carrying
the real ID, role, streaming flag and segment bytes. Keep original byte base and row ordinal alongside.
Use entry_at, line_range, text and set_selection for actual drawing, hit and local selection. Represent
empty history by zero rows. Stage replacements off to the side, reuse unaffected rows by identity, byte
range, content and streaming flag, destroy displaced views after borrows end. Construct an affected
visible segment from old tail and chunk slices into bounded scratch, never concatenate the whole entry. A
hypothetical tree read adds pending deltas to prefix queries or affected nodes without copying the tree.
Offscreen unchanged projections only update ranks/anchor. Resize, wheel and selection changes stage
before publishing as well. Compute exact scalar-aligned local selections and build the future Row
slice first. Validate all views live and bound. For every reused view needing a change require
document_view.generation(v) < max(u64) before any in-place write. Fail the entire operation otherwise.
Initialize new views privately. Only after all fallible work including any stream commit, with no
callbacks or concurrent mutation, run document_view.set_selection for the prechecked changed rows
and swap the slice. Its only failure paths (unbound or generation exhausted) are excluded. Verify
with exhaustion on the last changed row and unchanged earlier generations.

Use metalview.display_map_init for tabs and hard breaks, omit terminal CR only before actual LF. Shape
using gekko/text.line_init, hit_test and caret_at with source_of_display/display_of_source. Clip by row
and pane. Break ties consistently at continuation edges. Map drags across entries through real IDs and
byte offsets. Store no pointers into stream buffers in the cache. Retain only visible/overscan lines,
bitmaps or sprites keyed by exact display bytes, style and target scale, plus pinned frame resources.
Recompute the display key if a newly appended LF changes the preceding CR treatment. Use a checked sprite
budget (128 MiB for history), release transient bitmaps after upload. CPU shaping failure rejects
projection staging before publication. A later upload failure leaves damage pending and never
invalidates the committed CPU text. Reject hits against a superseded viewport.

With N entries, R row starts, V projected rows and B incoming bytes, target amortized O(B + log(N+1) +
V×256) CPU for a chunk, including the bounded projection. Seek once and walk adjacent rows. Keep local
ordinal in the anchor. Geometric table/buffer growth has occasional linear relocation, amortized over
additions. Storage O(transcript bytes + N + R + bounded projection/caches). No scan of all active IDs,
offscreen content shaping, full snapshots, equality checks or transcript concatenation on the hot path.
Editor layout costs depend separately on draft size. Reuse current editor layout on history-only damage.

## Geometry, input and native ownership

Use window.run(config, hooks, user) on the main thread with the real AppKit backend. window.run_session
requires an explicit backend. The embedding host can use the same installer and forward window.Hooks
init, resize, pointer, scroll, focus, draw and close. Borrow window.Native and renderer only from init
through close. Bind one text client per view. No nested run, process-global active editor or second
window for history. The example selects code or rich per instance and includes local controls for
starting two assistants and interleaving chunks and finishes while editing.

Use top-left logical window points. Validate window metrics, finite endpoints and f32 representability,
nonnegative extents and positive scale. Intersect host allocation with target, snap its edges once to
drawable pixels using actual pixel_w/width and pixel_h/height, clamp before integer conversion. For
height H set split = top + H/2 by integer floor. Half-open top owns [top,split), bottom [split,bottom).
Same horizontal edges. Convert shared edges back to points and intersect each with the ancestor clip
independently. Never redistribute clipped space. Preserve the shared pixel boundary when converting
scissors, round inward at the seam if precision would bleed. At H=1 only input has area. Zero clip,
minimized target or collapsed gutter suspends affected content, hits, caret and IME geometry.
For either editor suspend the entire input pane when enabled gutter consumes the width (≤40 pt)
or the remaining text clip has no drawable area. Gate before Code prepare/encode even though
metalview can render a gutter alone. Configure Rich unfocused and skip layout/encode. Clear once
when only history paints. Restore intended focus on expansion. Test widths 39, 40 and 41. A drawable
sibling can still paint. Defer wholly suspended frames. On each resize and draw compare complete metrics
including revision and actual target size, invalidate stale geometry, cancel incompatible captures and
resample before pointer/IME queries. No stale layout fallback.

Route Down only inside the effective clip, record pane and fixed selection anchor, route Drag/Up to that
capture across the divider with coordinates clamped to its text area. Cancel capture on blur, reset,
invalidation or close. Wheel follows the hovered pane independently of focus, converts precise points
versus line ticks once, preserves fractional movement and clamps. History selection and Copy are
read-only. History focus gates all draft keys and text services. Restore editor focus on input click or
explicit request. Effective focus also requires active native window, first responder and usable text
area. End marked input via unmark before focus transfer, invalidate input coordinates and suppress stale
deliveries. If resolution fails keep the draft, gate input and repair from the editor before accepting
more. Never submit on blur.

* Code owns editor.Engine via engine_init and engine_destroy. Attach ui.window_init, window_allocate_id
  and metalview.init with dedicated scene, engine and borrowed renderer. metalview.prepare with full
  target logical/pixels and bottom bounds/viewport drives editor_scene.Adapter staging, commit/discard,
  measured hit and selection. Use activate/deactivate, ui.request_focus with
  editor_scene.adapter_deliver, pointer_down/move/up/cancel, wheel, movement, insert_text,
  delete_backward/forward, undo/redo, engine_handle_vim_key and engine_allows_text_input as appropriate.
  Use engine_on_blur. Keep intended Pane and effective focus in the owner. Code keys, Vim facts,
  draft inspection and text gates use those immediately, independent of adapter.focused. Before a
  committed scene use engine operations for non-geometric commands and defer geometry-dependent
  queries. On the first successful non-suspended prepare, activate, deliver ui.request_focus(scene,id)
  effects via editor_scene.adapter_deliver with the committed shaper if effectively focused, then
  reprepare for focus decoration before encode. Repeat on focus changes, deactivate on blur. Never
  request an uncommitted ID. Suspension keeps the intent pending. A later prepare failure leaves
  damage pending and cannot roll back a send. Use geometry_fresh,
  committed_content, row_band, shaper_hit and shaper_measure as in mac/geometry.odin for screen hit,
  candidate rect and marked range geometry.
* Rich owns rich_editor.Panel via init/destroy. Set Viewport.focused through configure with full
  metrics and bottom bounds and clip, layout before geometry and prepare. Use dispatch for Down,
  Drag, Up, Scroll, Key, Insert, Select, Toggle_Style, Align and Insert_Element. Honor request_focus
  by configuring focus before processing the click. Settle changed, input_changed, selection_changed,
  redraw, submitted and err once. Keep command history and preview in the panel. Reacquire state
  after dispatch. Layout and content borrows end at mutation, configure, relayout or destroy.

### Shared AppKit client

* install_client calls ime.install once on each fresh unregistered subclass. Add unique nonretaining
  ivars for a stable owner pointer and u64 attachment serial via ObjC.class_addIvar, following
  ime/appkit.odin slot lookup and alignment. Reject installation on any failure. Save typed original
  IMPs by class, including keyDown:, using AppKit ABI for NSRange, CGRect and BOOL. Override inherited
  selectors only on this subclass. On attach publish the association after session binding, clear
  pointer and serial before detach/free. On each trampoline check nonzero serial, live owner, matching
  view and attachment, and ime.bound_session(self) equal to the current tagged bundle's session.
  Never cast session.user for routing. Leave it as ^msync.Sync or ^rich_editor.Bridge respectively.
  Capture binding epoch for nested calls. During reversible swap suppress callbacks. Rollback keeps
  old epoch, success advances it. No class table contains an instance.
* Wrap acceptsFirstResponder to accept a live attached view in either pane, even during window
  activation. Keep the session attached across pane focus. Require active window and actual first
  responder for key/actions, plus effective Editor focus and healthy current projection for text
  delivery and all data queries. In detached headless tests configure.active substitutes for native
  activation/responder. Wrap selectedRange and markedRange (inactive return ime.MISSING as NSRange),
  hasMarkedText (false), attributedSubstringForProposedRange:actualRange: (nil),
  firstRectForCharacterRange:actualRange: (zero rect), characterIndexForPoint: (ime.NOT_FOUND).
  Write missing to nonnil actual pointers on refusal. Forward eligible queries to saved Gekko IMPs.
  Require fresh geometry additionally for rect/hit, including inside the Code and Rich Screen hooks.
  Keep validAttributesForMarkedText's constant empty array. History, inactive, unbound and stale
  clients see no draft data. Use native bounds origin, flipped Y and window/screen conversions both
  ways. Invalidate input coordinates on binding, mark, selection, scroll and geometry changes.
* Wrap performKeyEquivalent:, keyDown:, insertText:replacementRange:,
  setMarkedText:selectedRange:replacementRange:, unmarkText, cancelOperation: and doCommandBySelector:.
  Reject recursive keyDown. Interpret only through the saved Gekko keyDown once. Dispatch mutating
  selectors through the following drivers, never additionally through saved mutating IMPs.
* Code uses mac/sync.init and start with ime.Hooks for command, caret and hit,
  native_mark/insert/unmark/cancel/command, resync after external edits. Rich uses bridge_init, Screen,
  bridge_mark/insert/unmark/cancel/do_command and bridge_sync. Attach the selected session through
  ime.attach. Do not call both a bridge driver and the saved mutating IMP. Validate UTF-16 replacement
  and relative ranges before conversion, including missing sentinel, split surrogate, overflow and
  projected line base. Convert NSString via ime.ns_to_utf8 after readiness checks and free owned bytes
  with the same allocator on every exit. For Code LF payloads first require engine_allows_text_input.
  Before unmark changes the projection, resolve explicit mac/sync.doc_range_of_native against the live
  session table and projection base/length, otherwise use engine_composition's active byte range or
  ordered engine_selection. Check bounds, scalar endpoints and resulting length. Save offsets, unmark
  and stop on failure or changed document bytes. Apply one recorded editor.engine_apply_edit over the
  saved target with cursor after payload, then resync. Rich bridge_insert handles multiline directly.
  Propagate sync faults, refuse inconsistent input and repair from editor state. Detach before
  bridge_destroy or ime.session_destroy and sync.destroy.
* Mirror rich_editor/native.odin delivery_gate before conversion and before commands. Uninitialized,
  dead, unfocused or input_dead means .Not_Ready, nested delivery or busy panel means .Busy. Record
  refusal in initialized b.session.last and stop. For conversion errors set last to the exact ime.Error,
  settle one handled .Allocation or .Invalid result, never send empty replacement. Assign last from
  each bridge_mark/insert/unmark/cancel returned ime.Error including early refusal and multiline
  success (.None clears stale error). Merge panel Result separately, keeping any Native failure.
  Leave Bridge.notify nil and settle the returned Result exactly once. Set Bridge.clipboard from Options.
  A bridge payload allocation refusal also settles handled Allocation once. Follow rich_editor/window
  by latching allocation failure on the native host, stopping delivery and surfacing it to service.
  Other invalid ranges leave text intact. For bridge_do_command (bool, Result) preflight the same
  gate and nonnil selector, route marked cancellation through bridge_cancel, preserve command
  handled and Result.err independently. A plain unhandled command is no conversion error. Check
  bridge_sync after external edits, invalidate once and fail closed on dead bridge.

### One route per key or action

* Dispatch recognized Command equivalents and keyDown fallback through one action table. Retain
  the last consumed NSEvent until replaced or detached and compare identity to suppress duplicate
  fallback. Unrecognized equivalents defer to superclass. Map C/X/V/A/Z/Shift-Z and responder
  copy:/cut:/paste:/selectAll:/undo:/redo: respectively to Copy/Cut/Paste/Select All/Undo/Redo.
  No active responder means no action. History handles Copy and Select All across the transcript,
  consumes edits and submit without effect and never invokes the editor interpreter. In either
  editor resolve marks via unmark before these six actions, abort on error. Rich dispatches the
  matching Command .Key with Clipboard and Shift for redo. Code uses exact selected bytes for Copy,
  writes before Cut, validates and owns Paste before replacement, and uses metalview.select_all,
  undo/redo or their engine equivalents, then resync. Read-only allows copy and selection, blocks
  document edits including undo/redo. In Vim modal states gate external edit shortcuts on
  engine_allows_text_input. Neither restriction blocks Command-Return submission of existing text,
  including reset of read-only initial content, matching Rust's pre-dispatch event.
* Rich wrap_key_down intercepts Control-W/U case insensitively (Shift allowed, no Command or Option)
  outside marks and delivery, via dispatch(.Key) before interpretation. Fall through only if unhandled.
  For Code with Vim enabled use mac/vim_route.deliver with live Facts and Key_Event, host shortcut
  and saved interpreter callbacks. Normal, Visual and Operator-Pending route through modal decoding,
  read_only_allows and engine_handle_vim_key, swallowing unmapped keys. Check settle/sync outcome.
  No file or quit effects from Ex. Insert/Replace text goes through Gekko. While marked, Escape
  cancels through the input method before any modal exit. A subsequent unmarked Escape routes to Vim.
  Recheck engine_allows_text_input on every Code insert/mark including unsolicited selectors. With
  Vim disabled use saved interpretation for remaining keys. Gate command selectors through the
  same action and read-only rules, allowing movement and cancellation.
* Intercept Command plus Return (including keypad Enter normalized to enter) at key equivalent and
  keyDown fallback before the saved interpreter, once per native event. Return handled even on empty,
  blocked or failed send. Suppress auto-repeat and duplicate fallback for the same event. Check both
  session and editor marks before dispatch because rich key_event sets submitted even during composition.
  For rich require successful dispatch(.Key, "enter", Command modifiers).submitted. For code map that
  shortcut to an explicit submitted result before normal edit commands. Funnel both into the same commit
  protocol. Never swap sessions inside a pinned interpreter. If a submit intent arises during
  interpretation, resolve it once on outer return after checking binding and draft identity again.
  Ordinary Return follows the modal route or newline/IME acceptance, never submit. Printable input
  has one interpretation path. Escape cancels marked text. Test actual selectors as well as library
  dispatch.

## Painting and retirement

The host gives this component the first pass on a dedicated target. metalview.encode clears the entire
attachment. Document that restriction on draw and allow other host content in preserving passes
afterwards. Both panes always use the same window.Frame command buffer, pass target and dimensions. Do
not call rich_editor.run_window, import package main, or own the window's present, commit, enqueue or
release operations.

At attach initialize a dedicated stable history text.Painter via text.painter_init in both modes.
It survives every bundle replacement. Code keeps its own internal painter. Rich initializes one
attachment-owned rich_paint.Painter borrowing the history painter, used serially on the owner thread.
Unwind partial initialization in reverse. After full drain destroy all sprites and the Rich painter
before text.painter_destroy and renderer release.

Use a private **one-slot** machine Free → Reserved → Encoded → Submitted → Free. Reserved failure
and proven Encoded abandonment return directly to Free. Do not allocate rich_editor's two-slot
Frames. One occupied slot can reference only one old bundle. Further sends destroy unreferenced
intermediate bundles immediately. Service can run on the main loop between draw calls.

1. Reserve the free slot per attached instance before encoding. Validate frame.sequence,
   target from gpu.color_target, size, renderer and metrics. Prepare visible history sprites via
   text.rasterize/upload and editor layout first. Reserve completion block and pins. Busy before encoding
   uses window.defer_frame with damage retained, and a main-loop service timer re-arms
   window.request_display on capacity return. No spinning or timer after close.
   Each uploaded history sprite lives in a stable record with a cache reference and a slot pin bit.
   Pin every distinct referenced record before text.encode in a preallocated array of ≤512 pointers
   (one text sprite per row, indicators are quads). Eviction or replacement drops the cache reference
   only. Never overwrite pinned textures. Clear pins on terminal release, calling text.sprite_destroy
   exactly when both references are gone. Count each allocation once from reservation to destruction,
   including staged, cached and evicted pinned records. Charge checked width × height × 4 BGRA bytes
   for texture payload, zero for empty, separately account CPU bitmaps and driver overhead. Evict
   unpinned unused records before upload. If still over budget reject preparation with Paint, release
   reservations and keep damage. Only prepare GPU caches for the newly reserved slot.
2. Code uses metalview.encode first and saves its Frame_Token. mac/sync maintains
   engine_set_composition. metalview/paint.odin emits clipped v.ov.fg composition strips after
   glyphs in that same pass. No additional underline. Rich uses rich_editor.encode_frame,
   which calls rich_paint.begin_frame, rich_editor.prepare, gpu.begin_clear
   and rich_paint.encode_panel in order. Save the open frame and panel generation. If input is suspended
   perform a single gpu.begin_clear background pass. No second clear. For history use
   gpu.begin_preserving and emit_quads for background, role
   indicator and selection quads, then clipped text.Draw sprites via text.encode. End every opened
   encoder exactly once. Preserve internal rich span, media, glyph and caret order. Clip each quad and
   sprite to its own pane and row. Check every status. Any failure after encoding starts requires
   abandoning this buffer, never defer a partially encoded pass to be committed.
3. Forward rich_paint.Media_Provider through encode_frame. Resolve request.id against the current rich
   elements captured for that layout. Forward Image, Video and Canvas requests with unchanged slot, clip,
   clip_px and scale. Unconfigured media slots remain empty. For custom rendering require registry
   and custom callback together. Without them paint a local clipped placeholder. History is plain
   stream bytes with no media inference. For configured Rich bundles use this protocol.

   * Acquire an element_host.Host via open per bundle during staging. Keep **rev = 1** through
     release, independent of Panel.generation. After layout before opening an encoder collect unique
     IDs and (id, kind, payload) keys from rich_editor.state(panel).content.elements, including
     active preview, matching the painted layout. Compare in document order to an owned last report.
     On first report (even empty) or changed keys, stage a deep copy and call
     element_host.report(registry, host, 1, keys). Same revision retains mounts and undo tombstones.
     Invalid kind, duplicate ID, allocation or report error abort preparation before encoding,
     retain prior report and damage, never render stale keys. Install the copy immediately on report
     success, even if later drawing fails. Reconcile after preview cancellation or undo on next draw.
     Use set_visible(registry,host,1,visible) after reporting and on visibility changes for reported
     hosts. Defer registry changes until previous frame drains. Check errors. Release via
     element_host.release after the bundle's last use, including rollback of an unopened document.
   * At the Custom media callback compute ceil(slot.width × scale.x) and ceil(slot.height × scale.y)
     from full logical slot, checking positive finite operands, products and rounded values in
     [1,max(u32)] before conversion. Reject invalid sizes. Call render_element with
     Context{host,1,key} and Request{width,height,0,nil,allocator} (index zero, no cancel token).
     Always defer result_destroy. Pass .None results including Placeholder and .Missing paired with
     Placeholder to custom at this painter position. All other errors including .Callback, .Stale,
     .Hidden and .Out_Of_Memory or false provider result fail the frame. Respect clip_px, restore
     encoder state and never retain encoder, requests or borrowed result bytes. Providers copy or
     lease GPU resources until release_frame(user,sequence,executed), once per attempted frame
     invoking providers after last use or proven abandonment, even on callback failure. No overlapping
     attempts. A rejected sequence may recur only after release.
4. Record encoded sequence, unique slot incarnation, exact owning bundle, damage epoch, panel generation,
   pins, block and token/handle. Register gpu.on_complete before returning true. On registration or
   encode failure with execution excluded cancel unused reservations, abort open rich frames, call
   metalview.frame_complete(token,false) for issued tokens and release leases. Completion block writes
   only an atomic release status from gpu.completed. Main thread acquires it and performs all resource
   work. No call into editor code on the GPU thread.
5. Reconcile the single slot using the submission fence as in mac/frames.odin. Outside draw compare
   window.gpu_snapshot(w).submitted with the sequence, or use next draw's sequence minus one.
   At that fence a count below the attempted sequence means abandonment, otherwise submitted.
   Never classify during the issuing draw. Completion also proves commit even if observed first. A
   never-committed sequence has no callback, abort it exactly once. On confirmed commit transfer rich
   pins via rich_paint.submit then rich_paint.complete once on completion, including GPU error. If submit
   fails while execution is possible keep the open frame pinned until completion, then abort
   the still-open handle and report a lifecycle fault. encode_frame aborts its own errors internally,
   so only abort returned successful open handles. Code calls
   frame_complete exactly once on the original view. Only successful matching owner epoch and generation
   can acknowledge damage via rich_editor.frame_finished or clear host dirtiness. Failed or stale frames
   retain damage. Release the block, sprite pins, leases and retired bundle once. Single-slot
   backpressure bounds retirement to one old in-flight bundle regardless of subsequent submits. Repeated,
   stale and foreign completion tokens have no effect.
6. Close admission before draining. Invalidate service timer and native routes, resolve composition,
   unbind session, reconcile abandoned attempts and drain confirmed completions while renderer and
   callback storage live. Check window.result_ok, result_diag and GPU counts. A timeout or diagnostic
   fails verification. Never free possibly executing resources or callback storage on timeout. Retain the
   pinned owner in a failed terminal state until quiescence is proven. Destroy rich painter before its
   text painter, metalview before ui.window_close and engine destruction. Exercise init rejection and
   partial setup cleanup, close before first draw, close with pending work and sequential window runs.

## Production decisions and proof obligations

Use hand-written pure Odin in decisions/ and independent Lean definitions in proofs/Verified.lean.
The following signatures give argument order and results. Status enums have u8 backing in listed
order starting at zero. Lean uses bounded naturals with mathematical arithmetic and explicit guards.
Test actual production branches, including error outputs. No parallel test implementation.

| Odin procedure | Caller and Lean theorem |
| --- | --- |
| `submit_gate(ready, marked: bool, bytes: u64) -> Gate` | Key and submit entry. `submit_eligible` proves Blocked for !ready or marked, else Empty for zero, else Send. |
| `issue(next: u64) -> (id, after: u64, ok: bool)` | Predict both start and send. `issue_exact` proves (next,next+1,true) below max, (0,next,false) at max. `dense_unique` inducts over shared successful issues. |
| `live(found, assistant, streaming: bool) -> bool` | Append and finish. `stale_inert` proves conjunction and identity of rejected transitions. |
| `settle_submit(ok, residual: bool) -> Action` | After stream call, ok means accepted with no error. `settle_exact` proves Publish on success, else Clear if residual, otherwise Discard. Successful stream move implies no residual. |
| `extent(rows, added: u64) -> (points: u64, ok: bool)` | Tree growth. `extent_checked` proves exact 20 times sum iff sum ≤ floor((2^63−1)/20), else (0,false). Check both operands by subtraction before addition. |
| `split(height: u32) -> (upper, lower: u32)` | Pixel layout after checked narrowing. `split_partition` proves floor half and remainder, disjoint half-open coverage and lower minus upper ≤ 1. |
| `clamp_top(want, total, viewport: u64, follow: bool) -> u64` | Vertical anchor in whole points. `anchor_bounded` proves saturated total−viewport for follow, else min thereof and want. Carry fractions separately as below. |
| `retire(matches, encoded, reconciled, submitted, completed: bool) -> Release` | Slot service. `release_once` proves Hold for mismatch or unencoded, Complete for matching completion, Abandon only for reconciled unsubmitted without completion, otherwise Hold. Terminal release clears encoded before callbacks. |

For clamp_top decompose viewport into whole and fractional points. Compute exact maximum as
(saturated difference,0) for integral height. With fractional height and total greater than
whole height, subtract one more whole point and use 1−fraction as residual. Pass ceiling viewport
to clamp_top and cap residual only at maximum whole position. For following use maximum residual.
Tiny/zero suspended cases retain the last valid reading position. Require finite fractional parts in [0,1). History_View.residual includes the whole within-row points.

In Lean model the private draft buffer and staged resources separately from published history,
next, editor bytes/selection/undo, binding and event sequence. Prove `submit_failure_identity`
by cases on preflight, swap, copy and entry failures including `clear_residual` (erase [0,len)
gives empty and cursor zero). Prove `publish_once` and `reset_before_notify` over arbitrary byte
lists and reachable states, recording the observer snapshot after append/reset. Prove the terminal
slot transition consumes its incarnation once. Explicit premises include fail-atomic stream entry
creation, infallible erase and binding restoration, truthful submission fence and serialized callbacks.
Test those premises against real owners. The proofs cover mathematical decisions. Cross-language
agreement is sampled, and allocation, floating-point, AppKit and GPU behavior require execution.

## Acceptance gates

Review this design independently before coding. Implementation and verification remain pending.

* Reproduce both Rust tests with independent literal expectations. Send "hi" at 0, require User and empty
  stream composer, start Assistant 1, append "a", finish, ignore "b" and ID 99, compare both complete
  entries. Empty leaves a fresh owner unchanged. Two instances each issue 0 for "hi" and "other"
  independently. Extend both modes with whitespace, tabs, CRLF, embedded NUL through supported byte APIs,
  combining marks, emoji, CJK, multiline and exact event lengths. Exercise two interleaved assistants
  around a user send, user/unknown/finished operations, empty and malformed chunks, alias across growth,
  retained snapshot/event after destruction, nested sink reads and Busy writes, stale binding, focus,
  undo/redo and rich style/element reset.
* Sweep failing allocators through each recoverable init, edit, event copy, projection, index, snapshot,
  native preparation and reset allocation. Force stream draft success followed by entry and table
  allocation failures separately, including sustained failure during rollback. Compare independent
  pre/post logical snapshots, visible rows, direction, undo, binding and counts. Retry once and require
  one ID and one event. Inject attach failure, provider error, renderer rejection, abandonment, late
  completion across reset and capacity pressure. Check resource and allocator balances on every path.
* Measure 1,000 and 100,000 entries at fixed viewport plus a multi-MiB single entry grown by small
  chunks. Exercise 1,000 visible and offscreen updates each, older simultaneous streams, locked reading,
  bottom following and resize. Report counts, bytes copied including growth, shape calls, peak live
  bytes, allocations, prefix visits and median/p95 time with toolchain and hardware. Assert no offscreen
  reshaping for unchanged projection, bounded visible rows and bytes, logarithmic index work and
  amortized linear stream copying. Compare incremental results against independent cold flattening
  including trailing LF, blank lines and chunk splits. Never include validation snapshots in measured
  loops.
* The verify workflow supplies .raven/raven via `mise run build:port-raven`. check.py runs from
  checkout root under mise and never rebuilds Raven or recursively runs the repository suite.
  Below P is odin/stream_composer, E the fresh absolute evidence directory, R the absolute
  .raven/raven. Expand paths as individual argv entries. For lean set RAVEN_LEAN_SRC to absolute
  P/proofs, RAVEN_LEAN_OLEAN and LEAN_PATH to fresh E/modules, RAVEN_LEAN_OUT to E/lean-out.
  Run `$R lean prove $P/proofs/Verified.lean` and
  `$R lean olean $P/proofs/Verified.lean`. Require E/modules/Verified.olean. Check named inventory
  and #print axioms for every theorem, allowing only propext, Classical.choice and Quot.sound.
  Reject warnings, sorry, admits and new axioms. In vectors run
  `lean -DwarningAsError=true --run $P/proofs/Oracle.lean` importing Verified. Capture complete
  deterministic stdout to E/vectors.tsv and log separately. Each row carries decision name, case
  ID, inputs and all outputs as unsigned decimals (booleans 0/1). Require exact schema, distinct
  cases, every branch, zero, odd, maximum, overflow and all flag combinations. Reject missing,
  extra or stale rows. Set EMAKI_STREAM_COMPOSER_VECTORS to that absolute file for both modes'
  #+test vector tests calling each decision and comparing all fields. Record counts, hash equality
  and audited production call sites. No linked Lean runtime or generated binding is needed.
* Independent Quint state includes two owners, kind, focus, composition, exact small text alphabet,
  selection, undo, entries, next ID, flags, anchor, event log, damage, pending slot, incarnation and
  close. Store prev, op, all inputs, fault and steps with init. Use bounded IDs 0..4 plus unknown 99, at
  most four entries, short text/chunks including space and multibyte, tiny odd/even sizes and injectable
  phase faults. State independent transition invariants and reachability witnesses. Run Raven quint
  check, Quint typecheck, directed quint test --backend rust with ITF and at least 100 seeded random
  40-step Rust-backend traces across multiple recorded seeds. Require actual traces and action coverage
  including both failure phases, IME, stale IDs and close. Replay initialization and every step from
  decoded inputs only through public production actions and real lifecycle decisions in both builds.
  Compare all observables, exact bytes and events, reject missing fields, unknown actions and truncated
  traces. Copy retained trace borrows. Check generated adapter freshness where used. Shrink divergences
  with the failing runner, preserve minimized regressions under tests and replay on the fix.
  Use Q = absolute P/stream_composer.qnt. Run `$R quint check $Q`, `quint typecheck $Q` and
  `quint test $Q --backend rust --match 'Test$' --seed=42 --out-itf $E/directed/{test}.itf.json`.
  Require exact directed test inventory. For seeds 42 and 137 in distinct fresh E/sim-SEED
  directories run `$R quint simulate $Q safe 50 40 SEED`. Require 50 fresh .raven/traces.* ITFs
  of 41 states per seed and explicit coverage counts. Build replay/ importing emaki:stream_composer
  and emaki:stream_composer/decisions from checkout root via
  `odin build $P/replay -collection:emaki=odin -vet MODE -out:$E/replay-MODE_NAME`.
  Run each binary directly on the identical sorted directed and random files. Use
  `$R quint shrink INPUT OUTPUT --runner BIN` on divergence. The CLI's automatic runner build
  lacks collection, vet and dual optimization flags, so avoid quint test/replay subcommands of Raven.
* Mutate isolated source copies under .raven. For each control run clean pass, compile a single reachable
  defect, require a specific named assertion, theorem or replay step failure with expected mismatch,
  restore and rerun passing against identical inputs. Include whitespace rejection, mark bypass, skipped
  rollback, stale finish, wrong ID, split overlap, premature retirement and missing pane. Build failure,
  timeout or unrelated diagnostic cannot count as detection.
* Use pinned macOS Odin dev-2026-12, checked -o:none and -o:speed with assertions, tracking and bounds
  checks. Record actual discovered, run and passed test counts and reject zero, skipped, leaks and
  diagnostics. Expand MODE as separate arguments `-o:none -debug` (debug) or `-o:speed` (speed).
  For both use FLAGS = `-collection:emaki=odin -vet -define:ODIN_TEST_THREADS=1
  -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
  Run `odin test $P FLAGS MODE -out:$E/composer-MODE_NAME` and
  `odin test $P/decisions FLAGS MODE -out:$E/decisions-MODE_NAME`. In the distinct editor log run
  `odin test odin/editor FLAGS MODE -out:$E/editor-MODE_NAME` and
  `odin test tests/editor_integration FLAGS MODE -out:$E/integration-MODE_NAME` for both modes.
  Require four complete editor summaries. Run the package-design deps.py on decisions, library and standalone
  example with --collection emaki=odin as needed. Forbid Gekko from decisions, test sources from
  production via --forbid-tests-under odin, gputest and replay from production. Require real stream,
  document_view, editor_scene, rich_editor, rich_paint and Gekko window paths in the native consumer.
  Check direct imports, linked libraries with otool and negative external compilation for private helpers
  paired with a working public consumer.
* Run both standalone configurations in actual AppKit windows under Metal API validation. Drive real key
  equivalents, fallback, selector input, mark/replace/cancel/commit, newline, paste, pointer selection
  across clips, independent wheel, blur/refocus, resize, edited submit and live chunks while drawing.
  Record routed events, state observed inside the sink, frame submissions, successful completions and
  balanced teardown. Correlate native frame sequence, metrics, content generations and draw counts with
  the pixel samples. Require history-only changes to leave input pixels stable with steady focused carets and vice
  versa. Capture pixel evidence for both panes at the same state and size as native draws. Use test-only
  Gekko gputest.begin/handle/pass and the same production encode path, stage_bgra, commit, wait and
  take_bgra for deterministic readback, paired with actual window frame evidence. Compare ink, selection,
  caret, underline, provider overlap, seam and outside-clip sentinel regions against controlled
  before/after frames at multiple scales. Reject blank, swapped, stale, overdrawn or missing panes.
  Offscreen tests alone cannot pass native.
* Exercise alternating Code and Rich attachments in one process, every query selector with Editor,
  History and inactive focus, menu/key equivalence, rejected conversions, successful multiline
  clearing last error, marked paste targets, modal Escape, Control-W/U and read-only submit. Type
  immediately after send before first prepare and verify focus again after suspension. Compare
  39/40/41 pt gutter cases and single underline coverage. Hold completion across eviction, resize
  and multiple sends, assert one retired bundle, budget including pins, then zero outstanding
  references after completion or abandonment. Count mounts across selection, scroll, delete/undo,
  preview cancellation and fresh reset. Inject missing kind, failed report, invalid pixel dimensions
  and draw error. Compare horizontal offsets, selection ink, clipped hits and pinned strip against
  detached measurements and cold history. Verify last-row selection overflow is atomic.
* Implement check.py only in the later test phase. Only the verify node publishes integrated evidence.
  Resolve `root=$(python3 -B scripts/odin_paths.py)` before changing HOME, isolate TMPDIR/TMP/TEMP in
  `mktemp -d "$root/run.XXXXXXXX"` and clean only that run. Keep verification binaries and traces under
  .raven. Run foreground commands to terminal exit. Require fresh absolute empty
  EMAKI_STREAM_COMPOSER_EVIDENCE strictly below .raven, reject traversal and symlinks at every component,
  hardlinks, reused files and stale inputs. Fingerprint sources, pins, tests, proof/model inputs, checker
  and tools before and after. Log full argv, cwd, versions, seeds, counts, duration, output, expected and
  actual final exit status and complete log path. Fail closed on timeouts, incomplete logs, missing
  checks, diagnostics, changed fingerprints or skips. Atomically rename manifest.json last only after
  full checker success with complete true, failures [] and skipped [], and stages mapping exactly lean,
  vectors, quint, replay, debug, speed, deps, native, mutations, editor to distinct fresh nonempty
  relative regular logs. Include editor integration in editor. The workflow separately requires unchanged
  `mise run verify:document-view`, `mise run test:stream`, `mise run test:rich-editor`,
  `mise run test:editor-integration` and `mise run test` to exit zero outside check.py. Review
  their complete exits in .raven/stream-composer-check.log along with fresh manifest and reports. On
  retry inspect that log and prior findings before revising.

This revision addresses design-review.md. The integrated log was absent at design revision time.
Independent approval, implementation and verification remain pending.
