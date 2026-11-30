# pdfstrip-02-lean-strip-oracle progress

## Acceptance Criteria
1. `mise run formal:verify` exits 0. The build includes the oracle, and the grep finds no placeholder.
2. `printf '0 0 10000 10000 120 160\n' | proofs/.lake/build/bin/oracle pageview` prints `0 0 120 160`.
3. The Overview-exit fixture gives `C = 600` in the last dump of its output, and column 2 appears in that dump's `V` list:
   - input: `vw=1200 gap=0 minW=1 cm=0`, three columns `Fixed(600)` with panes 1, 2, 3, `focused=0 cam=0 mt=0`
   - commands: `toggleOverview 45`, `toggleOverview 45`, `focusColumn 2`
   - Record the exact input line and output in the progress log.
4. All theorem names listed above exist (`rg -n 'theorem (closePane_wf|…|step_focused_visible)' proofs/Emaki/CarouselStrip.lean` shows 12 hits).


## Implementation

- Added `runPageview` and its CLI registration; Main.lean SHA-256 44e958f56e5c41606aeeba2ccd60b6e69a0d2cbd71db1e5cc2c5e462c9a3ef72 → 19250544791a47d02d0856450956c8aa7ca0e127fe536585bf84624359d23de6.
- Added `recenter` and `recenter_wf`; CarouselStrip.lean SHA-256 36c1320c9f63d13cdf79ed9de5e652f9369d7a25f10b98ab00eea9fc2acded91 → 2e7f515aea25a66d0770f3b16e07c4612206145a0621842466e5d5fb8d053536. Intermediate hash and intent are recorded in plan-local evidence.

## Verification

- `mise run formal:verify`: exit 0; complete log `tmp/pdfstrip-20261130/pdfstrip-02-lean-strip-oracle/formal-verify-current.log`. Last 20 lines:

```
mise rust@1.100.0 info: latest update on 2026-11-12 for version 1.100.0 (0ef1bc386 2026-11-09)
mise rust@1.100.0 info: component cargo is up to date
mise rust@1.100.0 info: component clippy is up to date
mise rust@1.100.0 info: component rust-docs is up to date
mise rust@1.100.0 info: component rust-std is up to date
mise rust@1.100.0 info: component rust-std for target wasm32-unknown-unknown is up to date
mise rust@1.100.0 info: component rustc is up to date
mise rust@1.100.0 info: component rustfmt is up to date
mise rust@1.100.0   1.100.0-aarch64-apple-darwin unchanged - rustc 1.100.0 (0ef1bc386 2026-11-09)
mise rust@1.100.0 info: checking for self-update (current version: 1.29.3)
mise rust@1.100.0 rustc 1.100.0 (0ef1bc386 2026-11-09)
mise ✓ rust@1.100.0  637ms
mise ████████████████ 1/1 · installed 1 tool in 637ms
[formal:verify] $ lake build Emaki oracle
✔ [80/90] Built Emaki.CarouselStrip (2.8s)
✔ [82/90] Built Emaki (389ms)
✔ [86/90] Built Emaki.CarouselStrip:c.o (1.0s)
✔ [87/90] Built Main (1.1s)
✔ [90/90] Built oracle:exe (303ms)
Build completed successfully (90 jobs).
```
- `printf '0 0 10000 10000 120 160\n' | proofs/.lake/build/bin/oracle pageview`: exit 0, output `0 0 120 160`.
- Required theorem-name search: exit 0 but only one of twelve names present (`recenter_wf`); criterion not satisfied.
- Overview fixture not run: strip handler and reducer do not yet exist.

Prior status: implementation incomplete (superseded by continuation below).


## Continuation — 2026-11-30

- Implemented all remaining operations, `StripCommand`, `step`, and all twelve required well-formedness/visibility proofs; added the `strip` oracle and complete line grammar, plus malformed-line handling for both families. Per-edit intentions and hashes are preserved in the evidence directory.
- Final SHA-256: `proofs/Emaki/CarouselStrip.lean` = `ae97cc4e016ebe41700e26aed0c5d48c70825da4f9661397833a49ed114fb351`; `proofs/Main.lean` = `90d1d26a190baa30a9be6259dbcd54886517de580e2bc8bfb0baaa84950d07d7`.
- `mise run formal:verify`: exit 0; full log `tmp/pdfstrip-20261130/pdfstrip-02-lean-strip-oracle/continuation-formal-final.log`:

```
[formal:verify] $ lake build Emaki oracle
✔ [80/90] Built Emaki.CarouselStrip (2.6s)
✔ [83/90] Built Emaki (204ms)
✔ [87/90] Built Main (431ms)
Build completed successfully (90 jobs).
```
- `printf '0 0 10000 10000 120 160\n' | proofs/.lake/build/bin/oracle pageview`: exit 0; output `0 0 120 160`.
- `rg -n 'theorem (closePane_wf|focusColumn_wf|focusPaneStep_wf|cycleWidthPreset_wf|toggleMaximize_wf|setCenterMode_wf|toggleOverview_wf|setCameraX_wf|openAdjacent_wf|recenter_wf|step_wf|step_focused_visible)' proofs/Emaki/CarouselStrip.lean`: exit 0; twelve matches.
- Overview fixture, `printf '<input>\n' | proofs/.lake/build/bin/oracle strip`: exit 0.
  - Exact input: `1200 0 1 0 3 1 1 0 1 600 0 0 1 2 0 1 600 0 0 1 3 0 1 600 0 0 0 0 0 0 3 11 45 0 0 0 11 45 0 0 0 3 2 0 0 0`
  - Exact output: `0 0 0 1 45 3 1 1 0 1 600 0 0 1 2 0 1 600 0 0 1 3 0 1 600 0 0 V 2 0 1 ; 0 0 0 0 0 3 1 1 0 1 600 0 0 1 2 0 1 600 0 0 1 3 0 1 600 0 0 V 2 0 1 ; 2 600 0 0 0 3 1 1 0 1 600 0 0 1 2 0 1 600 0 0 1 3 0 1 600 0 0 V 2 1 2`
- `python3 tmp/pdfstrip-20261130/pdfstrip-02-lean-strip-oracle/continuation-oracle-check.py`: exit 0; seven behavioral checks passed, zero failed, including malformed lines, fixed-width cycling, closing the last pane and unknown opcode.

STATUS: done — implementation and plan-local verification complete; independent review and finalization pending.
