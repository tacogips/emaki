# Implementation Plan: Emaki GPUI Port (`gpui-port-00-overview`)

- **Design Reference**: `design-docs/specs/design-gpui-port.md`
- **Status**: Phase 0 Complete (Lean + Plan Reviewed by Riela `gpt-6.1-terra`, Codex `gpt-6.2-sol`, and Gemini 4 Neon)
- **Review Gate**: Phase 1 validation spikes approved; Phase 2+ gated on Phase 1 spike outcomes and Lean oracle fixtures.

## Phase 0: Lean 4 Formal Specifications & Riela Review (Current Phase)

### TASK-001: Core Editor Lean 4 Specs
- **Parallelizable**: Yes
- **Deliverables**: `proofs/Emaki/Doc.lean`, `History.lean`, `Heightmap.lean`, `Decor.lean`, `Highlight.lean`, `Diff.lean`, `Vim.lean`
- **Completion Criteria**:
  - [x] All 7 core modules compile with `lake build Emaki oracle`
  - [x] Zero `sorry` / `admit` placeholders
  - [x] Zero warnings

### TASK-002: Extended Feature Lean 4 Specs (Rich, Canvas, Hop, TermShell, Format)
- **Parallelizable**: Yes
- **Deliverables**: `proofs/Emaki/Rich.lean`, `Canvas.lean`, `Hop.lean`, `TermShell.lean`, `Format.lean`, `proofs/Emaki.lean`, `proofs/README.md`
- **Completion Criteria**:
  - [x] All 5 extended modules compile cleanly
  - [x] Reviewed via `riela` (`gpt-6.1-terra`), Codex (`gpt-6.2-sol`, 93-theorem axiom audit), and Gemini 4 Neon
  - [x] P0/P1 findings fixed in Lean (`Doc.mapPos` CodeMirror parity, `TermShell.stepUserAction_safe`, `RichDocWf` uniqueness, `Format.PreservesSemantics`, `Vim.replace -> underline`, `Hop.PairwisePrefixFree`, `History.live_undo_redo_roundtrip`, `Canvas.UniqueIds`)

## Phase 1: Validation Spikes, Oracle Protocol & Minimal Build Baseline (Next — After Plan Approval)

### TASK-003: Cargo Workspace, `mise.toml`, & GPUI Kit Capability Spike
- **Parallelizable**: No (foundation for Phase 2+)
- **Deliverables**: `Cargo.toml`, `mise.toml`, `crates/emaki-core/Cargo.toml`, `crates/emaki-gpui/Cargo.toml`, `.gitignore`, `test/boundary.test.ts`
- **Requirements**:
  - Mirror `../noko` and `../ign-template/rust-v1` profiles (`debug = "line-tables-only"`, `split-debuginfo = "unpacked"`, `[profile.dev.package."*"] debug = 0`, release `lto = true`, `codegen-units = 1`, `panic = "abort"`, `strip = true`).
  - Configure `sccache`, `CARGO_TERM_QUIET=true`, `cargo-nextest` (with `cargo test` fallback), `formal:verify` (with axiom audit), `test-core`, `timings`, `ci`.
  - Keep `emaki-core` at **zero external dependencies**.
  - Pin `gpui-component = 0.11.0` (`default-features = false`, minimal `tree-sitter` subset) and `gpui-pre = 0.3.14`; measure clean vs incremental macOS build timings via `cargo build --timings` (accounting for Cargo feature unification).
  - Spike-verify: (a) GPUI Kit `EditorState` undo-preserving edit APIs (`replace_text_in_range` / `InputEditsEvent`) for Format & Vim, (b) cross-block rich selection / delete+undo / video playback & seek, (c) real PTY async-output / OSC 133 / resize / copy-mode trace (`libghostty-vt` vs Lean VT port).

### TASK-003b: Lean-to-Rust Differential Oracle & Parity Fixtures (Gates Phase 2)
- **Parallelizable**: Yes (depends on TASK-003)
- **Deliverables**: `proofs/Main.lean` oracle subcommands + `crates/emaki-core/tests/lean_oracle.rs`
- **Verification**: Randomized differential tests comparing `emaki-core` against `proofs/.lake/build/bin/oracle` on Unicode/emoji/grapheme/wide-char/U+FFFC/shell-line/formatter semantic-preservation fixtures (invalid JSON `1 2`, Markdown fences & hard breaks, Rust raw strings, TS template literals).

## Phase 2: Pure-Rust Core Engine (`crates/emaki-core`) (Deferred until Plan Approval)

### TASK-004: Core Document, History, Heightmap, Decorations, Highlighter, Diff
- **Parallelizable**: Yes (depends on TASK-003)
- **Deliverables**: `crates/emaki-core/src/{doc,history,heightmap,palette,decor,highlight,diff,editor}.rs`
- **Verification**: Unit tests for all Lean-specified invariants; `cargo nextest run -p emaki-core` < 0.1s.

### TASK-005: Vim, Hop, Syntax Formatters
- **Parallelizable**: Yes (depends on TASK-004)
- **Deliverables**: `crates/emaki-core/src/{vim,hop,format}.rs`
- **Verification**:
  - Prefix-free Hop label generation and multi-key jump bounds tests.
  - Formatter idempotency tests for JSON, Rust, TypeScript, Markdown, PlainText.
  - Vim mode/cursor-shape/Escape/blur/operator tests.

### TASK-006: Rich Text, Nodetto-Style Canvas, and Ghostty/Lean Terminal Shell
- **Parallelizable**: Yes (depends on TASK-004, TASK-005)
- **Deliverables**: `crates/emaki-core/src/{rich,canvas,term}.rs`
- **Verification**:
  - `U+FFFC` anchor preservation across edits; image/video/canvas metrics clamping.
  - Canvas shape hit-testing, camera zoom clamping, undo/redo round-trip.
  - Terminal shell-line-only edit guard (`[prompt_start, len]`), immutable output prefix, Vim/Hop navigation across scrollback, Insert-mode cursor snap, ANSI SGR parsing, command execution.

### TASK-006c: Chat Backend & Frontend/Backend Protocol (`emaki-core::chat`, `emaki-core::protocol`)
- **Parallelizable**: Yes (depends on TASK-004, TASK-005, TASK-006)
- **Deliverables**: `crates/emaki-core/src/{chat,protocol}.rs`
- **Verification**:
  - `ChatState` tests: composer edits never mutate history, streaming chunks only update trailing streaming message, unique monotonic message IDs, Vim/Hop read-only history navigation.
  - Protocol tests: lossless codec round-trip (`wire_eq_direct`), identical `RenderFrame` output for direct vs serialized batch dispatch, `cargo check --target wasm32-unknown-unknown -p emaki-core` passes.

## Phase 3: Reusable GPUI Kit Parts (`crates/emaki-gpui`) & WASM Canvas Bridge (`crates/emaki-wasm`) (Deferred until Plan Approval)

### TASK-007: Composable GPUI Kit Library API & Code Editor Part
- **Parallelizable**: No (depends on Phase 2)
- **Deliverables**: `crates/emaki-gpui/src/{kit/mod.rs, kit/code_editor.rs, app.rs, color.rs, lib.rs, main.rs}`
- **Requirements**:
  - Export every surface as a standalone composable GPUI Kit part callable from external Rust crates (`CodeEditorPart`, `RichEditorPart`, `DrawCanvasPart`, `TerminalPart`, `ChatHistoryPart`, `ChatComposerPart`, `ChatView`) with explicit props/callbacks/handles.
  - Use `gpui_component::init`, `Root`, `Editor`, `EditorState`, `Button`, `Sizable`, `ButtonVariants`.
  - Follow Zed / GPUI Kit syntax architecture: `LanguageRegistry` + `LanguageConfig` (`highlights.scm`, `injections.scm`, `locals.scm`) + `input::language_config` (`AutoClosingPair`, `BracketPair`, `IndentationRules`), with selective `tree-sitter-*` Cargo features for minimal default builds and an optional `all-languages` feature flag.
  - Wire `Format` (`Cmd+Shift+F` / `:format`) via undo-preserving edit APIs, language switcher, file open/save, and Hop jump overlay (`EditorState::set_cursor_position`).

### TASK-010: Chat Screen Parts (`ChatHistoryPart`, `ChatComposerPart`, `ChatView`)
- **Parallelizable**: Yes (depends on TASK-006c, TASK-007)
- **Deliverables**: `crates/emaki-gpui/src/kit/{chat_history.rs, chat_composer.rs, chat_view.rs}`
- **Requirements**:
  - `ChatHistoryPart`: virtualized message stream supporting Markdown/code blocks with syntax highlighting, streaming assistant chunks, embedded Image/Video/Canvas blocks, and Vim + Hop jump navigation across history.
  - `ChatComposerPart`: multi-line input with attachments, Enter-to-send / Shift+Enter newline, Vim/plain mode, and draft/history recall.
  - `ChatView`: composed screen combining `ChatHistoryPart` + `ChatComposerPart`, usable both inside `EmakiWorkspace` (Tab 4) and standalone from external Rust crates.

### TASK-011: Thin WASM Backend Bridge (`crates/emaki-wasm`) for HTML Canvas Frontend
- **Parallelizable**: Yes (depends on TASK-006c)
- **Deliverables**: `crates/emaki-wasm/{Cargo.toml, src/lib.rs}` + thin TS Canvas adapter
- **Requirements**:
  - Export `FrontendCommand` batch dispatch and `RenderFrame` snapshot API over `wasm32-unknown-unknown` so the browser Canvas frontend delegates all state/logic to `emaki-core` and only paints returned frames.

### TASK-008: Rich Text + Embedded Image/Video + Nodetto-Style Drawing Canvas UI
- **Parallelizable**: Yes (depends on TASK-006)
- **Deliverables**: `crates/emaki-gpui/src/{rich_view,draw_canvas}.rs`
- **Requirements**:
  - Rich prose editing via GPUI Kit `Editor` + media insertion toolbar (`+ Image`, `+ Video`, `+ Drawing Canvas`).
  - Image block rendering (local/URL image support via GPUI `img` + fallback metadata frame).
  - Video block rendering with Play/Pause, seek/scrubber, duration readout, and frame/poster preview.
  - Nodetto-style interactive drawing canvas (`Pen`, `Rect`, `Ellipse`, `Line`, `Arrow`, `Select`, color palette, undo/redo, zoom, dot grid, live drag preview).

### TASK-009: Terminal Emulator Mode UI (Vim + Hop + Shell-Line Input)
- **Parallelizable**: Yes (depends on TASK-006)
- **Deliverables**: `crates/emaki-gpui/src/term_view.rs`
- **Requirements**:
  - Full scrollback + ANSI SGR rendering, highlighted active shell input line.
  - Vim Normal/Insert modes (`Esc`, `hjkl`/`w`/`b`/`gg`/`G`, `i`/`a`/`A` cursor snap).
  - Visual Hop jump label badges rendered over scrollback & screen (`f`/`s`).
  - PTY / shell command execution with command history (`Up`/`Down`) and strict shell-line-only input enforcement.

## Phase 4: Verification Gates

- **V1 (Lean)**: `mise run formal:verify` passes with 0 warnings, 0 `sorry`, 0 `admit`.
- **V2 (Core Tests)**: `mise run test-core` passes in < 1s with 0 external dependencies in `emaki-core`.
- **V3 (Lint)**: `mise run lint` (`cargo fmt --all -- --check` + `cargo clippy --workspace --all-targets -- -D warnings`) passes.
- **V4 (Workspace Build & Tests)**: `mise run test` and `mise run build` pass.
- **V5 (TS Boundary)**: `npm test -- test/boundary.test.ts` passes 9/9.
- **V6 (Build Audit)**: `cargo tree -p emaki-core` shows 0 external deps; `cargo build --timings` confirms minimal incremental rebuilds.
