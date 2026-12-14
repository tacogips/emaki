# Review: `odin/typography` (Typography Core, Family Parsing, Direction & Whitespace Normalization)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`crates/emaki-core/src/typography.rs`, `crates/emaki-core/src/lib.rs`, and `crates/emaki-gpui/src/fonts.rs`, inspected via `git show`)
- **Targets reviewed:** `odin/typography/design.md`, `odin/typography/typography.odin`, `odin/typography/unicode.odin`, `odin/typography/tables.odin`, `odin/typography/typography_test.odin`, `odin/typography/proofs/Typography.lean`, `odin/typography/implementation.md`, `odin/typography/tests.md`; cross-checked against `tests/typography_oracle/{check.py,reference.py,reference.rs,tables.rs,main.odin}`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `Lean 4.36.0`, `rustc 1.100.1` (Unicode `18.0.0`, macOS 64-bit)
- **Verdict:** **REQUEST CHANGES** — Production `odin/typography/{typography,unicode,tables}.odin` has **zero** functional, binary32, UTF-8, or memory-ownership defects, and every automated verification gate passes when executed independently in the foreground: `odin check -vet`, **22/22** Odin tests across `-vet`, `-vet -o:speed`, and `-disable-assert` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, 0 leaks, 0 bad frees), Raven Lean axiom audit (`157` declarations, `75` theorems, standard axioms only), direct `lean` typecheck, the coordinator's compiled-Rust differential oracle (`tables.odin` byte-identical to Rust 1.100.1 Unicode 18.0.0; **108 styles and 12,174 strings** matched bit-for-bit in both `-o:none` and `-o:speed`), and an independent review edge differential (**9,216 binary32 style combinations** and **10 Cased+Case_Ignorable sigma/expansion family cases** matched Rust bit-for-bit, `0` FMA instructions in `objdump -d`). However, **two concrete Medium (blocking) proof-obligation defects** remain in `odin/typography/proofs/Typography.lean` against `design.md:222-236`:
  1. The normalization proof omits the independent maximal-run specification equivalence, the `canonical` predicate model, canonical-output preservation, identity on canonical inputs, full idempotence of `go`, and the bidirectional borrow-predicate soundness/completeness theorem (`canonical l = true ↔ go ... l = l`).
  2. The direction proof omits the independent prefix-depth visible-event projection and its equivalence with `scan`, while the progress proof leaves `step_no_overshoot` as a vacuous tautology (`hfit ⊢ hfit`) and omits an invalid-decoding immediate-termination model.

Five non-blocking Low follow-up items are also recorded below.

---

## Independent verification results

Although `implementation.md` and `tests.md` reported every gate as uncompiled/unrun from earlier sandboxed turns, all verification commands were executed independently in the foreground from the repository root with complete logs saved under `.raven/`. No source code, tests, Lean proofs, `mise.toml`, or files outside `odin/typography/review.md` (plus generated logs/binaries under `.raven/`) were modified.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`-vet`) | `mise exec -- odin check odin/typography -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/typography-check.log`) |
| Odin tests (`-vet`, strict mem) | `mise exec -- odin test odin/typography -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-tests` | `0` | **22/22 passed** in 94.475ms, 0 leaks, 0 bad frees (`.raven/typography-vet.log`) |
| Odin tests (`-vet -o:speed`, strict mem) | `mise exec -- odin test odin/typography -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-speed` | `0` | **22/22 passed** in 26.098ms, 0 leaks, 0 bad frees (`.raven/typography-speed.log`) |
| Odin tests (`-disable-assert`, strict mem) | `mise exec -- odin test odin/typography -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -disable-assert -out:.raven/typography-review-noassert` | `0` | **22/22 passed** in 33.77ms, 0 leaks, 0 bad frees (`.raven/typography-review-noassert.log`) |
| Lean proofs & Raven axiom audit | `mise exec -- .raven/raven lean prove odin/typography/proofs/Typography.lean` | `0` | `axiom audit ok: odin/typography/proofs/Typography.lean (157 declarations, 75 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/typography-proof.log`) |
| Lean direct typecheck | `mise exec -- lean odin/typography/proofs/Typography.lean` | `0` | Clean, 0 warnings/errors (`.raven/typography-review-lean-direct.log`) |
| Coordinator Rust differential oracle | `mise exec -- python3 -B tests/typography_oracle/check.py` | `0` | `tables.odin` byte-identical to Rust 1.100.1 Unicode `18.0.0`; matched Rust for **108 styles and 12,174 strings** in both `-o:none` and `-o:speed` (`.raven/typography-review-oracle.log`) |
| Independent review binary32 & sigma edge diff | Compiled Rust baseline (`typography.rs`) vs Odin `-o:speed` (`.raven/typography-review/edge_check.{rs,odin}`) | `0` | **9,216 binary32 style combinations** (adjacent clamp floats, ±0, subnormals, max finite, ±inf, qNaN/sNaN, overflow, underflow, pre-/post-scale resolution) and **10 Cased+Case_Ignorable sigma/expansion family cases** matched Rust bit-for-bit (`.raven/typography-review/edge-diff.log`) |

Additional static & property checks:
- **FMA check (`objdump -d .raven/typography-oracle/odin-typography-speed`):** `0` `fmadd`/`fmsub`/`fnmadd`/`fnmsub` instructions.
- **Unicode property exhaustiveness (Rust 1.100.1 / Unicode 18.0.0):** Probed all `1,112,064` scalar values (`char::MIN..=char::MAX`): `is_white_space` matches all `25` Rust `char::is_whitespace` scalars exactly; `is_collapsible` matches the exact `22` non-preserved subset (excluding `U+00A0`, `U+2007`, `U+202F`); `is_control` matches all `65` `Cc` scalars (`0x00..=0x1F`, `0x7F..=0x9F`) exactly.
- **Dependencies:** Odin `base:runtime` and `core:unicode/utf8` in package sources (`core:math`, `core:testing` in `typography_test.odin` only); zero external dependencies, UI, shaping, catalog, I/O, or runtime bindings.
- **Attribution:** Anomaly's Rune (MIT, Copyright Anomaly) attribution via Emaki `emaki-core::typography` at `6937479572a8e8fa83aecd514469fa73a44d409d` is present in `typography.odin`, `unicode.odin`, and `proofs/Typography.lean` (see Low #4 for `typography_test.odin`).

---

## Independent audit summary

### 1. Frozen public declarations & encapsulation (`design.md`, `typography.odin`, `unicode.odin`, `tables.odin`)
- All 9 public types (`Status`, `Font_Kind`, `Font_Slot`, `Text_Style_Spec`, `Typography_Scale`, `Role`, `Text_Direction`, `Family_List`, `Collapsed_Text`) and all 23 public procedures (`named_font`, `text_style`, `with_family`, `mono`, `serif`, `italic`, `with_line_height`, `with_tracking`, `resolved_line_height`, `scaled_style`, `default_scale`, `scaled_scale`, `family_for_role`, `family_list_for_slot`, `parse_font_family_list`, `destroy_family_list`, `first_strong_direction`, `direction_of`, `is_rtl`, `is_whitespace_collapsed`, `collapse_whitespace`, `destroy_collapsed_text`, `collapse_whitespace_owned`) match `design.md:21-81` in exact name, field order, enum tag order, default parameters, and return tuples.
- Every internal type, helper procedure, and lookup table in `typography.odin`, `unicode.odin`, and `tables.odin` is annotated `@(private = "package")`.
- Compiled directly by `tests/typography_oracle/main.odin` via `import t "../../odin/typography"` under `-vet` in both `-o:none` and `-o:speed`.

### 2. Functional & binary32 parity (`typography.rs`, `fonts.rs`)
- **Styles, builders, defaults, and binary32 scaling (`typography.odin:99-229`):** All 12 `default_scale()` rows match `TypographyScale::DEFAULT` cell-for-cell (exact f32 bits, `+0.0` tracking, `italic = false`). `line_ratio()` encodes `1.35f32` directly by IEEE-754 bits (`0x3FACCCCD`), preventing decimal double-rounding. `clamp_factor` tests exponent bits `0x7F800000` to map `±inf` and quiet/signaling `NaN` to `1.0f32`, and clamps finite values to `[0.5, 4.0]` (mapping `-0.0` to `0.5`). `scaled_style` scales `size`, `tracking`, and strictly positive `line_height` with single binary32 multiplications, sets non-positive/`NaN` `line_height` to `+0.0`, and preserves `weight`, `family`, and `italic`. Verified bit-for-bit across `9,216` edge combinations against compiled Rust.
- **Roles and slot selection (`typography.odin:233-296`):** `family_for_role` projects each of the 12 `Role` variants (zero `System` slot on out-of-range enum tag). `family_list_for_slot` matches `fonts.rs:161-167`: `System` returns `("", false, .Ok)`; `Named` returns `slot.name` verbatim; `Sans`/`Serif`/`Mono` select the caller override (present even when empty) or `"sans-serif"`/`"serif"`/`"monospace"`; validates only the selected string and borrows its bytes.
- **CSS font-family list parser (`typography.odin:301-563`, `unicode.odin:175-280`):** Exact state-machine parity with `typography.rs:198-231` for single/double quote delimiters, embedded opposite quotes, adjacent fragments, unmatched quotes flushed at EOF, literal backslashes, `trim_ws(trim_quotes(trim_ws(frag)))`, empty/all-control filtering, and case-insensitive dedup keeping first spelling. `tables.odin` (generated by `tests/typography_oracle/tables.rs` against Rust Unicode 18.0.0) excludes `Case_Ignorable` scalars from `cased_table`; because `preceded_cased`/`followed_cased` skip `is_case_ignorable` before checking `is_cased`, even dual `Cased + Case_Ignorable` modifier letters (e.g., `U+02B0` `ʰ`) match Rust `str::to_lowercase` final-sigma semantics exactly (verified in `.raven/typography-review/edge-diff.log`). `U+0130` (`İ` → `i\u{0307}`) and all single-scalar lowercase deltas match Rust `char::to_lowercase`.
- **First-strong direction (`typography.odin:571-616`, `unicode.odin:134-148`):** Validates full UTF-8 before scanning; applies isolate depth (`0x2066..=0x2068` increment, `0x2069` saturating decrement), depth-`> 0` skip (including paragraph separators), depth-`0` paragraph-end termination (`0x0A`, `0x0D`, `0x85`, `0x2029`; `0x2028` continues), all five RTL ranges (`0x0590..=0x08FF`, `0xFB1D..=0xFDFF`, `0xFE70..=0xFEFF`, `0x10800..=0x10FFF`, `0x1E800..=0x1EFFF`), and Rust Unicode 18.0.0 `Alphabetic` (`alpha_table`) in exact precedence order. `depth` is `int` bounded by consumed bytes, preventing Rust's `u32` wrap on extreme nesting.
- **Whitespace normalization (`typography.odin:621-784`, `unicode.odin:152-172`):** `canonical_valid` matches Rust `is_whitespace_collapsed` on both the ASCII byte fast path and the Unicode path (including the leading `' '` + combining-mark exception across all five mark blocks). `collapse_emit` matches `collapse_alloc` (last-base overwrite on pending runs, leading-mark space retention, EOF discard, byte-for-byte preservation of `U+00A0`, `U+2007`, `U+202F`, ZWJ, NUL, and non-collapsible scalars). Canonical inputs borrow with zero allocations (`owned = false`, pointer/length preserved, zero allocator).

### 3. UTF-8, ownership & failure contracts
- `#assert(size_of(int) == 8)` guards the 64-bit platform assumption.
- `decode` (`unicode.odin:19-60`) enforces RFC 3629 strict UTF-8 bounds (`C2..DF`, `E0:A0..BF`, `ED:80..9F`, `F0:90..BF`, `F4:80..8F`), accepting literal `U+FFFD` and embedded NUL while rejecting overlongs, surrogates, stray continuations, truncations, and `> U+10FFFF`. Every raw string entry point runs `valid_utf8`/`scan_utf8` across the full string before any allocation or semantic return.
- `parse_font_family_list` releases `p.cur`, all `p.keys[k]`, `p.keys`, `p.names`, and (on error) all `p.names[k]` on every exit path; `destroy_family_list` frees with the recorded allocator, zeroes the struct, and is safe on zero/nil/repeated calls.
- `collapse_whitespace` allocates exact output length via two-pass `collapse_emit`, uses zero allocations for whitespace-only results (`owned = true`, `text = ""`), and never consults the allocator on canonical inputs.
- `collapse_whitespace_owned` builds the replacement before freeing the old nonempty allocation and updating `text^`; errors leave original bytes, pointer, and ownership untouched.
- See Low #1 and Low #2 for defensive zero-allocator and `lower_emit` overflow hardening.

### 4. Scanner-loop progress correspondence (`design.md:235-236`)
Relating the progress argument to every actual scanner loop in the package:
- `scan_utf8` (`unicode.odin:64-80`): ASCII bytes advance `i += 1`; non-ASCII bytes call `decode(s, i)` which returns `w == 0` (immediate exit `false`) or `w ∈ 1..4` with `i + w ≤ len(s)`.
- `trim_ws` (`typography.odin:394-413`): forward loop advances `lo += w` (`w ≥ 1`) or breaks; backward loop calls `rune_start(s, hi)` (`unicode.odin:91-97`) which starts at `hi - 1` and decrements over UTF-8 continuation bytes `(s[j] & 0xC0) == 0x80` with `j ≥ 0`, strictly decreasing `hi - lo`.
- `trim_quotes` (`typography.odin:417-427`): advances `lo += 1` / `hi -= 1` while `lo < hi`.
- `all_control` (`typography.odin:430-440`): advances `i += w` (`w ≥ 1`) or returns `false` on `w == 0` / non-control.
- `parse_font_family_list` (`typography.odin:502-529`): every iteration (including delimiter-only quotes and commas) decodes `w ≥ 1` and advances `i += w` (exiting immediately on `w == 0` or flush failure); `p.cur_len ≤ i ≤ len(raw)`.
- `preceded_cased` / `followed_cased` (`unicode.odin:214-244`): backward scan steps `j = rune_start(s, j) < j` toward `0`; forward scan steps `j += w` (`w ≥ 1`) toward `len(s)` and returns `false` on `w == 0`.
- `lower_emit` (`unicode.odin:259-280`): advances `i += w` (`w ≥ 1`) or returns immediately on `w == 0`.
- `first_strong_direction` (`typography.odin:577-605`): advances `i += w` (`w ≥ 1`) or returns immediately on `w == 0`; `depth` increases by at most `1` per 3-byte opener, so `0 ≤ depth ≤ i / 3 ≤ len(text)`.
- `canonical_valid` (`typography.odin:628-679`): ASCII loop iterates `0..<n`; Unicode loop consumes `first` (`w ≥ 1`), optional `second` (`w2 ≥ 1`), and `cw ≥ 1` per iteration on already-validated UTF-8.
- `collapse_emit` (`typography.odin:694-723`): advances `i += w` (`w ≥ 1`) on both collapsible (pending-run) and noncollapsible branches or exits immediately on `w == 0`; `out ≤ i ≤ len(text)` by `go_enc_le`.

### 5. Lean proofs & test suite (`proofs/Typography.lean`, `typography_test.odin`)
- `proofs/Typography.lean` typechecks cleanly in Lean 4.36.0 and passes Raven's axiom audit (`157` declarations, `75` theorems, standard axioms only, zero `sorry`/`admit`/custom axioms). The proved subset (`go_ws_step`, `pending_dropped_at_eof`, `go_filter`, `go_enc`, `go_enc_le`, `leading_mark_kept`, `leading_base_lost`, `leading_nonmark_dropped`, `go_no_ws`, `scan_*`, `depthAfter_le`, `scan_hides`, `isolate_hidden`, `step_decreases`, `len_le_total`) is sound and matches the corresponding branches of `collapse_emit` and `first_strong_direction`. However, major explicit obligations in `design.md:222-236` remain undischarged (**Medium #1** and **Medium #2**).
- `typography_test.odin` ports all 4 original Rust tests verbatim under their original names and adds 18 comprehensive test procedures covering the default scale table, builders, roles/slots, binary32 edges, family quoting/dedup/ownership, direction ranges/isolates/separators, collapse ranges/marks/owned entry point, exhaustive `10^4` short-alphabet collapse verification, 16 malformed UTF-8 classes × 4 positions across all 7 raw APIs, per-ordinal allocation-failure sweeps for parser and collapse, `grow_capacity` near `max(int)`, 3,000 seeded sweep strings, and nested isolates up to depth 60. Minor test-assertion/coverage gaps are noted in **Low #4**.

---

## Actionable findings

### High / Medium (blocking)

1. **[Medium] Normalization Lean proof omits maximal-run equivalence, canonical characterization, idempotence, and borrow-predicate iff (`odin/typography/proofs/Typography.lean:44-204`, `design.md:222-226`)**
   - **Detail:** `design.md:222-226` explicitly requires proving that the pending-run fold (`go`) agrees with an independent maximal-run specification, produces canonical output, is the identity on canonical inputs, is idempotent, and satisfies the borrow-predicate characterization (`canonical l = true ↔ go ... l = l`) in both directions (including the leading-mark exception and last-base overwrite). `Typography.lean` defines neither a maximal-run specification nor a `canonical` predicate mirroring `canonical_valid` (`typography.odin:628-679`), and proves only the collapsible-free special case `go_no_ws` (`Typography.lean:192-202`). Consequently, the central theorem backing the zero-copy fast path (`is_whitespace_collapsed` == fixed points of `collapse_whitespace`) and full idempotence remain unproved (acknowledged in `Typography.lean:30-33` and `implementation.md:78-81`).
   - **Action:** In `odin/typography/proofs/Typography.lean`:
     1. Define an independent maximal-run normalization specification (splitting maximal collapsible/noncollapsible runs and emitting `sp` between noncollapsible runs or before a leading mark when the last scalar of the leading run satisfies `base`) and prove `go ws base mark sp none false l = collapseSpec ... l`.
     2. Define `canonical` mirroring `canonical_valid` (assuming `ws sp = true`, `base sp = true`, `mark sp = false`).
     3. Prove `canonical (go ws base mark sp none false l) = true`, `canonical l = true → go ws base mark sp none false l = l`, idempotence `go ws base mark sp none false (go ws base mark sp none false l) = go ws base mark sp none false l`, and the bidirectional borrow equivalence `canonical l = true ↔ go ws base mark sp none false l = l`.
     4. Re-run `mise exec -- .raven/raven lean prove odin/typography/proofs/Typography.lean` and verify zero `sorry`/custom axioms.

2. **[Medium] Direction & progress Lean proofs omit the independent visible-event projection equivalence and invalid-decode scanner termination (`odin/typography/proofs/Typography.lean:208-366`, `design.md:227-236`)**
   - **Detail:**
     - `design.md:227-229` requires defining an independent projection of visible events using prefix depth with saturating close and proving `scan 0 l` returns the first visible strong event before a visible paragraph end (or `none`). `Typography.lean` proves local step lemmas, `depthAfter_le`, and `isolate_hidden`, but omits the independent projection and equivalence theorem (acknowledged in `Typography.lean:33-34` and `implementation.md:79-80`).
     - `design.md:232-235` requires proving strict remaining-byte decrease without overshoot, scan termination within input byte length across delimiter-only/neutral/pending-run paths, and immediate termination on invalid decoding. `Typography.lean:347` defines `step_no_overshoot (n i w : Nat) (hfit : i + w ≤ n) : i + w ≤ n := hfit` (a vacuous identity on its hypothesis) and omits an invalid-decoding termination theorem.
   - **Action:** In `odin/typography/proofs/Typography.lean`:
     1. Define `visible : Nat → List Ev → List Ev` (retaining plain events at depth `0` while updating depth with saturating close) and `firstVisible : List Ev → Option Dir` (first `strongR`/`strongL` before `parEnd`, else `none`), and prove `∀ d l, scan d l = firstVisible (visible d l)` (plus corollary at `d = 0`).
     2. Model a byte-indexed scanner loop parameterized by `dec : Nat → Option Nat` (returning `none` on malformed input or `some w` with `1 ≤ w ∧ i + w ≤ n` on valid input), proving immediate termination on `none`, strict decrease of `n - i` without exceeding `n` on `some w`, and step count `≤ n` across all event/delimiter/pending-run paths. Remove or replace the tautological `step_no_overshoot`.

### Low (non-blocking)

1. **Zero-value allocator is not guarded in `alloc_bytes`, `parser_grow`, and `parse_font_family_list` (`odin/typography/typography.odin:335-347, 370-378, 536-540`)**
   - **Detail:** In Odin's `base:runtime/internal.odin`, `make([]T, n, runtime.Allocator{})` returns `(nil, nil)` with no error. While `design.md:142` makes a live free-capable allocator a caller precondition, passing a zero allocator causes `alloc_bytes` to return `(nil, .Ok)`: `collapse_whitespace` / `collapse_whitespace_owned` then invoke `collapse_emit(text, nil)` and silently return empty `text = ""` with `.Ok`, while `parse_font_family_list` / `parser_grow` trap indexing `nil`.
   - **Action:** Check `if allocator.procedure == nil { return nil, .Allocation_Failed }` (and `if err != nil || len(b) != n`) in `alloc_bytes`, `parser_grow`, and `parse_font_family_list:536`.

2. **Unchecked byte-length accumulation in `lower_emit` (`odin/typography/unicode.odin:247-280`, `odin/typography/typography.odin:452-458`)**
   - **Detail:** `design.md:138-139` requires checking `int` counts/offsets before arithmetic and returning `.Overflow` for unrepresentable sizes. Because `U+0130` (`İ`), `U+023A` (`Ⱥ`), and `U+023E` (`Ⱦ`) expand from 2 UTF-8 bytes to 3 bytes under Rust `str::to_lowercase`, `lower_emit` can exceed `len(trimmed)` (up to `1.5×`). Although unreachable within 64-bit user virtual address spaces, `put_rune` computes `n + w` without checking `n > max(int) - w`.
   - **Action:** Check `n > max(int) - w` in `put_rune`/`lower_emit` and propagate `.Overflow` in `parser_flush`.

3. **Package-private lookup tables in `tables.odin` are writable globals rather than `@(rodata)` (`odin/typography/tables.odin:9, 788, 945, 1417`, `tests/typography_oracle/tables.rs:44`)**
   - **Detail:** `design.md:4` and `typography.odin:14` forbid mutable globals. `alpha_table`, `cased_table`, `case_ignorable_table`, and `lower_table` are never mutated and are `@(private = "package")`, but use `:=` without `@(rodata)`, placing them in writable storage. Because `tests/typography_oracle/check.py` enforces byte-for-byte equality with `tests/typography_oracle/tables.rs`, changing `tables.odin` alone would break the oracle check.
   - **Action:** Coordinate with the coordinator to emit `@(rodata)` on each table in `tests/typography_oracle/tables.rs` and regenerate `odin/typography/tables.odin`.

4. **Minor test-assertion and coverage gaps in `odin/typography/typography_test.odin`**
   - **Detail:**
     - `nested_isolates_hide_their_contents` (`typography_test.odin:879-881`): `buf[:n]` ends with `PDI` (3 bytes) + `'a'` (1 byte), so `buf[:n - 4]` drops both the final `PDI` and `'a'`; the "one closer short" assertion never places `'a'` after the unclosed isolate.
     - `family_for_role_projects_each_role` (`typography_test.odin:251-264`): Reuses `.Sans`, `.Serif`, and `.Mono` across pairs of roles (`.Caption`/`.Title`, `.Xs`/`.Heading_1`, `.Sm`/`.Heading_2`) instead of giving all 12 roles distinct families (`design.md:255`).
     - `invalid_utf8_is_rejected_by_every_raw_api` (`typography_test.odin:676-685`): Tests malformed bytes after a strong RTL prefix (`"א "`) but does not include malformed bytes after a paragraph break (`"\n"` + bad bytes, `design.md:134`).
     - `family_list_for_slot_selection` (`typography_test.odin:293-301`): Does not exercise populated overrides for `.Serif`/`.Mono` or assert `raw_data(raw)` borrow identity (`design.md:128, 255`).
     - `Inject` (`typography_test.odin:54-100`): Tracks live allocation counts rather than live bytes (`design.md:261`), though `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` independently verifies zero leaked bytes.
     - `typography_test.odin:1-5` omits the explicit Anomaly Rune MIT attribution carried in the other package files.
   - **Action:** Fix the `buf[:n - 4]` slice in `nested_isolates_hide_their_contents` to keep trailing `'a'` after `depth - 1` closers, use 12 distinct `Font_Slot` values in `family_for_role_projects_each_role`, add a post-paragraph-break invalid-UTF-8 case, check populated `.Serif`/`.Mono` overrides with pointer identity, optionally track live bytes in `Inject`, and add the Rune attribution header.

5. **Stale "not run" status in `implementation.md` and `tests.md` (`odin/typography/implementation.md:3-6`, `odin/typography/tests.md:5-20`)**
   - **Detail:** Both docs still record every verification gate as uncompiled/unrun from prior sandboxed stages, whereas all gates have now been executed and logged in this review.
   - **Action:** Update `implementation.md` and `tests.md` with fresh foreground command results and log paths after resolving Medium #1–#2.

---

# Round 2 verdict

- **Verdict:** **PENDING VERIFICATION — not approved.** The Neon checks have not run, and the author-side round 2 changes were made in a turn where the shell refused `mise exec`, `lean`, `odin` and `rustc` ("requires approval"). Nothing below has been compiled or checked by Lean, so this record cannot claim the two Medium findings are closed until `mise run test:typography` passes.
- **Scope kept:** `tables.odin`, the table generator (`tests/typography_oracle/tables.rs`), the oracle, `mise.toml` and all other packages are untouched.

| Finding | Round 2 change | Status |
| --- | --- | --- |
| Medium #1 normalization proof | `proofs/Typography.lean`: `NormSpec` (maximal-run spec via `takeRun`/`dropRun`, `summ`, `gap`), `go_spec`, `normSpec_unique`, `normSpec_iff`, `summ_snoc`, `canonical`, `canon_out`, `canon_id`, `canonical_iff` (both directions), `go_idem`, `canonical_iff_spec` | written, **unchecked** |
| Medium #2 direction proof | `depthStep`, `pdepths`/`pdepths_get` (prefix depth), `visibleOf`, `firstVisible`, `scan_eq_firstVisible`, `firstVisible_neutrals`, `depthAfter_eq_foldl` | written, **unchecked** |
| Medium #2 progress proof | `step_no_overshoot` tautology removed; `ScanRun`, `DecContract`, `step_in_range`, `run_exists`, `run_bounds`, `run_invalid_immediate`, `run_terminates_bounded` | written, **unchecked** |
| Low #1 zero allocator | `alloc_bytes`, `parser_grow` return `.Allocation_Failed`; new test `zero_allocator_is_an_allocation_failure` | written, **uncompiled** |
| Low #2 `lower_emit` overflow | `parser_flush` returns `.Overflow` when a trimmed name exceeds `max(int)/2` | written, **uncompiled** |
| Low #3 `@(rodata)` tables | not done: requires changing the generator, and `tables.odin` must stay byte-identical | open (coordinator) |
| Low #4 tests | fixed the unclosed-isolate slice, added post-paragraph-break invalid UTF-8 (variant 4) and the Rune header; not done: 12 distinct role families, populated `.Serif`/`.Mono` pointer identity, live-byte tracking in `Inject` | partly done |
| Low #5 stale docs | `implementation.md` and `tests.md` now state round 2 is unverified and list the command | updated |

## Checks the Neon review must run (from the repository root, in the foreground)

1. `mise run test:typography` (oracle parity, Raven Lean axiom audit, `-vet` tests with bad-memory failure, `-vet -o:speed` tests). Expect 23 Odin tests.
2. If Lean fails, the likeliest repairs are `simp` closings in `canon_out`, `canon_id`, `mid_id`, `scan_eq_firstVisible`, `pdepths_get`, and constructor-field naming in `normSpec_unique` and `run_invalid_immediate`.
3. Confirm `git diff --stat` shows no change to `odin/typography/tables.odin`, `tests/typography_oracle/`, `mise.toml`, or any other package.
4. Append the final verdict below after these pass.

---

# Round 2 Neon Review Verdict

- **Verdict:** **REQUEST CHANGES** — All Odin production code, Round 2 safety guards, **23/23** Odin tests (`-vet`, `-vet -o:speed`, and `-disable-assert` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), and the coordinator's compiled-Rust differential oracle (`tables.odin` byte-identical to Rust 1.100.1 Unicode `18.0.0`, **108 styles and 12,174 strings** matched in both `-o:none` and `-o:speed`) **PASS** cleanly. Furthermore, the Round 2 Lean proof *models and theorem statements* in `odin/typography/proofs/Typography.lean` (`NormSpec`/`go_spec`/`normSpec_unique`/`normSpec_iff`, `canonical`/`canon_out`/`canon_id`/`canonical_iff`/`go_idem`/`canonical_iff_spec`, `pdepths`/`pdepths_get`/`visibleOf`/`firstVisible`/`scan_eq_firstVisible`, `DecContract`/`ScanRun`/`run_exists`/`run_bounds`/`run_invalid_immediate`/`run_terminates_bounded`, and removal of the tautological `step_no_overshoot`) **fully satisfy** the mathematical obligations of Round 1 Medium #1 and Medium #2. **However**, `mise run test:typography` **fails (`exit=1`)** during `.raven/raven lean prove odin/typography/proofs/Typography.lean` because of **three concrete tactic/linter errors** in the newly added Lean proof bodies (`canon_out`, `mid_id`/`canon_id`, and `scan_eq_firstVisible`). Until those three proof errors are fixed and `mise run test:typography` exits `0` with Raven's axiom audit passing, Medium #1 and Medium #2 remain blocking.

## Round 2 independent verification results

All checks were executed in the foreground from the repository root with complete logs saved under `.raven/`. No source code, proof files, tests, `tables.odin`, `tests/typography_oracle/`, or `mise.toml` were edited during this review.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Integrated task (`test:typography`) | `mise run test:typography > .raven/typography-r2.log 2>&1` | `1` | `parity:typography` **passed** (`tables.odin` byte-identical; 108 styles and 12,174 strings matched Rust in both modes); `build:port-raven` **passed**; **failed** at `.raven/raven lean prove odin/typography/proofs/Typography.lean` (`.raven/typography-r2.log`) |
| Odin check (`-vet`) | `mise exec -- odin check odin/typography -no-entry-point -vet > .raven/typography-r2-check.log 2>&1` | `0` | Clean, 0 warnings/errors (`.raven/typography-r2-check.log`) |
| Odin tests (`-vet`, strict mem) | `mise exec -- odin test odin/typography -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-tests > .raven/typography-r2-vet.log 2>&1` | `0` | **23/23 passed** in 30.815ms, 0 leaks, 0 bad frees (`.raven/typography-r2-vet.log`) |
| Odin tests (`-o:speed -vet`, strict mem) | `mise exec -- odin test odin/typography -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-speed > .raven/typography-r2-speed.log 2>&1` | `0` | **23/23 passed** in 10.906ms, 0 leaks, 0 bad frees (`.raven/typography-r2-speed.log`) |
| Odin tests (`-disable-assert`, strict mem) | `mise exec -- odin test odin/typography -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-r2-noassert > .raven/typography-r2-noassert.log 2>&1` | `0` | **23/23 passed** in 41.918ms, 0 leaks, 0 bad frees (`.raven/typography-r2-noassert.log`) |
| Lean direct typecheck | `mise exec -- lean odin/typography/proofs/Typography.lean > .raven/typography-r2-lean-direct.log 2>&1` | `1` | Same 3 sites: errors at lines `485` (`canon_out`), `513` (`mid_id`), `547` (`canon_id`); `unusedSimpArgs` warnings at lines `488–489` and `810` (`scan_eq_firstVisible`), promoted to errors by Raven (`.raven/typography-r2-lean-direct.log`) |

Scope & static verification:
- `git diff odin/typography/tables.odin tests/typography_oracle` is empty: `tables.odin` and the coordinator oracle/generator are untouched byte-for-byte.
- Checked every entry in `lower_table` (plus `U+0130` and `U+03A3`): maximum UTF-8 byte expansion ratio under `lower_emit` is `1.5×` (`U+0130`, `U+023A`, `U+023E`: 2 → 3 bytes), confirming `len(trimmed) > max(int) / 2` in `parser_flush` (`odin/typography/typography.odin:461`) prevents `int` overflow in `lower_emit`.
- Confirmed `canonical` / `canonMid` (`odin/typography/proofs/Typography.lean:422-444`) is a 1-to-1 structural mirror of `canonical_valid` (`odin/typography/typography.odin:665-690`).
- Every other Round 2 Lean declaration — `NormSpec`, `go_spec`, `normSpec_unique`, `normSpec_iff`, `summ_snoc`, `takeRun_dropRun`, `takeRun_ws`, `dropRun_head`, `mid_out`, `canonical_iff`, `go_idem`, `canonical_iff_spec`, `depthStep`, `depthAfter_eq_foldl`, `pdepths`, `pdepths_get`, `selectVis`, `visibleOf`, `firstVisible`, `firstVisible_neutrals`, `DecContract`, `ScanRun`, `step_in_range`, `run_exists`, `run_bounds`, `run_invalid_immediate`, and `run_terminates_bounded` — already typechecks cleanly with zero errors and zero warnings.

## Round 2 actionable findings

### Blocking (Medium)

1. **[Medium] `odin/typography/proofs/Typography.lean` fails Lean 4.36.0 / Raven proof checking at three sites (`Typography.lean:485-489, 513, 547-558, 810`)**
   - **Site 1 — `canon_out` (`odin/typography/proofs/Typography.lean:485-489`):** `simp [gap, hi, canonical, hc', hm, hsp, hs1, mid_out ...]` fails with `unsolved goals` and 5 `unusedSimpArgs` errors (`hi`, `hc'`, `hsp`, `hs1`, `mid_out ...`) because `hm : mark c = true` rewrites `emitSp false b (mark c)` inside `gap` to `emitSp false b true` before `hi : emitSp false b (mark c) = true` matches.
     - **Action:** Reduce `gap` with `hi` before applying `hm`, e.g.:
       ```lean
       have hgap : gap mark sp false (some b) c = [sp] := by simp [gap, hi]
       rw [hgap]
       simp [canonical, hc', hm, hsp, hs1, mid_out ws base mark isSp sp hsp hs1 cs none]
       ```
   - **Site 2 — `mid_id` (`odin/typography/proofs/Typography.lean:513`) and `canon_id` (`odin/typography/proofs/Typography.lean:547, 553, 557`):** `by_contra` is not a Lean 4 core tactic (`error: unknown tactic`), which aborts both proofs before their remaining lines (`515–535`, `549–572`) are checked.
     - **Action:** Replace each `by_contra` on `Bool` predicates (`isSp c`, `ws d`, `mark d`) with `cases`, e.g.:
       ```lean
       have h1 : isSp c = true := by
         cases hs : isSp c
         · simp [canonMid, hc, hs] at h
         · rfl
       ```
       (and the analogous `cases` blocks for `isSp c`, `ws d`, and `mark d` in `canon_id`), then verify lines `515–535` and `549–572` compile without warnings or unused `simp` arguments.
   - **Site 3 — `scan_eq_firstVisible` (`odin/typography/proofs/Typography.lean:810`):** `simp [visibleOf, pdepths, selectVis, scan, firstVisible]` fails under `.raven/raven lean prove` with `error: This simp argument is unused: pdepths`.
     - **Action:** Change line 810 to `simp [visibleOf, selectVis, scan, firstVisible]`.
   - **Verification gate:** Re-run `mise run test:typography > .raven/typography-r3.log 2>&1` and confirm exit `0`, `axiom audit ok` with only standard axioms, **23/23** Odin tests in both `-vet` and `-o:speed -vet`, and `parity:typography` passing.

### Non-blocking (Low) status

- **Low #1 (zero allocator):** Resolved for all reachable paths (`alloc_bytes`, `parser_grow`, verified by `zero_allocator_is_an_allocation_failure`). Minor defense-in-depth note: `parse_font_family_list:548` still omits `len(out) != p.count`, though `p.count > 0` implies `len(raw) > 0` so `alloc_bytes` at line 506 already rejected a zero allocator.
- **Low #2 (`lower_emit` overflow):** Resolved (`parser_flush:461` guard verified against the exact `1.5×` maximum expansion of `tables.odin`).
- **Low #3 (`@(rodata)` tables):** Open (coordinator-owned `tests/typography_oracle/tables.rs`; `tables.odin` properly left byte-identical).
- **Low #4 (tests):** Partly resolved (`nested_isolates_hide_their_contents` unclosed-isolate slice fixed, Rune attribution added, post-paragraph-break invalid-UTF-8 variant 4 added). Note: variant 4 (`"a\n" + b`) has strong `'a'` before `'\n'`; adding `"\n" + b` would also cover invalid bytes after a `None`-decisive paragraph break. Remaining polish items (12 distinct role families, populated `.Serif`/`.Mono` pointer identity, live-byte tracking in `Inject`) remain non-blocking.
- **Low #5 (stale docs):** Update `implementation.md`, `tests.md`, and the `STATUS:` comment in `proofs/Typography.lean:65-67` with the passing `mise run test:typography` results once the three Lean sites above are fixed.

---

# Round 3 Neon Review Verdict

- **Verdict:** **APPROVE** — All blocking findings from Rounds 1 and 2 (Medium #1 normalization proofs, Medium #2 direction & progress proofs, and the three Round 2 Lean tactic/linter errors) are **fully resolved**. Every integrated and independent verification gate passes in the foreground with exit code `0`, including `mise run test:typography` (byte-identical `tables.odin` against Rust 1.100.1 Unicode `18.0.0`, **108 styles and 12,174 strings** matched bit-for-bit in both `-o:none` and `-o:speed`, Raven Lean axiom audit passing with **292 declarations and 147 theorems** using only standard axioms, and **23/23** Odin tests with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in `-vet` and `-o:speed -vet`), direct `lean` typecheck with zero warnings/errors, `odin check -vet`, and `-disable-assert` tests.

## Round 3 independent verification results

All commands were executed in the foreground from the repository root with complete logs saved under `.raven/`. No source code, Lean proofs, tests, `tables.odin`, `tests/typography_oracle/`, or `mise.toml` were modified during this review.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Integrated task (`test:typography`) | `mise run test:typography > .raven/typography-r3-review.log 2>&1` | `0` | `build:port-raven` **passed** (792.5ms); `parity:typography` **passed** (`tables.odin` byte-identical; matched Rust for **108 styles and 12,174 strings** in both `-o:none` and `-o:speed`, 7.42s); `.raven/raven lean prove odin/typography/proofs/Typography.lean` **passed** (`axiom audit ok: odin/typography/proofs/Typography.lean (292 declarations, 147 theorems, only propext/Classical.choice/Quot.sound)`); `odin test -vet` **23/23 passed** (29.785ms, 0 leaks/bad frees); `odin test -o:speed -vet` **23/23 passed** (8.346ms, 0 leaks/bad frees) (`.raven/typography-r3-review.log`) |
| Lean direct typecheck | `mise exec -- lean odin/typography/proofs/Typography.lean > .raven/typography-r3-lean-direct.log 2>&1` | `0` | Clean, 0 warnings/errors (`.raven/typography-r3-lean-direct.log`) |
| Odin check (`-vet`) | `mise exec -- odin check odin/typography -no-entry-point -vet > .raven/typography-r3-check.log 2>&1` | `0` | Clean, 0 warnings/errors (`.raven/typography-r3-check.log`) |
| Odin tests (`-disable-assert`, strict mem) | `mise exec -- odin test odin/typography -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-r3-noassert > .raven/typography-r3-noassert.log 2>&1` | `0` | **23/23 passed** in 27.679ms, 0 leaks, 0 bad frees (`.raven/typography-r3-noassert.log`) |

## Round 3 audit of Lean proof fixes (`odin/typography/proofs/Typography.lean`)

Inspected all `943` lines of `odin/typography/proofs/Typography.lean` and verified zero forbidden proof keywords (`sorry`, `admit`, `axiom`, `unsafe`, `implemented_by`, `extern`, `partial`):
- **Site 1 (`canon_out`, lines `488–490`):** Reduces `gap` via `simp only [gap, hi, ↓reduceIte, List.singleton_append]` before closing with `simp [canonical, hc', hm, hsp, hs1, mid_out ...]`. Theorem statement unchanged.
- **Site 2 (`mid_id`, lines `513–515`; `canon_id`, lines `547–559`):** Replaced non-core `by_contra` with `apply Classical.byContradiction; intro hn` (uses only standard `Classical.choice`/`propext`, audited cleanly by Raven). Theorem statements unchanged.
- **Site 3 (`scan_eq_firstVisible`, line `811`):** Removed unused `pdepths` from `simp [visibleOf, selectVis, scan, firstVisible]`. Theorem statement unchanged.
- **Obligation closure:** All `design.md:222–236` proof obligations are now formally discharged and machine-checked (`NormSpec`, `go_spec`, `normSpec_unique`, `normSpec_iff`, `summ_snoc`, `takeRun_dropRun`/`takeRun_ws`/`dropRun_head`, `canonical`/`canonMid`, `canon_out`, `canon_id`, `canonical_iff`, `go_idem`, `canonical_iff_spec`, `pdepths`/`pdepths_get`, `visibleOf`, `firstVisible`, `scan_eq_firstVisible`, `scan_zero_eq_firstVisible`, `firstVisible_neutrals`, `DecContract`, `ScanRun`, `step_in_range`, `run_exists`, `run_bounds`, `run_invalid_immediate`, `run_terminates_bounded`).
- **Scope integrity:** `odin/typography/tables.odin`, `tests/typography_oracle/`, `mise.toml`, and all other packages remain untouched relative to the coordinator's staged state (`parity:typography` re-confirmed byte-for-byte table identity against Rust 1.100.1 Unicode `18.0.0`).

## Remaining non-blocking follow-ups (Low)

None block approval:
- **Low #3 (`@(rodata)` tables):** Coordinator-owned `tests/typography_oracle/tables.rs` (intentionally untouched to preserve byte-identical `tables.odin`).
- **Low #4 (test polish):** Optional follow-up for `"\n" + bad_bytes` (invalid UTF-8 after a `None`-decisive paragraph break), 12 distinct role families, populated `.Serif`/`.Mono` borrow-pointer checks, and live-byte tracking in `Inject`.
- **Low #5 (doc comments):** Refresh the stale Round 2 "unchecked / without access to lean" notices in `odin/typography/implementation.md`, `odin/typography/tests.md`, and `odin/typography/proofs/Typography.lean:65–67` whenever convenient.
