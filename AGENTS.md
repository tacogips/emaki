# AGENTS.md

Guidance for coding agents (Claude, Codex/Terra, Cursor, Riela workflow nodes) working in this repository.

## Scope

emaki is moving from TypeScript to a Rust/GPUI **Editor & Document View kit**. Current focus is the native GPUI version only; the WASM/web bridge (`emaki-wasm`) is deferred.

- `proofs/` — Lean 4 specifications (source of truth for pure logic). Run Lean only through mise: `mise run formal:verify`.
- `crates/emaki-core` — zero-dependency pure engine ported from Lean. Never add third-party dependencies here.
- `crates/emaki-gpui` — GPUI Kit (`gpui-component` / `gpui-pre`) parts and the demo binary.
- Design: `design-docs/specs/design-gpui-port.md` (+ `design-pdf-viewer.md`, `design-carousel-strip.md`).
- Plans: `impl-plans/active/gpui-port-00-overview.md` (+ `pdf-viewer-00-overview.md`, `carousel-strip-00-overview.md`).
- `src/`, `test/`, `examples/` — legacy TypeScript implementation; do not modify for Rust work.

Pure logic goes in `emaki-core` (with a Lean spec when it is a stated invariant); `emaki-gpui` only adapts it to GPUI.

## Rust dev flow (always use these, fastest tier first)

All cargo commands run through mise, which sets `RUSTC_WRAPPER=sccache`, a worktree-shared `SCCACHE_DIR` (with the default `~/.cargo` as `CARGO_HOME`; never override `CARGO_HOME` per project, since mise links the Rust toolchain through it machine-wide), and `CARGO_TERM_QUIET=true`. Never call bare `cargo` outside `mise run` / `mise x --`.

| Tier | Command | What | Warm time |
|------|---------|------|-----------|
| L0 | `mise run check` | type-check `emaki-core` (workspace `default-members`) | < 1s |
| L0 | `mise run check-pkg <crate>` | type-check one crate, no codegen/link | ~1s |
| L1 | `mise run verify:fast` | fmt-check + clippy-core + test-core | ~2s |
| L2 | `mise run check-gpui` | type-check `emaki-gpui` | ~1s |
| L3 | `mise run verify` | fmt-check + workspace clippy `-D warnings` + all nextest | |
| L4 | `mise run ci` | `formal:verify` + `verify` + `build` | |

Rules:

1. Iterate with L0/L2 while editing; run L1 after any `emaki-core` change and L3 before declaring a task done.
2. `cargo check`/`nextest` without `-p`/`--workspace` only covers `emaki-core` (by design). Use the mise tasks above for GPUI crates.
3. Add third-party crates only in root `[workspace.dependencies]` (exact `=x.y.z` pins) and reference them with `dep.workspace = true` so every member resolves one feature set and GPUI is never rebuilt when switching `-p` vs `--workspace`.
4. New crates must set `version/edition/rust-version/license/repository.workspace = true` and `[lints] workspace = true`.
5. Lints are strict: `clippy::all = deny`, `unsafe_code = deny`. Fix lints; do not blanket-`allow` them. A narrowly scoped `#[allow(...)]` needs a one-line reason.
6. Tests use cargo-nextest (`.config/nextest.toml` keeps output to failures only). Put pure-logic tests in `emaki-core`; GPUI tests must not require a display unless gated.
7. Keep every `*.rs` file under 1000 lines; split by feature module when it grows past that.
8. macOS builds use `gpui-pre-platform` with `runtime_shaders` (no Xcode Metal Toolchain required).
9. Diagnose slow builds with `mise run timings` and `mise run sccache-stats`; optional nightly accelerators: `mise run nightly-setup`, `check-nightly`, `build-cranelift`, `test-cranelift`.
10. Never redirect build output (`CARGO_TARGET_DIR`, `--target-dir`, `/tmp/...-target`). `build.build-dir` in `~/.cargo/config.toml` (a per-`{workspace-path-hash}` directory outside the checkout) applies, so each worktree already gets its own build directory; use a separate worktree when parallel work needs isolation.
11. Worktrees share caches automatically. After merging a worktree branch, run `mise run worktree-clean <path>`.

Coding standards: `.claude/skills/rust-coding-standards/SKILL.md` (Codex: `.codex/skills/rust-coding-standards/SKILL.md`).

## Lean-first rule

Changes to behaviour that has a Lean model (`proofs/Emaki/*.lean`) start in Lean: update the spec, `mise run formal:verify` (no `sorry`/`admit`/`native_decide`/custom `axiom`), then port to Rust and keep tests aligned. State plainly what is proved versus only tested.

## Git

- Do not add AI attribution or co-author trailers to commits.
- Never commit private email addresses; check `git var GIT_AUTHOR_IDENT` before committing.
- Commit only when asked. Pre-commit runs gitleaks (`mise run install-git-hooks`).
