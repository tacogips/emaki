# Design Review: `odin/sprite_cache` (Re-review)

**Verdict: APPROVED (`approved: true`)**

The revised `odin/sprite_cache/design.md` resolves all six blocking findings from the prior review. Auditing the specification against `.raven/sprite-cache-reference/odin/strip_window`, `.raven/sprite-cache-reference/odin/library_window`, live `odin/strip_window/`, `vendor/gekko/text/`, `.agents/skills/odin-package-design/scripts/deps.py`, and `mise.toml` finds no remaining contradictions or feasibility blockers.

---

## Resolution Verification

1. **Strict teardown vs. unmodified `strip_window` tests (Parity / Ownership):** Resolved.
   - `sprite_cache.destroy(cache) -> bool` strictly refuses live pins or an active frame without mutating state, while returning `true` for `nil`, already destroyed, or idle caches.
   - Production `host_unwind` uses `tc_destroy_strict`, checks remaining pins after `slot_retire` before tearing down host resources, propagates `false`, retains ownership, and prevents downstream native teardown.
   - Package-private `tc_destroy` in `odin/strip_window/textcache.odin` remains un-guarded (required because untouched `independent_test.odin` lacks `#+test`) solely to drain legacy test-held pins before calling `tc_destroy_strict`, with verification that no production caller references it.

2. **`Text_Cache` / `Text_Entry` parity and `host_init` OOM routing (Parity / Bounds):** Resolved.
   - `Text_Made`, `Text_Backend`, `Text_Entry`, and `Text_Cache` alias the shared types directly; `Entry` exposes `text`, `size`, `rgba`, `scale`, `sprite`, `bytes`, `ascent`, `descent`, `advance`, and `pins: []u32` (cell row view in slot mode, `nil` in frame mode); `Cache` directly maintains `entries: []^Entry`, `bytes`, `hits`, `misses` (admissions), `evictions`, and `ready` in O(1) without mirrored storage.
   - `Backend` retains the existing `make`/`destroy` signatures with an optional diagnostic callback defaulting to `nil`, keeping all existing strip fake and GPU tests source-compatible.
   - `host_init` routes typed `tc_init_status` `.Allocation` to `Host_Status.Out_Of_Memory` and `.Invalid` to `Host_Status.Invalid`, setting `.Cache` only on success while staying well within `host_test.odin`'s 96-step allocation failure sweep.

3. **Single-frame lifecycle and `Frame_Id` contract (Parity / Ownership):** Resolved.
   - Explicitly models `Idle`, `Preparing`, `Pending`, and `Inflight` with `begin_frame`, `acquire_frame(cache, frame_id, key)`, `abort_frame`, `seal_frame`, `discard_frame`, `submit_frame`, and `complete_frame` over nonzero monotone `Frame_Id :: u64` (refusing wrap at `max(u64)`, tested via seeded same-package tests).
   - Cleanly matches Bukko's `fx_prepare -> fx_encode -> (fx_discard | observe submitted -> fx_retire)` flow without conflating pre-submission discard with GPU completion or permitting premature release on encode failure.
   - O(1) preallocated marker cell (`capacity`) and frame-stamp suffix invariants preserve exact LRU order across `Idle` transitions with zero per-frame scans.

4. **Status taxonomy, pin-exhaustion ordering, counters, and native bitmap arithmetic (Bounds / Invariants):** Resolved.
   - Defines the full 8-value `Status` enum, precedence order (readiness -> mode/phase/ID -> arguments -> counter capacity), and explicit mappings for both Strip `Text_Status` and Bukko `Cache_Error`.
   - Checks `total_pins == max(u32)` in Step 1 before lookup, make, allocation, or eviction on both hits and misses, with `row <= cell_total <= aggregate`.
   - Separates immutable-on-failure accounting counters (`hits`, `admissions`/`misses`, `evictions`) from `make_attempts` / `make_successes` and separate native stage/upload diagnostics.
   - Native make supports deferred painter setup, passes the configured allocator explicitly to `gtext.line_init` and `gtext.rasterize`, maps `gtext.Error.Allocation` distinctly from `.Shape`/`.Raster`/`.Upload`, and specifies zero-safe, overflow-free `checked_pixel_bytes` aligned with `vendor/gekko/text`.

5. **Value-transfer safety, storage/init bounds, hash determinism, and `release_slot` validation (Ownership / Bounds):** Resolved.
   - Integer cell indices (`-1` absent) and heap-allocated fixed slabs (`cells`, `buckets`, `entries`, optional `pins`) eliminate all interior pointers to the outer `Cache` struct across value transfers (`ind_cache`).
   - Exact bucket count (`2 * capacity`), checked overflow guards on `capacity`, `max_bytes`, `slot_count`, `capacity * slot_count`, and every slice byte size against `max(int)`.
   - Deterministic FNV-1a 64 over length-delimited UTF-8 and canonicalized native-width IEEE bits plus MurmurHash3 `fmix64`, with forced collision override kept `@(private)` under `when ODIN_TEST`.
   - `release_slot` places `Entry` at offset `0` of `Cell` and validates `uintptr` slab bounds and `size_of(Cell)` alignment before dereferencing, then checks `cell.live`, `live_index`, and `entries[live_index] == entry`.

6. **Verification, Lean/Quint/oracle surface, instrumentation, and Metal validation (Feasibility / Checkable Invariants):** Resolved.
   - Package layout (`odin/sprite_cache/`, `consumer/main.odin`, `replay/main.odin`, `proofs/Verified.lean`, `oracle/main.odin`, `bench/`) and `#+test` guards match `deps.py` constraints; pre-migration `deps.py` baseline on unmodified `odin/strip_window` is captured before editing live strip, and post-migration rules handle strip's untouched legacy test files cleanly.
   - Exports read-only inspection/audit APIs (`stats`, `phase`, `active_frame`, `is_protected`, `ordered_entries`, `verify_invariants`) and pure arithmetic predicates (`fits_budget`, `checked_pixel_bytes`) shared by production code, Lean oracle, and Quint replay while keeping internal mutation/index helpers `@(private)`.
   - Compile-time `#config(SPRITE_CACHE_INSTRUMENT, false)` isolates loop visit counters from timed `-o:speed` runs.
   - `check.py` runs `mise run test` from the trusted root with `scripts/odin_paths.py` temp isolation, unique `.raven/sprite-cache.XXXXXXXX` artifact directories, isolated mutation copies with checkout vendor resolution, and `MTL_DEBUG_LAYER=1` + `MTL_DEBUG_LAYER_ERROR_MODE=assert` fail-closed Metal validation checks.

---

## Non-Blocking Implementation Notes

- Reuse the same `uintptr` slab-bounds and `size_of(Cell)` alignment validation helper in `is_protected(cache, entry)` as in `release_slot(cache, entry, slot)` so foreign or misaligned pointers passed to `is_protected` never dereference out-of-slab memory.
- In `odin/strip_window/native.odin` (`native_close`), guard `gtext.painter_destroy(&app.tp)` so it runs only when `host_destroy(&app.host)` returns `true` (avoiding painter teardown if live pins cause `host_destroy` to refuse).
