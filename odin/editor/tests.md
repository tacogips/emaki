# Editor test evidence

Baseline `6937479572a8e8fa83aecd514469fa73a44d409d`, `crates/emaki-core/src/editor.rs`.

## Verification on macOS

Run `mise run test:editor-integration` on Odin dev-2026-12.

- 47 editor and scene tests passed with `-vet` and memory tracking.
- Three integration tests passed. They check multiline UTF-8 undo/redo and
  selection projection through Gekko with fixed glyph positions and actual
  CoreText caret positions for Japanese, combining marks and emoji on row two.
- The Lean proof of scalar-boundary snapping and replacement passed the
  Raven audit with 24 theorems.
- The replay driver matched 100 sampled traces of 60 transitions at seed
  12345. The sample exercised all 16 operations. No leaks or bad frees
  were reported.
- In a copy of trace 0, inverting `st.dirty` after the first `set_read_only`
  caused a state mismatch on step 1 and exit status 1.

## Not counted as passing

- The Rust test `highlight_status_and_catch_up_converge_after_offscreen_edit` is blocked on the
  unported highlighter. Only its fixture is exercised.
- The Vim assertions of `editor_engine_edit_undo_redo_and_vim` are not ported.
