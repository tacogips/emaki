# Inline video in the workspace Rich pane

Revised after Neon requested changes. Awaiting approval. Source review only. The proposed GPU handoff, proofs, replay and native behavior remain unverified.

## Evidence and scope

At Rust revision `6937479572a8e8fa83aecd514469fa73a44d409d`, `crates/emaki-gpui/src/main.rs` accepted a separate file and optional video. In `app.rs` Rich inserted two custom PDF references (pages 1 and 99) then called `insert_video(path, None)`. Under `kit/rich_editor`, the view issued an element command and blocks retained video entities by ID, rebuilt on source or poster change and removed absent videos. Left down on the 18 px bar clamped the fraction of full width and truncated duration times fraction. The media view toggled playback. Preserve the editable block and transport semantics. Leave the Rust picker, FFmpeg, poster UI and exact styling out of scope.

Today `consumer/inputs.odin` supplies five panes. Interactive startup can substitute demo Rich and Document content and append Reader and Catalog. `rich_init` initializes plain or PDF-aware content. The strip calls prepare and encode_panel inside an open encoder. The editor test already attaches a real session, dispatches Insert_Element and reads decoded regions separately. Plain prepare bypasses the ordered video wrapper. The host's ordered draw paints matte and controls. Neither path alone puts decoded pixels in the workspace.

## CLI and mount

Document `workspace --video /absolute/clip.mov --focus Rich notes.odin` and the same invocation with `--offscreen`. Parse one borrowed `--video PATH` before `--` in consumer/options. Preserve literal FILE after the delimiter, one positional source and its 16 MiB UTF-8 reader, default Vim, exact focus, Canvas alias, unknown-title fallback, ordinary startup and every no-video mode. Never force interactive focus. Reject video with smoke or offscreen Reader/Catalog (dedicated book driver) in either order. Interactive Reader/Catalog keep the PDF demo. Other offscreen focus choices start normally then navigate to Rich.

Usage errors exit 2 for duplicate, missing, empty or option-like values, bad UTF-8, NUL, over 4096 bytes, relative, URL, double-slash, playlist or non-MOV/MP4 paths. Use the existing local path gate and ASCII case-insensitive suffix. Before mounting, open the path with `O_NOFOLLOW` so a symlink in the final component fails. On that descriptor require a regular file on a filesystem with `MNT_LOCAL`. Symlinked ancestors such as `.raven`, `/tmp` and `/var` stay valid. Hand the unchanged path to AVFoundation. Assume the file and mount stay stable during playback. Missing or unreadable input exits 1. Report asynchronous probe or decode failure through the failed block and diagnostic. Offscreen must fail nonzero. No discovery, retries in a loop or bundled media.

Support only self-contained unprotected H.264 first video track per [formats](../../media_playback/formats.md) on macOS. The extension cannot certify the codec. Keep AVFoundation native preference and RGBA fallback, rotation, default rate and 64 MiB packed frame ceiling. Ignore audio. No new codec policy, decoder or seek index. Seeking can scan from the start.

Add a zero-default Rich-only opt-in via workspace configuration. Copy the validated path before argv expires. Keep one stationary owner per mounted Pane_Box, including during retirement. Initialize the normal panel and demo first. Attach editor_video.Host before layout with a persistent thread-safe allocator. Reject setup failure and unwind acquired resources in reverse order. Preserve the original panel, IME bridge, event dispatch, wheel, selection, clipboard provider and edit history.

### One-time insertion

`rich_editor.dispatch` gates `.Insert_Element` on `p.focused` and `.Select` on focus or grant. Neither holds during `rich_init`. Insertion is therefore staged for the first successful `rich_configure` with real window metrics, whether or not the pane is focused. Never synthesize metrics.

1. Record the selection. Call `rich_editor.configure` with the real viewport and only `focused` set to true. This changes panel state alone and leaves strip focus and first responder unchanged.
2. Select the end of the first committed line. Dispatch one Video `.Insert_Element`. Require `changed` and find the one new element ID by comparing elements before and after.
3. Restore the recorded selection, shifted if it followed the insertion point. Reconfigure with the real `pl.focused`. Settle every result so an attached IME bridge synchronizes.

The text and PDF markers remain. The video is visible in an unfocused Rich pane. A latch set before step 1 prevents reinsertion by any later layout. A failed step fails the mount. Undo removes the insertion and redo admits a fresh binding. Never retain a borrowed element.

## Publication invariant

A visible movie frame requires a successful matching capture, a current placement token, an eligible region receipt and a command that Gekko commits. Match workspace lifetime, pane key and incarnation, renderer, target metrics and revision, strip placement and clip, host lifetime, binding, panel generation, capture serial, request and full display stamp. Reject stale or exhausted identities without wrap. Revocation removes publication rights immediately. It never cancels retirement obligations.

Keep Darwin integration in `workspace_host/video`. Only its value decisions go in a portable subpackage so replay avoids Cocoa, Gekko and AVFoundation. Workspace owns strip callbacks. Keep handles private and avoid imports back into workspace. Reuse editor_video's projection, session, video_source bridge, region and control math. No second Movie, worker or raw Metal. Do not change strip_window, rich_editor, editor_video or lower layers.

### Two independent GPU paths

The scratch capture has its own command and never touches `sw.Host.slots`. It exists only to obtain a placement token. Its pixels are never shown.

The visible movie has no producer of its own. It is appended to the command that already carries the strip slot, so window-sequence reconciliation and slot completion describe both. No surface is composited and no Ticket_Slot is encoded twice.

### Draw gate

Before `host_begin_attempt`, and after the existing drain and reconcile, the draw asks the mount in this order.

1. A pending capture or unretired region defers the frame with `host_defer_frame`. No strip slot is reserved. Mark a redraw as owed.
2. Otherwise, if the strip is not animating and the last placement matches current metrics, run `rich_configure`. If visible video has no current token for this generation, request and stamp, start one capture and defer.
3. Otherwise draw normally.

Step 2 defers at most one consecutive draw. The next draw proceeds with the matte even if continued input made the token stale again. A failed capture or encode is not retried for the same generation, request and stamp. Deferral delays other panes by one capture or one frame.

A deferral does not set `retry_display` itself. The mount sets it once when it becomes idle with a redraw owed, so waiting causes no wake loop.

### Scratch capture

Use a dedicated Gekko surface compositor and full-window target, one dedicated rich_paint painter and one dedicated `pb.Bridge` for PDF fallback pins. The two `b.embeds` bridges stay with the two strip slots.

`surface.begin` returns an encoder and texture but no pass. Call `surface.end_attach`, which ends that encoder. Then create the pass with `gpu.overlay_pass(texture)` and call `encode_capture` with the returned command, that pass and a media provider backed by the dedicated bridge. Call `pb.end_media` after encoding. Commit with `surface.commit`.

Before commit, any failure aborts the painter frame and discards the producer. If encode_capture had succeeded it also calls `finish_capture` with false. After commit the completion block only stores the terminal status. The owner thread then submits and completes the painter and calls `finish_capture` once with the matching serial and handle. Keep the target and bridge until that point. A timeout releases nothing. Capture success acknowledges no workspace damage.

### Strip frame and region append

The Rich custom op keeps using `rich_editor.prepare`. Its media provider sends the video ID to the attached `panel.media_observer.draw_video` with `panel.layout_gen`, which draws the existing matte, poster and controls. All other requests go once to the existing embed provider.

After `native_encode_attempt` or `host_encode_slot` has ended the strip encoder, append the region as the last step of the draw, after `frame_end` and text client service.

1. Read `editor_video.placement`. Without a current token, keep the matte and owe one redraw.
2. Check foreground overlap against the slot list, looking only at items after the Rich pane's custom item. For a later quad use its bounds intersected with its clip. For a later text draw use the sprite rectangle from baseline, offset, size and scale, intersected with its clip. For a later custom op use its recorded clip. Round outward to device pixels. Any intersection with the content region clip suppresses the movie for that frame.
3. Call `encode_region` with the window command and its color attachment, which the strip clear and store have initialized.
4. Require an eligible receipt and `can_submit`. No callback runs between this check and the hook return. If a receipt exists but either check fails, abandon the whole command with `host_defer_frame`. An encode that yields no receipt keeps the matte frame.

With a mounted video, inset the Rich viewport clip by the maximum 2 point pane border so the border never counts as overlap. Without `--video` the clip is unchanged. Selection, caret or composition marks that the Rich panel draws over the video rectangle are covered by the movie frame.

### Retirement

The mount records one region handle with the strip slot's physical index and incarnation. When both match, `rich_retire_proc` passes its existing `ticket_observation` outcome to that record.

| Outcome | editor_video reports |
|---|---|
| Discard, proven never submitted | Discarded |
| Success | Submitted, Completed, then poll_region |
| Failure | Submitted, Failed, then poll_region |

A poll that returns Busy stays recorded and is retried in service. Gate step 1 allows at most one region across both strip slots, matching the bridge capacity of one. An ineligible receipt is resolved only by Discard, which append step 4 ensures by abandoning its command. A retired receipt that is not publishable owes one fresh frame.

The consumer's offscreen capture calls the same public gate and append procedures around `host_encode_slot`. It appends before its readback staging and retires through `host_complete` and `host_reconcile`. It has no separate video path.

Implementation must first show on real commands that `host_defer_frame` after the strip encode abandons the command and reconciles the slot, and that the region draw preserves every strip pixel outside its clip. If either fails, return for review before changing a render layer.

### Memory and scheduling

Allow one capture target of at most 64 MiB BGRA per mount with checked products. Above that limit keep the matte and report a diagnostic. Defer resize and release until the capture is terminal. No CPU movie copies.

Use the workspace paced service and unattended equivalent. Add mount demand to `service_needed`. Reevaluate it after layout, input, native delivery, draw and retirement. Pump `editor_video.service` once per eligible turn outside busy callbacks, and only when no capture, region or owed redraw is pending, so a presentation gets a chance before playback advances. A service change to visible video calls `host_damage`. Keep draining hidden owners, which owe no redraw. With no pending retirement, require zero media ticks and redraws for a settled pause, Ready, Ended or failed idle slot. Preserve independent wheel and IME wakes. Focus first, then plain control down. Keep modified clicks and composition on the editor path. Transport changes no text, selection, history or marked text.

Invalidate on edit, focus or geometry change, retarget, removal and close. Reuse unchanged identities only after reconfirmation. Replace via guarded document load, including identical reload, never by mutating a borrowed row. Reject copied owners, wrong thread and reentry.

### Teardown

Stop admission on close. Pane retirement reports not ready while a capture, region or `editor_video.close` is Busy, and service retries it. The native close hook has no later service turn. It drains and reconciles the strip slots, waits for the capture, then retries `editor_video.close` on the owner thread with a 5 second bound. A timeout takes the existing fatal close path and keeps owners alive. Release renderer-specific bridges before the renderer goes, then the painter and surface, then the panel after IME retirement. Completion callbacks signal only.

## Acceptance after approval

### Proof and replay

* Prove in local proofs/Verified.lean that a checked nonzero UInt64 epoch advanced on each invalidation strictly increases until exhaustion, exhaustion permanently denies publication, and no earlier ticket can pass the publication predicate after invalidation even with reused slot and ID. Include close and outstanding-debt preservation. No admits or new axioms. Execute exported fixed-width raven_ decisions after one initialization, inspect generated bindings and compare production vectors at zero, one, maximum minus one and maximum. Separate ABI and GPU assumptions from the theorem.
* Model mount, demand, gate deferral, capture, capture terminal, strip reserve, append, commit, abandon, terminal, poll, release, invalidate, Busy and close in Quint. Record init and all operation inputs in post-state. Check invariants and replay directed traces plus seeds 17, 83 and 211 from an importing Odin package through the same public decisions used by production. Compare authority, debts, wake, effects, errors and counters initially and every step. Expected fields never drive actions. Check typed codegen drift. Include abandoned window frames, a capture pending while both strip slots are occupied, reverse completion, stale success after seek or replacement, duplicate release, paused idle, saturation and close during capture. Mutate freshness, early release and idle wake separately in isolated copies. Require specific behavioral failure, restore byte-for-byte and pass the same controls. Shrink deterministic divergences with the compiled runner and retain confirmed regressions under tests.

### Consumer and native evidence

* Build and execute the shipped consumer and importing tests in checked debug and optimized speed modes. Test both option orders, delimiter, exact bounds and malformed paths, a symlinked final component, a symlinked ancestor, missing file, corrupt local movie, default pane and PDF combinations, code input and focus. Keep existing no-video gates intact. Drive actual unattended Cocoa callbacks and Gekko strip submission with private clipboard, no activation, OS events or visible window. Check insertion into an unfocused pane, no reinsertion after layout, both the window and offscreen append paths, strip pixels outside the region, suppression under later foreground, IME commit/cancel, text editing, undo/redo, PDF siblings and navigation away and back. Distinguish direct host tests from Cocoa delivery and interactive use.
* Generate only private fixtures with media_playback/fixture_gen. Use ten asymmetric 100 × 60 color frames at PTS 0 through 900 in steps of 100, timescale 1000, end 1000. Derive expected colors from the declared pattern and times independently. Use latest normalized sample at or before slot/rate and floor grid milliseconds. At 10 Hz expect midpoint slot 5 and final slot 9. Compare Rust quarter, midpoint and clamped endpoints with the existing million-unit rounding and full unclipped track. Test clipped misses separately. Require Ready, play, advancing stamps, Ended, restart, pause while decoding and settled midpoint seek. Retarget again before an earlier seek completes. Assert only the new request publishes. Bound each milestone by 5 seconds monotonic with paced polling and log last state. Never infer progress from sleeps. Sample final workspace BGRA inside distinct quadrants with codec tolerance and check exterior, controls, PDF and text against independent regions. Fail on matte, stale color, absent device or missing readback.
* Hold both slots, resize at fractional scale, switch focus, replace same ID and undo during pending work. Check precommit discard, postcommit stale suppression, renderer swap, busy close retries and late completion. Inject allocation failures at ownership transfers. Record high-water bytes, steady paused wake and allocation deltas, bounded churn, balanced leases, commands, tickets, painters and workers with tracking allocator and Metal validation. Require zero outstanding ownership on successful exit.

### Boundaries and evidence

* Check external visibility, direct Darwin imports, compiler closures before and after with the emaki collection and linked dependencies. Require editor_video in the mounted consumer, forbid platform imports in decisions and fixture_gen or test files in production. Preserve existing offscreen dependencies. Keep new tests under tests/workspace_host/video and proof/model sources beside the owner.

Only after approval add the standalone mise task and short README usage. Leave existing tasks and aggregate untouched. Resolve the odin_paths root before HOME changes, isolate TMPDIR, TMP and TEMP in a private run, clean only that run and use private .raven storage for media, binaries, traces and complete logs. Coordinator owns `git diff --check HEAD` and `mise run --jobs 1 verify:workspace-video` with pinned tools. Record final status and complete log path for each check. Missing or incomplete evidence fails. Integrated verification runs separately. No live UI or user movie will be tested.
