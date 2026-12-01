# User QA: Carousel Strip Drag-Pan (Revision 3, 2026-11-30)

**Status: resolved (Q1 = A, Q2 = A; see Answers).** Each decision amends a different part of the effective workflow input. The design (`design-docs/specs/design-carousel-strip.md` §6.1, §6.6) is written against the chosen options. The alternatives below are kept as a record only and are not implemented.

## Q1. StripConfig source compatibility — RESOLVED (Option A)

The effective input contains two requirements that conflict:
- "StripConfig exposes pan triggers … and wheel direction";
- "Existing public kit APIs stay source-compatible".

Any new public field breaks a downstream exhaustive literal such as `StripConfig { gap, min_col_w, center_mode, snap, overscan_cols }` (`crates/emaki-gpui/src/kit/carousel_strip.rs:49–55`). No option satisfies both requirements.

- **Option A (recommended)**: add `pan_triggers`, `pan_threshold`, `pan_release` and `wheel_direction` directly to `StripConfig`, each with a `Default` value.
  - Still compiles: `StripConfig::default()`, `..Default::default()` and `CarouselStripView::new`.
  - Breaks: exhaustive five-field literals, which must add `..Default::default()`. The repository has none (`crates/emaki-gpui/src/app.rs:235` uses `default()`).
  - *Amends*: the source-compatibility constraint. The exception is limited to exhaustive `StripConfig` literals.
- **Option B**: leave `StripConfig` unchanged and add `pub struct PanConfig { triggers, threshold, release, wheel_direction }` (Default as in §6.6), set through a new `CarouselStripView::set_pan_config(&mut self, PanConfig)`.
  - Fully source-compatible.
  - *Amends*: the "StripConfig exposes …" acceptance wording.

Both options use the import path `emaki_gpui::kit::carousel_strip::{PanTrigger, PanButton, PanModifiers, PanRelease, WheelDirection[, PanConfig]}`. `kit/mod.rs` is unchanged.

## Q2. Click delivery for trigger buttons — RESOLVED (Option A)

The intake says: "below the threshold nothing is claimed, so plain right-click and plain left-click keep reaching child panes". It also says: "once a pan starts … child panes (code editor selection, canvas drawing, catalog drag, lasso) do not also react". For an Alt+Left trigger these cannot both hold literally. A pane that receives the Left press at press time has already started a selection, stroke, lasso or catalog drag. The strip cannot end that drag without pane changes, and pane changes are outside the scope.

- **Option A (recommended)**: an eligible trigger press is claimed at press time. A press released below the threshold, with unchanged strip placement, is replayed to the pane as a complete click (down then up via `Window::dispatch_event`) immediately after release.
  - Panes never see a pan.
  - The cost: for trigger buttons only (default plain Right and Alt+Left), panes see the click at release time. For example, a right-click context menu opens on release.
  - The click is dropped, never retargeted, in four cases: the press happened during a pane transition, camera spring or glide; the mode, layout or camera changed while the button was held; or the pane under the press or release point differs at release (target identity from the rendered rects).
  - Plain Left is not a default trigger, so ordinary left clicks and drags are unaffected. Presses made while another button is held, and presses on headers or dividers, are never claimed.
  - *Amends*: the literal wording "below the threshold nothing is claimed". Sub-threshold clicks are still delivered, but on release.
- **Option B**: pass the press through at press time for triggers without modifiers (plain Right), and claim at press only for triggers with modifiers.
  - Right-click menus open on press. This is safe today, because no hosted pane tracks Right-button drags.
  - An Alt+Left click below the threshold does not reach the pane.
  - A host-configured plain Left or Middle trigger would leave pane drag state open.
  - *Amends*: "sub-threshold left clicks reach panes" for modified triggers, and the guarantee of no child reaction for custom plain-button triggers.

## Answers (operator decision on behalf of the user, 2026-11-30)

- **Q1: Option A.** Add `pan_triggers`, `pan_threshold`, `pan_release` and `wheel_direction` directly to `StripConfig`, each with a `Default` value. The narrow source-compatibility exception for exhaustive `StripConfig` literals is authorized (there are none in the repository).
- **Q2: Option A.** An eligible trigger press is claimed at press time. A sub-threshold press is replayed to the pane under the pointer as a complete click on release, with the drop cases listed above. Delivering the click at release time for trigger buttons only (defaults: plain Right, Alt+Left) is authorized as an amendment to "below the threshold nothing is claimed".
