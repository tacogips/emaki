# PDF Bitmap Cache Port Review (`odin/pdf_cache`)

## Verdict: **CHANGES REQUESTED**

The headless policy (`core.odin`), Metal RGBA8 upload/lifetime path (`image.odin`, `metal_test.odin`), Lean proofs (`proofs/Cache.lean`), Quint model (`cache.qnt`), and ITF replay driver (`replay/main.odin`) all compile cleanly with `-vet`, pass all **42/42** Odin unit/differential/integration/Metal tests (including `MTL_DEBUG_LAYER=1` real GPU readback), pass Lean axiom auditing, pass Quint verification/replay/mutation checks, and match the pinned Rust `CacheCore` (`6937479572a8e8fa83aecd514469fa73a44d409d`) across **8,192** differential transitions in both `-o:none` and `-o:speed`.

However, independent source review of the asynchronous wrapper (`cache.odin`) identified **1 High** multi-source concurrency bug and **2 Medium** worker/release ownership defects that are not covered by the current test suite. No code was edited during this review.

---

## Independent Verification Evidence

Toolchain verified:
- Odin: `dev-2026-12-nightly:709b1cf` (`/Users/taco/.local/share/mise/installs/odin/dev-2026-12/odin`)
- Lean: `4.36.0` (`arm64-apple-darwin24.6.0`, commit `611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9`)
- Quint: `0.35.0`
- Pinned Rust baseline inspected via `git show 6937479572a8e8fa83aecd514469fa73a44d409d`: `crates/emaki-pdf-gpui/src/cache.rs` (472 lines), `tests/cache_residency.rs` (263 lines), `tests/spike_residency.rs` (116 lines)

All commands ran in the foreground to terminal exit from the repository root; generated files and complete logs live under `.raven/pdf_cache_review/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Static check (`-vet`) | `odin check odin/pdf_cache -no-entry-point -vet` | `0` | Clean (0 errors, 0 warnings) | `.raven/pdf_cache_review/odin-check-vet.log` |
| Odin tests (normal) | `odin test odin/pdf_cache -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-cache-tests` | `0` | 42/42 passed (130.49ms), 0 leaks, 0 bad frees | `.raven/pdf_cache_review/odin-test-normal.log` |
| Odin tests (`-debug`, Metal validation) | `MTL_DEBUG_LAYER=1 odin test odin/pdf_cache -vet -debug -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf_cache_review/pdf-cache-debug` | `0` | 42/42 passed (228.831ms), Metal API Validation Enabled, 0 leaks | `.raven/pdf_cache_review/odin-test-debug.log` |
| Odin tests (`-o:speed`, Metal validation) | `MTL_DEBUG_LAYER=1 odin test odin/pdf_cache -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf_cache_review/pdf-cache-speed` | `0` | 42/42 passed (105.425ms), Metal API Validation Enabled, 0 leaks | `.raven/pdf_cache_review/odin-test-speed.log` |
| Odin tests (`-disable-assert`, Metal validation) | `MTL_DEBUG_LAYER=1 odin test odin/pdf_cache -vet -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf_cache_review/pdf-cache-noassert` | `0` | 42/42 passed (360.942ms), Metal API Validation Enabled, 0 leaks | `.raven/pdf_cache_review/odin-test-noassert.log` |
| Rust parity differential | `python -B tests/pdf_cache_oracle/check.py` | `0` | Matched Rust for 8,192 transitions in `-o:none` and `-o:speed` (`inserted=430, refused=281, stale=1131, painted_drops=168, cancelled=1015`) | `.raven/pdf_cache_review/parity-rust.log` |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/pdf_cache/proofs/Cache.lean` | `0` | `axiom audit ok` (49 declarations, 36 theorems, only `propext`/`Classical.choice`/`Quot.sound`) | `.raven/pdf_cache_review/lean-prove.log` |
| Quint typecheck | `.raven/raven quint check odin/pdf_cache/cache.qnt` | `0` | Clean | `.raven/pdf_cache_review/quint-check.log` |
| Quint `*_run` scenarios | `quint test odin/pdf_cache/cache.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/pdf_cache_review/traces/{test}.itf.json'` | `0` | 5/5 passed (`shared_run`, `pressure_run`, `late_run`, `failure_run`, `close_run`) | `.raven/pdf_cache_review/quint-runs.log` |
| Replay build + `*_run` replay (normal & speed) | `odin build odin/pdf_cache/replay -vet -vet-packages:main [-o:speed]` + replay 5 traces | `0` | `Replayed 5 traces (pdf_cache) leaks=0 bad_frees=0` (both modes) | `.raven/pdf_cache_review/replay-runs.log`, `.raven/pdf_cache_review/replay-runs-speed.log` |
| Replay negative mutations | `python -B tests/pdf_cache_oracle/mutations.py .raven/pdf_cache_review/traces` | `0` | `All cache replay mutations rejected` | `.raven/pdf_cache_review/replay-mutations.log` |
| Raven Quint random replay | `RAVEN_RUNNER=odin/pdf_cache/replay .raven/raven quint test odin/pdf_cache/cache.qnt safe 100 60 12345` | `0` | `No violation found`, `Replayed 100 traces (pdf_cache) leaks=0 bad_frees=0` | `.raven/pdf_cache_review/raven-quint-test.log` |
| Quint invariant exploration | `quint run odin/pdf_cache/cache.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `No violation found` (1,000 samples × 60 steps) | `.raven/pdf_cache_review/quint-run-1000.log` |

Test inventory verified via `grep -c '^@(test)' odin/pdf_cache/*_test.odin`: `core_test.odin` (20), `cache_test.odin` (15), `differential_test.odin` (3), `integration_test.odin` (2), `metal_test.odin` (2) = **42** tests total.

---

## Actionable Findings

### [High] 1. `cache_release_consumer` unconditionally cancels the active worker job even when it belongs to a different live source

- **Location:** `odin/pdf_cache/cache.odin:101-102, 155-157, 162-163, 590-599`
- **Issue:** `Page_Bitmap_Cache` records `running: bool` and `running_token: page.Cancel_Token`, but does not record which `^Source_Rec` owns the currently running task. When the last consumer of Source A is released (`rec.consumers == 0`), `cache_release_consumer` cancels `c.running_token` unconditionally:
  ```odin
  if c.running && c.running_token.cell != nil {
      // The core already cancelled it; this covers a job it no longer tracks.
      page.cancel_token_cancel(c.running_token)
  }
  ```
- **Impact:** If the worker is currently rendering a page for an unrelated live Source B when Source A is released, Source A's release sets Source B's `Cancel_Token` to cancelled. Any cancellation-respecting `Page_Source` (such as Bukko's PDF backend) aborts and returns `Render_Error{.Cancelled}`; `execute` marks the slot `.Failed`, and `cache_poll` calls `fail(&c.core, key, gen)`, spuriously **deferring Source B's demanded page** so it stays unrendered until a future demand change clears deferrals. This violates multi-source isolation (preserved by `Cache_Core` and tested in `core_test.odin:695-719`).
- **Why tests missed it:** All release-barrier tests in `cache_test.odin` only register a single source at a time.
- **Required fix:**
  1. Add `running_rec: ^Source_Rec` under `c.mu` alongside `running`/`running_token` (set in `worker_main:155-156`, cleared in `worker_main:162-163`).
  2. Guard `cache_release_consumer:593` with `if c.running && c.running_rec == rec && c.running_token.cell != nil`.
  3. Add a multi-source concurrency test in `cache_test.odin` that blocks Source B inside `render`, releases Source A's last consumer, verifies Source B's cancel token is still `false`, unblocks Source B, and confirms Source B's key completes as `.Ready`.

### [Medium] 2. Worker thread leaks `default_temp_allocator` and bypasses `c.allocator` due to passing caller `context` as `init_context`

- **Location:** `odin/pdf_cache/cache.odin:130, 142-171, 202-239`
- **Issue:** `cache_init` spawns the worker with `thread.create_and_start_with_data(c, worker_main, context)`.
  - In Odin's `core:thread` (`core/thread/thread.odin:238-240, 629-638`), passing a non-`nil` `init_context` suppresses `_maybe_destroy_default_temp_allocator` on thread exit, making the thread procedure responsible for destroying the default temporary allocator. `worker_main` neither calls `free_all(context.temp_allocator)` between renders nor destroys the default temp allocator on exit. If a `Page_Source` callback (e.g. a real Bukko PDF source) allocates via `context.temp_allocator`, temporary memory accumulates across renders and leaks on shutdown.
  - Passing the caller's `context` also leaves the worker's `context.allocator` bound to the caller's `context.allocator` rather than the thread-safe `c.allocator` argument, and `thread.create_and_start_with_data` allocates `^thread.Thread` from `context.allocator` instead of `c.allocator` (so `test_memory_failure_sweep_through_the_wrapper` never exercises the `c.thread == nil` OOM rollback at `cache.odin:131-134`).
- **Required fix:**
  1. Bind `context.allocator = allocator` around `thread.create_and_start_with_data(c, worker_main)` and pass `nil` for `init_context` so `core:thread` creates and automatically destroys a dedicated thread-local `default_temp_allocator` on exit.
  2. Set `context.allocator = c.allocator` at entry to `worker_main`, and `defer free_all(context.temp_allocator)` inside `execute` so each render starts with a clean temporary arena.
  3. Add a test whose `Page_Source.render` allocates from `context.temp_allocator` and verifies zero leaks under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

### [Medium] 3. `cache_release_consumer` leaves finished results of the released source in `c.done` instead of discarding them

- **Location:** `odin/pdf_cache/cache.odin:590-608` (cf. `odin/pdf_cache/design.md:190-192`)
- **Issue:** When `cache_release_consumer` waits for `rec.users == 0`, the finishing worker appends the released source's `Result_Slot` (carrying its allocated `Rgba_Bitmap`) to `c.done`. `cache_release_consumer` frees `rec` and returns without removing slots belonging to `rec.id` from `c.done`.
- **Impact:**
  - Contradicts `design.md:190-192` ("Last source release ... waits for even previously detached calls to finish. Discard their results.").
  - Released-source bitmaps remain allocated until a later `cache_poll` or `cache_shutdown`, and occupy up to `MAX_OUTSTANDING` (4) slots in `c.done`—which can stall the worker from starting jobs for other live sources until `cache_poll` runs.
  - The next `cache_poll` increments `processed` for stale results of an already-released source.
- **Required fix:**
  1. While still holding `c.mu` after `for rec.users > 0`, scan `c.done` in reverse, `free_slot` and `ordered_remove` every slot with `slot.key.source_id == rec.id`, and call `sync.cond_signal(&c.work_cv)` if any slot was removed.
  2. Add a test verifying `len(c.done) == 0` right after `cache_release_consumer` returns (including when `c.done` had reached `MAX_OUTSTANDING` from the released source and another source has queued work).

### [Low] 4. Minor guard, arithmetic, test-hygiene, and documentation nits

1. **Missing `c.life == .On` guards (`cache.odin:304, 308, 518, 551`):** `cache_set_visible`, `cache_mark_painted`, `cache_get`, and `cache_discard_pending_as_window_closed` omit `ensure(c.life == .On, ...)`, unlike the other public wrapper procedures. Calling `cache_get` on a zeroed or shut-down cache silently increments `c.core.clock`.
2. **Unchecked addition in `cache_request` (`cache.odin:346`):** `len(c.images) + job_count(&c.core)` omits `page.checked_add`, unlike the queue/done capacity calculations at `cache.odin:369-378`.
3. **Unchecked `append` on unreachable error branch (`core.odin:665-675`):** In `complete`, `reserve_for(c, 0)` cannot allocate when all jobs enter via `jobs_to_start`, making `if res != .None` unreachable through public APIs; if ever reached, line 673 (`append(&c.deferred, key)`) ignores allocation failure immediately after `reserve_for` failed.
4. **Non-atomic read in `integration_test.odin:55, 58`:** `src.render_calls` is read non-atomically instead of via `intrinsics.atomic_load(&src.render_calls)` (benign after `settle`, inconsistent with `cache_test.odin`).
5. **Stale documentation in `implementation.md` and `tests.md`:** Both still report "not compiled, not run" from the shell-blocked passes and claim `metal_test.odin` prints `UNVERIFIED: no Metal device` and returns, whereas `metal_test.odin:184, 297` rightly **fails** the test via `testing.expect(t, false, ...)`. Also note that `cache_request` OOM after `jobs_to_start` defers started jobs (`cache.odin:328-386`, documented in `implementation.md:89-90`) rather than rolling them back to undeferred demand as sketched in `design.md:156-157`.

---

## Parity, Invariants, Proof, Ownership, Metal, and Test Audit

| Component | Audit Result |
| --- | --- |
| **Headless policy (`core.odin`)** | **Parity verified.** Matches `cache.rs` for demand copy/filter/dedup, no-op unchanged sets/visibility/unknown IDs, `settle` cancellation & deferral clearing, ascending `(source_id, page, width_px, Thumbnail < Page)` start order, single shared clock (ticks on start and `get` including misses, not on inspect/paint/complete), sticky paint, oversized refusal before eviction, `(class, age)` victim order strictly `< start_age`, partial refusal keeping earlier evictions, `maintain` with `max(u64)`, last-consumer `Source_Released` counting hidden consumers, and closed-window discard. Intentional improvements verified: pre-mutation clock/ID overflow rejection, subtraction fit test `incoming <= max_bytes - live` avoiding `u64` saturating-add wrap, and pre-reservation in `jobs_to_start` so `complete`/`fail`/`release`/`maintain`/drain/destroy never allocate under a refusing allocator. Verified against pinned Rust for 8,192 transitions and against the independent reference model (`differential_test.odin`) for 24,000 steps. |
| **Metal path (`image.odin`, `metal_test.odin`)** | **Verified on real macOS GPU with `MTL_DEBUG_LAYER=1`.** Allocates one `RGBA8Unorm` `.ShaderRead` texture (`.Shared` on unified memory, `.Managed` otherwise), performs a single `replaceRegion` at `4 * width` stride, immediately destroys the CPU `Rgba_Bitmap`, keeps no CPU copy, performs no BGRA swap or per-pixel CPU loop, and reuses the texture on hits (`uploads == 1`). `metal_test.odin` samples an asymmetric 5×3 RGBA fixture at texel centers into private targets across two frames, releases leases, evicts, flushes, replaces, and calls `cache_shutdown` before committing both command buffers, then verifies `Completed` status and exact byte-for-byte 256-byte-stride readback. Upload failure injection and `> MAX_TEXTURE_DIM` failure defer cleanly with 0 leaks. |
| **Async wrapper & `Page_Source` (`cache.odin`)** | **Changes requested (Findings 1–3).** Verified sound: `derive_height` matches Rust's `f32` multiply-divide, round-half-away-from-zero (`core:math.round_f32`), `u32` saturation, and `max(1)` while also rejecting `NaN`/`Inf`; returned bitmap dimensions and packed `4 * w * h` length checks prevent overflow; `render_error_destroy` and `bitmap_destroy` run on every path; `Page_Source` state/table remain borrowed (Bukko-compatible), conflicting `(state, table)` for a live source ID traps, `cache_shutdown` cancels/joins cleanly and is idempotent. Fix Findings 1–3 before approval. |
| **Lean proofs (`proofs/Cache.lean`)** | **Verified.** Self-contained, zero imports, zero `sorry`/`admit`, only standard axioms (`propext`, `Classical.choice`, `Quot.sound`). Theorems correspond directly to `core.odin`: `fit_iff` / `admission_keeps_*` (`fits`/`complete`), `removal_preserves_sum` / `fresh_insertion_adds` (`remove_entry`/`complete`), `eligible_excludes_newer` (`pick_victim` `e.age >= before`), `evict_*` (structural termination & bounds over an arbitrary victim charge list; note victim priority selection itself is modeled in Quint/differential rather than Lean), `stale_cannot_consume` / `consume_once` (`complete`/`fail`), `ticks_strictly_increase` / `batch_overflow_iff` (`jobs_to_start`). Fixed-width refinement assumptions and non-claims are clearly stated. |
| **Quint & replay (`cache.qnt`, `replay/main.odin`)** | **Verified.** `cache.qnt` faithfully models shared and distinct sources, both LODs, delayed old tickets, bounds, exact sum, disjointness, generation freshness, and painted identity conservation across live/queued/delivered/discarded/retired sets (`safe`), with all 5 `*_run` scenarios. `replay/main.odin` feeds only decoded inputs to the public `Cache_Core` API, retains job tokens to check every cancel flag, compares all 16 keys and all queues/counts, runs a 6-field startup negative control, rejects all 9 single-field mutations in `mutations.py`, and replays 100 random traces + 5 scripted traces with 0 leaks and 0 bad frees. |
| **Tests (`*_test.odin`)** | **Strong core/Metal/replay coverage; 3 wrapper gap tests needed.** All 6 tests from `cache_residency.rs` and `spike_residency.rs` are ported faithfully, plus clock overflow, `max(u64)` charges, zero budget, partial refusal, memory failure sweeps, refusing allocator, realistic pressure, source error/barrier tests, independent reference model differential, and Metal device gate. Add the 3 targeted wrapper tests listed under Findings 1–3. Scope is clean: no edits to neighboring packages (`odin/page`, etc.) or `mise.toml`. |
