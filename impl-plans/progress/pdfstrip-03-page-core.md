# pdfstrip-03-page-core progress

## Acceptance Criteria (verbatim)
1. `mise run check-pkg emaki-page-core` exits 0.
2. Filtered tests pass: `mise x -- cargo nextest run -p emaki-page-core`. This is the only cargo invocation, and it runs through `mise x`.
3. Run `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-page-core --no-capture` against the oracle binary that plan 02 built in wave 1 (`proofs/.lake/build/bin/oracle`). The log must contain `lean_oracle: COMPARED family=pageview` with `mismatches=0` and no `SKIPPED`. Do **not** run `mise run formal:verify`: Lean builds are serialized to plans 02 and 15, so that parallel workers never run `lake` concurrently. If the binary is missing, record the result as blocked.
4. `crates/emaki-page-core/Cargo.toml` still has only the `emaki-core` dependency.
5. Every `.rs` file is under 1000 lines.

## Implementation
2026-11-30: Implemented page coordinate projection, validated quantization, data model, lasso selection using emaki-core, search, embed parsing and pageview differential tests. Per-edit before/after content, hashes and intentions are in `tmp/pdfstrip-20261130/pdfstrip-03-page-core/`. Build output and sccache were isolated in `/tmp/emaki-pdfstrip-03-target` and `/tmp/emaki-pdfstrip-03-sccache`. No tool installation performed. Lean proves projection bounds and positive-area preservation; Rust behavior is differential-tested against the plan-02 binary, not proved.

## Verification on shared tree
- `mise run check-pkg emaki-page-core`: exit 0, `check-current.log`.
- `mise x -- cargo nextest run -p emaki-page-core`: exit 0, 8 passed, 0 skipped, `nextest-current.log`.
- `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-page-core --no-capture`: exit 0, 8 passed, 0 skipped; `lean_oracle: COMPARED family=pageview cases=260 mismatches=0`, `oracle-current.log`.
- `mise x -- cargo clippy -p emaki-page-core --all-targets -- -D warnings`: exit 0, `clippy-current.log`.
- Commands above used `CARGO_TARGET_DIR=/tmp/emaki-pdfstrip-03-target SCCACHE_DIR=/tmp/emaki-pdfstrip-03-sccache`.
- Manifest inspection: only emaki-core dependency. Largest owned Rust file 232 lines.
- Initial scoped clippy found two style errors; fixed and reran successfully (`clippy-attempt.log`, `clippy-current.log`).

Serial post-wave workspace verification and formal review remain owned by subsequent workflow steps.

STATUS: done — assigned implementation and owner-scoped gates complete.

## Final log tails

### check-current.log

```text
[check-pkg] $ cargo check --all-targets -p "$usage_pkg"

```

### nextest-current.log

```text
────────────
 Nextest run ID f49a839f-7cf4-43bf-8202-5767158f7122 with nextest profile: default
    Starting 8 tests across 2 binaries
────────────
     Summary [   0.026s] 8 tests run: 8 passed, 0 skipped

```

### oracle-current.log

```text
        PASS [   0.025s] (6/8) emaki-page-core selection::tests::cjk_sentence
       START [         ] (7/8) emaki-page-core selection::tests::selection_spans_and_images

running 1 test
test selection::tests::selection_spans_and_images ... ok

test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 6 filtered out; finished in 0.00s

        PASS [   0.013s] (7/8) emaki-page-core selection::tests::selection_spans_and_images
       START [         ] (8/8) emaki-page-core::lean_oracle pageview

running 1 test
lean_oracle: COMPARED family=pageview cases=260 mismatches=0
test pageview ... ok

test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.01s

        PASS [   0.021s] (8/8) emaki-page-core::lean_oracle pageview
────────────
     Summary [   0.123s] 8 tests run: 8 passed, 0 skipped

```

### clippy-current.log

```text

```

## Final source SHA-256

```text
9b6e047090c575f681c68d4552b6f55489b6c9b0140b85dc4de48f34e1b44481  crates/emaki-page-core/src/lib.rs
086ee0656d07bb221492a292bba803991a06af849a2538b1948b5658371441a3  crates/emaki-page-core/src/coords.rs
84e7878e1bcc9860b79cbcd4af663f61f872334303499fc44483483619d1d435  crates/emaki-page-core/src/model.rs
041158fb70441e8422fed083ffc6376df50d7fc81bd31f458faf1fed5b08debc  crates/emaki-page-core/src/selection.rs
7d94b1b68591f126b7afcfda1094570b87aea9955d0bc2111ac3a3bfdb48d7cb  crates/emaki-page-core/src/search.rs
64e47fdcc92bf11a23ea7b36e5f0285b90b44e1924a1aed88d526f9af6d9b223  crates/emaki-page-core/src/embed_spec.rs
80aad304860619a7ae244dfbba0f903c521299737e7f90c9504a12364a3ec69e  crates/emaki-page-core/tests/lean_oracle.rs
```

STATUS: done — owner-scoped gates passed; serial integration review pending.
