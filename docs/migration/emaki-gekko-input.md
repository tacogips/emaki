# Take up Gekko's input and activation rules

Slice `emaki-gekko-input`. Base `628ff3c0`, `vendor/gekko` at `bc9a6131`. The Gekko design is
`vendor/gekko/docs/migration/gekko-ime-answers.md`; the list of edits is the Emaki table in
`gekko-implementation.md` of the notes folder.

## Required composition behavior after the Apple comparison

The 2027-01-01 comparison in `apple.md` supersedes the click and focus behavior in
the original implementation below. It needs no change in Gekko. Where a later section
contradicts this one, this section holds.

| Event | Editor action | Discards |
| --- | --- | --- |
| Press in the text or elsewhere in the same view | Commit the preview at its original position as one undo step, then handle the press using the resulting text and layout. | 1 |
| Window loses key status | Preserve the mark through deactivation and reactivation. | 0 |
| Focus moves to another pane or view in the same window | Commit the preview as one undo step before transferring focus. | 1 |
| Command-Z | Cancel only the preview. Restore the caret to the start of the mark and preserve the committed text and its undo history. | 1 |
| Paste, close, quit, or host replacement | Commit the preview before the operation. A recovery snapshot can still include live marked text. | 1 for the commit |
| Escape | Preserve each editor's existing Escape handling and the distinction between host and input-method endings. | 1 for a host end, 0 for an input-method end |

If a host commit fails, keep the mark and refuse the triggering action.

### How a host tells the two focus losses apart

`window.Hooks.focus(false)` reports effective focus, but Gekko updates
`w.native_state.focus` before it calls the hook. Inside the hook, `focus.key == false` means that
the window is no longer the key window. `focus.key == true` means that another responder of the
same window took the focus. A missing window counts as a transfer, because committing loses nothing.

- **Key loss with a mark.** The editor holds the composition: mark, session, binding and the
  editor's own focus stay. Only gestures end. While it is held, the session still answers queries
  and takes input method messages for this mark. Without a mark, an inactive editor refuses text as before.
- **Transfer.** The editor commits first. AppKit has already chosen the new responder, so a refused
  commit cannot stop it. The mark is then held in the document and committed at the next occasion.
  No Emaki editor window has a second text responder today.
- **Pane change in the workspace.** All panes share one native view, so Emaki decides. It commits
  before it asks the strip to change the focus. A refused commit refuses the press or the focus command.

### Host ends

Each editor has two operations. *Commit* keeps the previewed text as one undo step. *Cancel* drops
only the preview, for Escape where the host handles it and for Command-Z. Command-Z then collapses the caret at the
start of the mark. Both report one end. A commit whose text equals the replaced text succeeds without an undo step.
Unmarking an unchanged reconversion collapses the selection at the end of the accepted text. Insert preserves the caret at the end of the inserted range.

A close request commits first and is refused if the commit fails. Teardown that cannot be refused
tries the commit too. Only if that fails does it cancel, and the recovery copy taken before keeps the
marked text.

A failed host asks for its close only once (`strip_window.host_fail`). That close cannot be refused:
`close` still tries the commit and then proceeds. A refusal applies only while workspace and host are sound.
In the Rich window only `.Allocation` is held back while a mark is live. `.Native` and `.Overflow` still
end the window, because no retry repairs them.

A press in the Stream history is a press in the same view and commits. Scrolling the history keeps the mark.
A commit at teardown replaces the Rich text, so its old allocation is freed at that moment. The pane box and
the committed text live on until the frame lease ends.

### Terminal

The terminal is not one of these editors. Paste, undo and a press leave its mark alive and send no
discard, so nothing is lost. Key loss holds the mark. A transfer or a close cancels it with one
discard. The reason: a prompt line may go to the shell only through the user's Return, and marked
text is input that the user has not yet accepted into that line.

Two files in the notes folder come from a private copy of this checkout and are evidence, not a
finished change:

- `prototype.patch` holds the production edits below and the driver edits of the two pane fixtures.
  It applies to the base. It lacks the new tests, the check and the prose.
- `Splice.lean` holds the theorem of [Replacing marked text](#replacing-marked-text). `bin/raven lean
  prove` accepts it, and its axiom audit passes.

## Current gap

Gekko now tells the input context about every composition that the host ends. Emaki still tells it
too, so most ends are reported twice. Some ends are reported by nobody. The numbers are discards
counted on a fake input context, before and with the prototype.

| View | Action during a composition | Base | Prototype | Cause at the base |
| --- | --- | --- | --- | --- |
| Composer | Focus loss | 1 | 1 | `odin/composer/native/adapter.odin:173` |
| Composer | Escape | **0** | 1 | `adapter.odin:378` cancels and tells nobody |
| Composer | Close | **2** | 1 | `adapter.odin:150` and Gekko's detach |
| Composer | Command-Z | **0** | 1 | `adapter.odin:284` undoes the committed draft under a live mark |
| Composer | Click in the draft | **0** | 1 | `routing.odin:74` ignores it |
| Rich window | Focus loss | **3** | 1 | `odin/rich_editor/window.odin:273-287`, `:399-405` |
| Rich window | Close | **2** | 1 | the same |
| Rich window | Undo, click | 1 | 1 | |
| Rich window | Empty clip | **1**, text committed | 0, mark kept | `odin/rich_editor/layout.odin:66` |
| Terminal | Focus loss, close | **2** | 1 | `odin/terminal/app/host.odin:478-480`, `hooks.odin:191-207,234` |

`mac` (`odin/mac/vim_native.odin:98-112`) and the workspace (`odin/workspace_host/text_client.odin:17,101,126-128`)
have the same extra call. I read those two; the workspace result is measured only for a change from
Code to Rich, which gives one discard with the prototype.

**Checks that already fail at the base.** Gekko's new answers broke them, and this slice must repair them:

- `routed_discard_reentry` in `rich_editor` and `terminal/app`, and `routed_discard_on_close` in `terminal/app`.
- `tests/code_ime/main.odin:342,530,734`. `verify:code-ime` is a gate task.
- `tests/stream_pane/main.odin:211,338`, part of `verify:stream-pane`.

**Wrong text** (W3 of `debate-astra-a.md`), all measured:

- Stream and Composer: draft `abcd`, caret 3, mark `xy`, then mark `Z` over `{3,1}`. The document
  must read `abcZyd` with the mark at `{3,1}`. Today `embedded.odin:388,413` refuses it and the
  input method is not told: `abcxyd`, `{3,2}`, `last = .None`.
- An empty mark leaves `hasMarkedText` true with the old range.
- Rich: `ab\ncd` with `{1,3}` selected answers `{1,0}`. Inserting `X` over that answer gives `ab\ncXd`
  instead of `aXd`.

**Activation.** `odin/workspace_host/activate.odin` asks a second time after Gekko.
`odin/file_window/host_darwin.odin:141-148` always sets the policy, and `:197` forces activation.

### Corrections to Gekko's table

- `odin/terminal/app/host.odin:478` and the close path need **no** `ime.composition_ended`.
  `view_proj_cancel` (`odin/terminal/view/ime_view.odin:184`) calls `ime.cancel` on the bound session,
  and Gekko reports that. A further `composition_ended` would send a second discard.
- `odin/composer/native/embedded.odin:443`: `embedded_snapshot` answers nothing while
  `detach_pending` is set. A deferred detach then finds no mark and loses the discard. Drop that condition.
- `tests/workspace_silent_guard.py:125,126` require the literal lines `activate= !opts.smoke` and
  `cfg.unattended = opts.smoke` in `odin/workspace_host/native.odin`. Both must stay there.

## User journey

1. A person composes `かな` and clicks elsewhere, pastes, undoes, changes pane, closes or presses
   Escape. The candidate window goes away once. No late text lands in the old or the new pane.
2. The person converts part of a composition in the Stream pane. Only that part changes.
3. The person selects over a line end in a Rich pane and accepts a suggestion. The selection is replaced.
4. The person scrolls a Rich pane out of view while composing and back. The composition is still there.
5. `emaki workspace` comes to the front once if it was behind. Scripted runs never do.

## Invariants

- **I1.** Discards sent equal compositions that the host ended. An end caused by the input method
  (insert, unmark, empty mark, `cancelOperation:`) sends none.
- **I2.** An action that does not end the composition sends none and leaves the mark alive.
- **I3.** Text that the input method sends during a discard reaches no document.
- **I4.** A document outside the session calls `ime.composition_ended` once, after its own mark has
  ended. A document inside the session never calls it.
- **I5.** A refused edit sets `session.last`. Gekko settles refused Insert and Mark deliveries on both sides. See the Gekko gaps for a refused Unmark.
- **I6.** All queries and native ranges of one moment address the same text.
- **I7.** Cancel restores the committed text exactly. A changing commit adds one undo step. An unchanged reconversion preserves undo and redo history.
- **I8.** `odin/caret_follow` is the only caller of `ime.invalidate_coordinates`. No production file calls
  `ime.discard_marked_text`.
- **I9.** Only a run without `smoke` asks for activation, and it asks through `Config.activate`.

### Which action ended a composition in the original implementation

The brief asks for one discard per action. That holds where the action ends the composition. Some
panes leave these keys to the input method by design, and then I2 applies.

| View | Click | Paste | Undo | Pane change or focus loss | Close | Escape |
| --- | --- | --- | --- | --- | --- | --- |
| Composer | 1, new | no paste command | 1, cancels only | 1 | 1 | 1, consumed |
| Stream pane | 1 | 0, mark lives | 0, mark lives | 1 | 1 | 0, by input method |
| Code pane | 1 | 0, mark lives | 0, mark lives | 1 | 1 | 0, by input method |
| Rich pane | 1 | 0, mark lives | 0, mark lives | 1 | 1 | 0, by input method |
| Rich window | 1 | 1 | 1 | 1 | 1 | 0, by input method |
| `mac` window | 1 | 1 | 1 | 1 | 1 | 0, by input method |
| Terminal | see below | 0, refused | 0, refused | 1 | 1 | 0, by input method |

The rows of the workspace panes hold for key chords: `client_shortcut` declines them while a pane
composes. The terminal refuses commands because its owner is `.Composing` (`host.odin:641`). I did not
measure a terminal click; the test records what `h_pointer` does today and must find 0 with the mark
alive or 1 with the mark gone. The Document host is read-only and has no composition.

## Boundaries and API

No new package and no new dependency. `odin/composer` stays free of Gekko. No new Metal or AppKit
binding; three uses disappear.

`odin/composer`:

```odin
// Controller gains the marked part of preedit. The rest is text that replacements left behind.
span_from, span_to: uint,

// Replace preview bytes [lo, hi) of a live composition; the new mark covers exactly text.
controller_replace_marked :: proc(c: ^Controller, text: string, relative: document.Selection, lo, hi: uint) -> Edit_Error

// Commit text for preview bytes [lo, hi) as one edit and end the composition.
// On failure the composition is unchanged.
controller_commit_marked_range :: proc(c: ^Controller, text: string, lo, hi: uint) -> (bool, Edit_Error)
```

`controller_mark_range` returns `mark_from + span_from`, `mark_from + span_to`. The signature and meaning of
`controller_set_marked` stay; `composer/replay` calls it with an empty string and expects a mark.
`controller_recovery` stays: it stores all of `preedit` with the committed range.

`odin/rich_editor`:

```odin
// The document of native queries. lifetime: borrowed until the next edit of the panel or session.
bridge_view :: proc(b: ^Bridge) -> ime.View
// ime.Route.snapshot of a session whose user is a Bridge.
bridge_snapshot :: proc(user: rawptr) -> (ime.View, bool)
```

Private helpers: `end_mark` and `deliver_outcome` in `composer/native`, `answer_projection` and
`native_target` in `rich_editor`, `note_refusal` in `mac`, `run_config` in `workspace_host/native.odin`.

## Design

### Reporting an end

`end_mark(a) -> bool` in `composer/native/adapter.odin` returns false without a mark. Otherwise it calls
`controller_cancel_preedit`, then `ime.composition_ended(&a.session)`. Blur, Escape, click, Command-Z,
Shift-Command-Z, `embedded_cancel` and `embedded_set_focus(false)` use it.

- On focus loss, clear the logical focus **before** `end_mark`. Late text then finds a closed gate.
- `route_deliver` `.Cancel` keeps `controller_cancel_preedit`: the input method caused it.
- Undo or redo while marked only cancels the mark. Click cancels it, then places the caret as the
  Stream pane does. This changes "Respect marked selection" in `odin/composer/pane-design.md:14`.
- Detach needs no call. Gekko reads the mark from the snapshot and sends after it has cleared the slot.

The other views only lose code: the explicit calls, `discard_pending`, `composing`, `text_composing` and
the `in_native` bracket of `vim_end_mark`.

A workspace close can begin inside key interpretation. A late Insert or Mark that arrives
after the stop request can owe a discard while the pane still owns its mark. The workspace
holds that discard through Gekko. Detach consumes the hold and the mark together so that
teardown reports the end once.

### Reporting a refusal

Gekko presets `session.last = .None` before each delivery and reads it afterwards. Set `.Rejected` for a
refused Insert, Mark, or Unmark of a live mark, and `.Allocation` for a failure, unless `last` already
holds an error. Places: composer `route_deliver`, `stream_client_edit`, `code_client_edit`, `mac`
`route_deliver`. An Unmark without a mark is not a refusal.

`client_key` (`odin/workspace_host/text_selectors.odin:157`): when a lost permission rolls a Code composition
back, return at once. The key belonged to the composition.

### Replacing marked text

The controller holds draft `D`, committed interval `[f, t)`, its replacement `E` and preview
`P = D[:f] + E + D[t:]`. To replace `[lo, hi)` of `P` by `text`, with `end = f + len(E)`:

```text
tail = max(hi, end)
f2   = min(lo, f)
t2   = t + (tail - end)
E2   = P[f2:lo] + text + P[hi:tail]
span = [lo - f2, lo - f2 + len(text))
```

Theorem `splice_preview`: `D[:f2] + E2 + D[t2:] = P[:lo] + text + P[hi:]`, for `f <= len(D)`. This gives I7
for commit: one edit of `D` yields the text that the person saw.

- Validate UTF-8 and scalar cuts first, then check the length sum, allocate `E2`, and change state last.
- A missing range means the current mark. An insert commits all of `E2`; its caret is `lo + len(text)`.
- If `E2` equals `D[f2:t2]`, cancel the mark and set the caret. That makes no undo step.
- Unmark commits all of `E`. Cancel drops all of it.
- `embedded_mark` with empty text goes to `embedded_insert`, which ends the composition.
- `rich_preedit_preview` (`render.odin:541-553`) must take the whole `c.preedit` for
  `[mark_from, mark_to)`, not the marked span.

### Rich answers over line ends

The session holds one line. `answer_projection` gives the text that queries address:

- the session's line while it is marked, delivering, quiet, dead, or holds the whole selection;
- otherwise every whole line that the selection touches, if that is at most `2 * PROJECTION_WINDOW` bytes.

`bridge_view`, the caret and the hit callback use it. `native_target` resolves an explicit range against that
same text **before** the delivery changes anything. It returns the document range for the panel, and
either a session range, if the bytes lie in the session's line, or `MISSING` with `cross` set. The
existing cross path then replaces the document range and projects again. `Bridge.base_units`,
`target_of` and `native_range_ok` go away. Install `bridge_snapshot` in `rich_editor/window.odin` and, for
Rich, in `pane_route_session` (`workspace_host/text_route.odin`).

### Empty clip

`layout.odin:66` becomes `focus := viewport.focused && (p.vp_valid || was_focused)`. A hidden view neither gains
nor loses focus. `vp_valid` still stops drawing and pointer input, so no caret appears.

### Activation

- Move the `win.Config` literal and `cfg.unattended = opts.smoke` of `run_window` into `run_config` in the same
  file. The `WORKSPACE_VISUAL`, installer and `STARTUP_FIXTURE` lines stay in `run_window`.
- Delete `activation_step`, `activate_once`, `activation_done` and the call at `schedule.odin:174`.
- The gate rejects deleted files. `activate.odin` keeps its package clause and a comment that points to
  `run_config`. The operator may delete it later through `allowDeleted`.
- `file_window`: set the policy only if `activationPolicy` differs, keep the check after it, and drop
  `activateIgnoringOtherApps:`.

## Ownership and failure

| Case | Result |
| --- | --- |
| `E2` or the preview cannot be allocated | Old mark and draft unchanged, `E2` freed, `last = .Allocation` |
| Range overflows, leaves the text or cuts a character | Nothing changes, `last = .Rejected` or `.Invalid_Range`; Gekko ends the mark |
| Late text during a discard | Gekko answers `.Rejected`; the closed gate refuses it too |
| Detach while a message is active | `.Busy`; the owner retries at the outermost end; the mark is found through the snapshot |
| Snapshot fails or the query is denied | Gekko repeats the last valid ranges and gives no text |
| Rich selection over more than two windows | Collapsed answer as today |

`marked_splice` returns memory that its caller frees with `defer`. Snapshot strings are borrowed for one
message. `bridge_snapshot` and `composition_ended` take the session's own address, which outlives the
binding. Mark kept pointers with `// lifetime:`.

## Files

| File | Change |
| --- | --- |
| `odin/composer/controller.odin`, `controller_test.odin`, `Composer.lean` | Splice, its test and theorem |
| `odin/composer/native/{adapter,embedded,render,routing}.odin` | `end_mark`, `deliver_outcome`, ranges, preview, snapshot |
| `odin/rich_editor/{native,window,layout}.odin` | Answers, target, removed calls, focus |
| `odin/terminal/app/{host,hooks}.odin` | Removed calls; `host.odin` loses its `ime` import |
| `odin/mac/{native,vim_native}.odin` | `note_refusal`; `vim_end_mark` only calls `finish_mark` |
| `odin/workspace_host/{text_client,text_route,text_selectors,stream_pane,code_text,native,schedule,activate}.odin` | As above |
| `odin/file_window/host_darwin.odin` | Policy, activation |
| Route tests of the four packages, `odin/workspace_host/activate_test.odin` | Tests below |
| `tests/code_ime/main.odin`, `tests/stream_pane/main.odin` | New answers and discard counts |
| `tests/gekko_text_input/check.py`, `mise.toml` | Rules, tests, controls, one step |
| `odin/composer/pane-design.md`, `odin/rich_editor/design.md:109`, `docs/migration/emaki-stream-pane.md:210` | One sentence each where this design replaces them |

## Formal work

- **Lean.** Add `splice_preview` and its lemmas from `Splice.lean` to `odin/composer/Composer.lean`, in the
  namespace `Composer`. The range arithmetic warrants it. `verify:formal` already covers that file.
- **Quint.** `code_ime.qnt` gains the press, the loss and return of key status and Command-Z while
  marked. Handoff commits instead of restoring. A ghost value records marked text that a press, a focus change or
  a window change dropped, and `safe` refuses it. Gekko's model owns the count of discards. `composer.qnt` keeps the
  mark as a Boolean and does not change.

## Acceptance tests

All use a fake input context, no shown window and no sound. The fake counts calls and answers each
discard with a late insertion of `遅`. Every expected value below comes from the table of
required behavior at the top or from plain string replacement, not from the code. Rows below that expect a dropped preview after a
press, blur or close state the superseded rule.

| Test | Expectation |
| --- | --- |
| `composer/native` `routed_host_ends` | Blur, Escape, close, undo, redo and click: 1 discard each, draft back to `ab`, no `遅`; Escape gives no `doCommandBySelector:` |
| `composer/native` `routed_input_method_ends` | Insert, `unmarkText`, empty mark, `cancelOperation:`: 0 discards, no mark |
| `composer/native` `routed_marked_replacement` | `abcd`, caret 3, mark `xy`, `Z` over `{3,1}`: preview `abcZyd`, `{3,1}`. Insert `Q` over `{4,1}`: `abcZQd`. One undo: `abcd` |
| `composer/native` `routed_refusal_ends_once` | Draft `a😀b`, mark `xy`, then `Z` over `{2,1}`, which cuts the pair: mark gone, 1 discard, `last = .Rejected`, draft `a😀bxy`. Gekko ends a refused composition as typed |
| `composer/native` `routed_deferred_detach` | Detach inside a delivery with a live mark: total 1 |
| `composer` `marked_splice_matches_text` | Small drafts with multi-byte characters, all cuts: equals a plain splice of the preview; one undo step |
| `rich_editor` `routed_host_ends` | Blur, close, undo, paste and click: 1 each |
| `rich_editor` `routed_hidden_clip` | Empty clip: 0 discards, mark `{3,2}` and focus kept, no caret drawn; blur while hidden: 1 |
| `rich_editor` `routed_cross_line` | `ab\ncd`, `{1,3}` selected: answer `{1,3}`, substring `b\nc`, insert `X` over it: `aXd`, one undo restores. Mark `か` over it: `aかd`, mark `{1,1}`, cancel restores |
| `terminal/app` `routed_discard_on_close` | Rewrite: total exactly 1 after the last unwind, view unbound, no `遅`, with and without a deferred detach |
| `terminal/app` `routed_paste_while_composing` | Paste and click: I1 or I2 holds, with the mark and the count checked together |
| `mac` `routed_host_ends` | Blur, click, paste, undo and close: 1 each |
| `workspace_host` `activation_once` | `run_config`: `activate` true and `unattended` false without `smoke`, the reverse with it |
| `tests/code_ime` | Code to Rich and Rich to Code: 1 each, no late text in either |
| `tests/stream_pane` | Stream to Code and close: 1 each. Mark `x` over `{0,1}` of `A😀Zか`: mark `{0,1}`, draft unchanged |

`cancelOperation:`, unlike Escape, reaches the view from the input method. Insert must work on both
composer modes, `.Code` and `.Rich`.

Driver changes for Gekko's new answers, by the documented rules:

- Substring requests are cut to the document and widened to whole characters. In `A😀éZ` with a
  combining accent (6 units), `{1,1}` gives `😀` at `{1,2}`, and `{1,max}` gives the rest at `{1,5}`. In
  `A😀Z`, `{1,max}` gives `😀Z` at `{1,3}`. Empty or outside requests give nil. Edits and rectangles stay strict.
- `queries_miss` requires no text, no rectangle and no index. A denied `selectedRange` and `markedRange`
  repeat the last valid answer while the view is attached, and are `NSNotFound` without a session.
- `probe_discard` no longer expects an unbound view. Gekko may send while bound. Late text must reach nothing.
- `tests/stream_pane/main.odin:211` drops `!has_mark()`: the pane ends its mark at detach, not at the close request.

### Mutation controls

Each edits a private copy, must build, and must fail the named test. Replace `no-discard`,
`discard-before-cancel` and `close-discard-lost`, whose anchors disappear.

| Control | Edit | Rejected by |
| --- | --- | --- |
| `composer-end-untold` | Remove `ime.composition_ended(&a.session)` in `end_mark` | composer `routed_host_ends` |
| `end-told-twice` | In `terminal/app/hooks.odin`, add `ime.composition_ended(&h.view.proj.sess)` after `tv.view_proj_cancel(&h.view)` | `routed_discard_on_close` |
| `deferred-detach-forgets` | Restore `\|\| a.detach_pending` in `embedded_snapshot` | `routed_deferred_detach` |
| `splice-tail` | `s.to = c.mark_to` | `routed_marked_replacement`; use a range past the preedit |
| `refusal-untold` | Remove the assignment in `deliver_outcome` | `routed_refusal_ends_once` |
| `hidden-focus-lost` | Remove `\|\| was_focused` | `routed_hidden_clip` |
| `cross-answer-lost` | `snapshot = nil` in `rich_editor/window.odin` | `routed_cross_line` |

For `splice-tail`, extend `routed_marked_replacement`: mark `xy` in `abc|d`, then `W` over `{4,2}` must give the
preview `abcxW`.

## The task `verify:gekko-text-input`

It exists and is already in `[tasks.test]`. Add one line; keep the rest. The complete block:

```toml
[tasks."verify:gekko-text-input"]
description = "Keep text client plumbing in Gekko and the candidate window next to the marked text"
depends = ["build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
python -B "$deps" odin/caret_follow --collection emaki=odin --require vendor/gekko/ime --forbid vendor/gekko/window --forbid vendor/gekko/gpu --forbid vendor/gekko/gputest --forbid odin/workspace_host --forbid odin/rich_editor --forbid-tests-under odin
for p in composer/native document_host/native mac rich_editor terminal/app; do
  python -B "$deps" "odin/$p" --collection emaki=odin --require vendor/gekko/ime --require odin/caret_follow --forbid vendor/gekko/gputest --forbid-tests-under odin
done
python -B "$deps" odin/workspace_host --collection emaki=odin --require vendor/gekko/ime --require odin/caret_follow --forbid vendor/gekko/gputest
python -B scripts/formal_part.py odin/caret_follow/follow.qnt
python -B scripts/formal_part.py odin/composer/Composer.lean
python -B tests/gekko_text_input/check.py
'''
```

In `check.py`:

- Extend the rule `context` with `discard_marked_text`. It has no exception.
- Add the rule `activation`: `\b(activateIgnoringOtherApps|setActivationPolicy|activation_step)\b`. Its one
  exception is `setActivationPolicy` in `odin/file_window/host_darwin.odin`, count 1: a hidden window needs
  the policy `Prohibited`.
- Add planted violations: a `discard_marked_text` call in `odin/mac/native.odin`, and an
  `activateIgnoringOtherApps` call in `odin/workspace_host/activate.odin`.
- Add the new tests to `TESTS`: `activation_once` to `odin/workspace_host`, and a new row
  `odin/composer` (`composer`, `marked_splice_matches_text`).
- Replace the controls as listed. Keep the `follow` rule and its single exception.

## Instructions

1. Read `shared/odin-safety/SKILL.md` and `GUIDE.md`. Write the route tests first, on the base, and keep the
   log that shows them failing.
2. Add the splice to `controller.odin`, `marked_splice_matches_text`, and the theorem. Run
   `bin/raven lean prove odin/composer/Composer.lean`.
3. Edit `composer/native`: `embedded.odin`, `render.odin`, then `end_mark`, `deliver_outcome` and their callers in
   `adapter.odin` and `routing.odin`.
4. Edit `rich_editor`: `native.odin`, `window.odin`, `layout.odin`. Existing tests must pass unchanged.
5. Edit `terminal/app`. Remove the unused import. Rewrite `routed_discard_on_close`.
6. Edit `mac`. Do not touch `finish_mark`.
7. Edit `workspace_host` text files, then activation. Keep both guarded lines in `native.odin` and the test
   name `activation_once`; `tests/hand_run/check.py:28` runs it by name.
8. Edit `file_window/host_darwin.odin`.
9. Edit the two fixture drivers and add the pane changes from Rich and from Stream.
10. Edit `check.py`, `mise.toml` and the three prose files.
11. After every edit run `typecheck.py "$PWD" 628ff3c018d5fb3d7a12d2971ec492a059e07f47 prebuild`. List a
    package that needs a build in `needs-build.txt` as `package: reason`.
12. Run `verify:gekko-text-input` once with `ODIN_CHECK_CONTROLS=1`, then `test:workspace-host`,
    `test:rich-editor`, `verify:code-ime`, `verify:stream-pane`, `verify:composer`, `test:mac`, `verify:file-window`,
    `test:macos-activation`, `verify:packages`, `verify:safety` and `verify:check-modes`. After a failure repeat
    only that task. The complete `mise run test` is left for the merge.

`prototype.patch` may be used for steps 2 to 9. Review every hunk against this document.

## Evidence so far

The prototype was built in a private copy with `-o:none`, the memory checks on and one fixed seed.

| Suite | Result |
| --- | --- |
| `composer` 20, `composer/native` 69, `mac` 84, `document_host/native` 46 | all passed |
| `rich_editor` 229 | all passed |
| `workspace_host` 137, its `consumer` 84 | all passed |
| `terminal/app` 36 | 35 passed; `routed_discard_on_close` fails until it is rewritten |
| `tests/code_ime` `full`, `never`; `tests/stream_pane` `full`, `close` | passed with the updated drivers |
| `tests/candidates_follow` at 1x and 2x | passed |
| `tests/workspace_silent_guard.py` | passed; its controls were left out |

Single probes also gave the expected values of `routed_marked_replacement`, `routed_refusal_ends_once`,
`routed_hidden_clip` and `routed_cross_line`. They checked neither the drawn caret nor the undo of the Rich insert.

The counts above include a few temporary probes. After those suite runs `workspace_host/text_route.odin` gained the
Rich snapshot and activation moved to `run_config`; `code_ime`, `consumer` and `activation_once` ran again,
the other suites did not. No mise task, `typecheck.py`, optimized build or mutation control was run.
`file_window` was only type-checked.

## Gekko gaps

- Wish, not a blocker: `window.Hooks.focus` could pass the reason of a loss, so that hosts need not
  read `w.native_state.focus.key`. A responder change while the window is not key sends no hook. The held mark
  then stays until the next focus or press. Nothing is lost.
- A direct native Unmark refusal can be recorded in `session.last`. The pinned Gekko
  Unmark handler leaves a refused live mark for the owner to settle, while Insert and
  Mark refusals use Gekko's rollback path.
- `ime.detach_when_idle(view)`: every client keeps its own `detach_pending` flag and retry.
- `gekko/window` has no hidden mode with the policy `Prohibited`, so `file_window` keeps its own AppKit code.
- The projection of a multi-line document on a single-line session exists in `rich_editor` and `mac/sync`,
  and in Bukko's editors. It should be one package in Gekko.
- The fake input context is copied into five Emaki test files. `vendor/gekko/tests/ime_answers/rig` could be shared.

## Open

- `mac/sync` projects one line too, so its answers for a selection over line ends stay collapsed. The
  brief names only Rich.
- A Rich selection over more than `2 * PROJECTION_WINDOW` bytes keeps the collapsed answer.
- A file window started from a terminal may open behind it, because nothing forces activation any more.
  This needs a hand check on a shown window.
- Real input methods were not driven. A hand check with Japanese input should cover the Stream pane.

## Implementation status

The workspace and standalone text clients now use Gekko's discard and snapshot rules.
The Rich replay models preview-only Command-Z and acceptance on a press or logical focus transfer.
Offscreen reconversion tests cover caret placement and history in Composer, Stream, Code, Rich and the standalone mac editor.
The splice theorem and its tests cover replacement of preview bytes, including ranges
that extend beyond the mark and allocation failure before publication. Rich's hidden
viewport keeps its live mark and skips frame preparation until the clip is visible.
The file window keeps its conditional policy request. Workspace activation comes from
`Config.activate` and the smoke guard still requests an unattended window.

`verify:gekko-text-input` remains in the main suite and checks the composer proof's
coverage alongside the routed tests and mutation controls. Shown-window activation
and a real Japanese input method remain hand checks.

The composition correction now commits before presses, paste, pane transfers and close.
The original rows above describe the earlier migration and are superseded by the
event table at the top. Code and Stream offscreen fixtures, both Composer journeys,
and routed Rich, Mac and terminal tests exercised the corrected paths. The Code
model and Odin replay passed. An exhaustive model-check verdict remains open.
The broader workspace smoke run stops before the Rich IME portion at Code column
action 14 on both the base and this checkout.
