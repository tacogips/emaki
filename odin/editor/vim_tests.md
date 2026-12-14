# Vim binding test record

Design: [vim_design.md](vim_design.md). Implementation: [vim_implementation.md](vim_implementation.md).

## Coordinator verification

The editor suite passed 79 tests including 24 binding tests and the failed-edit
and failed-load borrow checks. The replay driver passed both self-tests. Raven
audited 91 theorems and replayed 100 histories with seed 12345, up to 60 steps
each, with no leaks or bad frees. Fixed histories cover a Unicode paste,
a counted motion clamped to the final character and equal-text undo after a load. These are model-level proofs and sampled
implementation comparisons. Raw buffer lifetimes are tested separately.

Run from the Emaki root with `mise run test:editor-integration`,
`mise run test:vim-binding` and `mise run parity:vim`. All three are in
`mise run test` through its dependencies.

## What each new test is meant to establish

| Test | Observations |
| --- | --- |
| `vim_disabled_is_identity` | Default off; absent snapshot; Bar; permission is writability; keys (including invalid UTF-8) and blur are identity; direct editing and load unchanged. |
| `vim_rust_sample_edit_undo_redo` | Block → `i` consumed → Bar and permission; `z` passes through unconsumed with no text; insert/undo/redo give rows 5→4→5, heads 9→0→9, revisions 1→2→3. |
| `vim_toggle_lifecycle` | Revision deltas for on, on→on, off, off→off, re-enable fresh; Edit certificate preserved by value; next commit uses the current revision; exhausted revision returns `.Overflow` and changes nothing. |
| `vim_config_default_off_and_enabled_start` | `config_default().vim_enabled` false; enabled start at revision 0, Initial transition. |
| `vim_clone_sessions_are_independent` | Populated clone equals source; independent register storage; divergence; both destruction orders; disabled clone. |
| `vim_unicode_cut_paste_and_history` | `🙂é\na`: `x` then `p` gives `é🙂\na`, raw cursor 5 floors to 2; two undos and a redo; revisions 1,2,3,4,5; dirty tracks the baseline. |
| `vim_reversed_visual_delete_keeps_directed_undo_selection` | Reversed `(7,0)` visual delete; undo restores the directed pair, not a sorted one. |
| `vim_stale_visual_anchor_is_clamped_after_host_shrink` | Controller anchor 6 survives a host shrink; the Move floors it to the new length. |
| `vim_linewise_yank_paste_and_trailing_lf` | `yy`/`p`, trailing LF row, `G`, `gg`. |
| `vim_reveal_with_one_row_viewport` | Reveal after j/G/gg and a Move to the same head. |
| `vim_read_only_denies_replace_but_reveals_and_keeps_register` | Denied `x`: text/revision/history/transition preserved, caret still revealed, register populated; unlock then `p`; denied `o` enters Insert with permission false. |
| `vim_read_only_history_parity` | Read-only `u`/Ctrl-r restore; empty stacks consume without change. |
| `vim_read_only_empty_replace_still_applies` | `cc` on an empty row: applied, one bump, no history. |
| `vim_ex_search_and_numeric_prompts` | `:w  foo  bar` → `w` / `foo  bar`; empty args; numeric jump; failed search message; `n`/`N`; `:noh`. |
| `vim_blur_semantics` | Blur during `2d`, visual and a Unicode prompt; never bumps. |
| `vim_document_boundary_resets_modal_state` | Equal and different loads clear prompt, anchor, message; keep register, search and both stacks. |
| `vim_classifier_covers_every_host_effect` | 19 modal setups × 41 keys against the real reducer on a cloned controller: every Replace/Undo/Redo is classified for host-transaction storage. |
| `vim_atomicity_sweeps` | Nine scenarios (x with redo+count, cc, o with message, linewise paste, undo, redo, load, prompt growth, visual delete): sweep `Fail_Alloc`, compare full snapshots (hidden controller fields and both stacks) after every failure, retry to the control result. |
| `vim_init_and_clone_allocation_failures` | Init and clone unwind and leave a zeroed destination. |
| `vim_errors_leave_hidden_state_untouched` | Invalid UTF-8; exhausted revision on `x` and `u` after the candidate reduced. |
| `vim_motions_never_allocate` | With register, search and warmed prefix capacity, the next allocation fails: 22 motion/visual/prefix keys perform zero attempts. |

## Known gaps (not tested)

* Composition overflow and invalid UTF-8 inside an engine selection (the latter is an `assert`).
* A measured comparison of prefix/search cost against a standalone controller.
* The model covers only the key subset in the header of `vim_binding.qnt`.
