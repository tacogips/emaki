# odin/text_cache implementation

## Validation

The rich editor uses a persistent workspace. The public uncached build
remains the differential oracle. The measured warm frame hit both cache
levels without constructing CoreText lines or a typesetter. It made zero
cache store allocation calls and 69–71 build allocator calls. See [tests](tests.md)
for scope and reproduction.

## Layout

- `keys.odin` – `Shape_Key` / `Layout_Key`, preflight, FNV-1a digests, exact
  equality (signed zero normalised through `f32_bits`).
- `cache.odin` – generic `Cache($S,$L)`: two layers (width-independent shape,
  width-dependent layout), stable nodes, chained index, 64 inline tickets,
  pins plus parent edges, retired-but-charged entries, atomic admission with an
  intrusive victim list, separate age-ordered lists for layouts and shapes,
  and checked epoch/serial/pin/id/edge counters.
- `cache_test.odin` – collision, lifecycle, ownership, budget, exhaustion and
  allocation-failure tests with a ledger allocator.
- `cache.qnt` – Quint model (`safe` invariant, `no_*` reachability witnesses,
  directed `*Test` runs). `replay/main.odin` replays ITF traces against the
  production cache. `SHAPE_BASE`/`LAYOUT_BASE` are 0 in source and rewritten
  in a scratch copy by `check.py` from `replay constants`.
- `proofs/Verified.lean` – admission arithmetic, checked counters, age
  threshold, lattice progress, edge counting, charge sums.
- `odin/rich_layout/{preflight,cache}.odin` – adapter; edits to `native.odin`,
  `build.odin`, `plan_types.odin` for integration (`build_commands` uses the
  workspace cache; `build` stays uncached for differential tests).

## Differences from the Rust original

- No `TextRun.background_color` / `UnderlineStyle.wavy` in keys (not in the
  Odin model).
- Font size is an explicit key field.
- A width miss reuses the cached shape and only recomputes the layout.
- Admission is atomic (plan, then commit) rather than evicting stale entries
  with overdraft permitted; bounded bytes include shared references.
- Eviction orders stale entries first, then layouts before shapes within each
  age class, then last epoch and ID. A shape becomes eligible after the plan
  accounts for every child edge.
- `Limits.min_buckets` and the intrusive victim list make failure injection
  deterministic.
- CoreFoundation ownership is counted completely by a per-thread ledger in
  `rich_layout/native.odin` (every Create/Copy result, `CFRetain` and
  `CFRelease` the package makes, including CTFont tables and entry
  destruction). `Native_Probe.cf_retains/cf_releases` remain as a narrower
  measurement of segment handles only.

## Hardening in the latest round

- `init` refuses a live cache (`Busy`) before issuing an owner id;
  `workspace_init_with_cache` refuses a live workspace (`Invalid_Data`).
- `shape_key_bytes` and the rich_layout entry costs use checked multiply/add
  (`Byte_Sum`); overflow yields `Invalid` / the maximal cost, never a wrapped
  charge. `prepare_node` checks the result.
- `restore_layout_row` separates a missing shape (`Native`) from an allocation
  failure (`Out_Of_Memory`); a failed layout capture notes a bypass.

## Verification and limitations

Run `mise run verify:text-cache` for the native, replay, mutation and Lean
checks. The gate is included in `mise run test`. See [tests](tests.md).

- Moving a background between existing run boundaries reuses the shape.
  Introducing a new boundary changes the sequence of run lengths in the
  key and can require shaping again. The cache preserves these splits to
  match the uncached rendering path.
- Lean proves the mathematical statements; the Odin helpers are tied to them
  only by exact-arithmetic tests.
- No timing claims; the measurement reports counters only.


## Pipe tables and editor geometry

`raise_budget` updates the byte budget only when the cache is ready, enabled and the new budget is larger. The retained-byte invariant continues to hold.
Publishing or advancing a node's epoch inserts it in its kind's list by
`(last_epoch, id)`. Retirement unlinks it before reclamation. The two node
links add 16 charged bytes per node on arm64 and require no separate allocation.
Resize timing and retained bytes are recorded in
[Pipe tables](../../docs/migration/emaki-pipe-tables.md#results).
