# Command keys under Kana Typing, marked text, and two window defects

Base: `6e5bc4d2a56325d7271daac6107d448fa07f27c7`, with the pinned Gekko.
This is the design for slice `emaki-hand4`. The five defects come from checks by
hand in shown windows. Their causes below come from reading the code. **No Odin
test, build or `mise` task was run for this design.** Only the extended Quint
model was run, in a scratch copy (see "Models and proofs"). The implementer must
first reproduce each cause with a test that fails before the change.

## 1. Verified current gap

### D1. Command keys are dead under Kana Typing

`charactersIgnoringModifiers` gives a kana under Kana Typing, so no letter
matches. Gekko's `ime.command_key(event)` translates the key code with Command
and the Shift state of the event, and gives `z`, `v`, `q`, `s`, `1`.

| Site that reads the plain character | Used for |
|---|---|
| `odin/strip_window/native.odin:471` (`layout_shortcut`), `:495-506` (`event_key`) | all workspace chords that arrive through the window |
| `odin/workspace_host/text_selectors.odin:127`, `:196` | Command and Control chords of the text client |
| `odin/rich_editor/window.odin:1332`, `:1374` | Control-W/U, and every Command chord |
| `odin/rich_editor/window_chrome.odin:84` | chrome keys |
| `odin/mac/native.odin:218` | every Command chord of HandCode |
| `odin/mac/hop_host.odin:231`, `odin/mac/vim_native.odin:47` | Hop chord; Vim keys |
| `odin/document_host/native/client.odin:141` | document chords |
| `odin/terminal/app/native.odin:35`, `:220` | Vim and Control keys; copy, cut, paste, select all |

`odin/composer/native/adapter.odin:304-335` compares hardware codes. It works
under Kana Typing but is wrong on layouts that are not QWERTY.

**Quit.** Only `odin/file_window/host_darwin.odin:397` installs a menu with Quit.
No other program has a menu, and nothing takes Command-Q, so it is dead there on
every layout, not only under Kana Typing. The drawing window maps it to close
(`odin/drawing_tools/keys.odin:78`).

### D2. Command with a digit enters text while marked

`focus_command` refuses while composing (`odin/workspace_host/native.odin:237`).
`client_shortcut` returns that refusal (`text_selectors.odin`), AppKit then sends
the same event as `keyDown:`, and `client_key` hands every key to
`interpret_key` while composing. The input method inserts the digit. Any other
known chord that `client_shortcut` refuses while marked takes the same path, as
does `odin/terminal/app/host.odin:561`, which forwards everything while composing.

### D3. Return replaces the mark after another program composed

The input method has lost its composition; our mark is still there. Return then
arrives as `insertText:` with a control character and no range, or as
`insertNewline:`. A missing range means "replace the mark":

- Code: `code_client_edit` → `code_ime.insert` (`code_text.odin:174`,
  `code_ime/code_ime.odin:142`) replaces the kana by the control character,
  which is painted as U+FFFD. `code_command` (`code_text.odin:212`) ignores
  `insertNewline:` while composing.
- Stream: `stream_client_edit` (`stream_pane.odin:366`) → `embedded_insert`
  (`composer/native/embedded.odin:373`) commits the control character over the
  mark. It is invisible. Commands are only used when nothing is marked.
- Composer: `route_deliver` (`composer/native/adapter.odin:369`) has the same
  insert path and drops `.Command`.
- Rich pane and Rich window: `bridge_insert` (`rich_editor/native.odin:683`)
  replaces the mark. Commands already commit first, through `dispatch`.
- HandCode: `route_deliver` (`mac/native.odin:130`) → `msync.native_insert`
  replaces the mark or refuses. Commands already run `finish_mark` first.
- Terminal: `route_deliver` (`terminal/app/native.odin:131`) → `ime.insert_text`.
  `proj_command` (`terminal/view/ime_view.odin:284`) consumes Return and leaves the mark.

Which of the two messages the real input method sends was **not** observed. The
rule and the tests cover both.

### D4. HandCode never offers Restore

`code_recovery_bind` stores `r.opened` during `host_load`
(`odin/mac/recovery.odin:85`, called at `mac/main.odin:218`). Later `host_init`
calls `metalview.syntax_bind` (`mac/host.odin:390`), which sets the language and
raises the engine revision. The tick compares revisions (`recovery.odin:122`),
so `unchanged` is false on every start and `rh.pick` defers the offer.
`r.offered` is already set, so it is not tried again.

### D5. The right half is blank after leaving full screen

This is the strip scroll. It is neither the layout nor a missing frame.
`measure_impl` (`odin/strip_controller/controller.odin:1187`) only commits
`cmd_focus_column` when the width changes. Its target keeps a camera that still
shows the column and has no upper limit. Column widths are proportional, so a
camera from the wide window can lie past the end of the narrow strip.

Example: half-width columns, no gap, last column focused, width 1728 → 1200.

| Columns | Camera at 1728 | Camera at 1200 today | Correct | Blank |
|---|---|---|---|---|
| 3 | 3·864 − 1728 = 864 | 864 | 3·600 − 1200 = 600 | 264 |
| 8 | 8·864 − 1728 = 5184 | 4200 (left aligned) | 8·600 − 1200 = 3600 | 600, half the window |

## 2. User journey

1. The user types with Kana Typing. Command-Z, V, S, C, X, A and every other
   chord do what they do with a Latin layout, in every program, marked or not.
2. Command-Q closes the program, whether or not it has a menu. Marked text is
   committed and kept. A program that cannot keep the work refuses, as it does
   for the red button.
3. With marked text in pane 1, Command-2 commits it once and focuses pane 2. No
   `2` appears anywhere.
4. The user marks text, composes in another program, comes back and presses
   Return. The kana stay and a line break follows. In the terminal the kana
   stay in the command line and nothing is submitted.
5. HandCode is closed with unsaved or marked text. The next start offers Restore.
6. After full screen the strip fills the window again.

## 3. Invariants

- **I1** A decision about a Command key uses `ime.command_key`. Each
  remaining plain read states its reason. Hand5 adds the ASCII layout for
  Vim commands while preserving typed text. [Hand5 routing](emaki-hand5.md)
- **I2** A Command key that the program knows is never given to the input
  method, also when it is refused or cannot be carried out.
- **I3** A Command-digit commits the mark at most once, before the pane changes.
  If the commit is refused, mark, text and pane stay, and the key is consumed.
- **I4** A control character or a command never replaces or deletes marked text.
  The mark is committed whole, the caret is put behind it, and then the action
  runs. If the commit is refused, the mark stays and the action does not run.
  One exception exists today and stays: a document that became read-only rolls
  the composition back.
- **I5** The committed kana and the line break are separate undo steps: the
  first Undo removes the line break, the second the kana.
- **I6** A stored copy of HandCode's file is offered once per start, whatever
  changed the engine revision during the start. Restore never lands inside a
  composition or a delivery, and Undo takes it back.
- **I7** After a width change the camera is at most
  `max(0, strip width − trailing gap − viewport)` before the focused column is
  revealed. A strip that is wide enough leaves no blank space.

## 4. Behavior of Command keys while marked (workspace)

| Key | Mark | Consumed |
|---|---|---|
| Z | cancelled, caret at its start (unchanged) | yes |
| V | committed, then paste (unchanged) | yes |
| digit of a pane | committed, then focus | yes |
| digit without a pane | committed; focus stays | yes |
| S | unchanged; the save note shows | yes |
| Q as `keyDown:` | committed by the close request | yes |
| other known chords (C, X, A, Return, strip chords, Hop) | unchanged, not carried out | yes |
| unknown Command key with a printable character | unchanged | no; goes to the next responder, never to the input method |

The table holds for key-down events only. A key-up event with Command never
commits, cancels or edits anything: `workspace_key` returns false for it before
it reads the chord. `client_shortcut` reads every event as a press, so it must
never receive a key-up.

Two older assertions state the former rule, that a known chord is refused while
marked: `odin/workspace_host/rich_submit_test.odin:217` (Command-Return) and
`tests/code_ime/main.odin:452` (Hop). They change to "consumed". Their other
conditions stay: nothing is submitted, Hop does not start and the mark remains.

In the other programs a known chord is consumed in the same way. Command with an
arrow or Delete stays with the input method where it works like that today,
because HandCode's Command-Delete depends on it.

Pane digits keep using key codes 18–25 (`focus_digit`). On a French layout the
digits need Shift, so a character would not match. State this in a comment.

## 5. Package boundaries and public API

### New package `odin/key_rules`

It imports Odin platform types and Gekko IME. It stays independent of the Gekko window and GPU packages. It imports no other Emaki package.

```odin
// rules.odin (portable)
Control :: enum {Text, Newline, Tab, Other}

// Classifies the payload of an insertText. Text: empty, or holds at least one
// character that is not a control character. Newline: exactly "\r", "\n",
// "\r\n" or U+0003. Tab: exactly "\t". Other: any other payload made only of
// C0, DEL, C1 or the function-key range U+F700..U+F8FF.
control_text :: proc "contextless" (s: string) -> Control

// The text a control stands for: "\n", "\t" or "".
control_value :: proc "contextless" (c: Control) -> string

printable :: proc "contextless" (r: rune) -> bool

// keys_darwin.odin
// ime.command_key for an event that may be nil. ok is false without a character.
command_character :: proc(event: rawptr) -> (key: rune, ok: bool)

// Command-Q with no other modifier except Caps Lock, not a repeat, keyDown only.
quit_key :: proc(event: rawptr) -> bool
```

`command_character` is a thin call, so there is one nil rule. No caller may keep
its own translation.

### Changed API

```odin
// odin/strip_window: replaces layout_shortcut(chars, control)
event_shortcut :: proc(event: rawptr, control := false) -> rune

// odin/workspace_host/code_ime
// While marked: commit, caret behind the mark, then insert control_value(c).
// While idle: insert control_value(c); nothing for Other.
control :: proc(b: ^Binding, s: Scope, c: key_rules.Control) -> Refusal

// odin/composer/native
embedded_control :: proc(a: ^Adapter, c: key_rules.Control) -> Edit_Outcome

// odin/rich_editor
bridge_control :: proc(b: ^Bridge, c: key_rules.Control) -> (ime.Error, Result)
```

`event_shortcut` keeps the old results: `-1` for a decoded key without a binding
and `0` for no event. `0` lets callers fall back to `rune_for_code`; `-1` must
not. HandCode (`msync`) and the terminal need no new exported procedure. Export
nothing else.

## 6. Rules per host

**Order in every `insertText:` handler.** Admission, owner and Hop checks stay
first. Then, only if marked and `control_text(payload) != .Text`, call the
control procedure and return. Otherwise the path is unchanged. The replacement
range of a control payload is ignored while marked: it describes the mark that
the input method no longer owns.

**Caret.** The selection inside the mark can cover a clause. After the commit
collapse it to the end of the former mark before inserting; otherwise the line
break replaces part of the text just committed.

**Commands while marked** (`doCommandBySelector:`): `cancelOperation:` is
unchanged. `noop:` does nothing and keeps the mark. `insertNewline:` and its two
variants act as Newline, `insertTab:` as Tab. Any other command commits the mark
and then runs as it does when idle.

- **Code:** `code_client_edit` calls `code_ime.control`. Keep the
  `code_admitted` check for commands as well.
- **Stream and Composer:** both call `embedded_control`. Composer's
  `route_deliver` gains a `.Command` case for a marked controller; the idle case
  is unchanged.
- **Rich:** `bridge_control` runs `bridge_unmark`, checks the error, then
  dispatches `enter` or `tab` as `bridge_do_command` does. `bridge_insert`
  itself branches to it, so the pane and the window share one rule.
- **HandCode:** `finish_mark`, then `run_command` with `.Newline` or
  `.Insert_Tab`; `note_refusal` on failure.
- **Terminal:** `ime.unmark` commits into the command line. Newline and Tab then
  do nothing. Only `host_return` may submit.

**Quit.** `performKeyEquivalent:` never claims Command-Q. AppKit asks the menu
after the views, so a program with a menu keeps its Quit. If the same key then
arrives as `keyDown:`, nobody took it: call `window.perform_close(w)` and consume
the key, also when closing is refused. Do this before Hop, Vim and the input
method, in `client_key`, `workspace_key`, and the key routes of HandCode, Rich
window, Composer, terminal and diagram window. Do not use `request_quit`: an
allowed terminate ends the process without the `close` hook.

`perform_close` asks `close_request` inside the key delivery. So:

- HandCode has set `in_key`; `finish_mark` must still work there. If it returns
  `.Busy`, call `perform_close` from `route_settled` instead, through one Boolean
  on the host that is cleared before the call.
- `workspace_close_request` skips the commit while the owner is pinned
  (`native.odin:190`). `client_key` calls it before `interpret_key`, so nothing
  is pinned; a test must show it.
- `perform_close` may stop the loop. After it returns, touch only the window
  scope that is already held (`client_exit`), no pane and no view.

## 7. HandCode recovery

Follow `odin/workspace_host/recovery.odin`. Add `pending: recovery.Record` to
`Code_Recovery` and remove `opened` if nothing else reads it.

```odin
code_recovery_offer :: proc(h: ^Host)          // once; pick(..., unchanged = true), fills pending
code_recovery_ready :: proc(h: ^Host) -> bool
code_recovery_apply :: proc(h: ^Host)          // applies pending, or keeps it
```

These are package procedures without a window, so tests can call them.
`code_recovery_tick` calls the offer when `window.deliverable(h.win)`, and then
the apply on every tick.

`ready` requires `recovery.owner_settled(&keeper, id)`, no composition, and none
of `in_native`, `in_hook`, `in_key`, `in_command`. `owner_settled` is what
protects newer work; it replaces the revision comparison. While waiting show
`rh.WAITING` unless the message is `rh.RESTORE_FAILED`, and clear it afterwards.

`unchanged = true` is safe because the pending copy is applied only when the
owner's own work is stored or clean.

## 8. Strip camera

Only `measure_impl` changes. If the width changed, this is not the first
measurement and there are columns, then before `cmd_focus_column`:

```odin
cap := sat_sub(sat_sub(strip.strip_width(&c.s, c.vp), c.s.gap), c.vp)
if snap.camera_x > cap { commit_cmd(c, &res, strip.cmd_set_camera_x(cap)) }
```

Check the status as the code below it does.
The result buffer holds `3 * strip.MAX_EVENTS`: one interrupt and two commands
fit. `odin/strip`, its proofs, model and replays do not change.

## 9. Ownership and failure paths

- `key_rules` owns nothing and allocates nothing. Strings are borrowed for the
  call. `control_value` returns constants.
- `code_ime.control`: the commit can be refused (`Read_Only`, budget, memory).
  Return that refusal; the mark stays. Lost permission rolls the composition
  back as today. If the commit succeeds and the line break is refused, the kana
  stay committed.
- An allocation failure of the document still fails the pane, as for an insert.
- `Code_Recovery.pending` is owned by the host. Destroy it after a successful or
  failed apply, on an invalid record, and in host close before the keeper ends.
  Reset it so that a second destroy does nothing. Mark it with `// lifetime:`.
- `body` from `recovery.effective_text` is freed after the edit in every branch.
- An event is borrowed until the callback returns and is never stored. The
  deferred quit stores a Boolean only.
- No thread, timer or foreign callback is added.

## 10. Models and proofs

**Quint, warranted.** `odin/workspace_host/code_ime.qnt` changes, because the
rule for ending a composition changes. Add:

- payload 6 = `[10]` (line break); payload 7 = a control without a meaning;
- `controlled(s, id)`: refused if not admitted, `denied` if locked, else
  `hostCommit`, caret at the old `markHi`, then for 6 a second `settle`;
- action `controlText(6 | 7)`, enabled while marked;
- action `digitFocus`: `hostCommit`, and only if accepted `revoke` with focus 2;
- `lost` extended: after `controlText` in an unlocked document the marked text is
  still shown or was committed, with or without the line break behind it.
  `digitFocus` joins the existing set of names.

Runs to add: `staleReturnTest` (a clause is selected in the mark; result
`A😀かな⏎Z`, two undo steps), `staleControlTest`, `refusedReturnTest`,
`digitFocusTest`, `refusedDigitTest`.

This was tried in a scratch copy of the model. All 32 runs pass, and 3,000 random
traces of up to 30 steps do not violate `safe`. With `controlled` replaced by
`inserted` (today's behavior), and with `digitFocus` dropping the mark, `safe`
is violated. No exhaustive check was run and nothing was replayed against Odin.
The files are in the notes directory under `model/` (`extend.py` applies the
change to the original).

**Not changed.** `rich_editor/editor.qnt`: `insert_a` already resolves the mark
first, and the new path dispatches the same event. `recovery.qnt`: it already
models choose, wait and apply. `controller.qnt`: it leaves measurement out.

**Lean: none.** The camera limit is one saturating subtraction, checked by the
table in section 1.

## 11. Files

| File | Change |
|---|---|
| `odin/key_rules/{rules,keys_darwin}.odin`, `rules_test.odin`, `keys_darwin_test.odin` | new |
| `odin/strip_window/native.odin` | `event_shortcut`, `event_key` |
| `odin/workspace_host/{native,text_selectors,code_text,stream_pane}.odin` | D1, D2, D3, Quit |
| `odin/workspace_host/code_ime/code_ime.odin` | `control` |
| `odin/workspace_host/{code_ime.qnt,code-ime.md,code_ime_replay/main.odin}` | model, table, two actions |
| `odin/composer/native/{adapter,embedded}.odin` | D1, D3, Quit |
| `odin/rich_editor/{window,window_chrome,native}.odin` | D1, D3, Quit |
| `odin/mac/{native,hop_host,vim_native,recovery,host}.odin` | D1, D3, D4, Quit |
| `odin/terminal/app/{native,host}.odin` | D1, D2, D3, Quit |
| `odin/document_host/native/client.odin` | D1 |
| `odin/diagram_window/host.odin` | Quit |
| `odin/strip_controller/controller.odin` | D5 |
| `tests/hand4/check.py` | new |
| `tests/gekko_text_input/check.py` | source rule and a planted violation |
| `tests/code_ime/check.py`, `scripts/formal_parts.json` | five new traces, `min_runs` 32 |
| `tests/check_modes/controls_rule.py` | `"tests/hand4/check.py": "verify:hand4"` |
| `mise.toml`, `ODIN-PACKAGES.md` | the task; one line for `key_rules` |

`rich_editor/window.odin` already has 1,455 lines. Do not make it longer: put new
procedures in `native.odin` or a new file of the package.

## 12. Acceptance tests

Expected values come from Apple's behavior, the tables above or plain
arithmetic, never from the code under test. No test shows a window, plays sound,
reads the clipboard or selects an input source. Use Gekko's
`vendor/gekko/tests/command_keys/events` for chosen events: the plain character
is a kana and the Command character a Latin letter.

A test file whose tests stand inside `when ODIN_TEST_INLINE` is also compiled
without that flag and with `-vet`. An import used only there needs a use at file
scope, `_ :: events.Answers`.

Events made by AppKit are translated from their key code. Existing tests that
pass a letter with a wrong code must get the right code (Z 6, X 7, C 8, V 9,
S 1, A 0, Q 12, J 38, W 13, U 32). Do not weaken their assertions.

| Test (package) | Setup | Expected |
|---|---|---|
| `control_table` (key_rules) | `""`, `"a"`, `"\r"`, `"\n"`, `"\r\n"`, U+0003, `"\t"`, U+0001, U+007F, U+F700, `"a\r"`, `"か"` | Text, Text, Newline ×4, Tab, Other ×3, Text, Text |
| `quit_key_table` (key_rules) | Q with none, Command, Command+Caps Lock, +Shift, repeat, keyUp | only the 2nd and 3rd |
| `kana_shortcuts` (workspace_host, rich_editor, composer/native, mac, terminal/app, document_host/native) | plain `つ` / Command `z`, and the package's other letters | the action of the Latin letter |
| `kana_vim_commands` (mac, terminal/app, in `verify:hand5`) | Normal mode and search with physical J producing `ま` | J moves in Normal mode and adds `ま` in a search |
| `marked_digit_moves_focus` (workspace_host) | mark `かな` in Code, Stream, Rich; Command-2 as equivalent and then as keyDown | text `…かな…` once, one discard, one undo step, focus 2, 0 calls to the input method |
| `marked_digit_refused` (workspace_host) | the same, undo budget 0 | mark, text and focus unchanged; consumed |
| `marked_known_chords` (all six) | each known chord while marked | consumed, 0 calls to the input method |
| `stale_return` (workspace_host ×3, composer/native, rich_editor, mac) | mark `かな` with `か` selected, lose and regain the key window, then each of `"\r"`, `"\n"`, U+0003, `insertNewline:` | `かな⏎`; Undo → `かな`; Undo → original |
| `stale_return_terminal` (terminal/app) | the same | command line `かな`, no submit |
| `stale_control` (same packages) | U+0001 | `かな`, no other character |
| `stale_return_refused` (workspace_host) | undo budget 0; then read-only | budget: mark and text unchanged; read-only: original text, no mark; no line break in either case |
| `quit_without_menu` (all with a key route) | Q as equivalent, then as keyDown, marked | equivalent not taken; one close request; `かな` committed |
| `quit_with_menu` (file_window) | the equivalent only | the menu's action is asked once; no `perform_close` |
| `restore_on_first_start` (mac) | stored copy; bind, `syntax_bind`, offer answered Restore, apply | text is the copy; Undo gives the file |
| `restore_marked_copy` (mac) | the copy was made while marked | committed text and mark are restored as text |
| `restore_waits` (mac) | compose or edit before the apply | nothing replaced; `WAITING`; applied once settled |
| `restore_pending_released` (mac) | close while pending | no bad memory |
| `width_round_trip` (strip_controller/consumer) | table of section 1: 3 and 8 columns, 1200 → 1728 → 1200 | cameras 600 and 3600; first column focused: 0 |

`kana_shortcuts`, `marked_digit_moves_focus`, `stale_return`,
`restore_on_first_start` and `width_round_trip` must be run **before** the change
and must fail. Keep those logs in the notes directory.

`odin/workspace_host/consumer/ime.odin:53` expects `focus_command` to refuse
while composing. That states the defect. Replace it by the rule of I3.

### Mutation controls

Run only with `ODIN_CHECK_CONTROLS=1`, gated by
`fault_controls.wanted("verify:hand4", ...)`. Each must fail in the named test.

| Name | Change | Test |
|---|---|---|
| `plain-key` | `command_character` returns the plain character | `kana_shortcuts` (workspace_host) |
| `digit-refused` | restore the `composing(ws)` refusal in `focus_command` | `marked_digit_moves_focus` |
| `control-replaces` | remove the control branch in `code_client_edit` | `stale_return` (workspace_host) |
| `clause-replaced` | do not collapse the caret in `code_ime.control` | `stale_return` (workspace_host) |
| `offer-by-revision` | pass `false` for `unchanged` | `restore_on_first_start` |
| `camera-uncapped` | skip the `camera_x > cap` command | `width_round_trip` |

## 13. The mise task

```toml
[tasks."verify:hand4"]
description = "Verify Command keys under Kana Typing, control characters over marked text, the HandCode restore offer and the strip camera after a width change"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python -B "$deps" odin/key_rules --require vendor/gekko/ime --forbid vendor/gekko/gpu --forbid vendor/gekko/gputest --forbid odin/strip_window --forbid odin/workspace_host --forbid odin/rich_editor --forbid odin/composer --forbid odin/mac --forbid odin/terminal --forbid-tests-under odin
for p in odin/strip_window odin/workspace_host odin/rich_editor odin/composer/native odin/mac odin/terminal/app odin/document_host/native; do
  mise exec -- python -B "$deps" "$p" --collection emaki=odin --require odin/key_rules --forbid vendor/gekko/gputest
done
mise exec -- python -B tests/hand4/check.py "$RAVEN_RUN_DIR/hand4"
'''
```

Add `"verify:hand4"` to `depends` of `[tasks.test]`. Remove no task.

`tests/hand4/check.py RUN_DIR` follows `tests/recovery_gaps/check.py`:

1. A `SUITES` table names package, test prefix and tests of section 12.
2. Modes come from `scripts/check_modes.py`; build each package once per mode,
   with the flags of `test()` in `tests/gekko_text_input/check.py`, and select
   the tests at run time. Run jobs through `check_jobs`.
3. A suite passes only if exactly the named number of tests finished.
4. HOME, TMPDIR and the recovery folder are private to the test process only.
   Compile and type check with the caller's HOME: the linker is found through
   the mise shim of `clang`, which refuses this checkout's `mise.toml` under
   another HOME. `tests/recovery/check.py` separates the two in the same way.
5. Controls build a private copy. A compile error or a crash is not a detection:
   the named test must report the failure.
6. It runs no model. `code_ime.qnt` belongs to `verify:formal` and its replay to
   `verify:code-ime`. The limit is five minutes; print the time per suite.

`tests/gekko_text_input/check.py` imports `audit` from
`vendor/gekko/tests/command_keys/check_key_reads.py` and runs it over `odin` and
`examples`. Plant one file with an unexplained read and require that it is found.

## 14. Implementation instructions

After every edit run the `prebuild` type check given in the task and `odin check`
for the package. Build only what you run.

1. Read the safety skill and its guide. Copy the notes' `model/extend.py` change
   into `code_ime.qnt`, and run its tests and the random simulation again.
2. Write the failing tests for D4 and D5 against today's code. Factor
   `code_recovery_offer` out without changing behavior if the test needs it. Run
   them and keep the failing logs.
3. Fix D5 (section 8). Run the controller's consumer tests and package tests.
4. Fix D4 (section 7). Run the `mac` recovery tests. Check that the anchors in
   `tests/recovery/check.py` for `odin/mac/recovery.odin` still match; if one
   must move, keep its meaning.
5. Create `odin/key_rules` with its two tests.
6. Write `kana_shortcuts` for each package and run it once to see it fail.
7. Replace the sites of D1, one package at a time:
   - `strip_window`: `event_shortcut` in place of `layout_shortcut`. Keep `-1`
     and `0`. Change `code_input_test.odin:28-32,158` to events.
   - `workspace_host/text_selectors.odin`: both reads, Control included.
   - `rich_editor`: Control-W/U, the equivalents, and chrome keys that have
     Command or Control; other chrome keys stay plain. Return goes by code.
   - `mac`: `shortcut_request` maps arrows (123–126) by key code to the private
     characters that `req_of_shortcut` expects, everything else by
     `command_character`. In `hop_read_event` replace `chars` only for Command.
     Keep `chars_err`, which three assertions in `hop_native_test.odin` count.
   - `composer/native`: Z, C, A and J by character; Return by code.
   - `document_host/native`: `command_character` with Command, else plain.
   - `terminal/app`: `command_of_event` by character; `read_key` stays plain for
     Vim, and uses the Command character for Control chords.
   - Put `// plain key: <reason>` on or directly above each remaining read.
     Correct the comments in `vim_policy/policy.odin:80`,
     `mac/hop_route/route.odin:40` and `terminal/app/host.odin:37`.
8. Add the source rule and its planted file to `tests/gekko_text_input/check.py`.
9. Write the tests for D2 and see them fail. Then in `workspace_host`:
   - `focus_command`: replace the `composing(ws)` refusal by `settle_mark(ws)`,
     called once, after the checks for blocked, closed and busy.
   - `client_shortcut` and `workspace_key`: a focus digit is always consumed.
     While marked, apply the table of section 4.
   - `client_key`: before the `composing` branch, a key with Command and a
     printable character goes to the next responder. Check Quit first.
   - Keep the text `return handled || (save_chord(key, ev) && save_refused(ws))`;
     it is an anchor in `tests/recovery_gaps/check.py`.
10. `terminal/app/host.odin:561`: a printable Command key is consumed, not
    forwarded, while composing. In `mac`, `rich_editor` and `composer/native`, a
    known Command chord that arrives as `keyDown:` is consumed.
11. Write `stale_return`, `stale_return_terminal` and `stale_control` and see
    them fail. Add `code_ime.control`, `embedded_control` and `bridge_control`,
    then the branches of section 6 in Code, Stream, Composer, Rich, HandCode and
    the terminal.
12. Add `controlText` and `digitFocus` to the replay: 6 sends `"\r"`, 7 sends
    U+0001, both through `code_ime.control`; `digitFocus` settles once and then
    hands off. Update `formal_parts.json` and `TRACES`. Run
    `bin/raven verify odin/workspace_host/code_ime.qnt` and `verify:code-ime`.
13. Add Quit to the routes of section 6, with its tests.
14. Update `code-ime.md` with the table of section 4 and the rule I4.
15. Write `tests/hand4/check.py`, add the task, the entry in `[tasks.test]`, the
    entry in `CONTROL_FILES` and the line in `ODIN-PACKAGES.md`.
16. Run the safety check with the base commit. Run once with
    `ODIN_CHECK_CONTROLS=1`: `verify:hand4`, `verify:gekko-text-input`,
    `verify:code-ime`. Then run the gate tasks: `test:workspace-host`,
    `test:rich-editor`, `verify:composer`, `verify:recovery`, `verify:packages`,
    `verify:safety`, `verify:check-modes`, `verify:hand4`. Also run
    `test:strip-controller-host`, `verify:recovery-gaps` and
    `verify:stream-pane`, whose code changes here.
17. Report each task as passed, failed or not run. The complete `mise run test`
    belongs to the merge.

If time runs short, finish in the order D3, D2, D1, D4, D5, Quit. Report what is
missing; do not leave a half-changed package.

## 15. Gekko gaps

**Missing primitives.** Until Gekko has them, `odin/key_rules` holds the first two.

| Need | API |
|---|---|
| The class of a text payload | `ime.control_text(s: string) -> Control` |
| Quit without a menu | `window.Config.quit_key: bool`: an untaken Command-Q asks `perform_close` |
| Commit before a control or a command, for every routed client | a policy in `install_routed` that sends `.Unmark` first and drops the stale range |
| Pass an unused chord to the next responder | The pin already provides `.Next_Responder` for routed clients. The workspace class forwards unused printable chords from its custom key-down method. |
| Chosen events for tests | `vendor/gekko/tests/command_keys/events` as a supported test package |

**Duplicated code between Emaki and Bukko.** Bukko was not inspected for this
slice, so nothing is claimed about it. When these primitives move, compare its
Command-key decoding, its commit-before-command rule and its handling of Quit.

## 16. Deliberately left open

- The hand check in a shown window: all five defects with real Kana Typing, and
  which message Return really sends in D3.
- `drawing_tools/keys.odin` and `diagram_tools/keys.odin` decide by key
  position. That works under Kana Typing but not on every Latin layout; both are
  portable and tied to replays.
- Layouts without Latin letters even when Command is held.
- HandEditor keeps no recovery copy. Its README states this as a decision.
- Blank space after columns are closed or made narrower without a resize.
- A control character inserted while nothing is marked behaves as before.
- An exhaustive verdict for the extended model.
- Closing the other programs with Command-W.
