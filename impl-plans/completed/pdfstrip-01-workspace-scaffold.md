# pdfstrip-01-workspace-scaffold

- **planId**: `pdfstrip-01-workspace-scaffold` · **planPath**: `impl-plans/active/pdfstrip-01-workspace-scaffold.md` · **Wave** 1 · **dependsOn**: none
- **Design**: design-pdf-viewer.md §2, §7; design-carousel-strip.md §3. Common protocol: `pdfstrip-00-index.md`.

## Intent & Context
Create the workspace contract that every later plan builds on: four new crates (stubs only), exact third-party pins, the dependency edges, module declarations with empty stub files, and license notices. After this plan, every later plan only fills in files it owns and never touches the root manifest, the lockfile or a crate manifest.

## Non-goals
- No feature logic, and no Rust code beyond module declarations and doc comments.
- No changes to `emaki-core`.
- No `default-members` change: it stays `["crates/emaki-core"]`.
- No serde in `emaki-core` or `emaki-page-core`.

## File-level changes
1. `Cargo.toml` (root):
   - Add `crates/emaki-page-core`, `crates/emaki-page-images`, `crates/emaki-pdf-hayro` and `crates/emaki-pdf-gpui` to `members`.
   - `[workspace.dependencies]` additions:
     - `hayro = "=0.9.0"`, `hayro-interpret = "=0.9.0"`
     - `serde = { version = "=1.0.229", features = ["derive"] }`, `serde_json = "=1.0.154"` (the versions already in `Cargo.lock`; confirm them with `rg -n '^name = "serde' -A1 Cargo.lock` before writing)
     - change `image` to `{ version = "=0.25.10", default-features = false, features = ["png", "jpeg", "webp"] }`
     - path entries `emaki-page-core`, `emaki-page-images`, `emaki-pdf-hayro` and `emaki-pdf-gpui`, written like the existing `emaki-core = { path = "crates/emaki-core" }`.
2. `crates/emaki-page-core/Cargo.toml`: imitate `crates/emaki-core/Cargo.toml` (all `*.workspace = true` fields, `[lints] workspace = true`). Its only dependency is `emaki-core.workspace = true`. `src/lib.rs` is a one-line crate doc comment only. Plan 03 adds the modules.
3. `crates/emaki-page-images/Cargo.toml`: deps `emaki-core`, `emaki-page-core`, `image`, `serde`, `serde_json` (all `.workspace = true`). `src/lib.rs` is a doc comment only (plan 07).
4. `crates/emaki-pdf-hayro/Cargo.toml`: deps `emaki-core`, `emaki-page-core`, `hayro`, `hayro-interpret`. `src/lib.rs` is a doc comment plus `pub mod sample;`. `src/sample.rs` is a doc-comment stub (plan 05 owns it).
5. `crates/emaki-pdf-gpui/Cargo.toml`: deps `emaki-core`, `emaki-page-core`, `gpui` and `image` (all `.workspace = true`; no `gpui_platform`, no `emaki-gpui`, no hayro crates). `image` is required because `gpui::RenderImage::new` takes `image::Frame` values and gpui-pre 0.3.14 does not re-export the `image` crate. Plans 05 (S5 spike) and 09 (`rgba_to_render_image`) build frames the same way as `crates/emaki-gpui/src/kit/media/view.rs:192`. `src/lib.rs` contains a doc comment and `pub mod cache; pub mod catalog_grid; pub mod catalog_view; pub mod embed; pub mod overlay; pub mod reader_view;`. Each of those files is a one-line doc-comment stub.
6. `crates/emaki-gpui/Cargo.toml`: add `emaki-page-core`, `emaki-page-images`, `emaki-pdf-hayro` and `emaki-pdf-gpui` (`.workspace = true`) to `[dependencies]`. Leave everything else unchanged.
7. `crates/emaki-gpui/src/kit/mod.rs`: add `pub mod carousel_strip;` and `pub mod pdf_embed;` in alphabetical position. Add no re-exports (plan 15 adds them).
8. Stubs (doc comment only, except the module lines):
   - `crates/emaki-gpui/src/kit/carousel_strip.rs` = `pub mod overview; pub mod spring; pub mod stack; pub mod tiers;`
   - `crates/emaki-gpui/src/kit/carousel_strip/{overview,spring,stack,tiers}.rs`
   - `crates/emaki-gpui/src/kit/pdf_embed.rs` = `pub mod host_embeds; pub mod markdown; pub mod renderer;`
   - `crates/emaki-gpui/src/kit/pdf_embed/{host_embeds,markdown,renderer}.rs`
   Each stub file is listed separately in writePaths.
9. `THIRD_PARTY_NOTICES.md`: append `## Runtime dependencies (PDF viewer)` listing `hayro` 0.9.0 and `hayro-interpret` 0.9.0 (Apache-2.0 OR MIT), `image` 0.25.10 with png/jpeg/webp (MIT OR Apache-2.0), and `serde` 1.0.229 and `serde_json` 1.0.154 (MIT OR Apache-2.0). Add one line: "Test and demo PDFs are generated at runtime by `emaki_pdf_hayro::sample`; no font programs or third-party PDFs are bundled."
10. `Cargo.lock`: regenerated only as a side effect of `mise run check-all`. Never hand-edit it.

## Invariants
- `mise run check` (core only) stays under its previous scope and timing (default-members unchanged).
- `emaki-core/Cargo.toml` and `emaki-page-core` contain no third-party deps.
- Every dependency goes through `.workspace = true`.

## Pitfalls
- Unused-crate lints: stub crates with deps must still compile cleanly under clippy `-D warnings`. Unused dependencies are not a rustc lint, so this is fine. Do not add `extern crate` lines.
- Do not add `gpui_platform` to `emaki-pdf-gpui`.
- Keep `taplo fmt` order. Run `mise x -- taplo fmt Cargo.toml crates/*/Cargo.toml`, which affects only TOML files you own plus the existing ones you edit.
- If the lockfile needs network access and fails, record the error and mark the plan `STATUS: blocked`. Do not loosen the pins.

## Acceptance Criteria
1. `mise run check-all` exits 0, and `Cargo.lock` contains `name = "hayro"` with version `0.9.0`.
2. `mise run clippy` exits 0 (stubs only).
3. `rg -n 'hayro|serde' crates/emaki-core/Cargo.toml crates/emaki-page-core/Cargo.toml` prints nothing.
4. `mise run fmt-check` exits 0.
5. Every path listed in writePaths exists.
6. `rg -n '^image' crates/emaki-pdf-gpui/Cargo.toml` prints `image.workspace = true`, and `rg -n 'emaki-gpui|hayro' crates/emaki-pdf-gpui/Cargo.toml` prints nothing.

## Verification
- `mise run check-all` → exit 0 (evidence: workspace compiles with the new crates).
- `mise run clippy` → exit 0.
- `mise run fmt-check` → exit 0.
- `rg -n '^name = "hayro"' -A1 Cargo.lock` → shows `version = "0.9.0"`.
- `rg -n '^image' crates/emaki-pdf-gpui/Cargo.toml` → `image.workspace = true`.
- Note: plan 02 (the same wave) writes only Lean files, so the workspace-wide clippy and fmt-check runs here cannot hit sibling Rust work in progress.

## Progress log
`impl-plans/progress/pdfstrip-01-workspace-scaffold.md`

## Implementation status

Scaffold implemented; acceptance checks passed. See `impl-plans/progress/pdfstrip-01-workspace-scaffold.md`. Formal review and integration acceptance remain downstream.
