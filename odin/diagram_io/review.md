# Diagram JSONL Persistence Review (`odin/diagram_io`) — Round 2

## Verdict: **APPROVED**

All three blocking findings from Round 1 have been fixed, covered by minimized regressions, and independently verified against compiled Rust `emaki-diagram-core` (`serde 1.0.230`, `serde_json 1.0.157`, `zmij 1.0.23`), Odin `-vet` builds (default, `-o:speed`, `-disable-assert`), Lean formal proofs, and `Tracking_Allocator` fault-injection sweeps.

- `odin check odin/diagram_io -no-entry-point -vet` is clean (0 errors, 0 warnings).
- All **35/35** native Odin tests pass across default, `-o:speed`, and `-disable-assert` builds with **0 leaks and 0 bad frees** (including the new Round 2 regressions in `regression_test.odin` and `jsonl_test.odin`).
- `mise run test:diagram-io` exits `0` (35/35 Odin tests + `.raven/raven lean prove odin/diagram_io/Jsonl.lean` passing `axiom audit ok: 259 declarations, 113 theorems`, standard axioms only, 0 `sorry`).
- `mise run parity:diagram-jsonl` exits `0` (`Matched Rust JSONL twice, 258 input records, 37161 output bytes`).
- **143/143** differential cases run against the compiled `.raven/diagram-io-oracle` binary (`oracle10`: 10/10, `probe1`: 54/54, `probe2`: 32/32, `probe3`: 30/30, `extra_exp`: 17/17) match Rust with **0 mismatches** across accept/reject decisions, canonical output bytes, line numbers, field flags, and diagnostic text.
- Both Round 1 fault/UTF-8 probes (`p4b` and expanded `p4_r2` with `Tracking_Allocator`) pass with `swallowed=0 leaks=0 failures=0`.

No source, test, proof, script, `mise.toml`, or sibling files were modified during this review (only `odin/diagram_io/review.md` and verification logs/probes under `.raven/` were written).

---

## Round 1 Blocking Findings Recheck

### 1. [High] Silent OOM swallowing in `members_make` during serialization (`encode.odin`) — **RESOLVED**

- **Fix verified**: `members_make` (`odin/diagram_io/encode.odin:56-64`) now returns `(ms: Members, ok: bool)`, skips allocation when `hint <= 0` (setting `ms.allocator = w.ra`), reports `w_oom(w)` when `make` fails, and is checked and propagated at all 12 call sites (`encode.odin:144, 187, 199, 206, 220, 232, 243, 279, 302, 331, 510, 697`).
- **Regression verified**: `odin/diagram_io/regression_test.odin:14-63` (`serialize_member_presize_fault_sweep`) exercises a header extra, an element with 3 `adj` entries and empty `edit.Visual_Style{}`, and a connector with empty `heads` under a sticky fail-at-`N` `Tracking_Allocator` sweep, asserting `!fault.hit` on `ok`, `Status.Out_Of_Memory` + non-empty owned diagnostic + empty text on failure, and 0 leaks / 0 bad frees.
- **Independent verification**:
  - Original Round 1 reproduction (`.raven/review-r2-probe/p4b`, `nadj=1..60`, 5,000-byte header extra) now reports `swallowed_count=0` (`.raven/review-r2-diagram-io-probe4b.log`).
  - Expanded Round 2 `Tracking_Allocator` fault sweep (`.raven/review-r2-probe/p4_r2_bin`, `nadj=1..60` + empty `style` + connector with empty `heads` + unknown record) reports `swallowed=0 leaks=0 failures=0` (`.raven/review-r2-diagram-io-probe4-r2.log`).
  - Static audit of all `make`, `append`, and `mem.alloc_bytes` sites across `value.odin`, `decode.odin`, `encode.odin`, and `jsonl.odin` confirms no remaining unchecked non-zero allocations.

### 2. [Medium] `enc_opaque` omits UTF-8 validation on `Opaque.bytes` (`encode.odin`) — **RESOLVED**

- **Fix verified**: `enc_opaque` (`odin/diagram_io/encode.odin:83-85`) now validates `utf8.valid_string(string(o.bytes))` up front before parsing and fails with `w_fail(w, .Invalid_Input, "opaque value of \`", field, "\` is not valid UTF-8")`.
- **Regression verified**: `odin/diagram_io/jsonl_test.odin:459-468` (`serialize_rejects_unwritable_documents`) tests invalid UTF-8 (`0xFF`) inside an overwritten duplicate key (`{"a":"\xff","a":"ok"}`) and asserts `!dup_out.ok`, `Status.Invalid_Input`, and empty output.
- **Independent verification**: `.raven/review-r2-diagram-io-probe4-r2.log` confirms `enc_opaque` rejects raw `0xFF`, overlong `0xC0 0xAF`, UTF-8 surrogate `0xED 0xA0 0x80`, above-`U+10FFFF` (`0xF4 0x90 0x80 0x80`), and truncated 3-byte sequences (`0xE2 0x82`) inside overwritten duplicate keys with `Status.Invalid_Input` and 0 leaks / 0 bad frees, while still accepting valid `U+FFFD` (`0xEF 0xBF 0xBD`).

### 3. [Medium] Diagnostic parity mismatches against Rust `serde_json 1.0.157` — **RESOLVED**

- **Fixes verified**:
  1. `describe` (`odin/diagram_io/decode.odin:101`) now emits `"null"` instead of `"unit value"`; `jsonl_test.odin:313` updated to match Rust.
  2. `describe` (`odin/diagram_io/decode.odin:116`) now formats `Float` via `buf_f64` and the now-unused `buf_f64_display` helper was removed from `value.odin`; `jsonl_test.odin:218-222` updated/expanded for `1.0`, `-0.0`, `1e-7`, `1.5e20` (`1.5e+20`), and `-9223372036854775809` (`-9.223372036854776e+18`).
  3. `parse_exponent` (`odin/diagram_io/value.odin:729-732`) now mirrors `parse_decimal`: returns `p_peek_err(p, .Invalid_Number)` on non-digit bytes and `p_peek_err(p, .Eof_Value)` at EOF; 5 regression cases added at `jsonl_test.odin:150-154`.
- **Independent verification**:
  - All 18 Round 1 diagnostic diffs across `probe1` (6), `probe2` (10), and `probe3` (2) now report **0 mismatches** (`54/54`, `32/32`, `30/30`).
  - An additional 17-case exponent/decimal/minus probe (`extra_exp`, including all 5 new `jsonl_test.odin` cases plus `1e+`, `1e-`, `1.2e`, `1.2e+`, `1.2e-`, `1.2e}`, `1.2e+}`, `1.2e-}`, `1.}`, `1.`, `-`, `-}`) reports **17/17, 0 mismatches** against compiled Rust `emaki-diagram-core` (`.raven/review-r2-diagram-io-extra-exp.log`).

---

## Independent Verification Evidence (Round 2)

All commands were run in the foreground from the repository root to terminal exit, with complete logs under `.raven/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Static check / vet | `mise exec -- odin check odin/diagram_io -no-entry-point -vet` | `0` | Clean (0 errors, 0 warnings) | `.raven/review-r2-diagram-io-check.log` |
| Odin tests (default, `-vet`) | `mise exec -- odin test odin/diagram_io -vet -out:.raven/review-r2-diagram-io-tests` | `0` | 35/35 passed (`1.036ms`), 0 leaks, 0 bad frees | `.raven/review-r2-diagram-io-test.log` |
| Odin tests (`-o:speed`, `-vet`) | `mise exec -- odin test odin/diagram_io -vet -o:speed -out:.raven/review-r2-diagram-io-tests-speed` | `0` | 35/35 passed (`434µs`), 0 leaks, 0 bad frees | `.raven/review-r2-diagram-io-test-speed.log` |
| Odin tests (`-disable-assert`, `-vet`) | `mise exec -- odin test odin/diagram_io -vet -disable-assert -out:.raven/review-r2-diagram-io-tests-noassert` | `0` | 35/35 passed (`1.687ms`), 0 leaks, 0 bad frees | `.raven/review-r2-diagram-io-test-noassert.log` |
| Coordinator package task (tests + Lean proof) | `mise run test:diagram-io` | `0` | 35/35 Odin tests (`2.794ms`) + Lean `axiom audit ok` (`259 declarations, 113 theorems`, standard axioms only, `23.96s`) | `.raven/review-r2-diagram-io-mise-task.log` |
| Existing JSONL differential parity | `mise run parity:diagram-jsonl` | `0` | `Matched Rust JSONL twice, 258 input records, 37161 output bytes` | `.raven/review-r2-diagram-io-parity-jsonl.log` |
| Rust oracle corpus (10 cases) | `.raven/review-r2-probe/oracle10` | `0` | `TOTAL: 10 cases, 0 mismatches` | `.raven/review-r2-diagram-io-oracle10.log` |
| Differential probe 1 (54 cases) | `.raven/review-r2-probe/probe1` | `0` | `TOTAL: 54 cases, 0 mismatches` | `.raven/review-r2-diagram-io-probe1.log` |
| Differential probe 2 (32 cases) | `.raven/review-r2-probe/probe2` | `0` | `TOTAL: 32 cases, 0 mismatches` | `.raven/review-r2-diagram-io-probe2.log` |
| Differential probe 3 (30 cases) | `.raven/review-r2-probe/probe3` | `0` | `TOTAL: 30 cases, 0 mismatches` | `.raven/review-r2-diagram-io-probe3.log` |
| Extra exponent/decimal/minus probe (17 cases) | `.raven/review-r2-probe/extra_exp` | `0` | `TOTAL: 17 cases, 0 mismatches` | `.raven/review-r2-diagram-io-extra-exp.log` |
| Original Finding #1 OOM swallow probe | `.raven/review-r2-probe/p4b` | `0` | `swallowed_count=0` | `.raven/review-r2-diagram-io-probe4b.log` |
| Expanded Finding #1 + #2 UTF-8 & `Tracking_Allocator` fault sweep | `.raven/review-r2-probe/p4_r2_bin` | `0` | All 5 invalid UTF-8 opaque cases rejected (`Invalid_Input`), `valid_fffd` accepted; `swallowed=0 leaks=0 failures=0` | `.raven/review-r2-diagram-io-probe4-r2.log` |

---

## Verification Scope: Proven vs. Tested vs. Assumptions

- **Verified by formal proof (`odin/diagram_io/Jsonl.lean`, unchanged in Round 2, re-verified via `mise run test:diagram-io`)**:
  - `nonblank` (`nonblank_ge`, `nonblank_sorted`, `nonblank_sound`, `nonblank_complete`, `nonblank_count`): strictly increasing 1-based line numbers matching non-blank rows with full prefix accounting.
  - `scan` (`classify_count`, `scan_ok`, `scan_ok_initial`, `scan_dup`, `scan_missing_of_no_doc`, `no_doc_of_scan_missing`): unique header on success, exact source-order queue, duplicate header reported at the second header row, missing sentinel iff no header.
  - `foldl_step`: per-kind append equals inline prefix plus stable source-order filter.
  - `encodeScalar` / `decodeScalar` / `encodeString` / `decodeN` (`decode_encode`, `decodeN_encode`, `encodeScalar_no_newline`, `encodeString_no_newline`, `lfCount_framed`, `encoded_bodies_one_line`): exact scalar/list round-trip with arbitrary suffix, no raw LF/CR in encoded bodies, exact one-LF-per-record framing.
  - `hiSur` / `loSur` / `combine` / `decodePair` (`hiSur_range`, `loSur_range`, `combine_split`, `decodePair_split`, `decodePair_rejects_reversed`): legal UTF-16 split ranges and exact recombination.
  - Standard axioms only (`propext`, `Classical.choice`, `Quot.sound`); 0 `sorry`.
- **Verified differentially against compiled Rust baseline**:
  - All 10 `.raven/diagram-io-oracle/corpus/*.jsonl` cases, 258-record `parity:diagram-jsonl` fixture (two passes), and 133 additional probe cases (116 Round 1 edge cases + 17 Round 2 exponent/decimal/minus edge cases) — **100% parity** on accept/reject, output bytes, line numbers, field flags, and error diagnostics.
- **Verified by native Odin tests (35 tests)**:
  - Rust regressions, line/error precedence, duplicate keys, number & float spelling, escapes/surrogates, defaults & scene fill, unknown records, 127/128 container depth boundary, UTF-8 & unwritable document rejection (including non-UTF-8 duplicate opaque keys), borrow-only input overwrite, double-destroy idempotence, edit/undo/redo/serialize/reload via public `diagram_edit` API, duplicate-ID clone vs. `session_init` rejection, and fail-at-`N` `Tracking_Allocator` sweeps across parse, parse-error, serialize, member pre-size (`regression_test.odin`), and save-error paths (0 leaks, 0 bad frees).
- **Outside formal proof (covered by tests/oracle)**: UTF-8 byte encoding, JSON grammar/number parsing, IEEE-754 arithmetic/formatting, sorting, depth limits, memory safety, and allocator unwinding.
- **Boundary / isolation check**: `git diff --stat odin/diagram_edit odin/diagram` is empty; no sibling packages were modified.

---

## Remaining Non-Blocking Observations (Low)

These were explicitly deferred as non-blocking in Round 2 and do not affect correctness or block approval:

1. **Refresh stale status/header docs**: `odin/diagram_io/oracle_cases_test.odin:2-3` still notes the table is hand-derived (though all 10 cases match the compiled Rust oracle byte-for-byte), and `odin/diagram_io/implementation.md` + `odin/diagram_io/tests.md` still carry `NOTHING HAS BEEN COMPILED OR RUN` / `NOT COMPILED, NOT RUN` status notes from the sandboxed implement/test turns.
2. **Dead `Syn_Code.Capacity` wiring**: `Syn_Code.Capacity` (`value.odin:220, 269`) is never emitted and neither `parse_fail_syntax` (`jsonl.odin:193-199`) nor `enc_opaque` (`encode.odin:89-95`) maps `.Capacity` to `Status.Capacity`.
3. **Unchecked enum indexing on serialize (`encode.odin:208, 312, 313, 334, 337`)**: `ROUTING_NAMES`, `AXIS_NAMES`, and `HEAD_NAMES` assume valid enum discriminants on caller-constructed `edit.Doc` structs.
4. **Companion lone-low-surrogate lemma in `Jsonl.lean:447-452`**: adding `¬ (0xD800 ≤ hi ∧ hi ≤ 0xDBFF) → decodePair hi lo = none` would match the doc comment directly.
5. **Coordinator boundary confirmation**: No `diagram_edit` model limitations block `emaki_diagram_io`; duplicate item IDs parse/clone/serialize cleanly while `edit.session_init` rejects them as `.Invalid_Input`, and Rust's empty-`style` omission on `StyleClass` is faithfully reproduced.
