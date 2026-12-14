# Vim binding implementation record

Design: [vim_design.md](vim_design.md). Tests: [vim_tests.md](vim_tests.md). Review: [vim_review.md](vim_review.md).
The original `design.md`, `implementation.md`, `tests.md` and `review.md` are unchanged.

The coordinator ran the binding checks in [vim_tests.md](vim_tests.md).

## Files

| File | Change |
| --- | --- |
| `editor.odin` | `import "../vim"`; `Config.vim_enabled` (appended, default false); `Ex_Command`; two controller slots in `Engine`; the Vim API below; `document_swap_contents`; `engine_init`/`engine_clone`/`engine_destroy`/`engine_set_doc` wired to the controller. |
| `vim_binding_test.odin` | New. 21 tests: disabled identity, Rust sample, lifecycle, clone, Unicode, reversed visual, stale anchor, reveal, read-only parity, prompts, blur, document boundary, classifier, nine atomicity sweeps, init/clone failure, hidden-state errors, zero-allocation motions. |
| `proofs/VimBinding.lean` | New. Pure transition over optional modal state, host state, effect and explicit outcome. |
| `vim_binding.qnt` | New. Bounded model, invariant `safe`, ten `never_*` witnesses. |
| `vim_replay/main.odin`, `vim_replay/replay_test.odin` | New typed driver for the model and its self-tests. |
| `scene.odin`, `scene_test.odin`, `transition_test.odin`, `replay/main.odin` | Not modified. |

## Public surface

```odin
Config.vim_enabled: bool                                   // appended, false
Ex_Command :: struct { name, args: string }                // borrows controller storage
engine_vim_enabled(e) -> bool
engine_set_vim_enabled(e, enabled) -> Error                // .Overflow at max revision; +1 on every success
engine_vim_snapshot(e) -> (vim.Snapshot, present: bool)
engine_cursor_shape(e) -> vim.Cursor_Shape                 // .Bar when disabled
engine_allows_text_input(e) -> bool                        // !read_only && (!enabled || controller permits)
engine_on_blur(e)
engine_handle_vim_key(e, key, ctrl) -> (consumed, ex: Ex_Command, has_ex, err: Error)
```

All existing signatures and the disabled behavior are unchanged. `engine_set_doc` invokes
`vim.on_document_boundary` on a present controller after its commit and before publishing the Reset.
History restores never invoke it.

## Key reduction

1. Disabled: return `(false, {}, false, .None)` without validating the key.
2. Enabled: a key that is not valid UTF-8 returns `.Invalid_Utf8` before any state is touched. The
   engine selection is asserted to be on scalar boundaries (independent of the controller's check).
3. `vim_needs_host_txn` (conservative, controller-reading) classifies the key.
   * **Direct** (everything else, including every motion and prompt key): `vim.handle_key` runs on the
     live controller. Only `None`, `Move` and `Ex_Command` can result; `Replace`/`Undo`/`Redo` there is a
     panic (a classifier bug, asserted, and covered by `vim_classifier_covers_every_host_effect`).
     `Move` is `engine_set_selection` + `engine_scroll_to_caret`. No clone, no allocation in this file.
   * **Candidate** (Normal Ctrl-r, ordinary `u x p o O`, visual `d x c`, operator completions that
     match the last pending byte, `w` or `$` unless the operator is `y`, unusual digit operators): the
     controller is `controller_clone`d into the inactive slot, reduced there, and the effect is applied
     to the host. A host error destroys the candidate and leaves the live controller untouched.
     Otherwise the slots flip and the old controller is destroyed (no allocation).
4. Effects: `Replace` → `engine_apply_edit(from, to, insert, next_sel, .Input_Type, record=true)`, then
   `engine_scroll_to_caret` after either non-error result (denied or applied). `Undo`/`Redo` →
   `engine_undo`/`engine_redo` (they reveal only when they restore). `Ex_Command` → returned verbatim.

## Document ownership

The editor exposes one stable document through `engine_doc`. The engine prepares a
second document privately. It finishes the history operation and all other fallible
work before calling `document_swap_contents`. This exchanges both dynamic arrays,
including their allocators, then the deferred cleanup destroys the retired contents.
The address of the live document stays fixed. Only a successful mutation expires
a borrowed text view.

The earlier reserve-and-copy implementation could reallocate the live text before
the line index or history allocation failed. Failure injection reproduced this in
both editing and loading. The regression tests compare the original data address
without dereferencing a potentially retired view. The swap avoids a second copy at
commit. Staging an edit still clones the document.

History stays in its original storage. The controller is the only owner placed in two slots, and it is
never copied while live (`controller_clone` into the inactive slot, `controller_destroy` of the retired one).

## Ownership summary

* `engine_init`: controller initialized in `vims[0]` with the engine allocator; unwound on failure.
* `engine_clone`: `controller_clone` into the destination's fresh `vims[0]`; every owner unwound on failure.
* `engine_destroy`: destroys the document, both controller slots (the inactive one is zero), history,
  heightmap and baseline once.
* `engine_set_vim_enabled`: off→on initializes the live (zeroed) slot, on→on keeps it, →off destroys it.

## Not done / out of scope

* Native key routing is tracked independently in `odin/mac/vim_docs`.
* Composition overflow on a Replace is not exercised by a dedicated test (`range_map_through`
  overflow needs an unchecked composition near `max(uint)`); the code path is the unchanged
  `.Overflow` return in `engine_apply_edit`, which now also destroys the controller candidate.
* The Quint model covers a bounded key subset (see the header of `vim_binding.qnt`); visual modes,
  search, yank and linewise paste are covered only by the Odin tests and `parity:vim`.
