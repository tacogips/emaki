# pdfstrip-15-demo-integration progress

## Acceptance criteria (original)
1. `mise run verify` exits 0 (fmt-check, workspace clippy `-D warnings`, all nextest tests).
2. `mise run formal:verify` exits 0.
3. `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` exits 0. The log contains `lean_oracle: COMPARED family=strip … mismatches=0` and `lean_oracle: COMPARED family=pageview … mismatches=0`, and no `SKIPPED` line.
4. `mise run build` exits 0 (the demo links on macOS).
5. Both overview files are updated truthfully, with the WASM items marked deferred.
6. The manual observation list (strip §7) is recorded in the progress log.

## Implementation and verification
2026-11-30: Composed editor, document, rich editor, reader/catalog stack, canvas and stream on the carousel. Generated PDF, shared per-window cache, embeds, visibility and event routing are wired. Source snapshots, intentions and hashes are in `tmp/pdfstrip-20261130/pdfstrip-15-demo-integration/`. Full logs are in `pdfstrip-15-logs/` and the evidence directory.

- `mise run verify`: exit 0, 214 tests passed, 0 skipped.
- `mise run formal:verify`: exit 0, 90 jobs.
- `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose`: exit 0, 214 tests passed, 0 skipped; `lean_oracle: COMPARED family=strip cases=247 mismatches=0`; `lean_oracle: COMPARED family=pageview cases=260 mismatches=0`; no SKIPPED lines.
- `mise run build`: exit 0 on macOS.
- Lean proves the specified integer properties; GPUI behavior and floating-point presentation are tested or unobserved, not proved.
- WASM checks and implementation are deferred. Formal review remains pending.

## Manual observations (design-carousel-strip §7)
- Sliding: not observed.
- Width cycling: not observed.
- Consume and expel, including pane-bounds transition with stationary camera: not observed.
- Stack splitter dragging: not observed.
- Overview 1/1 column at zoom × width and clicked column visible after exit: not observed.
- Virtualization: not observed.
- Embed fallback cards: not observed.
- Initial/resize recentering and Overview resize (plan 11 residuals): not observed.

## Needs reconciliation
None identified by implementation. Native observations remain outstanding.

STATUS: done (implementation; formal review pending)
