# Terminal (emaki/term) and Wails terminal: plan, state and handover

Last updated 2026-11-26. Nothing in this work is committed yet; see "Working tree" below.

## Goal

A terminal emulator drawn by emaki in a Wails window, with minimal render load, sessions that survive
their window (as a backend adapter), and an implementation derived from Lean 4 models with proofs,
including the renderer's WebGL side as far as it can be modelled.

Standing instructions from the user:

- Lean first: define and prove in `proofs/`, then port to TypeScript; generate tables from Lean.
- Lean is installed through mise (`proofs/mise.toml`), not Homebrew/elan.
- Design and implementation are done by the same model (Fable 5.2), not delegated to other models.
- State plainly what is proved and what is only tested.

## Where things are

| Path | Content |
| --- | --- |
| `proofs/Emaki/*.lean`, `proofs/Main.lean` | Models, proofs, and the `oracle` executable (table generator and differential-test oracle) |
| `proofs/README.md` | Every theorem, the Lean↔TypeScript mapping, and the boundary between proof and test |
| `src/term/` | Terminal core, session, backends, view (`createTerminal`); exported as `emaki/term` |
| `src/term/generated/` | Tables written by `oracle gen`; do not edit |
| `test/term/`, `test/render/gpu-oracle.test.ts` | Unit, view and differential tests |
| `scripts/gpu-conformance.mjs` | Real shaders on WebGL2 (Chromium, WebKit) against the Lean shader model |
| `examples/wails-terminal/` | Go backend (PTY, sessions, flow control, WebSocket) and the frontend |
| `design-docs/specs/design-terminal.md` | Design decisions D1–D8 and known limits |

## Done

1. **Lean models and proofs** (no `sorry`, standard axioms only)
   - `Parser`: transition table, `step`, chunk independence, buffer bounds, fast-path agreement, clean ground state.
   - `Screen`, `ScreenProofs`, `Term`: every operation and the whole pipeline preserve the grid invariant (`Session.write_wf`).
   - `Sgr`, `Width`: pen updates; width tables sorted and disjoint.
   - `Snapshot`: `decode (encode t) = some t`, `check ↔ WF`, `resume` (reattach equals never detaching).
   - `Render`: frame edit correctness (`apply_diff`), style runs cover the text, column offsets monotone.
   - `Flow`: outstanding bytes bounded; reader resumes after full acknowledgement.
   - `Gpu`: atlas shelf packing (no overlap, through growth/reset), segment block allocator (no double ownership), instance buffer layout.
   - `Shader`: instance byte encoding round trip, vertex transform, gutter clip, blending bounds.
2. **TypeScript port** `src/term`: parser, screen, sgr, width, terminal, snapshot, render feed; session (time-boxed parsing, acks, checkpoints); `TerminalBackend` with memory and WebSocket implementations; `createTerminal` view on a read-only editor (one transaction per frame, changed rows only).
3. **Core change**: `EditorHandle.setCursorStyle` (`src/editor.ts`, `src/editor-frame.ts`).
4. **Go backend** `examples/wails-terminal`: PTY, persistent sessions with checkpoint + replay log, flow control (port of `Flow`), loopback WebSocket with a per-launch token, `-headless` mode, `EMAKI_TERM_SELFTEST=1` mode.
5. **Boundary**: `examples/wails-terminal` registered as a native example in `test/boundary.test.ts` and `tsconfig.json`.
6. **Docs**: README sections `emaki/term` and `Wails terminal`, design doc, `proofs/README.md`.

## Verification (all passing at the time of writing)

| What | Command | Result |
| --- | --- | --- |
| Proofs | `cd proofs && mise x -- lake build Emaki oracle` | builds |
| Unit + differential tests | `npx vitest run` | 1944 passed |
| Types | `npx tsc --noEmit` | clean |
| GPU conformance | `npm run conformance` | Chromium and WebKit: 230,400 of 230,400 pixels identical to the model |
| Go | `cd examples/wails-terminal && mise x -- go vet ./... && mise x -- go test -race ./...` | ok |
| Browser smoke (mocked Go) | `node scripts/smoke.mjs` in the example | 12 passed |
| Real shell, headless | `node scripts/e2e.mjs build/bin/emaki-wails-terminal` | 9 passed |
| Native window | `EMAKI_TERM_SELFTEST=1 build/bin/emaki-wails-terminal` | echo drawn with WebGL2 in WKWebView; hide detaches, show resumes the same session |

Bugs found by these tests and fixed: a surrogate pair inside an escape sequence printed half a character
(differential test); output arriving before the attach settled was lost (real-shell e2e); a new script
imported a package the boundary test forbids.

One full-suite run failed once early on and its output was not captured. The exhaustive width test took
2.6 s alone and 4.6 s under load against a 5 s timeout, which is the probable cause; it now takes 0.8 s
and the fuzz tests have 30 s timeouts. Nine later full runs, three of them concurrent, passed.

## Findings to decide on

- **Atlas growth ceiling.** `GlyphAtlas.grow` allows 2048×2048 but can never get there: the ledger's
  16 MiB atlas limit counts the old texture while the new one is reserved, so 2048×1024 resets instead of
  growing (`Gpu.no_growth_to_full_size`, observed in `gpu-oracle.test.ts`). Decide which ceiling is intended.

## Remaining work, in suggested order

1. **Fixed two-cell advance for double-width glyphs.** Needs a grid mode in `src/layout/layout.ts` (advance
   = cell width × `charWidth`). Without it CJK text drifts off the grid with fonts whose wide glyphs are not
   exactly two cells. Model the column→x mapping in `Render.lean` first.
2. **Prove the wide-pair invariant** (a lead cell is always followed by its trail) for `Screen` operations.
   The operations already repair split pairs (`severAt`, `fixTail`); only the proof is missing.
3. **Lean models for what is still hand-written**: key encoding (`keys.ts`), UTF-8 decoding and the
   `utf8Missing` tracker, the WebSocket framing.
4. **Shader model coverage**: fractional positions and `SNAP_GLYPH`, device scales other than 1, scissor,
   `glyphPhase`/`glyphQuad`. Extend `Shader.lean` and the scenes in `scripts/gpu-conformance.mjs` together.
5. **Features**: reflow on resize, mouse reporting, wheel in the alternate buffer, IME check with a real
   input method, OSC 8 links, OSC 52 clipboard.
6. **Parsing off the main thread** (Web Worker holding `Terminal`, sending changed rows) if profiling asks for it.
7. **Sessions that survive the application** (a separate daemon behind the same `TerminalBackend`).
8. **Commit.** Suggested split: (a) `proofs/` + `src/term` + tests + docs, (b) `examples/wails-terminal` +
   boundary changes, (c) `src/editor*.ts` cursor style.

## How to change behaviour (the Lean-first loop)

1. Edit the model in `proofs/Emaki/`, fix the proofs: `mise x -- lake build Emaki oracle`.
2. Regenerate tables if they changed: `mise x -- lake exe oracle gen ../src/term/generated`.
3. Port the change to the function of the same name in `src/term/`.
4. `npx vitest run test/term test/render/gpu-oracle.test.ts`; the differential test names the first diverging case.
5. If the oracle's dump format changes (`dump` in `proofs/Main.lean`), change `dumpTerminal` in `test/term/support.ts` to match.

## Working tree

Modified: `README.md`, `package.json`, `src/editor.ts`, `src/editor-frame.ts`, `test/boundary.test.ts`, `tsconfig.json`.
New: `proofs/`, `src/term/`, `test/term/`, `test/render/gpu-oracle.test.ts`, `scripts/gpu-conformance.mjs`,
`examples/wails-terminal/`, `design-docs/specs/design-terminal.md`, this file.
