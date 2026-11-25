# wails-p05-readme: README "Wails standalone editor" section and the core-independence statement

- **Wave:** 2
- **dependsOn:** `wails-p01-go-backend` (it pins the Wails v2 version)
- **Design:** `design-docs/specs/design-wails-editor.md` §8 (the README bullet) and §10 (build paths).
- **writePaths:**
  - `README.md`
  - `tmp/wails-editor-20261125/wails-p05-readme` (artifact root)
  - `impl-plans/progress/wails-p05-readme.md`
- **sharedPaths:** none

## Intent and context

Document the Wails example next to the existing "Tauri standalone editor" section (`README.md`, heading at about line 430). State that emaki core is independent of both native backends.

**Imitate.** Follow the structure and tone of the existing "Tauri standalone editor" section: prerequisites, a fenced shell block, then shortcuts, vim, keymap, tests and security notes.

## Non-goals

- Do not change any other README section, including the Tauri section text.
- No other files.

## File-level changes

### `README.md`

Insert `## Wails standalone editor` immediately after the Tauri section and before `## License`. It covers:

1. **One-line intro.** `examples/wails-editor` runs emaki in a native Wails v2 window with a Go backend.
2. **Prerequisites.**
   - The root `npm install`.
   - Go through `mise x go@1.27.3`.
   - Xcode Command Line Tools on macOS.
   - The Wails CLI: `mise x go@1.27.3 -- go install github.com/wailsapp/wails/v2/cmd/wails@<version>`, invoked by its absolute path (`$(mise x go@1.27.3 -- go env GOPATH)/bin/wails`). Read `<version>` from `examples/wails-editor/go.mod` (`mise x go@1.27.3 -- go list -m github.com/wailsapp/wails/v2`).
3. **Dev.** `cd examples/wails-editor && npm install`, then `mise x go@1.27.3 -- "$WAILS" dev`. To open a file, add `-appargs path/to/file`.
4. **Build.**
   - `mise x go@1.27.3 -- "$WAILS" build`, which produces `build/bin/emaki-wails-editor.app`.
   - The fallback: `npm run build`, then `CGO_ENABLED=1 mise x go@1.27.3 -- go build -tags desktop,production -ldflags "-w -s" -o build/bin/emaki-wails-editor .`
5. **Tests.**
   - `npm run check`, `npm run build` and `npm run smoke` (the browser smoke with mocked Go bindings).
   - `mise x go@1.27.3 -- go vet ./...` and `mise x go@1.27.3 -- go test ./...`.
6. **Behavior.** The same shortcuts as Tauri (Cmd/Ctrl+N, O, S, Shift+S). The vim toggle persists under `emaki-wails-editor.vim` and the keymap under `emaki-wails-editor.vim.keymap`, with the same load/validate/reset behavior. The close guard asks before discarding unsaved changes.
7. **Security model.**
   - Dialogs run in Go.
   - Reads and writes are limited to paths granted by the CLI argument, a dialog, or an `:e` confirmation.
   - Paths are used exactly as granted.
8. **Core independence.** One short paragraph covering both native examples:
   - emaki core (`src/` and the root `package.json`) is a pure TypeScript/web library with no knowledge of Tauri, Wails, Rust or Go.
   - Each native example owns its backend and a thin host adapter.
   - `test/boundary.test.ts` enforces this.

## Key pitfalls

- Use the version actually pinned by p01 (from `go.mod`), not a guessed one. If p01's progress log shows no pin, mark this plan blocked.
- Do not claim that a GUI launch was verified.

## Verification (cwd repository root; log to `tmp/wails-editor-20261125/wails-p05-readme/`)

| command | must show |
|---|---|
| `grep -n '^## ' README.md` | `## Wails standalone editor` comes right after `## Tauri standalone editor` and before `## License` |
| `grep -c 'emaki-wails-editor.vim' README.md` | ≥1 |
| `grep -n 'boundary.test.ts' README.md` | ≥1 match |
| `git diff --stat -- README.md` | only additions within the new section (check the hunks in the log) |

## Acceptance criteria

- The new section contains items 1–8. No other section changed.
- The Wails version string matches `go.mod`.

## Implementation status

- Implemented the README section and core-independence statement; the documented Wails CLI version is v2.17.1, matching `examples/wails-editor/go.mod`.
- Plan verification passed; see `impl-plans/progress/wails-p05-readme.md` and its plan-local log. Formal review remains downstream.
