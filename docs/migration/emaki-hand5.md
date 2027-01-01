# Kana Typing in Vim, and Quit, Select All and Save while text is marked

Base: `36e883e6bc879f08652b3ddd8d4d49c493f1b7e7`, Gekko pin `0f0428c0e5aee086ad550b51a4c32340d963cc28`.
This is the design for slice `emaki-hand5`. Its input is the fifth check by hand
in shown windows (notes: `hand5.md`, `apple.md`, `keys-kana.log`).

**The slice has two parts.**

| Part | Points | State |
|---|---|---|
| A | 2 Quit, 3 Select All, 4 Save | Implemented, with the offscreen cases in `verify:hand5` |
| B | 1 Vim and Hop under Kana Typing | Implemented with Gekko pin `fdb2b75b90f224654569541214f87f19ee2e9955`. Physical Kana Typing remains open |

What was run for this design:

- the new Gekko procedure, its tests and controls, in a scratch clone of Gekko
- small probes against real AppKit objects
- the production edits of section 11 in a scratch copy of `odin/`: `odin check` of
  the five changed packages, the HandFile journey on a hidden window, and a few
  tests of `mac` and `rich_editor` (notes: `design-check.log`)
- after the review: the terminal test `selector_keeps_mark` in another scratch copy.
  It failed on the base and passed with the edit of step 12, together with four
  existing terminal tests (notes: `terminal-selector.log`)

The probes above were run during design review. During implementation, all 12
offscreen cases reproduced their regressions on the baseline before the production
changes. The run logs are recorded in the slice notes in `implementation.md`.

## 1. Verified current gap

### Point 1: keys without Command are read as kana

Hand4 repaired chords that hold Command. A key without Command is still read
from `characters` or `charactersIgnoringModifiers`, which are kana under Kana
Typing. So `j` arrives as `ま` and no Vim command matches.

| Site | Read | Used for |
|---|---|---|
| `odin/workspace_host/text_selectors.odin:246` | `characters` | Code Vim and Hop, Stream history Vim and Hop, document reader |
| `odin/strip_window/native.odin:479`, `:500` | `characters` | the same panes when the window delivers the key |
| `odin/mac/vim_native.odin:48` | ignoring modifiers | HandCode Vim |
| `odin/mac/hop_host.odin:237`, `:245` | both | HandCode Hop, target and labels |
| `odin/composer/native/adapter.odin:432` | `characters` | history Vim of the Composer |
| `odin/document_host/native/client.odin:139` | ignoring modifiers | reader Vim and Hop labels |
| `odin/terminal/app/native.odin:36`, `:52` | both | terminal Normal and Visual mode, prompt, Hop |

`code_wants_chars` (`odin/workspace_host/code_text.odin:67`) and
`stream_wants_chars` (`odin/workspace_host/stream_history.odin:53`) choose who
gets characters. That choice is right. Only the character is wrong.

### Point 2: HandFile ignores Command-Q while text is marked

`should_close` (`odin/file_window/host_darwin.odin:603`) puts `has_marked(w)`
into the lifecycle facts. The lifecycle refuses to close a marked window, and
only a status label changes (`:642`). The user sees no question. `run_command`
(`:580`) refuses New, Open, Save, Save As and a dropped file the same way
(`:585`). A probe on a real hidden window repeated it: marked Quit asked 0
times and left the window live. After a commit it asked once.

### Point 3: Command-A differs

| Editor | While marked today | Where |
|---|---|---|
| Workspace Code, Rich, Stream | mark kept, nothing selected | `odin/workspace_host/text_selectors.odin:157` |
| Composer window | mark kept, nothing selected | `odin/composer/native/adapter.odin` |
| Terminal, key and menu | mark kept, nothing selected | `odin/terminal/app/host.odin:643` |
| HandCode | commits, then selects all | `odin/mac/commands.odin:240`, `:267` |
| HandEditor | commits, then selects all | `odin/rich_editor/dispatch.odin:358` |
| HandFile | not checked by hand | Edit menu, `selectAll:` (`host_darwin.odin:413`) |

The `selectAll:` selector (`doCommandBySelector:`) is a second way in. While text is
marked, Code, Stream, Composer, HandCode, Rich and the terminal
(`odin/terminal/app/native.odin:158`) all commit the mark for it, like for any other
selector. The terminal then moves its caret behind the word.

Apple does not give one answer. The hand check saw HandStd keep the underline
and select nothing. But a probe that sent `selectAll:` straight to a marked
`NSTextView` committed the text and selected everything. HandFile sends that
action from its Edit menu, so it probably behaves like the probe. A hidden
window has no key window, so the menu route could not be tested there.

### Point 4: Command-S differs

| Editor | While marked today | Where |
|---|---|---|
| HandCode | refused, "finish composition before saving" | `odin/mac/commands.odin:226`, `:395` |
| HandFile | refused, "Finish the text composition first" | `odin/file_window/host_darwin.odin:585` |
| HandEditor | consumed, not submitted, no message | `odin/rich_editor/dispatch.odin:345` |
| Workspace | "Not saved" note, mark kept | `odin/workspace_host/text_selectors.odin:156`, `native.odin:338` |

The brief gives Apple's rule: commit, then save. It was not measured here.

## 2. Rules

**Quit.** The mark is committed once, then the program asks its normal question
about unsaved changes. If the commit fails, the window stays open and says why.

**Select All.** While text is marked, the key is consumed, the mark stays and
nothing is selected. This holds for the key, the menu and the `selectAll:`
selector.

Reason: after "commit and select everything" the next kana replaces the whole
document, including the word just typed. With this rule nothing can be lost.
Most of our editors and the observed HandStd already do it. After Return,
Command-A works as usual.

**Save.** A save that can run commits the mark once, puts the caret behind the
committed text, and saves. A save that cannot run changes nothing, the mark
included.

- "Cannot run" means: a read-only document, HandCode in smoke mode, HandCode
  without a file, and every workspace pane, because the workspace writes no files.
- So the workspace keeps its present behavior: it shows its note and leaves the
  mark. That is the same rule and needs no change. The native route
  (`workspace_key`) decides this before the pane sees the key.
- A Rich panel with `source_mode` or `save_shortcut` has a client that saves. If
  such a panel gets the key directly from the strip, it follows the panel rule: commit,
  caret behind the text, one submission. No production workspace sets these flags.
  Only the fixture of `rich_submit_save_shortcut_modes` does.
- The caret moves because an input method can select one clause inside the mark.
  If that selection survived the save, the next key would replace the clause.
- Command-Return in HandEditor shares the save branch, so it follows the rule.
  Command-Return in a plain Rich panel is a submit without a save and stays as is
  (`odin/workspace_host/rich_submit_test.odin`).

## 3. User journey

1. In HandFile, type `かな` and leave it underlined. Press Command-Q. The text is
   committed and the question about unsaved changes appears once. Cancel keeps
   the window open with `かな` as normal text and the caret behind it.
2. In HandCode, type `かな`, press Command-S. The file holds `かな`. The title
   shows it as saved. Typing goes on behind the word.
3. In any editor, type `かな`, press Command-A. The underline stays. Return, then
   Command-A selects everything.
4. After part B: HandCode or the Code pane with Vim, Kana Typing, Escape. `h j k l`,
   `w`, `x`, `u`, `i` work. `/` followed by kana still searches for kana.

## 4. Invariants

1. Quit, close and a runnable save commit a mark at most once. The document then
   holds each marked character exactly once.
2. A refused or failed commit loses nothing: no close, no write, the mark stays.
3. Select All never changes the text, the mark or the selection while text is marked.
4. After a save the selection is a caret behind the committed text.
5. The commit happens before `w.busy` is set, so the native callback can
   synchronize the engine and no question runs with a live mark.
6. The rules for unmarked text do not change.

## 5. Package boundaries and API for part A

No new package, dependency or public procedure.

| Package | New private code |
|---|---|
| `odin/file_window` | `commit_mark`, `text_view_class`, `select_all_imp` in `mark_darwin.odin` |
| `odin/mac` | `finish_mark_at_end` in `commands.odin` |
| `odin/rich_editor` | none, two branches change |
| `odin/terminal/app` | none, one condition changes |

`odin/file_window` sends Objective-C messages itself. That is justified here:
the package is the AppKit host of an `NSTextView`, it already does this
everywhere, and `tests/file_window/check.py:225` forbids it to import Gekko. It
adds no `foreign import`. `host_darwin.odin` has 994 lines, so new procedures go
to the new file.

### `odin/file_window/mark_darwin.odin` (new)

```odin
#+build darwin
package file_window

// Marked text of the control: commit it for a file action, keep it for Select All.

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

// Commits marked text as typed and puts the caret behind it. False means text is still
// marked. The input context must forget the text too. Otherwise the input method would
// insert it again after a declined question.
@(private)
commit_mark :: proc(w: ^File_Window) -> bool {
	if !has_marked(w) {return true}
	if w.phase != .Live || w.busy {return false}
	NS.scoped_autoreleasepool()
	view := Id(w.view)
	mark := intrinsics.objc_send(NS._NSRange, view, "markedRange")
	intrinsics.objc_send(nil, view, "unmarkText")
	if has_marked(w) {return false}
	if ctx := intrinsics.objc_send(Id, view, "inputContext"); ctx != nil {
		intrinsics.objc_send(nil, ctx, "discardMarkedText")
	}
	intrinsics.objc_send(nil, view, "setSelectedRange:", NS._NSRange{mark.location + mark.length, 0})
	return true
}

// A text view whose Select All leaves marked text alone. NSTextView would commit and select
// everything, and the next key would replace it.
// lifetime: the class is registered once and lives as long as the process.
@(private)
text_view_class :: proc() -> Id {
	NAME :: "EmakiFileTextView"
	if cls := class_id(NAME); cls != nil {return cls}
	cls := ObjC.objc_allocateClassPair(ObjC.objc_lookUpClass("NSTextView"), NAME, 0)
	if cls == nil {return nil}
	if !bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("selectAll:"), auto_cast select_all_imp, "v@:@")) {
		ObjC.objc_disposeClassPair(cls)
		return nil
	}
	ObjC.objc_registerClassPair(cls)
	return class_id(NAME)
}

@(private)
select_all_imp :: proc "c" (self: Id, sel: NS.SEL, sender: rawptr) {
	if intrinsics.objc_send(bool, self, "hasMarkedText") {return}
	Action :: #type proc "c" (Id, NS.SEL, rawptr)
	method := ObjC.class_getInstanceMethod(ObjC.objc_lookUpClass("NSTextView"), auto_cast sel)
	if method == nil {return}
	Action(ObjC.method_getImplementation(method))(self, sel, sender)
}
```

A probe confirmed that `+scrollableTextView` on such a subclass returns a view of
the subclass, that the override keeps the mark through `selectAll:` and through
`doCommandBySelector:`, and that it selects everything when idle (notes:
`probe-text-view-class.log`). Look `NSTextView` up at run time as shown. A probe
that used `intrinsics.objc_find_class` without linking AppKit got a nil
superclass and crashed.

### `odin/mac/commands.odin`

```odin
// Commits a mark as typed and puts the caret behind it, so that the next key cannot replace
// a clause the input method had selected. False keeps the mark.
finish_mark_at_end :: proc(h: ^Host) -> bool {
	mark, active := editor.engine_composition(&h.eng)
	if !finish_mark(h) {return false}
	if !active {return true}
	editor.engine_set_selection(&h.eng, document.selection_cursor(mark.to))
	return after_engine_change(h, false)
}
```

## 6. Ownership and failure paths

| Case | Result |
|---|---|
| `unmarkText` leaves text marked | `commit_mark` is false. The lifecycle vetoes as today, the label says "Finish the text composition first" |
| Quit during another file action (`w.busy`) | No commit. Veto as today |
| The question is declined | Window live, committed text stays, dirty. The next Quit asks again once |
| Save fails on disk after the commit | The text is committed and unsaved, the document stays dirty |
| Class registration fails | Building the window fails and `window_open` returns its present native error. A half-built class is disposed |
| HandCode commit fails | `finish_mark` reports it. No write, the mark stays |
| Rich commit fails | `resolve_composition` sets `r.err`. Not submitted, the preview stays |

Ownership: `mark` ranges and `inputContext` are borrowed for the call. The new
file allocates nothing in Odin. The view keeps its present retain and release.
All code runs on the main thread. No `defer`, thread or foreign callback is added
except the method above, which does not touch Odin's context.

## 7. Files

| File | Change |
|---|---|
| `odin/file_window/mark_darwin.odin` | new |
| `odin/file_window/host_darwin.odin` | three lines |
| `odin/file_window/mark_darwin_test.odin` | new |
| `odin/file_window/design.md` | line 35: marks are committed first |
| `examples/file_window/acceptance.odin` | lines 373 to 389 |
| `odin/mac/commands.odin`, `native.odin` | Save and Select All |
| `odin/mac/mark_command_test.odin`, `odin/mac/hop_native_test.odin` | Save tests and native Select All routes |
| `odin/mac/design.md` | line 42: "Refuse save while marked" |
| `odin/rich_editor/dispatch.odin`, `native.odin` | Save and Select All |
| `odin/rich_editor/headless_test.odin`, `odin/rich_editor/ime_test.odin` | save submission and Select All tests |
| `odin/workspace_host/code_text.odin`, `stream_pane.odin`, `odin/composer/native/adapter.odin`, `odin/terminal/app/native.odin` | the `selectAll:` selector |
| `odin/workspace_host/hand5_test.odin`, `odin/composer/native/route_test.odin`, `odin/terminal/app/route_test.odin` | selector tests |
| `odin/workspace_host/code-ime.md` | one table row |
| `odin/workspace_host/rich-submission.md` | the row for source mode and save shortcut |
| `odin/workspace_host/rich_submit_test.odin` | `rich_submit_save_shortcut_modes` stated the former rule |
| `odin/rich_editor/proofs/Editor.lean` | `opted_preview_blocked` stated the former rule |
| `tests/gekko_text_input/check.py` | one reviewed exception |
| `tests/hand5/check.py`, `tests/hand4/check.py`, `tests/check_modes/controls_rule.py`, `mise.toml` | the new task |

## 8. Lean and Quint

No new model. One proof file changes. The first version of this section said that
none does, which was wrong.

- `Emaki.Source` in `odin/rich_editor/proofs/Editor.lean` had the theorem
  `opted_preview_blocked`: an opted-in panel never saves while marked. It still
  proved after the change, because the theorem is about its own definitions and
  not about the Odin code. Two theorems replace it. `failed_commit_blocks`: a preview that
  cannot be committed is never saved. `committed_preview_saves`: a preview that is
  committed first saves exactly as unmarked text does. `marked` in `request` now
  means "still marked after the commit attempt".
- The commit is one step before an existing transition. The close decision still
  goes through `lifecycle_step`. `Facts.marked` now means "text that could not be
  committed", and `Verified.lean` proves the veto for any value of it.
- `tests/file_window/file_window.qnt` has no marks.
- `select_all_a` in `odin/mac/input.qnt` is enabled only without a mark, and the
  model has no save.
- Nothing here computes. The only number is the end of a range AppKit returned.

The existing models and replays of the changed packages still run in their tasks.

## 9. Acceptance tests

Expectations come from the rules in section 2, not from program output. Write
each test first and record that it fails on the base.

| Test | Steps | Expected | Before |
|---|---|---|---|
| file_window `quit_while_marked` | Hidden window, insert `ab`, caret at 1, mark `かな`, discard answer Decline, `window_invoke(.Quit)` | asked 1, no mark, text `aかなb`, engine `aかなb`, selection 3,0, phase Live. Quit again: asked 2, text unchanged. Then Accept: phase Closing | asked 0 |
| file_window `save_while_marked` | Mark `かな` in a new document, `confirm_save_path` and `pick_save` accept a path in `RAVEN_RUN_DIR`, `.Save` | the file holds E3 81 8B E3 81 AA, no mark | no file |
| file_window `select_all_keeps_mark` | insert `ab`, caret 1, mark `かな`, `window_select_all` | mark stays, selection unchanged. After `window_unmark`, `window_select_all` gives 0,4 | mark gone |
| mac `save_commits_mark` | Real file `seed` in `RAVEN_RUN_DIR`, `msync.init` and `start` as in `draft_recovery_test.odin:19`, caret at 4, mark `かな` with relative selection {0,1}, `do_save` | file `seedかな`, not composing, selection is a caret at byte 10, not dirty | file `seed` |
| mac `refused_save_keeps_mark` | the same without a path | still composing, status "scratch buffer: pass a file to save" | other status |
| mac `select_all_keeps_mark` | Window fixture `Z`, mark `かな` {0,1}. Command-A by `keyDown:`, by `performKeyEquivalent:`, as action `selectAll:` and as selector | still composing, engine text and selection as before | commits |
| rich `select_all_keeps_mark` | Panel `本文`, mark `かな`, Command-A by dispatch, and `selectAll:` through `bridge_do_command` | mark active, text `本文`, no history entry | commits |
| rich, two changed tests | select all of `本文`, mark `かな` or `入力`, Command-S; again with Command-Return | handled, submitted, changed, no mark, text is the marked word, selection behind it | not submitted |
| workspace `rich_submit_save_shortcut_modes` (changed) | Both flags. Select all, mark a word with a clause selected, Command-S; again with Command-Return. Each first through `workspace_key`, then through `sw.host_key` | `workspace_key`: consumed, mark, revision and count unchanged. `sw.host_key`: one submission, no mark, text is the word, caret behind it | not submitted |
| workspace `selector_keeps_mark` | Code and Stream, mark `かな`, `doCommandBySelector:` with `selectAll:` | still marked, committed text unchanged | commits |
| composer `selector_keeps_mark` | the same | the same | commits |
| terminal `selector_keeps_mark` | Fixture `echo hi`, mark `かな` {0,1}, selector `selectAll:`. Then `unmarkText` and the selector again | still composing, input `echo hi`, session selection and `selectedRange` unchanged. Then input `echo hiかな` and a selection that is not empty | commits, input `echo hiかな` |

Byte 10 is 4 bytes of `seed` plus two kana of 3 bytes each.

Existing tests that must keep passing unchanged: `marked_known_chords` in every
package, `save_request_is_answered`, `rich_submit_composition_routes`,
`shortcuts_while_marked`, `quit_with_menu`, `quit_without_menu`.
`rich_submit_save_shortcut_modes` is not among them: its last block stated the
former save rule. The first gate run found that.

`examples/file_window/acceptance.odin:373-389` states the former rule. Replace it
with this script. The disk bytes at the end stay `日本テfresh`, which
`tests/file_window/check.py` expects.

1. Mark `にほん`. `live_bytes` is still `fresh`.
2. Discard answer Decline. Invoke Quit. Expect one `discard` prompt, no mark, phase
   Live, title and text `にほんfresh`.
3. Select 0,3 and insert `日本`. Expect `日本fresh`.
4. Mark `テ`. Invoke Save without unmarking. Expect `日本テfresh` on disk, no mark.

New, Open and Close share these two paths. Repeat step 2 with `.Close` and `.New`
in `quit_while_marked`, not in the acceptance run.

### Mutation controls

Each control edits one line in a private copy. The named test must then fail.

| Control | File | Edit | Test |
|---|---|---|---|
| `quit-refused` | `odin/file_window/host_darwin.odin` | `marked = !commit_mark(w),` to `marked = has_marked(w),` | file_window `quit_while_marked` |
| `file-save-refused` | same | `marked := !commit_mark(w)` to `marked := has_marked(w)` | file_window `save_while_marked` |
| `file-select-all` | `mark_darwin.odin` | remove the `hasMarkedText` return in `select_all_imp` | file_window `select_all_keeps_mark` |
| `mac-save-clause` | `odin/mac/commands.odin` | `document.selection_cursor(mark.to)` to `document.selection_cursor(mark.from)` | mac `save_commits_mark` |
| `mac-select-all` | `odin/mac/commands.odin` | remove the new guard | mac `select_all_keeps_mark` |
| `rich-save-refused` | `odin/rich_editor/dispatch.odin` | restore `r.submitted = !p.comp.active` in place of the commit | rich `source_save_respects_focus_and_composition` |
| `terminal-select-all` | `odin/terminal/app/native.odin` | `if name == "noop:" \|\| name == "selectAll:" {` to `if name == "noop:" {` | terminal `selector_keeps_mark` |

**Not covered by a test:** removing `discardMarkedText`. Its effect needs a real
input method. It is a check by hand (section 13).

## 10. Task `verify:hand5`

In `mise.toml`, directly after `verify:hand4`:

```toml
[tasks."verify:hand5"]
description = "Verify Quit, Select All and Save while text is marked"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python -B "$deps" odin/file_window --collection emaki=odin --require odin/file_editor --require odin/editor --forbid vendor/gekko --forbid odin/recovery_host --forbid odin/mac --forbid examples --forbid-tests-under odin
mise exec -- python -B tests/hand5/check.py "$RAVEN_RUN_DIR/hand5"
'''
```

Add `"verify:hand5"` after `"verify:hand4"` in `depends` of `[tasks.test]`
(`mise.toml:433`). `tests/hand5/check.py` runs the suites of hand5 the way `tests/hand4/check.py` does, with
other tables: the controls of section 9 and these suites.

```python
SUITES = {
    "file_window": ("file_window", ("quit_while_marked", "save_while_marked", "select_all_keeps_mark")),
    "mac": ("main", ("save_commits_mark", "refused_save_keeps_mark", "select_all_keeps_mark")),
    "rich_editor": ("rich_editor", ("select_all_keeps_mark", "source_save_respects_focus_and_composition",
                                    "rich_save_commits_composition")),
    "workspace_host": ("emaki_workspace_host", ("selector_keeps_mark", "rich_submit_save_shortcut_modes")),
    "composer/native": ("composer_native", ("selector_keeps_mark",)),
    "terminal/app": ("main", ("selector_keeps_mark",)),
}
```

Do not copy the runner. In `tests/hand4/check.py` split `main` at the line that
computes `controls`: the rest becomes `run_all(out, controls)`. `tests/hand5/check.py`
loads that file with `importlib`, sets its `SUITES` and `CONTROLS` to its own tables,
and calls `run_all`. It must hold both tables and the call
`fault_controls.wanted("verify:hand5", table)` itself, because
`tests/check_modes/controls_rule.py` looks for them in the registered file.

## 11. Implementation instructions, part A

After every edit run `odin check PACKAGE -vet -no-entry-point -collection:emaki=odin`
and the `prebuild` type check of the brief. Build only what you then run.

1. Write the tests of section 9 in the files of section 7. In `file_window` put
   them inside `when #config(ODIN_TEST_INLINE, false)`, as
   `quit_darwin_test.odin` does. Open with `window_open(&w, {root = root, hidden = true, choices = ...})`.
   Keep the `File_Window` in file-private static storage. End each test with an
   accepted close and `window_destroy`. Run each new test on the base code and
   keep the log of its failure.
2. Add `odin/file_window/mark_darwin.odin` from section 5.
3. `odin/file_window/host_darwin.odin`:
   - line 304: before it add `class := text_view_class()` and return false when it is
     nil, in the style of the `scroll == nil` check. Send `scrollableTextView` to `class`.
     The file then has 998 lines.
   - line 581: `marked := !commit_mark(w)`.
   - line 615: `marked = !commit_mark(w),`.
   - Change nothing else. `sync_text` already runs after both lines.
4. Replace the acceptance script (section 9). Update `odin/file_window/design.md:35`:
   a file action or close first commits marked text, and vetoes only if that fails.
5. `tests/gekko_text_input/check.py`: add to `ALLOWED`
   `("context", "odin/file_window/mark_darwin.odin", "discardMarkedText"): (1, "the file view is an NSTextView without a Gekko session")`.
6. `odin/mac/commands.odin`:
   - add `finish_mark_at_end` after `finish_mark`.
   - in `run_command`, after the `command_permitted` check:
     `if req.cmd == .Select_All && msync.composing(&h.sync) {return true} // see "Select All" in emaki-hand5.md`.
   - in `do_save`, delete the `msync.composing` branch. After the `h.path == ""`
     branch and before `refresh_dirty(h)` add `if !finish_mark_at_end(h) {return true}`.
     The order matters: a save that cannot run must not commit.
   - rewrite the first rule of the header comment: a mark is finished before any
     command, except that Select All leaves it alone and a save that cannot run
     does not touch it.
7. `odin/mac/native.odin`:
   - `commit_control_mark` calls `finish_mark_at_end`. On false it keeps its
     `note_refusal(h, h.sess.last, false)`. Remove the code that moved and the import
     of `../document`, which is then unused.
   - in the marked switch of `.Command` add `case .Select_All: return .Handled` and
     `case .Save:` with an empty body and the comment `// do_save commits`.
8. `odin/mac/design.md:42`: replace "Refuse save while marked, with visible
   feedback" with the Save and Select All rules.
9. `odin/rich_editor/dispatch.odin`:
   - in the save branch replace `r.submitted = !p.comp.active` with:
     ```odin
     if p.comp.active {
     	end := p.comp.ins.to
     	if !resolve_composition(p, r) {return}
     	rc.set_selection(&p.cmds, document.selection_cursor(end))
     }
     r.submitted = true
     ```
   - in `case "a"`, replace the `resolve_composition` line with
     `if p.comp.active {return} // marked text stays, nothing is selected`.
10. `odin/rich_editor/native.odin`, `bridge_do_command`: in the `#partial switch
    command.op` add `case .Select_All: return true, {}`.
11. `odin/rich_editor/headless_test.odin`: change
    `source_save_respects_focus_and_composition` and rename
    `rich_save_keeps_formatting_and_blocks_composition` to
    `rich_save_commits_composition`, with the expectations of section 9. Mark
    again before each of the two keys. Search the repository for the old name.
12. The `selectAll:` selector while marked, one line each in the `#partial switch op.op`:
    - `odin/workspace_host/code_text.odin:191`: `case .Select_All: return`.
    - `odin/workspace_host/stream_pane.odin:398`: `case .Select_All: if marked {return}`.
    - `odin/composer/native/adapter.odin:399`: `case .Select_All: return .Handled`.
    - `odin/terminal/app/native.odin:160`, which has no such switch:
      `if name == "noop:" || name == "selectAll:" {`. `delivery` stays `.Handled` and
      `text_done` still runs. Unmarked, the selector goes to the session as before.
    Check that no open busy flag or scope is left by the early return. If one is,
    use the exit the `noop:` line above uses.
13. `odin/workspace_host/code-ime.md`: in the row "Command-S while marked" add that
    the workspace writes no files, so this save cannot run.
14. Split the runner of `tests/hand4/check.py`, write `tests/hand5/check.py`, add
    `"tests/hand5/check.py": "verify:hand5"` to `CONTROL_FILES` in
    `tests/check_modes/controls_rule.py`, and edit `mise.toml` (section 10).
15. Run `ODIN_CHECK_CONTROLS=1 mise run verify:hand5` once, then
    `verify:file-window`, `test:mac`, `test:rich-editor`, `test:workspace-host`,
    `verify:code-ime`, `verify:composer`, `verify:gekko-text-input`,
    `test:terminal-native`, `verify:packages`, `verify:safety`, `verify:check-modes` and `verify:hand4`.
    Also run the `check.py` of the shared safety skill with `--base`. Record exit
    status and log path of each. The complete `mise run test` belongs to the merge.
16. In the report state that point 1 waits for Gekko and list section 13.

## 12. Part B: Vim and Hop command characters

### The Gekko patch

`gekko-ascii-key.patch` in the notes folder, against the pin above. It adds
`ime/ascii_key.odin`, its tests, a section in `ime/design.md`, and three controls
in `tests/command_keys/check.py`.

```odin
ascii_key :: proc(event: rawptr) -> (key: rune, ok: bool)
```

| Contract | |
|---|---|
| Result | the character of the key code in the layout macOS uses for ASCII input, with the event's Shift, in its case |
| Ignored | Command, Control, Option, Caps Lock. It never uses the Command layer |
| Dead key | gives its own character, for example `^` |
| No value | nil, not a key event, no such layout, control and function characters: `0, false` |
| Ownership | borrows the event for the call, releases the input source, allocates nothing in Odin, main thread |

The four tests of `ascii_key` call input source functions and AppKit, which need the
main thread. They are inside `when #config(ODIN_TEST_INLINE, false)`:
`tests/command_keys/check.py` builds with that flag and runs them on the main thread,
and `test:ime`, which uses a worker thread, leaves them out. An earlier version of the
patch had no gate. It passed on the worker thread in four of four runs, so no crash was
seen, but it broke the contract above.

Checked in a scratch clone (`gekko-ascii-key.log`), all with exit 0:

- `tests/command_keys/check.py` with controls: the four tests, and all 7 controls detected
- the two commands of `test:ime`, tests with `-o:none`: 37 tests and the replay
- `check_key_reads.py`, the package rule of `ime`, and Gekko's safety check against the pin

**Not run:** Gekko's full `verify:packages` and `verify:safety` tasks and the optimized
modes. No test can tell the ASCII layout from the current layout without switching the
input source, so that needs a check by hand.

### Emaki routing

**Which text is ASCII.** Command keys, counts, pending prefixes, the `:` prompt
and Hop labels use the ASCII character. The text of `/` and `?`, and the target
character of Hop, stay the typed character, because they are text to find in the
document and a Japanese user searches for kana. `f`, `t` and `r` do not exist in
this Vim. If they are added, their argument is document text too. Vim makes the
same split: `langmap` changes Normal mode commands and not the text typed as an
argument. Insert mode does not change.

1. `odin/key_rules/keys_darwin.odin`:
   ```odin
   // The text of a key that is a command without Command held, such as Vim's. `plain` is
   // what the event typed. The result borrows plain or buf.
   command_text :: proc(event: rawptr, plain: string, buf: ^[4]u8) -> string
   ```
   Return `plain` when it is one ASCII character: screen sharing, input tools and
   programs made for another keyboard send a character with a key that gives another
   one here. Return it too when Option is held, when `ime.ascii_key` has no value, or when
   `plain` is one rune equal to the ASCII one after `unicode.to_lower`. Otherwise
   encode the ASCII rune into `buf`. The Option rule keeps `{` and `[` of a German
   keyboard. The case rule keeps Caps Lock.
2. `odin/vim_policy`: `wants_typed_text :: proc(s: vim.Snapshot) -> bool`, true only for
   `s.has_prompt && s.prompt_kind != .Ex`. Hop wants typed text only in
   `Await_Query`.
3. The strip passes a borrowed native event with its printable text. The
   focused Code, Stream or Document pane resolves the character after the
   strip and its child have offered the physical key to their shortcut
   handlers. Direct committed text carries no event. Both the native strip
   callback and the shared view’s key-down path use this routing. Only pane
   adapters call the Gekko translation. The strip borrows the event for the
   synchronous callback. The tests share a fixture under `odin/key_rules/test_event`.
4. HandCode, the native reader, Composer and the terminal resolve their
   characters in their native adapters. An owned Composer Hop label bypasses
   AppKit interpretation just like a history Vim command. Existing Command
   and Control mappings and insert-mode ownership are preserved. The reader’s
   read-only Vim subset has motions and Hop labels and no Vim search prompt.
5. `verify:hand5` exercises the native routes using Gekko’s chosen-key events
   with kana payloads. It covers Code, Stream, the workspace and native
   reader, HandCode, the terminal and Composer. The cases cover movements,
   counts, undo, deletion, operator-pending and Visual mode, Insert entry,
   typed search text, the Ex prompt and Hop queries and labels where those
   features exist. The two new controls force plain commands or translate
   search text as a command. Part B changes native decoding at an existing
   ownership boundary. The state-machine transitions and proof contracts
   are unchanged.

## 13. Gekko gaps

1. `ime.ascii_key` is available in the pinned Gekko. The original patch remains in the slice notes.
2. Emaki and Bukko both need `command_text` and the split between command and
   document text. Bukko was not read for this design. When both have it, the
   helper belongs next to `ascii_key` in Gekko.
3. "Commit the mark and put the caret behind it" now exists four times in Emaki:
   `finish_mark_at_end` (mac), `code_ime.control`, `bridge_control` (Rich) and
   `embedded_control` (Composer). Gekko's session knows the mark's end and could
   offer `unmark_at_end`.
4. The switch from a selector to Newline, Tab or other while marked is repeated in
   Code, Stream, Composer and Rich. It could move to `odin/key_rules` first.

## 14. Left open

- **By hand, point 1:** use actual Kana Typing in the workspace Code and
  Stream panes, HandCode, the document reader, Composer and the terminal.
  Check motions, counts, Visual mode, the pending operator, Hop labels and
  kana search or query input where available. Check that Insert still
  composes and commits once. Repeat with Dvorak – QWERTY Command as the ASCII
  layout to verify that modal commands and Command chords use their respective
  layers. The synthetic tests exercise routing without switching macOS input
  sources.
- **By hand, HandFile:** marked Command-Q, Decline, then type one more kana. The
  word must not appear twice. This is the only check of `discardMarkedText`.
- **By hand, HandFile:** marked Command-A by key and by menu keeps the underline.
- Apple's own Command-S and the two answers of Apple's view to Select All were not
  settled. The rules in section 2 do not depend on them.
- Quit while marked in HandDiagram and HandDraw stays unchecked, as in the hand run.
