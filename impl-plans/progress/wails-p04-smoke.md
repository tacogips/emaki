# wails-p04-smoke progress

- Ported every Tauri smoke check to mocked Wails bindings, including Quit guard bypass, and added dirty synchronization, reload epoch and title mirroring checks.
- The script owns the Vite server and Chromium and closes both in `finally`; page and console errors are collected.
- Shared-tree verification: `cd examples/wails-editor && node --check scripts/smoke.mjs` exited 0; `npm run smoke` exited 0, 33 passed and 0 failed. Complete logs are in `tmp/wails-editor-20261125/wails-p04-smoke/`.
- Implementation complete; formal review and combined-tree verification are downstream.
