# space-p08-example: `examples/mind-map-3d`, built only on public APIs

- **Wave:** 4
- **dependsOn:** `space-p06-space-core`
- **Design:** §13, §3 ("left to the host"), §14 (`test/examples/mind-map-3d.test.ts`), user-QA #1–#7 defaults
- **writePaths:**
  - `examples/mind-map-3d`
  - `examples/index.html`
  - `vite.config.ts`
  - `test/examples/mind-map-3d.test.ts`
  - `impl-plans/progress/space-p08-example.md`
  - `tmp/space-3d-20261125/space-p08-example` (artifact root)
- **sharedPaths:** none

## Intent and context

Prove that a host can build an interactive 3D mind map on emaki with no mind-map code in `src/`. Everything mind-map-specific lives here: the tree model, layout, styling, commands and shortcuts, and the save format.

The example uses `createSpace` elements (billboards), cubic connectors, `hidden` for collapse, `onFrame` position tweens, a ground-grid `renderLayer`, `flyTo({ element })`, `snapshot().camera`, and per-node editor plugins for commands and key bindings (`PluginHost.command`/`keymap`, already public).

Imitate:

- `examples/board/main.ts`: import style `../../src/<entry>/index`, toolbar wiring, localStorage-free save/load via JSON
- `examples/rich-text/commands.ts`: a plugin registering commands and a keymap
- `test/examples/rich-text.test.ts`: an example test importing example modules

## Non-goals

- No edits to `src/**`. If a needed public API is missing, record it as a blocker in the progress log; do not work around it with private imports.
- No new dependencies and no build-config changes beyond adding the input.

## File-level changes

### `examples/mind-map-3d/model.ts` (pure, no DOM)

- **Types.** `MindNode { id: string; text: string; parent: string | null; children: string[]; collapsed: boolean }` and `class MindMap` (or factory functions) holding `nodes: Map`, `rootId` and an id counter.
- **`addChild(id): string`** appends a child and returns its id.
- **`addSibling(id): string`** inserts after `id` under the same parent. On the root it adds a child instead.
- **`remove(id): string | null`** removes the subtree and returns the node to focus next: the previous sibling, else the next sibling, else the parent. On the root it returns null and does nothing.
- **Other operations:** `toggleCollapse(id)`, `setText(id, text)`, `visible(): MindNode[]` (excludes descendants of collapsed nodes).
- **Serialization.**
  - `toJSON(camera)` returns `{ version: 1, rootId, nodes: [...], camera }`.
  - `fromJSON(json)` validates the version, exactly one root, parent/child consistency, unique ids and string text. On failure it throws `Error` with a message.

### `examples/mind-map-3d/layout.ts` (pure, deterministic)

- **`layout(map, { levelGap = 320, radius = 140 }): Map<id, [x, y, z]>`** for visible nodes:
  - the root at the origin
  - a child of a node at depth `d` gets `x = (d + 1)·levelGap`
  - children are spread on a circle around the parent's (y, z), with angle shares weighted by visible leaf count and radius growing with depth
- **`linkTangents(p0, p1)`** returns `[[Δx/2, 0, 0], [Δx/2, 0, 0]]`.

### `examples/mind-map-3d/scene.ts`

**`createMindMapScene(host, map, options?)`** binds the model to `createSpace`.

- **Elements.** One billboard element per node, id = node id. Width is the measured text width plus 24, clamped to 80..360 (use a canvas 2D `measureText` with the editor font, or a fixed 8px per character fallback when no context exists). Height is 36. Editor options: `lineNumbers: false`.
- **Collapse.** Collapsed descendants are `update({ hidden: true })`; their editors are not destroyed.
- **Connectors.** `setConnectors` from each visible parent's `at [1, 0.5]` to the child's `at [0, 0.5]`, with cubic `linkTangents` and colors by depth.
- **Single-line text.** Pass an `extensions` transaction filter that replaces `\n` in inserted text with spaces. Use `EditorState.transactionFilter` from `@codemirror/state`. The example may import `@codemirror/state`, which is a peer dependency, not emaki internals.
- **Text changes.** `editor.onUpdate(docChanged)` → `map.setText` plus a width `update`.
- **Plugin per node.** Each node gets a plugin registering commands and keymap entries at `'highest'` precedence:

  | Key | Action |
  | --- | --- |
  | `Tab` | add child |
  | `Enter` | add sibling |
  | `Mod-Backspace` | delete |
  | `Mod-.` | toggle collapse |
  | `Alt-Enter` | `flyTo({ element: id })` |
  | `Alt-ArrowLeft` | go to parent |
  | `Alt-ArrowRight` | go to first visible child |
  | `Alt-ArrowUp` / `Alt-ArrowDown` | go to previous / next sibling |

  After add, delete or navigation, call `space.focus(target)`.
- **Relayout.** After each structural change, compute the new layout and tween element positions over 250ms with `space.onFrame`. The hook returns true until the tween is done.
- **Ground grid.** One `renderLayer` draws a grid of lines on the plane y = −240, using `ctx.gl` and `ctx.viewProjection`. It compiles its program lazily, rebuilds when `contextGeneration` changes, and leaves state as allowed by §9.4.
- **Return value.** `{ space, map, focusNode(id), save(): string, load(json: string): void, destroy() }`.
  - `load` destroys the current space and builds a new one from `fromJSON`, applying the saved camera through `createSpace({ camera })`.

### `examples/mind-map-3d/main.ts` and `index.html`

- **Page.** A full-page `#scene`, a toolbar (Add child, Add sibling, Delete, Collapse, Focus, Save, Load, Reset view) and hint text listing the shortcuts and gestures. The page uses `../shared/demo.css` and follows the head and toolbar markup of `examples/board/index.html`.
- **Seed map.** A small seed map: root plus 3 children, 2 of them with 2 children each.
- **Save and Load.** Save downloads `mind-map.json` via a Blob URL. Load uses a hidden `<input type=file>`.
- **Test hook.** Expose `window.__emakiMindMap = { scene, nodeClientCenter(id) }`. `nodeClientCenter` uses `space.project(element centre)`.

### `examples/index.html` and `vite.config.ts`

- **`examples/index.html`:** add `<a href="./mind-map-3d/">3D mind map</a>` to the nav after Board. Change nothing else.
- **`vite.config.ts`:** add `new URL('./examples/mind-map-3d/index.html', import.meta.url).pathname` to `inputs`.

## Pitfalls

- **Public entries only.** Import only from `../../src/index`, `../../src/space/index` and, optionally, `../../src/language/registry`. Never import `src/space/space.ts`, `math.ts` or other internals. The test enforces this.
- **Root node.** `Enter` on the root must add a child, not a sibling. Delete on the root does nothing.
- **Key conflicts.** Shortcut handlers must return true so the editor does not also insert a tab or newline.
- **Collapse uses `hidden`.** Do not remove and re-add elements on collapse; that loses undo history.
- **Boundary strings.** Keep the boundary forbidden strings out of file names and contents.

## Test cases (`test/examples/mind-map-3d.test.ts`)

### Model and layout (pure)

- `addChild(root)` ×3, then `addSibling(child1)` → the new node is placed after `child1` under the root.
- `addSibling(root)` → it adds a child of the root.
- `remove(child2)` returns the previous sibling. Removing a subtree deletes all descendants. `remove(root)` → null with no change.
- `toggleCollapse` hides descendants in `visible()`.
- `toJSON` → `JSON.stringify` → `fromJSON` round-trips deep-equal. `fromJSON` with two roots, a dangling parent, or `version: 2` → throws.
- `layout` is deterministic (two calls are deep-equal). Siblings get distinct positions with pairwise distance > 40. The child's x equals the parent's x + 320.

### Scene in jsdom

Use the `test/space/space.test.ts` setup pattern: recording GL, manual frame host, stubbed rects.

- One `.emaki-space-element` per visible node, and one connector per visible parent–child link (`space.connectors.length`).
- Collapsing a node hides its descendants' elements (`data` or `visibility`) and removes their connectors from the set; expanding restores them.
- Focus a node editor and dispatch `keydown` Tab on its textarea → a child is added and focused (`space.active.id` is the new id).
- Enter → a sibling is added. `Mod-Backspace` → the node is removed and the previous sibling is focused. `Mod-.` → collapse toggles.
- `Alt-Enter` → `flyTo` is called. Step frames → `space.camera.target` equals the node position.
- Typing a newline via `beforeinput insertLineBreak` → the text stays single-line.
- `save()` → `load()` restores the same visible node ids, texts and camera.

### Public-API boundary

- Read every file in `examples/mind-map-3d/` with `node:fs`. Every relative import resolves to one of `src/index.ts`, `src/space/index.ts` or `src/language/registry.ts`; bare imports are limited to `@codemirror/state`.
- Run the same check for `test/examples/mind-map-3d.test.ts`, also allowing `vitest`, `test/support/*` and the example's own modules.

## Verification

Write logs to `tmp/space-3d-20261125/space-p08-example/`.

- `npx vitest run test/examples/mind-map-3d.test.ts > example.log 2>&1` → exit 0.
- `npx vitest run test/examples > examples-all.log 2>&1` → exit 0. Existing example tests are unchanged.
- `grep -n "mind-map-3d" vite.config.ts examples/index.html > wiring.log 2>&1` → exit 0, with one match in each file.
- Do **not** run `npm run build` as a per-plan gate. Sibling plans p07 and p10 are editing in the same wave. Build output (`npm run build` plus `test -f dist/mind-map-3d/index.html`) is verified in serial reconciliation, steps 1 and 3 of `impl-plans/completed/space-00-overview.md`.
- `npx tsc --noEmit > tsc.log 2>&1` → exit 0.
- `npx vitest run test/boundary.test.ts > boundary.log 2>&1` → exit 0.

## Done criteria

- [ ] Every §13 feature is present and covered by a test: tree, 3D layout, cubic links, editable text, add child, add sibling, delete, collapse, shortcuts, orbit (built in) and focus, save/load JSON.
- [ ] The page is linked from `examples/index.html` and listed in the `vite.config.ts` inputs. The grep check passes. The vite build that emits `dist/mind-map-3d/index.html` is verified at serial reconciliation.
- [ ] No `src/` diff from this plan.
- [ ] The progress log records hashes and exit codes.
