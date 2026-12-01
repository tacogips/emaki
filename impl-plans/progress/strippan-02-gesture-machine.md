# strippan-02-gesture-machine progress

## Acceptance criteria (verbatim)
- Every pinned item exists with the exact signature above. Tests 1–10, 12, 14 and 15 exist and pass. Both files are under 1000 lines.
- `machine.rs` has no `use gpui`.

## Implementation — 2026-11-30
Dependency 01 accepted by dispatch; design §6.6 and the plan agree. Implemented trigger matching, claim gate, drag state, 1:1 mapping and clamping, velocity, glide, cancellation and independent up ownership. Added 13 display-free tests. Drag-pan is tested only, not Lean-modelled. Plan 05 owns integration; final workspace and formal gates belong to serial reconciliation.

Pre-edit machine SHA-256: `9a6285bb9e4000b957122804f302165bcb358a6ba1ca592c579f0c8361a5778a`. Final machine: `1ee2b27416dbfec57d69251528a8c1a78f26aa451d69398a7f84d489029b0eaf`; final tests: `743ae2c13197e89aaadaf2c9a69125011b7abc975b2834a7e15e9dfd2ea7840e`. Intent and before snapshots are under `tmp/strippan-20261130/strippan-02-gesture-machine/`. The scoped clippy allowance preserves the pinned release signature.

## Verification (moving shared tree)
- `mise run check-gpui`: exit 0; `check-gpui-2.log`.
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/gesture::machine/)'`: exit 0; 13 passed, 0 failed; `nextest-2.log`.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/carousel_strip/gesture/machine.rs crates/emaki-gpui/src/kit/carousel_strip/gesture/machine/tests.rs`: exit 0; `rustfmt-2.log`.
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`: exit 0; `clippy-2.log`.
- `! grep -q 'use gpui' crates/emaki-gpui/src/kit/carousel_strip/gesture/machine.rs`: exit 0; `no-gpui.log`.
- `wc -l`: 322 and 586 lines, respectively.

Logs and exit files are in `tmp/strippan-20261130/strippan-02-gesture-machine/`. Earlier `check-gpui.log` failed while the test module was being written; earlier `clippy-final.log` found the pinned signature lint, addressed by a narrowly scoped documented allowance. Mise reported rust 1.100.0 components already up to date; no project-local tool installation was performed.

## Needs reconciliation
None. Independent review and serial combined-tree verification remain downstream.

STATUS: done
