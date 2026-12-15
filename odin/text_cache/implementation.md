# odin/text_cache implementation

## Validation

The rich editor uses a persistent workspace. The public uncached build
remains the differential oracle. The measured warm frame hit both cache
levels without constructing CoreText lines or a typesetter. It made zero
cache store allocation calls and 69 build allocator calls. See [tests](tests.md)
for scope and reproduction.

## Layout

- `keys.odin` – `Shape_Key` / `Layout_Key`, preflight, FNV-1a digests, exact
  equality (signed zero normalised through `f32_bits`).
- `cache.odin` – generic `Cache($S,$L)`: two layers (width-independent shape,
  width-dependent layout), stable nodes, chained index, 64 inline tickets,
  pins plus parent edges, retired-but-charged entries, atomic admission with an
  intrusive victim list, checked epoch/serial/pin/id/edge counters.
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
- Eviction ordering: (recent, shape-before-layout, last epoch, id); a shape is
  evictable only when no layout child edge remains.
- `Limits.min_buckets` and the intrusive victim list make failure injection
  deterministic.
- CoreFoundation counting in the measurement is partial (typesetter, line,
  suggest, release).

## Known limitations

- Lean proves the mathematical statements; the Odin helpers are tied to them
  only by exact-arithmetic tests.
- No timing claims; the measurement reports counters only.
