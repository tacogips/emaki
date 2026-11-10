# P07 `vim-p07-docs-verify`: README, conditional input fix, full gates V0–V7

- **Wave:** 4
- **dependsOn:** `vim-p01-engine`, `vim-p02-packaging`, `vim-p03-adapter`, `vim-p04-tauri-dirty`, `vim-p05-rust-confirm-open`, `vim-p06-tauri-vim`
- **Design:** `design-vim.md` §7 (native confirmation and the conditional input fix), §8 README, §9 D8, §10 V0–V7
- **writePaths:**
  - `README.md`
  - `src/input/input.ts` (conditional, see Changes 2)
  - `test/input/native-dirty-sequence.test.ts` (conditional)
  - `dist` (artifact)
  - `perf-results` (artifact)
  - `examples/tauri-editor/dist` (artifact)
  - `examples/tauri-editor/src-tauri/target` (artifact)
  - `tmp/vim-20261111/vim-p07-docs-verify` (artifact)
  - `impl-plans/progress/vim-p07-docs-verify.md`
- **sharedPaths:** none

## Intent

Document `emaki/vim` and the Tauri vim toggle. Record the dirty-on-launch root cause and its observation status. Prove every acceptance gate, including the **byte-identical core bundle**.

## Non-goals

- No feature work.
- No edits to other plans' files. A failing gate is recorded with its log path and owning plan, and repaired by serial reconciliation.
- Do not implement user-qa #1. No core cursor wiring.
- Do not run any GUI app in the background.

## Changes

### 1. `README.md`

Add a `## emaki/vim` section after the language sections. It covers:
- Import and usage: `createEditor(host, { modalKeys: v })`, then `v.attach(editor, host)`.
- `state` (`mode`, `pending`, `prompt`, `message`), `onChange` and `cursorShape`.
- The supported features: modes, motions, operators, text objects, registers, counts, dot repeat, undo/redo, search, marks, ex, hop, and hints if kept per the p01 log.
- `ex` delegation and the `clipboard` option.
- That `emaki/vim` is opt-in with zero core-bundle impact.
- The known limitation that the bar caret stays visible behind the mark-based block cursor.

In the existing Tauri section, add:
- the vim toggle and its persistence key
- the ex mapping table (`:w`, `:w path`, `:wq`, `:q`, `:q!`, `:e`, `:e path`, with the guard and native confirmation)
- the dirty-on-launch root cause: the p04 hypothesis paragraph plus the V7 status (observed event, or "analyzed, not natively observed")

Keep the README's existing heading style.

### 2. Conditional input fix

This applies **only if** V7 is natively observed **and** the trace shows a non-identical `docChanged` coming from an emaki input path. Then:
1. Fix that path in `src/input/input.ts` minimally.
2. Add `test/input/native-dirty-sequence.test.ts` (jsdom), which replays the observed event sequence and asserts the document is unchanged. Imitate `test/input/vertical-motion.test.ts`.
3. Re-run V1–V3. V2 must remain byte-identical; if it cannot, stop and record a user-qa #1-style blocker instead of committing.

Otherwise, **do not edit** these two files.

## Verification

All logs go to `tmp/vim-20261111/vim-p07-docs-verify/`. Use foreground runs only, and record the exit code of each.

| # | command | must show |
|---|---|---|
| V0 | `git archive 283d6bc32cc5c35544a1c7498bc4e307d8e0a160 \| tar -x -C tmp/vim-20261111/vim-p07-docs-verify/base` (after `mkdir -p` of that directory), then `node scripts/bundle-size.mjs --root tmp/vim-20261111/vim-p07-docs-verify/base --entries core --out tmp/vim-20261111/vim-p07-docs-verify/core-before.json` | exit 0 |
| V1 | `npm run check && npm test && npm run build && node scripts/bundle-size.mjs --out tmp/vim-20261111/vim-p07-docs-verify/all.json` | exit 0. `test/vim/*` and `test/boundary.test.ts` pass. `all.json` `entries` has `./vim` |
| V2 | `node scripts/bundle-size.mjs --entries core --out tmp/vim-20261111/vim-p07-docs-verify/core-after.json`, then a `node -e` comparison of `entries[k].raw` and `entries[k].gzip` for `.`, `./engine`, `./json` and `./diff` between before and after, exiting 1 on any difference | exit 0, and **identical bytes** |
| V2b | `git diff --name-only 283d6bc -- src ':!src/vim'` | empty, or only `src/input/input.ts` when Changes 2 applied |
| V3 | `npm run perf` | exit 0 and the same verdicts as recorded on `main` in `impl-plans/progress/syntax-p10-perf-harness.md`, or the harness's own pass criteria. Because V2b proves the core is unchanged, any regression is environment noise: record it and do not fix it |
| V4 | `cd examples/tauri-editor && npm run check && npm run build && npm run smoke` | exit 0. The smoke JSON has every check `ok` (old, p04 launch regression, p06 vim / `:q` / `:e` / clipboard / persistence) |
| V5 | `cd examples/tauri-editor/src-tauri && ~/.cargo/bin/cargo test && ~/.cargo/bin/cargo clippy -- -D warnings` | exit 0, with 8 tests |
| V6 | `cd examples/tauri-editor && PATH=$HOME/.cargo/bin:$PATH npx tauri build --debug --no-bundle` | exit 0. `src-tauri/target/debug/emaki-tauri-editor` exists |
| V7 | native observation | run only if an interactive GUI session with Web Inspector is available. Launch the debug binary with a file argument in the foreground, set `localStorage['emaki-tauri-editor.traceDirty']='1'`, relaunch, and record the `[dirty-trace]` lines and the title. Otherwise record "not observed (no GUI session)". Never claim it passed |
| V8 | `rg -n 'vactr\|/editor/' src test scripts` | no matches |
| V9 | `git status --porcelain` | no `node_modules`, `dist`, `target` or `tmp` entries. `package-lock.json` and `Cargo.lock` are unchanged |

## Done criteria

- V0–V6, V8 and V9 meet their expected results. V7 is recorded honestly.
- The README sections exist.
- The progress log contains:
  - every command with its exit code and log path
  - the V2 byte table
  - the root-cause statement for the commit message
  - a consolidated per-suite port table, copied from the p01 progress log
