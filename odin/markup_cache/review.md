# Review: `odin/markup_cache`

## Verdict

**REJECTED (`approved: false`)**

Checked the full workspace diff against baseline commit `dbd6aca` (no edits outside `odin/markup_cache/`; `odin/markup/` is unchanged), the fresh verification log [markup-cache-workflow.log](../../.raven/markup-cache-workflow.log) (backed by [commands.log](../../.raven/markup-cache-4jkkbzt9/commands.log)), the approved design [design.md](design.md) and [design-review.md](design-review.md), the implementation and test records ([implementation.md](implementation.md), [tests.md](tests.md)), the Rust references under `.raven/markup-reference/`, and every source file in `odin/markup_cache/`.

Although the 14 existing package tests pass under debug (`-o:none -debug`) and optimized (`-o:speed`) `-vet` builds with memory tracking, the submission is **far from complete** and contains **blocking defects** across the gate script, production code, and multithreaded tests.

---

## Blocking Findings

### 1. False-Passing Partial Gate and Unexecuted Mandatory Verification (`check.py`, `.raven/markup-cache-workflow.log`)

- [check.py](check.py#L96-L114) exits **`0`** and logs `GATE PASSED (partial)` while recording **9 mandatory gates as `UNEXECUTED`**:
  1. Lean proofs (`proofs/Verified.lean`, `proofs/Oracle.lean`), warning-as-error compilation, theorem-by-theorem axiom audit, and Odin oracle vector harness (`tests/oracle/`): **not written, not executed**.
  2. Quint model (`cache.qnt`), Rust-backend directed/random simulation, and strict production replay (`tests/replay/`): **not written, not executed**.
  3. `raven quint shrink` foreground runner verification and trace shrinking: **not written, not executed**.
  4. macOS arm64 `-sanitize:thread` intentionally racing barrier control (nonzero + `ThreadSanitizer: data race`), its synchronized twin, and the full synchronized package suite: **not written, not executed**.
  5. Allocation-failure ordinal sweeps / fault injection (`init`, key prepare, cold multipage payload, hit, shared leader copy, joined copy, negative fallback, temporary failure, transport-error unwind dummy allocations): **not written, not executed**.
  6. All 11 exact mutation controls from `design.md` lines 132–145 (isolated copies, green unmodified originals, exact mutant diagnostics, clean post-restoration reruns): **not written, not executed**.
  7. External public consumer (`consumer/main.odin`) exercising `markup.parse`/`cache.render`/`markup.view`/`markup.result_destroy` and `otool -L` linked-library check: **not written, not executed**.
  8. Package-boundary `deps.py` check on production `markup`, `markup_cache`, and `consumer` (`--forbid-tests-under`, forbidding `vendor/raven`, `vendor/gekko`, fixtures, and engine deps): **not executed**.
  9. Existing `odin/markup/check.py` gate and repository `mise run test`: **not executed** (contradicting the docstring in [check.py](check.py#L7-L9), which claims it runs the existing markup package tests).
- Exiting `0` on a partial run violates [design.md](design.md#L153) ("reject missing end markers, skipped checks and partial logs").
- [check.py](check.py#L39-L43) overrides `ODIN_BUILD_ROOT` to `OUT / "build"` instead of resolving the inherited build root via `scripts/odin_paths.py`, and never cleans up `RUN_DIR` on exit (`AGENTS.md`, [design.md](design.md#L146)).
- [check.py](check.py#L88-L95) does not verify exact executed test names (only total count via regex) and uses a coarse `"ERROR" in out or "WARNING" in out` substring check.

### 2. Production Code Defects and Deviations from Approved Design

1. **`u64` epoch-exhaustion bug in `invalidate` ([cache.odin](cache.odin#L254-L262)):**
   - Line 255 unconditionally calls `cancel_pending(st, .Cancelled)`, which transitions `st.active.decision` from `.Pending` to `.Failed`.
   - When `st.epoch == max(u64)`, line 258 then calls `cancel_pending(st, .Closed)`, which is a guaranteed no-op because `cancel_pending` checks `st.active.decision == .Pending`. The pending flight never receives `.Closed` as intended by line 258.
2. **Wrong error precedence between `Closed` and `Recursive` ([render.odin](render.odin#L341-L350)):**
   - `render` checks `top_ctx` (returning `.Recursive`) **before** locking `st.mu` and checking `st.closed`.
   - Violates [design.md](design.md#L40) ("Under the index mutex reject closed, then same-cache recursion, then capacity exhaustion"): if the cache is closed while a host callback is running and that callback re-enters `render`, it returns `.Recursive` instead of `.Closed`.
3. **Missing `index.odin` transition separation ([design.md](design.md#L80), [render.odin](render.odin), [cache.odin](cache.odin)):**
   - `index.odin` does not exist. All locked transitions (`register`, `probe`, `join/recheck`, `resolve`, `detach`, `release`, `invalidate`, `close`, `drain`) are interleaved with `sync.mutex_lock`/`unlock`, `sync.cond_wait`, host invocation, and `m.render`, preventing Quint replay from calling the exact production transition procedures.
4. **Key allocation timing and dangling borrowed key in retired `Flight` ([render.odin](render.odin#L139-L145), [render.odin](render.odin#L220-L244)):**
   - `Entry` and owned `key.text` are allocated in `finish_leader` *after* invoking the host rather than before host work, violating [design.md](design.md#L44) and [design.md](design.md#L56) ("Allocate and copy the bounded key outside, swap to owned key under lock, recheck cancellation before work... Key allocation failure follows the same resolution before invoking the host").
   - `f.key` is never cleared under lock on leader exit, leaving a borrowed pointer into the leader's document inside a retired `Flight` while followers still hold `f.refs > 0` ([design.md](design.md#L56)).
5. **Slot pool, checked refcounts, pin accounting, and post-unlock field reads ([cache.odin](cache.odin#L53-L93), [cache.odin](cache.odin#L265-L266), [cache.odin](cache.odin#L283-L284), [cache.odin](cache.odin#L297)):**
   - Deviates from [design.md](design.md#L51) and [design.md](design.md#L60): lacks the fixed `32 + 128` slot pool + free list, lacks checked refcount saturation checks, lacks a dedicated `pins` counter checked by `destroy`, and lacks maintenance serialization for concurrent clears.
   - `invalidate` (line 266) and `close` (line 284) read `st.allocator` *after* releasing `st.mu`; copy `a := st.allocator` before unlock.
6. **Dead `charge_of` and unaligned `png_charge` ([budget.odin](budget.odin#L68-L76), [render.odin](render.odin#L193-L202)):**
   - `budget.odin:charge_of` is dead code. `render.odin:png_charge` duplicates the page-length fold against `m.MAX_RENDER_PNG_BYTES` instead of calling `charge_of` with `st.limits.entry` so that the Lean-verified charge fold is what production executes ([design.md](design.md#L73)).

### 3. Racy, Timing-Only, Misleading, and Omitted Native Tests (`cache_test.odin`)

1. **Data race on unsynchronized `Tracking_Allocator` across threads ([cache_test.odin](cache_test.odin#L85), [cache_test.odin](cache_test.odin#L290), [cache_test.odin](cache_test.odin#L298-L386)):**
   - All three threaded tests pass raw `context.allocator` (`mem.Tracking_Allocator` under `ODIN_TEST_TRACK_MEMORY=true`, which is not thread-safe) into `init(&c, ...)` and allocate/free concurrently from worker threads and the main thread. This violates [design.md](design.md#L30) and will race under `-sanitize:thread`. Wrap the tracking allocator with a mutex-synchronized allocator shared by all threads.
2. **Timing-only false-positive coalescing test ([cache_test.odin](cache_test.odin#L313)):**
   - `duplicate_cold_misses_coalesce_into_one_host_call` relies on `!sync.sema_wait_with_timeout(&h.entered, 200 * time.Millisecond)` instead of deterministically waiting for follower attachment (`f.refs == 2`) before releasing `h.gate`. If thread scheduling delays `t2` beyond 200 ms, `t2` observes a warm hit instead of coalescing on the cold flight and the test still passes.
3. **Misleading / omitted follower test ([cache_test.odin](cache_test.odin#L364-L386)):**
   - `invalidate_cancels_parked_leader_and_follower` spawns only a leader and never spawns or attaches a follower.
4. **Omitted Rust fixtures and acceptance-matrix coverage ([design.md](design.md#L100-L127)):**
   - Missing all Rust `src/tests.rs` fixtures (`standalone_typeset_pages`, `explicit_page_break_is_preserved`, `rejected_inputs_remain_visible`, `djot_embeds_and_literal_code`, `fenced_math_has_compact_dimensions_and_unclosed_source_is_visible`, `embedded_drawing_uses_intrinsic_size_for_absolute_shapes`, `djot_structure_anchors_and_styles`, `images_without_alt_remain_visible`, `asset_discovery_skips_typeset_and_literal_content`) and direct-vs-cached public rendering comparisons.
   - Incomplete `src/typeset/cache/tests.rs` parity: missing duplicate attachment check + 5 s warm guard while cold is parked; missing per-syntax negative caching (`Typst` fail vs `Latex` succeed) and parked `Worker_Failed` with attached waiter; missing integrated end-to-end FIFO/byte-budget (`a,b,c`, oversized coalescing with 2 readers, 32 numbered failures at 0 bytes).
   - Missing native tests for: all 5 syntaxes × 4 placements, inline vs. typeset routing, absent callbacks, no retry; preflight `.Limited` (64/65, >64 KiB body) and blank body bypassing cache; per-caller fallback text on equal keys with distinct spans/documents (never caching fallback text); anchor-independent reuse after destroying document 1 and poisoning host buffers; malformed replies (`Text`/`Pages`, UTF-8, PNG signature, dims, pixels, pages, cumulative PNG, inline text); single-field key differentiation (including NUL, trailing newline, distinct buffers); no hit promotion (fill 32, hit oldest, insert 33rd); parked-copy non-blocking; max simultaneous host work == 1; different-key waiters retrying/merging; injected spurious broadcasts; same-key vs. different-key recursion; `invalidate` during preparation/work and repeated `invalidate`; `u64` epoch exhaustion; `close` before/during/after publication; `destroy` returning `.Busy` with live registered render; capacity 128/129 `.Busy`; nil `State` with `.None` allocator error; stale 64 MiB reply zero-PNG-copy verification; cross-thread owner read/free across eviction, clear, and destroy.
5. **Stale documentation ([tests.md](tests.md)):**
   - Still states `Status: NOT TESTED` and refers to an older `exit 2` log; update after running the complete gate.

---

## Required Actions Before Re-Review

1. Refactor locked transitions into `odin/markup_cache/index.odin` matching `design.md` (fixed slot pool, checked refcounts, `pins` accounting, pre-host key allocation, cleared `f.key`, `Closed`-before-`Recursive` precedence, fixed `max(u64)` epoch-exhaustion `cancel_pending`, `charge_of` wired into production, `st.allocator` read before unlock).
2. Implement and verify Lean `proofs/Verified.lean` and `proofs/Oracle.lean` with warning-as-error build, axiom audit, and `tests/oracle/` Odin vector checks.
3. Implement `cache.qnt`, `tests/replay/` (allocating `CACHE_ITF` with `context.allocator` per `design-review.md`), Rust-backend directed/random ITF simulation, strict production replay in both builds, and `raven quint shrink` verification.
4. Build the synchronized tracking allocator wrapper and implement the full Rust fixture correspondence, deterministic barrier/rendezvous concurrency suite (eliminating all timing-only checks), OOM/fault-injection ordinal sweeps, and macOS arm64 `-sanitize:thread` racing control + synchronized twin + package suite.
5. Add `consumer/main.odin`, all 11 isolated mutation controls with green originals and post-restoration reruns, `deps.py` + `otool -L` checks, and run `odin/markup/check.py` plus `mise run test`.
6. Update `odin/markup_cache/check.py` to enforce every gate (never exiting `0` on unexecuted/skipped checks), use `scripts/odin_paths.py` scratch cleanup discipline, and produce a fresh passing `.raven/markup-cache-workflow.log` from `mise run build:port-raven` and `mise exec -- python -B odin/markup_cache/check.py`.
