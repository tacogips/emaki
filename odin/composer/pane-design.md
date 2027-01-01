# StreamComposer pane contract

Proposed for independent Neon review. All acceptance checks below are pending.

At `6937479572a8e8fa83aecd514469fa73a44d409d`, `crates/emaki-gpui/src/kit/stream_composer.rs` returns the selected Code or Rich editor’s focus handle. Render fills a column with history first and input second, both with equal flex and zero minimum height. Its two tests cover stream identity, ignored appends, empty submit and independence. Neither exercises layout or focus. Pixel rounding and AppKit refusal policy are native decisions.

[Earlier review](parity-review.md) leaves both gaps open. [Journey initialization](journey/main.odin) commits 260 and 160 points once. [Routing](native/routing.odin) picks from that scene, [rendering](native/render.odin) rejects empty panes and resize only requests paint. [Attachment](native/adapter.odin) already acquires the view, so clearing just the controller flag cannot demonstrate responder transfer.

## Production contract for both styles

- Make equal panes the normal attached adapter path. Reuse `Pane` and `sync_panes` in native. Publish one pair from current content metrics on initial layout, resize before the next event and frame reconciliation. Ignore stale revisions. Preserve host hooks and make the same update available to a host owning resize. Explicit successful `configure_routing` selects the existing borrowed scene, IDs, scale, picking and content extent across frames and resizes. Invalid configuration leaves the prior mode intact. No second scene builder or controller dependency on AppKit.
- For finite positive logical width W and height H, use full width [0,W), history [0,H/2) and input [H/2,H). Keep fractional points. Convert the shared edge once for raster coverage using actual drawable height, assigning a spare pixel to input (floor the history end). Use actual x and y ratios for text. Never multiply logical events by backing scale. Explicit scene picking keeps its own scale conversion.
- Refresh both viewport heights, padded input origin and scroll limits together. Clip backgrounds to outer panes and input ink, selection, caret and Rich panel to the six-point inset. Clamp offsets by the table below after reflow and on scroll. Measure Code rows and Rich layout at current width. Use the same offset and origin for paint, draft hits and IME geometry. Empty panes clear stale hits and metrics. Skip empty content independently, including subpixel Rich extents that truncate to zero. Keep drawable backgrounds and the other pane alive. Defer absent drawables. Geometry alone never changes focus or text.
- Use `set_focus(a, true)` as the composer's public focus request for the attached editor. Share the checked native acquisition with attach and editor Down. Require AppKit success and exact first responder identity before granting controller focus or moving selection. Preserve attach rollback and busy or detached rejection. Failed acquisition leaves logical focus off. Logical blur commits the mark and disables input. Key-window loss holds a live mark and keeps admitting its input-method messages. External responder loss blocks native edits even with a stale controller flag. Gate key, text, IME and visible caret on effective focus. History and outside presses never transfer focus. A press commits the preedit before hit testing. An unchanged reconversion places the caret after the accepted text and preserves history. A refused commit leaves the mark and declines the press. Gekko reports the end to the input method.
- Preserve [controller](controller.odin) submit eligibility, successful clear before single delivery, failure retention, independent stream IDs, targeted updates and owned snapshots. Retain IME preview, commit and cancel, stable adapter address, borrowed window and view, detach cleanup and frame retirement. No new package, dependency or change to existing signatures.

### Scroll limits

Each limit is `max(0, content - viewport)` in logical points. P is `PANE_PAD_Y`, six points. Pane heights are the unrounded `f64` values before raster snapping.

| Routing | Offset | Viewport for Code and Rich |
| --- | --- | --- |
| Equal panes | History | `history_pane.h` |
| Equal panes | Input | `max(0, editor_pane.h - 2 * P)` |
| Explicit `configure_routing` | History | `history_pane.h` |
| Explicit `configure_routing` | Input, on scroll | `editor_pane.h` without inset, as now |

In equal-pane mode, `route_scroll` and `draw_frame` use the same input formula and content height. Code content is the current engine heightmap total. Rich content is the sum of laid-out row heights at the current width. Rich layout may truncate its viewport to whole pixels, but that integer never sets the scroll limit. A zero inner height still uses the formula even when painting is skipped.

Explicit routing keeps both existing input behaviors. Wheel input uses the unpadded limit and the host content extent, subject to the existing Rich layout update of that extent. Rich drawing retains its current downward clamp against the truncated inset height. Code drawing adds no new clamp. The retained custom case with content 400 and input height 80 therefore still stops at 320.

## Independent acceptance fixtures

Run each case for Code and Rich. Assert literal rectangles, clips and observed effects independently of production geometry and pick helpers.

| Logical content | Drawable | History and input heights in points | Pixel rows per pane | Input text origin |
| --- | --- | --- | --- | --- |
| 640 × 420 | 640 × 420 | 210 and 210 | 210 and 210 | (6,216) |
| 600 × 301 | 600 × 301 | 150.5 and 150.5 | 150 and 151 | (6,156.5) |
| 600 × 301 | 1200 × 602 | 150.5 and 150.5 | 301 and 301 | (6,156.5) |
| 600 × 301 | 900 × 451 | 150.5 and 150.5 | 225 and 226 | (6,156.5) |

1. Drive production resize and routing before paint and after it. At x=20 test y=0, 150.499, 150.5, 150.501, 300.999 and 301 for history, history, input, input, input and miss. Test x=-1, 0, 599.999 and 600, negative y and y=180 (history before resize, input after). Check Down and wheel separately with both panes overflowing. Assert only the target offset moves and growth clamps both. At height 301, overscrolled input stops at content minus 138.5 before and after paint, and history stops at content minus 150.5. Assert a known single-line cursor and IME rectangle move with the input. Check height 1 gives two half points, height 24 gives zero inner height, zero width or height gives no hits, and restoration works. Exercise each empty sibling separately and retain asymmetric scaled custom tests.
2. Keep existing journey exports through Scrolled for the fixed custom pixel oracle. Run a fresh normal attachment in a second non-activating window after closing the first without scene configuration in the same gated journey. Observe committed frames at 640 × 420 and after `win.resize_content_by` with deltas −40 and −119. Wait for matching metrics and capture size under the watchdog. Sample unobscured background rows around the expected split and check input ink placement. Route real synthetic events on both sides before and after resize. Keep activation and key-window witnesses throughout. Synthetic scale fixtures do not establish a physical display switch.
3. Install a temporary native responder in that window which can refuse resignation. Prove it owns first responder and receives the resignation attempt. Reject programmatic and pointer acquisition, checking identity, focus, selection, draft, marks, history and callback count. Allow resignation and repeat from the witness for each grant. Verify exact view identity, cursor placement and a key editing only the selected editor once. Test logical blur with view retained and stolen responder with logical focus retained. Verify blocked key and IME effects, then reacquire and repeat after resize. Restore and release the witness. Retain existing newline, submit, stream, allocation, snapshot and IME cases.

## Evidence required after approval

Extend [Composer.lean](Composer.lean) with exact rational partition, zero, disjoint hit ownership and integer raster remainder proofs. Cover grant and effective focus truth tables including rejection. Keep existing submit and stream theorems and [Quint](composer.qnt) safe replay. Its focus action models logical focus only. If controller transitions change, extend Quint inputs and compare actual public transitions in [replay](replay/main.odin) after init and every step. Proofs do not establish floating-point, AppKit or GPU behavior.

Coordinator owns reference and inventory checks, trial-index diff and parity checks and `mise run --jobs 1 verify:composer` including both journey optimization modes. Require complete logs and exit statuses. Keep the StreamComposer row open until production, executable cases and independent review are linked on that row. Record remaining gaps explicitly. No GPUI pixel comparison or prior verdict change is claimed.
