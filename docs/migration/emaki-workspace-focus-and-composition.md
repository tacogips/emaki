# Workspace focus, lasso and composition

Design for Neon review. Only source inspection is complete. Wait for approval before changing implementation, tests or the ledger.

## Evidence and scope

The pin in [ODIN-PARITY.md](../../ODIN-PARITY.md) is `6937479572a8e8fa83aecd514469fa73a44d409d`. Read with `git show` under `crates/emaki-gpui/src/`.

- `main.rs` takes video and focus separately. `app.rs` inserts video into Rich and resolves the requested column with a diagnostic and column zero for an unknown title. Lines 53–89 and 271–282 mount Lasso toggles on Document and Rich. Code is an Odin extension. Keep immutable Document on its own route and record the missing workspace Document toggle separately.
- `kit/lasso_overlay.rs` tests release, publication on a newer revision, missing text, the two frame deadline and replacement. Preserve [editable settlement](../../odin/editable_lasso/design.md) and the [workspace ownership rules](../../odin/workspace_host/design-review.md).
- `kit/text_element.rs` lines 357, 453–455 and 595 carry the mark into overlapping geometry and IME layout. Its expanded tab test preserves UTF-8 offsets. `kit/code_editor/vim_tests.rs` gives composition first Escape. The underline below is an Odin rendering choice. Keep [Code settlement](../../odin/workspace_host/code-ime.md) and [video mount and retirement](../../odin/workspace_host/video/design.md) intact except for the explicit CLI change below.

Paths below are relative to `odin/workspace_host/` unless rooted at `tests/` or `examples/`.

## One live source per requested input

**Invariant** Every mounted Reader and Catalog pair borrows the same live PDF as the embed provider. Scans borrows its own ordered source. Adding video changes neither binding nor initial focus. Success requires every requested driver to finish and release its borrows.

The current `consumer/options/options.odin` refuses offscreen video with either book title before startup. Removing that guard alone exposes a second failure. `consumer/main.odin` appends the pair but `consumer/video.odin` omits book and embeds, so `workspace.odin` rejects the specs. Supersede only this focus restriction in the video contract.

- Keep ownership in `run`. Pass `&doc` and scan pages to `video_offscreen`. Share one consumer config helper with interactive startup, `scans_offscreen` and `book_offscreen`. Preserve requested title, user and clipboard settings. For a live document use `pdf.page_source(doc^)` and `demo.provider(doc)` together. Preserve `cfg.scans` and the movie on the video pass. Remove the fixed Reader startup title in `consumer/book_pixels.odin`. Fail an explicit unavailable book request before unknown-title fallback.
- Observe the first published focused pane before any scripted navigation. Service book work in the video loop. Read back the requested book or scan content on that workspace before moving to Rich. Exercise real play, seek and pause through the ordered video path and check decoded frame markers. Keep the separate scan pass and existing PDF and embed checks. Drain submissions, video and book workers before releasing renderer resources and destroying each host. Close the original PDF and scan source once after all passes, including partial failures.

Extend `consumer/options/options_test.odin`, `consumer/offscreen_test.odin` and `tests/workspace_host/video/check.py`. Move both obsolete refusal vectors to exact acceptance checks and replace the old CLI exit 2 expectation with a full playback assertion. Preserve negative coverage with malformed mixed requests in both orders.

| Private fixture request | Required observation |
| --- | --- |
| `--offscreen --video "$clip" --focus Reader` and reversed order with Catalog, each with and without `--images "$scans"` | Exit 0, actual first focus, identifiable page or thumbnail, live embed output, movie pixels before and after seek, ordered scan colors when supplied |
| Video alone, Code with literal file, Rich, Scans with images, book without video, unknown title | Preserve startup choice, all requested outputs and existing unknown-title warning with Code fallback. Check interactive config through the same initializer without opening a window |
| Smoke plus video, duplicate or missing values, invalid paths or conflicting modes | Exit 2 before mounting |
| Missing, symlinked final component or corrupt movie, bad scan directory, unavailable requested PDF or missing required host source | Runtime failure or host rejection, no aggregate success, no leaked owner. Exercise each failing input beside valid peers |

## A pane control that reaches the editor

**Invariant** A left press has one owner through release or cancellation. Only a live Code or Rich pane with its own enabled overlay can start a stroke. Off is the default.

Use a labelled Lasso button with a visible selected state in `pane.odin` chrome. Follow `book_tools.odin` with one measured, clipped rectangle for painting and hit testing. Reserve space beside the title ahead of hints, including format feedback. Keep Reader tools separate. Use `events.odin` pointer_hit and component_pointer through `pointer.odin` and the existing press, capture and cancellation checks. No global key binding.

- A matching release inside the same live control toggles once. Outside release, stale placement, blur or cancelled press does nothing. Never convert a body drag into a toggle. On first activation call `attach_lasso` with the pane key and a real pane sink. Keep its lifetime handle, call `set_lasso_overlay`, damage and publish the current layout. Respect existing external attachments. Surface failures without showing false success.
- Use `lasso.odin` projections and retries. Show the extracted text preview or media count in pane feedback. Copy retained results with the pane allocator during the borrowed callback, release on replacement and teardown, and never reenter the controller or write the clipboard. Preserve selection, history and media controls when off.
- Disable activation during Code or Rich preedit and Code Hop. Give native composition first refusal. On entry to composition cancel any owned stroke and disarm the control without settling the mark. Keep normal Vim keys and mode unchanged, including default Normal mode. Escape cancels an active stroke or pending extraction once. Idle Escape follows existing editing rules. Disable, blur, removal and close retire outstanding work and prevent late release or retry from emitting.

Drive the shipped `consumer/inputs.odin` specs through real host routing and offscreen capture in `consumer/offscreen_test.odin`. Start unattached. Locate the painted control, click it, drag over known Unicode text, compare open stroke and hit pixels, then check exact extracted bytes, ranges and visible feedback. Toggle off and verify ordinary selection by its actual bounds and text. Repeat on Rich and Code at both scales. Include cancellation, stale release, modal keys, both marked owners, Rich video transport and inert Document clicks. Extend `tests/editable_lasso/workspace/workspace_test.odin` alongside its explicit attachment tests. Direct API setup cannot establish app reachability.

## Marked Code bytes and pixels

**Invariant** For a present mark M and a visible text row R from the same displayed engine, the painted source bytes are exactly their half-open intersection. An absent mark, empty row, newline alone or touching endpoints produce no span.

In `code.odin` read `editor.engine_composition(code_engine(b))` alongside visible rows from that engine. A pure typed decision in `code_ime/` takes presence, ordered UTF-8 byte bounds and row bounds. Set lo to the larger start and hi to the smaller end. Return no span unless lo < hi. Subtract the row start only after containment checks. Validate scalar boundaries before slicing. Reject invalid geometry or shaping failure through the existing draw failure path.

Intersect the result with each actual painted syntax or plain slice. Share the slice pen origin, font and Gekko shaped stops used by `lasso_slice`, including tails and fallback runs. Use native cluster coverage for boundaries inside a cluster. Never infer advance from byte count, a sample glyph or a fixed cell. Use the body origin, CODE_GUTTER and row.top which already includes scroll. Paint a named 1.5 point underline with `sw.canvas_fill` along the row bottom before the caret. Clip to the text band and effective pane clip, restore canvas state and release temporary shaping storage on every exit. Keep renderer imports in the host.

Extend `tests/code_ime/main.odin` and its exact scenario list in `tests/code_ime/check.py`. Drive installed selectors and compare completed offscreen frames against the same text and selection without a mark. Independently measure expected edges from fixture runs. Check ink inside each fragment and unchanged pixels on both sides, in the gutter, outside the clip and on unrelated rows. Include 1x and 2x, nonzero origin, scrolled first row, partial last row, blank middle line, syntax boundaries, Japanese, emoji and decomposed accents.

For `A😀éZ` replace UTF-16 (3,2) with `かな`. Expect bytes [5,11) marked even with a smaller selection. Update, replace outside the old mark, reject a split surrogate, commit and undo once. Check old ink disappears on relocation, unmark, commit, empty mark, cancellation and focus loss. Assert directed selection, text and history after each step. Cancellation restores the base. Refusal preserves the existing frame.

## Proof and acceptance gates

- Extend `proofs/CodeIme.lean` without admits or new axioms. Prove for all ordered bounded endpoints that a local span contains offset i exactly when the mark is present and row start plus i belongs to both intervals. Prove emptiness, safe subtraction and bounded reconstruction including maximum endpoints. Shaping, clipping and native delivery require separate observations.
- Extend `code_ime.qnt` and `code_ime_replay/main.odin` using the input and observable split illustrated by `examples/kv_lease/raven.model.json`. Record init and every operation with all inputs. Add deterministic Test runs for edge contact, partial and full rows, multibyte replacement, scrolling past the start and settlement. Derive expected coverage independently from scalar byte membership. Replay decoded inputs through the real session and production span decision. Compare presence and both offsets after init and every action alongside all existing fields. Preserve seeded replay and require the expanded trace list.
- In `tests/code_ime/check.py` run the clean witness first. Mutate only a private copy of the production decision to omit row rebasing. Require exit 1 and the specific local offset mismatch on a nonzero row. Build errors, timeouts and missing traces fail the control. Keep all prior mutants, counts, package guards and tests. Retain minimized genuine regressions under tests.
- Register through the existing consumers and checks. Use checked and speed native cases with fatal bad memory. Include the workspace lasso cases in a fatal-memory test invocation through an allowed check script where the current workspace loop lacks that define. Keep mise tasks and dependencies unchanged. Use only generated fixtures, private clipboard doubles and never-shown surfaces. Follow AGENTS.md for isolated temporary roots and Raven outputs.
- Verification owns the supplied diff and parity checks plus `verify:workspace-video`, `verify:code-ime`, `verify:editable-lasso`, `verify:workspace-wake` and `test:workspace-host`. Require terminal exit status and complete log path for each result. The coordinator owns full integration.

After approval and implementation, update the open app, main, lasso_overlay, lasso_surface, code_editor and text_element rows with actual paths, observed results and review evidence. Keep unsupported behavior open, including Document toggle parity, native activation and candidate window placement. Distinguish sequential captures from simultaneous mixed pixels. Neon should report hardcoding, readability, shipped behavior, proof and test integrity findings separately from remaining gaps.
