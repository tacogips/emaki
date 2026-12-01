# strippan-01-config-contract — Public drag-pan config types and the `gesture` module skeleton

- **planId**: `strippan-01-config-contract` · **wave**: 1 · **dependsOn**: none
- **Design**: `design-docs/specs/design-carousel-strip.md` §6.1 and the §6.6 *Configuration* table. QA Q1 = A.
- **Protocol**: `impl-plans/active/strippan-00-index.md`, *Common execution protocol*.
- **writePaths**:
  - `crates/emaki-gpui/src/kit/carousel_strip.rs`
  - `crates/emaki-gpui/src/kit/carousel_strip/gesture.rs` (new)
  - `crates/emaki-gpui/src/kit/carousel_strip/gesture/machine.rs` (new placeholder)
  - `crates/emaki-gpui/src/kit/carousel_strip/gesture/placement.rs` (new placeholder)
  - `impl-plans/progress/strippan-01-config-contract.md`

## Intent and context
The user wants a host-configurable, iPhone-direction drag-pan on `CarouselStripView`. This plan fixes the public API surface that every later plan compiles against. `StripConfig` (currently 5 fields, `carousel_strip.rs:48–66`) gains four `Default`-valued fields. It also creates the empty `gesture` module tree so that wave-2 plans can each own one submodule file without touching a shared file.

## File-level changes
1. `carousel_strip.rs`:
   - Add the following public types next to `SnapMode`. Imitate `carousel_strip.rs:SnapMode` (derive style, `#[default]`).
     - `#[derive(Clone, Copy, Debug, PartialEq, Eq)] pub enum PanButton { Left, Right, Middle }`
     - `#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)] pub struct PanModifiers { pub alt: bool, pub shift: bool, pub control: bool, pub platform: bool }`
     - `#[derive(Clone, Copy, Debug, PartialEq, Eq)] pub struct PanTrigger { pub button: PanButton, pub modifiers: PanModifiers }`
     - `#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)] pub enum PanRelease { #[default] Free, SnapToColumn }`
     - `#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)] pub enum WheelDirection { #[default] System, Inverted }`
   - Add fields to `StripConfig`, after `overscan_cols`: `pub pan_triggers: Vec<PanTrigger>`, `pub pan_threshold: f32`, `pub pan_release: PanRelease`, `pub wheel_direction: WheelDirection`.
   - Extend `impl Default for StripConfig`. Set `pan_triggers` to `vec![Right with all modifiers false, Left with only alt = true]` (in that order), `pan_threshold` to `4.0`, `pan_release` to `PanRelease::Free` and `wheel_direction` to `WheelDirection::System`. The existing five defaults stay byte-for-byte the same values.
   - Add a doc comment on each new field stating its default and meaning:
     - an empty `pan_triggers` disables drag-pan;
     - modifiers must match exactly;
     - `pan_release` applies only to drag-pan, and the wheel keeps using `snap`;
     - drag-pan is always natural, and `wheel_direction` affects only wheel and trackpad scroll.
   - Add `pub mod gesture;` to the module list, alphabetically between `input` and `overview`.
2. `gesture.rs` (new): a `//!` doc that says "Pure, display-free drag-pan logic (design §6.6)", followed by `pub mod machine;` and `pub mod placement;`. Nothing else: no `pub use` re-exports, because re-exporting items that do not exist yet breaks the build.
3. `gesture/machine.rs` and `gesture/placement.rs` (new): each contains only a one-line `//!` doc naming its owner plan (02 and 03). No items.

## Non-goals and must-not
- Do not touch `kit/mod.rs`. The new types are reached through the existing public path `emaki_gpui::kit::carousel_strip::{PanTrigger, …}`, and `kit/mod.rs:20–22` stays as is.
- Do not touch `view.rs`, `input.rs`, `app.rs` or any `emaki-core`/`proofs` file.
- Do not derive `PartialEq` on `StripConfig`, and do not add constructors or builders.
- Do not put logic in the placeholder files.

## Invariants
- `StripConfig::default()`, `StripConfig { gap: 4, ..Default::default() }` and `CarouselStripView::new(StripConfig::default(), cx)` (`app.rs:235`) compile unchanged.
- Existing default values: `gap 8`, `min_col_w 1`, `CenterMode::Never`, `SnapMode::SnapToColumn`, `overscan_cols 1`.

## Tests to add (in the existing or a new `#[cfg(test)] mod tests` in `carousel_strip.rs`)
- `StripConfig::default()` → `pan_triggers == [PanTrigger{Right, all false}, PanTrigger{Left, alt only}]`, `pan_threshold == 4.0`, `pan_release == Free`, `wheel_direction == System`.
- `StripConfig::default()` → `snap == SnapMode::SnapToColumn` (the wheel default is unchanged).
- A struct-update literal `StripConfig { pan_triggers: vec![], ..Default::default() }` compiles and has an empty trigger list.

## Acceptance criteria
- The four types and four fields exist with the exact names, derives and defaults above.
- `gesture.rs` declares exactly `pub mod machine; pub mod placement;`, and both placeholder files exist.
- `git diff --stat` lists only this plan's writePaths and its progress log.

## Verification (each must exit 0; record the output in the progress log)
- `mise run check-gpui`, showing that `emaki-gpui`, including `app.rs` with `StripConfig::default()`, still type-checks.
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/carousel_strip::tests/)'`, showing the new default tests pass.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/carousel_strip.rs crates/emaki-gpui/src/kit/carousel_strip/gesture.rs crates/emaki-gpui/src/kit/carousel_strip/gesture/machine.rs crates/emaki-gpui/src/kit/carousel_strip/gesture/placement.rs`.
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`, showing no new warnings in the files this plan owns.

## Done criteria (mechanical)
- `grep -c "pub pan_triggers: Vec<PanTrigger>" crates/emaki-gpui/src/kit/carousel_strip.rs` = 1.
- `grep -c "pub mod gesture;" crates/emaki-gpui/src/kit/carousel_strip.rs` = 1.
- The progress log ends with `STATUS: done`.
