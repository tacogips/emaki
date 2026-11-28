# Design: emaki/term and the Wails terminal example

**Status.** Implemented.

## Goal

A terminal emulator drawn by emaki, hosted in a Wails window, that does as little render work as it can,
keeps sessions alive without a window, and whose core is derived from a Lean model with proofs.

## Layers

| Layer | Where | Role |
| --- | --- | --- |
| Model and proofs | `proofs/Emaki/*.lean` | Parser, screen, SGR, width, snapshot, render feed, flow control. Source of truth. |
| Core | `src/term/{parser,screen,sgr,width,terminal,snapshot,render}.ts` | Port of the model. No DOM. |
| Session | `src/term/session.ts` | Time-boxed parsing, acknowledgements, checkpoints. No DOM. |
| Backend adapter | `src/term/backend.ts`, `ws-backend.ts` | `TerminalBackend` interface; in-memory and WebSocket implementations. |
| View | `src/term/view.ts` | `createTerminal`: a read-only emaki editor fed one transaction per frame. |
| Host | `examples/wails-terminal` | Go: pseudo-terminal, sessions, flow control, loopback WebSocket server. |

emaki core stays free of native hosts: `src/term` knows only the `TerminalBackend` interface.

## Decisions

**D1. The parser and screen run in TypeScript, next to the renderer.** Selection, copy, scrollback and
resize all read the buffer; a Go-side buffer would need a copy in the frontend anyway. The Go side moves
bytes and never interprets them.

**D2. Lean first.** Behaviour is defined in Lean, proved there, then ported. Data (tables) is generated.
The port is checked against the compiled model by a differential test. See `proofs/README.md` for the
exact boundary between proof and test.

**D3. The view is an emaki editor.** Each frame the rows that changed are written into a read-only
document as one transaction. This reuses what the editor already does well: unchanged lines keep their
shaped runs and GPU segments, and scrolling only moves line slots. Costs avoided: no syntax highlighter,
no line numbers, no undo history, no wrapping (the terminal wraps by columns itself).

**D4. Render load.**
- Output is applied to the document at most once per frame; the first change after an idle frame is
  applied immediately so an echo is not delayed by a frame.
- The frame edit compares only rows that can have changed: scrollback rows are immutable, so lines that
  were scrollback last frame are skipped without comparison.
- Palette foregrounds are language tokens (no per-frame key over all decorations). Backgrounds,
  attributes and direct colours are marks, built only for lines near the viewport.
- Synchronized output (mode 2026) withholds frames, for at most one second.
- Parsing is time-boxed (8 ms slices, 16 KiB pieces) and acknowledged only when done, so a flood is
  throttled at the pseudo-terminal instead of queueing in the page.

**D5. Persistent sessions are a backend capability.** A backend that implements `checkpoint` keeps the
frontend's last snapshot and every output byte after it. On attach it sends the snapshot, then the bytes.
The frontend takes checkpoints only between escape sequences and between UTF-8 characters, which is the
condition of the `Snapshot.resume` theorem. The backend holds no terminal state of its own.

**D6. Lossless when detached.** A detached session reads until its replay log is full (8 MiB) and then
stops reading, which blocks the application rather than dropping output.

**D7. Transport.** A WebSocket on `127.0.0.1` with binary frames. The URL carries a random token created
at startup; a connection without it is refused before the upgrade. Wails v2 events carry JSON strings and
would need base64 for bytes.

**D8. Window close.** With persistent sessions the Wails window hides instead of closing. The page
detaches when hidden and reattaches when shown, so a hidden window parses and draws nothing.

## Renderer bookkeeping in Lean

`proofs/Emaki/Gpu.lean` models three parts of the existing renderer and proves their safety properties:
atlas cell placement (cells never overlap, across frame budgets, growth and reset), segment block
allocation (a block is never owned twice and never beyond the limit), and the instance buffer layout
(blocks occupy disjoint byte ranges). `test/render/gpu-oracle.test.ts` compares the real classes with the
model.

`proofs/Emaki/Shader.lean` transcribes the vertex and fragment shaders and the blend function into
integer arithmetic and proves their properties (instance bytes round-trip, corners land on layout pixels,
gutter clipping, blending bounds). `npm run conformance` draws random scenes with the real shaders on a
WebGL2 context in Chromium and WebKit and compares every pixel with the model.

## Known limits

- Double-width characters are drawn with the font's own advance. A font whose wide glyphs are not exactly
  two cells wide puts later text off the grid. Fixing it needs a fixed-advance mode in the core layout.
- No reflow on resize: rows are cut or padded.
- No mouse reporting to applications; the wheel always scrolls the scrollback.
- IME composition is forwarded on `compositionend`; the preedit display is the editor's and is untested
  with a real input method.
- Sessions live in the application process. They survive the window, not the application.
- The native window is exercised by a scripted self-test (`EMAKI_TERM_SELFTEST=1`): it types a command,
  checks the echo was drawn with WebGL, hides and shows the window, and checks the session resumed. It
  needs a display, so it is run by hand rather than by the test suite.
