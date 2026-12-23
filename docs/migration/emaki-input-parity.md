# Shared kit input keymap and reusable code editor with Hop overlay

Neon approved this design. The implementation is written and `verify:code-editor` has not passed. Two compile errors remain in `odin/workspace_host/consumer/lasso_test.odin` and `reload_test.odin`. Both files are outside the assigned paths and block the consumer pixel tests and the retained `verify:code-ime` dependency. `lasso_test.odin` slices the array parameter `c` in `drag` and `open_stroke_painted`, which needs a local copy (`c := c`). `reload_test.odin` line 262 assigns an `int` to the `f64` field `s.m.height`, which needs `f64(height)`. The Quint name clash in `code_editor.qnt` is fixed and not yet rechecked. Two dependency rules changed after approval and still need Neon review. In-package tests are forbidden in every `code_input` closure package except `odin/format`, which already has them. The `gekko/gpu` closure rule became a direct-import rule, as described under package boundaries. Implementation differences from the approved text are the `odin/mac/vim_route` reuse below, leaving every unchorded key to the input method while text is marked, rolling a composition back before a Command chord in `handle_key`, refusing Vim keys in `apply_command` on a read-only document, and cancelling an ineligible Hop session inside `hop_place_badges`.

## Evidence and scope

The pinned Rust baseline in [ODIN-PARITY.md](../../ODIN-PARITY.md) is `6937479572a8e8fa83aecd514469fa73a44d409d`. Historical behavior was read with `git show` from `crates/emaki-gpui/src/kit/`.

- `kit/input.rs` defines `KeymapProfile` (`Readline` default and `Basic`), `KeyMods`, `EditCommand`, `map_keystroke`, `map_keystroke_with_profile`, `apply_command`, `apply_command_with_clipboard`, UTF-16 snapping helpers (`utf16_to_byte`, `byte_to_utf16`, `utf16_range_to_bytes`, `bytes_range_to_utf16`), and `EditorEngine` IME range helpers (`text_for_range`, `selected_text_range`, `marked_text_range`, `replace_text_in_range`, `replace_and_mark_text_in_range`, `unmark_text`).
- `kit/code_editor.rs` and `kit/code_editor/dispatch.rs` define `CodeEditorConfig`, `CodeEditorEvent`, `key_down_command` (deferring printable keys other than Enter and Tab to IME without double insertion), `format_engine` (checked formatting with diagnostic emission and no edit on invalid JSON), Hop `.Rust` word session handling on Cmd-J, Cmd-Enter submission, Vim routing with `:format` and composition-first Escape, and Hop label overlay rendering at target positions.
- In the current Odin tree, UTF-16 helpers live in `odin/mac/sync/offsets.odin` (strict validation for native ranges), readline lives in `odin/readline/`, Vim routing lives in `odin/mac/vim_route/`, and Command/Format/Hop bindings live in `odin/workspace_host/code_input.odin`, `code_hop.odin`, `code_text.odin`, `code.odin`, and `events.odin`. No shared portable `code_input` or reusable `code_editor` package exists, and `code_draw` in `odin/workspace_host/code.odin` never draws active Hop badges (`ODIN-PARITY.md` line 123).

Assigned implementation paths are `docs/migration/emaki-input-parity.md`, `ODIN-PARITY.md`, `mise.toml`, `odin/code_input/`, `odin/code_editor/`, `odin/workspace_host/code.odin`, `odin/workspace_host/code_input.odin`, `odin/workspace_host/code_hop.odin`, `odin/workspace_host/code_text.odin`, `odin/workspace_host/events.odin`, `odin/workspace_host/code_input_test.odin`, `odin/workspace_host/code_hop_test.odin`, `odin/workspace_host/consumer/composition_test.odin`, and `tests/code_editor/`.

`odin/workspace_host/pane.odin` is outside the assigned paths and is read directly by `pane.odin`, `lasso.odin`, `ownership_test.odin`, and `consumer/*.odin`. Keep `Pane_Box` layout intact and avoid any change to `pane.odin`.

## Package boundaries and ownership

1. `odin/code_input/` is a portable headless package with zero Gekko or AppKit imports. It imports only Odin `core`, `odin/document`, `odin/editor`, `odin/format`, `odin/readline`, and `odin/vim`.
2. `odin/code_editor/` is a reusable package composing `odin/editor`, `odin/hop`, `odin/code_input`, `odin/format`, `odin/document`, `odin/vim`, `odin/mac/vim_route` (its reviewed read-only allowlist and Ex classification, so modal policy is not duplicated), and `odin/workspace_host/code_ime`. Importing `odin/workspace_host/code_ime` pulls `vendor/gekko/ime` into the `odin/code_editor/` closure, while `odin/code_editor/` stays free of the `odin/workspace_host` root package, `odin/strip_window`, and `vendor/gekko/window`. Its own sources import no Gekko GPU package, although `odin/hop` brings `vendor/gekko/gpu` into the closure.
3. `odin/workspace_host/` embeds `odin/code_editor/` operations in its Code pane files (`code.odin`, `code_input.odin`, `code_hop.odin`, `code_text.odin`, `events.odin`) while keeping `Pane_Box` fields, `pane.odin` lifecycle, and `strip_window` canvas ownership unchanged.
4. `tests/code_editor/` is a standalone public consumer importing `odin/code_input` and `odin/code_editor` without `odin/workspace_host`.

Verify boundaries with `darwin_imports.py odin --portable code_input`, `deps.py odin/code_input --forbid vendor/gekko` with `--forbid-tests-under` for each closure package except `odin/format`, and direct `-export-dependencies:json` closure inspection in `tests/code_editor/check.py` for `odin/code_editor` and `tests/code_editor` (using a non-test compilation entry for `tests/code_editor`). That check forbids the exact `odin/workspace_host` package directory, `odin/strip_window`, and `vendor/gekko/window` while permitting `odin/workspace_host/code_ime`. The closure does contain `vendor/gekko/gpu`, because the reused `odin/hop` package imports it in `overlay.odin`. Splitting `odin/hop` is outside the assigned paths. The check instead refuses a direct `gekko/gpu` or `gekko/window` import in `odin/code_input`, `odin/code_editor` and `tests/code_editor`.

## Delivery 1 Portable `odin/code_input/`

### Types and keymap API

- `Keymap_Profile` enum with `.Readline` (default zero value) and `.Basic`.
- `Key_Mods` struct with `cmd`, `ctrl`, `alt`, and `shift` booleans.
- `Edit_Command_Kind` and `Edit_Command` value type covering `Insert` (string slice borrowed from caller or static literal `"\n"` / `"\t"`), `Backspace`, `Delete`, `Kill_To_Line_End`, `Kill_To_Line_Start`, `Delete_Word_Backward`, `Left`, `Right`, `Up`, `Down`, `Home`, `End` (with `extend: bool`), `Select_All`, `Undo`, `Redo`, `Copy`, `Cut`, `Paste`, `Format`, `Escape`, and `Vim_Key` (with `key: string`, `ctrl: bool`).
- `map_keystroke(key, mods, vim_enabled, allows_text_input) -> (Edit_Command, bool)` delegates to `map_keystroke_with_profile(..., .Readline)`.
- Precedence matches Rust `kit/input.rs`.
  1. When `mods.cmd` is true, map ASCII lowercase `f` with `shift` to `Format`, `a` to `Select_All`, `z` with `shift` to `Redo`, `z` without `shift` to `Undo`, `c` to `Copy`, `x` to `Cut`, and `v` to `Paste`. Any other Command key returns `false`.
  2. When `vim_enabled && !allows_text_input`, return `Vim_Key{key, mods.ctrl}`.
  3. When `profile == .Readline && allows_text_input && mods.ctrl && !mods.alt`, delegate ASCII lowercase single-letter lookup to `odin/readline.command` and map `home`, `end`, `right`, `left`, `up`, `down` (carrying `extend = mods.shift`), `backspace`, `delete`, `kill-end`, `kill-start`, and `delete-word`.
  4. Map named keys `backspace`, `delete`, `left`, `right`, `up`, `down`, `home`, `end`, `escape`, plus `enter` and `tab` when `allows_text_input`, and single-scalar printable strings when `allows_text_input && !mods.ctrl && !mods.alt`.
- `key_down_command(key, mods, vim_enabled, allows_text_input) -> (Edit_Command, bool)` matches Rust `code_editor::key_down_command`.
  - When `vim_enabled && !mods.cmd && (key == "escape" || (mods.ctrl && key == "["))`, return `Vim_Key{"escape", false}`.
  - Otherwise call `map_keystroke`.
  - Suppress `Insert` when `allows_text_input && !mods.cmd && !mods.ctrl && !mods.alt && text != "\n" && text != "\t"` so printable keys defer to IME without double insertion.
  - Suppress plain `Escape` outside Vim.

### Command execution and clipboard

- `Clipboard` struct with `user: rawptr`, `read: proc(user: rawptr) -> (text: string, present: bool, ok: bool)`, and `write: proc(user: rawptr, value: string) -> bool`.
- `apply_command(e: ^editor.Engine, cmd: Edit_Command, allocator := context.allocator) -> (changed: bool, err: editor.Error)` and `apply_command_with_clipboard(e: ^editor.Engine, cmd: Edit_Command, clip: Clipboard, allocator := context.allocator) -> (changed: bool, err: editor.Error)`.
- Read-only invariant. Mutating commands (`Insert`, `Backspace`, `Delete`, `Kill_To_Line_End`, `Kill_To_Line_Start`, `Delete_Word_Backward`, `Undo`, `Redo`, `Cut`, `Paste`, `Format`) return `changed = false, err = .None` without modifying text, selection, clipboard, or history when `editor.engine_is_read_only(e)` is true.
- Readline deletions reuse `odin/readline.deletion` and apply one atomic `editor.engine_apply_edit` with `record_history = true` and `editor.engine_scroll_to_caret`.
- `Format` runs `format.format_document_checked` with `allocator`, destroys the formatted output on exit, preserves text and history on diagnostic or no-op, and replaces the full document in one undoable edit on change.
- `Copy` writes `editor.engine_selected_text(e)` when nonempty without mutating the engine. `Cut` writes first and deletes only if `clip.write` succeeds. `Paste` reads and calls `editor.engine_paste_text` only when `ok && present && len(value) > 0`.

### UTF-16 offset and `editor.Engine` IME helpers

- `Utf16_Range` and `Byte_Range` structs with `start, end: uint`.
- `utf16_to_byte(text, u16_offset) -> uint` snaps an interior surrogate pair offset down to the preceding scalar start and clamps offsets past end to `len(text)`.
- `byte_to_utf16(text, byte_offset) -> uint` clamps to `len(text)`, snaps down to a scalar boundary, and counts UTF-16 code units.
- `utf16_range_to_bytes` and `bytes_range_to_utf16` map range endpoints. Strict AppKit range validation in `odin/mac/sync/offsets.odin` stays untouched and separate from these snapping helpers.
- `text_for_range(e, range) -> (text: string, actual: Utf16_Range)` returns a borrowed slice of `editor.engine_text(e)` and its snapped UTF-16 range.
- `selected_text_range(e) -> Utf16_Range`, `set_selected_text_range(e, range)`, `text_length_utf16(e) -> uint`, and `marked_text_range(e) -> (Utf16_Range, bool)`.
- `replace_text_in_range(e, range, has_range, text) -> (changed: bool, err: editor.Error)` resolves target order explicit range, active composition, then selection, rejects edits when read-only, applies one atomic edit, and clears composition on change.
- `replace_and_mark_text_in_range(e, range, has_range, text, sel, has_sel) -> (changed: bool, err: editor.Error)` resolves the same target order, rejects edits when read-only, sets composition to `[start, start + len(text))` when `len(text) > 0` or clears it when empty, and applies relative UTF-16 selection when `has_sel`.
- `unmark_text(e)` clears composition.

## Delivery 2 Reusable `odin/code_editor/`

### Ownership and shared refs

`Editor` owns all standalone code-editor state with explicit lifecycle procedures.

- Owned fields are `engine: editor.Engine`, `hop: hop.Session` (initialized with `hop.DEFAULT_KEYS` and `.Rust` policy), `ime: code_ime.Binding` (initialized on demand via `attach_ime`), `format_note: [128]u8`, `format_note_len: int`, `format_rev: u64`, `config: Config`, `allocator: runtime.Allocator`, and `ready: bool`.
- `init(ce: ^Editor, text: string, cfg: Config, allocator := context.allocator) -> Error` initializes `engine` (applying `cfg.vim` when set) and `hop` (`.Rust`). Any failure rolls back initialized members and leaves `ce^ = {}`.
- `destroy(ce: ^Editor) -> bool` destroys `ime` first when initialized (returning `false` if pinned or busy), then destroys `hop` and `engine` and zeroes `ce^`. Safe on zero storage.
- `blur(ce: ^Editor)` calls `editor.engine_on_blur`, cancels `hop`, and revokes/rolls back `ime` when active.
- `visible_engine(ce: ^Editor) -> ^editor.Engine` returns `code_ime.visible(&ce.ime, &ce.engine)` when `ime.inited`, else `&ce.engine`.

To avoid duplicating logic and without editing `Pane_Box` in `odin/workspace_host/pane.odin`, `odin/code_editor/` also defines a non-owning `Host_Refs` view holding `engine: ^editor.Engine`, `hop: ^hop.Session`, `format_note: []u8`, `format_note_len: ^int`, `format_rev: ^u64`, `composing: bool`, and `allocator: runtime.Allocator`. All dispatch, formatting, Hop lifecycle, and overlay placement procedures operate on `Host_Refs`, and `Editor` methods construct `refs(ce)` (setting `composing = code_ime.composing(&ce.ime)`) and delegate directly.

### Input dispatch, format diagnostics, and Hop lifecycle

- `Key_Outcome` reports `owned`, `handled`, `damage`, `submitted`, `changed`, `vim_changed`, `diagnostic_changed`, and `err`.
- `dispatch_key(refs, key, mods, clip)` enforces strict priority.
  1. Active Hop session owns the key. Escape cancels Hop with `owned = true, handled = true, damage = true`. Any other non-text key returns `owned = true, handled = false` without moving or editing so callers block ordinary editing while keeping the session live for committed text.
  2. Cmd-Enter requires `mods == {cmd = true}` with no extra modifiers (`shift`, `alt`, or `ctrl`) and sets `owned = true, submitted = true, handled = true` without editing (even when read-only).
  3. Cmd-J requires `mods == {cmd = true}` with no extra modifiers and starts a `.Word` Hop session with `.Rust` policy over `editor.engine_visible_lines(refs.engine)` using `editor.engine_revision(refs.engine)` as generation, returning `owned = true, handled = true, damage = true`. A single target jumps immediately without activating overlay badges. Zero targets cancel immediately. Two or more targets enter `.Choosing`.
  4. `code_input.key_down_command` resolves Command shortcuts, readline chords, Vim keys, and navigation/delete/Enter/Tab while returning ignored for printable keys so IME handles them without double insertion.
  5. Composition-first Escape guard runs before Vim routing. When the resolved command is `Vim_Key` with `key == "escape"` and either `editor.engine_composition(refs.engine)` is present or `refs.composing` is true (`Editor.ime` is composing), return unhandled/ignored (`owned = false, handled = false`) so IME cancels composition first instead of exiting Vim Insert mode.
  6. Vim keys run through `editor.engine_handle_vim_key` with read-only gating and `:format` (argument-free only) triggering checked formatting.
  7. `Format` runs `format_document(refs)`, storing `"Byte %d · %s"` in `format_note` stamped with `format_rev = engine_revision` on error while leaving document text, selection, and history unchanged. `diagnostic_text(refs)` returns `""` whenever `format_rev != engine_revision`.
- `dispatch_text(refs, text)` routes committed text.
  1. Active Hop session decodes the first UTF-8 scalar (malformed bytes pass `-1` to cancel as invalid input) and calls `hop.session_feed` with current `engine_revision`. A `.Jump` collapses selection with no edit or history entry. Stale revision, miss, or invalid scalar cancels immediately.
  2. When Vim is enabled and `!editor.engine_allows_text_input`, dispatch the text to Vim modal handling (including `:format`).
  3. Otherwise insert text via `editor.engine_insert_text` obeying read-only.

### Hop label overlay placement and painting

**Invariant** Hop badges render only when `hop.session_active(hop)`, `hop.session_phase(hop) == .Choosing`, `hop.generation == editor.engine_revision(eng)`, `focused == true`, and `composing == false`. Any jump, Escape, miss, blur, composition entry, or document revision change clears all Hop badges immediately with zero residual ink.

- `Hop_Style` defines `fill: [4]f32`, `text: [4]f32`, `pad_x: f64`, and `pad_y: f64`. Default badge fill is amber `{0.98, 0.78, 0.16, 1.0}` with dark ink `{0.08, 0.09, 0.12, 1.0}` and `pad_x = 3.0`, distinct from `CODE_BG`, `CODE_TEXT`, `CODE_CARET`, `CODE_SELECTION`, and `CODE_MARK`.
- `Measure_Proc :: proc(user: rawptr, text: string, size: f64) -> (advance: f64, ok: bool)` measures row prefix and label width without tying `odin/code_editor` to Gekko.
- `Overlay_Sink` supplies `user: rawptr`, `fill: proc(user: rawptr, r: Rect, rgba: [4]f32) -> bool`, and `text: proc(user: rawptr, s: string, x, y, h, size: f64, rgba: [4]f32) -> (f64, bool)`.
- `hop_badges_visible(s: ^hop.Session, eng: ^editor.Engine, focused, composing: bool) -> bool` is the single production visibility gate. When `hop.session_active(s)` holds while `s.generation != editor.engine_revision(eng)` or `!focused` or `composing`, callers cancel `s` before painting so stale sessions cannot linger.
- `hop_place_badges(s, eng, rows, body, gutter, clip, focused, composing, style, measure, out)` iterates live targets farthest-first (`i = count - 1` down to `0`) so nearest rank paints last and wins any overlap.
  - Find the visible row matching `target.line == row.index` and `row.range.from <= target.byte <= row.range.to`.
  - Validate UTF-8 scalar boundary of `off = target.byte - row.range.from` in `row.text`.
  - Measure prefix `row.text[:off]` and UTF-8-encoded `hop.session_suffix(s, i)` (encoded into a fixed `[16]u8` buffer with zero heap allocation). Reject nonfinite results.
  - Place badge at `x = body.x + gutter + x_off`, `y = body.y + f64(row.top)`, `w = label_w + 2 * style.pad_x`, `h = f64(row.height)`.
  - Intersect with text band `{body.x + gutter, body.y, max(body.w - gutter, 0), body.h}` and `clip`. Emit only nonempty clipped badges.
- `hop_paint_badges(badges, font_size, style, sink) -> bool` paints each badge background and centered suffix text through `sink`.

## Delivery 3 `odin/workspace_host` embedding

- `odin/workspace_host/code_input.odin` keeps its exact `ev.mods` allowlist in `code_shortcut` (`{.Command}`, or `{.Command, .Shift}` only for `f` and `z`) before calling `code_input.map_keystroke` so extra modifiers such as Cmd-Shift-X and Cmd-Ctrl-V remain rejected, and delegates `code_shortcut`, `code_readline`, `code_format`, and `code_format_note` to `odin/code_input` and `odin/code_editor` via `code_host_refs(b)`, preserving `sw.Reply` semantics, read-only shortcut consumption, and `fail(b.ws, .Component)` on engine error.
- `odin/workspace_host/code_hop.odin` delegates `code_hop_active`, `code_hop_key`, `code_hop_start`, `code_hop_text`, and `code_hop_result` to `odin/code_editor`, mapping `Key_Outcome.owned` and `Key_Outcome.handled` so active-Hop non-Escape keys return `(reply = {}, owned = true)`, extra-modifier Cmd-Enter and Cmd-J chords return `({}, false)`, and `Observer.submitted` on Cmd-Enter and `KEY_ESCAPE` handling stay intact.
- `odin/workspace_host/events.odin` keeps `lasso_escape`, `code_rollback`, `code_hop_key`, `code_hop_text`, `vim_route.decode_modal` / `code_modal`, and `code_key` routing through `code_input` and `code_editor` while keeping printable key deferral to `sw.Text_Event` / IME.
- `odin/workspace_host/code_text.odin` preserves all `code_ime` selector bindings, projection switches (cancelling `b.hop`), rollback, and resync.
- `odin/workspace_host/code.odin` keeps syntax runs, marked-text underline (`code_ime.mark_span`), caret, and `lasso_projection` / `lasso_finish` / `lasso_paint` intact, then checks `code_editor.hop_badges_visible(&b.hop, eng, pl.focused, code_composing(b))` (cancelling stale `&b.hop` if revision drifted) and paints active Hop badges inside the body clip using `code_editor.hop_place_badges` and `code_editor.hop_paint_badges` with a `sw.Canvas` sink.
- Strip Cmd-J precedence (`Focus_Pane_Down` in `strip_window`) stays outside this scope and remains documented honestly as an open workspace routing note in `ODIN-PARITY.md`.

## Proof, Quint replay, and mutation controls

1. Retain `odin/workspace_host/proofs/CodeIme.lean`, `odin/hop/proofs/Verified.lean`, and `odin/workspace_host/code_ime.qnt` replay plus `tests/code_ime/check.py` mutation controls untouched.
2. Add `odin/code_input/proofs/Keymap.lean` (core Lean only, no `sorry`, no `admit`, no added axioms) proving four theorems.
   - `printable_defers_to_ime` proves `keyDownCommand` returns `none` for any printable single-scalar key (other than Enter/Tab) when `allowsTextInput = true` and no `cmd`/`ctrl`/`alt` modifier is held, for both plain and Vim Insert mode.
   - `vim_escape_routes_to_vim` proves Escape and Ctrl-`[` route to `VimKey "escape" false` when Vim is enabled and `cmd = false`.
   - `read_only_blocks_mutations` proves every mutating `EditCommand` is blocked when `readOnly = true` while navigation, Select All, and Copy remain allowed.
   - `hop_badge_visibility_exact` proves `hopVisible` holds if and only if `active`, `choosing`, `hopGen = engRev`, `focused`, and not `composing`, so blur, composition, cancel, jump, or stale revision always yield zero badges.
3. Add `odin/code_editor/code_editor.qnt` and replay runner `odin/code_editor/replay/main.odin` using explicit action inputs and observable state comparison against production `odin/code_input` and `odin/code_editor`.
   - Deterministic `Test` runs cover `printableDeferNoDoubleInsertTest`, `readOnlyBlocksEditTest`, `formatDiagnosticPreservesTextTest`, and `hopLifecycleAndStaleClearTest`.
   - Seeded invariant exploration runs `safe` for 100 samples of 60 steps through the production replay runner.
4. Add `tests/code_editor/check.py` with two real failure controls.
   - Corrupted replay trace control mutates a private copy of a generated `.itf.json` trace observable and asserts non-zero exit with a mismatch error.
   - Production decision mutant control mutates private copies of `odin/code_input` (returning `Insert` for printable keys in `key_down_command`) and `odin/code_editor` (omitting the stale revision check in `hop_badges_visible`) and asserts non-zero exit with the specific test/replay failure.

## Tests and `verify:code-editor` gate

- `odin/code_input/` tests cover `map_keystroke`, `map_keystroke_with_profile`, `key_down_command` printable deferral, `apply_command`, clipboard transactions, read-only blocking, UTF-16 snapping/clamping on Japanese and emoji surrogate pairs, and `editor.Engine` IME range helpers with undo atomicity.
- `odin/code_editor/` tests cover `init`/`destroy`, blur, keymap/readline/Vim/format dispatch, malformed JSON diagnostic preservation and revision clearing, Hop `.Rust` lifecycle, and headless Hop badge placement/sink painting.
- `tests/code_editor/` standalone public consumer exercises keymap, printable deferral, IME, format (valid and malformed JSON), Vim (`dd` single undo and `:format`), read-only, and Hop overlay without importing `odin/workspace_host`.
- `odin/workspace_host/code_input_test.odin` and `odin/workspace_host/code_hop_test.odin` retain every existing `@(test)` procedure and add coverage for shared `code_input`/`code_editor` delegation and stale Hop badge clearing.
- `odin/workspace_host/consumer/composition_test.odin` retains `marked_code_pixels_at_1x` and `marked_code_pixels_at_2x` and adds `hop_code_badges_at_1x` and `hop_code_badges_at_2x` verifying 1x and 2x offscreen Metal readback of Hop badge ink at measured target positions, zero stray ink in gutter/outside clip, and zero Hop ink after jump, Escape, blur, stale revision edit, or active IME composition.
- Add `[tasks."verify:code-editor"]` in `mise.toml` (depending on `build:port-raven` and `verify:code-ime`) and add `"verify:code-editor"` to `tasks.test.depends` without altering any other existing task.
  - Runs package boundary checks (`darwin_imports.py odin --portable code_input`, the `deps.py odin/code_input` check above, and exact-package `-export-dependencies:json` closure checks in `tests/code_editor/check.py` for `odin/code_editor` and `tests/code_editor`).
  - Proves `odin/code_input/proofs/Keymap.lean`, `odin/workspace_host/proofs/CodeIme.lean`, and `odin/hop/proofs/Verified.lean`.
  - Checks and replays `odin/code_editor/code_editor.qnt` plus `tests/code_editor/check.py` failure controls.
  - Runs native `odin test` in both `-o:none` and `-o:speed` with `-vet -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` on `odin/code_input`, `odin/code_editor`, `tests/code_editor`, `odin/workspace_host` Code input/hop tests, and `odin/workspace_host/consumer` 1x/2x marked-text and Hop-badge pixel tests under `MTL_DEBUG_LAYER = "1"`.

## Ledger update plan after implementation and verification

Update `ODIN-PARITY.md` only after `verify:code-editor` passes and Neon reviews the implementation.

- `crates/emaki-gpui/src/kit/input.rs` adds links to `odin/code_input/`, `odin/code_input/proofs/Keymap.lean`, and `tests/code_editor/`.
- `crates/emaki-gpui/src/kit/code_editor.rs` adds links to `odin/code_editor/`, `odin/code_editor/code_editor.qnt`, `tests/code_editor/`, and the 1x/2x Hop badge pixel readbacks in `odin/workspace_host/consumer/composition_test.odin`, and stays OPEN (`[ ]`) with remaining gaps listed honestly (strip Cmd-J routing through `host_key`, native window activation, candidate window placement, real Japanese input source, tab expansion, GPUI pixel parity, allocation failure through selectors, and invalid display scales).
- `crates/emaki-gpui/src/kit/code_editor/dispatch.rs` and `vim_tests.rs` add links to `odin/code_input/` and `odin/code_editor/` while keeping existing evidence links.
