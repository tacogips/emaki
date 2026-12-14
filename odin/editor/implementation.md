# Editor engine implementation record

Baseline `6937479572a8e8fa83aecd514469fa73a44d409d`, `crates/emaki-core/src/editor.rs`.
Design: [design.md](design.md). Dependencies: `../document`, `../heightmap`,
`../../vendor/gekko/ui` (adapter only), `../../vendor/raven/quint-odin` (replay only).

## Verification

See the [test record](tests.md) for the executed commands and coverage.

## Files

| File | Contents |
| --- | --- |
| `editor.odin` | package `editor`: `Engine`, `Config`, lifetime, queries, transactional `engine_apply_edit`, insert/delete helpers, undo/redo, `engine_set_doc`, selection and movement, scrolling, viewport, visible rows. No UI or rendering types. |
| `scene.odin` | Gekko adapter (`Adapter`, `Shaper`, `Style`): frame staging/commit, focus, capture, selection drag, wheel, caret and selection rectangles. The only file importing `vendor/gekko/ui`. |
| `editor_test.odin` | Rust acceptance tests, non-ASCII multiline replacement, read-only matrix, history ownership, layout, allocation-failure sweeps. |
| `scene_test.odin` | Headless `ui.Window` tests with a nonuniform shaped fixture. |
| `editor.qnt` | Bounded state machine, invariant `safe`, reachability witnesses `never_*`. |
| `replay/main.odin` | Typed `q.Driver` replay of ITF traces against a real `Engine`. |
| `proofs/Editor.lean` | Selection-safety proof for replacement (no `sorry`, no axioms). |

No `tests/` directory: no failing trace has been produced yet to minimize.

## Decisions

- **Types.** Offsets/rows `uint`, layout `f32`, revision `u64`. Presence is explicit
  (`Composition.present`, `has_preferred_col`). `Error` is `document.Error` plus `Invalid_Config`.
- **Config.** `config_default()` carries Rust's defaults (read-only false, line numbers true,
  height 20, font 13.5); viewport starts at 600. `engine_init` rejects a nonpositive or nonfinite
  line height instead of letting the heightmap trap.
- **Allocators.** One caller allocator for document, history and baseline; an optional second
  `map_allocator` for the heightmap, which traps on allocation failure. The failure-sweep tests
  give the map the plain allocator and inject failures only into the recoverable owners.
- **`engine_apply_edit`.** Filter → revision-capacity check → stage `document_clone` + apply →
  clamp next selection (clamp then retreat, per endpoint) → map composition (overflow is
  `.Overflow`, nothing changed) → `entry_init` + `history_push` (last fallible step) → swap,
  `set_line_count`, one revision bump. No automatic scroll. Returns `(applied, Error)`:
  rejection is `(false, .None)`; invalid insertion UTF-8 is `(false, .Invalid_Utf8)`.
- **Restore.** `engine_undo/redo` peek the top, stage a fresh document from the snapshot text,
  then `history_undo/redo` into a zeroed entry (destroyed immediately), install, length-clamp the
  saved selection, reveal the caret, bump. Composition, preferred column and baseline are kept.
- **Visible rows.** `engine_visible_lines` is the heightmap range (may include the row starting
  exactly at the bottom edge). `engine_visible_rows` iterates it and drops rows whose text band
  does not intersect the viewport.
- **Adapter.** `adapter_add` (builder already open) and `adapter_build` (opens the frame) stage the
  content rect and the proposed clamped view; `adapter_publish`/`adapter_commit` apply geometry and
  the viewport height only after a successful `commit_frame`, then deliver the effects (including
  disappearance). `adapter_effect` filters effects by the adapter's ID. Pointer positions use
  the committed content rect; outside points clamp to the visible content. Callback offsets are
  bounded to the line length and then to a scalar boundary; a failed callback skips the action.

## Rust method inventory

Ported (all with Vim disabled): `new` (as `engine_init` + `config_default`), `doc`, `selection`,
`heightmap`, `heightmap_mut`, `history`, `is_read_only`, `set_read_only`, `line_numbers`, `font_size`,
`scroll_top`, `viewport_height`, `revision`, `is_dirty`, `mark_clean`, `composition`,
`set_composition`, `set_viewport_height`, `scroll_to`, `scroll_by`, `scroll_to_caret`,
`visible_lines`, `set_doc`, `set_selection`, `select_all`, `apply_edit`, `insert_text`,
`delete_backward`, `delete_forward`, `selected_text`, `move_left/right/up/down`,
`move_line_start/end`, private `move_head`, `undo`, `redo`, and Clone (`engine_clone`).

**Not ported, and not faked** (no stubs, placeholder controllers or successful stub tests):

| Rust method / field | Blocked on | What is missing |
| --- | --- | --- |
| `EditorConfig.language`, `.vim_enabled`, `.palette`; `Default` using `LanguageId::PlainText`, `Palette::fallback` | language, vim, palette | Config fields omitted; the Odin `Config` has only the four ported fields. |
| `EditorEngine::new` constructing `DecorationStore`, `IncrementalHighlighter`, optional `VimController` | decor, highlight, vim | Engine fields omitted; derived `Clone` of those fields omitted. |
| `decor`, `decor_mut`; `apply_edit`'s `decor.map_through_edit` | decoration | No accessor and no edit mapping. Rust has no decoration reset in `set_doc`/`undo`/`redo`. |
| `palette` | palette | No accessor. Adapter colors are host inputs (`Style`). |
| `language`, `set_language` (bumps revision) | language/highlight | Absent; the Odin revision therefore is not bumped by language changes. |
| `tokens_for_lines`, `highlight_is_approximate`, `catch_up_highlight` | highlighter | Absent. Rust test `highlight_status_and_catch_up_converge_after_offscreen_edit` is blocked; only its 7,000-line fixture is run (`highlight_fixture_only_blocked_on_highlighter` asserts row counts, not highlighting) and **must not be counted as passing**. |
| `apply_edit` `highlighter.invalidate_from(first_line, last_new_line, line_delta)`; `set_doc`/`undo`/`redo` `highlighter.reset()` | highlighter | Skipped; the first-row/last-new-row/line-delta inputs are not computed. |
| `vim_enabled`, `set_vim_enabled` (always bumps), `vim_snapshot`, `cursor_shape`, `allows_text_input`, `handle_vim_key`, `on_blur`; `set_doc`'s `on_document_boundary` | vim | Absent. `allows_text_input` (writable ∧ controller permission) and the `Move/Replace/Undo/Redo/ExCommand` routing are deferred. The Vim assertions of `editor_engine_edit_undo_redo_and_vim` (Block cursor, consumed `i` → Bar, `allows_text_input`) are not ported. |

## Tests

- Rust acceptance: `editor_engine_edit_undo_redo_and_vim` (non-Vim part: text, dirty, rows 4/5/4/5,
  selections 9→0→9, revisions 1→2→3).
- `a漢\n🙂z` reversed `(9,1)` replaced by `é\nQ\n`: text, three rows, cursor 6, composition `[1,9)→[1,6)`,
  undo restoring the directed selection, redo, stale composition after restore, history entry contents.
- Interior-byte rejection vs selection retreat, out-of-bounds/unordered edits, invalid insertion UTF-8,
  combining mark, isolated and trailing LF, 4-byte and edge deletes, vertical preferred column across a
  short row and with multibyte columns.
- Six events × read-only × changed/empty × recorded/unrecorded, full-state identity on rejection.
- Identical replacement, redo after unrecorded change, redo invalidation on push, undo through `set_doc`,
  `mark_clean` then undo/redo, composition mapping overflow, revision exhaustion, oversized-entry eviction,
  caller-buffer mutation after init/insert, borrowed-selection insertion, repeated restores, clone destruction
  in both orders.
- Layout: zero/negative/NaN/±Inf viewport, exact row edges, oversized text rows, sparse blocks and above-spacing,
  raw shrink with stale scroll, caret reveal.
- Failure sweeps (`Fail_Alloc`, every allocation after the Nth fails): edit, undo, redo, `set_doc`, `mark_clean`,
  clone, init; each asserts rollback to an identical snapshot (the test runner's tracker reports leaks).
- Scene: overlapping targets, outside drag, Up, Cancel, Blur, target removal, failed frame, duplicate ID commit
  failure, clipped rectangles, selected-LF marker on empty rows, wheel routing with scroll and nonzero origin,
  failed/interior/overshooting hit callbacks, failed measurement, read-only selection. The fixture shapes
  `a漢🙂` with byte stops 0,1,4,8 at x 0,10,30,60.

## Model and replay coverage

`editor.qnt` models text as scalar IDs {a:1, LF:1, é:2}, ≤6 scalars, offsets 0…13, inserts ≤2, stacks ≤3,
rows 20 px, viewport 600/20/40/(0 invalid). It records `op`, all arguments, the engine state `st`, the pre-state
`pre` and status `ok`. Out of the model: preferred column and vertical moves, sparse blocks, history eviction,
allocation failure, scene input. `safe` covers boundary-valid live and saved selections, line-count sync,
dirty, bounds, visible range and scroll bounds, rejection identity, single revision bump, history push/restore,
load and mark-clean effects, and read-only text identity. `never_*` invariants are witnesses expected to be
violated (rejected read-only change, accepted empty edit, multiline replacement, branch after undo, restore
that dirties a clean document, load over a nonempty history). The replay builds a fresh real engine from
constants, applies only action inputs, captures the actual pre-state, derives scalar IDs, history entries,
line count, viewport, scroll and visible range from engine queries, and compares every field at init and each step.
The replay rejected an altered dirty flag on the first transition.

## Lean scope

`proofs/Editor.lean`: over `List α` with a positive-width function and unbounded `Nat` offsets, proves that
`snap` is a prefix sum (`snap_isB`), is below the request and the text length, is the greatest such sum
(`snap_greatest`), and is the identity on boundaries; that `bytes L + bytes ins` is a boundary fixed by the
snap; and `replace_selection_safe`: for `old = L ++ removed ++ R`, `new = L ++ ins ++ R`, snapped endpoints are a
valid directed pair in `new`, and both the saved old pair and the saved snapped pair survive a length clamp.
Positivity of widths is not needed by any of these lemmas. Not covered: UTF-8 validation, finite `uint`
arithmetic, allocation, history lifetimes, composition, scroll, the scene adapter.
