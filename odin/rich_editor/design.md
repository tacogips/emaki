# Interactive rich editor panel

Design contract for Odin dev-2026-12 on 64-bit macOS. One client supplies the panel bounds, clipping, focus and media provider. The same panel accepts synchronous input without a window and renders into an existing Metal pass. A thin Gekko adapter owns the production window integration. No separate editing engine, file access, pickers, drawing gestures, playback controls, timers for media, persistence UI, Vim or application shell.

Reviewed against `6937479572a8e8fa83aecd514469fa73a44d409d` under `crates/emaki-gpui/src/kit`. The history contract comes from `rich_editor.rs`, interaction and input-client behavior from `rich_editor/view.rs`, and the Readline profile, clipboard and range rules from `input.rs`. Local dependencies are `rich_commands` (rc), `rich_layout` (rl), `rich_paint` (rp), `rich`, `document`, `typography`, `vim` (only its Unicode word and whitespace tables for Control-W), Gekko `window`, `metal`, `ime` and Darwin Metal. This document specifies future implementation and acceptance criteria.

## Public contract

Import `re "../rich_editor"`. These are signatures with bodies and private fields omitted. Zero-initialize owners. A headless client needs no Metal device for dispatch, layout or queries.

```odin
package rich_editor

Panel :: struct { /* private */ }
Error :: enum u8 {
    None, Invalid, Closed, Busy, Overflow, Allocation, Clipboard,
    Command, Layout, Stale, Native, Paint, GPU,
}
Viewport :: struct {
    bounds, clip: metal.Rect,
    metrics: window.Metrics,
    focused: bool,
}
Style :: struct {
    font: typography.Text_Style_Spec,
    font_key: u64,
    wrap: bool,
    cursor: rl.Cursor,
    foreground, caret, composition: rp.Color,
    gutter: rp.Gutter,
}
Clipboard :: struct {
    user: rawptr,
    read: proc(user: rawptr) -> (value: string, present, ok: bool),
    write: proc(user: rawptr, value: string) -> bool,
}
Kind :: enum u8 {
    Key, Insert, Down, Drag, Up, Scroll, Select, Mark, Commit,
    Unmark, Cancel, Toggle_Style, Align, Insert_Element, Invalidate,
}
Event :: struct {
    kind: Kind,
    key, text: string,
    mods: window.Modifiers,
    x, y, dy: f64,
    precise: bool,
    target, relative: rc.Optional_Range,
    style: rc.Inline_Style,
    align: rich.Block_Align,
    media: rich.Media_Kind,
}
Result :: struct {
    err: Error,
    handled, changed, selection_changed, input_changed: bool,
    request_focus, redraw, submitted: bool,
}
State :: struct {
    content: rl.Content,
    history: rc.History_State,
    scroll_y: f32,
    focused, dragging, dirty, current: bool,
    generation: u64,
}
init :: proc(p: ^Panel, text: string, store: ^rich.Rich_Store,
             style: Style, allocator := context.allocator) -> Error
destroy :: proc(p: ^Panel) -> Error
configure :: proc(p: ^Panel, viewport: Viewport, style: Style) -> Result
dispatch :: proc(p: ^Panel, event: Event, clipboard: Clipboard = {}) -> Result
state :: proc(p: ^Panel) -> State
layout :: proc(p: ^Panel) -> Error
view :: proc(p: ^Panel) -> (rl.View, bool)
length_utf16 :: proc(p: ^Panel) -> uint
selected_range :: proc(p: ^Panel) -> rc.UTF16_Range
marked_range :: proc(p: ^Panel) -> rc.Optional_Range
text_for_range :: proc(p: ^Panel, units: rc.UTF16_Range) -> (string, rc.UTF16_Range)
bounds_for_range :: proc(p: ^Panel, units: rc.UTF16_Range) -> (rl.Rect, bool)
character_index :: proc(p: ^Panel, point: rl.Point) -> (uint, bool)
prepare :: proc(p: ^Panel, painter: ^rp.Painter, frame: rp.Frame_Handle,
                media: rp.Media_Provider) -> (rp.Panel_Handle, Error)
frame_finished :: proc(p: ^Panel, generation: u64, success: bool) -> Error

Client :: struct {
    user: rawptr,
    viewport: proc(user: rawptr, metrics: window.Metrics, active: bool) -> Viewport,
    notify: proc(user: rawptr, result: Result),
    media: rp.Media_Provider,
}
run_window :: proc(p: ^Panel, config: window.Config, client: Client) -> (window.Result, Error)
```

An embedding parent captures state.generation at prepare and calls frame_finished once on abandonment or terminal completion. This acknowledges damage only. A stale generation returns Stale without clearing newer damage. The parent still retires painter resources independently. The window adapter does both for its own draws.

The caller owns Panel at a stable address, the free-capable allocator, immutable style backing data until replaced, and client/provider contexts through the last callback and GPU use. Init clones initial text and optional store via rc. Panel owns commands, temporary composition, workspace and plan. Event and clipboard arguments last one call. Copy clipboard reads before another callback. Query strings, content slices and views are read-only borrows until the next mutation, rebuild or destroy. No saved command slices across edits. State is valid between init and destroy. Destroy is repeatable and refuses active adapter or callback use. All operations run serially on the owner thread. Reject reentrant mutation with Busy.

## Dispatch invariants

* Configure installs a validated snapshot atomically. Bounds and ancestor clip are top-left window points. Require finite inputs, positive valid target metrics and checked conversions. Empty panel or clip suspends interaction and paint. Production resamples on resize, scale, focus and before input and draw. Effective focus requires an active window and client grant. An inside unfocused primary down requests focus. After notification resample and deliver that down once if granted. Never steal focus on hover or scroll.
* Result flags describe this call. Handled includes recognized no-ops. Changed signals visible document or rich changes, selection_changed compares directed endpoints, input_changed includes text and composition transitions, submitted means Command-Enter, and redraw requests display. Dirty persists independently until the matching frame succeeds. Notify after consistency is restored. Invalidate the native input context for selection, mark or geometry changes. Unknown shortcuts pass through. Unfocused text, key and late native deliveries have no effect.
* Command-B, Command-I, Command-U and Shift-Command-X use the same rich history as Toggle_Style for bold, italic, underline and strike. These bindings ignore Caps Lock. Option or Control suppresses the binding. Only plain Command-X cuts. Formatting consumes an empty selection without clearing redo. A failed IME commit aborts formatting before the restored selection can change.
* Use lower-case key names from input.rs. Command takes precedence for A, C, X, V, Z, Shift-Z and Enter. Shift-Command-F has no rich action. Enter and Tab insert LF and tab. Plain scalar keys insert once in headless dispatch. Native printable input comes exclusively from the text client. Route selectors and menu actions through the same commands. Control without Option maps A/E/F/B/P/N/H/D/K/U/W to home/end/right/left/up/down/backspace/delete/kill-end/kill-start/delete-word. Preserve Shift extension on movement.
* Follow `editor/editor.odin` movement over LF lines and Unicode scalars. Left/right without Shift collapse a selection toward movement. Vertical motion retains preferred scalar column across short lines, jumping to document limits beyond first/last line. Reset preference on other selection changes. Home/end stop at line edges. Shift preserves anchor. Select-all sets (0, byte length). Backspace/delete replace ordered selection or one adjacent scalar via rc.edit with Input_Type, including valid empty boundary cuts. K kills from head through line end or the following LF at end, U back to line start, W deletes the selection or skips whitespace then consumes one contiguous word (alphanumeric or underscore) or punctuation run. Use directional deletion events and rich history even for Readline edits.
* Use rc.insert, toggle_style, set_block_align, insert_element, undo and redo directly. Never mutate an underlying core document. Copy writes ordered nonempty plain text. Cut deletes only after successful write. Report deletion failure even if the external write succeeded. Paste distinguishes unavailable text from a present empty string. Missing text does nothing. Failed clipboard access or invalid UTF-8 leaves commands unchanged. Production supplies NSPasteboard, tests supply memory callbacks.
* Inside the effective half-open text clip, test visible media first and map a current ID to its U+FFFC start. Otherwise use rl.hit_test. Down sets both endpoints to the hit unless Shift retains the old anchor. Capture only on a hit. Drag retains that anchor, ignores misses and updates only the head. Up always releases. A logical focus transfer releases capture, resets the preferred column and accepts the composition. Losing key-window status releases gestures and holds the mark. The window adapter keeps accepting input-method events for a held mark. No implicit selection deletion.

## UTF-16 and native transactions

Document offsets are half-open UTF-8 byte boundaries. Keep anchor and head directed. Only order them for selection queries and replacement. Use rc conversions independently per endpoint, flooring interior scalar or surrogate positions and clamping overshoot. Select requires a target and preserves direction. Text queries return actual units and raise a reversed end to start. Bounds reject reversed requests. Check NSNotFound before adding location and length, reject wrap and invalid native scalar cuts. Missing replacement means active mark, then ordered selection. Relative mark selection is in inserted UTF-16 units.

Use `window.Config.key_mode = .Text_Client` and a class installer as in `mac/native.odin`. Bind ime.Session to the instance, wrap saved IMPs once and restore Odin context at each C boundary. Gekko's session accepts only one line. Project the admissible segment around the head with a checked document byte base as in `mac/sync`. Convert local byte ranges through that base, never add byte counts to UTF-16 units. Keep document-wide queries on Panel. For a bounded cross-line selection, the native snapshot includes both endpoints and maps explicit replacements through that same projection. Oversized selections keep the collapsed head and still route implicit replacement to the whole selection. Route multiline inserts directly through Panel and reproject. Reject explicit native ranges outside the projection. Native caret and hit hooks convert only representable offsets. Capture exact replacement before delivery, verify unchanged prefix and suffix in the changed hook and copy transient payloads. No inference from common prefixes in repeated text. Queue selector edits until the outer delivery ends. Never reset a delivering session.

Superseded: the class is installed with `ime.install_routed` and the host sets a Gekko route; no saved IMP remains. See [emaki-adopt-text-input](../../docs/migration/emaki-adopt-text-input.md).

**Cancellation policy.** Gekko cancel restores the original, whereas rc.unmark_text retains text and rc.replace_ime normally records each update. Keep the committed rc owner untouched during preedit. Make an isolated rc preview from the public text, spans, blocks and elements via rich.store_restore and rc.init, preserving directed selection. Use rc.replace_ime on the preview for marks. Expose its content, selection, mark and layout while reporting committed history. Retain the original replacement interval and current inserted interval. Repeated marks replace the active interval. For explicit replacements inside that interval splice into its current payload and track the resulting interval separately from the new mark. For an explicit target extending beyond it, end the old composition first, then apply the explicit request in the now-current document. Report each successful boundary even if the next operation fails.

Commit applies the final payload once to the original interval via rc.replace_ime(.Commit). Unmark accepts the preview payload and directed selection. If the payload equals the original bytes, acceptance collapses the caret after the text and preserves both history stacks. An explicit insert places the caret after its inserted text. Empty mark accepts deletion. Escape or Cancel discards the preview with no history or redo loss. While marked, Command-Z cancels only the preview, places the caret at the start of its original range and preserves both history stacks. Redo accepts the preview first and then uses any remaining redo entry. With no mark, Cancel and Unmark are inert. Resolve composition before unrelated edits or pointer selection. This groups one composition into one history edit, a deliberate difference from per-update Rust history. Preview never replaces the committed store, canvas pool or history. A refused host acceptance keeps the preview and aborts the dependent clipboard or pointer action. Workspace pane transfers can also be refused before focus changes. A native responder transfer that has already happened keeps the preview for a later retry. Copy every transient payload with a checked allocation before mutating: an allocation failure returns Allocation with the committed document unchanged, never an empty replacement. The preview mark is the session mark: after an explicit replacement inside the interval it covers only the new text while the interval keeps the whole replacement. A native cross-line implicit mark replaces the whole document selection through the preview and the session is rebuilt around it. Explicit native ranges are validated against the snapshot text (NSNotFound, wrap, bounds, scalar cuts) before any base arithmetic, and the changed hook verifies the unchanged prefix and suffix. The window adapter pins the panel (destroy returns Busy), calls the saved Gekko IMPs between begin and end of each delivery, and notifies and invalidates once per delivery. On native divergence discard preview and reset from authoritative state after delivery. If repair fails disable input and report Native. Reject nested mutations and detach before freeing session storage.

## Geometry, invalidation and frame ownership

1. Build with rl.build_commands on the active owner. Derive local integer viewport by flooring available positive point extents after the optional left rp.GUTTER_WIDTH inset. Set wrap width to text width. Supply fresh selection, byte mark, revision, scroll, wrap, font key and host content key. Advance a checked generation on any visual change including format-only undo, preview replacement, selection, focus, font/style, media invalidation, bounds, clip, metrics or scroll. Reject exhaustion before mutation. Never key solely by revision. Current means the generation matches, the full viewport snapshot matches and rl.is_current succeeds. Invalidate immediately. Failed build may preserve old slabs but cannot authorize them. Pure queries miss when stale. Input requiring geometry and native hooks call layout synchronously first and fail closed on error.
2. Wheel inside panel subtracts dy in points for precise events or dy times resolved line height otherwise. Accumulate fractional positions. Clamp to [0, max(0, view.total_height − viewport height)] after reflow. Explicit wheel cancels pending reveal. For editing, selection movement and composition reveal the head using the full owning row, including offscreen rows. Move minimally to fit, top-align an oversized row. Rebuild once at corrected scroll before publishing. Never apply scroll again in queries or paint.
3. Subtract panel origin once for local hit testing. Use rl.ime_bounds_window with that origin and rl.character_index_window with the same transform, subject to media precedence and ancestor clipping. Return first visible fragment or miss. Report actual covered endpoint from that fragment. Screen conversion follows mac/geometry.odin through view, window and screen with the correct flipped axis and inverse for hits. AppKit uses points at both scales. Only Metal converts edges using actual pixel dimensions per axis.
4. Prepare requires current view and matching target. Supply rp.Panel_Params with panel origin, bounds, clip, matching keys, gutter, colors and borrowed media. Hide caret on blur with transparent color. Use native selection backgrounds and segment classes derived from layout size fragments and justification by line and segment. Do not infer selection provenance from color. rp.prepare_panel copies draw data. Provider receives raw slot and clip, borrows the encoder and restores state. Client retains any GPU resources through completion. Callback failure poisons the frame.
5. Follow drawing_window and diagram_window draw/lifecycle separation. The parent owns Gekko renderer, text painter, rp.Painter and stable completion slots. Production borrows window.Frame command buffer, pass and color attachment. Reserve a free slot before work. Share the same begin_frame, prepare, create encoder, set pixel viewport, encode_panel and endEncoding path with offscreen tests. End any created encoder exactly once. Abort open/poisoned work only when execution is ruled out. Defer with window.defer_frame on transient capacity pressure and request display on retirement. Permanent failure rejects draw. Gekko alone presents, commits and releases window frames.
6. Distinguish encoded from submitted. Gekko can abandon after draw returns true. Attach a completion block before returning, record frame.sequence and generation, and keep the open frame pinned. Reconcile on the owner thread outside draw against window.gpu_snapshot submitted count after the cycle. Abort proven abandoned open handles. For confirmed submissions transfer pins with rp.submit before processing any completion. This delayed bookkeeping relies on the current allocation-free ledger transfer and uninterrupted open pins. Offscreen parents control commit and submit immediately before it. Never complete an uncommitted token. GPU callbacks publish only terminal status to stable slots. Service on the owner thread, complete once on success or error, reject stale slot generations, retain damage on failure and clear only matching successful damage. Drain during close and after run returns. If completion is uncertain report failure and retain reachable storage until safe. Release resources in reverse initialization order.

## Proof and replay obligations

In `proofs/Editor.lean` model a list of positive (byte width, unit width) scalar pairs and its prefix lattice including zero. Prove by induction that the greatest prefix at or below a clamped request exists uniquely, is monotone, and converts back to the floored request in either direction. Derive exact boundary round trips, idempotent endpoint normalization, ordered min/max containment, preservation of anchor on extension, collapse on ordinary click and bounded cursor after prefix + insertion + suffix. Prove projection translation and inverse on bounded local offsets. State machine-width preconditions explicitly. No sorry, admits or new axioms. UTF-8 decoding, overflow guards, floating geometry, native calls and GPU lifetime need separate tests.

In `editor.qnt` record op = "init" then every action and all its inputs in the post-state. Bound text to a small scalar alphabet including LF, Japanese and a supplementary scalar. Model focus, directed endpoints, preview and original, history, clipboard outcome, hit/miss, capture, scroll/reveal, generation, layout publication, dirty state, frame phase and failure. `safe` requires scalar cuts, bounded selections and scroll after layout, focus for capture/mark, exact cancel restoration, no preview commit on undo, no stale geometry use, unchanged commands on rejected input and at most one retirement per submission. Include named `ime_cancel_run`, `ime_commit_undo_run`, `ime_undo_preview_run`, `equal_reconversion_run`, `shift_drag_blur_run`, `clipboard_failure_run`, `scroll_reveal_run`, `stale_layout_run` and `abandon_retry_run`.

`replay/main.odin` decodes Raven ITF inputs and drives actual panel transitions, deterministic clipboard and production frame accounting with injected outcomes. Map symbolic hits to fixture coordinates from actual layout. Compare actual text, endpoints, UTF-16 ranges, mark, history depths, capture, focus, scroll, freshness, damage, result flags and frame obligations after init and every step. Never copy expected outputs into actual state. Reject malformed rows and unknown actions. Copy retained borrows. Mutate expected fields to require failure. Preserve first divergence, seed and minimized trace under .raven, promoting only reviewed regressions to target tests.

## Acceptance matrix

| Exercise | Required observations |
| --- | --- |
| Headless keys and clipboard | Shift reversal, LF edges, preferred column, emoji deletion, Readline punctuation, empty and failed paste, failed cut, command submission and no double insertion. Undo/redo restores rich spans and marker IDs. |
| Offset boundaries | Empty, A😀日, combining text, reversed requests, surrogate interior, max uint, missing and overflowing native ranges. Compare against independent scalar prefix counts. |
| Real offscreen Japanese IME at 1× and 2× | Drive actual Gekko session hooks through the production transaction path on a later line after emoji. Mark に then にほん, select within it, commit 日本, undo/redo, unmark, cancel over reversed styled selection, blur and reject late input. Check text, history, selection, actual ranges and caret after each step. No GUI or synthetic replacement for the session. |
| Real offscreen Metal at both scales | Use native CoreText plan and real painter on BGRA attachment. Read back after successful terminal status. Check Japanese ink, marked underline, selection, caret, media callback crop and untouched sentinel outside fractional clip at nonzero origin. Compare independent point/pixel edges and inverse hits with scroll and gutter. |
| Interaction and freshness | Click marker and row, Shift-drag across wraps, release outside, lose focus, wheel to limits and reveal after typing. Before rebuild require misses after alignment-only change, selection, unmark, origin-only move, scale swap, resize, failed reflow and identical revision preview changes. |
| Lifetime and faults | Inject allocation failure at each stage, reentrant callback, clipboard refusal, session repair failure, poisoned encode, attach abandonment, delayed and reversed GPU completions, duplicate token and close under load. Repeat init/edit/layout/paint/destroy. Require zero tracked leaks, bad frees, live pins and outstanding native objects after drain. Missing Metal or skipped tests cannot pass. |

## Planned foreground verification

Run from repository root after implementation with an exit-status check after each command. Use a fresh .raven directory per run, redirect each command's combined output to its own complete log there and record exit status and absolute path. Failed, truncated or unfinished runs do not count. Coordinator owns mise integration and the full suite.

```sh
d=$(mktemp -d .raven/rich-editor.XXXXXXXX)
odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/default"
odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/speed"
.raven/raven lean prove odin/rich_editor/proofs/Editor.lean
.raven/raven quint check odin/rich_editor/editor.qnt
quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
odin build odin/rich_editor/replay -vet -vet-packages:main -out:"$d/replay"
"$d/replay" "$d"/*_run.itf.json
RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345
```

## Document snapshots

Call `save_document` on the owner thread after dispatch or inside the
submission notification. The caller owns a zero or previously encoded
`rich_codec.Encoded` and a free-capable allocator. A successful call replaces
that encoding without changing selection, history or layout generation.
`rich_codec.json` borrows the result until replacement or
`rich_codec.encoded_destroy`. The result may outlive the panel.

An active composition or reentrant edit returns Busy. A rejected call or a
codec error leaves the last successful encoding intact. Loading a document
requires a detached panel. See the [macOS example](../../examples/rich_editor/README.md).

### Plain source shortcut policy

Use `init_source` for a UTF-8 source window. It creates a text-only panel
and consumes inline formatting commands without creating unsavable styles.
Command-S and Command-Return send a single `Result.submitted` notification
when the panel has focus. With a live mark, they first commit the preview and
move the caret past the committed text. A failed commit suppresses submission
and keeps the preview. Modified variants pass through. The client owns storage
and conflict handling. Rich panels that enable the save shortcut use this rule
too. Select All preserves marked text and its selection in every panel.


## Pipe tables and editor geometry

A source panel budgets its cache from text bytes and grows it after edits. Geometry changes can refresh retained no-wrap text when style, placement origin and document inputs remain eligible.
