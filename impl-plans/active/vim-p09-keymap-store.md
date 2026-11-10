# P09 `vim-p09-keymap-store`: generic `KeymapStore` + `LocalKeymapStore`

- **Wave:** 1
- **dependsOn:** none
- **Design:** `design-docs/specs/design-vim.md` rev 4 §5.5 ("KeymapStore"), §6 (keymap-store cases), §9 D12
- **Contracts:** overview C7 (owner)
- **writePaths:**
  - `src/vim/keymap-store.ts`
  - `test/vim/keymap-store.test.ts`
  - `tmp/vim-20261111/vim-p09-keymap-store` (artifact)
  - `impl-plans/progress/vim-p09-keymap-store.md`
- **sharedPaths:** none

## Intent

Provide framework-independent keymap persistence that apps connect to `vim({keymap})` and `setKeymap` themselves.
- The behavior reference is the read-only `LocalKeymapStore`. Leave out the app settings and the Tauri transport. Do not copy any provenance text.
- Design §5.5 is authoritative if the two differ.

## Contract (C7, consumed by p03 re-export and p06)

```ts
export type KeymapStoreSaveResult = { ok: true } | { ok: false; reason: 'too-large' | 'unavailable' };
export interface KeymapStore { load(): Promise<string | null>; save(text: string): Promise<KeymapStoreSaveResult>; clear(): Promise<void> }
export class LocalKeymapStore implements KeymapStore {
  constructor(options?: { key?: string; storage?: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'> });
}
```

## Changes: `src/vim/keymap-store.ts` (new)

- `key` defaults to `'emaki.vim.keymap'`.
- **Resolving storage.** Use the `options.storage` if one is given. Otherwise read `globalThis.localStorage` **inside each method's `try`**: the getter can throw, and under Node `localStorage` can be undefined. A missing storage counts as "unavailable".
- **Byte size.** Measure UTF-8 bytes with `new TextEncoder().encode(text).length`, compared against `KEYMAP_MAX_BYTES`. Imitate `src/vim/keymap-schema.ts:compileKeymap`, which measures the same way. Import `KEYMAP_MAX_BYTES` as a value from `./keymap-schema`.
- **`load()`:**
  - any exception → `null`
  - a value that is not a string → `null`
  - a value over the byte limit → `null`, and it is not deleted
  - otherwise the stored text, verbatim
- **`save(text)`:**
  - over the limit → `{ok: false, reason: 'too-large'}`, with no `setItem` call
  - storage missing, or `setItem` throws → `{ok: false, reason: 'unavailable'}`
  - otherwise store the text verbatim and return `{ok: true}`
- **`clear()`:** `removeItem` in `try`, swallowing all errors.
- **No compiling or JSON parsing.** The store holds JSON *text* and does no validation (D12).

## Non-goals

- No `index.ts` export (p03 adds the re-export). No change to `keymap-schema.ts`.
- No file- or IPC-backed store and no config-dir support.
- No `vactr`, `solid-js` or `/editor/` strings.

## Pitfalls

- Methods return promises but must never reject. Wrap each method's whole body.
- Do not `JSON.stringify` the text again.
- Keep the existing cases in `test/vim/keymap-store.test.ts` byte-for-byte. Append a new `describe('LocalKeymapStore', …)` block.

## Tests (append to `test/vim/keymap-store.test.ts`)

Use an in-memory `storage` stub with `getItem`, `setItem` and `removeItem`, plus throwing variants.

| situation | expected |
|---|---|
| `save('{"version":1}')`, then `load()` | `{ok: true}`, then the exact same text |
| `load()` on an empty stub | `null` |
| `getItem` throws | `load()` resolves `null` |
| `setItem` throws | `save` → `{ok: false, reason: 'unavailable'}` |
| text of `KEYMAP_MAX_BYTES + 1` ASCII bytes | `save` → `{ok: false, reason: 'too-large'}`; `setItem` not called |
| multi-byte text whose UTF-8 size exceeds the limit while its `.length` does not | `too-large` |
| stub pre-seeded with an oversized value | `load()` → `null`; the value is still in the stub |
| `clear()`, then `load()` | `null` |
| `removeItem` throws | `clear()` resolves |
| two stores with keys `a` and `b` on one stub | isolated values |
| no `storage` option and `vi.stubGlobal('localStorage', …)` with a throwing getter (`Object.defineProperty`) | `load()` → `null`, `save` → `unavailable` |
| no `storage` option and a working stubbed `localStorage` | round trip works under the default key `emaki.vim.keymap` |

## Verification

Run from the repository root. Write each log to `tmp/vim-20261111/vim-p09-keymap-store/`.

| command | log | must show |
|---|---|---|
| `npx vitest run test/vim/keymap-store.test.ts` | `vitest.log` | exit 0; old and new cases pass |
| `npx tsc --noEmit` | `tsc.log` | exit 0, or errors only in sibling-owned files that are still in progress (record them) |
| `rg -n 'vactr\|solid-js\|/editor/' src/vim/keymap-store.ts test/vim/keymap-store.test.ts` | `forbidden.log` | no matches (rg exit 1) |

## Done criteria

- The C7 contract is exported from `src/vim/keymap-store.ts` exactly as pinned.
- Every test row passes.
- The progress log records the commands, exit codes, log paths and per-edit hashes.
