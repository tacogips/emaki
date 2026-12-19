/-
  VimRoute.lean: the key-delivery decision of the opt-in Vim binding in the macOS editor.

  Scope. A mathematical model of `decide` in odin/mac/vim_route/route.odin over its ten
  independent Boolean facts, of the read-only allowlist `read_only_allows` over a finite
  classification of keys, of the Ex save eligibility of `classify_ex`, of the permission gate
  `text_permitted` in odin/mac/native.odin and of the damage rule `needs_damage`.
  Every theorem quantifies over all fact combinations by exhaustive case analysis, so the
  statements hold for each of the 1024 fact vectors (and for each finite classification).

  Not covered: how NSEvent fields become the facts and the key classes (decode_modal and the
  allowlist's string table, covered by Odin tests), native delivery, storage lifetimes, the
  engine itself and GPU output. The Odin implementation is related to this model by the
  exhaustive table test `test_decide_exhaustive_exclusivity` and by the Quint replay in
  odin/mac/vim_replay, which drives the same Odin procedures.

  No `sorry`, no `admit`, no new axiom.
-/

namespace Emaki.Mac.VimRoute

/-- Which single owner executes a key delivery. -/
inductive Route where
  | ignore
  | shortcut
  | gekko
  | engine
  deriving DecidableEq, Repr

/-- Mirror of `vim_route.decide`. Argument order follows the Odin `Facts` struct:
has_event, alive, nested, busy, vim, focused, command, escape, marked, allows_text. -/
def route (hasEvent alive nested busy vim focused command escape marked allowsText : Bool) : Route :=
  if hasEvent = false then Route.ignore
  else if vim = false then Route.gekko
  else if alive = false ∨ nested = true ∨ busy = true ∨ focused = false then Route.ignore
  else if command = true then Route.shortcut
  else if marked = true ∧ allowsText = true then Route.gekko
  else if escape = true then Route.engine
  else if allowsText = true then Route.gekko
  else Route.engine

/-- Number of owners that execute for a route: exactly one, or none for `ignore`. -/
def owners : Route → Nat
  | Route.ignore => 0
  | Route.shortcut => 1
  | Route.gekko => 1
  | Route.engine => 1

/-- One owner per delivery: at most one of shortcut, Gekko keyDown and engine executes. -/
theorem at_most_one_owner (a b c d e f g h i j : Bool) :
    owners (route a b c d e f g h i j) ≤ 1 := by
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> cases g <;>
    cases h <;> cases i <;> cases j <;> decide

/-- A nil event executes nothing. -/
theorem nil_event_inert (b c d e f g h i j : Bool) :
    route false b c d e f g h i j = Route.ignore := by
  simp [route]

/-- Disabled Vim never reaches the shortcut or engine owner: ordinary input is Gekko's. -/
theorem disabled_is_gekko (b c d f g h i j : Bool) :
    route true b c d false f g h i j = Route.gekko := by
  simp [route]

/-- Command beats everything for a live, focused, idle Vim editor. -/
theorem command_is_shortcut (h i j : Bool) :
    route true true false false true true true h i j = Route.shortcut := by
  simp [route]

/-- With Vim on, Command never reaches the engine and never Gekko. -/
theorem command_excluded_from_vim (a b c d f h i j : Bool) :
    route a b c d true f true h i j ≠ Route.engine ∧ route a b c d true f true h i j ≠ Route.gekko := by
  cases a <;> cases b <;> cases c <;> cases d <;> cases f <;> cases h <;> cases i <;> cases j <;>
    decide

/-- A live mark with permission defers every key, Escape included, to the input method. -/
theorem marked_escape_deferred (g' : Bool) :
    route true true false false true true false g' true true = Route.gekko := by
  cases g' <;> simp [route]

/-- An idle Escape (or Ctrl-[) of a live, focused Vim editor reaches the engine, in Insert
(text allowed) and in prompts or Normal alike. -/
theorem idle_escape_to_engine (allows : Bool) :
    route true true false false true true false true false allows = Route.engine := by
  cases allows <;> simp [route]

/-- Any key not owned by Command, the input method or the permitted text path is the
engine's: text is forbidden, so nothing falls back to AppKit. -/
theorem forbidden_text_is_engine (esc marked : Bool) :
    route true true false false true true false esc marked false = Route.engine := by
  cases esc <;> cases marked <;> simp [route]

/-- A reentrant, busy, detached or unfocused editor executes nothing. -/
theorem fatal_facts_ignore (c e' m a : Bool) :
    route true false false false true true c e' m a = Route.ignore ∧
    route true true true false true true c e' m a = Route.ignore ∧
    route true true false true true true c e' m a = Route.ignore ∧
    route true true false false true false c e' m a = Route.ignore := by
  cases c <;> cases e' <;> cases m <;> cases a <;> simp [route]

/-- Mirror of `text_permitted`: native text may change the document only when Vim is off, or
the window is active, the scene is focused, the session is alive and the controller allows
text input. -/
def textPermitted (vim active focused alive allows : Bool) : Bool :=
  !vim || (active && focused && alive && allows)

theorem text_callbacks_need_permission (active focused alive : Bool) :
    textPermitted true active focused alive false = false := by
  cases active <;> cases focused <;> cases alive <;> simp [textPermitted]

theorem disabled_text_always_permitted (active focused alive allows : Bool) :
    textPermitted false active focused alive allows = true := by
  simp [textPermitted]

/-! ## Read-only allowlist -/

inductive Mode where
  | normal | insert | replace | visual | visualLine | opPending
  deriving DecidableEq, Repr

/-- Last byte of the pending prefix: none, `g`, `y`, or anything else (a digit, d, c). -/
inductive Pend where
  | none | g | y | other
  deriving DecidableEq, Repr

/-- Key classes, as the Odin allowlist sees them. `edit` is every key that can change text:
x u p o O d c i a A I and every unreviewed key; `ctrl` is any Ctrl combination other than
Ctrl-[ (Ctrl-r is redo). -/
inductive Key where
  | escape | digit | motion | yank | visualToggle | promptOpen | search | edit | ctrl
  deriving DecidableEq, Repr

/-- Mirror of `read_only_allows`. -/
def roAllows (prompt : Bool) (mode : Mode) (pend : Pend) (k : Key) : Bool :=
  if k = Key.escape then true
  else if prompt = true then true
  else if k = Key.ctrl then false
  else match mode with
    | Mode.insert => false
    | Mode.replace => false
    | Mode.opPending => decide (pend = Pend.y)
    | _ =>
      if pend = Pend.g then true
      else match k with
        | Key.edit => false
        | _ => true

/-- A read-only document admits an editing key only inside a prompt, after a g prefix or as
the yank operator's argument. Everything else is denied before the reducer runs, so denial
needs no undo. -/
theorem read_only_denies_edits (prompt : Bool) (mode : Mode) (pend : Pend) :
    roAllows prompt mode pend Key.edit = true →
      prompt = true ∨ pend = Pend.g ∨ (mode = Mode.opPending ∧ pend = Pend.y) := by
  cases prompt <;> cases mode <;> cases pend <;> decide

/-- Redo (Ctrl-r) and every unknown Ctrl combination is denied outside a prompt. -/
theorem read_only_denies_ctrl (mode : Mode) (pend : Pend) :
    roAllows false mode pend Key.ctrl = false := by
  cases mode <;> cases pend <;> decide

/-- Escape is always allowed. -/
theorem read_only_allows_escape (prompt : Bool) (mode : Mode) (pend : Pend) :
    roAllows prompt mode pend Key.escape = true := by
  simp [roAllows]

/-- Insert and Replace admit nothing but Escape (and prompt text) in a read-only document. -/
theorem read_only_insert_closed (pend : Pend) (k : Key) :
    k ≠ Key.escape → roAllows false Mode.insert pend k = false := by
  cases pend <;> cases k <;> decide

theorem read_only_replace_closed (pend : Pend) (k : Key) :
    k ≠ Key.escape → roAllows false Mode.replace pend k = false := by
  cases pend <;> cases k <;> decide

/-! ## Ex save eligibility -/

inductive Ex where
  | none | save | readOnly | unsupported | format
  deriving DecidableEq, Repr

/-- Standalone default of `classify_ex` over `name` (empty, w/write, other) and "arguments empty". -/
def exAction (ro nameEmpty nameIsWrite argsEmpty : Bool) : Ex :=
  if nameEmpty = true then Ex.none
  else if nameIsWrite = true ∧ argsEmpty = true then (if ro = true then Ex.readOnly else Ex.save)
  else Ex.unsupported

/-- A save is only ever requested for an argument-free :w or :write of a writable document. -/
theorem save_needs_plain_write (ro nameEmpty nameIsWrite argsEmpty : Bool) :
    exAction ro nameEmpty nameIsWrite argsEmpty = Ex.save →
      ro = false ∧ nameIsWrite = true ∧ argsEmpty = true := by
  cases ro <;> cases nameEmpty <;> cases nameIsWrite <;> cases argsEmpty <;> decide

/-- Forced writes, path arguments, :q, :wq and :format are never silently saved or executed. -/
theorem unsupported_never_saves (ro nameEmpty argsEmpty : Bool) :
    exAction ro nameEmpty false argsEmpty ≠ Ex.save := by
  cases ro <;> cases nameEmpty <;> cases argsEmpty <;> decide

/-- Workspace enables the formatter explicitly. The name and trimmed
argument predicates are computed while the engine still owns the prompt. -/
def hostEx (allowFormat ro empty isWrite isFormat argsEmpty : Bool) : Ex :=
  if !empty && allowFormat && isFormat && argsEmpty then
    if ro then Ex.readOnly else Ex.format
  else exAction ro empty isWrite argsEmpty

theorem format_iff (enabled ro empty write fmt plain : Bool) :
    hostEx enabled ro empty write fmt plain = Ex.format ↔
    enabled = true ∧ ro = false ∧ empty = false ∧ fmt = true ∧ plain = true := by
  cases enabled <;> cases ro <;> cases empty <;> cases write <;> cases fmt <;> cases plain <;> decide

theorem disabled_host_unchanged (ro empty write fmt plain : Bool) :
    hostEx false ro empty write fmt plain = exAction ro empty write plain := by
  cases empty <;> rfl

/-! ## Damage independent of the revision -/

/-- Mirror of `needs_damage`: a presentation change at an unchanged revision still redraws.
The host deliberately over-damages: vim_key_down requests damage after every non-swallowed
engine delivery, which is a superset of this predicate (never fewer redraws). -/
def needsDamage (revChanged selChanged modeChanged shapeChanged statusChanged : Bool) : Bool :=
  revChanged || selChanged || modeChanged || shapeChanged || statusChanged

theorem shape_change_needs_damage (rev sel mode status : Bool) :
    needsDamage rev sel mode true status = true := by
  simp [needsDamage]

theorem shape_change_without_revision_change (sel mode status : Bool) :
    needsDamage false sel mode true status = true := by
  simp [needsDamage]

end Emaki.Mac.VimRoute
