# emaki

A framework-independent canvas editor with virtualized text, incremental languages, decorations and inline widgets.

## Installation

Install `emaki` as `file:../emaki` or `github:tacogips/emaki#<sha>`. Its exports point to TypeScript source, so the consumer's bundler compiles it without a package build step. Install the exact peer versions `@codemirror/state@6.7.6` and `@codemirror/commands@6.11.1`.

Configure Vite with `resolve.dedupe: ['@codemirror/state', '@codemirror/commands']` and allow the package directory in `server.fs.allow` when using a local link. Configure Vitest with the same dedupe and `test.server.deps.inline: ['emaki']`. Set `preserveSymlinks: true` in TypeScript. These settings ensure one CodeMirror instance with local and Git installs.

## Quick start

```ts
import { createEditor } from 'emaki';
import { jsonLanguage } from 'emaki/json';

const editor = createEditor(document.getElementById('editor')!, {
  doc: '{"hello": true}', language: jsonLanguage,
});
// Later: editor.destroy();
```

Give the host a defined width and height. `createEditor` accepts `doc`, `language`, `plugins`, `theme` (palette and token colors), `font` (family, size, lineHeight, baseline), `readOnly`, `lineNumbers` (default true), CodeMirror `extensions`, and `modalKeys`. `sharedGl`, `scale` and `inputAnchor` are for editors on zoomable surfaces (see [emaki/board](#emakiboard)). `gl`, `frameHost`, and `createCanvas` allow test injection. The default font is 13px monospace, with 18px line height and 14px baseline.

The returned handle exposes `state`, `dispatch`, `undo`, `redo`, `setDoc`, `onUpdate`, `onScroll`, `scrollTop`, `scrollTo({top})` or `scrollTo({pos})`, `lineTop`, `lineAtHeight`, `addPlugin`, `focus`, `requestFrame`, `scale`, `setScale`, `notifyMoved`, `revision`, `stats`, `perf`, and `destroy`. Subscriptions and `addPlugin` return removers. `destroy` is idempotent.

## Document and history

`state` is the current CodeMirror `EditorState`; `dispatch` accepts a transaction spec. `undo` and `redo` use the editor's bounded history. `setDoc` replaces the document without adding that replacement to history. Read-only mode rejects user input and deletion while allowing selection and programmatic dispatch.

## Languages

A line-kind `LanguageProvider` supplies `startState`, `tokenizeLine`, and `sameState`; the engine's `IncrementalHighlighter` uses checkpoints and visible-first tokenization. A span-kind provider supplies `spans(state, from, to, limit)` and may receive changes, an invalidation callback and disposal. Tags map to theme token colors. `emaki/json` exports `jsonLanguage`; `emaki/engine` exports the highlighter and composition blocks.

### Built-in languages

The registry contains these 71 language IDs. Plain text and build-output consoles are not highlighted.

| id | aliases | extensions/filenames |
| --- | --- | --- |
| `plaintext` | `text`, `txt` | `.txt` |
| `json` | `jsonc` | `.json`, `.jsonc` |
| `c` | — | `.c`, `.h` |
| `cpp` | `c++` | `.cpp`, `.cc`, `.cxx`, `.hpp`, `.hh`, `.hxx`, `.ipp`, `.inl` |
| `csharp` | `c#`, `cs` | `.cs`, `.csx` |
| `objc` | `objective-c` | `.m` |
| `objcpp` | `objective-c++` | `.mm` |
| `d` | — | `.d`, `.di` |
| `go` | `golang` | `.go` |
| `rust` | `rs` | `.rs` |
| `zig` | — | `.zig` |
| `swift` | — | `.swift` |
| `pascal` | `delphi` | `.pas`, `.dpr` |
| `actionscript` | `as` | `.as` |
| `java` | — | `.java`, `.bsh` |
| `groovy` | `gradle` | `.groovy`, `.gvy`, `.gradle` |
| `scala` | — | `.scala`, `.sbt` |
| `kotlin` | `kt` | `.kt`, `.kts` |
| `protobuf` | `proto`, `protocol-buffers` | `.proto` |
| `graphql` | `gql` | `.graphql`, `.gql` |
| `dot` | `graphviz` | `.dot`, `.gv` |
| `properties` | `java-properties` | `.properties` |
| `ini` | — | `.ini`, `.cfg` |
| `toml` | — | `.toml`, `Cargo.lock` |
| `hcl` | `terraform`, `tf` | `.hcl`, `.tf`, `.tfvars` |
| `javascript` | `js`, `js-erb` | `.js`, `.mjs`, `.cjs`, `.htc`, `.js.erb` |
| `typescript` | `ts` | `.ts`, `.mts`, `.cts`, `.d.ts` |
| `tsx` | — | `.tsx` |
| `jsx` | — | `.jsx` |
| `css` | — | `.css` |
| `html` | `htm`, `xhtml` | `.html`, `.htm`, `.shtml`, `.xhtml` |
| `xml` | `nant`, `xsd`, `svg` | `.xml`, `.xsd`, `.xslt`, `.svg`, `.rss`, `.build` |
| `vue` | — | `.vue` |
| `svelte` | — | `.svelte` |
| `python` | `py` | `.py`, `.pyw`, `.pyi`, `SConstruct` |
| `ruby` | `rb`, `rails` | `.rb`, `.rake`, `.gemspec`, `.rxml`, `.builder`, `Gemfile`, `Rakefile` |
| `perl` | `pl` | `.pl`, `.pm`, `.pod`, `.t` |
| `lua` | — | `.lua` |
| `r` | — | `.r`, `.rprofile` |
| `tcl` | — | `.tcl` |
| `bash` | `sh`, `shell`, `zsh`, `ksh`, `shell-unix-generic` | `.sh`, `.bash`, `.zsh`, `.ksh`, `.bashrc`, `.zshrc`, `.profile`, `.bash_profile` |
| `fish` | — | `.fish` |
| `batch` | `bat`, `cmd` | `.bat`, `.cmd` |
| `applescript` | — | `.applescript` |
| `makefile` | `make` | `.mk`, `.mak`, `Makefile`, `makefile`, `GNUmakefile`, `CMakeLists.txt` |
| `dockerfile` | `docker` | `.dockerfile`, `Dockerfile` |
| `sql` | `sql-erb` | `.sql`, `.ddl`, `.dml`, `.sql.erb`, `.erbsql` |
| `regexp` | `regex` | `.re` |
| `haskell` | `hs`, `lhs` | `.hs`, `.lhs` |
| `ocaml` | `ml`, `ocamllex`, `ocamlyacc`, `camlp4` | `.ml`, `.mli`, `.mll`, `.mly` |
| `erlang` | `erl` | `.erl`, `.hrl`, `Emakefile` |
| `clojure` | `clj` | `.clj`, `.cljs`, `.cljc`, `.edn` |
| `lisp` | `elisp`, `common-lisp` | `.lisp`, `.cl`, `.el`, `.lsp` |
| `nix` | — | `.nix` |
| `matlab` | — | `.matlab` |
| `markdown` | `md`, `multimarkdown` | `.md`, `.markdown`, `.mdown`, `.mmd` |
| `restructuredtext` | `rst` | `.rst`, `.rest` |
| `textile` | — | `.textile` |
| `latex` | — | `.tex`, `.ltx` |
| `tex` | — | `.sty`, `.cls` |
| `bibtex` | `bib` | `.bib` |
| `rd` | — | `.rd` |
| `diff` | `patch` | `.diff`, `.patch` |
| `yaml` | `yml` | `.yaml`, `.yml` |
| `haml` | — | `.haml` |
| `php` | — | `.php`, `.php3`, `.php4`, `.php5`, `.phtml` |
| `asp` | — | `.asp`, `.asa` |
| `jsp` | — | `.jsp` |
| `erb` | `rhtml`, `html-erb` | `.erb`, `.rhtml`, `.html.erb` |
| `erlang-html` | `yaws` | `.yaws` |
| `tcl-html` | `adp` | `.adp` |

### Selecting a language

```ts
import { resolveLanguage } from 'emaki/languages';

const byFile = resolveLanguage({ filename: 'src/app.d.ts' }); // typescript
const byFence = resolveLanguage({ fenceInfo: ' rust ignore' }); // rust
```

Resolution is case-insensitive and tries fence info, name, filename, then extension, returning the first match or `undefined` when none matches. Filenames match exact names first, then the longest extension suffix. Extensions may include a leading dot.

### Lazy loading

```ts
import { loadLanguage } from 'emaki/languages';
const lang = await loadLanguage('rust');
// Or import a language directly:
import { rustLanguage } from 'emaki/languages/rust';
```

The registry uses dynamic imports so bundlers can split language modules into chunks. Importing `emaki` alone pulls in no languages. Static imports of embedded languages can be shared by language chunks.

### Embedded languages

```ts
const markdown = await loadLanguage('markdown', { embedded: ['ts', 'python'] });
const allMarkdown = await loadLanguage('markdown', { embedded: 'all' });
```

Markdown fences whose languages were not loaded render as strings. HTML embeds JavaScript and CSS in `<script>` and `<style>`; PHP, server templates, Vue and Svelte include their embedded languages statically. Svelte expressions do not support `}` inside an expression; Vue opening tags spanning multiple lines are not supported; and HTML state restarts after a server block.

### Theme tags

The 23 `standardTags` are `keyword`, `string`, `number`, `comment`, `operator`, `punctuation`, `type`, `function`, `variable`, `property`, `constant`, `tag`, `attribute`, `heading`, `emphasis`, `strong`, `link`, `regexp`, `escape`, `meta`, `inserted`, `deleted`, and `invalid`. `defaultTokenColors` supplies colors for these tags and JSON's existing `json-*` tags.

```ts
import { createEditor } from 'emaki';
import { defaultTokenColors, loadLanguage } from 'emaki/languages';

const language = await loadLanguage('rust');
createEditor(el, {
  language,
  theme: { tokens: { ...defaultTokenColors, keyword: [1, 0.5, 0, 1] } },
});
```

## emaki/vim

Vim editing is opt-in through the separate `emaki/vim` entry; importing the core alone does not import vim, and core bundle bytes are unchanged.

```ts
import { createEditor } from 'emaki';
import { vim } from 'emaki/vim';

const v = vim({
  ex: ({ name, args, bang, line }) => {
    // Handle application commands here; return true if handled.
    return false;
  },
  clipboard: { read: () => navigator.clipboard.readText(), write: text => { void navigator.clipboard.writeText(text); } },
});
const editor = createEditor(host, { modalKeys: v });
const detach = v.attach(editor, host);
const unsubscribe = v.onChange(state => console.log(state.mode, state.pending, state.prompt, state.message));
console.log(v.state, v.cursorShape); // cursorShape: 'bar', 'block', or 'underline'
// Before destroying the editor:
unsubscribe();
detach();
editor.destroy();
```

`state` exposes `mode`, `pending`, `prompt` (`kind` and `text`, or null), and `message`. `onChange` returns an unsubscribe function. The optional `ex` callback receives `{name, args, bang, line}` and returns true when handled, or `{ message, kind? }` to handle it and show a status message (`kind` is `'info'` by default or `'error'`); vim itself has no file semantics. The optional `clipboard` supplies `read` and `write` for the `+` and `*` registers.

The adapter supports normal, insert, replace, visual, visual-line, visual-block and operator-pending modes; motions, operators, text objects, registers, counts, dot repeat, undo/redo, search, marks, hop and hints. Built-in ex commands include `:s`, `:noh` and `:{n}`; `:`, `/` and `?` open editable prompts. The mark-based block cursor still shows emaki's bar caret at its left edge.

### Host extension points

Pass `actions`, `hooks`, and `render` to `vim()` to adapt the engine to your host. Actions are a registry of `(context: { id, mode, cursor, state }) => number | null | void` handlers. A number moves the cursor (clamped to a normal-mode position, extending the visual selection when applicable); `null` means no target and shows `no diagnostics` only for the diagnostic actions; `void` does nothing. Unregistered actions and aliases are no-ops. A handler exception from a key mapping is swallowed and pending input is reset; one from an ex alias propagates out of `submitPrompt`.

```ts
const v = vim({
  actions: { 'app.evaluate': ({ state, cursor }) => { evaluate(state, cursor); } },
  keymap: { version: 1, leader: ' ', maps: { n: [{ lhs: '<leader>e', action: 'app.evaluate' }] } },
});
```

The ordinary registry keys `emaki.evaluate`, `emaki.evaluateAll`, `emaki.hush`, `emaki.format`, `emaki.completion`, `emaki.diagnostic.next`, and `emaki.diagnostic.prev` are available. Ex aliases dispatch `:eval` to `emaki.evaluate`, `:evalall` and `:run` to `emaki.evaluateAll`, `:hush` to `emaki.hush`, and `:format` to `emaki.format`. Other host IDs must match `^[A-Za-z][A-Za-z0-9_-]*(\.[A-Za-z0-9_-]+)+$`, be at most 128 characters, and are allowed in `n`, `x`, and `i`; `hop.*` is reserved for the engine. Keymap validation does not check registration.

Each provided `hooks` member replaces its default and is read at construction or attach; close over host state for dynamic behavior. `hooks.isDocumentBoundary(userEvent)` marks transactions that load or replace a whole document; on such a transaction the engine returns to normal mode and drops its undo ledger, insert session, dot-repeat record and visual selection (the host's own history reset stays the host's job). `hooks.routeMetaKeys: true` sends Cmd/Meta-modified keys through the engine, so non-shortcut Meta chords are consumed in normal mode instead of reaching the default keymap; by default they are returned unhandled. `normalizeKey(input, extended?)` is exported for hosts that apply `cmdline` remaps in their own prompt input.

| Hook | Default |
|---|---|
| `announce(message, assertive)` | No-op. |
| `closePopupWithEscape()` | Returns `false`. |
| `platform` | Detects Apple platforms from `navigator`, otherwise `'other'`. |
| `matchesDefaultKeymap(input)` | Returns `false`. |
| `compositionActive()` | Returns `false`. |
| `isVisible(pos)` | Checks whether `host.coordsAtPos(pos)` is non-null. |
| `historyReduced()` | Returns `false`. |
| `scrollCaret()` | Scrolls to the selection head. |
| `scrollLines(lines)` | Scrolls by lines from the viewport's first line. |
| `typeText(text)` | Replaces the selection with an `input.type` update. |
| `defaultKey(key)` | Handles newline and indent, and grapheme-aware backspace/delete. |

`v.state` and `v.onChange` expose a `VimSnapshot`; the low-level controller exposes the same data through `snapshot` and `subscribe`.

| Snapshot fields | Meaning |
|---|---|
| `mode`, `label`, `pending` | Current mode, display label, and pending keys. |
| `recording`, `search` | Recording register and search text, or `null`. |
| `message`, `messageKind` | Message and its `info`/`error` kind, or `null`. |
| `prompt` | `{ kind, text }` or `null`. |
| `cursorShape` | `bar`, `block`, or `underline`. |
| `displayCursor`, `displayCursorEnd` | Display cursor range. |
| `hints` | Hint prefix, entries, and summary, or `null`. |
| `hop` | Hop labels and revision, or `null`. |

Subscriptions do not fire on registration. Changes are deduplicated over the full snapshot and coalesced to at most one delivery per public call; timer changes are delivered immediately. The snapshot uses `underline` in operator-pending mode, while `v.cursorShape` and its cursor marks use `block`.

`render: { search: false, hints: false, hop: false }` disables the respective default marks independently (each defaults to `true`). Render your own hints and hop UI from `snapshot.hints` and `snapshot.hop`; no renderer callbacks are needed.

For a custom surface, implement `VimHost` and drive the low-level controller:

```ts
import { createVimController, type VimHost } from 'emaki/vim';

// Supply state, dispatch, undo/redo, scrolling, viewport, coordinates and marks.
const host: VimHost = makeHost();
const controller = createVimController(host, { render: { search: false, hints: false, hop: false } });
const unsubscribe = controller.subscribe(snapshot => renderStatus(snapshot));
// For each external transaction, including selection changes:
controller.noteUpdate({ state, changes, docChanged, selectionSet, userEvent });
// Your prompt UI submits its edited text or cancels:
controller.submitPrompt(text); // alternatively: controller.cancelPrompt()
```

Forward the transaction's `userEvent`, including explicit `null`, to `noteUpdate` for repeat, macro, and undo classification. If the property is omitted, the legacy heuristic uses `'input.type'` for a document change while text input is allowed, otherwise `null`. A custom `typeText` or `defaultKey` that dispatches updates must forward their event classifications too. The low-level `snapshot.prompt.text` is initial prompt text (`''` or `'<,'>`); the host owns subsequent editing. With all renderers disabled, `marks` may be a no-op. The exported controller supplies a scheduler and detects platform by default.

Call `v.tapMode()` or `controller.tapMode()` from a mode-toggle control: it flushes pending input and toggles between insert and normal behavior. `v.tapMode()` does nothing before attach or while a prompt is open. Call `controller.blur()` when a custom surface loses focus; it clears hop and pending input and returns operator-pending to normal.

### Keymaps

A keymap is JSON with `version: 1`, optional `leader` and `timeoutlen`, mode arrays `maps.{n,i,x,v,o,c}`, and optional `hints` and `hop` settings. Each mapping has `lhs` and exactly one of `rhs` or `action`, with optional `remap` and `desc`. For example:

```json
{
  "version": 1,
  "leader": " ",
  "timeoutlen": 1000,
  "maps": {
    "i": [{ "lhs": "jj", "rhs": "<Esc>", "desc": "Leave insert mode" }],
    "n": [{ "lhs": "<leader>w", "rhs": ":w<CR>", "remap": false }]
  },
  "hints": { "enabled": true },
  "hop": { "enabled": true }
}
```

Pass JSON text or an object as `vim({ keymap })`, or choose `vim({ preset: 'default' })` or `vim({ preset: 'mise-darwin' })`; `KEYMAP_PRESETS` lists the bundled presets. An explicit keymap takes precedence over a preset. A mapped prefix resolves after `timeoutlen` milliseconds.

`v.setKeymap(textOrObjectOrNull)` replaces the keymap without remounting and returns `{applied, issues}`. A failed compile leaves the previous keymap in place; `null` resets to base bindings. `v.keymapIssues` contains the latest compile issues. `compileKeymap(text)` returns `{keymap, issues}` for validation; `KEYMAP_MAX_BYTES` limits the UTF-8 size.

### Keymap persistence

`KeymapStore` is an async interface with `load`, `save`, and `clear`. `new LocalKeymapStore({ key?, storage? })` uses localStorage by default, with key `emaki.vim.keymap`. It does not validate JSON: it enforces the byte limit and handles storage errors. `save` returns `{ok: false, reason: 'too-large' | 'unavailable'}` on failure, `load` returns `null` on failure, and its methods never reject. `vim()` never reads storage itself:

```ts
import { LocalKeymapStore, vim } from 'emaki/vim';
const store = new LocalKeymapStore();
const saved = await store.load();
const v = vim({ keymap: saved ?? undefined });
// After validating a user's JSON: await store.save(jsonText);
// To remove it: await store.clear();
```

## emaki/board

`emaki/board` is an infinite, pannable and zoomable board of notes, each of which is an emaki editor. An `editor` note is editable and a `viewer` note is read-only. It is a separate entry: importing the core alone does not import it.

```ts
import { createBoard } from 'emaki/board';

const board = createBoard(document.getElementById('board')!, {
  notes: [
    { id: 'main', title: 'main.ts', x: 0, y: 0, width: 460, height: 280, doc: 'export {};', editor: { language } },
    { kind: 'viewer', title: 'output', x: 520, y: 40, doc: 'read-only text' },
  ],
});
const note = board.addNote({ title: 'scratch', x: 80, y: 360 });
note.editor.dispatch({ changes: { from: 0, insert: 'hello' } });
board.fit();
// Later: board.destroy();
```

Give the host a defined size. Note positions and sizes are world pixels; `viewport` is `{ x, y, zoom }`, where `x` and `y` are the world coordinates at the board's top-left corner.

| Gesture | Action |
| --- | --- |
| Drag the background, or swipe with one finger | Pan. A touch swipe may start on a note; it keeps moving briefly after release. |
| Wheel or two-finger trackpad scroll | Pan. Over the focused note it scrolls that note instead. |
| Pinch, or Ctrl/Cmd+wheel | Zoom around the pointer. |
| Middle-button drag | Pan from anywhere, including over a note. |
| Drag a note's header | Move the note. |
| Drag a note's bottom-right corner | Resize the note. |
| Click or tap a note | Activate it, raise it and focus its editor. |
| Long-press in a note (touch) | Select text, as in a plain editor. |

`BoardOptions` accepts `notes`, `viewport`, `minZoom` (0.2), `maxZoom` (3), `grid` (dot spacing in world pixels, default 24, or `false`), `editor` (editor options applied to every note; the objects are shared, so give stateful ones such as a span language with `dispose` per note instead), `sharedGl`, `inertia` (default true) and `minNoteSize`. A note spec has `id`, `kind`, `title`, `x`, `y`, `width` (420), `height` (280), `doc` and per-note `editor` options (language, plugins, `modalKeys`, theme, and so on).

The handle exposes `element`, `notes`, `active`, `viewport`, `addNote`, `getNote`, `removeNote`, `setViewport`, `panBy(dx, dy)` in screen pixels, `zoomTo(zoom, clientPoint?)`, `fit({ padding?, ids?, maxZoom? })`, `toWorld`, `toClient`, `onChange`, `snapshot` and `destroy`. Each note exposes `id`, `kind`, `element`, `editor` (the full `EditorHandle`), `rect`, `title`, `setTitle`, `moveTo`, `resize`, `focus`, `bringToFront` and `remove`. A note handle does nothing once its note has been removed. `onChange` reports `viewport`, `add`, `remove`, `move`, `resize` and `active` events. `snapshot()` returns the viewport and every note's rectangle, title, kind and text as plain JSON; pass its `notes` and `viewport` back to `createBoard` to restore a board (languages and plugins are yours to reattach).

Browsers allow only about 16 live WebGL contexts per page, so the board renders all notes through one shared context by default. The notes also share one glyph atlas, so text that several notes show is rasterized once. Pass `sharedGl: false` to give each note its own context, or a `createSharedGl()` instance to share one context across several boards (you then dispose it yourself).

While the zoom is changing, notes are scaled by CSS; about 140ms after it settles, the visible notes re-rasterize their glyphs at the new zoom, six notes per frame starting with the active one, so text stays sharp. Notes that are off screen re-rasterize when they come into view.

The board styles itself with inline styles (no stylesheet, so it works under a strict CSP). Override the colors with CSS custom properties on the host: `--emaki-board-bg`, `--emaki-board-grid`, `--emaki-board-note-bg`, `--emaki-board-note-header`, `--emaki-board-note-border`, `--emaki-board-note-radius`, `--emaki-board-note-shadow`, `--emaki-board-accent`, `--emaki-board-viewer`, `--emaki-board-text`, `--emaki-board-muted` and `--emaki-board-font`. The elements carry `emaki-board`, `emaki-board-note`, `emaki-board-note-header`, `emaki-board-note-body` and related class names.

Not included: connectors between notes, multi-selection, minimap, and keyboard shortcuts for moving notes. A board mounts every note's editor, so memory grows with the number of notes.

### Editors on transformed surfaces

The board is built on three editor features that you can use directly when embedding editors in your own zoomable or transformed surface:

```ts
import { createEditor } from 'emaki';
import { createSharedGl } from 'emaki/board';

const shared = createSharedGl();
const editor = createEditor(host, { sharedGl: shared, scale: 1.5, inputAnchor: 'host' });
// During a zoom gesture: geometry only. When it settles: re-rasterize.
editor.setScale(zoom, { rasterize: false });
editor.setScale(zoom);
```

`scale` and `setScale` tell the editor the CSS scale its ancestors apply to the host (`transform: scale()`); pointer hit testing, reported coordinates and wheel distances follow it, and the viewport stays in unscaled layout pixels. Call `notifyMoved()` when a transform moves the host without a scroll or resize event, so `coordsAtPos` reports the new position. `inputAnchor: 'host'` positions the hidden input element inside the host instead of with fixed positioning, which is required when an ancestor has a transform (the IME candidate window follows this element). `sharedGl` renders through a shared context and glyph atlas: frames are handed to the editor's canvas as bitmaps without a copy where `OffscreenCanvas` supports it, and copied through a 2D canvas otherwise.


For rotation, perspective or other non-uniform transforms, provide `clientMapper` when creating an editor or call `setClientMapper` later. Its `toLocal` and `toClient` map between client points and unscaled host-local points and may return null. While mapped, coordinate scale is ignored and `setScale` changes only raster scale; `coordsAtPos` returns an axis-aligned bounding box for rotated content. Keep `inputAnchor: 'host'` for IME placement.

## emaki/space

`emaki/space` is a separate entry for editable text planes in a 3D scene. Give the host a defined size and keep the space root outside CSS transforms.

```ts
import { createSpace } from 'emaki/space';

const space = createSpace(document.getElementById('space')!);
space.addElement({ id: 'a', position: [0, 0, 0], doc: 'Hello' });
space.addElement({ id: 'b', position: [350, 0, 0], doc: 'World' });
space.setConnectors([{ from: { element: 'a' }, to: { element: 'b' } }]);
await space.flyTo({ element: 'b' });
const saved = space.snapshot();
// Later: space.destroy();
```

The orbit camera uses world coordinates and angles in degrees. It supports perspective and orthographic projection, with a target, distance, yaw, pitch, field of view and near/far planes. `SpaceOptions` accepts `camera`, `elements`, `connectors`, `minDistance`, `maxDistance`, `editor`, `sharedGl` and snapshot `version`. A supplied shared context remains host-owned; the default shares a context and atlas between editors. Text is re-rasterized after camera movement settles.

The `SpaceHandle` exposes `element`, `elements`, `active`, `camera`, `connectors`, `addElement`, `getElement`, `removeElement`, `setCamera`, `orbit`, `pan`, `dolly`, `flyTo`, `project`, `ray`, `pick`, `setConnectors`, `renderLayer`, `onFrame`, `requestFrame`, `focus`, `onChange`, `snapshot` and `destroy`. `flyTo` returns a promise indicating whether the flight completed. `project` maps a world point to client coordinates, `ray` constructs a world ray from a client point, and `pick` returns the top displayed element and its local and world hit coordinates; picking is bounded by the root.

A `SpaceElementSpec` has an optional `id`, required `position`, optional billboard or quaternion `orientation`, `width`, `height`, world `scale`, `hidden`, `readOnly`, `doc` and per-element `editor` options. The element handle exposes these geometry properties, its `element` and `editor`, plus `update`, `focus` and `remove`. Connectors have `from` and `to` anchors: an element ID with normalized `at` coordinates (default center), or a world `point`. Their `curve` is straight or cubic with two host-supplied tangents; `color` is RGBA and `width` is in pixels. Removing an element removes its connectors.

Use `renderLayer` to register a WebGL layer and call its returned disposer to remove it. Its draw context includes camera matrices, viewport dimensions, frame time and `contextGeneration`; recreate layer resources when the generation changes after context restoration. A layer may change the shared state covered by the WebGL-default reset, including capabilities, masks, functions, pixel-store settings and bindings. Use only texture units 0–3; do not change the default VAO attribute state, leave transform feedback or queries active, or delete or modify resources owned by the editor or overlay. State is reset after every layer, including a throwing layer, and in the pass's finally block. Elements act as opaque connector occluders. `onFrame` registers a callback and returns a disposer; return true to continue animation, or call `requestFrame` to redraw an idle layer.

Background primary drag orbits; Shift-primary or secondary background drag pans, as does middle drag anywhere. Wheel dollies except that a plain wheel over the active editor goes to that editor; Ctrl/Cmd+wheel always dollies. One touch on the background orbits and one on an element edits; two touches take over for pinch and pan. `focus` selects an editor or, with null, returns focus to the root. `onChange` reports camera, add, remove, update and active events. The space binds no keyboard shortcuts.

`snapshot` returns JSON-compatible camera, elements and connectors; pass the snapshot to `createSpace` to restore it. Languages and plugins must be reattached through editor options. Styling uses `--emaki-space-bg`, `--emaki-space-element-bg`, `--emaki-space-element-border`, `--emaki-space-element-radius`, `--emaki-space-accent` and `--emaki-space-text`; class names include `emaki-space`, `emaki-space-elements`, `emaki-space-element` and `emaki-space-element-body`.

Intersecting planes and cyclic overlaps use a deterministic stack rather than physically correct splitting. Rotated editor coordinate rectangles are bounding boxes; a hidden or culled active element loses focus. Elements partly outside the near/far range are culled as a whole. Element dragging, moving and resizing gestures are host responsibilities.

## emaki/rich

`emaki/rich` provides opt-in formatting primitives; define formats and editing commands in the host.

```ts
import { createEditor } from 'emaki';
import { richText } from 'emaki/rich';

const rich = richText({ wrap: true });
const editor = createEditor(host, { rich });
```

`defineInline(type, { style, inclusive? })`, `defineBlock(type, { layout?, marker? })` and `defineElement(type, spec)` register host resolvers and return disposers; duplicate active types throw. `InlineStyle` supports `fontFamily`, `fontSize` (1–400), `fontWeight` (1–1000, `normal` or `bold`), `fontStyle` (`normal` or `italic`), `color`, `highlight`, `underline`, `strike` and `baselineShift` (positive raises text). Colors are RGBA tuples; underline and strike accept an optional color. Inline formats are inclusive by default.

`BlockLayout` supports `text` (an `InlineStyle`), `align` (`left`, `center`, `right`, `justify`), `indent`, `spaceBefore`, `spaceAfter`, `lineSpacing` and `background`. Indent and spacing are 0–4000; line spacing is a multiplier clamped to at least 0.5. A `BlockMarker` has `text` and optional `style`; its resolver receives the line and state. An `ElementSpec` supplies `display` (`inline` or `block`), `measure(value, { maxWidth })`, `content(value)`, optional `interactive` and `label(value)`. Measurements require width > 0 and ≤ 4000, height > 0 and ≤ 10000, and ascent between 0 and height (default height). Interactive content applies to DOM; canvas content uses pointer listeners. Resolvers for styles, layout and measurement should be pure; call `rich.invalidate(from, to)` when external measurements change.

Use `rich.effects.inline`, `rich.effects.element` and `rich.effects.block` in transactions, or `rich.set`, `rich.setElement` and `rich.setBlock` to dispatch changes. Elements occupy U+FFFC placeholders in the document. Format data maps through edits and participates in undo/redo; later edits excluded from history win over historical restoration. `rich.toJSON(state)` serializes formats and `rich.load(json)` restores them and resets history. Unknown types round-trip until registered.

`wrap` defaults to `true` (viewport width); supply a positive pixel width for fixed wrapping or `false` for no wrapping. Content wider than the available width can overflow. Without the `rich` option, the existing plain path remains unchanged and does not create rich styling or variable text heights. An overlay canvas is created only when a render layer is registered. Paging, rich clipboard, tables, stored marks and the toolbar are host responsibilities; clipboard text remains plain.

## Decorations and precedence

Plugins set marks by owner with ranges and styles: color, background, font weight/style, underline, strike, opacity and glow. Animated marks support only quad-based styles (background, glow, underline, strike and labels), keeping text shaping unchanged. Line formats provide background, color, weight/style, opacity, a left bar and gutter marker/background. Both map through edits.

Within a category later entries win. Text color precedence is default, syntax, line, then mark; font weight/style is default, line, then mark. Line and mark opacity multiply. Background order is editor, line, static mark, selection, animated mark, glow. Overlay order is static underline/strike, composition, cursor, static labels, hop labels, touch handles, animated labels. Gutter order is background, line numbers, markers; the left bar sits at the text edge.

In rich mode, font precedence is base font, block text, inline formats in definition order, then plugin marks. Color precedence is default, syntax, block text, inline formats, plugin line formats, then marks. Backgrounds add block background before plugin line backgrounds and inline highlight before static marks; inline underline/strike precede the existing overlays. Opacity still multiplies.

## Plugins and widgets

A plugin has `name` and `attach(host)`, returning optional `docChanged`, `viewportChanged`, `frame`, and `destroy` hooks. Hooks run in registration order. A thrown hook is isolated and the plugin is removed with its owners and animated providers. The host supplies `state`, `marks`, `lineFormats`, `animatedMarks`, `widgets`, `requestFrame`, `setActive`, `coordsAtPos`, `lineTop`, `viewport`, `theme`, and `reportError`; it edits only through commands.

`command(id, handler)` registers a command; the handler receives a synchronous context with `state`, `dispatch` and `focus`. `runCommand(id, args?)` invokes it and returns a boolean; `keymap(bindings, precedence?)` binds keys to command IDs with `highest` or `default` precedence. `on` registers `pointerdown`, `dblclick`, `contextmenu`, `focus` or `blur` listeners. Pointer listeners receive a `PointerHit` with the event, position, side and optional `ElementHit`; its box is in viewport-local CSS pixels after scroll and scale conversion, and x/y are relative to the box. Returning true consumes a pointer event. Interactive DOM content receives native events.

`renderLayer({ draw, version? })` registers a 2D overlay; its draw info includes viewport, scroll and line geometry. The overlay is created lazily and a draw returning true requests animation. `lineHeight(line)` returns text height excluding block widgets. `EditorHandle` also exposes `runCommand` and `lineHeight`. Commands invoked during update, frame, render or resolver read-only phases are rejected and reported; command contexts expire when their handler returns.

Block widgets anchor above or below a line with a chosen height. End-of-line widgets have a width and do not change line height. Content is either DOM (`mount` returns cleanup) or canvas (`draw` returns whether animation should continue). A canvas widget may also supply `version()`; while it animates, it repaints only when that value changes (`Object.is`), so content that updates less often than the display does not repaint every frame. Anchors map through changes; deleted anchors and removed owners unmount. Widgets mount near the viewport and unmount farther away with hysteresis; canvas draws occur only while visible. Interactive widgets receive pointer events; other widgets let editor hit testing pass through. Caret movement skips block space.

## Composition and diff

`emaki/engine` exposes the core, layout, render, input, view, decoration, plugin and language building blocks for custom hosts. `emaki/rich` exports opt-in format and element primitives. `emaki/diff` exports reusable line and word diff and split-alignment functions. `emaki/languages` exports the registry and lazy loader; `emaki/languages/<id>` exports individual languages.

## Scripts and metrics

`npm run dev` serves the demo pages; `examples/board` is the note board and `examples/rich-text` demonstrates host-defined rich formats and plugins, and `examples/mind-map-3d` demonstrates a 3D mind map with all model, layout and commands in the example. `npm run check`, `npm test`, `npm run build`, `npm run perf`, and `npm run e2e` check types, tests, demos, performance and browser behavior respectively. After `npm run build`, `node scripts/e2e.mjs --browser chromium` also runs an optional mind-map smoke step (editing, IME anchor, no console or page errors). It needs `dist/mind-map-3d` and WebGL2, and its result is reported as `mindMap.status` (`passed`, `failed` or `unavailable`) in `result.json`. An unavailable step does not change the exit code, so read `mindMap.status` as well.

`perf.onPresent` reports frame start/end, work time, revision and whether visible highlighting is complete. `perf.onInput` reports the event `type` (`keydown` or `beforeinput`), event timestamp, capture-to-bubble work, and the revision before and after each event; a keydown and the beforeinput it produces share `revisionBefore`, so their work can be combined. First paint measures `setDoc` to the first complete visible frame. Scroll measures frame work p95; keystroke metrics record raw keydown-to-present and gate input plus frame work and next-frame presentation. Diff latency measures keydown to both sides presenting the revision. Scaling compares the 1k, 10k and 100k fixtures; rAF intervals are informational.

## Tauri standalone editor

`examples/tauri-editor` runs emaki in a native Tauri 2 window with lazy language detection.

Install dependencies at the repository root with `npm install` first. Install rustup stable and the [Tauri 2 system prerequisites](https://v2.tauri.app/start/prerequisites/). The Tauri CLI runs `cargo` from `PATH`, so put `~/.cargo/bin` ahead of any version-manager shim (for example `PATH="$HOME/.cargo/bin:$PATH"`).

```sh
cd examples/tauri-editor
npm install
npm run tauri dev
# To open a file on launch:
npm run tauri dev -- -- path/to/file
```

| Shortcut | Action |
| --- | --- |
| Cmd/Ctrl+N | New |
| Cmd/Ctrl+O | Open |
| Cmd/Ctrl+S | Save |
| Cmd/Ctrl+Shift+S | Save As |

The **vim** checkbox (`#vim`) persists its on/off state under `emaki-tauri-editor.vim`; `#vim-mode` displays the mode or active prompt. Toggling remounts the editor and loses undo history. Cmd/Ctrl+N, O and S (and Shift+S) work in every mode, including prompts.

| Vim command | Action |
| --- | --- |
| `:w` | Save |
| `:w path`, `:saveas path` | Save As, with the picker preselected to the basename |
| `:wq`, `:x` | Save and close once clean |
| `:q` | Close after the unsaved-changes guard |
| `:q!` | Close without the guard |
| `:e` | Guard, then open with the picker |
| `:e path` | Guard, then native “Open {path}?” confirmation, then open |

The **keymap…** button selects a JSON file in a native dialog, validates it, applies a valid keymap live and persists it under `emaki-tauri-editor.vim.keymap`. Issues appear in the status bar; an invalid file leaves the current keymap and saved value unchanged. **reset keymap** clears the saved keymap and restores base bindings. A picked keymap file is granted for reading and writing like any opened file.

From `examples/tauri-editor`, run `npm run check`, `npm run build`, and `npm run smoke` (browser smoke with mocked IPC). Run Rust tests with `cd src-tauri && ~/.cargo/bin/cargo test`; from the example directory, build the native binary with `npx tauri build --debug --no-bundle`.

Dialogs run in Rust. `read_text_file` and `write_text_file` accept only paths granted by a CLI argument or dialog. The app uses no fs plugin, minimal capabilities, and a strict CSP. Files must be UTF-8; line endings are saved as LF.

The analyzed dirty-on-launch cause is that any `docChanged` update previously marked the document dirty without comparing its content. The editor now compares against a clean baseline captured on load or save. The native event sequence was not observed (no GUI session), so the precise native trigger remains unconfirmed.

## Wails standalone editor

`examples/wails-editor` runs emaki in a native Wails v2 window with a Go backend and lazy language detection.

Install dependencies at the repository root with `npm install` first. Go is run through `mise x go@1.27.3`; macOS also needs Xcode Command Line Tools. Install the Wails CLI at the version pinned by the example and invoke it by its absolute path:

```sh
mise x go@1.27.3 -- go install github.com/wailsapp/wails/v2/cmd/wails@v2.17.1
GOBIN_DIR="$(mise x go@1.27.3 -- go env GOBIN)"; WAILS="${GOBIN_DIR:-$(mise x go@1.27.3 -- go env GOPATH)/bin}/wails"
cd examples/wails-editor
npm install
mise x go@1.27.3 -- "$WAILS" dev
# To open a file on launch:
mise x go@1.27.3 -- "$WAILS" dev -appargs path/to/file
```

Build the app with `mise x go@1.27.3 -- "$WAILS" build`; it produces `build/bin/emaki-wails-editor.app`. Alternatively, build without the CLI:

```sh
npm run build
CGO_ENABLED=1 CGO_LDFLAGS="-framework UniformTypeIdentifiers" mise x go@1.27.3 -- go build -tags desktop,production -ldflags "-w -s" -o build/bin/emaki-wails-editor .
```

Cmd/Ctrl+N, O, S and Shift+S perform New, Open, Save and Save As. The **vim** toggle persists under `emaki-wails-editor.vim`; the vim commands work as in the Tauri example. The **keymap…** button loads and validates a JSON keymap, applies and persists a valid one under `emaki-wails-editor.vim.keymap`, and reports issues in the status bar. An invalid keymap leaves the current and saved values unchanged; **reset keymap** restores base bindings and clears the saved value. The close guard asks before discarding unsaved changes.

From `examples/wails-editor`, run `npm run check`, `npm run build`, and `npm run smoke` (browser smoke with mocked Go bindings). Run backend checks with `mise x go@1.27.3 -- go vet ./...` and `mise x go@1.27.3 -- go test ./...`.

Dialogs run in Go. Reads and writes are limited to paths granted by a CLI argument, a dialog, or an `:e` confirmation; paths are used exactly as granted.

emaki core (`src/` and the root `package.json`) is a pure TypeScript/web library with no knowledge of Tauri, Wails, Rust or Go. Each native example owns its backend and a thin host adapter; `test/boundary.test.ts` enforces this boundary.

## emaki/term

A terminal emulator drawn by an emaki editor. The parser and the screen buffer are ports of Lean models in [`proofs/`](proofs/README.md), which prove among other things that no input can put the cursor or the scroll region outside the grid, that chunk boundaries do not matter, and that a session resumed from a checkpoint reaches the same state as one that never disconnected.

```ts
import { createTerminal, WebSocketBackend } from 'emaki/term';

const terminal = createTerminal(document.getElementById('terminal')!, {
  backend: new WebSocketBackend({ url }), // or any TerminalBackend
  sessionId: savedId,                     // reattach when the backend still has the session
  onTitle: title => { document.title = title; },
});
await terminal.ready;
```

Give the host a defined size; columns and rows follow it. Options: `backend`, `sessionId`, `scrollback` (default 5000), `font`, `theme` (`palette`, and `colors` to override entries of the 256-colour palette), `onTitle`, `onBell`, `onExit`, `onResize`, and `editor` for the editor options that concern embedding and tests. The handle exposes `terminal`, `editor`, `session`, `cols`, `rows`, `ready`, `focus`, `input`, `paste`, `fit`, `flush`, `detach` and `destroy`.

A `TerminalBackend` moves bytes: `attach`, `write`, `resize`, `ack`, `onData`, `onExit`, `detach`, `kill`, and optionally `checkpoint`. A backend with `checkpoint` keeps sessions alive without a view: it stores the snapshot the terminal hands it and replays the output produced since. `WebSocketBackend` speaks the binary protocol documented in `src/term/ws-backend.ts`; `MemoryBackend` is for tests and demos. `Terminal`, `TerminalSession`, `encodeSnapshot` and `loadSnapshot` work without a DOM.

Output is written into the document at most once per frame and only for rows that changed; scrolling moves existing lines. Supported: the xterm control set used by shells and full-screen programs (cursor movement, erase, insert and delete, scroll regions, the alternate buffer, 256 and direct colours, DEC line drawing, bracketed paste, synchronized output, status reports). Not supported: reflow on resize, mouse reporting, and a fixed two-cell advance for double-width glyphs. The design is in `design-docs/specs/design-terminal.md`.

## Wails terminal

`examples/wails-terminal` is a terminal in a native Wails v2 window. The Go backend runs a login shell on a pseudo-terminal and serves it on a loopback WebSocket guarded by a per-launch token. Sessions are persistent: closing the window hides it, the shell keeps running, and the terminal reattaches from its last checkpoint when the window returns. Set `EMAKI_TERM_EPHEMERAL=1` to end a session with its window.

Tooling is as for the Wails editor above. From `examples/wails-terminal`:

```sh
npm install
mise x go@1.27.3 -- "$WAILS" dev
# Or build without the CLI:
npm run build
CGO_ENABLED=1 CGO_LDFLAGS="-framework UniformTypeIdentifiers" mise x go@1.27.3 -- go build -tags desktop,production -ldflags "-w -s" -o build/bin/emaki-wails-terminal .
```

Checks: `npm run check`, `npm run build`, `npm run smoke` (browser smoke with mocked Go bindings), `mise x go@1.27.3 -- go vet ./...` and `mise x go@1.27.3 -- go test -race ./...`. `node scripts/e2e.mjs <binary>` drives a built backend headless (`<binary> -headless`) with the TypeScript terminal against a real shell, including detach and reattach. `EMAKI_TERM_SELFTEST=1 build/bin/emaki-wails-terminal` opens the window, types a command, hides and shows the window, prints what it observed and exits.

## Native GPUI kit (Rust)

The Rust workspace is a native Editor & Document View kit built directly on GPUI (`gpui-pre` 0.3.14). `crates/emaki-core` is the dependency-free engine (doc, history, heightmap, decor, highlight, diff, editor, vim, hop, lasso, format, rich, canvas, stream, protocol). Its pure logic is specified in Lean under `proofs/`. `crates/emaki-gpui` adapts the engine to GPUI as composable parts that other crates can use. They are re-exported from `emaki_gpui::kit`:

- `CodeEditorPart`: a code editor with highlighting, Vim and formatting. Each instance is independent.
  - The engine owns the Vim state. Turn Vim on or off at runtime with `set_vim_enabled(enabled, cx)` or `update_engine(|e| e.set_vim_enabled(..), cx)`. Key routing follows the engine, not the construction-time `config.vim`. Normal-mode keys never reach text input or the IME.
  - With Vim enabled, Escape and Ctrl-[ return to Normal from every mode. During IME composition, the first Escape goes to the IME.
  - `vim_snapshot()` returns `Some(VimSnapshot)` while Vim is enabled. `CodeEditorEvent::VimStateChanged` fires when the enabled flag or the snapshot changes.
- `vim_status_bar(&VimSnapshot, VimStatusTheme) -> Div`: a stateless, single-line Vim status bar that the host composes, for example under a `CodeEditorPart`. It shows a mode badge (`-- NORMAL --`, `-- INSERT --`, `-- VISUAL --`, `-- V-LINE --`, `-- REPLACE --`, `-- OP-PENDING --`) or the active `:`/`/`/`?` prompt, plus the message and any pending keys (for example `2g`). `vim_status_line` returns the same text as a `VimStatusLine`.
- `DocumentViewPart`: a read-only view of a plain or rich document (`DocumentSource`).
- `RichEditorPart`: rich text with anchored image, video and canvas blocks, justified rows and mixed font sizes.
- `DrawCanvasPart`: a drawing canvas.
- `DiagramCanvasPart`: an editable data-driven diagram canvas with shape libraries and command-based editing.
- `LassoOverlay`: wraps any `LassoSurface` and emits the text it selects.
- `StreamComposer`: a streaming transcript with a composer that emits `Submitted { id, text }`.
- `FfmpegFrameSource` / `VideoFrameSource`: video frames for media blocks.
- `CarouselStripView`: a horizontal carousel strip (Niri-style) that hosts different kinds of panes side by side (`StripPaneEntry`, `PaneKind`). It virtualizes panes by visibility tier, moves its camera with a spring, and supports pane stacks, gestures, an Overview mode and default key bindings (`bind_default_keys`). Its state changes go through the pure `emaki_core::strip` reducer (`StripCommand`).
  - Drag-pan continuously follows the pointer 1:1: dragging left reveals columns to the right. It is always natural regardless of OS settings, glides with momentum and rests freely by default; there is no one-column step action. In Overview it pans the Overview camera.
  - `StripConfig::pan_triggers` defaults to Right drag and Alt+Left drag. Each trigger matches a Left, Right or Middle button and its exact alt, shift, control and platform modifiers; an empty list disables drag-pan.
  - `pan_threshold` defaults to `4.0` logical px; `pan_release` defaults to `Free`, with `SnapToColumn` opt-in for drag-pan only. The wheel `snap` setting is unchanged.
  - `wheel_direction` defaults to `System`, which uses OS-provided wheel and trackpad deltas (on macOS these already honor natural scrolling); `Inverted` reverses them.
  - Trigger presses are claimed; a below-threshold click is replayed to the pane as down and up on release, unless the strip moved, animated, changed mode or layout, or the pane under the pointer changed. Plain Left is not a default trigger. If configured as one, plain-Left drags over pane content become pans; headers and dividers keep their behavior.
- `PdfEmbedRenderer` / `markdown_document`: render `PdfPageEmbed` / `PdfBookEmbed` blocks inside `DocumentViewPart` and `RichEditorPart`. Page specifiers are validated, and an invalid or unavailable source shows a fallback.

### Djot and typesetting (emaki-markup)

`emaki_markup::parse(Format::Djot, source)` returns styled runs, zero-based source lines, unresolved image references and PNG blocks. Djot display math, fenced blocks and divs labelled `typst`, `typst-math`, `latex` and `latex-math` use the same typesetter as `Format::Typst` and `Format::Latex`. A text view can supply its own inline formula formatter via `parse_with_inline_math`. Call these on a background worker for interactive use.

Previews use Typst with bundled fonts and a fixed Japanese system font on macOS. The renderer accepts declarative layout, shapes, text and math. MiTeX translates common LaTeX body and formula syntax. TeX packages, user macros, dynamic Typst programs, imports and file reads are unsupported. Unrenderable inputs fall back to source. Each compilation accepts at most 64 KiB and 32 pages with a combined limit of 16 million pixels. Djot previews typeset up to 64 fragments. Image resolution for ordinary Djot images belongs to the host.

### Data-driven diagram shapes (emaki-diagram-core)

`DiagramCanvasPart` uses external `.shapes.jsonl` libraries based on the DrawingML custom-geometry model. The bundled MIT-licensed `crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl` uses the same format; the demo watches that file for changes when run from the repository root and otherwise uses the bundled library. Diagrams use emaki's deterministic JSONL scene notation; SVG is an optional export.

`DiagramSession::execute` accepts typed commands and `execute_json` accepts their JSON form. A host can map each MCP tool name and its arguments to the corresponding `cmd` and JSON fields, then return the result or structured error as its tool response:

```rust,ignore
// Host-owned MCP handler; request contains the tool name as `cmd`.
let response = session.execute_json(&request_json)?;
```

Emaki does not implement an MCP server. See `design-docs/specs/design-diagram-shapes.md` for the format, command contract, and proof boundaries. The Lean differential oracle covers 18 families, including `diagram_formula`, `diagram_camera`, `diagram_port`, and `diagram_reducer`.

### PDF and scanned page images

These crates sit beside the kit:

- `emaki-page-core`: a dependency-free page model with normalized coordinates (`NormRect`), text and image layers, lasso and sentence selection, text search and embed specifiers (`PdfEmbedSpec`).
- `emaki-page-images`: scanned page images (`ImagePageSource`) with a versioned OCR sidecar (version 1).
- `emaki-pdf-hayro`: a PDF backend on `hayro` 0.9 (`HayroPdfSource`). It renders a thumbnail tier and a HiDPI level-of-detail tier, can cancel rendering, and extracts glyph and image boxes.
- `emaki-pdf-gpui`: GPUI views `PageCatalogView` (a page grid) and `PageReaderView` (a single-page reader with selection overlay), the embeds `PdfPageEmbed` and `PdfBookEmbed`, and `PageBitmapCache`, a bounded LRU image cache that releases GPU images when it evicts them.

The kit does not depend on `gpui-component`. Third-party references are listed in `THIRD_PARTY_NOTICES.md`. Video playback runs the `ffmpeg` binary at runtime; if `ffmpeg` is missing, video blocks show as unavailable. The WASM/web bridge is deferred.

Run every Rust command through mise (see `AGENTS.md`):

```sh
mise run run            # demo: a carousel strip with a code editor, document view, rich editor with lasso, PDF reader and catalog, canvas, diagram, stream composer
mise run run --focus Diagram     # start on a pane by title; also [FILE], --video PATH, --images DIR (see --help)
mise run run --vim      # enable Vim in the code editor at runtime and show the Vim status bar under it
mise run verify         # fmt-check, workspace clippy -D warnings, all nextest tests
mise run formal:verify  # Lean proofs (V1)
EMAKI_REQUIRE_ORACLE=1 mise run test-verbose  # Lean differential oracle, 18 families including diagram, strip and pageview (V3)
mise run build          # link the demo binary (V4)
```

If the demo's sample PDF cannot be opened, the demo leaves out the PDF reader and catalog panes and does not report an error.

The designs are in `design-docs/specs/design-gpui-port.md`, `design-docs/specs/design-pdf-viewer.md` and `design-docs/specs/design-carousel-strip.md`. The plans are in `impl-plans/active/gpui-port-00-overview.md`, `impl-plans/active/pdf-viewer-00-overview.md` and `impl-plans/active/carousel-strip-00-overview.md`.

## License

MIT.
