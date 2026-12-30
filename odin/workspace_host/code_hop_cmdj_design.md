# Command-J Routing Design (`strip_window.host_key` -> Code Pane Word Hop)

## 1. Problem Statement

`crates/emaki-gpui/src/kit/code_editor.rs` starts a word Hop session on `Command-J` in `CodeEditorPart::key_down` and calls `cx.stop_propagation()`, preventing the ancestor `CarouselStrip` binding (`cmd-j` -> `FocusPaneDown`) from firing when a Code editor has focus.

In the Odin port:
- `odin/strip_controller/types.odin` maps exact `Command-J` (`Chord{key = .J, mods = {platform = true}}`) to `Command_Action.Focus_Pane_Down`.
- `odin/strip_window/routing.odin` (`host_key`) currently calls `ctl.key(&h.ctl, ch, h.active)` unconditionally before offering the key to the focused child pane.
- Because `ctl.key` consumes `Command-J`, `Command-J` never reaches `pane_event` -> `code_key` -> `code_hop_key` through `sw.host_key` (nor through native `performKeyEquivalent:` / `client_shortcut`, which delegates to `sw.host_key`).
- As recorded in `ODIN-PARITY.md` line 123 and `odin/workspace_host/code_input_review.md`, `odin/workspace_host/code_hop_test.odin` had to invoke `code_key(b, HOP_CHORD)` directly rather than routing through `sw.host_key`.

## 2. Package Boundaries & Ownership

Following `.agents/skills/odin-package-design/SKILL.md`:

| Package | Responsibility | Changes Required |
| --- | --- | --- |
| `odin/strip_controller` | Pure headless carousel controller (`Pane_Kind`, `chord_action`, `key`, `snapshot`). | **None.** `chord_action` keeps all 13 default chords, including `Command-J` -> `.Focus_Pane_Down`. |
| `odin/strip_window` | Reusable carousel host (`Host`, `Pane_Rec`, `host_key`). Already imports `../strip_controller` and receives `reg.kind: ctl.Pane_Kind` in `host_add_pane`. | Store `kind: carousel.Pane_Kind` in `Pane_Rec` (`host.odin`); add narrow `Command-J` precedence gate in `host_key` (`routing.odin`). No new imports, no new allocations, no `Host_Config`/`Registration`/`Pane_Ops` signature changes. |
| `odin/code_editor` | Shared portable editor dispatch and Hop session (`hop_key`, `hop_start`, `hop_text`). Must remain free of `strip_window`, `workspace_host`, and `vendor/gekko/window`. | **None.** `hop_key` already handles exact `Command-J` and active-session ownership. |
| `odin/workspace_host` | Workspace assembly, pane callbacks (`events.odin`, `code_hop.odin`), native `performKeyEquivalent:` (`text_selectors.odin`), and `workspace_key` (`native.odin`). | **No production code changes required** (native `client_shortcut` and `workspace_key` already suppress Command chords during IME composition and route through `sw.host_key`). Add `host_key` integration tests in `code_hop_test.odin` and update `code_input_review.md` if desired. |
| `tests/code_editor/check.py` | Counted host test runner for `verify:code-editor`. | Add the new `code_hop_test.odin` test names to `HOST_TESTS`. |
| `ODIN-PARITY.md` | Parity inventory (line 123). | Update line 123 truthfully with verified `Command-J` `host_key` routing and `verify:code-editor` results. Keep row open (`- [ ]`) for remaining unverified items; link only git-tracked files so `scripts/check_odin_parity.py` passes. |

No Lean proofs (`odin/code_input/proofs/Keymap.lean`, `odin/workspace_host/proofs/CodeIme.lean`, `odin/hop/proofs/Verified.lean`, `odin/strip_window/proofs/Window.lean`) or Quint models (`odin/code_editor/code_editor.qnt`, `odin/strip_window/window.qnt`, `odin/workspace_host/code_ime.qnt`) model strip-vs-pane `Command-J` arbitration, so no proof or model files need changes.

## 3. Precedence Invariants

Let `ch = ctl.Chord{key = strip_shortcut(k), mods = ctl_mods(k.mods)}` inside `sw.host_key(h, k, now)`.

Define `code_claims_cmd_j(h, ch)` as true if and only if **all** of the following hold:
1. **Exact chord match**: `action, is_chord := ctl.chord_action(ch)` succeeds with `action == .Focus_Pane_Down` (i.e., `ch.key == .J` and `ch.mods == {platform = true}`, respecting layout `k.shortcut` and hardware keycode 38 fallback via `strip_shortcut(k)`).
2. **Active window & focused child**: `h.active && h.fchild_has`.
3. **Normal strip mode**: `snap, snap_ok := ctl.snapshot(&h.ctl)` succeeds and `snap.mode.kind == .Normal`. (In `.Overview` mode, strip navigation retains `Command-J`.)
4. **Mounted live `.Code_Editor` pane**: `ri := find_rec(h, h.fchild)` is `>= 0`, `h.recs[ri].has_tier && h.recs[ri].tier != .Offscreen`, `h.recs[ri].kind == .Code_Editor`, and `h.recs[ri].ops.event != nil`.

### Routing Invariants

- **I1 (Code pane claims `Command-J` in Normal mode):** When `code_claims_cmd_j(h, ch)` is true, `host_key` delivers `Key_Event{key = ch.key, code = k.code, mods = k.mods, is_repeat = k.is_repeat, shortcut = k.shortcut}` to `&h.recs[ri]` via `child_event` and returns `kr.handled` immediately. `ctl.key` is **not** called, and `Text_Event` is **not** sent.
- **I2 (No fallback to `Focus_Pane_Down` on repeated `Command-J`):** While a Hop session is already active in a focused Code pane, `ce.hop_key` returns `{owned = true, handled = false}` for a repeated `Command-J` (so `code_key` returns `{handled = false}`). Because I1 returns `kr.handled` without falling back to `ctl.key`, a repeated `Command-J` leaves the Hop session live, leaves focus on the Code pane (even when another pane is stacked below it), and makes no document edit.
- **I3 (Panes without Hop preserve `Focus_Pane_Down`):** A focused, mounted `.Document_View` pane claims `Command-J` under the same conditions as a Code pane. So does a pane registered with `claims_cmd_j`: the Stream pane is, for Hop in its history. When the effectively focused pane was not registered with `claims_cmd_j` and has any other `Pane_Kind` (`.Rich_Editor`, `.Draw_Canvas`, `.Diagram_Canvas`, `.Pdf_Reader`, `.Pdf_Catalog`, `.Page_Images`, `.Custom`), `code_claims_cmd_j` is false and `host_key` executes `ctl.key(&h.ctl, ch, h.active)` first as before, moving focus down within a vertical stack.
- **I4 (All other strip chords unchanged):** `Cmd-K` (`Focus_Pane_Up`), `Cmd-H`/`Cmd-Left`, `Cmd-L`/`Cmd-Right`, `Shift-Cmd-H/L`, `Cmd-R`, `Cmd-F`, `Cmd-,`, `Cmd-.`, and `Cmd-O` all have `action != .Focus_Pane_Down` and continue to route to `ctl.key` first even when a Code pane is focused. Moving focus away from a Code pane (e.g., via `Cmd-K` or `Cmd-L`) blurs the Code pane and cancels any live Hop session via existing `pane_focus`.
- **I5 (Single delivery & host lifecycle preserved):** `host_key` still gates entry with `host_accepting(h) && host_enter(h)`, defers `host_leave(h, now)`, increments `h.cnt.inputs` once, and invokes `child_event` at most once per `Key_Event`. No `Text_Event` is emitted for any `.Command` chord.
- **I6 (IME composition suppression preserved):** On native paths (`client_shortcut` in `text_selectors.odin` and `workspace_key` in `native.odin`), `composing(ws)` suppresses Command shortcuts before `host_key`. On direct headless `host_key`, `pane_event` calls `code_rollback(b)` before `code_key(b, ev)`.

## 4. Concrete Public & Internal API Changes

### `odin/strip_window/host.odin`
Add `kind: carousel.Pane_Kind` to `Pane_Rec`:
```odin
Pane_Rec :: struct {
	used:       bool,
	dying:      bool, // detached: waiting for in-flight references to retire before destroy
	id:         Pane_Id,
	kind:       carousel.Pane_Kind,
	user:       rawptr,
	ops:        Pane_Ops,
	...
}
```
In `host_add_pane`, initialize `kind = reg.kind`:
```odin
	h.recs[h.nrecs] = Pane_Rec {
		used = true,
		id   = res.id,
		kind = reg.kind,
		user = reg.user,
		ops  = reg.ops,
	}
```

### `odin/strip_window/routing.odin`
Add private helper `code_claims_cmd_j` and branch before `ctl.key` in `host_key`:
```odin
// Command-J is Focus_Pane_Down on the strip, except when a mounted Code_Editor
// pane has effective focus in Normal mode, where it starts word Hop instead.
@(private)
code_claims_cmd_j :: proc(h: ^Host, ch: ctl.Chord) -> (ri: int, ok: bool) {
	action, is_chord := ctl.chord_action(ch)
	if !is_chord || action != .Focus_Pane_Down {
		return -1, false
	}
	if !h.active || !h.fchild_has {
		return -1, false
	}
	snap, snap_ok := ctl.snapshot(&h.ctl)
	if !snap_ok || snap.mode.kind != .Normal {
		return -1, false
	}
	i := find_rec(h, h.fchild)
	if i < 0 || !h.recs[i].has_tier || h.recs[i].tier == .Offscreen {
		return -1, false
	}
	if h.recs[i].kind != .Code_Editor || h.recs[i].ops.event == nil {
		return -1, false
	}
	return i, true
}
```
In `host_key`:
```odin
	ch := ctl.Chord {
		key  = strip_shortcut(k),
		mods = ctl_mods(k.mods),
	}
	if ri, claimed := code_claims_cmd_j(h, ch); claimed {
		kr := child_event(h, &h.recs[ri], Key_Event{key = ch.key, code = k.code, mods = k.mods, is_repeat = k.is_repeat, shortcut = k.shortcut})
		return kr.handled
	}
	res := ctl.key(&h.ctl, ch, h.active)
```

## 5. Edge Cases & Negative Controls

1. **Stacked column `[Code, Document]` (Code focused):**
   - `Command-J` through `host_key` starts Hop in Code; focus remains on Code (does NOT move to Document).
   - Repeated `Command-J` through `host_key` while Hop is active returns `false`, keeps Hop active, and keeps focus on Code (does NOT fall through to `Focus_Pane_Down`).
   - Label key (`"s"` / `"a"`) through `host_key` jumps caret to the expected byte offset and ends Hop without changing text or revision.
   - `Escape` through `host_key` cancels Hop without moving caret or editing text.
   - `Command-K` (`Focus_Pane_Up`) or `Command-L` (`Focus_Right`) still executes on the strip and blurs Code (cancelling any active Hop session).
2. **Stacked column `[Draw, Code]` (Draw focused) — negative control for panes without Hop:**
   - `Command-J` through `host_key` returns `true`, executes strip `Focus_Pane_Down`, and moves effective focus from Draw to Code.
   - Hop is NOT started on Code by that `Command-J`.
   - Subsequent `Command-K` moves focus back up to Draw.
3. **Overview mode (`Cmd-O`) with Code logically focused:**
   - `Command-J` through `host_key` does NOT start Hop; strip `Focus_Pane_Down` runs and moves focus down in the stack.
4. **Inactive window (`host_focus(h, false, now)`) with Code logically focused:**
   - `Command-J` through `host_key` returns `false`; neither Hop nor strip `Focus_Pane_Down` runs.
5. **Offscreen Code pane (`tier == .Offscreen`):**
   - `code_claims_cmd_j` returns false; input is not delivered to the offscreen Code pane.
6. **Extra modifiers (`Cmd+Shift+J`, `Cmd+Option+J`, `Cmd+Ctrl+J`, `Cmd+Shift+Option+Ctrl+J`) through `host_key`:**
   - `ctl.chord_action` is false -> reaches Code pane -> `code_hop_key` rejects extra modifiers -> `host_key` returns `false`, Hop does not start, focus does not change.
7. **Keyboard layout remapping through `host_key`:**
   - Hardware fallback (`code = 38, shortcut = 0, mods = {.Command}`): `strip_shortcut` maps code 38 -> `.J`, `code_hop_key` maps `rune_for_code(38)` -> `'j'`, starts Hop.
   - Layout-remapped `'j'` on another keycode (`code = 8, shortcut = 'j', mods = {.Command}`): `strip_shortcut` maps `'j'` -> `.J`, `code_hop_key` uses `ev.shortcut` (`'j'`), starts Hop.
   - Layout-remapped non-`'j'` on keycode 38 (`code = 38, shortcut = 'c', mods = {.Command}`): `strip_shortcut` returns `.Other`, does NOT start Hop and does NOT trigger `Focus_Pane_Down` (routes as `Cmd-C`).
8. **Trivial targets (1 target / 0 targets) through `host_key`:**
   - 1 target: `Command-J` through `host_key` returns `true`, jumps immediately, leaves Hop inactive, and keeps focus on Code.
   - 0 targets: `Command-J` through `host_key` returns `true`, cancels immediately, leaves selection/revision unchanged, and keeps focus on Code.
9. **Memory safety:**
   - Zero new heap allocations in `strip_window` or `workspace_host`. All new tests must pass with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in both `-o:none` and `-o:speed`.

## 6. Test Plan

### A. `odin/workspace_host/code_hop_test.odin`
1. Update the file header comment and existing Hop tests (`code_hop_select_cancel_and_repeat`, `code_hop_stale_invalid_and_trivial`, `code_hop_precedes_vim`, `code_command_enter_submits`, `code_hop_cancelled_by_blur_and_offscreen`, `code_hop_stale_badges_are_cancelled`) to start Hop through `sw.host_key(h, HOP_KEY_IN, now)` (using `HOP_KEY_IN :: sw.Key_In{code = 38, shortcut = 'j', mods = {.Command}}`) so every end-to-end Hop test exercises real `host_key` delivery.
2. Add `code_hop_cmd_j_through_host_key`:
   - Build a 2-pane workspace with `[.Code, .Document]` stacked into a single column via `sw.host_command(h, strip.cmd_consume_right_into_focused(), now)` (after focusing `.Code` and publishing layout so both panes are mounted).
   - Seed `.Code` with `"ab cd ef"` and caret at `{0, 0}`.
   - Send `Command-J` via `sw.host_key` -> assert `true`, `code_hop_active(code)`, focus still on `.Code` (`observe(&ws).focus == ws.dec_keys[0]`).
   - Send repeated `Command-J` via `sw.host_key` -> assert `false`, `code_hop_active(code)`, focus still on `.Code`.
   - Send `{text = "s"}` via `sw.host_key` -> assert `true`, `!code_hop_active(code)`, selection `{6, 6}`, text and revision unchanged.
   - Exercise hardware fallback (`shortcut = 0`), layout-remapped `'j'` (`code = 8, shortcut = 'j'`), non-`'j'` on code 38 (`code = 38, shortcut = 'c'`), extra modifiers (`Cmd+Shift/Option/Control+J`), inactive window (`host_focus(h, false, ...)`), and Overview mode (`Cmd-O` then `Cmd-J` moves focus down without starting Hop).
3. Add `non_code_cmd_j_preserves_focus_pane_down`:
   - Build a 2-pane workspace with `[.Document, .Code]` stacked into a single column, `.Document` focused on top.
   - Send `Command-J` via `sw.host_key` -> assert `true`, focus moved down to `.Code` (`observe(&ws).focus == ws.dec_keys[1]`), and `!code_hop_active(code)`.
   - Send `Command-K` via `sw.host_key` -> assert `true`, focus moved back up to `.Document` (`observe(&ws).focus == ws.dec_keys[0]`).

### B. `odin/strip_window/host_test.odin`
Add `cmd_j_routes_to_code_editor_and_preserves_strip_elsewhere`:
- Register a `.Code_Editor` probe pane and a `.Custom` probe pane stacked in one column (`cmd_consume_right_into_focused`), mounted via `rig_draw`/`rig_finish`.
- With `.Code_Editor` focused in Normal mode: `host_key` with `Command-J` delivers `Key_Event` to the `.Code_Editor` probe (and does not move focus even when probe returns `handled = false`).
- With `.Overview` mode active: `Command-J` moves focus down to `.Custom` and does not deliver `Key_Event` to `.Code_Editor`.
- Back in Normal mode with `.Custom` on top: `Command-J` executes strip `Focus_Pane_Down` and moves focus to `.Code_Editor` without delivering `Key_Event` to `.Custom`.

### C. `tests/code_editor/check.py`
Add `"code_hop_cmd_j_through_host_key"` and `"non_code_cmd_j_preserves_focus_pane_down"` to `HOST_TESTS` so `verify:code-editor` runs and counts them in both `-o:none` and `-o:speed`.

### D. `ODIN-PARITY.md`
Update line 123 to remove the `Command-J` routing gap and `verify:code-editor` unverified note once all verification commands pass, keeping the row open (`- [ ]`) for the remaining listed gaps and using only git-tracked paths in markdown links.

## 7. Verification Commands

Run in the foreground with private `TMPDIR` (via `scripts/odin_paths.py`):
```sh
git diff --check HEAD
mise run --jobs 1 verify:code-editor
mise run --jobs 1 test:strip-window
mise exec -- odin test odin/workspace_host -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1
mise exec -- odin test odin/workspace_host -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1
python3 -B scripts/check_odin_parity.py
```
