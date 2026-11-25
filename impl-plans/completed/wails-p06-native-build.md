# wails-p06-native-build: Wails CLI install and the native macOS build (V5)

- **Wave:** 2
- **dependsOn:** `wails-p01-go-backend`, `wails-p02-frontend`
- **Design:** `design-docs/specs/design-wails-editor.md` §10 and §13 (V5, V7), plus the user-QA #5 default.
- **writePaths:**
  - `examples/wails-editor/build` (artifact root)
  - `examples/wails-editor/dist` (artifact root)
  - `examples/wails-editor/wailsjs` (artifact root)
  - `examples/wails-editor/package.json.md5` (artifact root)
  - `tmp/wails-editor-20261125/wails-p06-native-build` (artifact root, used for logs only)
  - `impl-plans/progress/wails-p06-native-build.toolchain.json` (the tracked authored audit manifest; outside every artifact root)
  - `impl-plans/progress/wails-p06-native-build.md`
- **sharedPaths:**
  - `examples/wails-editor/wails.json`
  - `examples/wails-editor/go.mod`
  - `examples/wails-editor/go.sum`
- **sharedPathNotes:**
  - `examples/wails-editor/wails.json`: no change is expected. If the Wails CLI rewrites it, record the before and after sha256 and the diff, then restore p01's content byte-for-byte.
  - `examples/wails-editor/go.mod`: no change is expected. Never change the Wails version.
  - `examples/wails-editor/go.sum`: change it only if the production-tag build reports a missing `go.sum` entry, and then only by running `mise x go@1.27.3 -- go mod download <module>`. Record the before and after sha256.

## Intent and context

Satisfy the acceptance criterion that a native binary builds on this Mac, or report the exact blocker with evidence. Install the Wails CLI only through `mise x go@1.27.3 -- go install`, into the default `GOBIN`/GOPATH bin, which is outside the repository, and invoke it by absolute path. Do not change global mise or system configuration.

## Non-goals

- No source edits: Go sources are p01's and frontend sources are p02's. If the build fails because of a source defect, record a blocker that names the owning plan.
- No GUI launch. Report the launch as "not observed" (user-QA #5).
- No `.app` signing and no installers.

## Steps (cwd `examples/wails-editor`; one complete log per step under the evidence root)

1. `V=$(mise x go@1.27.3 -- go list -m -f '{{.Version}}' github.com/wailsapp/wails/v2)`. Record it.
2. `mise x go@1.27.3 -- go install github.com/wailsapp/wails/v2/cmd/wails@$V`. Then compute `WAILS="$(mise x go@1.27.3 -- go env GOPATH)/bin/wails"`, or use `$(go env GOBIN)/wails` if `GOBIN` is set.
3. `mise x go@1.27.3 -- "$WAILS" version` and `mise x go@1.27.3 -- "$WAILS" doctor`. Doctor is informational: record it even when it warns.
4. `npm run build`. This produces `dist/`; it requires p02's `node_modules`.
5. **Primary build:** `mise x go@1.27.3 -- "$WAILS" build -s -skipbindings`.
   - `-s` skips the frontend install and build, so the CLI does not re-run `npm install` concurrently with the sibling smoke plan.
   - `-skipbindings` avoids generating `wailsjs/`.
   - Expect `build/bin/emaki-wails-editor.app/Contents/MacOS/emaki-wails-editor`.
6. **Fallback,** only if step 2 or step 5 fails: `CGO_ENABLED=1 mise x go@1.27.3 -- go build -tags desktop,production -ldflags "-w -s" -o build/bin/emaki-wails-editor .`
   - If the link fails on `UniformTypeIdentifiers`, retry once with `CGO_LDFLAGS="-framework UniformTypeIdentifiers"`.
7. Run `file <binary>`; it must report Mach-O. Record `shasum -a 256 <binary>`.
8. Write the tracked authored manifest `impl-plans/progress/wails-p06-native-build.toolchain.json`. Every `steps[].log` value is a path to a complete log under `tmp/wails-editor-20261125/wails-p06-native-build/`. Do not put the manifest itself under `tmp/`, which is git-ignored. The shape:

   ```json
   { "go": "<go version>", "wailsModule": "<V>", "wailsCli": "<path and version>", "steps": [ { "cmd": "...", "exit": 0, "log": "..." } ], "binary": "<path>", "binarySha256": "...", "path": "primary|fallback", "guiLaunch": "not observed" }
   ```

9. **V7:** `git status --porcelain --ignored examples/wails-editor`.
   - `build/`, `dist/`, `node_modules/`, `wailsjs/` (if present) and `package.json.md5` (if present) appear only as ignored (`!!`).
   - `go.sum` and `package-lock.json` are tracked or new (`??`/`A`), never ignored.
   - Record the `wails.json`, `go.mod` and `go.sum` hashes against p01's progress log.

## Key pitfalls

- Never use the bare `go` shim. Always use `mise x go@1.27.3 -- …`, including around the Wails CLI, so its own `go` invocations resolve.
- Do not run `wails build` without `-s`. It would run `npm install` and rewrite `package.json.md5` while p04 is running.
- If both build paths fail (network, cgo or Xcode CLT), mark the plan `blocked`, citing the exact command, exit status and log excerpt. Never claim a pass.
- Leave no background processes. Every command runs in the foreground.

## Verification

| command | must show |
|---|---|
| step 5 or step 6 | exit 0 and a complete log |
| `file <binary>` | `Mach-O 64-bit executable` |
| `test -f impl-plans/progress/wails-p06-native-build.toolchain.json && jq -e '.steps and .path and .guiLaunch' impl-plans/progress/wails-p06-native-build.toolchain.json` | exit 0 |
| `git check-ignore impl-plans/progress/wails-p06-native-build.toolchain.json` | exit 1 (not ignored, so it is tracked by finalization) |
| step 9 | the ignore and tracking expectations hold |

## Acceptance criteria

- The native binary exists and is Mach-O, or a blocker is recorded with full evidence.
- `impl-plans/progress/wails-p06-native-build.toolchain.json` is complete and not git-ignored. It records the Go version, the Wails module and CLI version and path, every step's command, exit status and log path, the binary path and sha256, which build path was used (`primary` or `fallback`), and `guiLaunch: "not observed"`.
- Residual note (WAILS-PLAN-L2): the Wails CLI may fail to parse the `ignore` directive in `go.mod`. In that case the CLI build fails and the `go build -tags desktop,production` fallback is the expected path. Record the parse error in the manifest.
- The `wails.json`, `go.mod` and `go.sum` hashes are unchanged, or their changes are justified per `sharedPathNotes`.
- The GUI launch is reported as "not observed".

## Implementation status

Primary native build succeeded; the arm64 Mach-O, toolchain, command logs and hashes are recorded in `impl-plans/progress/wails-p06-native-build.toolchain.json`. GUI launch was not observed. V7 and shared-file hashes were checked; formal review and final staging remain downstream.
