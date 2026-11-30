# gpui-port-06-lean-oracle

- **planId**: `gpui-port-06-lean-oracle` · **planPath**: `impl-plans/active/gpui-port-06-lean-oracle.md`
- **Wave**: 3 (continuation session-995, after amendment round 1) · **dependsOn**: `gpui-port-11-code-editor-part` (format.rs ordering, see the Amendment) and `gpui-port-03-core-rich-media`, because it shares `rich.rs`, `rich/` and `canvas.rs`, so it never writes in the same wave as plan 03. Accepted dependencies: `gpui-port-01-core-file-splits`, `gpui-port-02-core-lasso-stream`. It runs in parallel with plans 10–13, none of which write `emaki-core` files in this plan's sharedPaths. **Plan 15's V1 gate also scans `proofs/Main.lean` for placeholders** (design §6), so do not leave `sorry`/`admit`/`native_decide`/`axiom` in `Main.lean`.
- **Design**: §2 (Oracle-compared column), §3.3 (byte ↔ char conversion), §3.8 (oracle protocol, COMPARED/SKIPPED lines, `EMAKI_REQUIRE_ORACLE`, minimum cases), §6 V1/V3. Lean-first rule: AGENTS.md.

## Intent & Context
TASK-003b. Extend the existing `lean_exe oracle` (`proofs/lakefile.toml`, root `proofs/Main.lean`) with 12 new line-protocol subcommands. Add `crates/emaki-core/tests/lean_oracle.rs`, which differentially compares `emaki-core` against the oracle binary at `proofs/.lake/build/bin/oracle`, built by `mise run formal:verify`. Fix any parity mismatches in Rust (the Lean spec is the source of truth unless it is demonstrably wrong; then change Lean first and re-run `formal:verify`).

## Non-goals
- Do not change existing terminal subcommands (`gen run atlas segments shade wire pad`); `test/term/oracle.test.ts` depends on them byte for byte.
- No new theorems. No `sorry`/`admit`/`native_decide`/`axiom`. No changes to `mise.toml` or `.config/nextest.toml`. No third-party crates.

## File-level changes
1. `proofs/Main.lean`:
   - Add handlers and `main` match arms for `doc`, `history`, `heightmap`, `decor`, `diff`, `vim`, `hop`, `format`, `rich`, `canvas`, `stream`, `lasso`. Each uses the existing `runLines` helper: one case per stdin line, one result line per case.
   - Text is encoded as space-separated Unicode scalar values (naturals), and lists are length-prefixed.
   - Above each handler, a doc comment states its exact input grammar and output grammar. This comment is the contract the Rust test implements.
   - Extend the `usage:` string.
   - Suggested coverage per family (it may be narrowed only if a Lean def is not executable, with the reason logged):
     - doc: `applyEdit`, `mapPos` (both `Assoc`), `Selection.clamp`, `Range.mapThrough`
     - history: a push/undo/redo/trim op script → final stack sizes and bytes
     - heightmap: `lineTop`, `lineAtHeight`, `visibleRange`, `clampScroll`
     - decor: `mapMark`, `combineOpacity`
     - diff: `applyDiff`, `alignHunk`
     - vim: `cursorShapeOf`, `clampNormalCol`, escape/blur transitions
     - hop: `feedKeys` over label sets
     - format: `trimTrailingWs`
     - rich: `clampMetrics`, `clampBlockLayout`, `mapRichSpan`
     - canvas: `BBox.fromCorners`, `Camera.clamp`, `Camera.screenToWorld`, `hitTest`
     - stream: a Chat op script (`editComposer`, `submitComposer`, `startAssistantStream`, `appendStreamById`, `finishStreamById`, `navigateHistory`) → final state
     - lasso: `filterHits`, where the case line carries the per-target overlap decisions computed by Rust, plus `extractMediaIds`, `expandBlockHit`/`expandToSentence`
2. `crates/emaki-core/tests/lean_oracle.rs` (new; split into `tests/lean_oracle/<family>.rs` modules via `#[path]` or a `tests/lean_oracle/main.rs` layout if it nears 1000 lines; std only):
   - Locate `env!("CARGO_MANIFEST_DIR")/../../proofs/.lake/build/bin/oracle`.
   - One `#[test]` per family. Each spawns the oracle with that subcommand, writes the whole batch to stdin, reads stdout, and compares line by line.
   - Inputs: fixed-seed xorshift generation (at least 200 generated cases per family) plus fixtures (emoji, CJK, `U+FFFC`, empty doc, boundary positions). On mismatch, report the family, seed, case index, input, and expected vs actual.
   - On success, print to **stdout** `lean_oracle: COMPARED family=<f> cases=<n> mismatches=0`. Fail if `n` is below the family minimum.
   - **Binary absent**: if `EMAKI_REQUIRE_ORACLE=1`, the test fails. Otherwise print to stderr `lean_oracle: SKIPPED family=<f> — proofs/.lake/build/bin/oracle not found; run 'mise run formal:verify'` and pass.
   - In both modes, a non-zero oracle exit or a line-count mismatch is a failure.
3. Parity fixes (sharedPaths): edit only the core module whose behaviour diverges from Lean, with a regression unit test next to the fix. Log each fix as `family / Lean def / Rust fn / cause / fix`. Canvas uses `f32`: generate integer-valued coordinates that are exactly representable, and compare against the Lean results.

## Patterns to imitate
- `proofs/Main.lean:runWire`/`runLines` (line handler shape), `main` arm list; Rust tests in `crates/emaki-core/src/doc.rs` tests.

## Pitfalls
- Byte vs char: convert Rust byte offsets to char indices before comparing (design §3.3).
- Lean `String.toNat!` panics on bad input. Generate well-formed lines only.
- Keep the oracle deterministic: no randomness on the Lean side.
- Printing COMPARED is only valid after **all** comparisons in that test succeeded.
- `std::process::Command` spawning: write stdin in a thread or close it before reading stdout, to avoid a pipe deadlock on large batches.
- Do not touch `editor.rs` (plan 07 owns additive changes) or `protocol.rs` (plan 05).
- Parity fixes must **not change public signatures** of `lasso`, `stream`, `rich` or `canvas`. Plans 05 and 07 compile against them in the same wave. Fix behaviour only. If a signature change is unavoidable, log a blocker for serial repair instead of making it.

## Tests (input → expected)
- With the binary present: all 12 families print COMPARED with cases ≥ minimum and mismatches=0.
- Without the binary: the ordinary run passes with SKIPPED lines on stderr; with `EMAKI_REQUIRE_ORACLE=1` every family test fails.
- Each parity fix has a regression unit test in its module.

## Verification (each must exit 0, except the noted negative check)
- `mise run formal:verify` → builds `Emaki` and `oracle`; placeholder grep clean (V1).
- `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-core --test lean_oracle --no-capture` → 12 `COMPARED` lines, no `SKIPPED` line. Save the complete log path in the progress log.
- Negative check: temporarily point to a missing path via env override `EMAKI_ORACLE_PATH` (support this override in the test). With `EMAKI_REQUIRE_ORACLE=1` it must fail (non-zero exit is expected); without it, it must pass with SKIPPED.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-core/tests/*.rs` plus every core file this plan edited for parity → no diff (blocking).
- `mise x -- cargo nextest run -p emaki-core -E 'test(/doc|history|heightmap|decor|diff|hop|format|canvas|vim|lasso|stream|rich/)'` → parity regression tests pass (blocking).
- `mise run clippy-core` → **advisory**. It blocks only on diagnostics in files this plan edited. Other files' diagnostics are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide result.

## Done criteria
- 12 families COMPARED with mismatches=0. V1 green. The progress log has hashes, the parity fix list and log paths.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 1)
- **Blocker resolved**: `mise run formal:verify` runs `lake build Emaki oracle` in `proofs/` and writes the canonical output, including `proofs/.lake/build/bin/oracle`, to `proofs/.lake/build`. That path is gitignored by `proofs/.gitignore: /.lake/` and holds about 330 files. `proofs/.lake/build` is now in this plan's `writePaths` and `artifactRoots`, so it is tracked as a digest/count manifest, not as source. Write to it only through `mise run formal:verify`, and never edit files inside it by hand.
- **Cargo output**: the nextest commands write to the shared generated cache `target/`, which plan 08 owns as an artifactRoot in this run. Write to it only through mise tasks, and never set `CARGO_TARGET_DIR`.
- **Ordering**: this plan now `dependsOn` `gpui-port-11-code-editor-part` as well as plan 03. Plan 11 adds the additive `FormatDiagnostic` / `format_document_checked` API to `crates/emaki-core/src/format.rs`. Any Lean-parity edit this plan makes to `format.rs` must keep that API and its tests intact. The format oracle family compares `format_document` (and `format_json`), not the checked wrapper.
- No other change. Grammar, oracle subcommands, the 12 families, the COMPARED/SKIPPED rules and V1/V3 verification are unchanged. Remember that plan 15's V1 also runs the `rg` placeholder scan over `proofs/Main.lean`.

## Progress Log
(worker appends here)
