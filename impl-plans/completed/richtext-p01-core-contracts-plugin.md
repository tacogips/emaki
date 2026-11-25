# richtext-p01-core-contracts-plugin: core types and the plugin host additions

- **Wave:** 1
- **dependsOn:** none
- **Design:** §4 R3 (seam types), §9.1–§9.5 (commands, key bindings, events, render layers, `lineHeight`), §12 R8 and R16
- **writePaths:**
  - `src/types.ts`
  - `src/plugin/runtime.ts`
  - `test/plugin/commands.test.ts`
  - `impl-plans/progress/richtext-p01-core-contracts-plugin.md`
  - `tmp/rich-text-20261125/richtext-p01-core-contracts-plugin` (artifact root)
- **sharedPaths:** none

## Intent and context

This plan pins every core type that other plans compile against (overview C1), and implements the general-purpose plugin host additions inside `PluginRuntime` (overview C2):

- commands, with the read-only phase guard
- key bindings
- event-listener registration and emission
- render-layer registration and drawing
- `lineHeight`

Editor wiring (DOM listeners, overlay canvas, keymap installation into `EditorCore`) is p07 and p09. This plan only adds runtime methods and optional options. It is testable with `PluginRuntime` alone, the same way `test/plugin/runtime.test.ts:setup` constructs it.

## Non-goals

- No edits to `src/editor.ts`, the view, input or render code.
- No overlay canvas.
- No rich-text logic.
- Do not change existing `PluginHost` members or the behavior of `docChanged`, `viewportChanged` or `frame`.

## File-level changes

### `src/types.ts`

- Add every type of overview C1 verbatim.
- Add the six new required members to `PluginHost`.
- Import `Extension`, `Text`, `Transaction` and `TransactionSpec` as types from `@codemirror/state`.
- Keep every existing export unchanged.

### `src/plugin/runtime.ts`

Follow the existing per-plugin closure pattern in `PluginRuntime.add` (`owner()`, `animated`, `entry.remove`).

- **Commands.**
  - The runtime holds a `Map<string, { owner: Entry; run: CommandHandler }>`.
  - `host.command(id, run)` validates that `id` is a non-empty string of at most 128 characters, otherwise it throws `RangeError`. An id already active (from any plugin) also throws `RangeError`. It returns a disposer, and the plugin's `entry.remove` disposes it.
- **`runCommand(id, args)`, on both the runtime and `host.runCommand`:**
  1. Unknown id → `false`.
  2. If `readOnlyDepth > 0` or `options.isDispatching?.()` → report `Error('Command rejected during a read-only phase: <id>')` through `options.onError?.(<calling plugin name, or 'host'>, error)`. Do not run the handler, return `false`, and do not remove any plugin.
  3. Otherwise create a `CommandContext`:
     - `state` is a getter on `getState()`
     - `dispatch` throws `Error('Command context expired')` once the handler has returned. While active, it calls `options.dispatch` and throws `Error('Commands cannot dispatch without an editor')` if that is absent.
     - `focus` calls `options.focus?.()`
  4. Call the handler inside `try`. A throw reports the error, removes the owning plugin through `entry.remove`, and returns `false`. Otherwise return `Boolean(result)`.
  5. Expire the context in `finally`.
- **Key bindings.** `host.keymap(bindings, precedence = 'default')` maps each binding to `{ key, run: () => this.runCommand(command, args) }` and calls `options.addKeymap?.(mapped, precedence)`. With no `addKeymap`, it is a no-op disposer. The disposer goes into the plugin's cleanup.
- **Events.**
  - `host.on(type, listener)` keeps per-type arrays in registration order.
  - `emit(type, event)` iterates over a copy. Each listener runs in `try`; a throw reports the error and removes that plugin. Stop at the first listener returning `true`, and return `true`.
  - `hasListeners(type)` reports whether the array is non-empty.
- **Render layers.**
  - `host.renderLayer(spec)` appends to an ordered list and increments `layerRevision` on add and remove.
  - `drawLayers(ctx, info)` runs inside `readOnly` and calls each `draw` in `try`. A throw reports the error and removes that plugin. It returns `true` if any draw returned `true`.
  - `layerVersions()` returns `spec.version?.()` per layer, also under `readOnly` with the same isolation.
  - `layerCount` is the list length.
- **`host.lineHeight(line)`** returns `options.lineHeight?.(line) ?? 0`.
- **Read-only guard.**
  - A private `readOnlyDepth` counter. `readOnly(fn)` increments it in `try` and decrements it in `finally`.
  - Wrap these calls: `docChanged`, `viewportChanged`, `frame`, the `destroy` hook call in `entry.remove`, and the animated-mark provider wrapper inside `host.animatedMarks`.
  - Do not wrap `attach` (plugins may register commands there) or event listeners.

## Pitfalls

- **Expire the context on all paths.** The context must expire even when the handler throws.
- **Use `onError`, not `reportError`.** A rejection uses the runtime `onError` option, not the per-plugin `report` closure: `report` reports only once per plugin, and a rejection must not remove anyone.
- **Removing during emit.** A plugin removed while `emit` is running must not break iteration. Iterate over a snapshot.
- **Re-registration.** Disposing a command must free its id for re-registration.
- **Do not wrap `attach`.** Existing tests rely on `attach` registering marks, and nested `readOnly` depth must stay balanced.
- **No DOM types at runtime.** `CanvasRenderingContext2D` appears in types only.

## Test cases (`test/plugin/commands.test.ts`, using a `setup()` modeled on `test/plugin/runtime.test.ts` with spies for `dispatch`, `addKeymap`, `onError` and `isDispatching`)

- **Run a command.** Register `x` and run `runtime.runCommand('x', 1)` → the handler receives `(ctx, 1)`, `ctx.dispatch(spec)` calls the `dispatch` spy, and the call returns `true`.
- **Unknown id** → `false`, and nothing is reported.
- **Duplicate id** across two plugins → the second `command()` throws `RangeError`. After the first disposer runs, re-registering succeeds.
- **Invalid ids:** `''` and a 129-character id → `RangeError`.
- **Throwing handler** → `false`, `onError` is called once, and the owning plugin is removed (its marks are cleared, as in the existing isolation test).
- **Stashed context.** A handler stores `ctx`, and a later `ctx.dispatch` throws `Command context expired`.
- **Guard during hooks.** `runCommand` called from inside `frame`, `viewportChanged` or `docChanged` → `false`, the handler is not called, `onError` receives `Command rejected during a read-only phase: x`, and both the caller and the owner plugin stay registered.
- **Guard while dispatching.** With `isDispatching` returning `true`, `runCommand` → `false` and is rejected the same way.
- **Key bindings.** `keymap([{ key: 'Mod-b', command: 'x', args: 2 }])` calls `addKeymap` with precedence `'default'`. Invoking the mapped `run()` runs `x` with `2`. Removing the plugin calls the returned disposer.
- **Events.**
  - With two `pointerdown` listeners where the first returns `true` → `emit` returns `true` and the second is not called.
  - With neither returning `true` → `emit` returns `false`.
  - `hasListeners` reflects registration and disposal.
  - A throwing listener removes its plugin, and `emit` continues to the next listener.
- **Render layers.**
  - `drawLayers` calls layers in order with `(ctx, info)` and returns `true` if any returns `true`.
  - `layerRevision` increases on add and remove.
  - A throwing layer removes its plugin.
  - `runCommand` called from inside `draw` is rejected.
- **`lineHeight`** delegates to the option, and returns 0 when the option is absent.

## Verification

- `npx vitest run test/plugin` → exit 0. Both `runtime.test.ts` and `widgets.test.ts` stay green, unmodified.
- `npx tsc --noEmit` → exit 0, apart from siblings' in-flight files (see the overview).
- `npx vitest run test/boundary.test.ts` → exit 0.

## Done criteria

- All C1 types are exported from `src/types.ts`.
- C2 methods exist with the exact signatures.
- Every case above passes.
- `git diff 1af490a -- src/types.ts` is purely additive except for the six new lines inside `PluginHost`.
- The progress log records hashes and command exit codes, with logs saved under the artifact root.
