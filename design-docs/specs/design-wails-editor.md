# Design: standalone Wails v2 editor example (`examples/wails-editor`) and native-toolchain independence of emaki core

**Status.** Accepted for implementation (revision 3).

Revision 3 resolves two comm-021642 findings:

- **WAILS-DESIGN-03 round 2:** the Vite exemption is limited to the full `server.watch` setting, and B5 adds a relocation regression (§12).
- **WAILS-DESIGN-04:** the mock epoch is kept in `sessionStorage` so it survives reloads, and the smoke captures the epoch on each document (§7).

Revision 2 resolved the design-review findings from comm-021640:

- **WAILS-DESIGN-01:** ordered dirty updates for the close guard (§3 "Close-guard state", G11, §7).
- **WAILS-DESIGN-02:** path spellings are kept exactly and never cleaned lexically (§3 "Path identity", G5–G7, G10 and G12).
- **WAILS-DESIGN-03:** context-scoped B2 exemptions (§12 B2 and B5).

**Scope.**

- A new self-contained subproject at `examples/wails-editor/`: a Wails v2 app with a Go backend and a TypeScript frontend. Its features match `examples/tauri-editor` as specified in `design-tauri-editor.md` §5–§8 and `design-vim.md` §7/§7.1.
- An audit (§11) showing that `src/` and the root toolchain have no Rust/Go/Tauri/Wails coupling, and an extension of `test/boundary.test.ts` (§12) that guards the result.
- Minimal root wiring: one `tsconfig.json` exclude entry, the boundary test, and a README section.

**Unchanged.** `src/`, the root `package.json` and `package-lock.json`, `vite.config.ts`, `vitest.config.ts`, `scripts/*.mjs`, `examples/index.html`, the root `.gitignore`, and everything in `examples/tauri-editor/`. The work is on local `main` (base `4ce559b`); `origin/main` is ignored.

**Non-goals.**

- Wails v3 (alpha) and any Wails npm package (`@wailsio/runtime`). The v2 runtime is injected by the webview as `window.go` and `window.runtime`.
- Moving shared frontend code into `examples/shared` and refactoring `tauri-editor` onto it (decision D2).
- The Tauri-only `traceDirty` diagnostic flag (`design-vim.md` §7). It was a native-bug probe, not a feature.
- A Content-Security-Policy (Wails v2 has no CSP config), installers and app bundles beyond `wails build` defaults, code signing, atomic writes, CRLF preservation, non-UTF-8 encodings, multi-window or tabs. These match the Tauri non-goals (`design-tauri-editor.md` §2).

## 1. Baseline (HEAD 4ce559b)

- **Tauri example.** `examples/tauri-editor/src/main.ts` (148 lines) calls the native side only through `invoke(<command>, args)` and `getCurrentWindow()` (`setTitle`, `destroy`, `onCloseRequested`). Rust commands in `src-tauri/src/lib.rs`: `initial_path`, `pick_open_path`, `pick_save_path`, `confirm_open_path`, `confirm_discard`, `read_text_file` and `write_text_file`, guarded by a granted-path set. `src/mock-ipc.ts` exposes `window.__tauriEditorMock`. `scripts/smoke.mjs` runs an in-process Vite server in `mock` mode plus Playwright Chromium, and prints a JSON summary.
- **Consuming emaki.** Exact Vite aliases and TS `paths` map `emaki`, `emaki/vim` and `emaki/languages` to `../../src/...`. There is no `file:` dependency, and CodeMirror resolves once from the root `node_modules`.
- **Root wiring for Tauri.** The `tsconfig.json` `exclude` lists `examples/tauri-editor`. `vite.config.ts` has explicit `inputs` (used for both build and `optimizeDeps.entries`) and `server.watch.ignored: ['**/tauri-editor/src-tauri/**']`. `.gitignore` lists `src-tauri/target/` and `src-tauri/gen/`. `test/boundary.test.ts` skips `examples/tauri-editor` in its whole-repo walk.
- **Boundary test today.** It walks the repository (skipping `node_modules`, `dist` and `examples/tauri-editor`). Every `.ts/.mjs/.html` file may import only allow-listed packages (`src/`: `@codemirror/state|commands`). It forbids a few legacy text tokens and keeps `src/vim` imports out of core. It has **no** native-toolchain rule.
- **Test baseline.** 1906 root tests (intake). Implementation step V0 (§13) re-measures it before any edit.
- **Toolchain.** Go is available only as `mise x go@1.27.3 -- go …`. The Wails CLI is not installed. Go commands could not be run in the design sandbox (the permission mode denied them), so the Wails v2 patch version and module reachability are resolved in implementation (V5).

## 2. Layout

```
examples/wails-editor/
  .gitignore              build/, wailsjs/, package.json.md5 (dist/ and node_modules/ are already ignored repo-wide)
  package.json            private, type module; own package-lock.json (committed)
  tsconfig.json  vite.config.ts  index.html  style.css
  src/env.d.ts            /// <reference types="vite/client" />
  src/backend.ts          thin host adapter: typed wrapper over window.go.main.App and window.runtime (§5)
  src/main.ts             app wiring, ported from tauri-editor/src/main.ts (§6)
  src/mock-bindings.ts    mock-mode only: installs fake window.go / window.runtime (§7)
  scripts/smoke.mjs       Playwright smoke with mocked Go bindings (§7)
  wails.json              Wails v2 project config (§4)
  go.mod  go.sum          module github.com/tacogips/emaki/examples/wails-editor (committed)
  main.go                 wails.Run with options, App binding, OnStartup and OnBeforeClose
  app.go                  App struct and bound methods (§3)
  fileio.go               pure helpers: cliPath, absolutize, readText, writeText, grant set
  dialogs.go              dialogs interface plus the Wails runtime implementation
  assets_production.go    //go:build production   →  //go:embed all:dist
  assets_dev.go           //go:build !production  →  empty embed.FS (dev proxies to Vite; vet/test need no dist)
  fileio_test.go  app_test.go
```

The frontend lives at the example root, not in a `frontend/` subdirectory, so `npm install/check/build/smoke` run from `examples/wails-editor` exactly as in the Tauri example. Generated Wails bindings (`wailsjs/`) are **not used** by the source and are git-ignored (decision D3).

## 3. Go backend

**Module and version.**

- `go.mod` pins `github.com/wailsapp/wails/v2` to the latest stable v2 release resolvable with `go@1.27.3`. It is recorded exactly in `go.mod`/`go.sum`, and the commit message names it.
- `go.mod` carries `ignore ./node_modules` (Go ≥1.25 directive), so `./...` never walks npm packages.
- The Wails CLI is installed at the **same** version (§10).

**State.** `App { ctx context.Context; dlg dialogs; mu sync.Mutex; granted map[string]struct{}; initial string; epoch uint64; dirtySeq uint64; dirty bool; quitting bool }`. A single `mu` guards all of these fields. The keys of `granted` are exact absolute path spellings (see "Path identity").

**Path identity (WAILS-DESIGN-02).** A path is never cleaned lexically. `filepath.Abs`, `filepath.Clean` and `filepath.Join` are not used on user paths, because collapsing `x/..` can name a different file when `x` is a symlink.

- **Absolute paths** are used verbatim, as given.
- **Relative paths** (only the CLI argument and the `ConfirmOpenPath` argument) become `cwd + string(os.PathSeparator) + p`, where `cwd` comes from `os.Getwd()`. The OS then resolves `..` after following symlinks.
- **Grants, authorization and I/O** all use that exact string:
  - the grant-set key
  - the string returned to the frontend
  - the path shown in the confirmation prompt
  - the argument `ReadTextFile`/`WriteTextFile` compare against the set (exact string equality)
  - the argument passed to `os.ReadFile`/`os.WriteFile`
- **Dialog paths.** Paths returned by the native dialogs are already absolute and are used verbatim.
- **Frontend.** The frontend sends back exactly the string Go returned.
- **Spelling mismatches.** A different spelling of the same file (`a/./b` versus `a/b`) is **not permitted**. This is stricter than Rust `PathBuf` equality. It is safe because the frontend only ever sends strings that Go issued.

**Close-guard state (WAILS-DESIGN-01).** Wails v2 dispatches each bound-method call from the webview on its own goroutine (darwin frontend message dispatcher), so `SetDirty` calls can arrive in Go out of frontend order.

- **Startup.** The frontend calls `StartDirtySession()` once, before its first `title()`. Go increments `epoch` and sets `dirtySeq = 0` and `dirty = false`, then returns the new `epoch`.
- **Sending updates.** Each frontend dirty transition calls `SetDirty(epoch, seq, dirty)`. `seq` is a module-level counter that increments by 1 for every call and starts at 1 within the session.
- **Accepting updates.** Go applies an update only if `epoch == a.epoch && seq > a.dirtySeq`, and only under `mu`. Otherwise it drops the update silently. A stale update (from an older session after a webview reload, or one delivered late) can therefore never overwrite a newer one.
- **Closing.** `beforeClose` reads the accepted `dirty` under `mu`.

**Path scope (security boundary, same rule as `design-tauri-editor.md` §5).** A path is granted only through:

1. the CLI path at startup
2. a path returned by `PickOpenPath`
3. a path returned by `PickSavePath`
4. a path accepted in `ConfirmOpenPath`

`ReadTextFile` and `WriteTextFile` reject every other path with `path not permitted: <path>`. The comparison is exact string equality against the granted spelling, and I/O uses that same spelling ("Path identity" above).

**Bound methods.** These are exported methods on `*App`. A Go `error` rejects the JS promise with its message string, which the frontend shows in `#status-msg`. Error strings match the Rust ones byte-for-byte in prefix.

| Go method | JS (`window.go.main.App.*`) | behavior (Tauri equivalent) |
|---|---|---|
| `InitialPath() string` | `InitialPath()` | Returns the granted CLI path, or `""` when there is none. The adapter maps `""` to `null` (`initial_path`). |
| `PickOpenPath() (string, error)` | `PickOpenPath()` | Shows `runtime.OpenFileDialog`. Cancel returns `""` (→ `null`). Otherwise it grants and returns the path (`pick_open_path`). |
| `PickSavePath(suggested string) (string, error)` | `PickSavePath(s)` | Shows `runtime.SaveFileDialog` with `DefaultFilename: suggested`. Cancel returns `""`. Otherwise it grants and returns the path (`pick_save_path`). |
| `ConfirmOpenPath(path string) (string, error)` | `ConfirmOpenPath(p)` | Computes `abs = absolutize(path)` with no cleaning, then shows the question dialog `Open <abs>?`. Yes grants and returns exactly `abs`; No returns `""` (`confirm_open_path`). |
| `ConfirmDiscard() (bool, error)` | `ConfirmDiscard()` | Shows the question dialog `Discard unsaved changes?` and returns whether Yes was chosen (`confirm_discard`). |
| `ReadTextFile(path string) (string, error)` | `ReadTextFile(p)` | Checks the grant, then calls `readText` (`read_text_file`). |
| `WriteTextFile(path, contents string) error` | `WriteTextFile(p, c)` | Checks the grant, then calls `writeText` (`write_text_file`). |
| `StartDirtySession() uint64` | `StartDirtySession()` | Starts a new dirty session: `epoch++`, `dirtySeq = 0`, `dirty = false`. Returns `epoch`. New; Tauri had no equivalent (D4). |
| `SetDirty(epoch, seq uint64, dirty bool)` | `SetDirty(e, s, d)` | Applies the flag only when `epoch` is current and `seq > dirtySeq`, then records `seq`. New (D4). |
| `Quit()` | `Quit()` | Sets `quitting = true`, then calls `runtime.Quit(ctx)`. It replaces Tauri `getCurrentWindow().destroy()` (D4). |

**Pure helpers (`fileio.go`, no Wails imports).**

- `cliPath(args []string, cwd string) (string, bool)`: the first element after `args[0]` that does not start with `-`, passed through `absolutizeIn(p, cwd)`.
- `absolutizeIn(p, cwd string) string`: returns `p` when `filepath.IsAbs(p)`, otherwise `cwd + string(os.PathSeparator) + p`. It never cleans the path.
- `absolutize(p string) (string, error)`: calls `os.Getwd()` (error format `invalid path: <p>: <err>`), then `absolutizeIn`.
- `readText(p string) (string, error)`: `os.ReadFile`. A not-found error (`errors.Is(err, fs.ErrNotExist)`) gives `file not found: <p>`; invalid UTF-8 (`!utf8.Valid`) gives `not valid UTF-8: <p>`; anything else gives `read failed: <p>: <err>`.
- `writeText(p, s string) error`: `os.WriteFile(p, []byte(s), 0o644)`. Errors are `write failed: <p>: <err>`.
- `isGranted(set, p) bool`: an exact-string set lookup.

**Dialogs seam.** `dialogs` is an interface `{ OpenFile() (string, error); SaveFile(suggested string) (string, error); Confirm(message string) (bool, error) }`. The production implementation in `dialogs.go` wraps `runtime.OpenFileDialog`, `SaveFileDialog` and `MessageDialog` (`QuestionDialog`; on macOS the result is `"Yes"`/`"No"`) with the stored `ctx`. Tests inject a fake. This seam exists only so the grant boundary of the bound methods is unit-testable without a GUI.

**`main.go`.**

- `wails.Run(&options.App{Title: "Untitled — emaki", Width: 1000, Height: 700, AssetServer: &assetserver.Options{Assets: assets}, OnStartup: app.startup, OnBeforeClose: app.beforeClose, Bind: []interface{}{app}})`.
- `app.initial` and its grant come from `cliPath(os.Args, cwd)` before `Run`, where `cwd` is the result of `os.Getwd()`. If `Getwd` fails, an absolute argument is still used and a relative one is ignored.
- `beforeClose(ctx) (prevent bool)` works like this:
  - If `quitting || !dirty`, it returns `false`.
  - Otherwise it returns `!confirmed`, where `confirmed` comes from `dlg.Confirm("Discard unsaved changes?")`. A dialog error prevents the close.

**Unit tests (`go test ./...`, no GUI, no build tags).** All tests use `t.TempDir()`.

| # | test |
|---|---|
| G1 | A write → read round trip. |
| G2 | A missing file gives an error starting with `file not found: `. |
| G3 | Multibyte UTF-8 `"日本語 ✓ 🎉\n"` round-trips byte-for-byte. |
| G4 | Bytes `ff fe 41` give an error starting with `not valid UTF-8: `. |
| G5 | `isGranted` accepts the exact granted spelling, and rejects another path and a different spelling (`dir/./a` when `dir/a` is granted). |
| G6 | `cliPath(["bin","--flag","x.txt"], "/w")` returns `"/w/x.txt"`. `cliPath(["bin"], "/w")` returns `false`. `cliPath(["bin","link/../n.txt"], "/w")` returns exactly `"/w/link/../n.txt"`, with no cleaning. |
| G7 | `absolutizeIn` prefixes a relative path with the cwd and a separator, unchanged otherwise, and returns an absolute path verbatim, including any `..` components. |
| G8 | Through `App` with a fake dialogs: `ReadTextFile`/`WriteTextFile` on an ungranted path fail with `path not permitted: `. After `PickOpenPath` returns that path, the read succeeds. A cancelled pick (`""`) grants nothing. |
| G9 | Keymap path: a keymap JSON (`{"version":1,"maps":{"i":[{"lhs":"jj","rhs":"<Esc>"}]}}`) picked through `PickOpenPath` reads back byte-identical, and a second, unpicked JSON stays not permitted. Keymap *validation* is the frontend's `compileKeymap`; Go only gates and reads the file (D5). |
| G10 | `ConfirmOpenPath` with the fake answering No returns `""` and grants nothing. With Yes, it returns the exact unclean absolute spelling, which is the same string the fake's `Confirm` message shows after `Open `. That string is then readable. `PickSavePath` grants the returned path for writing (Save As to a new file). |
| G11 | `beforeClose` and ordering (WAILS-DESIGN-01). `e := StartDirtySession()`. (a) Not dirty: returns `false` without asking. (b) `SetDirty(e,1,true)` (dirty), then save → `SetDirty(e,2,false)`, then edit → `SetDirty(e,3,true)`, **delivered in the reversed order** 1, 3, 2. The accepted state is dirty, `beforeClose` asks, and a declining fake makes it return `true`. (c) Then `SetDirty(e,4,false)`: `beforeClose` returns `false` without asking. (d) A stale epoch, `SetDirty(e-1, 99, true)` after a new `StartDirtySession()`, is ignored. (e) Dirty and accepted: returns `false`. (f) With `quitting` set (as `Quit` sets it; `runtime.Quit` itself is not called because it needs a live context), `beforeClose` returns `false` without asking even when dirty, which keeps the `:q!` bypass. (g) Calls 1–3 issued from concurrent goroutines in any order always end in the seq-3 state (dirty). |
| G12 | Symlink path identity (WAILS-DESIGN-02). In `t.TempDir()` = `T`: create `T/target/sub/`, a symlink `T/link → T/target/sub`, `T/note.txt` = `ROOT` and `T/target/note.txt` = `TARGET`. (a) `cliPath(["bin","link/../note.txt"], T)` builds an `App` whose `InitialPath()` is `T/link/../note.txt`, and `ReadTextFile` of it returns `TARGET`. (b) `WriteTextFile` of it with `EDITED` changes `T/target/note.txt` to `EDITED` and leaves `T/note.txt` = `ROOT`. (c) `ReadTextFile("T/note.txt")` is `path not permitted`. (d) The same holds for `ConfirmOpenPath("T/link/../note.txt")` with Yes. (e) A plain non-symlink CLI path still opens and saves. |

`go vet ./...` and `go test ./...` must pass without build tags, without `dist/`, and without cgo-dependent Wails desktop code. This is why the asset embed is gated behind the `production` tag (D6).

## 4. Wails configuration (`wails.json`)

| key | value |
|---|---|
| `name` / `outputfilename` | `emaki-wails-editor` |
| `frontend:dir` | `.` |
| `frontend:install` | `npm install` |
| `frontend:build` | `npm run build` |
| `frontend:dev:watcher` | `npm run dev` |
| `frontend:dev:serverUrl` | `http://localhost:1421` |
| `wailsjsdir` | `./wailsjs` |

Vite dev uses `server.port: 1421, strictPort: true`; 1420 is Tauri's port. `wails build` writes `build/` (including `build/bin/`, `build/darwin/Info.plist` and the default `appicon.png`), `wailsjs/` and `package.json.md5`. All of these are ignored by `examples/wails-editor/.gitignore`. No icon asset is committed; Wails generates its default one.

## 5. Host adapter (`src/backend.ts`)

`main.ts` touches the native side **only** through this module. It is the Wails counterpart of the Tauri `invoke`/`getCurrentWindow` calls.

```
backend = {
  initialPath(): Promise<string | null>
  pickOpenPath(): Promise<string | null>
  pickSavePath(suggested: string): Promise<string | null>
  confirmOpenPath(path: string): Promise<string | null>
  confirmDiscard(): Promise<boolean>
  readTextFile(path: string): Promise<string>
  writeTextFile(path: string, contents: string): Promise<void>
  startDirtySession(): Promise<number>
  setDirty(epoch: number, seq: number, dirty: boolean): Promise<void>
  quit(): Promise<void>
  setTitle(title: string): void
}
```

- Each method reads `window.go.main.App.<Method>` or `window.runtime.WindowSetTitle` **at call time**, so the mock can install itself before `main.ts` runs any call.
- `""` results become `null`.
- `env.d.ts` (or `backend.ts`) declares the minimal `Window` typing for `go.main.App` and `runtime.WindowSetTitle`.
- There is no import of `wailsjs/` and no npm dependency on Wails.

## 6. Frontend behavior (`src/main.ts`)

This is a port of `examples/tauri-editor/src/main.ts`. The behavior is that of `design-tauri-editor.md` §7 as amended by `design-vim.md` §7/§7.1, with the substitutions below. Everything else is identical: layout and footer ids (`#editor`, `#status-msg`, `#lang`, `#vim`, `#vim-mode`, `#vim-keymap`, `#vim-keymap-clear`, `#pos`), the `docId` and `clean`-baseline dirty rule, stale-load token, language detection and override, Save/Save As snapshot rules, the `busy` lifecycle, capture-phase `Mod+N/O/S/Shift+S` shortcuts, the ex mapping table, `openNamed`, the keymap load/clear flows, and issue display.

| Tauri | Wails |
|---|---|
| `invoke('<cmd>', args)` | `backend.<method>(...)` (§5) |
| `getCurrentWindow().setTitle(t)` with a latest-wins async chain | `backend.setTitle(t)`, which is synchronous in the v2 runtime, so no chain is needed. `document.title` is still mirrored. |
| `getCurrentWindow().onCloseRequested(guard)` | Go `OnBeforeClose` (§3, "Close-guard state"). At startup, before the first mount, `epoch = await backend.startDirtySession()`. `title()` calls `backend.setDirty(epoch, ++dirtySeq, dirty)` whenever `dirty` flips. It also sends once from the first `title()`, so Go starts with the frontend's state. Failures go to `#status-msg`. |
| `:q` → `guard()` then `destroy()`; `:q!` → `destroy()`; `:wq` → save, then `destroy()` if clean | Same guards, then `backend.quit()` (Go sets `quitting`, so `OnBeforeClose` does not ask a second time). |
| localStorage keys `emaki-tauri-editor.vim` and `emaki-tauri-editor.vim.keymap` | `emaki-wails-editor.vim` and `emaki-wails-editor.vim.keymap` (a separate namespace) |
| mock: `import.meta.env.MODE === 'mock'` → `./mock-ipc` | Same condition → `./mock-bindings` |

**Public API only.** Imports are limited to `emaki`, `emaki/vim` and `emaki/languages` (all keys of the root `package.json` `exports`) and the relative `./backend` and `./mock-bindings`. §12 rule B4 enforces this.

**Consuming emaki.** This is the same as `design-tauri-editor.md` §4.

- `vite.config.ts` has exact aliases `^emaki$`, `^emaki/vim$` and `^emaki/languages$` → `<repo>/src/...`, `server.fs.allow: [repoRoot]`, `base: './'`, `build.target: 'es2022'`, `outDir: 'dist'` and `emptyOutDir: true`.
- `tsconfig.json` mirrors the Tauri one, with the same `paths` and `include: ["src", "vite.config.ts"]`.
- Prerequisite: run the root `npm install` first.

**`package.json`.**

- `private: true`, `type: "module"`.
- Scripts: `dev: vite`, `build: vite build`, `check: tsc --noEmit` and `smoke: node scripts/smoke.mjs`.
- No `dependencies`.
- `devDependencies` are exact pins: `typescript` 7.0.2, `vite` 8.3.1 and `playwright` 1.62.1, matching the root.

## 7. Mocked Go bindings and browser smoke

**`src/mock-bindings.ts`.** `install()` sets `window.go = { main: { App: {...} } }` and `window.runtime = { WindowSetTitle, Quit }`. It also exposes `window.__wailsEditorMock`, with the same fields and semantics as `__tauriEditorMock` (`design-tauri-editor.md` §8, `design-vim.md` §7):

- `files`, `nextOpen`, `nextSave`, `discard` and `confirmOpen`
- `calls: string[]`, which records Go method names
- `deferWrite`, `failWrite` and `releaseWrite()`
- `text()`, `dispatchIdentity()` and `dirtyAtFocus`
- additions:
  - `dirty: boolean | null`: the accepted dirty state. The mock applies Go's rule exactly: a call is accepted only if its epoch is current and its seq is greater than the last accepted seq.
  - `dirtyCalls: [epoch, seq, dirty][]`: every `SetDirty` call, in arrival order.
  - `titles: string[]`: the `WindowSetTitle` arguments.
  - `epoch: number`: the epoch most recently returned by the mock `StartDirtySession`.

**Mock epoch lifetime (WAILS-DESIGN-04).** In real Wails, Go outlives a webview reload. To reproduce that, the mock `StartDirtySession` keeps its epoch counter in `sessionStorage` under the mock-only key `emaki-wails-editor.mock.dirtyEpoch`:

- On each call, it reads the stored integer (missing counts as 0), adds 1, writes the result back, stores it in `__wailsEditorMock.epoch`, and resets its accepted `dirtySeq` to 0 and `dirty` to `null`.
- The counter therefore survives same-tab reloads, and a new tab starts again at 1.
- `dirtyCalls` is page-local: each document records only its own epoch's calls.
- The key is written only by `mock-bindings.ts`, which is absent from production builds. The `grep -r __wailsEditorMock dist` check, extended to `mock.dirtyEpoch`, must find no match.

The seed comes from `window.__wailsEditorMockSeed` (`initialPath` and `files`). Mock errors reject with the same strings as Go (`file not found: …`, `write failed: …: mock`). Production builds drop the module: `grep -r __wailsEditorMock dist` must find no match.

**`scripts/smoke.mjs`.** This is a port of `examples/tauri-editor/scripts/smoke.mjs` with the same lifecycle:

- an in-process `createServer({ mode: 'mock', port: 0 })`
- Chromium headless
- fail on `pageerror` or console errors
- the `languages` count via `ssrLoadModule` of `<repo>/src/language/registry.ts`
- in `finally`, close the browser, then the server
- a JSON summary, with exit code 1 on any failed check

It runs **every** Tauri smoke check, with the IPC names mapped (`write_text_file` → `WriteTextFile`, `confirm_discard` → `ConfirmDiscard`, `confirm_open_path` → `ConfirmOpenPath`, `read_text_file` → `ReadTextFile`, `pick_save_path` → `PickSavePath`, `pick_open_path` → `PickOpenPath`). The checks are:

- open and detect typescript, edit marks dirty, save round trip
- deferred write preserves newer edits, discard declined, save newer edits
- write error preserves document, Save As cancel unchanged, save after error
- unknown extension falls back to plaintext, registry option count
- launch title clean, launch baseline set before focus, identity and focus events stay clean, reverted edit reads clean
- vim basics, vim prompt shortcut and paste, `:q` guard
- `:e` declined discard, `:e` declined path, `:e` success
- vim persistence (key `emaki-wails-editor.vim`)
- keymap load, persisted, invalid, reset and cancelled pick (key `emaki-wails-editor.vim.keymap`)
- vim off

Two checks differ or are added:

- **`vim :q! skips guard`.** It asserts that `calls` gains `Quit` and **no** `ConfirmDiscard`. This replaces `plugin:window|destroy`.
- **New `close-guard dirty sync`.** The check runs across the edit → deferred save → edit → save sequence:
  - After an edit, `__wailsEditorMock.dirty === true`, and after a successful save it is `false`.
  - Every entry in `dirtyCalls` carries the same epoch, and its `seq` values are strictly increasing in send order.
  - **Reload epoch.** On the vim page (the one that reloads for the vim-persistence check), the check runs these steps:
    1. Before reloading, wait until `dirtyCalls.length >= 1`. That entry is the first `title()` send for the document, which follows `StartDirtySession`. Record `e1 = dirtyCalls[0][0]` and check that it equals `__wailsEditorMock.epoch`.
    2. After `reload()`, wait until the new document's `dirtyCalls.length >= 1` again and record `e2` the same way.
    3. Assert `e2 > e1`, and that every `dirtyCalls` entry on the new document carries `e2` with `seq` starting at 1.

    The existing `addInitScript` clears only `localStorage`, guarded by a `sessionStorage` flag, so the epoch key survives the reload.

  This proves that the frontend produces the ordered contract Go relies on. Reverse-delivery handling and the native close decision are proven deterministically by Go test G11, not by the smoke test.

## 8. Root wiring (minimal)

- **`tsconfig.json`.** `exclude` becomes `["test/fixtures/languages", "examples/tauri-editor", "examples/wails-editor"]`. Without the new entry, the root `include: ["examples"]` would type-check the subproject against unresolvable `emaki` specifiers.
- **`vite.config.ts`.** No change. Build inputs and `optimizeDeps.entries` are explicit, so the root build and dep scan never see `wails-editor/index.html`. The dev watcher ignores `node_modules` by default. `build/` and the Go sources are small and never imported, so watching them is harmless. A Wails watch-ignore would be unneeded root coupling.
- **`vitest.config.ts`.** No change; it only includes `test/**/*.test.ts`.
- **`.gitignore`.** The root file is unchanged. `examples/wails-editor/.gitignore` lists `build/`, `wailsjs/` and `package.json.md5`. `dist/` and `node_modules/` are already ignored at every depth by the root patterns.
- **`examples/index.html`.** No link. Like Tauri, this is a native app and not part of the root `dist/`.
- **`test/boundary.test.ts`.** See §12.
- **README.** Add a "Wails standalone editor" section right after "Tauri standalone editor", covering:
  - prerequisites: the root `npm install`, `mise x go@1.27.3`, Xcode Command Line Tools on macOS, and the Wails v2 CLI installed with `mise x go@1.27.3 -- go install github.com/wailsapp/wails/v2/cmd/wails@<pinned>` and invoked by path
  - dev: `wails dev`, and `wails dev -appargs path/to/file` to open a file
  - build: `wails build`, plus the plain `go build -tags desktop,production` fallback after `npm run build`
  - tests: `npm run check/build/smoke`, `go vet ./...` and `go test ./...`
  - the same shortcuts, vim and keymap notes as the Tauri section, with the `emaki-wails-editor.*` keys
  - the security model: Go-side dialogs plus the granted-path scope
  - **Core independence.** One short paragraph, shared by both sections: emaki core (`src/`, root `package.json`) is a pure TypeScript/web library with no knowledge of Tauri, Wails, Rust or Go. Each native example owns its backend and a thin host adapter, and `test/boundary.test.ts` enforces this.

## 9. Decisions

- **D1. Wails v2 (latest stable), not v3.** v3 was not stable when this design was written, and the intake prefers stable v2. v2 needs no npm runtime package, because the bindings are injected into the webview.
- **D2. Duplicate the ~150-line frontend with a thin per-example adapter; do not refactor into `examples/shared`.**
  - A shared module under `examples/shared` would be inside the root `tsconfig.json` `include` and the boundary walk. Its `emaki` specifiers would need new root `paths` or relative `../../src` imports, and `tauri-editor` would need a refactor plus re-verification with its smoke and cargo tests.
  - That is more root coupling and regression risk than the duplication it removes.
  - The adapter boundary (§5) keeps the port mechanical, and rule B4 keeps both copies on the public API.
- **D3. Hand-written bindings adapter; generated `wailsjs/` is ignored and never imported.** The mock and the smoke test then need no generated tree. `wails build` may regenerate it harmlessly.
- **D4. Close guard runs in Go (`OnBeforeClose`), fed by ordered `SetDirty(epoch, seq, dirty)`; programmatic quit goes through `Quit()`.** Wails v2 has no frontend close-request event that can be vetoed. Its bound calls run on separate goroutines, so a monotonic `seq` per `StartDirtySession` epoch decides which update wins, not arrival order (WAILS-DESIGN-01). `Quit()` sets `quitting`, so an already-confirmed `:q` or `:wq`, or a `:q!`, does not prompt twice.
- **D5. Keymap handling mirrors `design-vim.md` §7.1 decision D11.** Picking and reading go through the existing grant-checked methods. Validation and persistence stay in the frontend (`compileKeymap` and `LocalKeymapStore` from `emaki/vim`). There is no new Go method, and keymap logic is not duplicated in Go.
- **D6. Asset embedding is gated behind the `production` build tag.** `wails build` and the fallback `go build -tags desktop,production` embed `dist/`. `go vet` and `go test` (no tags) compile against an empty FS, so they do not depend on a prior frontend build. `wails dev` proxies to Vite.
- **D7. Example-local `.gitignore`.** All Wails-specific ignore rules live under `examples/wails-editor`, and the root `.gitignore` stays unchanged.

## 10. Native build

The primary path, run from `examples/wails-editor`:

1. Install the CLI: `mise x go@1.27.3 -- go install github.com/wailsapp/wails/v2/cmd/wails@<version in go.mod>`. It goes into `$(mise x go@1.27.3 -- go env GOPATH)/bin`, or into `GOBIN` if that is set.
2. Run `mise x go@1.27.3 -- <that path>/wails doctor`, then `… wails build`. `mise x` puts `go` on `PATH` for the CLI's own `go` invocations.
3. Expected result: `build/bin/emaki-wails-editor.app` on macOS.

The fallback, if the CLI cannot be installed or run:

1. `npm run build`
2. `CGO_ENABLED=1 mise x go@1.27.3 -- go build -tags desktop,production -ldflags "-w -s" -o build/bin/emaki-wails-editor .`
3. If the macOS link needs it, set `CGO_LDFLAGS="-framework UniformTypeIdentifiers"`.

The expected output is a Mach-O executable, checked with `file`.

No global mise or system configuration is changed. If both paths fail, report the exact failing command, its exit status and the log excerpt as a blocker. Do not claim success. Launching the app (`wails dev` or opening the `.app`) needs a GUI session. If no launch is observed, report it as "not observed".

## 11. Core independence audit (HEAD 4ce559b)

| target | finding | classification |
|---|---|---|
| `src/**` | No `tauri`, `wails`, `@tauri-apps`, `wailsjs`, `window.go` or `window.runtime` references. `src/language/registry.ts` lists `go` (alias `golang`) and `Cargo.lock` as the `toml` filename; `src/language/langs/{rust,go}.ts` hold grammars. | Language support, not coupling (kept). |
| `package.json` | Dependencies are only `@codemirror/*`, `typescript`, `vite`, `vitest`, `jsdom` and `playwright`. The scripts invoke only `tsc`, `vitest`, `vite` and `node scripts/*.mjs`. | Clean. |
| `package-lock.json` | Zero matches for `tauri` or `wails`. | Clean. |
| `tsconfig.json` | `exclude: "examples/tauri-editor"` (and, after this change, `"examples/wails-editor"`). | Neutral exclude. |
| `vite.config.ts` | `server.watch.ignored: ['**/tauri-editor/src-tauri/**']`. | Neutral exclude (dev-watch only, no toolchain invocation). |
| `vitest.config.ts`, `scripts/*.mjs` | No native references (`perf.mjs` lists `rust` only as a highlighting language id). | Clean. |
| `.gitignore` | `examples/tauri-editor/src-tauri/{target,gen}/`. | Neutral ignore. |
| `test/fixtures/languages/{go.go,rust.rs}` | Highlighting fixtures. | Language support. |
| `test/boundary.test.ts` | Skips `examples/tauri-editor`. | Guard itself. |

**Conclusion.** No coupling needs removal. emaki core builds, type-checks and tests with Node and npm only (verified by V1b, §13).

## 12. Boundary guard (`test/boundary.test.ts` extension)

The existing tests stay. The `keeps the package independent` walk also skips `examples/wails-editor`: it is a standalone subproject with its own `package.json`, like Tauri. New `describe('native toolchain boundary')` cases:

- **B1. Core has no native host knowledge.** Every file under `src/` must not match `/tauri|wails/i`, nor `/\bwindow\s*(?:\.\s*(?:go|runtime|__TAURI\w*)\b|\[\s*['"](?:go|runtime)['"])/`. Its import specifiers must not resolve into `examples/`.
- **B2. The root toolchain stays native-free (WAILS-DESIGN-03).** Let `banned` = `/tauri|wails|cargo|rustup|rustc|\bgo\s+(?:build|run|test|vet|install|mod)\b|mise\s+x/i`. Because `banned` matches `tauri`/`wails`, any reference to `examples/tauri-editor` or `examples/wails-editor` also matches. Exemptions are scoped to two named settings only, and example paths are **never** stripped globally:
  - **`tsconfig.json`.** Parse it as JSON. Every `exclude` entry must be one of `test/fixtures/languages`, `examples/tauri-editor` and `examples/wails-editor`. Then scan the JSON **without** its `exclude` key (re-serialized) with `banned`. An example path in `include`, `paths` or `files` therefore fails.
  - **`vite.config.ts`.** The exemption applies only to the complete inline watcher setting `server: { watch: { ignored: ['**/tauri-editor/src-tauri/**'] } }` (`vite.config.ts:18`; `grep -cF` gives 1).
    - That full string must occur **exactly once**, and only that one occurrence is removed.
    - The rest of the file is then scanned with `banned`.
    - A bare `ignored: [...]` property or the bare glob anywhere else is not exempt: in a relocated object, in `inputs`, in `optimizeDeps.entries`, in `build.rollupOptions.input`, or in a second copy. It therefore fails, and so does any example path outside that setting.
  - **`package.json`** (all fields, including `scripts`), **`package-lock.json`**, **`vitest.config.ts`** and **`scripts/*.mjs`.** Scan the full text with `banned`, with no exemption. In addition, no key of `dependencies`, `devDependencies` or `peerDependencies` may match `/tauri|wails/i`.
- **B3. Native sources stay in their examples.** A repo walk (skipping `.git`, `node_modules`, `dist`, top-level `tmp`) finds `*.go`, `go.mod`, `go.sum` and `wails.json` only under `examples/wails-editor/`, and `*.rs`, `Cargo.toml`, `Cargo.lock` and `tauri.conf.json` only under `examples/tauri-editor/src-tauri/`. The single allowed exceptions are the highlighting fixtures `test/fixtures/languages/go.go` and `test/fixtures/languages/rust.rs`.
- **B4. Native examples use only public emaki APIs.** In `examples/{tauri-editor,wails-editor}/src/**/*.ts`:
  - Each bare specifier is either `emaki` plus a key of the root `package.json` `exports` (for example `emaki`, `emaki/vim` or `emaki/languages`) or a per-example backend package. The backend packages are `@tauri-apps/api` and its subpaths for Tauri, and none for Wails.
  - Relative specifiers must stay inside the example directory, so there is no `../../src`.
- **B5. Classifier unit tests.** These use synthetic strings, like the existing `classify` tests. A `src/` string containing `@tauri-apps/api`, `window.go.main` or `wails` is flagged. `const cargoLockName = 'Cargo.lock'` and the language id `go` are not flagged. For B2:
  - **Accepted:** the current `tsconfig.json` with `exclude` set to `["test/fixtures/languages","examples/tauri-editor","examples/wails-editor"]`, and the current `vite.config.ts` text.
  - **Flagged:** a synthetic `package.json` whose script is `npm --prefix examples/wails-editor run build`, the same with `examples/tauri-editor`, and `node examples/tauri-editor/scripts/smoke.mjs`. Also flagged: a `tsconfig.json` with `include: ["examples/wails-editor"]` or with the extra exclude entry `examples/other`, a `vite.config.ts` text whose `inputs` adds `examples/wails-editor/index.html` while the exempt watcher setting is still present, and a second copy of the full watcher setting. **Relocation regression (WAILS-DESIGN-03, round 2):** a `vite.config.ts` text with the following changes is also flagged.
  - The `server.watch` setting has been removed.
  - The same literal is moved to a top-level `const x = { ignored: ['**/tauri-editor/src-tauri/**'] }`.
  - `inputs` gains `new URL('./examples/' + x.ignored[0].split('/')[1] + '/index.html', import.meta.url).pathname`.

  `invoke cargo build` is flagged too. A B4 specifier `../../src/index.ts` is flagged, and `emaki/vim` passes.

The patterns are deliberately narrow so that the Rust and Go grammars, `golang` and `Cargo.lock` in `src/language` stay legal (intake risk). The root test count rises by the new cases, and existing tests are unchanged.

## 13. Verification and evidence

Logs go to `tmp/wails-editor-20261125/` (git-ignored). Record the exit status and the full log path for each command.

| # | command | expected |
|---|---|---|
| V0 | root `npm test` before edits | Record the baseline count (≥1906). |
| V1 | root `npm run check && npm test && npm run build` | Exit 0; test count = baseline + new boundary cases with 0 failures; `dist/` has no `wails-editor`. |
| V1b | the V1 commands with `PATH` reduced to the node binary dir plus `/usr/bin:/bin` | Exit 0, which proves Node/npm-only. |
| V2 | `cd examples/wails-editor && npm install && npm run check && npm run build` | Exit 0; `grep -rE '__wailsEditorMock|mock\.dirtyEpoch' dist` finds no match. |
| V3 | `cd examples/wails-editor && npm run smoke` | Exit 0; every JSON check is `ok`. |
| V4 | `cd examples/wails-editor && mise x go@1.27.3 -- go vet ./... && mise x go@1.27.3 -- go test ./...` | Exit 0; G1–G12 pass; this runs without `dist/`. |
| V5 | the native build (§10) | The `.app` or Mach-O exists, or the blocker is reported with evidence. |
| V6 | `cd examples/tauri-editor && npm run check && npm run build && npm run smoke` | Exit 0, unchanged; cargo is not required because `tauri-editor` is not refactored. |
| V7 | `git status --porcelain` after all builds | No `build/`, `wailsjs/`, `dist/`, `node_modules/` or `package.json.md5` entries; `go.sum` and `package-lock.json` are tracked. |
| V8 | `git diff 4ce559b --stat -- src package.json package-lock.json vite.config.ts vitest.config.ts scripts .gitignore examples/tauri-editor` | Empty. |

## 14. Risks

- **Network.** `go install` of the CLI, Go module downloads and `npm install` may be blocked. V5 then falls back to plain `go build`, and if modules cannot be fetched at all, V4 and V5 become reported blockers.
- **Toolchain compatibility.** Wails v2 with `go@1.27.3` and the macOS cgo/WebKit toolchain (Xcode CLT, possibly `CGO_LDFLAGS` for `UniformTypeIdentifiers`) are unverified at design time.
- **Close guard.**
  - **Reordered delivery is not a risk.** Seq/epoch ordering means a late older update can never override a newer one (G11).
  - **Remaining risk.** A close requested *before the newest `SetDirty` has reached Go at all* (in flight within the same moment as the edit that flipped `dirty`) uses the last accepted state. This window is bounded by one IPC round trip and is accepted for an example. The Tauri guard has a comparable async window.
- **Persistence and title in the native webview.** WKWebView localStorage persistence under the Wails asset scheme, and `WindowSetTitle`, are only mock-verified unless a GUI launch is observed.
- **Wails CLI writes.** The CLI may write `package.json.md5` and `build/` assets, and may rewrite `wails.json` formatting. V7 catches untracked writes. A `wails.json` rewrite is accepted if its content stays equivalent.
