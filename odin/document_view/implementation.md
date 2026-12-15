# Implementation: `odin/document_view`

## Verification

Run `mise run verify:document-view` from the checkout root. The [test
matrix](tests.md) covers the read-only model, layout comparison, allocation
failure and replay. The separate [review](review.md) records the evidence
from the approved candidate.

During integration, the two publication passes were changed to fetch the
owner ID and both endpoints in one lookup per visible row per pass. This
keeps the validation pass allocation-free and avoids looking up an entry
twice for its start and end. A line in an empty stream still has no owner.

## What exists

Production package `document_view` (imports only `base`, `core` and the
approved owners `decor`, `document`, `editor`, `heightmap`, `highlight`,
`lasso`, `rich`, `stream`; no `rich_layout`, `lasso/layout`, Gekko or Metal):

| File | Contents |
| --- | --- |
| `view.odin` | `View` (zeroable handle to private `State`), `init`/`destroy`, `set_source` (Text, Rich, Stream, Entries), `refresh_stream`/`refresh_entries`, staged generation (`stage_gen`) with single-pointer commit, model queries, directed selection, heightmap and mark reads |
| `model.odin` | `Entry`, checked `extend_extent`, `line_in_entry`, `localize`, `decide_anchor_line`, two-pass `build_entries`, `entry_ordinal` (dense direct / sparse binary search), `entry_of_line` |
| `anchor.odin` | pending anchor capture/restore, `set_viewport_height`, `scroll_to`, `measure` (preflights map revision, `Block_Entry` capacity and finite total height before any setter) |
| `styles.odin` | linear literal `search_marks`, `rich_marks` (styles.rs mapping, store order), `search`, `query` |
| `snapshot.odin` | `Live`, `Pass`, `Layout_Row`, `Run`, `Media`, `publish` (identity conflicts retire the pair), `frame`, `is_current`, `block_text`, `invalidate`, controller delegates, `stroke`; `build_frame` validates every row and run and checks cardinalities before allocating |
| `example/main.odin` | external consumer through `-collection:emaki=odin` (real `stream` producer, refresh, search, selection, publish, lasso, rich store with media, tracking allocator) |
| `proofs/Verified.lean`, `proofs/Oracle.lean` | Nat specifications of the four checked decisions, theorems, executable vector generator |
| `document_view.qnt`, `replay/main.odin` | Quint model and strict ITF replay through the real production calls |
| `darwin_oracle/` | Darwin-only child (`#+build darwin`) against real `rich_layout` and `lasso/layout` |
| `*_test.odin` (`#+test`) | headless tests, Lean vector comparison, allocation fault sweeps |
| `check.py` | package-scoped gate |

Reuse and non-duplication: the engine (`editor.Engine`, read-only) owns text,
clean baseline, line starts, decor and the height map. The view stores entry
offsets (`O(E)`), an optional sorted id array, the query string and a pending
anchor. The lasso controller is the existing `lasso.Controller` embedded by
value; frames are the existing `lasso.Frame`/`lasso.Snapshot`.

## Public API

`init`, `destroy`, `set_source -> (lasso.Event, Error)`, `refresh_stream`,
`refresh_entries`, `text`, `generation`, `source_kind`, `version`, `language`,
`line_count`, `line_range`, `block_of`, `entry`, `entry_at`, `entry_count`,
`last_line`, `search`, `query`, `mark_count`, `mark_at`, `selection`,
`set_selection`, `selected_text`, `scroll_top`, `scroll_to`,
`set_viewport_height`, `viewport_height`, `line_start`, `total_height`,
`measure`, `invalidate`, `publish`, `frame`, `is_current`, `block_text`,
`start`, `move`, `release`, `retry`, `tick`, `escape`, `stroke`.

Deliberate differences from design.md wording: `publish` returns
`(revision, Error)` (the "status" is the `Error`); `is_current` takes
`Maybe(u64)` while `block_text` takes a plain revision; rich marks are read
back from the engine's decor store (owners `document-rich`, `document-search`);
`Entry` is a public value with `start`, `end`, `first_line`, `line_count`.

## Known deviations

1. **Height overrides are not carried across a refresh.** A refresh builds a
   fresh engine with default heights and restores the anchor against them; the
   host re-submits the complete override set with `measure`, and
   `needs_reprepaint` then reports the change. The Rust engine keeps its map.
2. `heightmap` setters trap on allocator exhaustion of the map allocator; this
   is documented and never claimed as recovered. `measure` refuses
   conservatively (`Overflow`) before any setter when revision, capacity or
   total height would trap.
3. The pending anchor has no public accessor, so the Quint model's `pa` is
   model-internal and observed only through consequences (scroll, text,
   version) in the replay.
4. `check.py` is package-scoped and does not run repository-wide
   `mise run test`; run it separately.

## Costs

* `set_source`/`refresh`: two passes over entries, one join copy, engine init,
  search `O(B + Q)`; sparse adds `O(E log E)`. Peak = old + staged engine + join.
* `entry`/`block_of`: `O(1)` dense, `O(log E)` sparse or by line.
* Equal-version `refresh_*`, `frame`, `is_current`, `block_text`, cached
  `search`: constant and allocation-free (asserted with a counting allocator).
* `publish`: `O(R + T log T + M)` plus one `O(log E)` lookup per visible row per pass,
  the result is exactly two slices.

## Lean scope

`proofs/Verified.lean` covers
`extendOk_iff`, separator fit, count positivity, contiguity of adjacent line
intervals, `lineIn_iff`, last-line membership, adjacent disjointness,
`localize` iff and reconstruction, and the anchor kind/line bounds. UTF-8
boundaries, binary search, f32 thresholds, allocators and integration are
native-test territory. `Oracle.lean` prints three vector families;
`vectors_test.odin` compares every field with the private helpers.
