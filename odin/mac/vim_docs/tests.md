# Opt-in Vim for the macOS Metal editor: tests

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

**Nothing below has been executed, in the implementation phase or the test phase.** The worker shell refused every `mise`, `odin`, `lean` and `quint` command ("requires approval"), so there are no exit statuses and no log paths. The commands are exactly what the coordinator should run from the checkout root, offline and in the foreground, with output under `.raven`. For each one keep the command, the final exit status and the absolute path of the complete stdout and stderr log; a truncated log is not a pass.

## Commands

```sh
mise exec -- odin check odin/metalview -vet -no-entry-point
mise exec -- odin check odin/mac/vim_route -vet -no-entry-point
mise exec -- odin check odin/mac -vet
mise exec -- odin check odin/mac/vim_replay -vet -vet-packages:main
mise exec -- odin test odin/mac/vim_route -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/mac-vim-route-tests
mise exec -- odin test odin/mac -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -vet -out:.raven/mac-tests
mise run test:metalview
mise exec -- .raven/raven lean prove odin/mac/proofs/VimRoute.lean
mise exec -- .raven/raven quint check odin/mac/vim_route.qnt
RAVEN_RUNNER=odin/mac/vim_replay mise exec -- .raven/raven quint test odin/mac/vim_route.qnt safe 100 60 12345
mise run build:mac
.raven/emaki --smoke
.raven/emaki --smoke-vim
mise run test
```

`odin test odin/mac` needs `ODIN_TEST_THREADS=1` for the native test (the view class and the saved IMP table are registered once per process). The last three lines are coordinator-only (window runs and the full suite). Registering `odin/mac/vim_route` tests, the replay build and the Lean proof in `mise.toml` is the coordinator's job; this worker did not edit it.

## What each layer covers

| Layer | File | Observation |
| --- | --- | --- |
| Decision table | `vim_route/route_test.odin` `test_decide_priority_table`, `test_decide_exhaustive_exclusivity` | Each ordered rule; all 1024 fact vectors give one route, Command never reaches the engine with Vim on, a marked permitted key never reaches the engine, the engine route needs live facts, a nil event executes nothing. |
| Key decoding | `test_decode_modal` | Escape key code and control byte, Ctrl-[ both ways, Ctrl-r from a letter and from a control byte, Shift case and colon, Return, keypad Enter, backspace, a multibyte scalar; empty, multi-scalar, malformed, forward delete, arrows, function keys, Tab, Option and Command are `Unmapped`. |
| Read-only allowlist | `test_read_only_allowlist`, `test_dispatch_read_only_denies_without_effect` | Allowed motions, yanks, search and prompt text; denied x u p o O d c i a, Ctrl-r, visual d and visual u, operator-pending d and unusual pending digits; with populated history, text, revision and both stacks are identical after denial; `:w` is an explicit read-only diagnostic. |
| Ex | `test_ex_classification`, `test_dispatch_ex_save_and_unsupported` | `:w` and `:write` save; arguments, `w!`, `:q`, `:wq`, `:format` are unsupported with a bounded UTF-8 message; numeric jump and `:noh` give no host command. |
| Engine effects | `test_dispatch_edit_and_restore`, `test_dispatch_modal_change_at_equal_revision`, `test_dispatch_disabled_is_inert` | An edit is not a restore; undo and redo are classified restores; d changes mode and shape at an equal revision and `needs_damage` is true; disabled Vim never dispatches. |
| Ownership | `test_deliver_counts_exactly_one_owner` | Engine for `i`, one Gekko call for Insert typing, a marked Escape deferred and the shape stays Bar, Command is the shortcut owner. |
| Status | `test_status_text_prompt_tail_and_truncation` | Label, pending, prompt prefixes, a long prompt keeps its tail, valid UTF-8 only. |
| CLI | `mac/vim_cli_test.odin` | Default off, `--vim` scratch, `--vim PATH`, `--vim -- PATH`, `-- --vim` literal, `--smoke` unchanged, `--smoke-vim`; thirteen rejection forms leave no path or flag; the config reaches `engine_init` before either source. The existing differential grammar test in `main_test.odin` is unchanged. |
| Headless native host | `mac/vim_native_test.odin` `test_native_vim_key_ownership` | Private NSView subclass prepared by the production `install_class`, only `interpretKeyEvents:` overridden; typed `keyDown:` with synthetic NSEvents; no event posting, activation or window. `i` gives Bar with zero interpretations; the next printable key gives one interpretation and one insertion; idle Escape and Ctrl-[ return to Normal with Block; `d` gives Underline and blur clears it; unknown Ctrl and arrows are swallowed; Command-Z undoes without Gekko; unknown Command stays with AppKit; a stale native insert is refused; a recursive `keyDown:` from inside the interpretation is inert; `:w` reports the smoke refusal with zero IO; `:q` reports the diagnostic; read-only leaves text, revision and both stacks untouched; a failed host and an unfocused editor ignore keys. |
| Lean | `proofs/VimRoute.lean` | See `implementation.md`. |
| Model and replay | `vim_route.qnt`, `vim_replay/main.odin` | Safe invariant over 60-step random traces driving the real `vim_route.deliver`, a real engine, `msync` and the host-effect spies. |
| Window smoke | `vim_smoke.odin` | Fixed in-memory multiline fixture, real wrapped `keyDown:` for i, Escape, d, x, u, Ctrl-r, `:w`, `:q`, G and gg; native Japanese mark and commit; marked Escape stays in Insert; idle Escape returns to Normal; a stale insert is refused. After each action it waits for a newly encoded frame and the next tick checks the completed frame's shape, caret quad (Bar 2 wide, Underline 2 high) and scroll. Bounded by the 10 s deadline and a final GPU settle; ends with an explicit verdict. |

## Independent tests added in the test phase (`vim_route/route_extra_test.odin`)

Status: **written, not compiled, not run.** The test-phase shell also refused every `mise exec -- odin ...` call (approval required), so there is still no exit status or log. Run the same commands listed above; `odin test odin/mac/vim_route` picks the new file up automatically.

| Test | What it checks independently of the implementation |
| --- | --- |
| `test_decode_modal_boundaries` | Real private-use function-key scalars (U+F700, F701, F704, F728, F8FF) are `Unmapped`, and U+F6FF and U+F900 are ordinary. Control-byte boundaries: ctrl-a, ctrl-z, ctrl-h is not backspace, ctrl-backslash, NUL. Truncated, overlong, surrogate, multi-scalar and combining-mark input is never truncated into a key. A four-byte scalar is one key. The Escape key code ignores Option. The older `bad` table used empty strings for arrows and F1, so it did not exercise the private-use range. |
| `test_read_only_allowlist_never_edits` | Differential. For 18 prefix states (counts, `v`, `V`, `d`, `y`, `c`, `g`, prompts, Insert, motions) times all printable ASCII, Escape, Enter, Backspace, Ctrl-a..z and Ctrl-[, the same key runs on a writable and a read-only engine. If the allowlist permits the key, the writable engine must show no revision change and the two engines must agree on selection, mode, consumed and text. If it denies the key, the read-only engine must be untouched with `ran == false`. This checks the allowlist against the real controller, not against its own table. |
| `test_dispatch_denial_preserves_both_history_stacks` | Two undo entries and one redo entry exist. Thirteen edit keys and Ctrl-r are denied. After denial and back to writable, one undo and one redo still work with the expected text. |
| `test_status_text_bounds_never_split_scalars` | Buffer sizes 0 to 40 over multibyte, emoji, empty and prompt snapshots: length bound and valid UTF-8. The prompt tail keeps an exactly fitting scalar (`:あ`). |
| `test_ex_message_buffer_boundaries` | Buffer sizes 0 to 30 with multibyte name and emoji argument; `Save` and `None` give no message; `Read_Only` has one. |
| `test_deliver_boundaries` | A swallowed arrow runs no callback and no engine call. Nil event, nested, busy, unfocused and dead are inert with no revision or shape change. A live mark with permission lost calls `finish_mark` once; a refusal stops the key before the engine; success then dispatches `d` and the shape becomes Underline. Disabled Vim sends Command to Gekko. Nil callbacks are tolerated. |

Allocation coverage: every test runs under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`; each engine is destroyed by `defer` and each cloned string is deleted, so a leak or bad free fails the run.

## Defect found by review and fixed in scope

`vim_route.decode_modal` mapped the control byte 0x03 to `enter` even with Control held, so Ctrl-C from a control byte was delivered to the engine as Enter. It now maps to `("c", ctrl = true)` and keeps `enter` for the keypad Enter character without Control. `test_decode_modal_boundaries` covers both. The `0x08` condition was also parenthesized for clarity. No other source was changed in this phase.

## Known gaps in coverage

* Two views with two hosts (class and IMP table isolation), the gutter-click blur, long status truncation in the real title and a failed engine allocation are not tested.
* The replay never exercises real marked text; the mark is a fact. IME behavior is covered only by the smoke run, which injects native selectors.
* The model does not predict the selection after an undo or redo, so the replay skips the caret column then.
* The `never_*` witnesses in `vim_route.qnt` should each be run (`quint run --invariant never_* …`) and must be violated; none has been run.
* After the first run, preserve the seed and any complete failing ITF under `.raven`, shrink, replay before and after correction, and only then copy a minimized regression trace into `odin/mac/vim_replay` fixtures if one is needed.

## Likely first-run failures to look at (written without a compiler)

* Odin syntax or typing slips in the new files, in particular the `Key_Event` struct literals, `Ups{...} <= h.up`, the `@(static)` letter table in `decode_modal`, and `AK.Event.keyEventWithType` argument types in the native test.
* The Lean proofs rely on `decide` after exhaustive `cases`; a `maxRecDepth` bump may be needed for the 1024-case theorems.
* The Quint file was written without a parser: record spreads of call results, nested `if` expressions in record literals and the `implies` precedence are the first suspects.
* The `Frame_Meta` shape and caret-quad checks in `--smoke-vim` assume the bar is exactly 2 points and the underline exactly 2 points high after clamping.
