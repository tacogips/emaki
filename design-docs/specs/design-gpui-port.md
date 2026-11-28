# Design Specification: Emaki GPUI Port (`emaki-gpui`)

## 1. Goal & Scope

Port `emaki` to native Rust + GPUI by maximizing reuse of **GPUI Kit (`gpui-component`)** while preserving `emaki`'s formal-verification-first architecture and minimal Rust build footprint (modeled on `../noko` and `../ign-template/rust-v1`).

### Core Pillars
1. **Lean 4 Specifications First (`proofs/Emaki/`)**:
   - Every core invariant is specified and machine-checked in Lean 4 (zero `sorry`/`admit`, standard axioms only) and reviewed via `riela` (`gpt-6.1-terra` + `gemini-4-neon`) before implementation.
2. **Minimal Rust Build (`Cargo.toml`, `mise.toml`)**:
   - Workspace split: zero-dependency `crates/emaki-core` (sub-second builds/tests) + thin `crates/emaki-gpui`.
   - `gpui-component` with `default-features = false` and minimal `tree-sitter` language subset; `gpui-pre` with `default-features = false` on macOS (excluding Linux `wayland`/`x11` and Windows features).
   - Dev profile: `debug = "line-tables-only"`, `split-debuginfo = "unpacked"`, `[profile.dev.package."*"] debug = 0`.
   - Release profile: `lto = true`, `codegen-units = 1`, `panic = "abort"`, `strip = true`.
   - `mise.toml`: `RUSTC_WRAPPER = "sccache"`, `CARGO_TERM_QUIET = "true"`, `cargo-nextest`, `formal:build`, `formal:verify`, `test-core`, `timings`, `ci`.
3. **Code Editor + Syntax Formatting (GPUI Kit `Editor`)**:
   - Maximize GPUI Kit's `gpui_component::input::Editor` / `EditorState` (rope buffer, virtualized display map, line numbers, folding, search/replace, IME, `on_paste`, tree-sitter highlighting).
   - Add syntax formatting (`Emaki/Format.lean`): JSON pretty-printing, brace-delimited indentation & trailing-whitespace normalization (Rust/TypeScript), Markdown normalization, exposed via toolbar, `Cmd+Shift+F`, and `:format`.
   - Layer Emaki's Vim modal engine (`Emaki/Vim.lean`) and Hop jump labels (`Emaki/Hop.lean`) on top of `EditorState`.
4. **Rich Text Editor + Embedded Media + Nodetto-Style Drawing Canvas**:
   - Inline styles (bold, italic, underline, strike, font size `1..400`, color, highlight) and block layout (align, indent/spacing `0..4000`, headings `0..6`) anchored to `U+FFFC` placeholders (`Emaki/Rich.lean`).
   - Embedded **Image** blocks, **Video** player blocks (poster, play/pause, timeline scrubber, seek), and interactive **Nodetto-style Drawing Canvas** blocks (`Emaki/Canvas.lean`: Pen/freehand, Rect, Ellipse, Line, Arrow, Select/hit-test, color/stroke width, camera pan/zoom `20%..400%`, undo/redo).
5. **Terminal Emulator Mode (Ghostty/Lean VT + Vim + Hop + Shell-Line-Only Input)**:
   - Reuse existing Lean-verified VT parser/screen/SGR/snapshot models (`Emaki/Parser.lean`, `Screen.lean`, `Sgr.lean`, `Term.lean`, `Snapshot.lean`, `Render.lean`) plus new `Emaki/TermShell.lean`.
   - **Strict Input Confinement**: User edits (typing, paste, backspace, Vim operators) are strictly confined to `[promptStart, doc.len()]`; terminal output & scrollback `[0, promptStart)` are immutable.
   - **Unrestricted Read-Only Navigation**: Vim motions (`h/j/k/l/w/b/gg/G`) and Hop jump labels (`f` word jump, `s` line jump) navigate anywhere across scrollback and screen without mutating output.
   - Entering Insert mode (`i`/`a`/`A`) automatically snaps the cursor back into `[promptStart, doc.len()]`.

## 2. Formal Specification Matrix (`proofs/Emaki/`)

| Module | Key Invariants Proved | Target Rust Module |
| --- | --- | --- |
| `Emaki/Doc.lean` | `applyEdit_length`, `mapPos_le_newLen`, `mapPos_mono`, `Selection.clamp_wf`, `readonly_rejects_user_edit`, `Range.mapThrough_wf` | `emaki-core::doc` |
| `Emaki/History.lean` | `trim_le_budget`, `push_le_budget`, `undo_redo_roundtrip`, `reset_empty` | `emaki-core::history` |
| `Emaki/Heightmap.lean` | `lineStart_strict_mono`, `lineTop_strict_mono`, `lineAtHeight_lineTop`, `lineAtHeight_lt`, `visibleRange_wf` | `emaki-core::heightmap` |
| `Emaki/Decor.lean` | `mapMark_wf`, `resolvePlainColor_mark_wins`, `resolveRichColor_mark_wins`, `combineOpacity_le` | `emaki-core::decor` |
| `Emaki/Highlight.lean` | `invalidateFrom_valid`, `advanceFrom_eq_full`, `incremental_tokens_eq_full`, `converge_checkpoint` | `emaki-core::highlight` |
| `Emaki/Diff.lean` | `applyDiff_sound`, `alignHunk_balanced` | `emaki-core::diff` |
| `Emaki/Vim.lean` | `escape_returns_normal`, `docBoundary_returns_normal`, `blur_clears_operator_pending`, `clampNormalCol_wf` | `emaki-core::vim` |
| `Emaki/Rich.lean` | `clampMetrics_wf`, `mapRichSpan_wf`, `clampBlockLayout_wf`, `mapRichElement_wf`, `RichDocWf`, `resolveOptBool_explicit_false` | `emaki-core::rich` |
| `Emaki/Canvas.lean` | `BBox.fromCorners_wf`, `ShapeKind.bbox_wf`, `Camera.clamp_wf`, `hitTest_mem`, `addShape_undo_roundtrip`, `deleteShape_undo_roundtrip` | `emaki-core::canvas` |
| `Emaki/Hop.lean` | `feedChar_jump_in_bounds`, `feedChar_pending_wf`, `feedKeys_jump_in_bounds` | `emaki-core::hop` |
| `Emaki/TermShell.lean` | `applyShellInput_preserves_output`, `applyShellInput_preserves_insert_wf`, `navigateTo_preserves_doc`, `enterShellInsert_in_shell_line`, `appendOutputAndPrompt_wf` | `emaki-core::term` |
| `Emaki/Format.lean` | `trimTrailingWs_length_le`, `trimTrailingWs_idempotent`, `trimTrailingWs_preserves_nonWs`, `PreservesSemantics` | `emaki-core::format` |
| `Emaki/Chat.lean` | `editComposer_preserves_history`, `submitComposer_wf`, `appendStreamById_preserves_composer_and_finalized`, `appendStreamById_wf`, `navigateHistory_readOnly` | `emaki-core::chat` |
| `Emaki/Protocol.lean` | `wire_eq_direct`, `wire_snapshot_eq_direct`, `runDirect_append` | `emaki-core::protocol` / `emaki-wasm` |
| Existing `Parser`, `Screen`, `ScreenProofs`, `Sgr`, `Term`, `Width`, `Snapshot`, `Render`, `Flow`, `Gpu`, `Shader` | Retained intact (84 total Lake jobs) | `emaki-core::term` / oracle |

## 3. Architectural Decisions (Resolved via Riela Review)

### 3.1 Single State Owner per Mode (Explicit Ownership Boundary)
- **Native GPUI Code Mode (`kit::CodeEditorPart` — GPUI Kit Adapter Exception)**: GPUI Kit's `EditorState` is the sole authoritative owner of the interactive rope, selection, undo stack, tree-sitter highlighting, and IME state (maximizing reuse of GPUI Kit's editor). `emaki-core` supplies pure stateless services (`format_document`, `HopSession`, `VimController` command translation, `Diff`) that apply edits through GPUI Kit's undo-recording APIs (`replace_text_in_range` / `InputEditsEvent`), NEVER `EditorState::set_value`.
- **Shared Backend Modes (`Rich`, `Canvas`, `Terminal`, `Chat`, and `Canvas/WASM` Code Mode)**: `emaki-core` is the sole authoritative state owner, driven through the deterministic `FrontendCommand → BackendEngine::dispatch → RenderFrame / StatePatch` protocol (`Emaki/Protocol.lean`). This ensures zero split-brain in native GPUI while allowing the browser Canvas/WASM frontend to delegate 100% of domain logic to `emaki-core`.
- **Rich + Media + Canvas Mode**: `emaki-core::RichStore` + `Document` + `CanvasDoc` is the authoritative document model (with pairwise unique element IDs and unique `U+FFFC` anchor positions matching `src/rich/store.ts:251`). Phase 1 spike must demonstrate cross-block selection, delete+undo restoring media/canvas, IME commit, and actual video playback/seek (with poster-only fallback explicitly defined).
- **Terminal Mode**: Two explicit sub-modes with a single unified dispatcher (`Emaki/TermShell.lean: stepUserAction`):
  1. **Shell-Line Mode**: Immutable scrollback/output `[0, promptStart)` + editable single-line shell input `[promptStart, doc.len()]` (newlines rejected by `isShellLineEdit`; multiline paste/continuation handled explicitly). Navigating into `[0, promptStart)` automatically transitions to `.normal` mode (`navigateTo_preserves_insert_wf`), and async output arriving while typing shifts `promptStart` and `cursor` atomically (`insertAsyncOutput_preserves_inputLine`). OSC 133 marks prompt boundaries when shell integration is available.
  2. **Alternate-Screen / Raw PTY Mode**: Full-screen and main-screen interactive TUI programs (e.g., `vim`, `less`, `fzf`) forward raw input directly to the PTY; Phase 1 spike decides whether `libghostty-vt` or the Rust port of `Emaki/Parser.lean`+`Screen.lean` owns the live cell grid. Vim/Hop copy-mode operates on a frozen snapshot.

### 3.2 Per-Language Syntax Architecture (Zed & GPUI Kit Model)
Zed and GPUI Kit (`gpui-component::highlighter`) share the same 4-layer incremental syntax architecture:
1. **`LanguageRegistry` + `LanguageConfig` (`GrammarConfig`)**:
   - Maps file extensions / filenames / fence info to a `tree_sitter::Language` grammar + 3 Tree-sitter S-expression queries (`highlights.scm`, `injections.scm`, `locals.scm`). Note: in `gpui-component 0.11.0`, grammar resources (`highlighter::LanguageRegistry`) and editing rules (`input::language_config::set_language_config` for `AutoClosingPair`, `BracketPair`, `IndentationRules`) have separate registration APIs.
   - GPUI Kit exposes 41 standardized Zed-compatible capture names (`HIGHLIGHT_NAMES`: `keyword`, `function`, `type`, `string.escape`, `comment.doc`, `emphasis`, `emphasis.strong`, `title`, `link_uri`, etc.) mapped through `HighlightTheme`.
2. **Incremental `Rope` + `Tree` (`SyntaxMap` / `SyntaxHighlighter`)**:
   - On every edit, `tree_sitter::InputEdit` updates the existing CST incrementally; only visible byte ranges are queried.
3. **Nested Language Injections**:
   - Embedded languages (Markdown code fences, HTML `<script>`/`<style>`, etc.) are handled internally by `gpui_component::highlighter` and verified through its public capture/style APIs.
4. **Minimal-Build Language Strategy for `emaki-gpui`**:
   - Enable `gpui-component` with `default-features = false` and a curated core feature set (`tree-sitter`, `tree-sitter-rust`, `tree-sitter-typescript`, `tree-sitter-markdown`, `tree-sitter-json` via `tree-sitter`), with optional `all-languages` feature flag.
   - **Cargo feature unification note**: `gpui-component 0.11.0` transitively enables `gpui-pre`'s default features (`wayland`, `x11`, `windows-manifest`). On macOS, platform-specific deps are `cfg`-gated by Cargo, so Phase 1 measures actual clean & incremental macOS build timings before deciding whether an upstream patch is worthwhile.

### 3.3 Coordinate Unit Contract
- **Lean 4 specs**: Unicode scalar (`Char`) indices (`List Char`) with exact CodeMirror replacement-endpoint `mapPos` semantics (`mapPos_replace_endpoints`).
- **`emaki-core` (Rust)**: UTF-8 byte offsets with char-boundary and grapheme-cluster invariants (for Vim motions and Hop targets).
- **GPUI / macOS IME**: UTF-16 code units converted at the `EntityInputHandler` boundary.
- **Terminal grid**: `(row, col)` cell coordinates with `Emaki/Width.lean` display widths.

### 3.3 Syntax Formatter Semantic Contract
- **JSON**: Strict tokenizing/structural pretty-printer; invalid JSON returns unchanged text with a diagnostic (never corrupts content).
- **Rust / TypeScript**: String-, raw-string-, and comment-aware brace indentation & trailing-whitespace normalization; optional external formatter hook (`rustfmt` / `biome`) when present.
- **Markdown**: Fence-aware normalization that preserves fenced code blocks and intentional 2-space hard line breaks.

### 3.4 Platform Backends & Persistence
- **PTY**: POSIX `openpty`/`forkpty` (zero extra deps on macOS/Linux) or `portable-pty` evaluated in Phase 1 spike.
- **Images**: GPUI built-in `img(...)` decoding (PNG/JPEG/WebP/SVG) with missing-asset fallback card.
- **Video**: Native macOS `AVFoundation` / frame-decoder spike with poster + timeline scrubber fallback.
- **Persistence**: Versioned JSON envelope (`emaki-rich-v1`) storing prose, inline spans, block layouts, media asset paths, and `CanvasDoc` shapes/camera.

### 3.5 Lean-to-Rust Verification Bridge & Build Budgets
- Extend `proofs/Main.lean` (`oracle`) for differential testing against `emaki-core` across `Doc`, `Heightmap`, `Hop`, `TermShell`, `Rich`, `Canvas`, and `Format`.
- Verified minimal crate pins: `gpui-component = "0.11.0"` (`default-features = false`, features: `tree-sitter`, `tree-sitter-rust`, `tree-sitter-typescript`, `tree-sitter-markdown`) + `gpui = { package = "gpui-pre", version = "0.3.14", default-features = false }`.
- Budgets: `emaki-core` clean check < 2s / unit tests < 0.2s (0 external deps); `emaki-gpui` incremental check < 3s with `sccache`. Fallback to plain `cargo test` when `cargo-nextest` or `sccache` is unavailable.

## 4. Frontend / Backend Separation & Composable Kit Architecture

All domain state, editing semantics, layout math, syntax/formatting, Vim/Hop, Rich/Media/Canvas models, Terminal shell/VT state, and Chat session state live in the **target-agnostic Rust backend (`emaki-core`)**, which compiles natively AND to `wasm32-unknown-unknown` with **zero external dependencies**.

Frontends are thin rendering + input adapters communicating through a single deterministic protocol (`Emaki/Protocol.lean`: `FrontendCommand → BackendEngine::dispatch → RenderFrame / StatePatch`):

```
emaki (Cargo Workspace)
├── proofs/                    # Lean 4 source of truth (zero sorry/admit/axiom)
├── crates/emaki-core/         # Pure std, ZERO deps, native + wasm32 backend
│   ├── doc, history, heightmap, palette, decor, highlight, diff, vim
│   ├── format, hop, rich, canvas, term (TermShell + VT/SGR)
│   ├── chat                   # ChatSession (History + Streaming + Composer + Attachments)
│   └── protocol               # FrontendCommand, RenderFrame, StatePatch, binary/JSON codec
├── crates/emaki-wasm/         # Thin wasm32 bridge for browser HTML Canvas frontend
│                              # (Canvas ONLY forwards input commands & paints RenderFrames)
├── crates/emaki-gpui/         # Reusable GPUI Kit library + thin standalone demo bin
│   ├── kit::CodeEditorPart    # Embeddable GPUI Kit code editor + syntax format + Vim/Hop
│   ├── kit::RichEditorPart    # Embeddable rich text + image/video/canvas editor
│   ├── kit::DrawCanvasPart    # Embeddable Nodetto-style vector drawing canvas
│   ├── kit::TerminalPart      # Embeddable shell-line + PTY terminal with Vim/Hop
│   ├── kit::ChatHistoryPart   # Embeddable virtualized chat message stream (Markdown/Media/Canvas + Vim/Hop)
│   ├── kit::ChatComposerPart  # Embeddable multi-line chat input with attachments & Vim
│   └── kit::ChatView          # Composed Chat screen (ChatHistoryPart + ChatComposerPart)
```

### 4.1 Using `emaki-gpui` as a Reusable Rust Kit
External Rust applications depend on `emaki-gpui` (and/or `emaki-core`) as a library crate and compose individual parts directly inside their own GPUI windows/views—for example:
- Embedding `ChatHistoryPart` + `ChatComposerPart` (or `ChatView`) inside an AI agent app.
- Embedding `CodeEditorPart` + `TerminalPart` inside an IDE or notebook app.
- Embedding `DrawCanvasPart` inside a note-taking or diagramming app.

### 4.2 Canvas + WASM Thin Frontend Strategy
For web/Canvas hosts (including the existing browser Canvas renderer in `src/render/`):
- `emaki-wasm` exports a minimal command-batching boundary (`dispatch_batch(bytes) -> RenderFrameBytes`).
- All editing, Vim, Hop, Chat, Rich, Canvas, and Terminal state transitions run inside the compiled Rust backend (`emaki-core`), eliminating TypeScript/Rust logic duplication (`Protocol.wire_eq_direct`).

## 5. Boundary & Compatibility Guarantees

- TypeScript core (`src/`, `package.json`) remains completely untouched and independent of Rust/GPUI.
- `test/boundary.test.ts` continues to enforce core independence while explicitly allowing `Cargo.toml`, `Cargo.lock`, `crates/`, and ignoring `target/` and `.mise/`.
