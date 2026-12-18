# Styles implementation

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Implements `design.md` in the real `Engine` (`odin/editor/editor.odin`) for Odin dev-2026-12 on macOS Metal. Only files under `odin/editor` changed. No existing test, report, `mise.toml`, Metal view or mac file was edited, and no git write, network, dependency or GUI step was taken.

**Verification status: nothing below has been compiled or run.** Every shell call that invokes `odin`, `mise exec`, `raven` or Lean needed an approval this session did not receive, so all code, proofs and models were written with Read/Write/Edit and reviewed by reading. Treat all of it as unverified until the commands in `tests.md` pass.

## Files

| File | Change |
| --- | --- |
| `editor.odin` | Modified (additive). Styles in the engine. |
| `styles_test.odin` | New. Native tests (all `style_*`). |
| `proofs/Styles.lean` | New. Certificate, fold, catch-up and transition-shape proofs. |
| `styles.qnt` | New. Bounded model with the `safe` invariant. |
| `style_replay/main.odin` | New. Raven callback driver over the real engine. |
| `style_replay/style_replay_test.odin` | New. Driver self-tests. |
| `style_docs/{implementation,tests,review}.md` | New reports. `design.md` is unchanged. |

## Production changes in `editor.odin`

Imports: `../decor`, `hl "../highlight"`. The header comment no longer lists the Rust surface as deferred.

**Config** gains `language: hl.Language_Id` (default `.PlainText`) and `palette: ^decor.Palette` (default nil, borrowed only during init and deep-copied). `config_default` is unchanged because it uses named fields, so every existing caller still compiles. Init returns `.Invalid_Config` for an unknown language ID or an unready palette, before any allocation.

**Engine** gains four appended fields: `decor_store` (embedded `Decor_Store`, initialized by `store_init`, which allocates nothing), `palette` (zero until configured or materialized), `language` and `lexer` (a zero `hl.Highlighter` until the first token request). Default init therefore performs the same allocations as before. `failure_injection_init` (limit below eight) is unaffected by design; this is argued from reading `store_init`, not measured.

**Lifetime.** `engine_destroy` releases lexer, palette and store (all safe on zeroed owners). `init_unwind` releases everything acquired before `ready` becomes true. `engine_clone` calls `clone_styles` after the Vim clone and before the trapping heightmap clone. It uses `store_clone` (new UID, same revision), `palette_clone` only if materialized, and `lexer_clone` only if active. A failure unwinds every acquired owner and zeroes `dst`.

**`lexer_clone`** builds an independent highlighter: `highlighter_init` with the source language and options, release of the initial zero checkpoint and cursor, then reserve (live capacity at least the source count, stale capacity at least `max(cap(live), len(stale))`) and ordered `state_clone` of live and stale tables. It copies cursor position and loaded flag, clones a loaded cursor state and a valid bookmark, and copies changed-through, furthest, requested and approximate. The line cache stays cold and the diagnostic counters start at zero. A dormant source yields a dormant clone.

**`engine_apply_edit`** (the only transaction that changed). After the existing document staging, transition numbers and composition mapping, and before history:

1. If either decoration table has an owner key, `store_clone` into a temporary and `store_map_through_edit` there in old coordinates. Two empty tables skip staging (matching the ownerless no-op, even at maximum store revision). Errors go through `from_decor` before any history mutation.
2. History push is unchanged and still the last recoverable step.
3. After `document_swap_contents`, only the owned `marks`, `formats` and `revision` are exchanged with the temporary, so the live store keeps its address, UID, allocator and ready flag. A deferred `store_destroy` frees the retired tables. Failure paths free the clone the same way.
4. After the transition is published, `hl.invalidate_from(first, last, delta)` runs once if the lexer is active (allocation free), then the revision increments.

**`publish_reset`** (shared by `engine_set_doc`, undo and redo) now calls `hl.reset` when the lexer is active. Raw decorations and their revision are retained on load and restore, with no inverse inference. Vim replacements, undo and Ctrl-r reach the same paths, so no Vim code changed.

### New public API

| Procedure | Contract |
| --- | --- |
| `engine_decor`, `engine_decor_mut` | Borrow the embedded store. Stable address; never replace or destroy it. |
| `engine_set_marks`, `engine_clear_marks`, `engine_set_line_formats`, `engine_clear_line_formats` | Convenience wrappers that pass the current document length to the store setters. Not in the design table; they are thin and add no new state. |
| `engine_palette` | Borrowed palette. Materializes the fallback in a temporary and moves it on success. Failure returns nil and stays retryable. |
| `engine_language`, `engine_set_language` | Get without allocating. Set validates, checks revision headroom, resets an active lexer even for the same ID, bumps the revision once and keeps the last Transition. Assigning `.PlainText` releases an active lexer back to dormant. |
| `engine_tokens_for_lines(e, from, to, allocator)` | Independent `hl.Batch`. First demand stages `highlighter_init` and publishes it only after the request succeeds. On error the batch is zero. |
| `engine_highlight_is_approximate`, `engine_catch_up_highlight` | Status of the last successful batch; one bounded advance returning `(done, err)`. A dormant lexer is never approximate and always done. Neither bumps the revision. |
| `engine_line_token_range` | Line-relative token to absolute bytes, bounds checked against the row and with overflow checking (`decor.line_token_range`). |

Error mapping is explicit (`from_decor`, `from_hl`): OOM and overflow map directly, and `Invalid_Edit`, `Stale` and `Invalid_Argument` map to `.Invalid_Config`.

## Proofs, model and replay

- `proofs/Styles.lean`: row-level certificate (`splice_prefix`, `splice_mid`, `splice_suffix`), fold lemmas (`run_prefix`, `run_suffix`, `splice_states`), bounded catch-up (`catchStep_progress`, `catchIter_converges`) and transition shape (`reset_*`, `edit_*`). No `sorry`, `admit` or axiom. Scope is stated in the file. It does not cover native allocation, finite arithmetic, UTF-8, tokenizer correctness or decoration mapping arithmetic.
- `styles.qnt`: alphabet `a`, LF, `é`, `/`, `*`, languages PlainText and Rust, two owners, bounded marks and formats, at most three history entries. The token oracle is a per-scalar state machine independent of `lexers.odin`. `safe` combines selection, snapshots, dirty, bounds, owner order, rejection identity, revision, store revision, raw retention, mapping, setters and clears, transition witnesses (independent LF counting), language, rows and request shape. `never_*` witnesses are expected to be violated. The default budget exceeds this domain, so approximation is covered only by native tests.
- `style_replay/main.odin`: fresh engine per trace, dispatch from decoded action fields only, post-state derived from engine queries (text, directed selection, baseline, dirty, read-only, both history stacks, revisions, language, owner tables in store order including empty owners, store revision, Transition, the last request's tokens). Unknown ops, unknown scalar IDs and out-of-domain integers are rejected. Each batch is released right after it is copied.

## Deviations and limits

- Four extra wrapper procedures (above) and `engine_line_token_range`.
- `engine_set_language(.PlainText)` releasing the lexer follows the design text. The next request recreates it through the same path.
- Cache insertion failures inside the highlighter stay best effort, as designed.
- The Metal view and `odin/mac` still own a separate highlighter. They were not touched, so a legacy view must not also request tokens from the engine (see the coordinator handoff in `design.md`).
- Per edit with a populated store the cost is one store clone plus a mapping, linear in decoration payload. Ownerless engines pay nothing.
- The design's "stale offsets overflow on next edit" case relies on `store_map_through_edit` returning `.Overflow` before commit. Only the maximum store revision overflow is tested natively.
- The design asks for `style_replay` registration and a `mise` task. `mise.toml` was not edited. The coordinator registers them.

## Round 2 (review F1 to F5): tests, proofs and replay only

No production source or neighboring package changed and the public API is unchanged. **None of the changes below were compiled, proved or run in this session** because shell tools for `odin`, `lean`, `quint` and `mise` were not approved. See `tests.md` for the exact commands.

- F1: `proofs/Styles.lean` now derives the engine's `first`, `last` and signed delta from LF-separated byte lists (`edit_rows_certificate`, `edit_states_certificate`) instead of assuming the row splice. The `Eng` transition theorems stay `rfl` by design: they state the record-level contract the Odin code implements, and the header says so.
- F2: `styles.qnt` witness `never_comment_token` fixed, sampling biased toward in-bounds offsets, and deterministic `run` tests added for mark drop, format drop and Rust line, block and multi-row block comments.
- F3: `lexer_clone` is unchanged and still depends on the `hl.Highlighter` field set. A native test now clones with stale candidates and an unloaded cursor. Coordinator follow-up unchanged: add `hl.highlighter_clone` in `odin/highlight` and delegate to it.
- F4: failure sweeps assert the transition and Vim snapshot, `!done` after a failed catch up, retry every scenario, and cover `engine_set_marks` and `engine_set_line_formats`. New tests for batch lifetime, borrowed marker and redo bytes, stale index, `min_width = 0`, Vim paste and palette fields. Stale-offset mapping overflow is documented as unreachable in `tests.md`.
- F5: the replay driver checks `engine_highlight_is_approximate` and stores static op literals.
- F6 (documentation-only items in `editor.odin`) are left untouched because this round may not edit production sources.
