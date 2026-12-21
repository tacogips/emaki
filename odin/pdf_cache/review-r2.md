# PDF Bitmap Cache Port: Round 2 Independent Review (`odin/pdf_cache`)

`odin/pdf_cache/review.md` (Round 1) is preserved unchanged. No code was edited during this review.

## Verdict: **APPROVED**

All Round 1 findings (**1 High**, **2 Medium**, **5 Low** items in `review.md`) are resolved in `odin/pdf_cache` and independently verified by source inspection and full foreground test execution. The full `mise run test:pdf-cache` gate—covering pinned Rust `CacheCore` parity (8,192 transitions in `-o:none` and `-o:speed`), Raven Lean proof & axiom auditing, Quint typechecking, scripted `*_run` scenarios, ITF replay, all negative replay mutations, 100-trace random replay, 1,000-sample invariant checking, and all **48/48** Odin tests under `-vet -debug` and `-vet -o:speed` with `MTL_DEBUG_LAYER=1` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`—passed with exit status `0`, **0 leaks**, and **0 bad frees**.

---

## Independent Verification Evidence

Toolchain verified:
- Odin: `dev-2026-12-nightly:709b1cf`
- Lean: `4.36.0` (`arm64-apple-darwin24.6.0`, commit `611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9`)
- Quint: `0.35.0`
- `review.md` SHA-256 unchanged: `33d90b82527d96c969aceb53f04f4ff96e938abdd93827970a995d611b3ca709`

All verification commands ran to terminal exit from the repository root; complete logs and binaries live under `.raven/pdf_cache_review_r2/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Full coordinator gate | `mise run test:pdf-cache` | `0` | Passed end-to-end (`212.76s`): Rust parity 8,192 transitions (`-o:none` & `-o:speed`), Lean axiom audit ok (49 decls, 36 theorems), Quint check clean, 5/5 `*_run` passed, 5-trace replay `leaks=0 bad_frees=0`, all 9 replay mutations rejected, 100-trace random replay `leaks=0 bad_frees=0`, 1,000-sample `safe` invariant `No violation found`, `-vet -debug` 48/48 passed (`1.486s`, Metal API Validation Enabled), `-vet -o:speed` 48/48 passed (`206.5ms`, Metal API Validation Enabled) | `.raven/pdf_cache_review_r2/mise-test-pdf-cache.log` |
| Static check (`-vet`) | `odin check odin/pdf_cache -no-entry-point -vet` | `0` | Clean (0 errors, 0 warnings) | `.raven/pdf_cache_review_r2/odin-check-vet.log` |
| Odin tests (normal, Metal validation) | `MTL_DEBUG_LAYER=1 odin test odin/pdf_cache -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf_cache_review_r2/pdf-cache-normal` | `0` | 48/48 passed (`791.582ms`), Metal API Validation Enabled, 0 leaks, 0 bad frees | `.raven/pdf_cache_review_r2/odin-test-normal.log` |
| Odin tests (`-disable-assert`, Metal validation) | `MTL_DEBUG_LAYER=1 odin test odin/pdf_cache -vet -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf_cache_review_r2/pdf-cache-noassert` | `0` | 48/48 passed (`1.157s`), Metal API Validation Enabled, 0 leaks, 0 bad frees | `.raven/pdf_cache_review_r2/odin-test-noassert.log` |
| Round 2 concurrency stress (20×, `-o:speed`) | 20 consecutive runs of all 6 `release_test.odin` tests built with `-vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | 20/20 runs passed (120/120 test executions), 0 leaks, 0 bad frees | `.raven/pdf_cache_review_r2/release-stress.log` |

Test inventory verified via `grep -c '^@(test)' odin/pdf_cache/*_test.odin`: `core_test.odin` (20), `cache_test.odin` (15), `release_test.odin` (6), `differential_test.odin` (3), `integration_test.odin` (2), `metal_test.odin` (2) = **48** tests total.

---

## Round 1 Finding Audit

| # | Severity | Finding | Verification Result |
| --- | --- | --- | --- |
| 1 | **High** | `cache_release_consumer` cancelled unrelated source's running job | **Verified fixed.** `Page_Bitmap_Cache.running_rec` (`cache.odin:103`) is set/cleared under `c.mu` alongside `running`/`running_token` (`cache.odin:162-164, 172-174`) before `task.rec.users -= 1` (`cache.odin:177`), so it never dangles. `cache_release_consumer` (`cache.odin:611-614`) cancels `c.running_token` only when `c.running && c.running_rec == rec && c.running_token.cell != nil`. Covered deterministically with two distinct `Fake_Source` instances in `test_release_of_one_source_leaves_the_other_sources_running_job_alone` and `test_release_while_own_source_renders_still_cancels_and_waits` (`release_test.odin:50-120`). |
| 2 | **Medium** | Worker leaked `default_temp_allocator` and bypassed `c.allocator` | **Verified fixed.** `cache_init` binds `context.allocator = allocator` around `thread.create_and_start_with_data(c, worker_main)` with `nil` `init_context` (`cache.odin:133-136`). `worker_main` binds `context.allocator = c.allocator` (`cache.odin:150`) and calls `free_all(context.temp_allocator)` after each `execute` (`cache.odin:169`). Independently confirmed against Odin `dev-2026-12` stdlib (`core/thread/thread.odin:610-639`, `core/thread/thread_unix.odin:50-54, 96-100`, `base/runtime/default_temp_allocator_arena.odin:126-128, 164-188`): `new(Thread)` draws from `c.allocator` and stores `creation_allocator` for `thread.destroy`; `init_context == nil` assigns a dedicated thread-local `default_temp_allocator` (backed by `default_allocator()`) and calls `arena_destroy` on worker exit before `thread.join` returns; `arena_free_all` frees extra blocks and resets the first block's `used = 0`. Verified by `test_worker_temp_allocations_and_context_are_owned_by_the_worker` and `test_thread_record_is_allocated_from_the_cache_allocator` (`release_test.odin:191-240`). |
| 3 | **Medium** | `cache_release_consumer` left released source's finished slots in `c.done` | **Verified fixed.** After waiting for `rec.users == 0`, while still holding `c.mu`, `cache_release_consumer` reverse-scans `c.done`, frees and removes every slot with `c.done[di].key.source_id == rec.id`, and calls `sync.cond_signal(&c.work_cv)` if any slot was removed (`cache.odin:618-631`). Because `execute` initializes `slot.key = t.key` unconditionally (`cache.odin:216`) and `c.allocator` never takes `c.mu`, freeing under `c.mu` is exact and deadlock-free. Verified by `test_release_discards_a_completed_but_unpolled_slot_of_only_that_source` and `test_release_with_a_full_done_list_unblocks_the_other_source` (`release_test.odin:123-188`). |
| 4.1 | **Low** | Missing `c.life == .On` guards | **Verified fixed.** Added `ensure(c.life == .On, "cache is not initialized")` to `cache_set_visible`, `cache_mark_painted`, `cache_get`, and `cache_discard_pending_as_window_closed` (`cache.odin:316, 321, 533, 567`). |
| 4.2 | **Low** | Unchecked addition in `cache_request` | **Verified fixed.** `page.checked_add(len(c.images), job_count(&c.core))` used at `cache.odin:359-360`. |
| 4.3 | **Low** | Unchecked `append` on unreachable branch in `complete` | **Verified fixed.** `core.odin:672-677` returns `.Refused, res` without calling `append(&c.deferred, key)`. Unreachable through public API; Rust differential, Lean proofs, Quint, and replay unaffected. |
| 4.4 | **Low** | Non-atomic `render_calls` read | **Verified fixed.** `integration_test.odin:56, 59` now use `intrinsics.atomic_load(&src.render_calls)`. |
| 4.5 | **Low** | Stale docs in `implementation.md` and `tests.md` | **Verified fixed for accuracy** (Metal failure behavior and OOM deferral semantics corrected). See non-blocking note below regarding the pre-verification status banner. |

---

## Scope & Preservation Check

- `odin/pdf_cache/review.md`: preserved untouched.
- `odin/pdf_cache/proofs/Cache.lean`, `odin/pdf_cache/cache.qnt`, `odin/pdf_cache/replay/main.odin`, `odin/pdf_cache/image.odin`, `odin/pdf_cache/metal_test.odin`: preserved untouched.
- `tests/pdf_cache_oracle/*`, `mise.toml`, `odin/page`, and all neighboring packages: untouched (`git diff --stat -- mise.toml tests/pdf_cache_oracle odin/page` is empty).

## Non-Blocking Notes

1. `implementation.md` and `tests.md` still carry the Round 2 pre-verification notice ("not compiled or run in this session") written before this review executed `mise run test:pdf-cache`; this review (`review-r2.md`) supersedes that status with full passing verification evidence.
2. `test_release_while_own_source_renders_still_cancels_and_waits` (`release_test.odin:107`) reuses `release_later` (40ms delay) from `cache_test.odin:435-439` to unblock the own-source render while `cache_release_consumer` waits; it passed all 4 full-suite runs and 20/20 consecutive `-o:speed` stress runs.

---

## Residency test mapping

This section records a mapping and adds no verdict. `crates/emaki-pdf-gpui/tests/cache_residency.rs` maps to `core_test.odin`. Each of its six cases has an Odin test with the same behavior. They are `test_scroll_bounded_residency_and_one_drop_per_painted_eviction`, `test_shared_source_release_and_closed_window`, `test_offscreen_withdraws_only_its_union_demand`, `test_entry_and_byte_pressure_defer_without_retry_loop`, `test_retry_when_other_consumer_withdraws_and_stale_jobs_are_discarded` and `test_refuses_oversized_item_and_stale_generation`. `crates/emaki-pdf-gpui/tests/spike_residency.rs` maps to `test_zoom_spike_records_bounded_residency`, which expects 281 samples, 140 delivered drops in insertion order and zero bytes, jobs and entries after close. `integration_test.odin` adds exact pixels and bytes through the wrapper and `release_test.odin` covers release while a source renders.
