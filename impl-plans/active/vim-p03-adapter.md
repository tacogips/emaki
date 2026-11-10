# P03 `vim-p03-adapter`: `vim()` public API, attach, cursor marks, prompt editing, clipboard isolation

- **Wave:** 2
- **dependsOn:** `vim-p01-engine`
- **Design:** `design-vim.md` §4, §5.1, §5.2 (including DR-05 clipboard isolation), §6 (integration test), §9 D1/D1a/D2/D3
- **Contracts:** overview C1 (consumer), C2 (owner), C3 (`emaki-vim`)
- **writePaths:**
  - `src/vim/index.ts`
  - `src/vim/adapter.ts`
  - `src/vim/cursor.ts`
  - `src/vim/prompt.ts`
  - `test/vim/editor-integration.test.ts`
  - `tmp/vim-20261111/vim-p03-adapter` (artifact)
  - `impl-plans/progress/vim-p03-adapter.md`
- **sharedPaths:** none

## Intent

Turn p01's engine into the public, opt-in `emaki/vim` API, with **zero core changes**:

```ts
const v = vim({ ex });
const editor = createEditor(host, { modalKeys: v });
v.attach(editor, host);
```

Design §3 places the adapter in `host.ts`. Because p01 owns `host.ts` (the type contract), the adapter lives in `src/vim/adapter.ts` instead. This is file-level placement only, with no behavior difference.

## Non-goals

- Do not edit `src/vim/host.ts`, `controller.ts` or any other p01 file. A p01 defect is recorded as a blocker in the progress log, with a failing case.
- Do not touch core `src/**` outside `src/vim`.
- No new `EditorOptions` or `ModalKeyHook` members.
- No native cursor shape, which is pending user-qa #1.
- No `copy` interception.
- No IME support inside prompts.

## Changes

### `src/vim/adapter.ts`

Export `createVimHost(editor: EditorHandle, plugin: PluginHost): VimHost`, which maps C1 onto:
- `editor`: `state`, `dispatch`, `undo`, `redo`, `scrollTop`, `scrollTo`, `lineTop`, `lineAtHeight`
- `plugin`: `viewport`, `coordsAtPos`, `marks`

Use `import type` only for `EditorHandle` and `PluginHost`.

### `src/vim/cursor.ts`

- Export `cursorShapeFor(mode: VimMode): 'bar' | 'block' | 'underline'`:
  - `insert` → `bar`
  - `replace` → `underline`
  - everything else → `block`
- Export `cursorMarks(host: VimHost, shape, color: Rgba): Mark[]`:
  - **block, on a character:** `{from: head, to: nextGraphemeEnd, style: {background: [r, g, b, 0.6]}}`. Use `findClusterBreak` from `@codemirror/state` for the grapheme end.
  - **block, at end of line or on an empty line:** an empty range with `minWidth` equal to the cell width. Width is `coordsAtPos(head + 1).left - coordsAtPos(head).left` when both are on the same line and positive; otherwise 8.
  - **underline:** `style.underline: {color, thickness: 2}` over the same range.
  - **bar:** `[]`.
- The color is `plugin.theme.palette.cursor`.

### `src/vim/prompt.ts`

A small `PromptLine` class or object. It owns `text`, the editing rules, and the key → action decision:
- `open(kind, initial)`
- `key(input) -> 'consumed' | 'submit' | 'cancel'`:
  - a printable key (`key.length === 1`, no ctrl, alt or meta) appends
  - `Backspace` removes the last code point (surrogate-pair safe); on empty text it returns `cancel`
  - `Ctrl-U` clears
  - `Enter` → `submit`
  - `Escape`, `Ctrl-C` or `Ctrl-[` → `cancel`
  - other keys → `consumed`
- `paste(text)` appends the first line: cut at the first `\n` and remove `\r`.

### `src/vim/index.ts`

Exports `vim(options?)` returning a `Vim` that matches C2, plus the C2 type re-exports (`export type`).

**Before `attach`:**
- `handleKey` → `false`
- `allowsTextInput` → `true`
- `overwriteRange` → `null`
- the other hook methods are no-ops

**`attach(editor, host)`:**
- Throws if already attached.
- Calls `editor.addPlugin({ name: 'emaki-vim', attach(ph) { … } })` and captures the `PluginHost`. Verify in `src/plugin/runtime.ts` that `add` calls `attach` synchronously. If it does not, create the controller lazily on the first plugin `attach` call.
- Creates the controller with `createVimController(createVimHost(editor, ph), options)` and subscribes to it.
- Subscribes to `editor.onUpdate(u => { controller.noteUpdate(u); refreshCursor(); })`.
- Adds capture-phase `paste` and `cut` listeners on `host` (`addEventListener(type, fn, true)`).
- Returns a `detach` function that runs once and is idempotent. It removes the listeners, unsubscribes, calls `controller.dispose()`, and calls the plugin remover (which clears the marks).

**`handleKey(input)`:**
1. `metaKey` → return `false`.
2. If a prompt line is open: route through `PromptLine.key`:
   - `submit` → `controller.submitPrompt(text)`
   - `cancel` → `controller.cancelPrompt()`

   Then return `true`.
3. Otherwise delegate to `controller.handleKey`. Afterwards, if `controller.prompt` became non-null, call `PromptLine.open(kind, initial)`.

**`allowsTextInput()`:** `false` while a prompt is open; otherwise the controller's value.

**`state`:** combines `mode`, `pending` and `message` from the controller with `prompt: {kind, text}` from the `PromptLine`.

**`onChange`:** notifies once per change of any of `mode`, `pending`, `prompt.kind`, `prompt.text` or `message`. Compare with the previous snapshot so the callback does not fire twice.

**`cursorShape`:** `cursorShapeFor(mode)`. On mode or selection change, refresh `ph.marks('emaki-vim').set(cursorMarks(…))`.

**Clipboard listener** (only while a prompt is open, otherwise return immediately without touching the event):
- `paste` → `preventDefault()`, `stopPropagation()`, then `PromptLine.paste(e.clipboardData?.getData('text/plain') ?? '')` and notify.
- `cut` → `preventDefault()` and `stopPropagation()` only.

## Pitfalls

- **Event targets.** The core clipboard listeners are on the bridge textarea (`src/input/input.ts:82-84`). A **capture** listener on `host` runs first, which a bubble-phase listener would not. Never use `stopImmediatePropagation` on the textarea.
- **Prompt keys never reach the controller.** While the prompt is open, never forward keys to `controller.handleKey`. The document must not change.
- **Cmd shortcuts during a prompt** (`Mod+S`) must return `false`, so the app's shortcuts work.
- **No core value imports.** Do not import values from core modules. Only `import type` from `../editor`, `../types` and `../plugin/*`. This keeps the `./vim` bundle free of core and the core bundle unchanged.
- **Detach** must leave the editor exactly as if no vim had attached: no marks and no listeners.
- **No forbidden strings** (`vactr`, `/editor/`).

## Tests (`test/vim/editor-integration.test.ts`, jsdom)

Imitate `test/editor.test.ts` for jsdom `createEditor` setup (fake `frameHost`/`gl` patterns as used there). Dispatch `KeyboardEvent('keydown', …)` and `InputEvent('beforeinput', {inputType: 'insertText', data, cancelable: true})` on `host.querySelector('textarea')`.

| situation | expected |
|---|---|
| `i`, beforeinput `x`, `Esc`, `dd`, `u` | document text after each step; `state.mode` `normal` → `insert` → `normal`; `cursorShape` `block` → `bar` → `block` |
| `:s/a/b/` + Enter | document changed; `prompt === null` |
| `:foo` + Enter | `message` starts with `E492`; document unchanged |
| `:w` + Enter with an `ex` spy | spy called with `name: 'w'`, `bang: false` |
| `/pat` + Enter | cursor moves to the next match |
| `?pat` + Enter | cursor moves to the previous match |
| `n` | repeats the search |
| `/pat` + Esc | cursor, selection and document unchanged; `prompt === null` |
| `:` + Backspace | prompt cancelled |
| beforeinput insertText while prompt open | document unchanged |
| **DR-05:** document `abc`, `/`, then `paste` (`Event` plus a `clipboardData` stub `{getData: () => 'ZZ\nyy', setData}`) with no keydown | document `abc`; selection unchanged; `state.prompt.text === 'ZZ'`; `defaultPrevented`. Then Enter → `E486…`, and the document is still `abc` |
| **DR-05:** `vl` then `:` (text `'<,'>`), then a `cut` event | document, selection and prompt text unchanged. Then Esc → `prompt === null` |
| insert mode, `paste` `QQ` | document contains `QQ` at the cursor (core path, not prevented) |
| insert mode with a selection, `cut` | the selection is removed and `setData` is called |
| `detach()`, then `paste` | core path applies |
| `Meta+s` | `handleKey` returns `false` |
| typing before `attach` | inserts text as with no hook |
| `attach` twice | throws |
| normal mode | `marks('emaki-vim')` is non-empty and covers the head. Assert through the decoration store if it is reachable, otherwise via `editor.stats`/plugin behavior. Prefer a spy plugin host if simpler |

## Verification

Write each log to `tmp/vim-20261111/vim-p03-adapter/`.

| command | log | must show |
|---|---|---|
| `npx vitest run test/vim` | `vitest.log` | exit 0; the integration test and all p01 suites pass |
| `npx tsc --noEmit` | `tsc.log` | exit 0, or errors only in sibling files that are still in progress, which are recorded |
| `npx vitest run test/boundary.test.ts` | `boundary.log` | exit 0 |
| `node scripts/bundle-size.mjs --out tmp/vim-20261111/vim-p03-adapter/all.json` | `bundle.log` | `./vim` is listed in `entries` |
| `rg -n 'vactr\|/editor/' src/vim/index.ts src/vim/adapter.ts src/vim/cursor.ts src/vim/prompt.ts test/vim/editor-integration.test.ts` | `forbidden.log` | no matches |

## Done criteria

- The C2 API is exported.
- Every row of the test table passes.
- `git diff --name-only 283d6bc -- src ':!src/vim'` returns nothing (no core edits).
- The progress log records the exit codes.
