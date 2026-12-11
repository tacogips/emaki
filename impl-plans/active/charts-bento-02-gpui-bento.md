# charts-bento-02-gpui-bento

- **planId**: `charts-bento-02-gpui-bento`. **planPath**: `impl-plans/active/charts-bento-02-gpui-bento.md`.
- **Wave**: 1. **dependsOn**: none.
- **Design**: `design-docs/specs/design-charts-and-bento.md` §2, §5, §6.1.
- **Progress log**: `impl-plans/progress/charts-bento-02-gpui-bento.md`.
- **Evidence dir**: `tmp/charts-bento-20261211/charts-bento-02-gpui-bento/`.

## Intent & Context
Provide reusable translucent glass Bento design-system primitives in `crates/emaki-gpui/src/kit/bento.rs`, tailored for macOS vibrancy windows (`gpui::WindowBackgroundAppearance::Blurred`) and exported via `crates/emaki-gpui/src/kit/mod.rs` (which `crates/emaki-gpui/src/lib.rs` re-exports via `pub use kit::*;`). Downstream apps (such as `ai-usage-gauge`) and Plan `04` (`ChartTheme::from_bento`) depend on the exact `BentoTheme` fields and helper signatures pinned below.

## Non-goals (Do Not Do These)
- Do **not** edit `crates/emaki-gpui/src/lib.rs`, `Cargo.toml`, `Cargo.lock`, `crates/emaki-core/`, `proofs/`, or any pre-existing uncommitted files (`code_editor.rs`, `input.rs`, `icon_button.rs`, `list_nav.rs`, `crates/emaki-pdf-gpui/`, `design-docs/`).
- Do **not** revert, reformat, or alter any existing lines in `crates/emaki-gpui/src/kit/mod.rs`; only append `pub mod bento;` and `pub use bento::{...};`.
- Do **not** add chart types here (charts belong to plans `03`, `04`, `05`).
- Do **not** add any third-party crate dependencies or `.unwrap()`/`.expect()` in production code.

## File-level Changes
- Record pre-run SHA-256 baseline hashes in your progress log for untouched pre-existing dirty files (`Cargo.toml`, `Cargo.lock`, `crates/emaki-core/src/vim.rs`, `crates/emaki-gpui/src/kit/code_editor.rs`, `crates/emaki-gpui/src/kit/input.rs`, `crates/emaki-pdf-gpui/src/lib.rs`, `design-docs/specs/design-gpui-port.md`, `design-docs/user-qa/gpui-port-qa.md`) so final reconciliation can verify they stayed untouched.
- `crates/emaki-gpui/src/kit/bento.rs` (new, `< 350` lines)
  - Pin `BentoTheme` (`#[derive(Debug, Clone, Copy, PartialEq)]`) with these exact `pub` fields (contract for plan `04`'s `ChartTheme::from_bento`):
    - Surfaces (`gpui::Hsla`, translucent `0.0 < a < 1.0`): `window_tint`, `surface`, `surface_elevated`, `surface_subtle`
    - Borders (`gpui::Hsla`, translucent hairline `0.0 < a < 1.0`): `border`, `border_subtle`
    - Text (`gpui::Hsla`): `text_primary`, `text_secondary`, `text_muted`
    - Accents (`gpui::Hsla`): `accent`, `accent_muted`, `positive`, `warning`, `critical`
    - Geometry (`f32`): `card_radius` (`12.0`), `tile_radius` (`8.0`), `card_padding` (`14.0`)
  - Implement `Default` (`Self::dark()`), `#[must_use] pub fn dark() -> Self`, `#[must_use] pub fn light() -> Self`, and `#[must_use] pub fn from_window_appearance(appearance: gpui::WindowAppearance) -> Self` (`Dark | VibrantDark => Self::dark()`, `Light | VibrantLight => Self::light()`).
  - Implement `#[must_use]` GPUI `Div`-returning surface primitives:
    - `pub fn bento_card(theme: &BentoTheme) -> Div`: translucent glass pane (`flex()`, `flex_col()`, `gap(px(10.0))`, `p(px(theme.card_padding))`, `rounded(px(theme.card_radius))`, `bg(theme.surface)`, `border_1()`, `border_color(theme.border)`).
    - `pub fn bento_section_header(title: impl Into<SharedString>, subtitle: Option<SharedString>, theme: &BentoTheme) -> Div`: horizontal header row (`flex()`, `flex_row()`, `items_center()`, `justify_between()`, `gap(px(8.0))`, `w_full()`) with semibold `text_xs()` title (`theme.text_secondary`) and optional `text_xs()` subtitle (`theme.text_muted`).
    - `pub fn bento_stat_tile(label: impl Into<SharedString>, value: impl Into<SharedString>, detail: Option<SharedString>, theme: &BentoTheme) -> Div`: inset translucent KPI tile (`flex()`, `flex_col()`, `gap(px(2.0))`, `px(px(12.0))`, `py(px(10.0))`, `rounded(px(theme.tile_radius))`, `bg(theme.surface_subtle)`, `border_1()`, `border_color(theme.border_subtle)`) with muted `text_xs()` label (`theme.text_muted`), prominent `text_lg()` semibold value (`theme.text_primary`), and optional `text_xs()` detail (`theme.text_secondary`).
  - Add headless `#[cfg(test)] mod tests` verifying theme invariants (no display server required).
- `crates/emaki-gpui/src/kit/mod.rs` (shared path — additive lines only)
  - Insert `pub mod bento;` in alphabetical module position and `pub use bento::{BentoTheme, bento_card, bento_section_header, bento_stat_tile};` in the `pub use` section. Preserve every pre-existing line verbatim.

## Patterns to Imitate
- `crates/emaki-gpui/src/kit/icon_button.rs:IconTheme` — `#[derive(Debug, Clone, Copy, PartialEq)]` `Hsla` theme struct with `Default`, `#[must_use]`, and headless tests.
- `crates/emaki-gpui/src/kit/widgets.rs:button`, `toolbar` — `#[must_use]` stateless `Div` builders returning `gpui::Div` for fluent caller chaining.

## Pitfalls
- **Vibrancy alpha discipline**: `window_tint`, `surface`, `surface_elevated`, `surface_subtle`, `border`, and `border_subtle` MUST all have translucent alpha strictly in `(0.0, 1.0)` in both `dark()` and `light()` so macOS `WindowBackgroundAppearance::Blurred` shows through cleanly instead of rendering flat opaque cards.
- **No `unused_must_use` violations**: mark all constructor/builder functions `#[must_use]`, and ensure tests inspect returned values cleanly.
- **Collision safety**: do not export generic names like `Theme`, `Card`, or `Header` from `kit/mod.rs`; keep every export prefixed with `Bento`/`bento_`.
- **Keep `kit/mod.rs` diff minimal**: never run `cargo fmt` across unrelated files or reformat existing blocks of `kit/mod.rs`.

## Tests (input -> expected; headless, test names include `bento`)
- `BentoTheme::dark() != BentoTheme::light()` and `BentoTheme::default() == BentoTheme::dark()`.
- `BentoTheme::from_window_appearance`: `Dark` and `VibrantDark` -> `dark()`; `Light` and `VibrantLight` -> `light()`.
- Translucent alpha bounds for both `dark()` and `light()`: every glass surface (`window_tint`, `surface`, `surface_elevated`, `surface_subtle`) and border (`border`, `border_subtle`) satisfies `0.0 < color.a && color.a < 1.0`, and `surface_elevated.a >= surface.a`.
- Contrast polarity: in `dark()`, `text_primary.l > 0.7` and `surface.l < 0.35`; in `light()`, `text_primary.l < 0.3` and `surface.l > 0.75`.
- Geometry defaults positive and finite: `card_radius > 0.0`, `tile_radius > 0.0`, `card_padding > 0.0`.
- Smoke construction (headless, no `Window` needed): `bento_card(&theme)`, `bento_section_header("Usage", Some("Last 7d".into()), &theme)`, `bento_section_header("Usage", None, &theme)`, `bento_stat_tile("Tokens", "1.2M", Some("+12%".into()), &theme)`, and `bento_stat_tile("Cost", "$4.20", None, &theme)` build cleanly.

## Verification (each exit 0; full logs under evidence dir)
1. `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/bento.rs` exits 0.
2. `mise run check-gpui` exits 0.
3. `mise x -- cargo nextest run -p emaki-gpui -E 'test(/bento/)'` exits 0 with all `bento` tests passing.
4. `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` exits 0 (blocking on any warning in `kit/bento.rs` or `kit/mod.rs`).
5. `wc -l crates/emaki-gpui/src/kit/bento.rs` is `< 1000`.
6. `git diff -- crates/emaki-gpui/src/kit/mod.rs` shows only the additive `bento` lines on top of pre-existing edits.

## Done Criteria (Mechanical)
- `BentoTheme`, `bento_card`, `bento_section_header`, and `bento_stat_tile` compile, are re-exported from `emaki_gpui::kit::mod` (and therefore `emaki_gpui::*`), and all headless `bento` tests pass.
- Only `crates/emaki-gpui/src/kit/bento.rs`, `crates/emaki-gpui/src/kit/mod.rs`, progress log, and evidence dir changed; progress log contains pre-run baseline hashes for pre-existing dirty files, intent snapshot, pre/post hashes, and command/exit/log records.
