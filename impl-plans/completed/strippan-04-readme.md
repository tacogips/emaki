# strippan-04-readme — README GPUI kit section: drag-pan and wheel direction

- **planId**: `strippan-04-readme` · **wave**: 2 · **dependsOn**: `strippan-01-config-contract`
- **Design**: `design-docs/specs/design-carousel-strip.md` §6.6 *Documentation*, plus §6.4 *Wheel direction*.
- **writePaths**:
  - `README.md`
  - `impl-plans/progress/strippan-04-readme.md`

## Intent and context
The acceptance criteria require the README kit section to document the gesture, its configuration, direction semantics and defaults. Today the `CarouselStripView` bullet is at `README.md:550` in `## Native GPUI kit (Rust)` (`README.md:539`).

## Changes (only inside `## Native GPUI kit (Rust)`, right after the `CarouselStripView` bullet)
Add one short sub-list or paragraph, about 12 lines at most, stating:
- **Drag-pan**: a continuous swipe in the iPhone direction. Content follows the pointer 1:1, so dragging left reveals the columns to the right. On release the strip glides with momentum and rests freely. There is no one-column step action. It works in Overview, where it pans the Overview camera.
- The `StripConfig` fields and their defaults:
  - `pan_triggers` defaults to `[Right drag, Alt+Left drag]`. Each entry is a button (Left/Right/Middle) plus modifiers (alt/shift/control/platform) that must match exactly. An empty list disables drag-pan.
  - `pan_threshold` defaults to `4.0` logical px.
  - `pan_release` defaults to `Free`; `SnapToColumn` is opt-in and drag-pan only.
  - `wheel_direction` defaults to `System`, with `Inverted` as the alternative.
  - The wheel `snap` setting is unchanged.
- **Direction semantics**: drag-pan is always natural, whatever the OS setting. The wheel and trackpad follow `System`, which on macOS means the deltas already honour the natural-scrolling setting, or `Inverted`.
- **Click delivery for trigger buttons**: a trigger press is claimed. A short click (below the threshold) is replayed to the pane on release. It is dropped if the strip moved, animated, changed mode or layout, or the pane under the pointer changed. Plain Left is not a default trigger.
- **Trade-off**: if a host configures plain Left as a trigger, plain-Left drags over pane content become pans. Headers and dividers keep their behaviour.
- The design reference stays the existing `design-docs/specs/design-carousel-strip.md` line (`README.md:576`).

Imitate the tone and bullet style of the surrounding `README.md:540–552` bullets.

## Non-goals and must-not
- Do not edit any other README section, the `mise run run` line, or the plan references at `README.md:576`. Do not add a new top-level heading.
- No code changes.

## Acceptance criteria
- The four field names and their defaults, the empty-list rule, natural drag-pan versus `System`/`Inverted` wheel, release-time click replay, and the plain-Left trade-off all appear in the kit section.
- `git diff README.md` touches only lines inside the `## Native GPUI kit (Rust)` section.

## Verification
- `grep -n "pan_triggers\|pan_threshold\|pan_release\|wheel_direction" README.md` prints matches only between the `## Native GPUI kit (Rust)` line and the next `## ` heading. Record the line numbers.
- `git diff --stat -- README.md` shows README.md changed, with no other paths touched by this plan.

## Done criteria
The grep and diff checks above hold and the progress log ends with `STATUS: done`.
