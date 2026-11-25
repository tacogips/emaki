# User Q&A: Wails editor example (`examples/wails-editor`) and core independence

Each item has a default that implementation proceeds with (`design-docs/specs/design-wails-editor.md`). Answer only if you want something different.

1. **Wails major version.**
   - **Default:** the latest stable Wails v2 that builds with `go@1.27.3`. The exact version is pinned in `go.mod`, and the CLI is installed at the same version.
   - **Alternative:** Wails v3. It is still alpha, would need the `@wailsio/runtime` npm package, and uses a different app/service model.
2. **Shared frontend code.**
   - **Default:** each example keeps its own `main.ts` behind a thin per-example host adapter (`src/backend.ts` in Wails, `invoke` in Tauri). `examples/tauri-editor` is not touched.
   - **Alternative:** factor a backend-neutral adapter interface and the shared app wiring into `examples/shared`, and refactor `tauri-editor` onto it. This needs root `tsconfig` path wiring and a re-verification of the Tauri smoke and cargo tests.
3. **Generated Wails JS bindings (`wailsjs/`).**
   - **Default:** not committed and not imported. A hand-written `src/backend.ts` calls `window.go.main.App.*` and `window.runtime.*`, and the smoke test mocks those globals.
   - **Alternative:** commit the generated bindings and import them.
4. **Close guard.**
   - **Default:** the Go `OnBeforeClose` shows the "Discard unsaved changes?" dialog. It uses the dirty flag that the frontend pushes through `SetDirty(epoch, seq, dirty)`. Go accepts only updates newer than the last accepted `seq` within the current `StartDirtySession` epoch, so a late older update cannot hide unsaved edits.
   - **Alternative:** none in Wails v2 without frontend-side vetoable close events.
5. **Native verification depth.**
   - **Default:** a successful `wails build` (or `go build -tags desktop,production`) is the native evidence. A GUI launch is reported as "not observed" unless it is actually observed.
   - **Alternative:** require a manually observed launch before acceptance.
