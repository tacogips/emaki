# Read-only document model and combined selection

Design for review. The first consumer is a history pane that can switch to a
rich document. It needs stable scroll position while earlier answers grow and
must never copy words from a different frame than the one selected.

## Contract to review

1. One committed generation describes exactly one UTF-8 document, its line
   ownership, marks and directed editor selection. Every stream line belongs
   to one entry, except the editor's synthetic empty line with no entries.
   A refresh either commits the whole generation or preserves the previous
   one, including its borrows and pending scroll correction.
2. The top logical line follows its entry ID and relative line, with its
   pixel offset. Bottom pinning has priority. Measurement uses the original
   anchor until scroll settles or the user takes control.
3. A usable selection pairs one combined revision with one current text
   publication, one live layout and one model generation. Every text target
   indexes the complete block in that pair. Media comes from the same pass.
   No stale or partial pair may emit, including a media-only hit.
4. One existing lasso controller owns each stroke. An obsolete callback has
   no effect. A stroke has at most one terminal event. A hard failure spends
   no retry and emits nothing.

These are the acceptance conditions for implementation, proofs and replay.
The references are the checkout's pinned `.raven/document-reference/document_view.rs`,
`document_view/{model,snapshot,styles,blocks,interaction}.rs`, `layout.rs`,
`lasso_surface.rs`, `lasso_overlay.rs` and mark application in `text_element.rs`.
This revision addresses the four findings in design-review.md. The retry
checkout did not contain .raven/document-view-workflow.log.

## Boundary and public calls

Import `emaki:document_view` as `dv`. Keep one production package, with
private helpers and storage types marked `@(private)`. Use a zeroable opaque
handle to stable private storage. Never return mutable engine, map, controller,
store or table pointers. Odin slices are writable by convention, so document
all borrowed results as read-only. Expose scalar inspections and indexed
access where practical. No edit, input dispatch or renderer API.

| Calls on a pointer to View | Contract |
| --- | --- |
| `init(v, allocator, map_allocator)`, `destroy(v)` | Start with no source. Zero or failed init can be destroyed repeatedly. Require a fresh destination and allocators that outlive their allocations. |
| `set_source(v, source) -> (lasso.Event, error)` | Tagged Text(text, language), Rich(text, ^rich.Rich_Store, foreground: Maybe(decor.Rgba)), Stream(^stream.Stream) or Entries([]stream.Entry_View). Entries represents an ordered history from a replacement or filtered feed. All inputs borrowed for this call. |
| `refresh_stream(v, stream, version)`, `refresh_entries(v, entries, version)` | Same logical feed only. Version is the producer's monotone change number within this binding, initially zero at set. Greater commits, equal reuses, lower is obsolete. A failed version remains retryable. Changing feeds requires set_source. |
| `text`, `generation`, `language`, `line_count`, `line_range(line)`, `block_of(line)`, `entry(id)`, `last_line(id)` | Text and content are strings. Return entry metadata by value including absolute byte range, first line, count, role and streaming flag. Block lookup returns ID and absolute block start. Misses have a separate presence bit. |
| `search(v, query) -> (count, error)`, `query`, `mark_count(layer)`, `mark_at(layer, ordinal)` | Rich and Search layers expose ordered decor.Mark values from the engine. No second mark store. |
| `selection`, `set_selection(v, document.Selection)`, `selected_text`, `scroll_top`, `scroll_to(v, y)`, `set_viewport_height(v, h)`, `measure(v, generation, updates, final)` | Use the engine for selection and scroll. Updates are heightmap.Text_Update values. Measurement returns (needs_reprepaint: bool, generation: u64, err: Error). Expose line start and total height for layout and tests. |
| `invalidate(v)`, `publish(v, live, pass)`, `frame(v, live)`, `is_current(v, live, revision)`, `block_text(v, live, revision, id)` | Live and pass are optional. Publish returns combined revision and status. Frame is a borrowed lasso.Frame. Block text is a checked borrowed string. Explicit publication is distinct from reading the same frame repeatedly. |
| `start(v, sample, live)`, `move(v, sample)`, `release(v, last, live)`, `retry(v, token, live)`, `tick(v, token, live)`, `escape(v)`, `stroke(v)` | Synchronous delegates to lasso.controller_* with optional local points. Return the existing lasso.Event and error where applicable. Stroke exposes phase, token and tick count by value. Retry delivers a publication notification separately from installing geometry. |

Fallible writes report None, Uninitialized, Missing_Source, Wrong_Source,
Obsolete, Unavailable, Invalid_Config, Invalid_Utf8, Invalid_Data, Overflow or
Out_Of_Memory as applicable. Never encode absence as zero, empty text or an
empty target slice. Queries on a zeroed view miss. Serialize calls, including
source mutations, on one owner thread without reentry. Tokens and revisions
are scoped to the owner lifetime. Cancel scheduled deliveries before destruction
and use a fresh host lifetime identity on reinit. Never dereference freed storage.

Apply the following guards in order. Errors carry no event or result, except
that measure reports the unchanged generation (zero before initialization)
and false on error. Check the error before using any success fields.

| State | Behavior |
| --- | --- |
| Any | destroy is idempotent. init on a live handle returns Invalid_Config unchanged. Only init on zero may allocate a new owner. |
| Zero or destroyed | All other writes return Uninitialized. |
| Initialized, no source | set_source may bind. invalidate succeeds as a no-op. Both refresh calls, set_viewport_height, scroll_to, set_selection, search, measure, publish, start, move, release, retry, tick and escape return Missing_Source before checking inputs or phase. Source queries miss, is_current is false, generation is zero and stroke is Idle. |
| Bound | refresh_stream requires Stream and refresh_entries requires Entries, else Wrong_Source. Check version before reading data. Lower returns Obsolete, equal succeeds without inspecting even the pointer. For a greater version or set_source, reject an absent variant or nil or unready Stream or Rich_Store with Invalid_Data before stream_count, stream_entry_at or rich.spans. |

Callers must provide addressable records through ingestion. A destroyed but
still allocated record has ready false. A dangling pointer cannot be tested.

The headless closure uses stream, rich, editor, document, decor, heightmap,
highlight, vim and lasso plus base/core. The real stream example submits text,
starts a response and appends by ID. That API has dense IDs, no deletion and
no history revision. Use stream_count and stream_entry_at directly. The
Entries variant feeds the same builder and allows sparse IDs, reorder, shrink
and deletion without editing stream internals.

Keep native composition at the importing layout consumer. In this checkout
`lasso/layout/adapter.odin` imports rich_layout, whose native.odin imports
Gekko text, whose composite.odin imports Metal. Importing either adapter in
the headless package would add that dependency. The separate darwin_oracle/
child contains a Darwin-only importing
adapter usable as a standalone layout consumer, plus #+test assertions.
The adapter itself compiles in object mode so deps.py sees the imports.
Only this child links the native stack. It uses rich_layout.build/view/is_current,
its visible rows, raw_media and
to_hit_box, and compares against clip_rows, clipped_media, snapshot_to_targets
and lasso/layout.convert. Free each result with its own allocator or destroy
procedure. The dense Block_Ref per logical line required by snapshot_to_targets
is appropriate for that small oracle. Production publication only visits
supplied geometry. The host can also supply preclipped boxes. No GPU, drawing,
playback, platform events, block sizing, canvas copies or custom caches here.
As in blocks.rs the host retains the envelope, canvases and media resources,
positions children with the very same ordered rectangles and releases its
caches on replacement. Fit and canvas fallback tests belong to that consumer.

## Source transaction and indexing

Stage a fresh private generation behind a pointer. Initialize an actual
editor.Engine in place from config_default with read_only and Vim enabled,
line numbers off, supplied language for Text and PlainText otherwise. Preserve
the viewport. Each new engine can start at revision zero, so use an independent
checked view generation for external identity. Each successful set or
greater-version refresh increments it once, including identical content. Retain no Stream, Rich_Store,
Entry_View.content or producer slice. The engine owns the assembled text,
clean baseline, document line starts, decor and heightmap. Free the temporary
join after engine_init. Save only offsets and scalar metadata. Never assign a
live owner record. Stage with defer, switch the active pointer once, retire
dependent frame borrows before destroying the old engine. Inputs may alias
current output. Destroy frames, controller, query, index arrays, engine and
private storage exactly once. A returned Emitted selection belongs to the
caller until lasso.selection_destroy, even across view destruction.

For entry i with bytes B, append one LF before it iff i > 0. Start is the
resulting cursor, end is start + len(B), first is the previous cumulative
line count and count is 1 + number of LF bytes in B. The separator belongs
to neither content range. CR, NUL, combining characters and all other bytes
survive. Last is first + (count - 1). Empty entries and trailing LF each
contribute an empty line. No entries gives empty text and zero owned lines.
line_count always returns the editor count when bound, hence one for
either an empty stream or one empty entry. Both have line_range(0) = [0,0)
and a heightmap slot. Only the latter has an entry and block for that line.
Text/Rich use document_line_range and document_line_text without LF, ID equal
to the zero-based logical line. Guard line < document_line_count first because
the document accessor clamps. Empty stream never invents a line ID for copy.

Use two passes for checked sizing and exact fill. Store rows in source order.
Upper-bound first_line, then test line >= first and line - first < count.
Use direct checked ordinal for dense IDs and a sorted (id, ordinal) array
otherwise, rejecting duplicates including empty entries. Accept zero and
max(u64). Binary search with lo + (hi - lo)/2. Never use ID as an unchecked
subscript. Check every sum against limit - operand, every array cardinality
against max(int)/size_of(T), including line starts, join separators, query
workspace, target totals and nested run counts. Guard zero before subtracting,
validate order and bounds before narrowing or slicing, then check UTF-8 scalar
boundaries. No saturating byte subtraction that turns malformed data into hits.

Set resets scroll, directed selection, query, old styles and pending anchor.
Refresh reuses pending_anchor if present, otherwise captures from the old
engine before staging. It retains the query, recomputes hits and
restores both absolute selection endpoints through engine_set_selection
(floor at scalar boundaries, clamp at EOF, preserve direction). Entry identity
anchors scroll only. Commit invalidates the old pair. Source replacement
cancels any active stroke through controller_escape and returns its cancellation
to the host. Same-feed refresh may leave a pending stroke to retry on fresh
geometry. A rejected transaction changes neither controller nor publication.

## Matching and decorations

Validate UTF-8 before matching. Scan the joined bytes literally, case
sensitively, with no normalization, regex or line restriction. Empty query
clears and returns zero. Use a linear matcher with a checked failure table,
resetting match length to zero after each hit as in match_indices. Allow
separators in a match. Emit [start,end) in order with only background
decor.rgba_from_u8(255,214,64,128). Stage owned query and marks, then use
engine_set_marks for document-search (engine_clear_marks when empty) as
the final fallible operation. Same query can return cached count. A changed
query invalidates geometry and advances generation even on zero matches.

Validate only rich.spans in store order. Elements and blocks are neither
read nor validated here. Require from < to <= len(text) and scalar endpoints,
as the store checks byte bounds but cannot certify the supplied UTF-8 text.
Reject violations and nonfinite components in any present color, highlight
or foreground with Invalid_Data. Absent foreground resolves to the engine
palette text (default decor.rgba_from_u8(216,222,233,255)). Copy straight
[4]f32 channels unchanged, including zero alpha. Keep color and highlight
independently optional as color and background. Present bold and italic map
true to Bold and Italic and false to explicit Normal. Absent stays absent.
Only true underline and strike contribute. Each uses its own span color or
the supplied foreground, thickness one for underline. No invented foreground
mark, font size, inclusivity, opacity or minimum width. Preserve overlapping
marks. As in text_element.rs, apply present fields in decor owner then
insertion order, later present ink or font wins over earlier and base/syntax,
omission leaves earlier values intact. Paint backgrounds in order, rich then
search, retaining both alpha layers. No destructive merge.

## Scroll and remeasurement

Read engine_scroll_top, viewport and the engine's heightmap. Capture bottom
when top + viewport >= total_height - 0.5 in f32. Save line_at_height(top),
top - line_start(line) and optional (ID,line - first). Include spacing in
the slot. Bottom restores via max_scroll. Otherwise use surviving first +
min(relative,count - 1), or the original absolute line if absent, then clamp
to the last document line, add the saved pixel offset to line_start and pass
through engine_scroll_to. Handle zero lines as scroll zero. Preserve the pixel
offset even if the new slot is shorter, subject to global scroll clamping.

One pending_anchor spans the whole correction. Refresh restores it on the
staged engine and retains it on commit, even if temporarily clamped or its
ID is missing. Failure leaves the previous anchor untouched. set_viewport_height
rejects nonfinite or nonpositive h with Invalid_Data. Equal h does nothing.
For a change, reuse pending_anchor or capture **before** engine_set_viewport_height
clamps. Restore immediately with the new viewport, keep the anchor pending,
advance generation once and retire geometry. Finish even a viewport-only
change with a final measure using the complete unchanged overrides. No
separate resize call is needed. Width-only reflow starts with invalidate
and measurement against the old metrics.

scroll_to rejects NaN with Invalid_Data before touching the anchor. Clamp
finite values and infinities through the engine (negative infinity to zero,
positive infinity to max_scroll). Successful explicit scroll cancels pending
correction even at the same position. A changed scroll or directed selection
advances generation once and retires geometry. Selection alone keeps the anchor.

measure(v, generation, updates, final) proceeds as follows.

1. Reject a stale generation with Obsolete. Preflight generation and map
   revision room before any setter (conservatively return Overflow at max
   even for a potentially unchanged batch). Validate finite positive heights,
   strictly increasing in-range lines, representable totals and capacity for
   old plus new entries. Invalid input or overflow leaves all state intact.
2. Reuse the pending anchor or capture before changing heights. Record old
   scroll and heightmap.revision. Call heightmap.set_text_heights with the
   **complete** override set including unchanged slots and reserved media
   heights. Empty clears overrides. Reapply the anchor after the setter.
3. needs_reprepaint equals map revision changed OR restored scroll differs
   from old scroll by exact f32 comparison. Use the same equality in Live,
   even for differences within Rust's EPSILON. The map's own near-default
   height filtering remains internal. On true, retain the anchor, retire the
   pair, advance generation once and return true with that generation.
   Discard the pass and rebuild, even when final was true. This covers
   metrics-only changes as in text_element.rs. Identical overrides leave
   map revision unchanged on the next pass.
4. Otherwise return false with the input generation. Only a stable final
   call clears pending_anchor. A nonfinal call keeps it and makes geometry
   unavailable (retire any pair), leaving the host to submit the next batch.
   publish returns Unavailable while pending. A zero-area clipping viewport
   is independent of the engine's positive viewport height.

## Publication, freshness and failure order

Live is a small value from the text surface. Include its lifetime ID, checked
text publication revision, model generation, document version, exact finite
scroll, viewport, wrap width and flag, fold version, font key, content key,
marked range presence and endpoints, selection, text origin and a pass serial
covering media geometry. Pass carries the captured Live, borrowed rows
(logical line, wrap index, absolute bytes, box, runs with bytes, box and
composing flag) and ordered media (ID, box). Use surface-local lasso.Box
endpoints, with saturating i32 origin-plus-extent conversion at the producer.
No second translation by text origin. Use the same viewport for all clipping.

The host independently samples Live from the current text plan and checks
plan currency. Pass is a candidate, never the source of that sample. Compare
every captured field exactly after ignoring endpoints of absent marked
ranges. Present marked ranges must be ordered, in bounds and scalar-aligned.
Reject reversed viewport axes, nonfinite scroll, and negative wrap width
when wrapping with Invalid_Data. Require model generation, scroll and
selection to match the view. Never relabel old rows with fresh keys.

Use three nonzero checked u64 counters for the producer identity. Retain
one high-water identity and its canonical Live across set_source and
invalidate until destroy. A recreated text surface must advance lifetime_id,
which permits restarting text_revision and pass_serial at one. Smaller
lifetimes are obsolete. Within one lifetime neither component may decrease.
Every new pass strictly increases pass_serial, including text republishes,
media-only changes and rebuilds after invalidation. Every text publication
also strictly increases text_revision even for identical inputs. Equal
text_revision requires identical canonical fields except pass_serial.
Enforce that rule and reject changed fields at equal serial within a lifetime as Invalid_Data
after the decreasing-identity guard. Treat zero identity fields as invalid. A stale component
cannot be compensated by increasing another. No counter wraps. Independently
issue strictly increasing nonzero combined revisions across all bindings.

frame, is_current and block_text are pure probes. Require a committed pair,
no pending correction, matching canonical Live including both text identity
and serial, and matching requested combined revision where supplied. Missing,
invalid or mismatched keys and unknown IDs miss without updating high-water
state, freeing targets or shortening any borrow. start takes only a matching
start revision (nil on miss). release, retry and tick pass an absent
lasso.Surface on miss. None of these controller calls retires the pair.
The host must signal actual layout loss or change with invalidate before
reuse, even for a change away and back. Probing alternative keys alone
cannot communicate a change.

Write order after the lifecycle guards is as follows.

1. For delayed retry/tick check Pending and matching stroke token before
   reading Live. Wrong-phase release and obsolete callbacks do nothing.
   A short release goes straight to controller for Invalid_Polygon.
   For publish, absent Live signals source loss and retires the pair with
   Unavailable. An older generation or decreasing nonzero identity is Obsolete
   without side effects. Reject an invalid current Live with Invalid_Data
   and retire the pair. For a structurally valid new identity record its key and
   retire the old pair even if model values mismatch or correction is
   pending. In those cases close the key and return Unavailable.
2. For admissible Live, check closed identities before Pass. Missing Pass retires with
   Unavailable. A different captured key returns Obsolete without reading
   rows or displacing a pair matching Live. A duplicate committed identity
   with matching keys returns Obsolete, preserving revision and borrows.
   Only an uncommitted build attempt
   may retry the identical key (including after allocation or validation
   failure in the payload). Explicit invalidate, source loss, missing Pass,
   invalid Live and model changes close that retry window and retire any
   pair. Closed identities return Obsolete on replay. Require a fresh serial
   in the same lifetime. No retirement resets the high-water mark.
3. For an accepted publication check revision room, then validate sizes,
   logical lines, row containment in line, run containment in row and scalar
   boundaries. Reject reversed ranges. Do not trust even offscreen offsets.
   For a stream with no entries allow no rows or only synthetic line 0
   rows with [0,0) and all runs contained in that empty range. Produce no
   text targets and never attempt a block lookup for those rows.
   A zero-area viewport or fully clipped pass yields a current empty frame.
   Drop rows with no positive intersection, then independently intersect
   each run with the viewport. Skip composing, empty byte spans and boxes
   with zero or negative clipped dimensions. Keep whole byte spans for
   partially visible runs. Subtract the checked block start exactly once.
   Append positive clipped media in input order after all text. Text and
   media IDs have separate namespaces.
4. Stage ordered lasso.Target values and one lasso.Block per distinct visible
   text ID, borrowing complete committed block strings. Deduplicate by sorted
   ID without changing target order. Pair lasso.Frame and lasso.Snapshot
   under the new revision only after complete success. Revision-gated
   block_text also serves valid offscreen IDs. On overflow, invalid geometry
   or allocation failure issue no revision. A failed new build leaves
   no available frame, even on allocation failure. Explicit invalidate
   is allocation-free and always works at exhaustion.
5. Pass that pair or an absent lasso.Surface synchronously to the controller.
   No retained caller geometry or copied controller. Missing hit blocks
   follow controller unavailability. Release can enter Pending, publication
   retry spends no tick, second missed tick cancels Stale_Layout once.
   A replacement start silently replaces Drawing or cancels Pending once,
   Escape retires a stroke. Hard extraction failure preserves samples and tick budget for retry. Start
   revision is provenance only. Never combine blocks from different attempts.

For source writes check lifetime, binding, version then pointer readiness before generation
room, then validate and size before allocating each stage. Return the first
failure in that order. A failed first init leaves zero. Failed edits to the external
stream stay external. Successful producer changes survive failed projection
and can be retried. Use the supplied recoverable allocator for all staging
and controller work. editor explicitly requires a separate reliable map
allocator because heightmap.init and setters trap on exhaustion. Track that
allocator too, document this precondition and never claim recovery from its
traps. Check counter room before mutation, including decor and layout changes.
Model borrows end at the next successful relevant model write or
destruction. Frame and revision-gated borrows end at pair retirement
(including during a failed publish), replacement or destruction. Copy before
retaining across calls. Destroying the original
stream, store or geometry after ingestion cannot invalidate committed data.

IME rows, glyphs, caret stops, UTF-16 conversion, hit testing and platform
input remain on the text surface. For example, query rich_layout.ime_bounds
on its original rows before and after publication, including a zero-width
caret. Only directed selection is forwarded to the engine. Replacement and
composition commands have no entry point. The host can use hit_test and
ime_bounds_window on its current plan independently of the combined frame.

## Work bounds

For E entries, B bytes, L logical lines, Q query bytes and H hits, dense
refresh costs O(E+B+L+Q+H), sparse adds O(E log E). Extra retained index
space is O(E), with text, baseline and line starts owned by editor. Peak
includes old and staged generations, join and matcher workspace. Line lookup
is O(log E), ID lookup O(1) dense or O(log E) sparse. No per-entry content
clone or per-frame whole-history block list.

Coalesce stream_append_by_id calls in the real producer, advance its version
on accepted changes and project once per dirty display batch. For background
bulk ingestion flush at geometric byte thresholds and at completion. Check
entry count as well for batches of empty entries. Arbitrary refresh must
handle same-size replacement. No prefix is certified by stream_count alone.
The editor materializes a contiguous document and clean baseline, so forcing
a visible commit on every single byte can still cost quadratic total work.
Report bytes copied and commits separately from cheap producer appends. Never
hide that cost behind a frame timing. Equal-version refresh, frame reuse and
freshness checks take constant work and zero allocations without scanning
entries, bytes, rows, media or targets. A new pass costs O(R log(E+1) + T
log(T+1) + M + R) for R rows, T runs and M media, with linear temporary
storage. Extraction additionally pays the existing lasso algorithm's cost
for the polygon, targets and touched block text.

## Implementation and verification map

All paths below are planned under this directory. `view.odin` owns the handle
and transactions, `model.odin` the builder and checked lookup, `anchor.odin`
measurement, `styles.odin` query and rich conversion, `snapshot.odin` the pair
and controller delegates. `example/` is a real external main with collection
imports. `replay/` imports the same public API. Put `#+test` before package
declarations in every test-only Odin source, preserving Darwin constraints.
Keep test fixtures, proof runners and mutation hooks out of production.

| Reference or risk | Independent executable checks |
| --- | --- |
| model.rs offsets and search | For ["ab","😀c\n猫"] expect second start 3, end 12, first 1, last 2. For ["","日\n\n本\n",""] expect starts 0,1,11 and first lines 0,1,5, middle end 10. Verify each line, LF, EOF, absence, empty vs missing, CRLF, max ID, duplicate and sparse IDs. "aXa猫a" gives [0,1),[2,3),[6,7). "aaaaa"/"aa" gives two. Check cross-entry, Japanese, empty, malformed and repeated queries. |
| model.rs three scroll tests | Top line 4 plus 2 px, earlier growth moves line 1 to 2 plus 2, last height 80 with viewport 20 pins bottom. Also test threshold ±epsilon, large viewport, local line shrink, earlier shrink, reorder, replacement, deletion, missing ID, offset in wrap, delayed measurement, rapid refresh and explicit scroll cancellation. |
| styles.rs two tests | [3,7) emoji, actual store, exact color and highlight channels, true and false fonts, fallback ink, false decorations, transparent override, overlapping owners and clearing on switch. Check resolved order independently of the mapper. |
| snapshot.rs and layout.rs | Clip (90,90,20,20) to right/bottom 100, discard outside, retain IME stop x=4. Wrapped "猫😀\t。犬。" yields [11,17) and "犬。" for the second hit. Assert nonzero viewport origin, partial runs, composing, signed limits, zero area, media only and multiline entry-local offsets. Compare real Darwin adapter output and free the plan before using the pair. |
| Freshness and lifecycle | Change each key alone, republish identical inputs, invalidate, request old revision, missing source, obsolete token with poisoned payload, no-hit vs unavailable, retry, escape, second tick, replacement, max counters, failed publication after text change, destroy and recover. Keep owned selection after destruction. |
| External and cost | Submit Japanese text, start, append to earlier live ID, finish, reject late chunk, refresh, search, select and extract, switch to live Rich_Store and repeat with media. Compare many batched appends to independent final bytes. Count builds, visited entries/rows, probes, copies and allocations on large dense and sparse feeds and thousands of unchanged frames. |
| Guard order | Exercise every zero, no-source and double-init case. Use nil and destroyed records, obsolete versions with unusable payloads, NaN, ±infinity, invalid heights, empty stream synthetic rows, nil vs transparent foreground, malformed spans and nonfinite ink. |
| Measurement | Assert exact tuples for metrics-only change, identical final repeat, sub-EPSILON scroll change, resize before clamp then shrink back, successive refreshes losing then recovering an ID, stale batch and pending publication refusal. |
| Publication order | Hold a borrow through each mismatched probe then read it and recheck original keys. Test reversed vs empty viewport, absent marked garbage, decreasing text with increasing serial, equal serial conflict, duplicate success, failed build retry, closed retry, new lifetime reset and old lifetime replay. |
| Faults | Measure successful allocation count then fail every recoverable ordinal from identical fresh state through one past success for init, set, refresh, search, publish, start, move growth, release, retry and tick. Check actual failure reached, old bytes, selection, scroll, marks, frame availability, tokens, borrows, retry equivalence, double teardown and zero leaks or invalid frees. |

### Lean correspondence

In `proofs/Verified.lean` define independent Nat specifications and prove
checked executable decisions equivalent, without sorry, admits or new axioms.
Prove checked prefix extension succeeds exactly when separator, byte end and
line end fit the chosen bound. Prove adjacent line intervals are disjoint
and cover the cumulative count, membership by guarded subtraction and
last-line safety for positive count. Prove localizing [a,b) succeeds exactly
for start <= a <= b <= end and adding start reconstructs both endpoints.
Prove anchor selection by cases bottom, no lines, valid ID with clamped
relative line, absent ID with clamped absolute line and overflow rejection
before addition. Return tagged decisions, keeping valid zero and max distinct
from failure. Use these very helpers in production build, lookup, publication
and restoration.

Run `.raven/raven lean prove odin/document_view/proofs/Verified.lean`.
Audit theorem names and #print axioms against the expected inventory and
standard axioms. Following markup/check.py, set RAVEN_LEAN_SRC to proofs,
RAVEN_LEAN_OLEAN and LEAN_PATH to a private evidence module directory,
and RAVEN_LEAN_OUT to its own output directory. Compile Verified.lean with
`lean --root=<proofs> -DwarningAsError=true -o <modules>/Verified.olean <source>`.
A separate proofs/Oracle.lean imports Verified and runs the proved functions
via `lean --run odin/document_view/proofs/Oracle.lean`. Capture complete
stdout as deterministic vectors. Reject malformed, missing or extra rows.
Compare status and every result field with calls to the production
Odin helpers on identical inputs. Include zero, exact bound, one past a
smaller bound, max(int), max(u64), reversed and empty ranges, separator
overflow, oversized relative offsets and all anchor branches. Require counts
and witnesses per branch. Use unsigned fixed-width raven_ exports and inspect
bindings if using native calls, initializing Raven once. Vector files avoid
a production ABI dependency. Proofs cover integer decisions. UTF-8 boundary
validation, binary search implementation, f32 threshold and geometry,
allocator behavior and integration need native checks.

### Quint correspondence and evidence

Model independently in `document_view.qnt`. Record op = "init" then every
action and its complete inputs in the post-state. Use a bounded corpus of
real texts, IDs, row and media fixtures and explicit absent values. Model
committed content and selection, update version, live and combined identity,
availability, target values, stroke phase, token, ticks, outcome, cancellation
reason and copied ranges/text/media. Check single terminal delivery, no stale
emission, rollback and recovery. Directed Rust-evaluator ITF must witness
successful update, stale same-input text republish, layout-only mismatch,
obsolete delivery, pending release, publish recovery, timeout, escape,
replacement and a fresh successful stroke. Require named directed cases
with observed preconditions and postconditions, including the following.

- From both Drawing and Pending, begin with stream search hits and
  a pending anchor, then call set_source with plain text. Check one Escape for the old token, Idle, empty
  query and marks, no correction, then no event on old delivery. Also
  replace a marked Rich source and verify rich marks disappear.
- Commit feed version 2 then refresh with version 1. Require Obsolete
  and unchanged text, version, generation, frame, scroll and stroke.
- Hit only media with a valid polygon. Change just text revision in a
  freshness probe, then release against stale geometry. Require Pending
  and no emitted media. Publish a fresh pass with new serial and retry
  for exactly one emission of the new ID. Also try an old token while
  a different stroke is Pending with a usable pair.

Also run seeded randomized Rust evaluation and replay every produced trace. Decode inputs only into actual
calls, compare all observables at init and after every step, reject unknown
operations, truncated traces and init-only evidence. Record nonzero counts
for required transitions and their preconditions, seeds, steps and paths.
Keep borrowed ITF data only for the step. Shrink real divergences with Raven
and replay both failing and corrected runners before retaining a regression.

`check.py` should run from the checkout via
`mise exec -- python -B odin/document_view/check.py` with the command node's
built Raven. Keep this gate package-scoped. Run repository `mise run test`
separately at implementation verification. Neither rebuild Raven nor invoke
the full suite from check.py.

Run Raven quint check and Quint typecheck, then `quint test <model> --backend rust
--match 'Test$' --seed=<seed> --out-itf <dir>/{test}.itf.json` and require
the exact directed case set. Run `.raven/raven quint simulate <model> safe
100 40 <seed>` using absolute paths from a fresh evidence directory with
its own .raven. Require 100 diverse Rust traces of 41 states each. Build
`odin build odin/document_view/replay -collection:emaki=odin -vet -out:<bin>`
in each mode and feed all directed, randomized and regression ITFs to
that executable. Use the collection for example/ too. The pinned Raven
quint test runner build omits collection flags, so use simulate and the
explicit build throughout. Pass the actual binary to shrink via --runner.

Run foreground only. Resolve `root=$(python3 -B scripts/odin_paths.py)`
before changing HOME, create a private `mktemp -d "$root/run.XXXXXXXX"`,
set TMPDIR, TMP and TEMP and remove only that run on exit. Use a unique
checkout-local `.raven` evidence directory for binaries, vectors, ITF,
mutation copies, dependency reports and complete logs. Record exact commands,
versions, seeds, final exit codes and absolute complete log paths. An
unfinished process or partial log cannot pass.

Run headless `odin test odin/document_view` and separate Darwin child tests
with -vet, -collection:emaki=odin, debug (-o:none -debug) and speed (-o:speed),
`-define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
Require expected named tests and counts, clean memory reports and linked
external example execution in both modes. Use explicit tracking allocators
and require zero leaks and bad frees in standalone example and replay mains.

Use .agents/skills/odin-package-design/scripts/deps.py on package and
example with `--collection emaki=odin --forbid-tests-under odin`. Require the
real owner packages and reject vendor/gekko, vendor/raven, rich_layout,
lasso/layout, Darwin adapter, painters, windows, fixtures and replay in those
closures. Inspect linked native dependencies separately with otool -L.
Run deps.py independently on darwin_oracle/ requiring both rich_layout and
lasso/layout. Keep test-only assertions under #+test in that child.

For each single production mutation, compile and run a matching clean copy
first with identical toolchain, flags, fixture, trace and seed. Require a
successful mutant build, the intended witness and a nonzero execution exit
with the specific first mismatch below. Pin the expected case and step
from the clean run before mutation. Reject unrelated failures, memory
errors, crashes, timeouts, compilation errors and vacuous runs.

| Isolated mutation | Required rejection |
| --- | --- |
| Skip separator in checked extension | Lean vector after "ab" with successor, start 2 instead of 3 |
| Ignore surviving entry's relative clamp | Lean anchor vector first 4, count 2, relative 3, ten lines, chosen line 7 instead of 5 |
| Drop explicit false bold | Native false-font test, absent font_weight instead of present Normal |
| Include composing run | Native clipping test with one visible composing and one ordinary nonempty run, target count 2 instead of 1 |
| Ignore text_revision in pair freshness | Directed media-only Quint replay, frame present instead of absent on revision-only probe |
| Substitute current token for incoming token at retry entry before guard and dispatch | Directed obsolete retry Quint replay, Emitted instead of None for a newer Pending stroke with current frame |

Discard isolated copies and rerun clean.
Record proof scope, model coverage and native results separately in the later
implementation, tests and review reports. This design records planned checks
only.
