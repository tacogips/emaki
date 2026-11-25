# richtext-p10-example: examples/rich-text proof and its automated test

- **Wave:** 5
- **dependsOn:** `richtext-p09-editor-wiring`
- **Design:** §3 (what the host does), §11 (example and `test/examples/rich-text.test.ts`), §12 R11, AC7
- **writePaths:**
  - `examples/rich-text`
  - `examples/index.html`
  - `vite.config.ts`
  - `test/examples/rich-text.test.ts`
  - `impl-plans/progress/richtext-p10-example.md`
  - `tmp/rich-text-20261125/richtext-p10-example` (artifact root)
- **sharedPaths:** none

## Intent and context

Prove that the primitives are enough: a minimal canvas-editor-like editor whose format, element, command and plugin code lives entirely outside `src/`, and which uses only public exports. Import from `../../src/index` and `../../src/rich/index`, as `examples/plugin-showcase/format-plugin.ts` imports `../../src/index`.

## Non-goals

- No `src/` edits.
- No table element (user-QA #3 default: a separator is used instead).
- No paging, clipboard or toolbar framework.

## File-level changes

### `examples/rich-text/formats.ts`

- `registerFormats(rt)` defines:
  - inline: `bold` (`fontWeight: 700`), `italic`, `underline`, `color` (value is an RGBA array), `size` (value is px)
  - block: `heading` (values 1–3 → `text.fontSize` 28/22/18, weight 700, `spaceBefore` 8), `align` (`'left' | 'center' | 'right' | 'justify'`), `list` (`{ kind: 'bullet' | 'ordered' }`, with `indent: 24`)
- The list `marker` is `•`, or `${n}.` where `n` counts the consecutive ordered-list lines above, using `ctx.state` and `rt.blockAt`.
- It returns a disposer.

### `examples/rich-text/elements.ts`

- `image`: inline. `measure` returns the value's `width`/`height`, clamped to `maxWidth`. DOM content mounts an `<img>` with `src` from the value.
- `separator`: block. `measure` returns `{ width: maxWidth, height: 12 }`. Canvas content draws a 1px line.

### `examples/rich-text/commands.ts`

`commandsPlugin(rt): EmakiPlugin` registers:

- `format.toggle` (`args: type`): toggles an inline type over the selection, removing it when `inlineAt` shows it active at `from`
- `block.set` (`args: { type, value }`): sets the block type on the selection's lines, with `null` removing it
- `insert.image` and `insert.separator`: dispatch a U+FFFC insertion plus `effects.element` in one transaction
- key bindings `Mod-b`/`Mod-i`/`Mod-u` → `format.toggle`
- a watermark `renderLayer` drawing faint text

### `examples/rich-text/main.ts`

- `createEditor(host, { rich, plugins: [commandsPlugin(rich)], lineNumbers: false })` with `rich = richText()`.
- Register the formats and elements, and seed a demo document through `setDoc` plus `rich.load(json)`.
- A tiny button bar calls `editor.runCommand`, with active states from `editor.onUpdate` and `rich.inlineAt`.

### `examples/rich-text/index.html`

Follow `examples/plugin-showcase/index.html`: the shared `demo.css`, an `#editor` host and a module script `./main.ts`.

### `examples/index.html`

Add `<a href="./rich-text/">Rich text</a>` to the nav.

### `vite.config.ts`

Add `examples/rich-text/index.html` to `inputs`.

## Pitfalls

- No code in `src/`. Everything goes through `richText`, `createEditor` and plugin APIs.
- The boundary test scans `.ts` and `.html`. Avoid the forbidden strings, and import only `../../src/...` relative paths.
- Exported helpers (`registerFormats`, `registerElements`, `commandsPlugin`) must be importable by the test without touching the DOM at import time.

## Test cases (`test/examples/rich-text.test.ts`)

Use the `setup()` harness of `test/examples/showcase-plugins.test.ts`, importing the example's helper modules directly.

- **Inline formats.**
  - `format.toggle 'bold'` over a word → the shaped runs in that range have a font containing `700`.
  - `italic` gives `italic`.
  - `size 32` → the run `box` is twice the base.
  - `color` → the run style color.
  - `underline` → an overlay quad exists.
- **Heading.** `block.set heading 1` → `editor.lineHeight(n) > base`.
- **Alignment.** `align center` → the row `x > 0` for a short line.
- **List.** Ordered lines get the markers `1.` and `2.` (`render` input `markers`), and bullet lines get `•`.
- **Image.** `insert.image` → an `.emaki-widget img` is mounted, and the caret moves past the element atomically (ArrowRight steps over it in one press).
- **Separator.** `insert.separator` → its own row: the next text sits on a different row top.
- **Key binding.** `Mod-b` runs the host command.
- **Undo** restores the formats.
- **Round trip.** `rich.toJSON` → `setDoc` + `load` reproduces an equal `toJSON`.

## Verification

- `npx vitest run test/examples` → exit 0. The existing example tests stay unmodified.
- `npm run build` → exit 0, and the output contains `rich-text/index.html`.
- `npx vitest run test/boundary.test.ts` → exit 0.
- `npx tsc --noEmit` → exit 0.

## Done criteria

- All cases pass and the build succeeds.
- No `src/` diff from this plan.
- Hashes and exit codes are logged.
