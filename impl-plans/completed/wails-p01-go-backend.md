# wails-p01-go-backend: Go module, bound methods, grant boundary and Go tests

- **Wave:** 1
- **dependsOn:** none
- **Design:** `design-docs/specs/design-wails-editor.md` §2, §3, §4, D4, D6, D7 and D9. Contracts are in `impl-plans/active/wails-editor-00-overview.md` (C1, C2).
- **writePaths:**
  - `examples/wails-editor/go.mod`
  - `examples/wails-editor/go.sum`
  - `examples/wails-editor/main.go`
  - `examples/wails-editor/app.go`
  - `examples/wails-editor/fileio.go`
  - `examples/wails-editor/dialogs.go`
  - `examples/wails-editor/assets_production.go`
  - `examples/wails-editor/assets_dev.go`
  - `examples/wails-editor/fileio_test.go`
  - `examples/wails-editor/app_test.go`
  - `examples/wails-editor/wails.json`
  - `examples/wails-editor/.gitignore`
  - `tmp/wails-editor-20261125/wails-p01-go-backend` (artifact root)
  - `impl-plans/progress/wails-p01-go-backend.md`
- **sharedPaths:** none

## Intent and context

The Wails example needs a Go backend that matches the Rust backend of `examples/tauri-editor` (`src-tauri/src/lib.rs`). It provides native dialogs, a CLI path, and grant-checked UTF-8 file I/O. It adds a Go-side close guard fed by ordered dirty updates. Everything must be unit-testable with `go vet`/`go test` and no build tags, no GUI and no `dist/`.

**Imitate.** Mirror the helpers and tests in `examples/tauri-editor/src-tauri/src/lib.rs`:

| Rust | Go |
|---|---|
| `cli_path` | `cliPath` |
| `absolutize` | `absolutize` |
| `is_granted` | `isGranted` |
| `read_text` | `readText` |
| `write_text` | `writeText` |
| `grant` | grant helper |
| tests `round_trip`, `missing_file`, `utf8_round_trip`, `invalid_utf8`, `grants`, `cli_arguments` | G1–G12 |

Keep the same error-string prefixes.

## Non-goals

- No frontend files (`package.json`, `src/`, `index.html` and the rest belong to p02).
- No README, no root files, no native build (p06), and no Wails CLI install.
- No Wails v3, no generated `wailsjs` bindings, and no CSP.
- No keymap logic in Go (keymap validation stays in the frontend, design D5).

## File-level changes

### Module setup (run in `examples/wails-editor`)

1. Run `mise x go@1.27.3 -- go mod init github.com/tacogips/emaki/examples/wails-editor`.
2. Run `mise x go@1.27.3 -- go get github.com/wailsapp/wails/v2@latest`, and record the resolved version (`go list -m github.com/wailsapp/wails/v2`) in the progress log. That version is the pin for p05 and p06. Use the latest **v2** only; never v3.
3. Add the directive `ignore ./node_modules` to `go.mod`. p02 creates `node_modules` in the same directory.
4. Run `mise x go@1.27.3 -- go mod tidy` **only after** all Go sources below exist (WAILS-PLAN-L1). Run before the sources import wails, tidy would drop the `wails/v2` requirement. Afterwards confirm that `go list -m github.com/wailsapp/wails/v2` still prints the pinned version.

Keep both `go.mod` and `go.sum` as tracked files in the working tree. Workers never commit; finalization does.

### `fileio.go` (no Wails imports)

- **`absolutizeIn(p, cwd string) (string, bool)`:**
  - If `filepath.IsAbs(p)`, return `p` verbatim.
  - Else if `cwd == ""`, return `false`.
  - Else return `cwd + string(os.PathSeparator) + p`.
  - **Never** call `filepath.Abs`, `Clean` or `Join` on user paths (WAILS-DESIGN-02).
- **`absolutize(p string) (string, error)`:** calls `os.Getwd()`. On a `Getwd` error, it returns `invalid path: <p>: <err>`; otherwise it returns the `absolutizeIn` result.
- **`cliPath(args []string, cwd string) (string, bool)`:** takes the first `args[1:]` element that does not start with `-`, then applies `absolutizeIn`.
- **`readText(p string) (string, error)`:**
  - not found (`errors.Is(err, fs.ErrNotExist)`) → `file not found: <p>`
  - `!utf8.Valid` → `not valid UTF-8: <p>`
  - anything else → `read failed: <p>: <err>`
- **`writeText(p, s string) error`:** `os.WriteFile(p, []byte(s), 0o644)`. Errors are `write failed: <p>: <err>`.
- **`isGranted(set map[string]struct{}, p string) bool`:** an exact-string lookup.

### `dialogs.go`

- **The interface:**

  ```go
  type dialogs interface { OpenFile() (string, error); SaveFile(suggested string) (string, error); Confirm(message string) (bool, error) }
  ```

- **`wailsDialogs`** implements it with `runtime.OpenFileDialog`, `runtime.SaveFileDialog` (`DefaultFilename: suggested`) and `runtime.MessageDialog` (`Type: runtime.QuestionDialog`), using the App's stored `ctx`.
  - `Confirm` returns `result == "Yes"`.
  - Cancel returns `""` with a nil error; pass it through.

### `app.go`

- **The struct:** `App { ctx context.Context; dlg dialogs; mu sync.Mutex; granted map[string]struct{}; initial string; epoch, dirtySeq uint64; dirty, quitting bool }`.
- **`newApp(d dialogs, initial string) *App`:** grants `initial` when it is non-empty.
- **`startup(ctx)`** stores `ctx`.
- **The C1 methods,** with the exact signatures from the overview:
  - `PickOpenPath`, `PickSavePath` and `ConfirmOpenPath`: call the dialog **without** holding `mu`, then lock only to insert the grant.
  - `ConfirmOpenPath`: compute `abs` with `absolutize`, ask `Confirm("Open " + abs + "?")`, and on Yes grant and return exactly `abs`.
  - `ReadTextFile` and `WriteTextFile`: check `isGranted` under `mu`, release it, then do the I/O. An ungranted path gives `path not permitted: <path>`.
  - `StartDirtySession` and `SetDirty`: follow the C1 rule under `mu`. A rejected `SetDirty` is a silent no-op.
  - `Quit`: sets `quitting` under `mu`, then calls `runtime.Quit(a.ctx)`.
- **`beforeClose(ctx) (prevent bool)`:**
  1. Read `quitting` and `dirty` under `mu`, then release `mu`.
  2. If `quitting || !dirty`, return `false` without asking.
  3. Otherwise call `dlg.Confirm("Discard unsaved changes?")`. An error returns `true`; otherwise return `!ok`.
  - **Never hold `mu` across a dialog.**

### `main.go`

- `cwd, err := os.Getwd()`. If `err != nil`, treat `cwd` as `""`.
- `initial, _ := cliPath(os.Args, cwd)` (an empty string when not ok).
- `app := newApp(&wailsDialogs{…}, initial)`. `wailsDialogs` reads the ctx from the app after startup.
- Call `wails.Run(&options.App{…})` as in design §3: title `Untitled — emaki`, 1000×700, `AssetServer: &assetserver.Options{Assets: assets}`, `OnStartup`, `OnBeforeClose`, `Bind: []interface{}{app}`.
- On a `Run` error, print it to stderr and exit 1.

### `assets_production.go` / `assets_dev.go`

- `assets_production.go` is `//go:build production` with `//go:embed all:dist` and `var assets embed.FS`.
- `assets_dev.go` is `//go:build !production` with `var assets embed.FS` (empty).

### `wails.json`

Exactly the C2 keys. Nothing else is required.

### `.gitignore` (example-local)

Three lines: `build/`, `wailsjs/` and `package.json.md5`. Do not edit the root `.gitignore`.

## Key pitfalls

- Using `filepath.Abs`/`Clean`/`Join` anywhere on user paths breaks G12. Use string concatenation with `os.PathSeparator`.
- Holding the mutex during a dialog can deadlock with `OnBeforeClose` and other bound calls.
- `SetDirty` must compare `seq > dirtySeq` **and** `epoch == a.epoch`. Arrival order means nothing, because each Wails call runs on its own goroutine.
- `go vet ./...` and `go test ./...` must pass **without** `dist/` and without tags. Do not put the embed in an untagged file.
- Do not create `dist/`, `node_modules/` or `build/`. Do not touch any file p02 owns in the same directory.
- `runtime.*` functions panic without a live Wails ctx. Tests must use a fake `dialogs` and must never call `Quit` (set `quitting` directly).

## Tests (`fileio_test.go`, `app_test.go`; all temp files under `t.TempDir()`)

- **G1:** write then read `"hello\nworld\n"` → identical.
- **G2:** reading a missing path → the error starts with `file not found: `.
- **G3:** `"日本語 ✓ 🎉\n"` round-trips, and `os.ReadFile` bytes equal `[]byte(text)`.
- **G4:** bytes `ff fe 41` → the error starts with `not valid UTF-8: `.
- **G5:** with `{dir/a}` granted, `isGranted` returns true for `dir/a` and false for `dir/b` and for `dir/./a`.
- **G6:** `cliPath(["bin","--flag","x.txt"],"/w")` → `"/w/x.txt", true`. `cliPath(["bin"],"/w")` → `false`. `cliPath(["bin","link/../n.txt"],"/w")` → exactly `"/w/link/../n.txt"`. A relative path with cwd `""` → `false`.
- **G7:** `absolutizeIn("a/../b","/w")` → `"/w/a/../b"`. `absolutizeIn("/x/../y","/w")` → `"/x/../y"`.
- **G8:** with a fake dialog, read and write of an ungranted path → `path not permitted: `. After `PickOpenPath` returns that path → the read succeeds. A fake returning `""` → no grant.
- **G9:** pick the keymap JSON `{"version":1,"maps":{"i":[{"lhs":"jj","rhs":"<Esc>"}]}}` → it reads back byte-identical. A second, unpicked `.json` → `path not permitted`.
- **G10:** `ConfirmOpenPath` with a No fake → `""` and no grant. With Yes → it returns the exact spelling (equal to the text after `Open ` and before `?` in the fake's recorded message), and that path is readable. A `PickSavePath` path is writable (Save As to a new file).
- **G11:**
  - (a) Clean → `beforeClose` returns `false` with zero `Confirm` calls.
  - (b) `e := StartDirtySession()`; deliver `SetDirty(e,1,true)`, `SetDirty(e,3,true)`, `SetDirty(e,2,false)` in that order → with a declining fake, `beforeClose` returns `true` (one `Confirm` call).
  - (c) `SetDirty(e,4,false)` → `false` with no `Confirm`.
  - (d) After a new `StartDirtySession()`, a stale `SetDirty(old,99,true)` is ignored.
  - (e) Dirty with an accepting fake → `false`.
  - (f) `quitting=true` and dirty → `false` with no `Confirm`.
  - (g) Seqs 1–3 sent from goroutines (`sync.WaitGroup`) in any order → the final state is dirty.
- **G12:**
  - Setup in `T := t.TempDir()`: `T/target/sub/`, `os.Symlink(T+"/target/sub", T+"/link")`, `T/note.txt`=`ROOT`, `T/target/note.txt`=`TARGET`.
  - `cliPath(["bin","link/../note.txt"], T)` → `newApp` → `InitialPath()` is `T+"/link/../note.txt"`, and `ReadTextFile` returns `TARGET`.
  - `WriteTextFile(..., "EDITED")` changes `T/target/note.txt` and leaves `T/note.txt` == `ROOT`.
  - `ReadTextFile(T+"/note.txt")` → `path not permitted`.
  - Repeat the read through `ConfirmOpenPath` with Yes.
  - A plain non-symlink CLI file opens and saves.

## Verification (cwd `examples/wails-editor`; log each to `tmp/wails-editor-20261125/wails-p01-go-backend/`)

| command | must show |
|---|---|
| `mise x go@1.27.3 -- gofmt -l .` | empty output |
| `mise x go@1.27.3 -- go vet ./...` | exit 0 |
| `mise x go@1.27.3 -- go test -count=1 -v ./...` | exit 0; G1–G12 test names listed as PASS |
| `mise x go@1.27.3 -- go list -m github.com/wailsapp/wails/v2` | a v2.x version, recorded in the progress log |
| `test ! -e dist` | confirms vet and test ran without a frontend build (only if p02 has not built yet; otherwise note that it was not applicable) |

## Acceptance criteria

- All C1 methods exist with the exact signatures. The error prefixes match.
- No user path passes through `filepath.Abs`, `Clean` or `Join` (`grep -nE 'filepath\.(Abs|Clean|Join)' *.go` shows no use on user paths; any hit is explained in the progress log).
- `go.mod` contains `ignore ./node_modules` and a pinned `github.com/wailsapp/wails/v2` version, and `go.sum` exists.
- `wails.json` holds the C2 values. `.gitignore` holds exactly the three entries.
- Every verification command exits 0 with a complete log. The progress log records the Wails version and the file hashes.

## Implementation progress

- Implementation complete; G1–G12, gofmt, vet and module version checks passed. See `impl-plans/progress/wails-p01-go-backend.md`. Formal review and serial integration remain downstream.
