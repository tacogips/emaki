# Decor implementation

Package `odin/decor` (`package decor`), Odin dev-2026-12, macOS. Port of
`.raven/emaki-baseline` `crates/emaki-core/src/{decor,palette}.rs` and
`proofs/Emaki/Decor.lean` at `6937479`. It imports only `../document`. Design:
`design.md` in this directory.

## Verification

`mise run test:decor` runs strict native tests, audits Decor.lean and
replays 100 Quint histories against the real document and decoration
store. The coordinator also ran 1,000 simulations with seed 12345.
These checks exercise owner precedence, edits, selection of visible
ranges and allocation failures. The proofs model the pure operations.

## Files

| File | Contents |
| --- | --- |
| `palette.odin` | `Rgba` (`[4]f32`), construction, u8 conversion, alpha helpers, hex parsing, sRGB transfer, luminance, contrast, ink choice, OKLab, mix, 30 token defaults, owned `Palette`, `line_token_range`, shared `Error` |
| `decor.odin` | Marks, line formats, styles, `Decor_Store`, set/clear, edit mapping, ordered traversal, resolution, precedence resolvers, `combine_opacity` |
| `index.odin` | `Decor_Index`: viewport span/point/format queries, ordinal lookup, row boundaries |
| `helpers_test.odin`, `decor_test.odin`, `palette_test.odin` | Unit tests |
| `proofs/Decor.lean` | Self-contained Nat byte-count model: mapping bounds, collapse, min-width retention, anchors, precedence, fixed-point opacity |
| `decor.qnt` | Bounded model with independent invariants (`safe`) |
| `replay/main.odin` | ITF replay against the real document and decor, plus a negative control |

## Decisions

- **Tables are sorted dynamic arrays**, not maps: owner bytes ascending is the
  physical order, so traversal is deterministic, lookups are binary search with
  no allocation, and every commit step is allocation-free after staging. The
  palette token table is the same shape and is an owned copy of the defaults.
- **Strong guarantee by staging.** `store_set_*` builds the new entry (key,
  list, marker blob) and reserves table capacity first; only then does it swap
  and free the old entry. Inputs that alias the replaced key, list or marker
  strings are therefore read before anything is freed. Mapping preflights every
  endpoint with `edit_map_pos` before compacting in place, so it cannot fail
  half way. Revision overflow is rejected before mutation.
- **Marker strings** of a store entry live in one blob per owner; a mapped drop
  does not shrink the blob (it is freed with the entry). Resolution copies into a
  fresh blob owned by `Resolved_Lines`.
- **Index** holds values (offsets and ordinals), never pointers into entries.
  Keyed by store `uid` (process-unique, never reused), store revision, document
  pointer and a **caller-supplied generation that the caller must bump whenever
  the document text changes or is reset**. A failed rebuild leaves the previous
  key and arrays, so the old index cannot serve a new key. Queries size the
  caller scratch first (`reserve`), then fill, so they leave it untouched on OOM
  and do not allocate when it is already large enough.
- **Queries**: spans use an implicit balanced interval tree over start-sorted
  records with subtree max end (`idx.visited` counts nodes of the last span
  query); points and formats use binary search; multi-line format queries are
  re-sorted by ordinal. Zero-length marks without a width are kept in the store
  and all-marks traversal but are not indexed (they cover nothing).
- **Mapping is the caller's second step.** `store_map_through_edit` must be
  called only after `document_apply_edit` reported `applied`. The package never
  infers an edit and never maps on reset.
- `Rgba` is `[4]f32` so the metalview syntax consumers can use
  `palette_token_color` directly as `([4]f32, bool)`. Metalview's white palette
  differs from the fallback (keyword `#7131A1` versus `#81A1C1`); its policy is
  untouched and a caller can load those colors with `palette_set_token`.
- `rgba_parse_hex` trims with `strings.trim_space` (Unicode White_Space, the same
  set as Rust `trim`). Pair parsing accepts a leading `+` plus one hex digit like
  Rust `from_str_radix` and rejects `-`. Non-ASCII payloads return absence rather
  than panicking.
- `cbrt` is `pow` plus one Newton step in f64 (no `math.cbrt` assumed). The
  encode exponent is divided at run time in f32 like the baseline.

## Known gaps and honest caveats

- **No Rust-executed fixtures.** The 30 token triples, fallback fields and the
  numeric checks were transcribed from the baseline source, not produced by
  running Rust. The OKLab *midpoint* is checked as the Oklab average within 5e-3,
  not against a Rust-printed value; generate one with the baseline test harness
  and tighten `test_oklab_round_trip_mix_and_gamut` when possible.
- f32 results may differ from Rust in the last bit (`math.pow` implementation);
  tests use 1e-6 to 1e-3 tolerances as the design requires.
- Lean proofs do not cover native f32, UTF-8, allocation, ordering, revision or
  the index. `Decor.lean` was edited on disk by someone else after I wrote it:
  `mapPos_before_edit` and `mapPos_after_edit` now use `rw [ite_eq_left h]` /
  `rw [ite_eq_right h1, ite_eq_left h]` instead of my `if_pos`/`if_neg`. I did not
  revert it, but I could not check that those lemma names exist with the needed
  statement; if the prove run fails there, switch back to `if_pos`/`if_neg`.
- `decor.qnt` was likewise touched on disk (parameter `iff` renamed to
  `inputFormats`); the state variables are unchanged and the replay matches them.
- The Quint model and Lean file have never been parsed by their tools.
- The index does not provide a per-glyph API by design: use one
  `index_query_spans` per row, `index_row_boundaries` once per row, then walk runs.

## Checks to run (from the repository root; none were run)

Create `.raven/logs` first if it does not exist. Run each in the foreground and
record the exit status and complete log path.

```sh
odin test odin/decor -vet -out:.raven/decor-unit > .raven/logs/decor-unit.log 2>&1
odin build odin/decor/replay -vet-packages:main -out:.raven/decor-replay-bin > .raven/logs/decor-replay-build.log 2>&1
.raven/raven lean prove odin/decor/proofs/Decor.lean > .raven/logs/decor-lean.log 2>&1
.raven/raven quint check odin/decor/decor.qnt > .raven/logs/decor-quint-check.log 2>&1
RAVEN_RUNNER=odin/decor/replay .raven/raven quint test odin/decor/decor.qnt safe 100 60 12345 > .raven/logs/decor-quint.log 2>&1
```

Require: all tests pass with zero leaks; the Lean axiom audit line reports only
`propext`/`Classical.choice`/`Quot.sound` and no `sorry`; the replay completes
every trace (an incomplete log is inconclusive). On a replay divergence keep the
seed and ITF under `.raven`, minimize, and only then check it in under `tests`.

Suggested `mise.toml` task for the coordinator (not added here):

```toml
[tasks."test:decor"]
depends = ["build:port-raven"]
run = [
  "odin test odin/decor -vet -out:.raven/decor-test",
  ".raven/raven lean prove odin/decor/proofs/Decor.lean",
  ".raven/raven quint check odin/decor/decor.qnt",
  "RAVEN_RUNNER=odin/decor/replay .raven/raven quint test odin/decor/decor.qnt safe 100 60 12345",
]
```

## Coverage map (what each layer is meant to show)

| Area | Where |
| --- | --- |
| Rust fixtures, mapping, multibyte, bias, interior, reversed endpoints, rejected edits | `decor_test.odin`, `decor.qnt` (`inv_edit`), `Decor.lean` |
| Order, filtering, duplicates, revision, overflow rollback | `decor_test.odin`, `decor.qnt` (`inv_rev`, `inv_order`) |
| Stale ranges, EOF clamp, CRLF, trailing empty line | `decor_test.odin`, replay (`reset` op) |
| Ownership: alias, clone, double destroy, OOM sweeps, leaks | `decor_test.odin`, `palette_test.odin` (tracking + fail-nth allocators) |
| Index vs full ordered filter, ties, touching, nested, scale, warm reads | `decor_test.odin`, replay (indexed queries) |
| Colors, tokens, highlight tags, overrides, removal, numerics | `palette_test.odin` |
| Precedence masks (plain 8, rich 32, weight) | `decor_test.odin`, `Decor.lean` |
| Wrong bias / reversed owner order detection | `replay/main.odin` `negative_control` |

## Round 2: review.md findings

| # | Finding | Change |
| --- | --- | --- |
| 1 | `Mark::map_through` private | `map_mark` is now the exported `mark_map_through(m, edit) -> (out, kept, ok)` in `decor.odin`; `store_map_through_edit` calls it |
| 2 | Dead blob bytes in `store_resolve_line_formats` | Total is summed from surviving `gutter_marker.text` with `.Overflow` guards on row and byte counts; `store_map_through_edit` frees and nils `e.blob` when every format of an owner was dropped (the blob never aliases `edit.insert`) |
| 3 | `check_store` used `assert` | Now `ensure`, so it holds under `-disable-assert` |
| 4 | Mutable `DEFAULT_TOKENS` | `@(rodata)` |
| 5 | Linear stale-tail scan in `index_query_points` | `points_upper_bound` binary search |
| 6 | Test gaps | `round2_test.odin`: zero `min_width`, baseline OKLab midpoint (1e-4), `include_eof` false/true, growth-path OOM sweeps with retry, `index_prepare` OOM at each allocation |
| 7 | Hygiene | `index_prepare` stops allocating after the first failure; `index_row_boundaries` clips `hi` to `doc_len`; vacated tail slots are zeroed in `store_clear_*` and `palette_remove_token` |
| 8 | Stale docs and invalid `odin check -out:` | Replay command is now `odin build odin/decor/replay -vet-packages:main -out:.raven/decor-replay-bin`; the pinned Raven `-vet` findings in `vendor/raven/quint-odin` are an upstream fix handled separately |

Only files under `odin/decor` changed; `mise.toml` was not touched.

**Status: NOT COMPILED OR RUN in this round.** The shell refused every
`odin` and `raven` invocation, so these edits and `round2_test.odin` are
unverified. Run the commands under "Checks to run" first.
