# Wails editor example: overview and shared contracts

- **Design (source of truth):** `design-docs/specs/design-wails-editor.md`, revision 3. Step 3 accepted it in comm-021644 and resolved WAILS-DESIGN-01..04. User-QA defaults are in `design-docs/user-qa/wails-editor-qa.md`.
- **Reused baselines:** `design-docs/specs/design-tauri-editor.md` §5–§8 and `design-docs/specs/design-vim.md` §7/§7.1, for behavior the Wails example ports.
- **Issue:** none. This is a local workflowInput request on local `main` at `4ce559b`. Never touch `origin/main`.
- **Task id and evidence root:** `wails-editor-20261125`. Evidence goes under `tmp/wails-editor-20261125/<planId>/`, which the root `tmp/` rule git-ignores. Only `.log`, `.txt` and `.json` files go there. Every command writes a complete log, and the progress log records the command, its exit status and the log path.
- **Git policy:**
  - Workers never create branches, worktrees or stashes, and never commit or push.
  - Workflow finalization makes one local commit (`gitPush=false`).
  - Never commit `node_modules/`, `dist/`, `examples/wails-editor/build/`, `examples/wails-editor/wailsjs/` or `examples/wails-editor/package.json.md5`.
- **Toolchain:**
  - Go only as `mise x go@1.27.3 -- go …`. Never change global mise or system configuration.
  - The Wails CLI is installed with `mise x go@1.27.3 -- go install` into the default `GOBIN`/`$(go env GOPATH)/bin`, which is outside the repository, and invoked by absolute path.
  - npm only, never bun. The root `node_modules` must already exist; plans do not re-run the root `npm install`.

## Plans and waves

| planId | wave | dependsOn | owns |
|---|---|---|---|
| `wails-p01-go-backend` | 1 | none | Go module, Go sources and tests, `wails.json` and the example `.gitignore` |
| `wails-p02-frontend` | 1 | none | Frontend files, `package.json`/`package-lock.json`, the mock and the V0 root baseline |
| `wails-p03-boundary` | 2 | p02 | Root `tsconfig.json` exclude and `test/boundary.test.ts` (B1–B5). Verification is the targeted vitest run plus `tsc` only. |
| `wails-p04-smoke` | 2 | p02 | `examples/wails-editor/scripts/smoke.mjs` |
| `wails-p05-readme` | 2 | p01 | The README "Wails standalone editor" section |
| `wails-p06-native-build` | 2 | p01, p02 | Wails CLI install and native build evidence (V5) |

All wave-1 plans start together, and all wave-2 plans start together once their dependencies are accepted. `writePaths` are disjoint within a wave. Serial reconciliation (see the dispatch manifest) re-runs every gate after the join.

**Workspace-wide gates (serial reconciliation only).** Plans that share a wave never run these. Logs go under `tmp/wails-editor-20261125/reconcile/`.

| gate | command | expected |
|---|---|---|
| V1 | root `npm run check && npm test && npm run build` | exit 0; total tests ≥ the p02 V0 baseline (intake 1906) plus the new boundary cases; 0 failed; `ls dist` shows no `wails-editor` or `tauri-editor` |
| V1b | `env PATH="$(dirname "$(command -v node)"):/usr/bin:/bin" sh -c 'command -v go cargo wails rustc; npm run check && npm test && npm run build'` | the `command -v` part prints nothing; exit 0 (Node/npm-only proof) |

The remaining reconciliation gates are V2/V3 (wails npm), V4 (Go), V6 (tauri-editor), V7 (ignore status) and V8 (protected-path diff).

**Native-build provenance.** It is tracked in `impl-plans/progress/wails-p06-native-build.toolchain.json`, not under the git-ignored `tmp/`.

## Shared contracts (pinned; do not change without a plan amendment)

### C1. Go bindings (`*App` bound methods ↔ `window.go.main.App.*`)

Every JS call returns a Promise. A Go `error` rejects with its message string. Positional arguments are listed in Go order.

| Go method | JS resolves to | notes |
|---|---|---|
| `InitialPath() string` | `string` (`""` = none) | the adapter maps `""` to `null` |
| `PickOpenPath() (string, error)` | `string` (`""` = cancel) | grants the returned path |
| `PickSavePath(suggested string) (string, error)` | `string` (`""` = cancel) | grants the returned path |
| `ConfirmOpenPath(path string) (string, error)` | `string` (`""` = declined) | the returned value is the exact unclean absolute spelling |
| `ConfirmDiscard() (bool, error)` | `boolean` | |
| `ReadTextFile(path string) (string, error)` | `string` | |
| `WriteTextFile(path, contents string) error` | `null` | |
| `StartDirtySession() uint64` | `number` (epoch) | sets `epoch++`, `dirtySeq = 0`, `dirty = false` |
| `SetDirty(epoch, seq uint64, dirty bool)` | `null` | accepted only if `epoch == current && seq > dirtySeq` |
| `Quit()` | `null` | sets `quitting`, then calls `runtime.Quit` |

**Error prefixes** (exact, the same as Rust):

- `path not permitted: `
- `file not found: `
- `not valid UTF-8: `
- `read failed: `
- `write failed: `
- `invalid path: `

**Window runtime used by the frontend:** only `window.runtime.WindowSetTitle(title: string): void`.

**Path rule.** Paths are never cleaned lexically. The frontend sends back exactly the strings Go returned.

### C2. Names, ports and layout

- Go module: `github.com/tacogips/emaki/examples/wails-editor`, package `main` at the example root.
- Binary and output file name: `emaki-wails-editor`. The `wails build` output is `examples/wails-editor/build/bin/emaki-wails-editor.app`.
- Vite dev server: `http://localhost:1421` (`strictPort: true`). The frontend build output is `examples/wails-editor/dist`, embedded as `//go:embed all:dist` only under the `production` build tag.
- `wails.json`:

  | key | value |
  |---|---|
  | `name` | `emaki-wails-editor` |
  | `outputfilename` | `emaki-wails-editor` |
  | `frontend:dir` | `.` |
  | `frontend:install` | `npm install` |
  | `frontend:build` | `npm run build` |
  | `frontend:dev:watcher` | `npm run dev` |
  | `frontend:dev:serverUrl` | `http://localhost:1421` |
  | `wailsjsdir` | `./wailsjs` |

### C3. Subproject npm scripts (`examples/wails-editor/package.json`)

| script | command |
|---|---|
| `dev` | `vite` |
| `build` | `vite build` |
| `check` | `tsc --noEmit` |
| `smoke` | `node scripts/smoke.mjs` |

`devDependencies` are exactly `typescript` 7.0.2, `vite` 8.3.1 and `playwright` 1.62.1. There are no `dependencies`.

### C4. DOM ids (identical to tauri-editor)

`#editor`, `#status-msg`, `#lang`, `#vim`, `#vim-mode`, `#vim-keymap`, `#vim-keymap-clear`, `#pos`.

### C5. Mock API (mock mode only; `src/mock-bindings.ts`)

**`window.__wailsEditorMock`:**

- `files: Map<string,string>`
- `nextOpen: string|null`, `nextSave: string|null`
- `discard: boolean`, `confirmOpen: boolean`
- `calls: string[]`: Go method names as listed in C1, in call order. `WindowSetTitle` is not recorded here.
- `deferWrite: boolean`, `failWrite: boolean`, `releaseWrite(): void`
- `text(): string`, `dispatchIdentity(): void`, `dirtyAtFocus?: boolean`
- `dirty: boolean|null`: the accepted state under the C1 rule
- `dirtyCalls: [number, number, boolean][]`: in arrival order, page-local
- `titles: string[]`
- `epoch: number`

**Seed (set before load):** `window.__wailsEditorMockSeed?: { initialPath?: string; files?: Record<string,string> }`.

**Epoch counter.** Kept in `sessionStorage['emaki-wails-editor.mock.dirtyEpoch']` (read it, missing counts as 0, add 1, write it back). The key appears only in the mock module.

**Mock errors** reject with Go-identical strings: `file not found: <p>`, `write failed: <p>: mock`.

### C6. Persistent keys

- `localStorage['emaki-wails-editor.vim']` holds `'1'` or `'0'`.
- `localStorage['emaki-wails-editor.vim.keymap']` is the `LocalKeymapStore` key.

## Per-edit safety protocol (all plans)

Workers share one branch and working directory with no isolation. For every file a plan edits:

1. Read the file fresh immediately before editing, and record `shasum -a 256 <file>` (or `missing`) in `tmp/wails-editor-20261125/<planId>/hashes.txt`.
2. Write the intended change, then record the post-edit hash.
3. Before final verification, re-hash every owned file. If a hash differs from your last post-edit hash and you did not make the change (drift), stop editing that file. Record the drift in the progress log. Leave the repair to serial reconciliation; do not overwrite another plan's work.
4. Never edit a path outside your `writePaths`/`sharedPaths`. Never run repo-wide formatters, `git add`, `git commit`, `git stash` or `git checkout`.

## Progress logs

Each plan writes only `impl-plans/progress/<planId>.md` with these sections:

- **Status:** `in-progress`, `done` or `blocked`.
- **Changes:** each changed file with its final sha256.
- **Verification:** each command, its exit status and its log path.
- **Deviations/blockers:** with evidence.
- **Hand-off notes for reconciliation.**

A plan is `done` only when every acceptance criterion is met and every verification command has exited 0 with a complete log. Otherwise it is `blocked`, with the exact failing command, exit status and log excerpt.
