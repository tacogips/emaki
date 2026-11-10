# Design: opt-in vim modal editing (`emaki/vim`), Tauri example vim toggle, dirty-on-launch fix

**Status.** Accepted for implementation (revision 3: addresses Step 3 findings DR-01 through DR-05).

**Scope.**

- A new `src/vim/` module, ported from the vactr vim implementation. vactr is a read-only reference: about 4.2k lines, 25 modules plus `presets/`. The module is published as the `./vim` subpath.
- Ported tests under `test/vim/`.
- The README.
- `examples/tauri-editor`: a vim toggle, a mode indicator, ex commands, and the dirty-on-launch fix.

**Core library files are not modified.** That includes `src/types.ts`, `src/editor.ts`, `src/editor-frame.ts`, `src/index.ts`, `src/input/**` and `src/render/**`. The one exception is the conditional input fix in section 7. vactr and chilla are not modified, and migrating vactr to `emaki/vim` is out of scope.

**Related.** `design-tauri-editor.md` (its section 7 dirty rule is superseded by section 7 here) and `design-docs/user-qa/vim-qa.md`.

## 1. Baseline (HEAD 283d6bc)

**Hook contract (`src/types.ts:9`).** `ModalKeyHook { handleKey(input), allowsTextInput(), overwriteRange(text), noteCompositionDiscarded(), flushPendingInput?() }`.
- It is wired at `src/editor.ts:24,71` to `InputController.setModalHook`.
- In `src/input/input.ts`, keys are resolved in this order: highest keymaps, then `hook.handleKey`, then default keymaps and the keyboard.
- While `allowsTextInput()` is false, the hook gates IME composition and `beforeinput`/`input`.
- `insertText` honours `overwriteRange`, which is what replace mode uses.

**Existing public API covers everything vim needs.** `EditorHandle` already has:
- `state`, `dispatch`, `undo` and `redo`
- `scrollTop`, `scrollTo`, `lineTop` and `lineAtHeight`
- `addPlugin`, `focus` and `onUpdate`

`addPlugin` provides a `PluginHost`, which has:
- `marks(owner)`, where `MarkStyle` supports `background`, `label`, and `minWidth` for empty ranges (`src/decor/marks.ts:33`, `src/render/decoration-pass.ts:73,124-129`)
- `viewport` (with height)
- `coordsAtPos` and `requestFrame`

**Renderer cursor shape.** `RenderFeedback.cursorShape`/`hopLabels` exist, but `editor-frame.ts:47` never sets them. Using them would need core edits, which would change the core bundle (see section 9, D8).

**Exports and bundle size.**
- `package.json` exports `.`, `./engine`, `./diff`, `./json`, `./languages` and `./languages/*`. There is no `./vim`.
- `scripts/bundle-size.mjs` measures `.`, `./engine`, `./json` and `./diff`, plus the languages entries under `--entries all`.

**Boundary test (`test/boundary.test.ts`).** It forbids the text `vactr`, `solid-js` and `/editor/` in `src/`, `test/` and `scripts/`. It also allows only `@codemirror/state` and `@codemirror/commands` as package imports in `src/`. Ported files therefore carry no provenance comments; provenance goes in the commit message only.

**Tauri example (`examples/tauri-editor/src/main.ts`).**
- Line 27: any `docChanged` sets `dirty = true`.
- Line 15: `title()` fires an unordered `void setTitle(...)`.
- Lines 31-34: `openPath` has no guard. Only `openFile` and `newFile` call `guard()`.

## 2. Goals and non-goals

**Goals.** These come from the intake acceptance signals. `vim()` from `emaki/vim` is passed to `createEditor` as `modalKeys` and then attached. It provides:

- Modes: normal, insert, replace (if present in the source), visual, visual-line, operator-pending, and the `:`, `/` and `?` prompts.
- Motions, operators, text objects, registers, counts, dot repeat, undo/redo, search, marks and ex commands.

The rest of the goals:

- Ported tests pass.
- Mode and cursor style are available through public API.
- The core bundle is unchanged.
- The Tauri toggle, mode indicator and ex mapping work, and the smoke test is extended.
- The dirty-on-launch fix ships with its root cause documented.
- All gates stay green.

**Non-goals.**

- A runtime `setModalKeys` (toggling remounts instead).
- Persisting vim settings or keymaps.
- vactr UI: the status component, transport and settings store.
- `isFileBoundary` semantics.
- IME composition inside the `:`/`/`/`?` prompt (composition is discarded there).
- Any feature the source does not have.

## 3. Module layout and packaging

```
src/vim/
  index.ts          public entry: vim(options) -> Vim; re-exports type ModalKeyHook/ModalKeyInput from '../types'
  host.ts           VimHost (engine's editor surface) built from EditorHandle + an internal plugin (§4)
  cursor.ts         block/underline cursor + hop labels as marks (§4)
  prompt.ts         engine-owned prompt line editing (§5.2)
  <ported modules>  actions controller ex execute extended keys keymap-runtime keymap-schema mapper marks motions
                    notation operators parser record registers search session surround textobjects types undo words
                    hop, hints (hints only under the §5.4 rule), presets/*
test/vim/*.test.ts  ported suites (§6) + test/support/vim-host.ts (pure EditorState fake VimHost)
```

- **Imports.** `src/vim/**` imports only `@codemirror/state`, `@codemirror/commands`, and emaki **types** by relative path (`import type` from `../types` and `../editor`). It has no value imports from core modules, so the vim bundle does not duplicate core.
- **Isolation from core.** No file outside `src/vim/` may import `src/vim`. A new `test/boundary.test.ts` assertion enforces this: it fails if a non-`src/vim/` file under `src/` has a relative import that resolves into `src/vim`.
- **Package export.** `package.json` `exports` gains `"./vim": "./src/vim/index.ts"`. Peers are unchanged.
- **Bundle-size script.** `scripts/bundle-size.mjs` adds `'./vim': 'src/vim/index.ts'` to the `all` selection only. The `--entries core` output set is unchanged.

## 4. Attaching without core changes

**Usage.**

```ts
const v = vim({ ex });
const editor = createEditor(host, { modalKeys: v });
const detach = v.attach(editor, host);   // same host element given to createEditor; call once; detach() before editor.destroy()
```

**Attach.** `attach(editor: EditorHandle, host: HTMLElement): () => void` does three things:
1. It stores the handle.
2. It calls `editor.addPlugin(plugin)`. The plugin is internal, named `emaki-vim`. Its `PluginHost` supplies marks, viewport, `coordsAtPos` and `requestFrame`.
3. It adds capture-phase `paste` and `cut` listeners on `host` for prompt clipboard isolation (§5.2).

The returned `detach` removes the plugin and both listeners.
- Before `attach`, `handleKey` returns `false` and `allowsTextInput()` returns `true`, so the editor behaves as if no hook were set.
- A second `attach` throws.

**`VimHost` (internal) is the only surface the engine uses.** It is built in `host.ts` from `EditorHandle` and the `PluginHost`:
- `state`, `dispatch`, `undo` and `redo`
- `scrollTop`, `scrollTo`, `lineTop` and `lineAtHeight`
- `viewport` (from `PluginHost.viewport`), used for H/M/L and Ctrl-D/U/F/B
- `coordsAtPos`
- `marks(owner)`

Text insertion and default editing keys inside vim (for example `<BS>`/`<CR>` in mappings, `o`/`O`) are implemented in `src/vim` with `dispatch` and `@codemirror/commands` state commands such as `deleteCharBackward` and `insertNewlineAndIndent`, all with `userEvent: 'input.type'`/`'delete'`. Any vactr surface member with no `VimHost` equivalent is likewise implemented inside `src/vim` on top of this list, or dropped and listed in the commit message. No new core API is added.

**Cursor style (`cursor.ts`).** The block cursor is drawn as a mark:
- On a character: `{from: head, to: nextGraphemeEnd, style: {background: palette.cursor with alpha 0.6}}`.
- At end of line or on an empty line: an empty range with `minWidth` equal to one cell width, measured from `coordsAtPos`. Fallback is 8 px.
- Underline (replace mode): `style.underline`.
- Bar mode (insert): the mark is cleared.

The marks are recomputed from the plugin's `docChanged` hook and from `editor.onUpdate` when the selection is set. Hop labels use marks with `style.label`.

**Known limitation.** emaki's own bar caret is still drawn at the left edge of the block. Removing it needs the core wiring that the pending scope amendment `user-qa/vim-qa.md` #1 proposes.

**Key rules.** `handleKey` returns `false` for any input with `metaKey`, so platform and app `Cmd+` shortcuts always fall through. The core key precedence is unchanged.

## 5. `emaki/vim` public API and behavior

### 5.1 API

```ts
export type VimMode = 'normal' | 'insert' | 'replace' | 'visual' | 'visual-line' | 'visual-block' | 'operator-pending';
export interface VimPrompt { kind: ':' | '/' | '?'; text: string }
export interface VimState { mode: VimMode; pending: string; prompt: VimPrompt | null; message: string | null }
export interface VimOptions {
  ex?: (command: { name: string; args: string; bang: boolean; line: string }) => boolean; // app ex; true = handled
  clipboard?: { read(): string | Promise<string>; write(text: string): void };            // '+'/'*' registers
  keymap?: unknown /* ported keymap-schema data */; preset?: string;                       // plain data, no persistence
}
export interface Vim extends ModalKeyHook {
  attach(editor: EditorHandle, host: HTMLElement): () => void;
  readonly state: VimState; readonly cursorShape: 'bar' | 'block' | 'underline';
  onChange(cb: (state: VimState) => void): () => void;   // fires once per change of mode/pending/prompt/message
}
export function vim(options?: VimOptions): Vim;
```

Cursor shape is derived from the mode:
- `block` for normal, visual (all three) and operator-pending
- `bar` for insert
- `underline` for replace

### 5.2 Prompt ownership (`:`, `/`, `?`)

**The engine owns prompt editing; there is no UI component.** The hosting app only *displays* `state.prompt` and `state.message`. This replaces the reference status UI that called `submitPrompt`/`cancelPrompt` (controller.ts:163-187, wired from the reference mount at vim-mount.ts:201-203). Those controller methods are ported unchanged, and their only caller becomes `prompt.ts`.

Data flow: keydown on the input bridge → `InputController` → `vim.handleKey(input)`.

1. In normal or visual mode, `:`, `/` or `?` sets `state.prompt = {kind, text: ''}` and fires `onChange`. For `:` from visual mode, the text is `'<,'>`, as in the source.
2. While the prompt is active, `handleKey` consumes every non-`metaKey` key (returns `true`), and `allowsTextInput()` returns `false`. The core therefore blocks `beforeinput`/`input` document mutation, including `insertFromPaste`/`insertFromDrop`, and discards IME composition.

   **Clipboard isolation (DR-05).** The core `paste`/`cut` listeners are attached to the bridge textarea (`src/input/input.ts:82-84`). They call `replaceSelection` and delete without consulting `allowsTextInput()`, which is a separate path. The vim host listeners therefore intercept clipboard events before they reach the core:
   - **Mechanism.** The listeners are registered on `host` in the capture phase, so they run before the textarea's target-phase listeners for every `paste`/`cut`, whether the event comes from a keyboard shortcut, the app's Edit menu, a context menu, or a synthetic dispatch with no keydown.
   - **Paste while a prompt is active.** `preventDefault()` and `stopPropagation()`, then append the first line of `clipboardData.getData('text/plain')` to `prompt.text` (newlines are cut at the first `\n`; `\r` is removed) and fire `onChange`.
   - **Cut while a prompt is active.** `preventDefault()` and `stopPropagation()` only. The prompt has no selection, so nothing is cut, and the document and selection are untouched.
   - **When no prompt is active,** the listeners return immediately without touching the event. Insert-mode paste/cut and normal/visual clipboard behavior stay exactly as the core implements them today.
   - `copy` is not intercepted, because it never mutates the document.

   This needs no core change, so the core bundle is still unchanged (V2).

   The document cannot change while a prompt is open.
   - A printable key (`key.length === 1` with no ctrl or alt) appends to `text`.
   - `Backspace` removes the last UTF-16 code point pair-safely. On empty text, it cancels.
   - `Ctrl-U` clears the text.
   - `Enter` → `submitPrompt(text)`:
     - `:` runs the ported ex dispatcher (built-ins, otherwise `options.ex`, otherwise `message = 'E492: Not an editor command: …'`).
     - `/` and `?` run a forward or backward search, set the last-search register for `n`/`N`, and set `message` on no match (`E486: Pattern not found: …`).
     - Afterwards `prompt = null` and the mode returns to normal (or visual is left, as in the source).
   - `Escape`, `Ctrl-C` and `Ctrl-[` → `cancelPrompt()`: `prompt = null`, and the cursor, selection and document are unchanged.
3. `message` is cleared by the next key that starts a command.

### 5.3 Ex commands

- The built-ins ported from the source stay in the engine, for example `:s`, `:noh`, `:{n}`, `:marks` and `:reg`.
- Any other command goes to `options.ex`.
- `emaki/vim` has no file semantics for `:w`, `:q` or `:e`.

### 5.4 Stripped or adapted parts

- **`isFileBoundary`** (controller.ts:2) is dropped. Callers treat it as always `false`. This is an authorized test exclusion; see user-qa #2.
- **`hop`** is kept, with labels drawn as marks.
- **`hints`** is kept only if it can be expressed through `marks(owner)`. Otherwise it is stripped, which is an authorized exclusion stated in the commit message.
- **vactr UI, settings and keymap persistence, and transport** are stripped. The `clipboard` option replaces the vactr clipboard bridge.

## 6. Tests

**Reference inventory.** There are 31 suites under the reference `editor/test/code/vim/*.test.ts`, and every one is accounted for:

- **Fully ported** (same case names; only fixtures adapted): actions, controller, controller-io, extended, extended-controller, keys, keys-extended, macro-marks, marks, mapper, motions, notation, operators, parser, parser-extended, presets, purity, record, registers, search-ex, surround, textobjects, undo, undo-repeat and words.
- **Ported with possible case-level exclusions:**
  - `host-keymap`: its host-keymap precedence assertions are re-expressed against emaki's `runKeymaps('highest')` → hook → default order. Cases about vactr app keymaps are excluded.
  - `keymap-controller`, `keymap-parity` and `keymap-schema`: schema, parity and runtime assertions are ported. Cases about vactr persistence and the store are excluded.
  - `hop`: ported. Overlay rendering assertions become mark assertions.
  - `hints`: ported if hints is kept (§5.4). Otherwise the whole suite is excluded.

**Outside the vim directory.**
- `vim-clipboard`: ported against `VimOptions.clipboard`.
- `vim-settings` and `vim-keymap-store`: only their pure schema and validation cases are ported. Persistence cases are excluded.
- UI tests (`test/ui/vim-status`, `vim-toggle`): reference only. Their behavior is covered by the integration test and the smoke test.

**Authorized exclusions are limited to:**
1. `isFileBoundary` behavior
2. vactr UI, persistence, store and transport
3. hints, if stripped

No assertion may be weakened. Expected values change only where the emaki fixture representation differs, for example mark ranges instead of overlay DOM.

**Fixtures.** `test/support/vim-host.ts` is a pure `VimHost` fake over `EditorState` with no DOM. Suites that need DOM use jsdom with `createEditor` and `attach`.

**Implementation evidence (required).** The commit message includes a table with one row per reference suite: the target `test/vim/*.test.ts` file, the number of reference cases, the number ported, and each excluded case with its exclusion class (1–3).

**New `test/vim/editor-integration.test.ts`** (jsdom). It uses real keydown events dispatched on the input bridge textarea of `createEditor(host, { modalKeys: v })` with `v.attach(editor, host)`, and covers:

- **Insert and undo.** `i`, typing (via `beforeinput` insertText), `Esc`, then `dd` and `u`, checking the document text, `state.mode` and the `cursorShape` transitions (block → bar → block).
- **Ex submit.**
  - `:s/a/b/` then Enter changes the document.
  - `:foo` then Enter sets `message` to `E492…` and leaves the document unchanged.
  - `:w` then Enter calls `options.ex` with `{name: 'w', bang: false}`.
- **Search.**
  - `/pat` then Enter moves the cursor to the next match forward.
  - `?pat` then Enter moves it to the previous match backward.
  - `n` repeats the search.
- **Cancel.**
  - `/pat` then Esc leaves the cursor, selection and document unchanged and sets `prompt = null`.
  - `:` then Backspace on empty text cancels.
  - A `beforeinput` insertText fired while the prompt is open does not change the document.
- **Clipboard during a prompt (DR-05).** Events are real `paste`/`cut` events dispatched on the bridge textarea with no preceding keydown. jsdom lacks `ClipboardEvent`/`DataTransfer`, so each test uses `new Event(type, {bubbles: true, cancelable: true})` with a `clipboardData` stub `{getData, setData}` defined on it.
  - **Paste during a `/` prompt.** On document `abc` (cursor at 0), open `/` and paste `ZZ\nyy`. The document stays `abc`, the selection is unchanged, `prompt.text === 'ZZ'`, and `defaultPrevented` is true. Then Enter: the message is `E486…` and the document is still `abc`.
  - **Cut during a visual `:` prompt.** Select a range with `vl`, then type `:` (the prompt text is `'<,'>`) and fire `cut`. The document and selection are unchanged and `prompt.text` is unchanged. Then Esc: `prompt === null` and the document is unchanged.
  - **Insert mode keeps clipboard behavior.** In insert mode (`i`), paste `QQ`: the document gains `QQ` at the cursor through the core path (not prevented by vim). With a selection in insert mode, `cut` removes the selected text and calls `setData`.
  - **Detach.** After `detach()`, a paste with no prompt follows the core path.
- **Cmd passthrough.** `Meta+s` returns `false` from `handleKey`.
- **Before attach.** Typing before `attach` inserts text as with no hook.
- **Cursor mark.** In normal mode, a block mark with owner `emaki-vim` covers the head.

**Unchanged tests.** All existing editor tests pass unmodified, and the boundary test adds the vim-isolation assertion from section 3.

## 7. Tauri example (`examples/tauri-editor`)

**Wiring.** Add an exact alias `^emaki/vim$` → `../../src/vim/index.ts` in `vite.config.ts`, plus a matching `tsconfig.json` `paths` entry.

**UI.** The footer gains:
- `<label><input type="checkbox" id="vim"> vim</label>`
- `<span id="vim-mode">`, which shows:
  - `NORMAL`, `INSERT`, `VISUAL`, `VISUAL LINE`, `VISUAL BLOCK` or `REPLACE`, or
  - `{prompt.kind}{prompt.text}` while a prompt is active.

  It is hidden when vim is off.

`message` shows in `#status-msg`.

**Persistence.** The value is stored in `localStorage['emaki-tauri-editor.vim']` as `'1'` or `'0'`. Reads and writes are each wrapped in `try/catch`; a failure reads as off, and a failed write is skipped.

**Toggle.** `mount()` builds `v = vimOn ? vim({ ex }) : undefined` and passes `modalKeys: v`. After `createEditor`, it calls `v.attach(handle, host)` and subscribes to `onChange`. Toggling remounts through the existing live-remount path, which keeps:
- the text
- the clamped selection
- `dirty`
- `clean` (see below)

Undo history is lost on remount, an accepted non-goal of `design-tauri-editor.md`.

**Shortcuts.** The window capture listener is unchanged, so `Mod+N/O/S/Shift+S` work in every vim mode, including an open prompt.

**Ex mapping (`ex` callback).** Every app action runs under the existing `busy` lifecycle: if `busy` is set the action is dropped, otherwise `busy` is set and cleared in `finally`. The callback returns `true` synchronously and runs the action asynchronously. Errors go to `#status-msg`.

| command | action |
|---|---|
| `:w` | Save |
| `:w {path}`, `:saveas {path}` | Save As (picker preselected with the basename) |
| `:wq` | Save. Once it settles, if the document is clean, `destroy` the window |
| `:q` | `if (await guard()) destroy` |
| `:q!` | `destroy` without the guard |
| `:e` | Open (`openFile`: guard → picker → `openPath`) |
| `:e {path}` | `openNamed(path)`, described below |
| anything else | returns `false` |

**`openNamed(path)` flow (DR-01).** The flow runs **guard → native path confirmation → `openPath`**:

1. `if (!(await guard())) return`. Declining discard leaves everything untouched: text, path, selection, `dirty`, `clean`, title, and the vim mode (normal).
2. `const p = await invoke('confirm_open_path', { path })`. On `null` (declined), return, with nothing changed as in step 1. The discard was approved but not acted on, and the document is still the same.
3. `await openPath(p)`. `openPath` reads before it replaces anything (`read_text_file` runs before `docId++`). On a read error, the message goes to `#status-msg` and the document is unchanged.

**New Rust command `confirm_open_path(path) -> Option<String>` (async).**
- It makes the path absolute and shows a native `blocking_show` Yes/No dialog, "Open {path}?".
- Yes grants the path and returns it; No returns `None`.
- The granted-path boundary of `design-tauri-editor.md` section 5 is preserved.
- The absolutizing helper is a plain function with a `cargo test`: relative paths resolve against the cwd, and absolute paths are unchanged.
- The mock implements it, governed by `__tauriEditorMock.confirmOpen: boolean`, and records it in `calls`.

**Dirty-on-launch fix.** This supersedes the dirty rule in `design-tauri-editor.md` section 7.

- **Root cause (hypothesis, not natively observed at design time).** `dirty` is set by *any* `docChanged` update, without comparing content. The native launch path differs from the mocked one only in the platform event stream: WKWebView focus, IME, text-input-client and `beforeinput`/`input` events after `handle.focus()`. The unchanged-value native fallback already returns early (`src/input/input.ts:291`). The remaining candidates are:
  - a non-cancelable `beforeinput`/`input` that reconciles to an identical splice
  - `insertReplacementText` (`input.ts:249-252`)
  - a composition commit (`input.ts:204`) emitted by the platform on focus
  - an out-of-order `setTitle`. This is a secondary contributor only: it cannot add `•` on its own, but it can leave a stale title.
- **Native confirmation (V7).**
  1. In the native debug build, set `localStorage['emaki-tauri-editor.traceDirty'] = '1'`.
  2. With the trace on, `onUpdate` logs each `docChanged` update's `userEvent`, its change ranges, and `doc.eq(clean)` through `console.debug`.
  3. Launch with a CLI file and record the observed event in the commit message and the README.
  4. If the change turns out non-identical and comes from an emaki input path, fix that path in `src/input/input.ts` and add a jsdom regression test under `test/input/` reproducing the observed event sequence. This conditional core change must keep the core bundle unchanged under V2. If it cannot, record it under user-qa #1.
  5. If no GUI session can be observed, the commit message says "root cause analyzed, not natively observed".
- **Fix (independent of the cause).**
  - The app keeps `clean: Text`: the document as last loaded or saved.
  - On every `docChanged`: `rev++` and `dirty = !handle.state.doc.eq(clean)`. `title()` runs only when `dirty` flips.
  - Open, New and Launch set `clean = handle.state.doc` after mount.
  - Save snapshots `{ docId, doc }`, writes `doc.toString()`, and on success with the same `docId` sets `clean = snap.doc` and `dirty = !current.eq(clean)`. Edits made during a write stay dirty ("Saved (newer edits unsaved)").
  - Remounts keep `clean`.
  - An edit that is undone back to `clean` reads clean.
- **Title.** `title()` sets `document.title` synchronously and applies the native `setTitle` through a latest-wins chain: one call in flight, and the newest pending string is applied when it settles.
- **What the regression tests prove.** The smoke checks below prove the **mitigation**: no-op and identity transactions and focus events cannot mark dirty. They do not prove the native causal mechanism, which only V7 can.

**Smoke additions (`scripts/smoke.mjs`).** The mock gains `initialPath` and `confirmOpen`, seeded before load through `page.addInitScript` (`window.__tauriEditorMockSeed`). The mock also exposes `dispatchIdentity()`, which replaces the whole document with itself through the handle.

1. **Launch regression.**
   1. Seed `initialPath = '/mock/hello.rs'` and load the page. The title is `hello.rs — emaki`, with no `•`.
   2. Fire synthetic `focus`, `selectionchange`, an `input` with the value unchanged, and `dispatchIdentity()`. The title still has no `•`.
   3. Type `x`, then Backspace. The title is clean.
2. **Vim basics.**
   1. Click `#vim`; `#vim-mode` shows `NORMAL`.
   2. `i` gives `INSERT`. Type `hi`, then `Esc` gives `NORMAL`, and the title has `•`.
   3. `:w` then Enter (`#vim-mode` shows `:w` before Enter). `files` contains `hi`, the title is clean, and `calls` has `write_text_file`.
   4. In NORMAL mode, `x` then `Mod+S` saves.
   5. `/hi` then Enter, then Esc during `/zz`. The text is unchanged and `#vim-mode` returns to `NORMAL`.
   6. **App shortcut and clipboard during a prompt (DR-05).**
      1. Make the document dirty. Type `/ab` (prompt open), then press `Mod+S`. `calls` gains `write_text_file`, the title is clean, and `#vim-mode` still shows `/ab`.
      2. Dispatch a `paste` event carrying `ZZ` on the bridge textarea. `text()` is unchanged and `#vim-mode` shows `/abZZ`.
      3. Press Esc. `text()` is unchanged.
3. **`:q` guard.** Make the document dirty, set `discard = false`, then `:q` and Enter. `calls` gains `confirm_discard`, and the text and title are unchanged.
4. **`:e {path}` (DR-01).** The document is dirty with text T and path P.
   1. **Declined discard.** With `discard = false` and `confirmOpen = true`, run `:e /mock/other.txt`. `calls` gains `confirm_discard` but **not** `confirm_open_path`. Text, path, title (with `•`) and the `#pos` selection are unchanged.
   2. **Declined path.** With `discard = true` and `confirmOpen = false`, repeat. `calls` gains `confirm_open_path` but no new `read_text_file`. Text, path, title and selection are unchanged.
   3. **Success.** With `discard = true` and `confirmOpen = true`, repeat. `#lang` is `plaintext`, the title is `other.txt — emaki` with no `•`, and the text is the seeded content.
5. **Persistence.** Reload the page; `#vim` is still checked. Uncheck it; `#vim-mode` is hidden.
6. All existing smoke checks are unchanged.

## 8. README

- **`emaki/vim` section.** It covers:
  - Install and usage: `createEditor(host, { modalKeys: v })` then `v.attach(editor, host)`.
  - The `state`/`prompt`/`message`/`onChange`/`cursorShape` API and the feature list.
  - `ex` delegation.
  - Opt-in, with zero core-bundle impact.
  - The known limitation that the bar caret stays visible behind the block cursor.
- **Tauri section.** It covers the vim toggle and its persistence, the ex mapping (including the guarded and confirmed `:e path`), and the dirty-on-launch root cause together with its observation status.

## 9. Decisions

1. **D1 — attach by the app.** The app calls `vim.attach(editor, host)` after `createEditor`. There is no core hook extension, so existing hooks are unaffected.
   - **D1a — prompt clipboard isolation** is done by vim-owned capture-phase `paste`/`cut` listeners on `host` (§5.2). They act only while a prompt is open, and need no core change.
2. **D2 — cursor and hop labels as marks.** They are drawn as marks through the plugin API. This needs no core rendering change.
3. **D3 — prompt editing is owned by the engine** inside `handleKey`, and apps only display `state.prompt`.
4. **D4 — ex delegates through the `ex` callback.** `emaki/vim` has no file semantics.
5. **D5 — toggle by remount.**
6. **D6 — `isFileBoundary` is dropped.**
7. **D7 — `:e {path}` order.** The flow is guard → native confirm (grant) → `openPath`, under `busy`.
8. **D8 — core-size acceptance is the effective input.** The core bundle is unchanged:
   - V2 compares `entries['.']` (and `./engine`, `./json`, `./diff`) raw and gzip bytes, which must be **identical** between the before (V0) and after JSON.
   - No core source files change, apart from the conditional input fix in section 7, which is also held to V2.
   - Using the renderer's native cursor shape would need core bytes. It is recorded only as an **unapproved, pending scope-amendment proposal** in user-qa #1, and is not implemented unless explicitly approved.
9. **D9 — dirty means content differs from the clean baseline.**

## 10. Verification

Logs go under `tmp/vim-20261111/`, with each command's exit status recorded.

| # | command | expected |
|---|---|---|
| V0 | before any change: `node scripts/bundle-size.mjs --entries core --out tmp/vim-20261111/core-before.json` | exit 0 |
| V1 | `npm run check && npm test && npm run build && node scripts/bundle-size.mjs` | exit 0. `test/vim/*` (including `editor-integration`) and boundary pass. The `./vim` entry is reported |
| V2 | `node scripts/bundle-size.mjs --entries core --out tmp/vim-20261111/core-after.json`, then compare with V0 | `.`, `./engine`, `./json` and `./diff` raw and gzip bytes are identical |
| V3 | `npm run perf` | same verdicts as on `main` |
| V4 | `cd examples/tauri-editor && npm run check && npm run build && npm run smoke` | exit 0. The smoke JSON shows the launch-regression, vim, `:q` and the three `:e` checks `ok` |
| V5 | `cd examples/tauri-editor/src-tauri && ~/.cargo/bin/cargo test` | exit 0, including the absolutize test |
| V6 | `cd examples/tauri-editor && PATH=$HOME/.cargo/bin:$PATH npx tauri build --debug --no-bundle` | exit 0 |
| V7 | native: launch the debug binary with a file argument and the trace on | title has no `•`. The trace is recorded, or reported "not observed" |

## 11. Risks

- **Vim surface mapping.** The mapping from the vactr surface to `VimHost` is confirmed only during implementation. Section 4 fixes the member list and requires in-vim shims or a recorded drop.
- **Visual fidelity.** The block cursor drawn as a mark still shows emaki's bar caret. This is documented, and the clean fix is the pending amendment (user-qa #1).
- **Native root cause.** It is unproven without a GUI session (V7). The mitigation is independent of the cause.
- **Boundary text.** Ported text containing `vactr` or `/editor/` fails the boundary test.
