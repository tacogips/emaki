# wails-p02-frontend: TypeScript frontend, host adapter, mock bindings and the V0 baseline

- **Wave:** 1
- **dependsOn:** none
- **Design:** `design-docs/specs/design-wails-editor.md` §2, §5, §6, §7 (mock part) and D2, D3, D4, D10. Behavior baselines: `design-tauri-editor.md` §7 and `design-vim.md` §7/§7.1. Contracts are in `impl-plans/active/wails-editor-00-overview.md` (C1–C6).
- **writePaths:**
  - `examples/wails-editor/package.json`
  - `examples/wails-editor/package-lock.json`
  - `examples/wails-editor/tsconfig.json`
  - `examples/wails-editor/vite.config.ts`
  - `examples/wails-editor/index.html`
  - `examples/wails-editor/style.css`
  - `examples/wails-editor/src/env.d.ts`
  - `examples/wails-editor/src/backend.ts`
  - `examples/wails-editor/src/main.ts`
  - `examples/wails-editor/src/mock-bindings.ts`
  - `examples/wails-editor/node_modules` (artifact root)
  - `examples/wails-editor/dist` (artifact root)
  - `tmp/wails-editor-20261125/wails-p02-frontend` (artifact root)
  - `impl-plans/progress/wails-p02-frontend.md`
- **sharedPaths:** none

## Intent and context

Port `examples/tauri-editor/src/main.ts` to Wails. Behavior and DOM stay the same. All native calls go through one thin adapter (`src/backend.ts`) over `window.go.main.App` and `window.runtime`. The adapter imports no Wails package and no generated `wailsjs`. The frontend may import only the public entries `emaki`, `emaki/vim` and `emaki/languages`, plus its own relative modules.

**Imitate:**

- `examples/tauri-editor/src/main.ts`: whole-file structure. Keep `docId`, `clean` baseline, `token`, `busy`/`run`, `mount`, `save`, `openNamed`, `ex`, keymap flows and the capture-phase shortcuts.
- `examples/tauri-editor/src/mock-ipc.ts`: the mock shape.
- `examples/tauri-editor/{vite.config.ts,tsconfig.json,index.html,style.css,src/env.d.ts}`: copy, then apply the changes below.

## Step 0: V0 root baseline (do this first, before creating any file)

From the repository root, run `npm test` and log it to `tmp/wails-editor-20261125/wails-p02-frontend/v0-root-test.log`. Record the exit status and the passed and total test counts. The intake expects ≥1906.

This must come first: once `examples/wails-editor/src/*.ts` exist, the existing boundary walk scans them until p03 adds the exclusion. Do **not** run root `npm run check` or `npm test` after creating files. Root gates belong to p03 and reconciliation.

## Non-goals

- No Go files, no `wails.json`, no `.gitignore` (p01) and no `scripts/smoke.mjs` (p04).
- No root files: root `tsconfig.json` is p03's and README is p05's.
- No edits under `examples/tauri-editor` and no `examples/shared`.
- No `traceDirty`, no CSP and no `@wailsio/runtime` or `@tauri-apps/*` dependency.

## File-level changes

### `package.json`

- Fields: `name: "emaki-wails-editor"`, `private: true` and `type: "module"`.
- Scripts are the C3 set. `devDependencies` are the exact pins from C3; no `dependencies`.
- Run `npm install` in `examples/wails-editor` to produce `package-lock.json`.

### `vite.config.ts`

Copy the tauri-editor config and change only:

- `server.port: 1421` (`strictPort: true`).

Keep:

- the exact regex aliases `^emaki$`, `^emaki/vim$` and `^emaki/languages$` pointing to `<repo>/src/...`
- `server.fs.allow: [repoRoot]`
- `base: './'`
- `build: { target: 'es2022', outDir: 'dist', emptyOutDir: true }`

### `tsconfig.json`

Identical to the tauri one: the same `paths` and `include: ["src","vite.config.ts"]`.

### `index.html` and `style.css`

- Copy them verbatim from tauri-editor: the C4 ids, the linked stylesheet, and no inline script or style.
- Title `Untitled — emaki`.

### `src/env.d.ts`

The Vite client reference.

### `src/backend.ts`

- Declare a global `Window` typing:
  - `go: { main: { App: {…C1 methods returning Promise…} } }`
  - `runtime: { WindowSetTitle(t: string): void }`
- Export the `backend` object with exactly the design §5 interface:
  - `initialPath`, `pickOpenPath`, `pickSavePath`, `confirmOpenPath`, `confirmDiscard`
  - `readTextFile`, `writeTextFile`
  - `startDirtySession`, `setDirty(epoch, seq, dirty)`
  - `quit`, `setTitle`
- Every method reads `window.go.main.App.X` **at call time**, never at module load.
- Map `""` results to `null` for `initialPath`, `pickOpenPath`, `pickSavePath` and `confirmOpenPath`.

### `src/main.ts`

This is a port of the tauri `main.ts`. Apply these substitutions; everything else keeps the same behavior:

| Tauri code | Wails code |
|---|---|
| `invoke('initial_path')` and friends | the matching `backend.*` calls |
| `getCurrentWindow().setTitle` + `flushTitle` latest-wins chain | `backend.setTitle(t)` called synchronously inside `title()`; delete `pendingTitle`, `inflight` and `flushTitle` |
| `getCurrentWindow().destroy()` in `:q`/`:q!`/`:wq` | `await backend.quit()` |
| `onCloseRequested` registration | removed (Go `OnBeforeClose` handles it) |
| `./mock-ipc` | `./mock-bindings` (same `import.meta.env.MODE === 'mock'` guard, awaited before anything else) |
| `__tauriEditorMock` hooks in `mount` | `__wailsEditorMock` (`text`, `dispatchIdentity`, `dirtyAtFocus`) |
| `emaki-tauri-editor.*` storage keys | C6 keys |
| `traceDirty` | removed |

**Dirty sync (WAILS-DESIGN-01).**

- After the mock install and before the first `mount`, run `const epoch = await backend.startDirtySession()`. Keep a module-level `let dirtySeq = 0` and `lastSentDirty: boolean | undefined`.
- In `title()`: when `dirty !== lastSentDirty`, set `lastSentDirty = dirty`, then `void backend.setDirty(epoch, ++dirtySeq, dirty).catch(e => status.textContent = String(e))`.
- This also sends once on the first `title()`.

### `src/mock-bindings.ts`

`export function install()` implements C5:

- **Globals.** It sets `window.go = { main: { App } }` and `window.runtime = { WindowSetTitle }`, and creates `window.__wailsEditorMock`, reading `__wailsEditorMockSeed`.
- **Method semantics.** Each `App` method is `async`, pushes its Go name to `calls`, and mirrors the tauri mock:
  - `deferWrite` stores a pending resolver as `releaseWrite`.
  - `failWrite` rejects with `write failed: <p>: mock`.
  - A missing file rejects with `file not found: <p>`.
  - Cancel and declined results resolve `""`.
  - `Quit` only records the call.
- **`StartDirtySession`:**
  1. Read `sessionStorage['emaki-wails-editor.mock.dirtyEpoch']` (missing counts as 0) and add 1.
  2. Write the result back and set `mock.epoch` to it.
  3. Reset the accepted seq to 0 and `dirty` to `null`.
  4. Return the epoch.
- **`SetDirty(e,s,d)`:** pushes to `dirtyCalls` and to `calls`. It applies the update only if `e === mock.epoch && s > acceptedSeq`.
- **`WindowSetTitle(t)`:** pushes to `titles` only.

## Key pitfalls

- Reading `window.go` at module load breaks mock ordering. Read it per call.
- Do not keep the async title chain: Wails `WindowSetTitle` is synchronous.
- The first `title()` must send `SetDirty`, or Go never learns the initial clean state for a new epoch.
- Use `seq` from a single module counter; never reset it inside `mount`.
- `confirmOpenPath`, `pickOpenPath` and `initialPath` paths must be used verbatim; never normalize them in TS.
- Do not import `@codemirror/*` directly; emaki resolves CodeMirror from the root `node_modules`.
- Tests and smoke run in mock mode. The production build must contain neither `__wailsEditorMock` nor `mock.dirtyEpoch`.

## Verification (cwd `examples/wails-editor` unless noted; log to `tmp/wails-editor-20261125/wails-p02-frontend/`)

| command | must show |
|---|---|
| (root, step 0) `npm test` | baseline recorded (exit status and counts) |
| `npm install` | exit 0; `package-lock.json` created |
| `npm run check` | exit 0 |
| `npm run build` | exit 0; `dist/index.html` exists |
| `grep -rE '__wailsEditorMock\|mock\.dirtyEpoch' dist` | exit 1 (no match) |
| `grep -rnE "from '(@tauri-apps\|@wailsio\|\.\./)" src` | exit 1 (no match) |
| `grep -nE '<style\|<script>' index.html` | exit 1 (no inline style or script) |

## Acceptance criteria

- Every file listed exists, and the C3 scripts and pins are exact.
- `backend.ts` is the only module touching `window.go` and `window.runtime`, apart from the mock.
- The C4 ids, C5 mock API and C6 keys are present.
- The verification table holds, and the V0 baseline is recorded in the progress log.
- No file outside `writePaths` changed (hashes are recorded).

## Implementation progress

Frontend implementation and plan-local checks completed; V0 passed 1,906/1,906 before frontend creation. See `impl-plans/progress/wails-p02-frontend.md` for hashes and logs. Formal review and dependent smoke/integration work remain downstream.
