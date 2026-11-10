# P06 `vim-p06-tauri-vim`: example vim toggle, mode indicator, ex mapping, guarded `:e {path}`

- **Wave:** 3
- **dependsOn:** `vim-p03-adapter`, `vim-p04-tauri-dirty`, `vim-p05-rust-confirm-open`
- **Design:** `design-vim.md` §7 (Wiring, UI, Persistence, Toggle, Shortcuts, Ex mapping, the `openNamed` flow (DR-01), smoke steps 2–5) and §9 D5/D7
- **Contracts:** overview C2 (consumer), C4 (consumer), C5 (p06 part), C6
- **writePaths:**
  - `examples/tauri-editor/index.html`
  - `examples/tauri-editor/style.css`
  - `examples/tauri-editor/vite.config.ts`
  - `examples/tauri-editor/tsconfig.json`
  - `examples/tauri-editor/dist` (artifact)
  - `tmp/vim-20261111/vim-p06-tauri-vim` (artifact)
  - `impl-plans/progress/vim-p06-tauri-vim.md`
- **sharedPaths:**
  - `examples/tauri-editor/src/main.ts`
  - `examples/tauri-editor/src/mock-ipc.ts`
  - `examples/tauri-editor/scripts/smoke.mjs`
- **sharedPathNotes:**
  - `examples/tauri-editor/src/main.ts`: p04 (wave 1) rewrote the dirty, title and trace logic. Add only the vim wiring, ex mapping, `openNamed` and the busy helper. Keep every p04 behavior intact.
  - `examples/tauri-editor/src/mock-ipc.ts`: add `confirmOpen` and `confirm_open_path`. Keep p04's seed and `dispatchIdentity`.
  - `examples/tauri-editor/scripts/smoke.mjs`: append the vim and `:e` scenarios. Keep all existing checks and p04's launch-regression page.

## Intent

Let users enable vim in the Tauri example from the status bar. Show the mode and the prompt. Map `:w`, `:wq`, `:q`, `:q!`, `:e` and `:e {path}` to app actions, without ever losing unsaved edits. Keep `Cmd+N/O/S/Shift+S` working in all modes.

## Non-goals

- No edits to `src/vim/**`. An API defect is recorded as a blocker.
- No Rust edits, since p05 owns `confirm_open_path`.
- No runtime hook swap; toggling remounts.
- No undo preservation across a toggle.

## Changes

### Wiring

- **`vite.config.ts`:** add the alias `{ find: /^emaki\/vim$/, replacement: repoRoot + 'src/vim/index.ts' }`.
- **`tsconfig.json`:** add `"emaki/vim": ["../../src/vim/index.ts"]` to `paths`.

### UI

- **`index.html`:** in the footer, add `<label><input type="checkbox" id="vim"> vim</label><span id="vim-mode" hidden></span>`. No inline `style` or `script` (CSP).
- **`style.css`:** minimal styling for the new elements, imitating the existing footer rules.

### `main.ts`

**Persistence.**
- At startup: `vimOn = read()`, where `read` is `try { return localStorage.getItem('emaki-tauri-editor.vim') === '1' } catch { return false }`. Set `#vim.checked = vimOn`.
- On checkbox `change`:
  1. Set `vimOn`.
  2. Run `try { localStorage.setItem(key, vimOn ? '1' : '0') } catch {}`.
  3. Live-remount via the existing path `mount(handle.state.doc.toString(), langId, handle.state.selection.main, dirty, true)`. This keeps `dirty` and p04's `clean`.

**`mount`.**
- Create `const v = vimOn ? vim({ ex }) : undefined`.
- Pass `modalKeys: v` to `createEditor`.
- After creating the editor, call `v?.attach(handle, host)` and `v?.onChange(renderMode)`, then call `renderMode`.
- The previous `handle.destroy()` already tears the plugin down. Additionally call the previous `detach`, if one exists, *before* `destroy`.

**`renderMode(state)`.**
- `#vim-mode.hidden = !vimOn`.
- If a prompt is open, the text is `prompt.kind + prompt.text`. Otherwise map the mode:

  | mode | label |
  |---|---|
  | `normal` | `NORMAL` |
  | `operator-pending` | `NORMAL` |
  | `insert` | `INSERT` |
  | `visual` | `VISUAL` |
  | `visual-line` | `VISUAL LINE` |
  | `visual-block` | `VISUAL BLOCK` |
  | `replace` | `REPLACE` |

- If `state.message` is set, write it to `#status-msg`.

**Busy helper.** Extract `run(action: () => Promise<unknown>)`, used by both the keydown shortcuts and `ex`:
- if `busy`, return
- otherwise set `busy = true`, run the action with `.catch` writing to `#status-msg`, and clear `busy` in `.finally`

The shortcut listener behavior is otherwise unchanged.

**`ex(cmd)`.** Returns `true` synchronously for the handled names below; anything else returns `false`.

| command | action |
|---|---|
| `w` / `write`, no args | `run(() => save())` |
| `w` / `write` / `saveas` / `sav` with args | `run(() => save(true, basename(args)))` |
| `wq` / `x` | `run(async () => { await save(); if (!dirty) await getCurrentWindow().destroy(); })` |
| `q` / `quit` without bang | `run(async () => { if (await guard()) await getCurrentWindow().destroy(); })` |
| `q!` | `run(() => getCurrentWindow().destroy())` |
| `e` / `edit`, no args | `run(() => openFile())` |
| `e` / `edit` with args | `run(() => openNamed(args))` |

To pass a suggested name, extend `save(as, suggested?)`. The default stays the current basename or `untitled.txt`.

**`openNamed(path)` (DR-01).** The order is exact:
1. `if (!(await guard())) return`
2. `const p = await invoke<string | null>('confirm_open_path', { path }); if (!p) return`
3. `await openPath(p)`

`openPath` reads before replacing anything, so a read error leaves the document intact. The error goes to `#status-msg`.

### `mock-ipc.ts`

- Add `confirmOpen: true` to the mock object and its typing.
- `confirm_open_path` returns `mock.confirmOpen ? args.path : null`. The command name is recorded in `calls` by the existing push.

### `smoke.mjs`

Use a fresh page, or the main page after the existing flow. Clear `localStorage` first. Read text via `__tauriEditorMock.text()`. Dispatch keys with `page.keyboard`. Assert `#vim-mode` with `textContent`.

1. **Basics.**
   1. Seed and open `/mock/v.txt` with content `ab\n`. Click `#vim`, then `#vim-mode` reads `NORMAL`.
   2. Press `i` → `INSERT`. Type `hi`, press `Escape` → `NORMAL`. The title has `•`.
   3. Type `:w`. Check that `#vim-mode` reads `:w` before Enter. Press `Enter`. `files['/mock/v.txt']` contains `hi`, the title is clean, and `calls` includes `write_text_file`.
   4. In NORMAL mode, press `x`, then `ControlOrMeta+s`. The file is updated and the title is clean.
   5. Type `/hi`, Enter. Type `/zz`, press `Escape`. The text is unchanged and `#vim-mode` reads `NORMAL`.
   6. **App shortcut and clipboard during a prompt.**
      1. Make the document dirty (`i`, `z`, `Escape`). Type `/ab`. Press `ControlOrMeta+s`. `write_text_file` is called again, the title is clean, and `#vim-mode` still reads `/ab`.
      2. Dispatch `new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true })` on `#editor textarea`, where `dt` is a `DataTransfer` with `text/plain` `ZZ`. `text()` is unchanged and `#vim-mode` reads `/abZZ`.
      3. Press `Escape`. `text()` is unchanged.
2. **`:q` guard.** Make the document dirty. Set `discard = false`. Type `:q`, Enter. `calls` gains `confirm_discard`; the title and text are unchanged.
3. **`:e {path}` (DR-01).** Seed `/mock/other.txt` with `other\n`. The document is dirty with text T at path P.
   1. **Declined discard.** `discard = false`, `confirmOpen = true`. Run `:e /mock/other.txt` and Enter. `calls` gains `confirm_discard` and no `confirm_open_path`. Text, title (with `•`) and `#pos` are unchanged.
   2. **Declined path.** `discard = true`, `confirmOpen = false`. Same command. `calls` gains `confirm_open_path` and no new `read_text_file`. Text, title and `#pos` are unchanged.
   3. **Success.** `discard = true`, `confirmOpen = true`. Same command. The title is `other.txt — emaki`, `#lang` is `plaintext`, and `text()` is `other\n`.
4. **Persistence.** `page.reload()`. `#vim` is checked and `#vim-mode` is visible. Uncheck `#vim`: `#vim-mode` is hidden, and `localStorage['emaki-tauri-editor.vim'] === '0'`.

## Pitfalls

- **Shortcut listener.** The window capture listener must still run first. Do not move it into vim.
- **Stale vim instance.** A toggle remount must reuse the live remount, not `openPath`, so `dirty` and `clean` survive. A stale vim instance must not survive: create a new `vim()` per mount.
- **Prompt chars in the title.** Do not render prompt characters into the document title.
- **CSP.** No `innerHTML` and no inline styles. Use `textContent` and `hidden`.
- **Production bundle.** Keep mock-only code behind `MODE === 'mock'`. `dist` must not contain `mockIPC`.
- **Smoke stays green.** It must not depend on vim being off initially: clear storage in `addInitScript` for the existing pages.

## Verification

Run from `examples/tauri-editor`. Write each log to `tmp/vim-20261111/vim-p06-tauri-vim/`.

| command | log | must show |
|---|---|---|
| `npm run check` | `check.log` | exit 0 |
| `npm run build` | `build.log` | exit 0 |
| `rg -n 'mockIPC\|dispatchIdentity' dist` | `dist-grep.log` | no match |
| `npm run smoke` | `smoke.log` | exit 0; the JSON has every old, p04 and new check `ok` |

## Done criteria

- All four commands meet their expected results.
- The progress log maps every design §7 smoke step to its check name, and records the exit codes.
