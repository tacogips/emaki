# Vim binding for the editor engine

Design review for Odin dev-2026-12 on macOS Metal. This phase changes only this report. The later implementation stays in `odin/editor`. Keep the original reports and use `vim_implementation.md`, `vim_tests.md` and `vim_review.md` for subsequent evidence.

## Scope and source review

The behavioral reference is `.raven/emaki-baseline/crates/emaki-core/src/editor.rs` at `6937479572a8e8fa83aecd514469fa73a44d409d`, especially lines 174–205, 255–270, 494–539 and the test at 579. This extends the disabled contract in `design.md` and `tests.md`. The existing `editor.odin`, `editor_test.odin`, `transition_test.odin` and scene tests govern ordinary edits, recoverable failures, transition metadata and rendering compatibility. Use `../vim/design.md` for command semantics and the actual types and procedures in `../vim/vim.odin` for dispatch.

The controller owns modal decisions. The engine alone applies effects to its current document, selection, history and layout. The caller decides whether to submit ordinary text and how to execute an Ex command. Defer macOS event routing until editor approval. Keep scene input policy, drawing, IME routing, highlighting, CLI tasks and dependencies unchanged. No second key interpreter or Vim history.

## Public contract

Keep existing signatures and defaults. Append `vim_enabled: bool` to Config, false by default. Configuration constructs the initial state at revision zero. Use the existing `^Engine` receiver convention.

| Operation | Result and postcondition |
| --- | --- |
| `engine_vim_enabled` | True exactly when a live controller is present. |
| `engine_set_vim_enabled(e, enabled) -> Error` | Check u64 capacity first. Off → on creates fresh Normal. On → on retains the entire session. Disabling drops it. Each successful call increments revision once, including off → off. |
| `engine_vim_snapshot` | Return `(vim.Snapshot, present: bool)`. Absent returns zero and false. Otherwise forward mode, label, pending, prompt presence/kind/text, message presence/text and shape. |
| `engine_cursor_shape` | Disabled gives `.Bar`. Enabled delegates to `vim.cursor_shape`, including Block for Normal and Underline for Operator_Pending. |
| `engine_allows_text_input` | Exactly `!read_only && (!enabled || vim.allows_text_input(c))`. An active prompt disallows ordinary text. This query leaves direct editing APIs unchanged. |
| `engine_on_blur` | Delegate to `vim.blur` when present. Clear count and prefix, leave Operator_Pending for Normal, preserve prompt, visual anchor, Insert, message, register and search. No host mutation. |
| `engine_handle_vim_key(e, key: string, ctrl: bool)` | Return `(consumed: bool, ex: Ex_Command, has_ex: bool, err: Error)`, with name and args strings. Disabled returns false, zero, false and .None without validating the key. Errors return false and no command. |

Snapshot and Ex strings borrow controller storage until the next engine mutation or destruction. Copy before retaining or feeding them back into a mutating call. This is the Odin lifetime adaptation of Rust's owned Ex pair. Empty args are valid. Never retain an input key, document slice or history view.

Only a successful `engine_set_doc` invokes `vim.on_document_boundary` on a present controller, including equal loads and read-only loads. Return to Normal, clear pending/count, prompt, anchor and message, retain register, linewise flag and remembered search. Keep both stacks. Reset baseline, selection, composition, preferred column and scroll as today. History restores also publish Reset but never invoke this hook.

## Reviewed transition invariants

For a valid pre-state, reduce one enabled key once with `vim.handle_key(c, key, ctrl, engine_doc(e), engine_selection(e))`. Use only the active payload. Consumption comes from the controller even on denial or empty history. A pass-through never synthesizes text. A successful reduction commits its controller state even when the host has nothing to apply.

| Effect | Exclusive host action | Revision and transition |
| --- | --- | --- |
| None | No host change, including scroll. | Unchanged |
| Move | `engine_set_selection` then `engine_scroll_to_caret`, even at the same head. | Unchanged |
| Replace | Call `engine_apply_edit` with the exact half-open span, insert, next_sel, .Input_Type and record_history true. Reveal after either non-error result, including denial. | Applied gives +1 and Edit. Rejected preserves both. |
| Undo / Redo | Call ordinary `engine_undo` or `engine_redo`. Only a successful restore reveals. | Restored gives +1 and Reset. Empty preserves both. |
| Ex_Command | Return name and args verbatim. Numeric addresses already produce Move and noh/nohlsearch produce None. | Unchanged |

* Text authority for keys is limited to accepted Replace and successful history restore. Read-only denies changing Replace. It still permits movement, prompts, mode changes, yanks, history and Ex output. A denied `o` can enter Insert with permission false. A denied `x` can populate the register. Denial preserves host state except for caret reveal. A valid empty Replace can apply even read-only, bump and clear preferred column without pushing history.
* Both directed endpoints are UTF-8 scalar boundaries in their own document, including every stored before/after pair. Independently floor anchor and head at or below min(offset, byte length) in the resulting text. Never sort a directed selection or slice using a stored visual anchor. Character paste may request a continuation byte. Motion clears preferred column. Replacement maps composition and clears preferred column on acceptance. Restore preserves both metadata fields.
* Use the existing budget, redo invalidation on a recorded changing edit and snapshot restore across loads. Dirty is exact byte inequality with the clean baseline. Line counts agree after every commit. Reveal uses the head row's text band and existing viewport clamp. Raw edits need no global scroll bound.
* A toggle changes revision without changing the document. Preserve the last document Transition by value, including its original revisions. It may now predate the engine revision. Consumers must check revision agreement before using an Edit certificate. The next document commit uses the then-current revision as old_revision. Blur, ordinary modal changes and queries never bump.
* Recoverable error is identity on both persistent states, including hidden controller data, both stacks, transition, preferred column, composition and scroll. No reveal or published command on error. Propagate allocation and overflow errors. For valid engine selections the controller's Invalid_Input denotes malformed key UTF-8 and maps to .Invalid_Utf8. Assert the selection precondition independently.

## Ownership and commit order

Initialize the engine in final caller storage. Use an inline zeroed `vim.Controller` with readiness as presence, engine allocator for `controller_init`, `controller_clone` into fresh storage for independent clones and `controller_destroy` on disable or teardown. Unwind every acquired owner on failed init or clone and zero the destination. Never persist a pointer into an Engine, copy a live owner for rollback or return an initialized engine by value from new fixtures. Borrow the document only for reduction and copy the selection by value.

The existing load, edit and restore commits assign whole staged Documents. Avoid relocating initialized owners. One implementation is to keep two fixed document slots in Engine and select the active one by index. Initialize the candidate in the inactive slot, flip only after the final fallible operation and destroy the retired slot in place. On failure destroy only the candidate. Keep `engine_doc` and all other public procedures intact. Audit every direct document access including `scene.odin` and tests so it resolves the active slot. Do not cache the result across mutation. History stays in its original storage. Copy saved selection and finish reading the peeked text before changing stacks. Keep push or stack transfer as the final recoverable host step. Preserve the existing separate, nonrecoverable heightmap allocator boundary.

A successful reducer call can precede a failed host transaction. For possibly fallible host effects, deep-clone **only the controller** into a fresh candidate before reduction. Keep its buffers alive through application. On error destroy the candidate and leave the live controller untouched. On success publish without allocation, for example by switching controller slots and destroying the old one. On ordinary rejection also publish. Never attempt a fallible clone after committing history.

Use direct dispatch when no fallible host action is possible. Reviewed against dispatch_command, dispatch_ordinary, apply_line_operator and range_commit, the candidate cases are Normal Ctrl-r, ordinary u/x/p/o/O, visual d/x/c and operator completions (matching last pending byte, w or $). Include unusual pending digits. Exclude prompt input, escapes, Insert/Replace pass-through, pending g cancellation and pure yanks where applicable. This conservative test selects storage only. The controller still decides the effect. Assert that direct dispatch never yields Replace/Undo/Redo and test the classification against the real reducer when its cases change. Controller-local errors already preserve persistent state. No per-motion clone, copied snapshot, key allocation or additional document scan. Measure with populated buffers.

## Acceptance matrix

Check every intermediate result, directed selection, revision, transition, baseline, dirty state, stack contents, snapshot, shape, permission and scroll. Use real controller calls and new fixtures initialized by pointer.

| Scenario | Required observations |
| --- | --- |
| Disabled and lifecycle | Existing editor and scene suites unchanged in behavior. Disabled keys and blur are identity. Toggle twice in a prompt, disable twice, re-enable fresh. Verify revision deltas, stale certificate handling, subsequent edit and overflow rollback. Clone populated sessions, diverge and destroy in both orders. |
| Rust sample | Enable on RUST_SAMPLE. Clean Block → consumed i → Bar and permission. An ordinary key passes through without insertion. Insert `// hello\n` once through the editor, undo and redo. Rows 5 → 4 → 5, heads 9 → 0 → 9, revisions 1 → 2 → 3. |
| Unicode and layout | On `🙂é\na`, x then p yields `é🙂\na` with raw cursor 5 floored to 2. Undo twice and redo. Exercise reversed visual selection, combining marks, stale anchor after host shrink, trailing LF, linewise yy/p, j/G/gg and Insert escape. Check reveal over sparse heights with a one-row viewport. |
| Authority | Scroll away from head, deny x read-only, verify reveal and unchanged text/history, unlock and paste the retained register. Deny o, verify Insert and denied direct typing. Exercise cc on an empty row, read-only u and Ctrl-r, empty stacks, undo across load and branching after undo. |
| Prompt and boundary | Blur during d, visual and a Unicode prompt. Submit `:w  foo  bar` as w with args `foo  bar`, test empty args, numeric jump, failed search message, n/N and :noh. Load equal and different text, probe preserved search/register and cleared prompt/message. Verify undo leaves modal state intact. |
| Atomicity | Sweep Fail_Alloc through init, clone, prompt growth, controller staging, x, cc, o, linewise paste, undo, redo and load with a separate map allocator. Reach document staging, entry creation, push, restore clone and reserve failures. Include prior redo, pending count, message, composition overflow, invalid UTF-8 and exhausted revision. Compare owned copies of full stacks and hidden state beyond snap_of, then retry against a clean control. Require eventual success and zero leaks or bad frees. |
| Motion cost | Populate register/search and warm prefix capacity. Fail the next allocation and repeat h/l/j/k/w/b/$ and visual motions. Require correct movement and zero allocator attempts. Compare prefix and search costs with standalone controller where it allocates. |

## Proof and replay obligations

In `proofs/VimBinding.lean` define a pure transition over optional modal state, writable flag, host state, effect and explicit host outcomes. Prove disabled identity, permission equivalence, exact Ex and consumption forwarding, failure identity, read-only replacement protection with reveal allowed, history authority independent of writability, revision deltas and toggle/reset laws by cases. Derive endpoint safety from scalar snapping and valid saved pairs. State assumptions on reducer outputs and ordinary editor primitives. No sorry, admits or new axioms. Native lifetime, allocation and command classification need Odin tests.

In `vim_binding.qnt` define `safe` independently using pre-state witnesses, starting with op init. Record op and all action inputs in each post-state. Model a bounded subset of real keys for movement, Insert/escape, x/p, u/Ctrl-r, prefix/blur and Ex, interleaved with enable, read-only, explicit typing, selection, scroll and load. Use scalar lists over a, é and LF, prefix byte sums, six scalars, three history entries, short prompts and 20-pixel rows. Guard generation at bounds. Check authority, optional output, revision, selection, history, line count, dirty and reveal laws. Report actual case coverage separately from sample size.

Follow `replay/main.odin` in `vim_replay/main.odin` with the vendored Quint Driver. Initialize a real engine from constants per trace. Decode only inputs for dispatch. Compare every modeled observable at init and each step from actual queries and return values, including snapshot options, Ex, both stacks and pre-state witnesses. Reject malformed rows and unknown actions, verify a corrupted expectation fails at its step, copy retained arena data and clean up on every exit. Retain failing seed and ITF under .raven and shrink reproducible divergences.

Run the following additional foreground checks after implementation. The existing integration task covers only the earlier proof and model. The coordinator owns task registration and the full suite.

```sh
mise run test:editor-integration
mise run parity:vim
mise exec -- .raven/raven lean prove odin/editor/proofs/VimBinding.lean
mise exec -- .raven/raven quint check odin/editor/vim_binding.qnt
RAVEN_RUNNER=odin/editor/vim_replay mise exec -- .raven/raven quint test odin/editor/vim_binding.qnt safe 100 60 12345
```

## Baseline evidence only

Both foreground commands completed with MISE_OFFLINE=1 before implementation. No binding proof, model or driver exists in this phase.

| Command | Final exit | Observed result | Complete log |
| --- | --- | --- | --- |
| `mise run test:editor-integration` | 0 | 55 editor tests, 3 integration tests, 24 Editor theorems, 100 editor traces at seed 12345, zero replay leaks or bad frees | `/Users/taco/gits/tacogips/emaki/.raven/editor-vim-session-49-test-editor-integration.log` |
| `mise run parity:vim` | 0 | 1,112,064 scalar classifications with zero differences and 16,306 Rust responses matched in each of none and speed | `/Users/taco/gits/tacogips/emaki/.raven/editor-vim-session-49-parity-vim.log` |
