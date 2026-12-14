# Heightmap Port Review (`odin/heightmap`)

## Verdict: **APPROVED**

**All independent verification checks pass on the current files, and all prior findings (Medium, Low, and Info) are resolved.**

- All 23 Odin tests pass with zero leaks and zero bad frees under default, `-o:speed`, and `-disable-assert` builds.
- `odin check odin/heightmap -no-entry-point -vet` is clean.
- `tests/heightmap_guards/check.py` confirms all 5 fatal `ensure` guards (`zero`, `nan`, `reinit`, `self`, `occupied`) trap in isolated `-disable-assert` processes.
- `odin/heightmap/proofs/Heightmap.lean` passes the Raven Lean proof and axiom audit (`166 declarations, 73 theorems`, standard axioms only).
- `sh tests/heightmap_oracle/check.sh` confirms all 220 xorshift64 oracle rows match the executed Lean 4 model byte-for-byte.
- `mise run test:heightmap` exits `0` end-to-end across all four stages.

No code was edited during this review. Only two non-blocking `[Info]` documentation notes remain (see below).

---

## Independent Verification Evidence

Toolchain verified:
- Odin: `dev-2026-12-nightly:709b1cf` (`/Users/taco/.local/share/mise/installs/odin/dev-2026-12/odin`)
- Lean: `4.36.0` (`/Users/taco/.local/share/mise/installs/github-leanprover-lean4/4.36.0/.mise-bins/lean`)

All checks were run in the foreground to terminal exit against the current files on disk, with complete logs preserved under `.raven/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Static check / vet | `odin check odin/heightmap -no-entry-point -vet` | `0` | Clean (no warnings/errors) | `.raven/review3-heightmap-vet.log` |
| Odin unit & property tests | `odin test odin/heightmap -out:.raven/heightmap-test` | `0` | 23/23 passed, 0 leaks, 0 bad frees | `.raven/review3-heightmap-test.log` |
| Odin tests (`-o:speed`) | `odin test odin/heightmap -out:.raven/heightmap-test-speed -o:speed` | `0` | 23/23 passed; arm64 disassembly of `_heightmap::line_at_height` in `.raven/review3-oracle-speed` confirms separate `fmul` + `fadd` (no `fmadd`/`fmsub` contraction) | `.raven/review3-heightmap-test-speed.log` |
| Odin tests (`-disable-assert`) | `odin test odin/heightmap -out:.raven/heightmap-test-noassert -disable-assert` | `0` | 23/23 passed (`ensure` guards remain active) | `.raven/review3-heightmap-test-noassert.log` |
| Fatal precondition guards | `python tests/heightmap_guards/check.py` | `0` | All 5 cases (`zero`, `nan`, `reinit`, `self`, `occupied`) trapped as expected under `-disable-assert` | `.raven/review3-heightmap-guards.log` |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/heightmap/proofs/Heightmap.lean` | `0` | `axiom audit ok: odin/heightmap/proofs/Heightmap.lean (166 declarations, 73 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/review3-raven-lean-prove.log` |
| 220-row Lean oracle diff | `sh tests/heightmap_oracle/check.sh` | `0` | `All 220 heightmap rows agree with Lean` | `.raven/review3-heightmap-oracle.log` |
| Full mise heightmap task | `mise run test:heightmap` | `0` | All 4 stages passed (23/23 tests, 5 guard checks, Lean axiom audit, 220 oracle rows) in 11.77s | `.raven/review3-mise-test-heightmap.log` |

---

## Status of Prior Review Findings

| Prior Finding | Status | Resolution Notes |
| --- | --- | --- |
| **[Medium] 1.** Check allocation errors on `map` insertion in `set_blocks` and `set_text_heights` | **RESOLVED** | `set_blocks` (`heightmap.odin:173-176`) now uses `_, v, _, err := map_entry(&agg, e.line)` with `ensure(err == nil, ...)`, preserving `+0.0` zero-initialization of new slots (verified against Odin `base/runtime/core_builtin.odin:1855-1865`). `set_text_heights` (`heightmap.odin:238-239`) now uses `_, err := map_insert(&agg, e.line, e.height)` with `ensure(err == nil, ...)`. |
| **[Low] 2.** Correct `tests.md` unreachability claim for `NaN` `total_height` and add coverage | **RESOLVED** | Added `test_opposite_infinite_height_terms` (`heightmap_test.odin:816-827`) verifying `H = 3.4e38`, `N = 2`, overrides `(0, 1), (1, 1)` produce `NaN` `total_height`, `max_scroll == 0`, and `clamp_scroll == 0`. `tests.md:25-26` updated accordingly. |
| **[Low] 3.** Update `tests.md` and `implementation.md` with final verification exit statuses and `.raven/` log paths | **RESOLVED** | Both files removed `UNVERIFIED` wording; `tests.md:30-39` records exit status `0` and local log paths (`.raven/height-vet.log`, `.raven/height-speed.log`, `.raven/height-noassert.log`, `.raven/emaki-integrated.log`), all verified present on disk. |
| **[Info] 4.** Minor proof comment cleanup (`src/layout/heightmap.ts` in `proofs/Heightmap.lean:3,23`) | **RESOLVED** | `odin/heightmap/proofs/Heightmap.lean:3,23` now reference `odin/heightmap`. |
| *(Earlier Pass)* Guard `init`/`clone` against live/aliased destinations; eliminate dead capacity; reconcile batch-setter complexity | **RESOLVED** | `init`/`clone` guards are enforced by `ensure` and verified out-of-process by `tests/heightmap_guards/check.py`; `commit`/`set_line_count` install exact-capacity copies (`test_no_dead_capacity`); batch setters run in expected `O(B + M + K log(K+1))` time and `O(B + K)` working storage. |

---

## Review Summary: Source Parity, Contract, Ownership & Tests

- **Rust parity (`6937479:crates/emaki-core/src/heightmap.rs`)**:
  - All 20 exported procedures match Rust observable behavior, binary32 evaluation grouping, NaN/±Inf/signed-zero semantics, and revision rules.
  - `set_blocks` validates `spacing_ok` (`is_finite(x) && !(x < 0)`), accumulates `above`/`below` separately per line in input order from `+0.0`, preserves old custom text heights, ignores incoming text fields, and drops all-zero rows without overrides.
  - `set_text_heights` preserves nonzero widget spacing, rejects out-of-bounds/nonfinite/`<= 0`/`<= EPSILON` heights without overwriting earlier valid duplicates, and retains the last valid duplicate per line.
  - `line_start`, `line_top`, `total_height`, `line_at_height`, `max_scroll`, `clamp_scroll`, and `visible_range` match Rust branching, saturating float-to-uint conversion (`saturating_uint`), `f32::max` NaN handling (`fmax`), and non-contracted binary32 arithmetic (confirmed via `-o:speed` arm64 disassembly).
- **Formal contract (`design.md`, `proofs/Heightmap.lean`)**:
  - `proofs/Heightmap.lean` matches `6937479:proofs/Emaki/Heightmap.lean` (plus 5 port-obligation lemmas) and passes Raven's axiom audit with only `propext`, `Classical.choice`, and `Quot.sound`.
  - Direct Lean differential harness (`tests/heightmap_oracle/check.sh`, `main.odin`, `Oracle.lean`) faithfully replays the Rust `history_heightmap.rs` xorshift64 sequence and `Main.lean:runHeightmap` wire format across all 220 rows with zero diffs.
- **Memory ownership & fail-fast allocation**:
  - Single-owner lifecycle (`init` / `destroy` / `clone`) is guarded with always-on `ensure` checks against re-initialization, self-clone, and live clone destinations, and verified under `-disable-assert` via `tests/heightmap_guards/check.py`.
  - Every `[dynamic]` allocation (`make_dyn`) checks size overflow and `Allocator_Error`; every `map` insertion (`map_entry`, `map_insert`) checks `Allocator_Error`.
  - Temporary maps/arrays are freed via `defer delete(...)`; `commit` and `set_line_count` build exact-capacity replacement arrays before deleting old storage, keeping input slices aliasing `hm.blocks[:]` safe and avoiding retained dead capacity.
  - All 23 Odin tests report 0 leaks and 0 bad frees under both `mem.Tracking_Allocator` and Odin's built-in test memory tracker.

---

## Non-Blocking Notes (Informational Only)

1. **[Info] Minor stale sentence in `odin/heightmap/implementation.md:41-42`**: States *"Guards are not tested by trapping, because a failed `ensure` ends the test process"*, whereas line 77 and `tests.md:27-28` correctly note that all five fatal guards are now tested out-of-process by `tests/heightmap_guards`.
2. **[Info] Partial test list in `odin/heightmap/implementation.md:56-70`**: Lists 18 of the 23 Odin tests; the 5 tests added in the second and third passes (`test_nonfinite_and_signed_zero_queries`, `test_non_dyadic_and_extrapolation`, `test_shrink_without_drops_bumps_revision`, `test_epsilon_neighbors_below`, `test_opposite_infinite_height_terms`) are documented in `tests.md:19-26` but not appended to `implementation.md`.
