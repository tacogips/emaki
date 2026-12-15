# Read-only document verification

Run `mise run verify:document-view` on macOS. Each run creates a new
`.raven/document-view-*/commands.log`. The final manifest lists the
completed checks, command count and seed. Run `mise run test` for the full
repository.

The headless suite runs 69 tests per build mode. The Lean oracle generates
876, 628 and 2,304 vectors for the three comparison groups. Quint generates
16 directed traces and 100 random traces with seed 20261216. The Odin replay
checks the same inputs in debug and optimized builds. Seven production
mutations must first pass their clean control and then fail for the expected
reason.

In `obsoleteRefreshTest`, publication while the anchor is pending returns
`Unavailable`. The replay applies a final measurement, verifies that the next
publication succeeds and then checks rejection of an obsolete refresh.

## Executed coverage

| Test file | Covers | Rust / design source |
| --- | --- | --- |
| `model_test.odin` | UTF-8 offsets for `["ab","😀c\n猫"]` (start 3, end 12, first 1, last 2); `["","日\n\n本\n",""]` (starts 0,1,11; firsts 0,1,5; end 10); empty stream vs one empty entry; sparse ids incl. 0 and max(u64); duplicates; malformed UTF-8 and invalid role; text-source line ids with CR LF; checked helpers at exact bound, one past and overflow; directed selection floor/clamp surviving refresh | model.rs `stream_offsets_map_utf8_and_multiline_entries` |
| `styles_test.odin` | search `aXa猫a`/`a` → [0,1),[2,3),[6,7), `aaaaa`/`aa` → two, cross-entry hit, empty clears, cached query, zero-hit change advances generation, malformed query; rich spans `[3,7)` exact channels, explicit false fonts, default and transparent foreground, absent fields stay absent, source switch clears rich marks, invalid spans/colors/stores | styles.rs, model.rs `search_count_and_utf8_offsets` |
| `anchor_test.odin` | anchor follows entry after earlier growth (22 → 42), bottom pin, top line preserved, missing entry falls back to the absolute line and recovers, measure tuples (metrics-only, identical repeat, stale, invalid, empty clears), viewport/scroll guards | model.rs three scroll tests |
| `snapshot_test.odin` | clipped frame (text + media from one pass), complete block text incl. offscreen ids, zero-area and reversed viewports, invalid rows then equivalent retry, monotone identities, pass/live mismatch, model change retirement, pending-anchor refusal, invalidate closing the window, stale stroke → Pending → retry emits once with Japanese text and media, second missed tick, replacement cancelling once, empty stream | snapshot.rs, layout.rs, design "Publication" |
| `lifecycle_test.odin` | guard matrix, wrong source, obsolete vs equal version, real `stream` producer with Japanese text, 200 batched appends, 1000 equal-version refreshes allocate nothing, fault sweeps for set_source, refresh, search and publish, revision/generation exhaustion | design "Faults", "Guard order" |
| `hardening_test.odin` | measure revision/total preflight; Rust scroll test 3; non-bottom resize and shrink-back; local/earlier shrink and reorder; non-final measure and `scroll_to` cancelling the anchor; rich+search layers; nonfinite span colors; per-field `Live` mutation sweep with live borrows; `marked`; Text/Rich `block_text`; selection after `destroy`; identity conflicts retire the pair; guards on zero/sourceless views; `i32` limit viewports; 5000-iteration zero-allocation unchanged frames; 3000-entry dense and sparse feeds; fault sweeps for `init`, `Rich_Source`, refresh preserving state | design "Faults", "Bounded work" |
| `vectors_test.odin` | every Lean `extend` (876), `localize` (628), `anchor` (2304) vector against the private helpers | design "Lean correspondence" |
| `controller_fault_test.odin` | sweep over start, move growth, release growth and extraction | design "Faults" |
| `darwin_oracle/oracle_test.odin` (4) | real `clip_rows`/`clipped_media`/`snapshot_to_targets` + `lasso/layout` against `publish`: nonzero origin, full surface, `(90,90,20,20)` clip to 100, zero area | snapshot.rs |
| `example/main.odin` | linked external consumer, clean tracking | design "External and cost" |

Independence: Japanese and multiline expectations are literal byte offsets
computed by hand; none is read back from the implementation.

## Publication, recovery and regression coverage

| Artifact | What it checks | Gate group |
| --- | --- | --- |
| `document_view.qnt` (+ `replay/main.odin`, `check.py`) | refresh/version, search, source-kind replacement (entries, plain text, marked Rich), pending anchor (model-internal), media selector; directed `replaceTest` (Drawing and Pending with search hits and anchor), `richClearTest`, `obsoleteRefreshTest` (2 → 1 refresh), `searchTest`, `staleSelectionTest` with new media 43; randomized `safe` with `emit_media` and `feed_ok` | `quint`, `replay` |
| mutation `refresh_equal` | `version <= s.version` makes the equal refresh `Obsolete`; replay rejects at the equal refresh of `obsoleteRefreshTest` with `field s.err: expected 0 actual 1` | `mutations` |
| `darwin_oracle/oracle_test.odin` (+3) | wrapped `"猫😀\t。犬。"` rows through real `clip_rows` and `publish`; real `ime_bounds` on the Rust IME rows (`{50,0,5,5}`, `{47,5,13,10}`, zero-width `{47,5,0,10}`, reversed and missing stops miss); a real `rich_layout.build` plan: `is_current`, `hit_test`, `ime_bounds_window` unchanged across `publish`, then `plan_destroy` with the pair, block text and frame surviving | `darwin_oracle` |
| `wrapped_test.odin` | headless Rust wrapped case: targets `[0,7)` at (40,0,60,5) and `[11,17)` at (40,5,50,15); a stroke over row two emits range `{id 0, 11..17}` and text `"犬。"`; a stroke over empty space selects nothing | `odin test` |
| `controller_pending_extraction_fault_sweep` | retry and tick extraction OOM: stroke stays `Pending` with token and ticks unchanged, then exactly one emission of `[42]`; further delivery silent | `allocation` |
| `edges_test.odin` | one-ulp (< `EPSILON`) override change still `needs_reprepaint`; bottom threshold `top + vh == total - 0.5` pinned, one ulp below anchored by line; deletion of an earlier entry keeps the local line; overlapping rich marks keep store order and independent fields; NaN/infinite scroll | `odin test` |
| `hardening_test.odin` | `rich_rejects_nonfinite_span_color_and_highlight` asserts `added` (no vacuous guard) | `odin test` |

The Quint model does not expose `hw`, `win`, `pair` (other than the published
media ID), `npts` or `pa` to the replay: the Odin API does not publish them,
so they are checked through consequences (next publish result, frame
presence, delivery, scroll, version).

## Not covered

* A sub-`EPSILON` **scroll** delta cannot be built in f32 at nonzero scroll;
  the exact-equality rule is covered through a sub-`EPSILON` height change.
* Text-row clipping is covered by native tests and the darwin child, not by
  ITF (the model is media-only by design).
* A real-font zero-width caret through `ime_bounds_window` is covered with the
  Rust reference rows only (the plan test uses a ranged IME query).
* Repository-wide `mise run test` is not part of `check.py`.
