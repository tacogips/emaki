# pdfstrip-04-strip-core

- **planId**: `pdfstrip-04-strip-core` · **planPath**: `impl-plans/active/pdfstrip-04-strip-core.md` · **Wave** 2 · **dependsOn**: `pdfstrip-02-lean-strip-oracle`
- **Design**: design-carousel-strip.md §4, §5 (types, reducer, events, Normal width basis), §6.5 regressions, §9. The oracle grammar is in `pdfstrip-02` (the authoritative copy is the comment next to `runStrip` in `proofs/Main.lean`).

## Intent & Context
Port `proofs/Emaki/CarouselStrip.lean` (including plan 02's `step`) 1:1 into `emaki-core::strip`, using integer `u64` px and std only. Then compare it against the Lean oracle.

## Non-goals
- No serde, no f32, and no GPUI.
- `PaneKind` is not ported (it lives in emaki-gpui).
- No changes to other emaki-core modules except `lib.rs`.

## File-level changes and pinned contract
- `crates/emaki-core/src/lib.rs`: add `pub mod strip;`. Add no re-export lines beyond `pub use strip::{StripState, StripCommand, StripEvent};`.
- `crates/emaki-core/src/strip.rs`. If it would exceed about 700 lines, split into `strip/geometry.rs` and `strip/reducer.rs` and declare them from `strip.rs`. Contents:
  - `pub type PaneId = u64;`
  - `pub enum WidthSpec { Proportion { num: u32, den: u32 }, Fixed(u64) }`
  - `pub struct Column { pub panes: Vec<PaneId>, pub active_pane: usize, pub width: WidthSpec, pub maximized: bool }`
  - `pub enum CenterMode { Never, Always, OnOverflow }` (Default Never)
  - `pub enum StripMode { Normal, Overview { zoom_pct: u32 } }`
  - `pub struct StripState { pub columns, pub focused_col: usize, pub camera_x: u64, pub gap: u64, pub min_col_w: u64, pub center_mode, pub mode }`
  - Free functions with Lean argument order: `resolve_width`, `col_width`, `col_left`, `col_right`, `strip_width`, `target_camera_x`, `visible_columns(cols, vw, min_w, gap, cam_start, cam_end) -> Vec<usize>`, `WIDTH_PRESETS`.
  - `StripState::is_wf()`, and `apply(&mut self, cmd: StripCommand, viewport_w: u64) -> Vec<StripEvent>`.
  - `pub enum StripCommand { InsertColumnAfter { pane, width }, ClosePane(PaneId), FocusStep(i64), FocusColumn(usize), FocusPaneStep(i64), SwapColumns { right: bool }, CycleWidthPreset, ToggleMaximize, ConsumeRightIntoFocused, ExpelActiveFromFocused, SetCenterMode(CenterMode), ToggleOverview { zoom_pct: u32 }, SetCameraX(u64), OpenAdjacent { pane, width } }`
  - `pub enum StripEvent { FocusChanged { col: usize, pane: Option<PaneId> }, LayoutChanged, CameraTarget(u64), ModeChanged(StripMode), PaneRemoved(PaneId) }`, derived by diffing the state before and after the command. A no-op command produces no events.
- `crates/emaki-core/tests/lean_oracle.rs`: add `#[path = "lean_oracle/strip.rs"] mod strip;` after the existing `#[path]` lines. Change nothing else.
- `crates/emaki-core/tests/lean_oracle/strip.rs`: family `strip`. ≥ 200 xorshift command sequences (length ≤ 32) within the design §4 bounds, encoded exactly in the plan 02 grammar. Expected lines come from a Rust-side encoder of `apply` + `visible_columns`. Fixtures: each `CenterMode`, the empty strip, a single column, close-last-pane, expel/consume edges, and the **Overview-exit** sequence (vw=1200, gap 0, three `Fixed(600)`, `ToggleOverview{45}`, `ToggleOverview{45}`, `FocusColumn(2)` → final C=600, column 2 visible).

## Patterns to imitate
- `crates/emaki-core/src/heightmap.rs` (pure std module with inline tests).
- `crates/emaki-core/tests/lean_oracle/stream_lasso.rs` (family test shape, call to `compare`).

## Pitfalls
- Nat truncating subtraction becomes `saturating_sub`. `Proportion { den: 0 }` resolves to `viewport_w`.
- Proportion math is `(vw * num) / den` in u64.
- `focus_step` clamps through i64 exactly as the Lean `Int` does.
- `recenter` runs for every command except `SetCameraX` and `ToggleOverview`. The reducer **always** receives the Normal viewport width. Never pass an Overview extent to it.
- `closePane` targets the **first** column containing the pane.
- `cycleWidthPreset` matches by cross-multiplication and clears `maximized`.
- `is_wf` is checked with `debug_assert!` after `apply`.

## Tests (`input → expected`)
- Table tests per command, for all three `CenterMode`s.
- Zero-jitter: an already-visible column leaves the camera unchanged.
- Width clamps to `min_col_w`.
- Cycle order `1/3→1/2→2/3→1→1/3`; Fixed → 1/3.
- Maximize/restore keeps the width.
- Consume drops an emptied neighbour; expel inserts to the right and focuses it.
- closePane focus repair: closing the last column while focused there → focus is len−1; closing a column left of focus → focus−1.
- `visible_columns`: half-open edges (`col_left == cam_end` → excluded; `col_right == cam_start` → excluded) and gap-only intersection.
- A seeded property loop over 1000 random sequences asserts `is_wf()` and the `step_focused_visible` condition after each command except SetCameraX and ToggleOverview.
- Overview-exit regression → camera 600, column 2 within `[600, 1800)`.
- Events: FocusStep on a single column → no events; Insert → `LayoutChanged` + `FocusChanged` (+ `CameraTarget` if the camera moved).

## Acceptance Criteria
1. `mise run verify:fast` exits 0.
2. Run `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-core --no-capture` against plan 02's wave-1 binary. Do **not** run `formal:verify`, because Lean builds are serialized to plans 02 and 15. The log must have `lean_oracle: COMPARED family=strip cases=<n≥200+fixtures> mismatches=0` and no SKIPPED line. The existing families must still report COMPARED; record any other-family failure as Needs reconciliation.
3. `emaki-core/Cargo.toml` is unchanged (no deps).
4. Every `.rs` file is under 1000 lines.

## Verification
These are the commands above. Record the exit codes, the COMPARED line and the case count.

## Progress log
`impl-plans/progress/pdfstrip-04-strip-core.md`

## Implementation status (2026-11-30)

Reducer, geometry, command tables across all three center modes, and differential harness implemented. `verify:fast` and the required oracle run passed (67 tests; strip 247 cases, zero mismatches). Formal review and serial integration are pending.
