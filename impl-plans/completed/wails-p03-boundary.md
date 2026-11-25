# wails-p03-boundary: root tsconfig exclude and native-toolchain boundary test (B1–B5)

- **Wave:** 2
- **dependsOn:** `wails-p02-frontend`
- **Design:** `design-docs/specs/design-wails-editor.md` §8 (tsconfig), §11 (audit), §12 (B1–B5, including the WAILS-DESIGN-03 rounds 1–2 rules) and §13. V1 and V1b run in serial reconciliation, not in this plan.
- **writePaths:**
  - `tsconfig.json`
  - `test/boundary.test.ts`
  - `node_modules/.vite` (artifact root; vitest results cache written by the targeted run)
  - `tmp/wails-editor-20261125/wails-p03-boundary` (artifact root)
  - `impl-plans/progress/wails-p03-boundary.md`
- **sharedPaths:** none

## Intent and context

Guarantee, with a test, that emaki core (`src/`) and the root toolchain have no knowledge of Tauri, Wails, Rust or Go, beyond the two neutral excludes. Native sources must stay inside their example directories, and both native examples must use only public emaki entries.

**Imitate.** `test/boundary.test.ts` itself: `importPattern()`, `classify`, `importsVim`, the `node:fs` dynamic import and the `walk` helper. Add pure classifier functions and synthetic-string unit tests in the same style.

## Non-goals

- No changes to `src/`, `package.json`, `package-lock.json`, `vite.config.ts`, `vitest.config.ts`, `scripts/` or `.gitignore`.
- Do not modify or weaken existing assertions. The one existing-test change is the extra skip in "keeps the package independent".

## File-level changes

### `tsconfig.json`

Set `exclude` to `["test/fixtures/languages", "examples/tauri-editor", "examples/wails-editor"]`. Nothing else changes.

### `test/boundary.test.ts`

1. In `keeps the package independent`, also skip `path === 'examples/wails-editor'`, next to the tauri skip.
2. Add these pure functions (signatures pinned):

   - **`nativeCoreIssues(file: string, source: string): string[]` (B1).**
     - Flag `/tauri|wails/i`.
     - Flag `/\bwindow\s*(?:\.\s*(?:go|runtime|__TAURI\w*)\b|\[\s*['"](?:go|runtime)['"])/`.
     - Flag any relative import that resolves to a path starting with `examples/`. Reuse the `classify` path resolution.
   - **`rootToolchainIssues(name: string, source: string): string[]` (B2).**
     - Let `banned = /tauri|wails|cargo|rustup|rustc|\bgo\s+(?:build|run|test|vet|install|mod)\b|mise\s+x/i`.
     - **`name === 'tsconfig.json'`:**
       1. `JSON.parse` the source.
       2. Every `exclude` entry must be in `{test/fixtures/languages, examples/tauri-editor, examples/wails-editor}`.
       3. Delete `exclude` from the parsed object, then test `banned` against `JSON.stringify` of the rest.
     - **`name === 'vite.config.ts'`:**
       1. The literal `server: { watch: { ignored: ['**/tauri-editor/src-tauri/**'] } }` must occur **exactly once**. Zero occurrences or a duplicate is an issue.
       2. Remove that single occurrence and test `banned` against the remainder.
     - **Any other name:** test `banned` against the full text with **no** exemption.
     - **`name === 'package.json'` only:** also flag any key of `dependencies`, `devDependencies` or `peerDependencies` matching `/tauri|wails/i`.
   - **`misplacedNativeFile(path: string): string | null` (B3).**
     - `*.go`, `go.mod`, `go.sum` and `wails.json` must be under `examples/wails-editor/`.
     - `*.rs`, `Cargo.toml`, `Cargo.lock` and `tauri.conf.json` must be under `examples/tauri-editor/src-tauri/`.
     - The only exceptions are `test/fixtures/languages/go.go` and `test/fixtures/languages/rust.rs`.
   - **`nativeExampleImportIssues(example: 'tauri-editor' | 'wails-editor', file: string, source: string, exportKeys: string[]): string[]` (B4).**
     - A bare specifier must be `'emaki' + key.slice(1)` for a non-wildcard `exports` key, or start with `emaki/languages/` for the `./languages/*` key.
     - Backend packages: for `tauri-editor`, `@tauri-apps/api` or `@tauri-apps/api/...`. For `wails-editor`, none.
     - A relative specifier must resolve inside `examples/<example>/`.
3. Add `describe('native toolchain boundary')` with these cases:
   - **B1 (repo walk):** walk `src/` (`.ts` files) and expect no `nativeCoreIssues`.
   - **B2 (repo files):** for `package.json`, `package-lock.json`, `tsconfig.json`, `vite.config.ts`, `vitest.config.ts` and every `scripts/*.mjs`, expect `rootToolchainIssues` to be `[]`.
   - **B3 (repo walk from root):** skip directory names `.git`, `node_modules` and `dist`, and the top-level `tmp`. Do not follow symlinks; `Dirent.isDirectory()` is already false for symlinks. Expect no `misplacedNativeFile` hits.
   - **B4 (repo walk):** walk `examples/tauri-editor/src` and `examples/wails-editor/src` (`.ts` files). The `exportKeys` come from `Object.keys(JSON.parse(root package.json).exports)`. Expect `[]`.
   - **B5 (synthetic classifier cases; each one is an `expect`):**

     | function | input | expected |
     |---|---|---|
     | B1 | `src/a.ts` containing `"@tauri-apps/api"` | flagged |
     | B1 | `src/a.ts` containing `window.go.main` | flagged |
     | B1 | `src/a.ts` containing `wails` | flagged |
     | B1 | `src/a.ts` containing `import x from '../examples/x'` | flagged |
     | B1 | `src/a.ts` containing `const cargoLockName = 'Cargo.lock'` | `[]` |
     | B1 | `src/a.ts` containing `{ id: "go", aliases: ["golang"] }` | `[]` |
     | B2 | current `tsconfig.json` text (exclude has the three entries) | `[]` |
     | B2 | current `vite.config.ts` text | `[]` |
     | B2 | `package.json` with script `npm --prefix examples/wails-editor run build` | flagged |
     | B2 | the same with `examples/tauri-editor` | flagged |
     | B2 | `node examples/tauri-editor/scripts/smoke.mjs` | flagged |
     | B2 | `tsconfig.json` with `include: ["examples/wails-editor"]` | flagged |
     | B2 | `tsconfig.json` with an exclude entry `examples/other` | flagged |
     | B2 | vite text that keeps the watcher setting and adds `examples/wails-editor/index.html` to inputs | flagged |
     | B2 | vite text with the watcher setting duplicated | flagged |
     | B2 | **relocation:** vite text with `server.watch` removed, `const x = { ignored: ['**/tauri-editor/src-tauri/**'] }` at top level, and inputs `new URL('./examples/' + x.ignored[0].split('/')[1] + '/index.html', import.meta.url).pathname` | flagged |
     | B2 | text `invoke cargo build` | flagged |
     | B2 | `package.json` devDependency `@tauri-apps/cli` | flagged |
     | B3 | `src/x.go` | flagged |
     | B3 | `examples/wails-editor/app.go` | `null` |
     | B3 | `test/fixtures/languages/rust.rs` | `null` |
     | B3 | `examples/tauri-editor/src-tauri/src/lib.rs` | `null` |
     | B3 | `examples/wails-editor/x.rs` | flagged |
     | B4 | `../../src/index.ts` | flagged |
     | B4 | `emaki/vim` | `[]` |
     | B4 | `emaki/internal` | flagged |
     | B4 | `@tauri-apps/api/core` in `tauri-editor` | `[]` |
     | B4 | `@tauri-apps/api/core` in `wails-editor` | flagged |
     | B4 | `./backend` | `[]` |

## Key pitfalls

- The synthetic strings in this test file contain banned tokens. That is fine because B2 does not scan `test/`. Do **not** add `test/` to the B2 file list.
- To avoid tripping the existing `forbidden` text check, build forbidden legacy tokens with string concatenation, as the existing tests already do. The new native tokens are not in `forbidden`.
- Keep the B2 vite exemption **exactly** the full watcher literal. Matching just `ignored: [...]` or the bare glob reintroduces the WAILS-DESIGN-03 false negative.
- B3 must not descend into `node_modules` (npm packages may ship `.go` files) or into the top-level `tmp/`.
- B3 also skips two git-ignored build-output directories: `examples/wails-editor/build` and `examples/tauri-editor/src-tauri/target`.
  - Both lie inside their own allowed roots, so skipping them cannot hide a misplaced file.
  - p06 builds into `build/` concurrently in wave 2. Without the skip, the walk could race on an entry that disappears (ENOENT).
  - Record this skip in a comment next to the walk.
- Without the `examples/wails-editor` skip, the existing independence walk fails on the subproject's `vite`/`playwright` imports.

## Verification (cwd repository root; log to `tmp/wails-editor-20261125/wails-p03-boundary/`)

| command | must show |
|---|---|
| `npx vitest run test/boundary.test.ts` | exit 0; the new cases pass; record the boundary test count |
| `npx tsc --noEmit` | exit 0 (the root typecheck, which now excludes `examples/wails-editor`) |
| `git diff --stat -- src package.json package-lock.json vite.config.ts vitest.config.ts scripts .gitignore` | empty |

Run nothing else here, in particular not the full root `npm test` or `npm run build`. p04, p05 and p06 write concurrently in wave 2 (WAILS-PLAN-02).

**Gates owned by serial reconciliation, not this plan:**

- **V1:** the full root `npm run check && npm test && npm run build`. Total tests must be at least the p02 V0 baseline plus the new boundary cases, with 0 failed, and `ls dist` must show no `wails-editor` or `tauri-editor`.
- **V1b:** the Node-only PATH run.

Both are listed in the dispatch `serialReconciliation`.

## Acceptance criteria

- The tsconfig exclude has exactly three entries.
- All B1–B5 cases exist and pass in the targeted vitest run, and `npx tsc --noEmit` exits 0. The existing boundary tests are unchanged apart from the extra skip.
- The progress log records the boundary test count and notes that V1/V1b (with the V0 comparison) are reconciliation's responsibility.

## Implementation progress

- Implemented the three-entry exclude and B1–B5 boundary checks; targeted Vitest passed 9 tests, root `npx tsc --noEmit` passed, and the protected-path diff was empty. Evidence is in `tmp/wails-editor-20261125/wails-p03-boundary/`.
- V1, V1b and the V0 count comparison remain assigned to serial reconciliation. Formal review and completion records follow implementation.
