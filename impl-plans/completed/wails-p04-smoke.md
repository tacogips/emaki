# wails-p04-smoke: Playwright smoke with mocked Go bindings

- **Wave:** 2
- **dependsOn:** `wails-p02-frontend`
- **Design:** `design-docs/specs/design-wails-editor.md` §7 (the check list, "Mock epoch lifetime" and the "Reload epoch" check), §13 V3. Baselines: `design-tauri-editor.md` §8 and `design-vim.md` §7/§7.1.
- **writePaths:**
  - `examples/wails-editor/scripts/smoke.mjs`
  - `examples/wails-editor/node_modules/.vite` (artifact root; Vite dev cache)
  - `tmp/wails-editor-20261125/wails-p04-smoke` (artifact root)
  - `impl-plans/progress/wails-p04-smoke.md`
- **sharedPaths:** none

## Intent and context

Prove the frontend's behavior in headless Chromium against the C5 mock, the same way the Tauri example's mock-IPC smoke does. Add checks for the Wails-specific contracts: `Quit`, ordered `SetDirty`, and the reload epoch.

**Imitate.** `examples/tauri-editor/scripts/smoke.mjs`, the whole file:

- the in-process `createServer({ configFile, mode: 'mock', server: { port: 0, strictPort: false } })`
- `ssrLoadModule` of `<repo>/src/language/registry.ts`
- `check()`
- error collection
- `finally` teardown
- the JSON summary and `process.exitCode`

## Non-goals

- Do not edit `src/*`, `package.json` or any p02 file. If the frontend misbehaves, record a blocker with the failing check and evidence. Do not patch p02 files.
- No `@playwright/test` and no new dependencies.

## File-level changes

### `examples/wails-editor/scripts/smoke.mjs`

Port every tauri check under the same names. Apply these renames:

- `__tauriEditorMock` → `__wailsEditorMock`
- `__tauriEditorMockSeed` → `__wailsEditorMockSeed`
- `write_text_file` → `WriteTextFile`
- `read_text_file` → `ReadTextFile`
- `confirm_discard` → `ConfirmDiscard`
- `confirm_open_path` → `ConfirmOpenPath`
- `pick_save_path` → `PickSavePath`
- `pick_open_path` → `PickOpenPath`
- localStorage keys → the C6 keys
- the seeding flag can stay `sessionStorage['p06-seeded']`. Do **not** call `sessionStorage.clear()`, because that would reset the epoch key.

The checks to port, in tauri order:

- open and detect typescript, edit marks dirty, save round trip
- deferred write preserves newer edits, discard declined, save newer edits
- write error preserves document, save as cancel unchanged, save after error
- unknown extension plaintext, registry option count
- launch title clean, launch baseline set before focus, identity and focus events stay clean, reverted edit reads clean
- vim basics, vim prompt shortcut and paste, `vim :q guard`
- `vim :e declined discard`, `vim :e declined path`, `vim :e success`
- vim persistence
- keymap load, keymap persisted, keymap invalid, keymap reset, keymap cancelled pick
- vim off

**Changed check.**

- `vim :q! skips guard`: wait for `calls.slice(n).includes('Quit')` and assert no new `ConfirmDiscard`. This replaces `plugin:window|destroy`.

**New checks.**

- **`close-guard dirty sync`**, on the first page:
  - after the first `// edit` → `mock.dirty === true`
  - after the following save → `false`
  - after the deferred-write sequence: `dirty` is true while `•` is shown and false after the clean save
  - all `dirtyCalls` share one epoch, and their `seq` values are strictly increasing in array order
- **`reload epoch`**, on the vim page (`vp`), around the existing `vp.reload()` of the vim persistence check:
  1. Before the reload, wait until `dirtyCalls.length >= 1`. Read `e1 = dirtyCalls[0][0]` and check that `e1 === mock.epoch`.
  2. After the reload, wait for `dirtyCalls.length >= 1` again and read `e2`.
  3. Assert `e2 > e1`, that every new-document entry has epoch `e2`, and that its first `seq === 1`.
- **`titles mirror`:** the last `titles` entry equals `document.title` after open and after save.

## Key pitfalls

- The mock `calls` also records `SetDirty`, `StartDirtySession` and `InitialPath`. Always use `calls.slice(before).includes(name)`, never exact-array equality.
- Keep `ControlOrMeta+` key presses, exactly as in the tauri smoke.
- Do not navigate the vim page to a new URL instead of `reload()`. A new tab or URL can lose the sessionStorage epoch semantics under test.
- Close every page or browser and the Vite server in `finally`. Never leave a detached process.
- Fail on any `pageerror` or console error, as tauri does.

## Verification (cwd `examples/wails-editor`; log to `tmp/wails-editor-20261125/wails-p04-smoke/`)

| command | must show |
|---|---|
| `npm run smoke` | exit 0; the JSON summary has `failed: 0` and includes `close-guard dirty sync`, `reload epoch`, `titles mirror` and `vim :q! skips guard` with `ok: true` |
| `node --check scripts/smoke.mjs` | exit 0 |

## Acceptance criteria

- Every ported tauri check plus the three new checks appear in the summary, all `ok: true`.
- The script owns and closes its server and browser.
- No file outside `writePaths` changed.

## Implementation status

- Implemented the port and Wails-specific checks. On the shared working tree, `node --check scripts/smoke.mjs` exited 0 and `npm run smoke` exited 0 with 33 passed, 0 failed. Logs: `tmp/wails-editor-20261125/wails-p04-smoke/`.
- Implementation acceptance criteria are met; formal review and combined-tree verification remain downstream.
