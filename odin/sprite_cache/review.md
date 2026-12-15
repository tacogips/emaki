# Implementation, Test, and Proof Review: `odin/sprite_cache`

**Verdict: APPROVED (`approved: true`)**

The sole blocking finding from the prior review round (verification-evidence freshness after edits to `native_test.odin`, `consumer_test.odin`, `check.py`, `strip_window/*_test.odin`, and `vendor/gekko`) has been resolved. A complete, fail-closed foreground verification run executed strictly after every edit in `odin/sprite_cache/`, `odin/strip_window/`, and `vendor/gekko/`, and every positive check, negative control, proof audit, replay check, validated Metal run, benchmark, and repository test suite exited `0` (or expected `1` for negative controls).

---

## Verification Freshness and Evidence Audit

- **Logs reviewed:**
  - `.raven/sprite-cache-check.log` (started `2026-12-16 02:07:43 +0900` / `2026-12-15 17:07:43 UTC`, finished `2026-12-16 04:15:41 +0900`, final `exit 0`).
  - `.raven/sprite-cache.05qb9x7x/commands.log` (finished `2026-12-16 04:08:26 +0900`, final line `ALL CHECKS PASSED`).
  - `.raven/sprite-cache.05qb9x7x/sprite-cache.05qb9x7x-full-suite.log` (`mise run test`, `exit 0`, `Finished in 5188.95s`).
- **Freshness check:**
  - Latest modification across `odin/sprite_cache/`: `2026-12-16 02:06:55 +0900` (`tests.md`; newest code files `native_test.odin` and `consumer/consumer_test.odin` at `00:42:18 +0900`, `check.py` at `00:40:55 +0900`).
  - Latest modification across `odin/strip_window/`: `2026-12-16 00:38:21 +0900`.
  - Latest modification across `vendor/gekko/`: `2026-12-16 01:40:09 +0900`.
  - **0 files** in `odin/sprite_cache/`, `odin/strip_window/`, or `vendor/gekko/` were modified at or after the run start (`2026-12-16 02:07:43 +0900`).
- **Toolchain confirmed in log:** `odin dev-2026-12-nightly:709b1cf`, `quint 0.35.0` (Rust evaluator), `Lean 4.36.0` (via `mise x --`).

---

## Implementation, Integration, and Boundary Audit

1. **Core cache (`types.odin`, `arith.odin`, `key.odin`, `cache.odin`, `audit.odin`, `native.odin`) vs. `design.md` invariants 1–6:**
   - **Keys & indexing:** Exact comparison on UTF-8 bytes, `f64` size, `[4]f32` RGBA, and `[2]f64` scale (`key_equal`), canonical signed-zero handling (`bits64`/`bits32`), FNV-1a 64 + MurmurHash3 `fmix64` over length-delimited text and native-width bits (`key_hash`), collision chains in `2 * capacity` buckets, fixed `capacity + 1` `Cell` slab with `Entry` at offset `0` for stable sprite addresses, and owned key clones allocated before commit.
   - **Dual protection policies without conflation:**
     - `Slots`: per-slot pin rows (`capacity * slots`), cell total, aggregate `total_pins`, O(1) `release_slot` with `uintptr` slab-bounds/alignment/liveness/dense validation (`entry_cell`), and `total_pins == max(u32)` refusal before lookup/make/eviction.
     - `Frame`: explicit `Idle -> Preparing -> Pending -> Inflight -> Idle` transitions plus `abort_frame` (`Preparing -> Idle`) and `discard_frame` (`Pending -> Idle`), monotone nonzero `Frame_Id :: u64` refusing wrap at `max(u64)`, preallocated marker cell (`capacity`) pushed/unlinked in O(1), and active-frame stamp suffix matching the marker suffix.
   - **Admission, rollback, and close:** Two-pass plan-then-commit over oldest eligible entries; key clone executes before the first eviction so backend refusal, `Limit`, `Busy`, and allocation failure preserve residents, order, charges, protections, and hit/admission/eviction counts while destroying staged sprites once. `destroy` strictly refuses while any pin or active frame remains, otherwise releases sprites oldest-first and frees slabs with the original allocator.
   - **Native backend (`native.odin`):** Supports deferred painter setup, passes configured allocator explicitly to `gtext.line_init` and `gtext.rasterize`, validates bitmap arithmetic via `checked_pixel_bytes`, maps `gtext.Error.Allocation` distinctly from `.Shape`/`.Raster`/`.Upload`, and tracks stage failures and non-nil texture uploads separately.
2. **`odin/strip_window` integration (`textcache.odin`, `host.odin`, `native.odin`, `sprite_cache_integration_test.odin`):**
   - Preserves `TEXT_CACHE_MAX_ENTRIES = 256`, `TEXT_CACHE_MAX_BYTES = 32 << 20`, `SLOT_COUNT = 2`, type aliases (`Text_Made`, `Text_Backend`, `Text_Entry`, `Text_Cache`), and both injected fake and native paths.
   - `host_init` maps `tc_init_status` `.Allocation` to `.Out_Of_Memory` and `.Invalid` to `.Invalid`. `host_destroy` and `host_unwind` refuse teardown while any pin remains (`tc_destroy_strict`); `native_close` destroys `app.tp` only when `host_destroy` returns `true`.
   - Legacy draining `tc_destroy` in `textcache.odin` is `@(private)` and verified to have zero non-test callers.
3. **Package boundary, visibility, and external consumer (`deps.py`, `otool -L`, `consumer/`):**
   - `deps.py` passes with `--forbid-tests-under` and exact whole-line closures:
     - `odin/sprite_cache` closure: `{odin/sprite_cache, vendor/gekko/metal, vendor/gekko/text}` (forbids `strip_window`, `text_cache`, `replay`, `bench`, `oracle`, `consumer`).
     - `odin/sprite_cache/consumer` closure: `{odin/sprite_cache, odin/sprite_cache/consumer, vendor/gekko/metal, vendor/gekko/text}`.
     - `odin/strip_window` requires `odin/sprite_cache` with `--forbid-tests-under odin/sprite_cache`.
   - Visibility compile probes pass: `sc.key_hash` succeeds; `sc.bucket_of` fails with `'bucket_of' is not exported by 'sc'`.
   - External consumer executable builds and passes at `-o:none` and `-o:speed` (`consumer: hits=5 admissions=7 evictions=3 live=4 bytes=300`, `consumer: ok`); `otool -L` links only system frameworks (`CoreFoundation`, `CoreGraphics`, `Foundation`) and `libSystem.B.dylib`.

---

## Proof, Replay, Metal, Mutation, and Performance Evidence

1. **Test suites (`-vet`, `-o:none` & `-o:speed`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`):**
   - `odin/sprite_cache`: 40/40 tests (`cache_test.odin`: 30, `instr_test.odin`: 3, `native_test.odin`: 4, `reference_test.odin`: 3) passed both default and `+instr` at `-o:none` and `-o:speed`; 3/3 reference-model tests explicitly selected and passed in both modes.
   - `odin/sprite_cache/consumer`: 2/2 tests passed at `-o:none` and `-o:speed`.
   - `odin/sprite_cache/replay`: 4/4 tests passed at `-o:none` and `-o:speed` (including `returned_identity_and_per_resident_charge_divergence_is_detected`).
   - `odin/strip_window`: 79/79 tests passed both default and `+instr`, `strip/consumer`: 3/3, `strip/example`: 5/5 at `-o:none` and `-o:speed`.
   - Repository tasks: `mise run test:strip-window` (`exit 0`), `mise run verify:strip-window` (`exit 0`, 15 directed + 100 random traces, `Window.lean` 156 theorems audited), and `mise run test` (`exit 0`).
2. **Lean proof & oracle scope (`proofs/Verified.lean` ↔ `arith.odin` ↔ `oracle/main.odin`):**
   - `.raven/raven lean prove` passed: `38 declarations, 24 theorems, only propext/Classical.choice/Quot.sound` (9 explicit theorems, zero `sorry`/`admit`/`axiom`).
   - Scope: proves mathematical equivalence, representability, victim subtraction safety, and guarded stride-product bounds for `fitsGuard` and `pixI`. Does not prove allocator behavior, GPU lifetime, or Odin codegen; Odin correspondence is bridged by the compiled oracle over Lean-generated vectors (`mise x -- lean --run`) and independent Python hash vectors: `oracle: fits=18447 pix=57617 hash=7 bad=0`.
3. **Quint model & ITF replay (`cache.qnt` ↔ `cache.odin` ↔ `replay/main.odin`):**
   - `quint typecheck` passed; `quint run --backend rust --invariant=safe --max-samples=2000 --max-steps=40 --seed=12345` reported `[ok] No violation found`.
   - 12 directed ITF traces and 60 seeded random ITF traces replayed through production code with `leaks=0 bad_frees=0`, checking returned `^Entry` identity, per-resident `bytes == KEY_CHARGE`, ordered residents, protections, counters, fake destroy history, and `verify_invariants` at every step.
   - 12 tampered traces rejected (`STATE_MISMATCH` / `ACTION_REJECTED`), coverage `12 ops, 2 modes, 9 outcomes`, and all 9 reachability witnesses violated (`no_busy`, `no_limit`, `no_eviction`, `no_alloc_rollback`, `no_inflight`, `no_frame_reject`, `no_shared_pin`, `no_destroy_refused`, `no_frame_protect`).
4. **Mutation controls (`check.py`):**
   - 6/6 isolated scratch baselines passed (40/40 tests, `exit 0`) and 6/6 single-edit mutants failed (`exit 1`) in their expected named tests:
     - `key-scale-y` -> `forced_collisions_distinguish_every_key_field`
     - `pinned-victim` -> `a_pinned_entry_is_never_the_victim`
     - `exact-fit` -> `fits_budget_matches_the_wide_reference`
     - `release-leak` -> `duplicate_and_shared_pins_balance_per_slot`
     - `frame-unprotected` -> `frame_hits_are_protected_and_older_residents_are_evicted_first`
     - `no-touch-on-hit` -> `admission_evicts_the_shortest_eligible_prefix_in_recency_order`
5. **Validated Metal GPU runs (`MTL_DEBUG_LAYER=1 MTL_DEBUG_LAYER_ERROR_MODE=assert`):**
   - 22/22 individual offscreen Metal test runs validated (4 `sprite_cache`, 1 `sprite_cache/consumer`, and 6 `strip_window` tests × `-o:none` and `-o:speed`), each confirming the `Metal API Validation Enabled` banner, zero validation/skip diagnostics, and `exit 0`.
6. **Benchmarks (`odin/sprite_cache/bench`, `-o:speed`, 9 passes):**
   - Uninstrumented timed pass:
     - `n=256 warm`: `shared` `46.8µs` (0 allocs) vs `library` `45.7µs` and `strip` `107.7µs`.
     - `n=256 churn`: `shared` `154.1µs` (4,608 allocs) vs `library` `442.9µs` and `strip` `805.0µs`.
     - `n=4096 warm`: `shared` `1.15ms` (0 allocs) vs `library` `1.19ms` and `strip` `177.2ms` (non-linear 4096 warm hit regression avoided).
     - `n=4096 churn`: `shared` `2.43ms` (73,728 allocs) vs `library` `227.4ms` and `strip` `935.7ms`.
   - Separate instrumented pass (`-define:SPRITE_CACHE_INSTRUMENT=true`): `shared` averaged `1.25` bucket probes/lookup at both `n=256` (`2889` probes / `2304` lookups) and `n=4096` (`46170` probes / `36864` lookups) with `0` victim visits on warm passes, and `1` victim visit per eviction on churn (`69632` vs `285,212,672` for both snapshots at `n=4096`).

---

## Non-Blocking Notes

1. **Historical session notes in `implementation.md` and `tests.md`:** Those logs were written by earlier turns that lacked shell approval and still state that `check.py` had not yet been re-run; `.raven/sprite-cache-check.log` and `.raven/sprite-cache.05qb9x7x/commands.log` now supersede those status headers.
2. **Pre-migration `deps.py` baseline (`design.md` L105):** Historical omission already documented in `implementation.md` L109; all post-migration `deps.py` boundary checks pass cleanly on the current tree.
