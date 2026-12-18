# Installed font resolution for Emaki

## Scope

Use the Odin coding, package design, Raven Lean and Quint skills and AGENTS.md.
Target Odin dev-2026-12 on Mac. Store generated evidence in Raven home. The
coordinator owns commits, tooling, command gates and integration. During design
and review read commit 6937479572a8e8fa83aecd514469fa73a44d409d via git show,
specifically crates/emaki-gpui/src/fonts.rs and kit/rich_editor/font_rules.rs
under the same src directory, crates/emaki-core/src/typography.rs and the
corresponding GPUI port design and implementation plans. Record a case table
and the relevant historical policy in design.md for file-only workers.
Inspect current odin/typography, odin/rich_layout, vendor/gekko/text and the
rich layout oracle. Do not port signatures or add dependencies.

Write new code in odin/font_catalog. Integrate the resolver in the existing
odin/rich_layout/native.odin family selection and initialization path. Changes
outside the new package are limited to that integration, its direct typed
ownership fields and cleanup in odin/rich_layout, focused tests there and
in tests/rich_layout_integration. Do not touch caret or boundary optimization,
other packages, submodules, reference fixtures, workflows or command gates.
Preserve the intent of existing fallback tests. Replace tests tied to a private
implementation only with equivalent or stricter assertions against live results.

## Required behavior

Provide a reusable indexed catalog from supplied family names and a Darwin
adapter for native installed family enumeration. Isolate platform APIs from
portable lookup. Do not enumerate the full system catalog per row, span, or
keystroke. Keep ownership and refresh explicit. Avoid mutable global state.
Use the typography parser and family slots. Honor quoted and missing names,
the first canonical spelling for case-insensitive duplicates, Unicode and
Japanese, explicit system aliases that stop the search, SF aliases, and
ordered sans, serif and mono generic fallback. Distinguish a missing candidate
from selecting the system font. No unverified substitution counts as an
installed match. Preserve size, italic, tracking and CSS weight semantics,
including default slots and explicit overrides. Specify malformed input,
non-finite values, bounded allocation and rollback. Avoid leaking CF objects,
storing pointers into transient text or silently changing saved content.

The current pick_family can skip system-ui in 'system-ui, Menlo' or use a
literal 'monospace' when Menlo is installed. Exercise both failures and prove
the fix reaches actual shaped lines. Keep cache identity coherent across
selection and replacement. Inspect both the catalog's canonical decisions and
the real family selected by CoreText, distinguishing per-glyph fallback.
No GPU or AppKit implementation belongs in the portable package.

## Acceptance

Design before implementation. Supply proofs/FontResolution.lean and resolve.qnt
under odin/font_catalog. Prove ordered candidate choice and termination at an
explicit system alias, include executable differential vectors, and model
catalog replacement, failure, stale selection and ownership with invariant
safe. Replay with production decisions, compare each transition to the model.
Include deterministic edge cases, injected allocation failures, and genuine
native enumeration and shaping. Document any deliberate behavior improvements.
Maintain design-review.md, implementation.md, tests.md and review.md. Never
claim execution without seeing evidence. See the actual verify.py for commands,
including the existing full rich-layout regression. Read .raven/font-resolution-verify.log
and prior review on retries.

The external consumer imports emaki:font_catalog and emaki:rich_layout. Verify
public behavior, canonical family, glyph/layout evidence at actual configured
sizes, refresh and failure ownership in both debug and speed. Print exactly
FONT_RESOLUTION_CONSUMER_OK once after all assertions succeed. Supply
controls.py accepting a fresh directory as its sole argument. Use isolated
copies for precise negative checks of alias precedence, missing-family
fallback, and native integration. Require a passing baseline and restored
run and the predicted assertion failure for each change. Reject compiler
failures, missing fonts required by the test, crashes, skips and timeouts.
Print FONT_RESOLUTION_CONTROLS_OK only after all checks pass. The reviewer
must inspect real output, the actual changed source and coverage of each case.
