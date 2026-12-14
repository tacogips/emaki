# Drawing window contract

Design only, session 69. Target Odin dev-2026-12 on 64-bit macOS with AppKit and Metal. The future `odin/drawing_window` package owns one window session. Its `app/main.odin` parses arguments and runs the session on the main thread. Keep proof, model, replay and tests in this target. The coordinator owns mise integration, GUI execution and full-suite verification. No sibling, vendor, dependency or task changes.

## Reviewed boundaries

The reference is `git show 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/draw_canvas.rs`. Preserve gesture conversion, focus, topmost selection, one edit per valid release, preview, palette, history and read-only navigation. Use the available viewport below the controls in place of the embedded 240-point panel. Existing Text shapes render and can be selected. Text creation, moving shapes, canvas switching, rich text editing, export, autosave and Save As are out of scope.

* [drawing](../drawing/drawing.odin) owns shapes and history. [drawing_input](../drawing_input/input.odin) owns gesture semantics, camera and commands. [drawing_view](../drawing_view/design.md) and its [frame implementation](../drawing_view/frame.odin) own canvas paint, including selection, grid and preview.
* [Gekko hooks](../../vendor/gekko/window/types.odin), [dispatch](../../vendor/gekko/window/session.odin) and [backend](../../vendor/gekko/window/backend.odin) own the native window, renderer, drawable, pass, presentation, commit and shell drain. Follow [diagram host](../diagram_window/draw.odin), [deferral review](../diagram_window/review.md) and [file transaction](../diagram_window/file.odin) for local adapter patterns. Use on-canvas controls and the rich document format here.
* [rich_codec](../rich_codec/codec.odin) owns read-only decoded rows and serialized bytes. [Codec oracle](../../tests/codec_oracle/main.odin) demonstrates independent restoration. [Drawing roundtrip](../../tests/drawing_roundtrip/main.odin) demonstrates the borrowed encoder and pixel comparisons. Extend their single-canvas cases to multiple owners and asynchronous completion.

## Frozen command line

```text
drawing-window [--read-only] [--file FILE]
drawing-window --smoke
drawing-window --smoke --file .raven/drawing-window-smoke/fixture.json
```

Interactive options may appear in either order, once each. FILE is one nonempty UTF-8 argument immediately following the flag, with no leading dash (use ./ for such names). Smoke accepts only the two literal argument lists above in that order. Reject duplicates, unknown switches, positional arguments, missing values and invalid combinations before IO with usage on stderr and exit 2. Exit 1 with diagnostic on load, safety gate, initialization, native, GPU, teardown or smoke failure. Exit 0 on normal clean or explicitly discarded close, or verified smoke success. A recoverable interactive Save failure stays visible in the open editor.

No file means an in-memory demo, with no implied path. Use canvas 1 titled Demo, identity camera, one blue line ID 1 from (16,16) to (96,16), empty history via canvas_restore, default Pen, Cyan and 2.5 width. Show “Demo · changes are temporary”. Save is disabled. File mode needs an existing readable emaki-doc-v1 with at least one canvas. Bind array index zero regardless of ID or media references. Fail before window creation on invalid input, unsupported first camera or failed restore. Never fall back to demo, create a missing document or retain save authority after a failed load. Read-only allows safe viewing of decodable noncanonical files with a supported first canvas. Disable all edit and Save routes for the entire run.

## Reviewed invariants and ownership

1. **One writer.** Allocate a stable zeroed Host with a reclaiming allocator through shutdown. Keep the original bytes, file identity, pinned directory, basename and decoded Doc_Envelope alive. Allocate a fixed-length, zeroed Canvas_Doc array once. Deep-restore every row with canvas_restore(id, title, camera, shapes) in original order. Count initialized owners for rollback. Bind exactly one drawing_input.Controller to &live[0] at its final address. All subsequent mutations pass through dispatch. Never mutate a codec view, shallow-copy owners, resize live storage or rebind during Save.
2. **Full document.** For encoding take a fresh borrowed Doc_View of the envelope and substitute only its canvases slice with live[:]. Retain doc_format, language, text, spans, blocks, elements, every other canvas, all titles, IDs and shape order. Avoid rich store normalization. Check initial clone encoding against the original envelope encoding. Decode every proposed output into an independent scratch owner, require stable re-encoding and compare persistent fields including float bits with the intended view. This catches unreadable output even if encoding succeeded. Destroy scratch and Encoded owners only after consumers finish or copy their bytes.
3. **Content and damage differ.** Dirty means current persistent bytes differ from the clean canonical snapshot. Recompute on Changed and on actual camera changes in editable sessions, including pan and zoom that only emit Redraw. Undo back to saved content clears dirty. History depth, next ID, selection, tool, style and preview are transient. Encoding failure conservatively protects the edit as dirty. Read-only camera changes stay local and never grant write authority. Demo edits also require discard confirmation.
4. **Serialized authority.** Only a live main-thread operation can dispatch, save or prepare. Consume each result once. Failures preserve the controller's pre-state. Explicitly cancel a failed release to avoid stranded capture. During nested callbacks coalesce latest metrics, damage, blur, cancellation and close intent. Suppress nested actions, drain pending changes after unwinding and defer nested draws. No callback retains an NSEvent, controller path, preview or borrowed draw arguments. Use correct C calling conventions, restored Odin context and balanced autorelease pools.
5. **Publication.** Demand is a checked increasing u64 damage serial. A frame stamp includes demand, binding, content and UI revisions, metrics revision, viewport, clip, camera and target. Prepare from one snapshot. Publish prepared only on success and encode only an exact current match. Acknowledged demand is monotone, at most demand, and advances only from a matching successful committed completion. Earlier completions cannot clear newer damage. Save baseline advances only on verified replacement. Neither publication implies the other.
6. **Conservation.** Two fixed slots bound outstanding buffers. Created tickets equal retired tickets plus live nonzero submissions. No duplicate, stale, failed or early notification releases a newer incarnation. No frame, painter, toolbar resource, callback block or owner is destroyed while reachable by pending work.

## Input, layout and unsaved close

Start at 1100 × 720 logical points. Use one layout for paint, hit testing, controller Set_Bounds and smoke. Render actual Gekko text over contrasting quads with visible pressed, selected and disabled states. Show color chips with names, active tool and color, current width, zoom percentage, mode, modified indicator and actionable errors. Wrap controls in order on narrow windows, set a usable minimum content size and clip to the current target. Reserve the remaining positive rectangle for the canvas. Use half-open cells and canvas bounds. A zero canvas clears bounds and cancels capture. Keep available controls drawable.

| Input | Required effect |
| --- | --- |
| Select, Pen, Rect, Ellipse, Line, Arrow | Set_Tool, highlight the actual document tool. Select hits topmost on down. Blank clears selection. |
| Cyan, Green, Red, Width -, Width + | Set_Color or Toolbar Thin/Thick. Use controller colors and ±1 clamp to 1…20. |
| Undo, Redo, Cmd-Z, Cmd-Shift-Z | Toolbar Undo/Redo. Reflect history availability. Only actual traversal changes content. |
| Zoom -, Zoom + | Toolbar Zoom_Out/In, ±0.2 clamped to 0.2…4, also in read-only. |
| Primary canvas drag | Dispatch Down, token-matched Move on Drag, Up with final sample. Continue outside canvas through release. Never route that release to a button. |
| Space + primary drag | Map to Middle for pan, including read-only. Latch route at down through up. Gekko exposes primary pointer only. Ignore unrelated hover and scroll. |
| Save, Cmd-S | Same explicit guarded transaction. Disabled for clean, demo, read-only, busy, captured or uncertain state. |
| Escape, focus or capture loss | Cancel or Focus_Lost, clear pressed control, token and Space state. Ignore orphan continuations. |

Use top-left logical coordinates directly after finite and range checks. The controller subtracts bounds origin. Apply Request_Focus to the view and Redraw to demand. A toolbar down captures only its button and activates once on same enabled up under unchanged layout. Suppress key repeats and unrelated modifiers. Resize cancels outdated presses and gestures. Read-only blocks selection too.

Guard native close **before** Gekko's windowWillClose notification. Install a session-local forwarding window delegate for windowShouldClose and an application termination guard, preserving existing delegate behavior and releasing the proxy after Gekko detaches it. Route Cmd-W, Cmd-Q and host close through the same decision. Fail initialization if protection cannot be installed. Cancel active preview. Veto dirty close and present Cancel (default), Discard and, only when authorized, Save. Schedule the decision outside nested callbacks. Run the explicit Save choice after leaving the decision callback. Save must succeed and leave that same revision clean before closing. Failure or cancellation keeps edits. Discard requires explicit choice. No implicit writes on close, termination, failure or teardown. Forced process death or fatal shell failure cannot guarantee recovery.

## File authority and replacement

Open relative to retained directory descriptors, reject symlink traversal, special files, hard links and unsafe names. Use nonblocking no-follow opens, fstat before and after a bounded exact read, EOF check and pathname revalidation. Enforce codec limits including 64 MiB input/output before allocating or narrowing. Record device, inode, ownership, mode, link count, size, high resolution change and modification times and exact raw bytes. Exclude access time.

Writable admission requires a lossless round trip. Compare source and codec re-encoding byte for byte after removing only JSON whitespace outside quoted strings with escape tracking. This conservative rule rejects unknown or duplicate fields, omitted defaults, reordered keys, alternate escapes and numeric spellings that would be rewritten. Explain the refusal and offer reopening with --read-only. Retain raw bytes for conflicts even when whitespace differs. Never silently drop extensions. A successful save writes the compact codec representation.

1. Preallocate the proposed verified bytes and next baseline. Check live write authority, parent identity through the original path, safe metadata, current identity and exact baseline bytes. Reject unsupported ACLs, flags, attributes or ownership/mode changes that replacement would lose.
2. Create an unpredictable exclusive 0600 sibling with openat. Loop on short writes and EINTR, fail on zero progress, preserve supported permissions, sync and check close. Verify staged identity and contents and repeat the entire destination guard immediately before same-directory atomic renameat. Never truncate the destination. Remove only a still-owned temporary on precommit failure.
3. Sync the parent, reopen and verify installed staged inode, metadata and bytes before publishing the next baseline. Conflict or precommit error leaves edits and baseline intact. Any uncertainty after rename marks dirty, disables further writes and warns that disk may have changed. Never blindly roll back. Document the residual race between the final guard and rename against an uncooperative concurrent writer. Rename alone provides no compare-and-swap. Assume a trusted directory and serialized writers for this interval.

## First resize, encoding and retirement

Initialize controller, empty layout, slots, renderer-dependent path and text painters, close guards and main-loop service timer before accepting display. Treat the first metrics sample as new even when dimensions equal configuration. Resize only publishes layout and requests damage. Never synchronously draw, resize the native view, pump events or change title recursively inside resize. Coalesce repeated identical samples. Apply the latest valid revision before hit testing and check frame.metrics again at draw. Include scale-only and fractional changes. Suspend on transient zero size and resume on the next valid sample. Respect drawing_view limits (physical axes 1…16384, per-axis ratios 1/8…8, zoom 1/1024…256). Derive the target from actual logical and drawable sizes. Never guess backing pixels from a nominal scale.

1. At a safe outer draw entry reconcile previous attempts and drain completed slots. Reserve a free slot with fresh u64 incarnation, Gekko u32 sequence, stamp and stable callback storage. On saturation, reentrancy or transient Busy before setters, call window.defer_frame at direct draw depth and return true only if accepted. Keep damage and a timer wake armed through hook return. Gekko folds same-cycle requests into Waiting. A later tick after unwind calls request_display once capacity returns, even if occupancy fell to zero during unwind. No spin or unbounded queue.
2. Prepare toolbar quads and glyph resources in that slot. Call frame_prepare on its stable drawing_view.Frame with shared Painters, &live[0], synchronous optional preview, current camera, absolute canvas viewport and clip, full paths.Target. Drop borrows immediately. Require exact stamp, attachment device, BGRA8Unorm single-sample 2D target and dimensions. Allocate completion block before encoding. Clear supplied pass, open one render encoder on the borrowed command buffer, set full pixel viewport and default raster state, call frame_encode with the actual color texture and identical target. Paint toolbar with Gekko metal/text under its own clip and explicit state. End encoding once on every path that opened it.
3. Record every returned nonzero Submission **before** inspecting error, including late emit failure. Zero ticket creates no frame_done debt. Even toolbar-only work owns its buffer resources. Reject failed draws and retain any debt until proven abandonment. Attach the host completion handler before returning success. Never commit, present, wait on, release or retain borrowed native frame objects. Use Free → Reserved → Encoded → Submitted → Free, with rollback before encode and retirement on proven abandonment.
4. Gekko can abandon after successful draw. Only after the decision, at next draw entry, safe timer tick or close, compare sequence to gpu_snapshot.submitted. A decided attempt beyond submitted was discarded. Retire it without acknowledging damage, before sequence reuse. A committed buffer needs its own terminal callback even if shell completion counts advanced. Callback reads Metal status and release-publishes terminal success/error as its final access to stable incarnation-specific storage. No host mutation or allocation there. Main thread acquire-loads and matches identity, including completion preceding reconciliation. Call frame_done exactly once per debt on terminal success, error or irrevocable discard. Release block and toolbar storage before slot reuse. GPU error is sticky and stops the run.
5. On stop reject ingress and retries. Invalidate timer, release its block outside its callback, restore application hooks and respect Gekko's already detached window delegate. In close reconcile and drain host completions independently of shell drain. A deadline is a failure, never evidence of completion. Pin unresolved callback storage and all reachable resources through process exit. Normally destroy idle frames and toolbar payloads before painters and renderer return. After run destroy controller before live canvases, then envelope, baselines, descriptors and Host. Unwind partial init once in reverse acquisition order even if no close hook ran.

## Frozen host smoke protocol (coordinator only)

Run from repository root in a foreground macOS GUI session. Use real Gekko AppKit backend, activate=false, no activation calls, global events, cursor motion or application-wide injection. Gekko may order the window front. Arm a monotonic 15-second watchdog before first display, cap at 96 draw attempts and fail on expiry, early close, invalid input delivery, missing evidence or GPU error. Coordinator applies an independent 30-second process timeout and treats a hang as failure. Never free a live GPU lease to satisfy a deadline.

Drive from the main-loop timer outside draw using [send_synthetic_mouse](../../vendor/gekko/window/synthetic.odin) to the real view. Accept only matching synchronous synthetic input during smoke. Require observed responder events and actual dispatch results. Click means Down then Up at the painted cell center. For each numbered phase wait for a distinct successful **nonempty canvas** completion matching that phase's final damage, metrics and state before advancing. Ignore old completions. Use logical canvas-local points offset by the actual origin.

1. Verify initial identity camera, Pen, default width, one shape in demo or zero in fixture, history (0,0) and valid first layout.
2. Request one native content resize to 1040 × 680. Require changed logical metrics, stable bounds and a completed frame at the new size.
3. Click Rect, Red, Width +. Require Rect, Red and width 3.5 with unchanged history.
4. Down at (40,48), Drag to (160,112). Require live capture and matching preview with no added shape.
5. Up at (160,112). Require one new Rect with those corners, red stroke, fill alpha 0.18, width 3.5, ID 2 in demo or 1 in fixture, history (1,0), no capture or preview.
6. Click Undo. Require original ordered shapes and (0,1).
7. Click Redo. Require identical added ID and geometry and (1,0).
8. Click Select then click (100,80). Require the added ID selected and unchanged history.
9. Fixture only, click Save once. Require verified baseline, clean status and independent reopen with the expected rectangle and preserved second canvas. Demo performs no file IO.

After the last phase request controlled close (explicit scripted discard for demo only). Require requested reason, result_ok, submitted = finished = completed ≥ phases, failed = 0, no host errors, outstanding debts or pinned resources. Print exactly one success line on stdout after teardown, with N replaced by decimal completed count. Use `drawing-window smoke ok mode=demo phases=8 completed=N` or `drawing-window smoke ok mode=fixture phases=9 completed=N`. On failure omit success, report phase, reason and counts on stderr and exit 1.

Only the coordinator may provision the optional disposable fixture. Require a fresh private directory (0700) and existing user-owned single-link regular file (0600), opened component by component from repository root without following links. Reject aliases, alternate paths, unexpected permissions or bytes before opening a window. Require this exact single UTF-8 line **without** trailing newline, and recheck original identity and bytes in the Save guard.

```json
{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"drawing-window-smoke-v1","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[],"title":"Edit"},{"camera":{"panX":2,"panY":-4,"zoom":1.5},"id":2,"shapes":[],"title":"Keep"}]}
```

No fixture creation, reset, fallback or deletion by the app. A second invocation on saved bytes must refuse. Coordinator independently parses the resulting file and compares all fields and exact expected bytes. All other file tests use unique synthetic sandboxes inside .raven, including symlink targets and conflict writers.

## Proof, model and replay gates

* `Window.lean` proves checked successor for u64 revisions/incarnations and u32 sequence, checked addition and multiplication for bounded sizes and byte offsets. For limit L require a ≤ L and b ≤ L − a for addition, a = 0 or b ≤ L / a for multiplication. Prove exact Nat result iff representable, failure before narrowing, no wrap and unchanged publication on overflow. Prove initial and inductive slot conservation, exact-stamp encode, monotone bounded acknowledgement, stale/abandoned completion exclusion, verified-only baseline change and quiet destruction. Use explicit finite bounds, no sorry, admits or new axioms. Match native zero, maximum and overflow vectors. No runtime Lean dependency. Float validation, OS races, scheduling and pixels remain native obligations.
* `window.qnt` models the pure host transitions independently with two slots, bounded counters, phase, authority, capture, dirty state, save outcome, damage, metrics, prepared stamp, deferred wake, submission, terminal status, debt and teardown. Define invariant `safe` from the six laws above, including read-only edit exclusion, dirty close veto, pinned timeout and no reuse before release. Record op = "init" initially and every action and all inputs in post-state. Include named witnesses `first_resize_run`, `preview_commit_run`, `readonly_pan_run`, `dirty_close_run`, `save_conflict_run`, `save_verified_run`, `two_busy_wake_run`, `late_error_abandon_run`, `reverse_completion_run`, `stale_reuse_run`, `overflow_run` and `close_timeout_run`.
* `replay/main.odin` accepts one or more ITF paths. Start fresh per trace, decode typed inputs only and drive production host transitions with fake IO and completion outcomes. Compare every observable including both slot identities, events, error, counts and publication after init and each step. Never seed actual state from expected outputs. Copy retained borrowed values. Fail nonzero with trace, step and field on malformed, empty, unknown or divergent input. Require all named traces and randomized replay. Tamper one expected acknowledgement and separately one slot incarnation to demonstrate detection. Keep seed, failing trace and minimized reproducer under .raven pending regression review.

## Acceptance matrix

| Gate | Positive evidence | Negative control |
| --- | --- | --- |
| CLI and load | Demo, both interactive option orders, first of multiple canvases, read-only navigation | Malformed flags before IO, absent, malformed, oversized, no canvas, invalid zoom, symlink, FIFO, failed read then Save and close leave bytes untouched |
| Ownership | Destroy or poison original input buffer, independently restore nested freehand and Unicode labels, compare addresses and original view after live edits, fail each allocation through success under tracking allocator | Aliasing, stale preview, leaks, double destruction, partial restoration and lost redo detected |
| Toolbar and capture | Every cell center, edges, wrapping, active text and chip, all tools, reversed corners, Pen samples, arrow, selection, pan, zoom, shortcuts, undo and redo | Zero-area shape, stale token, duplicate up, press outside, blur, resize mid-drag, read-only button and shortcut attempts |
| Dirty and close | Camera-only dirty, undo clean, selection clean, Save then edit, Cancel, explicit Discard, Cmd-W and quit guards | Failed Save leaves open, no write on load or ordinary close, nested close cannot bypass guard |
| Saved bytes | Compare independently authored full expected bytes on disk, decode and reopen, verify text, language, spans, duplicate blocks, media payloads, IDs, float bits and other canvases after two saves | Unknown nested key, duplicate key, lossy number, same-size changed bytes, identical bytes on replaced inode, swapped parent, hard link, metadata change, short write, sync, close, rename and postcommit faults |
| Fake shell and completion | Drive real hooks with fake backend, ledger and separately triggered per-buffer completions, saturate both slots, wake latest demand after nested resize and blur, close while busy | Missing first resize, scale-only change, stale target, zero ticket, nonzero ticket plus error, attach failure, early, reversed, duplicate and missing callbacks, GPU failure, deadline pin |
| Offscreen Metal | At 1× and 2× read back actual toolbar glyphs, active state and clipped canvas, compare base, preview, final, undo, redo and reopened pixels using roundtrip pattern | Blank toolbar, inactive highlight, missing preview, wrong attachment, busy destruction and duplicate frame_done must be detectable |
| Coordinator GUI | Both smoke forms, independent fixture comparison and interactive dirty-close review | Wrong fixture, repeated fixture, blocked responder, absent completion, stale phase, premature close and timeout cannot print success |

## Future verification

Design stage only. No builds, tests, proofs, replay or GUI runs claimed. After implementation run in the foreground from the root with configured tools. Record each command, terminal exit status and absolute complete stdout/stderr log path under .raven, plus seeds and trace directory. Poll yielded handles through exit. Missing or truncated logs, skipped witnesses and timeouts cannot pass.

```sh
.raven/raven lean prove odin/drawing_window/Window.lean
.raven/raven quint check odin/drawing_window/window.qnt
quint run odin/drawing_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345
traces=$(mktemp -d .raven/drawing-window.XXXXXXXX)
quint test odin/drawing_window/window.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
odin test odin/drawing_window -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-debug
odin test odin/drawing_window -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-speed
odin build odin/drawing_window/replay -vet -vet-packages:main -out:.raven/drawing-window-replay
.raven/drawing-window-replay "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/drawing_window/replay .raven/raven quint test odin/drawing_window/window.qnt safe 100 60 12345
odin build odin/drawing_window/app -vet -out:.raven/drawing-window
```

Coordinator only, after integration and separate fixture provisioning for the second invocation.

```sh
.raven/drawing-window --smoke
.raven/drawing-window --smoke --file .raven/drawing-window-smoke/fixture.json
mise run test
```
