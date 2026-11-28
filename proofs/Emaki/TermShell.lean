/-
  Emaki/TermShell.lean: Formal specification of Terminal Emulator Mode with:
  - Shell-line-only editable input (`[promptStart, doc.length]`)
  - Immutable terminal scrollback / output region (`[0, promptStart)`)
  - Unrestricted Vim & Hop read-only navigation across scrollback and screen
  - Automatic cursor snap into the editable shell line when returning to input.
-/

import Emaki.Doc
import Emaki.Vim

namespace Emaki.TermShell

open Emaki.Doc
open Emaki.Vim

/-- State of the shell-line-guarded terminal editor. -/
structure TermShellState where
  doc         : List Char
  promptStart : Nat
  cursor      : Nat
  vimMode     : VimMode
  deriving Repr, DecidableEq

def TermShellState.Wf (s : TermShellState) : Prop :=
  s.promptStart ≤ s.doc.length ∧ s.cursor ≤ s.doc.length

/-- Output prefix before the active shell input line. -/
def TermShellState.outputPrefix (s : TermShellState) : List Char :=
  s.doc.take s.promptStart

/-- Editable shell input slice `[promptStart, doc.length)`. -/
def TermShellState.inputLine (s : TermShellState) : List Char :=
  s.doc.drop s.promptStart

/-- Check whether an edit is strictly confined to the editable shell input line,
    and does not inject raw newlines (multiline submit/paste is handled separately). -/
def isShellLineEdit (s : TermShellState) (e : Edit) : Bool :=
  s.vimMode == .insert &&
  s.promptStart ≤ e.fromPos &&
  e.fromPos ≤ e.toPos &&
  e.toPos ≤ s.doc.length &&
  !(e.insert.contains '\n')

/-- Apply a user edit ONLY if in Insert mode and strictly inside `[promptStart, doc.length]`. -/
def applyShellInput (s : TermShellState) (e : Edit) : TermShellState :=
  if isShellLineEdit s e then
    let doc' := applyEdit s.doc e
    let cur' := min (e.fromPos + e.insert.length) doc'.length
    { s with doc := doc', cursor := cur' }
  else
    s

/-- Shell input edits NEVER modify the terminal output / scrollback prefix `[0, promptStart)`! -/
theorem applyShellInput_preserves_output (s : TermShellState) (e : Edit) :
    (applyShellInput s e).outputPrefix = s.outputPrefix := by
  unfold applyShellInput TermShellState.outputPrefix
  split
  · next hok =>
    unfold isShellLineEdit at hok
    simp only [Bool.and_eq_true, decide_eq_true_eq] at hok
    rcases hok with ⟨⟨⟨⟨_, hge⟩, hft⟩, htl⟩, _⟩
    dsimp only [applyEdit]
    rw [List.take_append_of_le_length]
    · rw [List.take_append_of_le_length]
      · rw [List.take_take, Nat.min_eq_left hge]
      · simp [List.length_take]; omega
    · simp [List.length_append, List.length_take]; omega
  · rfl

/-- Shell input edits preserve well-formedness (`promptStart ≤ doc'.length ∧ cursor' ≤ doc'.length`). -/
theorem applyShellInput_wf (s : TermShellState) (e : Edit) (hwf : s.Wf) :
    (applyShellInput s e).Wf := by
  unfold applyShellInput
  split
  · next hok =>
    unfold isShellLineEdit at hok
    simp only [Bool.and_eq_true, decide_eq_true_eq] at hok
    rcases hok with ⟨⟨⟨⟨_, hp⟩, hft⟩, htl⟩, _⟩
    have hlen := applyEdit_length s.doc e ⟨hft, htl⟩
    unfold TermShellState.Wf
    dsimp only
    constructor
    · omega
    · exact Nat.min_le_right _ _
  · exact hwf

/-- Vim motion / Hop jump anywhere in scrollback or screen (read-only navigation).
    If the target lies in the immutable output region (`< promptStart`), switches to `.normal`
    mode so `InsertCursorWf` is preserved across all transitions. -/
def navigateTo (s : TermShellState) (target : Nat) : TermShellState :=
  let cur' := min target s.doc.length
  let mode' := if cur' < s.promptStart && s.vimMode == .insert then .normal else s.vimMode
  { s with cursor := cur', vimMode := mode' }

theorem navigateTo_preserves_doc (s : TermShellState) (target : Nat) :
    (navigateTo s target).doc = s.doc ∧
    (navigateTo s target).promptStart = s.promptStart := by
  simp [navigateTo]

theorem navigateTo_wf (s : TermShellState) (target : Nat) (hwf : s.Wf) :
    (navigateTo s target).Wf := by
  exact ⟨hwf.1, Nat.min_le_right _ _⟩

/-- Entering Insert mode in terminal snaps the cursor into the editable shell line `[promptStart, doc.length]`. -/
def enterShellInsert (s : TermShellState) : TermShellState :=
  { s with
    vimMode := .insert
    cursor  := max s.promptStart (min s.cursor s.doc.length) }

theorem enterShellInsert_in_shell_line (s : TermShellState) (hwf : s.Wf) :
    s.promptStart ≤ (enterShellInsert s).cursor ∧
    (enterShellInsert s).cursor ≤ s.doc.length ∧
    (enterShellInsert s).vimMode = .insert := by
  rcases hwf with ⟨hp, _⟩
  simp only [enterShellInsert]
  refine ⟨?_, ?_, trivial⟩ <;> omega

/-- Strengthened invariant: whenever in Insert mode, the cursor lies inside `[promptStart, doc.length]`. -/
def TermShellState.InsertCursorWf (s : TermShellState) : Prop :=
  s.Wf ∧ (s.vimMode = .insert → s.promptStart ≤ s.cursor)

theorem applyShellInput_preserves_insert_wf (s : TermShellState) (e : Edit)
    (hwf : s.InsertCursorWf) :
    (applyShellInput s e).InsertCursorWf := by
  refine ⟨applyShellInput_wf s e hwf.1, ?_⟩
  unfold applyShellInput
  split
  · next hok =>
    unfold isShellLineEdit at hok
    simp only [Bool.and_eq_true, decide_eq_true_eq] at hok
    rcases hok with ⟨⟨⟨⟨_, hp⟩, hft⟩, htl⟩, _⟩
    have hlen := applyEdit_length s.doc e ⟨hft, htl⟩
    intro _
    dsimp only
    omega
  · exact hwf.2

theorem navigateTo_preserves_insert_wf (s : TermShellState) (target : Nat)
    (hwf : s.InsertCursorWf) :
    (navigateTo s target).InsertCursorWf := by
  refine ⟨navigateTo_wf s target hwf.1, ?_⟩
  unfold navigateTo
  dsimp only
  split
  · next h => intro hne; cases hne
  · next h =>
    intro hins
    simp [hins] at h
    omega

/-- Unified user action dispatcher for Shell-Line Terminal Mode. -/
inductive TermUserAction where
  | shellEdit  (e : Edit)
  | navigate   (target : Nat)
  | enterInsert
  | escape
  deriving Repr, DecidableEq

def stepUserAction (s : TermShellState) : TermUserAction → TermShellState
  | .shellEdit e => applyShellInput s e
  | .navigate t  => navigateTo s t
  | .enterInsert => enterShellInsert s
  | .escape      => { s with vimMode := .normal }

/-- Every user action preserves both the immutable output prefix AND `InsertCursorWf`. -/
theorem stepUserAction_safe (s : TermShellState) (a : TermUserAction) (hwf : s.InsertCursorWf) :
    (stepUserAction s a).outputPrefix = s.outputPrefix ∧
    (stepUserAction s a).InsertCursorWf := by
  cases a with
  | shellEdit e =>
    exact ⟨applyShellInput_preserves_output s e, applyShellInput_preserves_insert_wf s e hwf⟩
  | navigate t =>
    refine ⟨?_, navigateTo_preserves_insert_wf s t hwf⟩
    simp [stepUserAction, TermShellState.outputPrefix, navigateTo]
  | enterInsert =>
    have h := enterShellInsert_in_shell_line s hwf.1
    refine ⟨by simp [stepUserAction, TermShellState.outputPrefix, enterShellInsert], ?_⟩
    exact ⟨⟨hwf.1.1, h.2.1⟩, fun _ => h.1⟩
  | escape =>
    refine ⟨by simp [stepUserAction, TermShellState.outputPrefix], ?_⟩
    exact ⟨hwf.1, fun hne => by cases hne⟩

/-- Asynchronous terminal output arriving while the user is editing the shell input line
    is inserted immediately before `promptStart`, shifting `promptStart` and `cursor` without
    losing the user's in-progress `inputLine`. -/
def insertAsyncOutput (s : TermShellState) (output : List Char) : TermShellState :=
  let doc' := s.doc.take s.promptStart ++ output ++ s.doc.drop s.promptStart
  let shift := output.length
  { s with
    doc := doc'
    promptStart := s.promptStart + shift
    cursor := if s.cursor ≥ s.promptStart then s.cursor + shift else s.cursor }

theorem insertAsyncOutput_preserves_inputLine (s : TermShellState) (output : List Char)
    (hwf : s.Wf) :
    (insertAsyncOutput s output).inputLine = s.inputLine := by
  rcases hwf with ⟨hp, _⟩
  unfold insertAsyncOutput TermShellState.inputLine
  dsimp only
  have hlen : (s.doc.take s.promptStart ++ output).length = s.promptStart + output.length := by
    simp [List.length_append, List.length_take, Nat.min_eq_left hp]
  rw [List.drop_append_of_le_length (by omega)]
  simp [hlen]

theorem insertAsyncOutput_wf (s : TermShellState) (output : List Char)
    (hwf : s.InsertCursorWf) :
    (insertAsyncOutput s output).InsertCursorWf := by
  rcases hwf with ⟨⟨hp, hc⟩, hins⟩
  unfold insertAsyncOutput TermShellState.InsertCursorWf TermShellState.Wf
  dsimp only
  have hlen : (s.doc.take s.promptStart ++ output ++ s.doc.drop s.promptStart).length =
      s.doc.length + output.length := by
    simp [List.length_append, List.length_take, List.length_drop]
    omega
  refine ⟨⟨by omega, ?_⟩, ?_⟩
  · split <;> omega
  · intro hm
    have hge := hins hm
    simp [hge]

/-- Submitting the shell command appends `\n` + command output + new prompt and advances `promptStart`. -/
def appendOutputAndPrompt (s : TermShellState) (output prompt : List Char) : TermShellState :=
  let doc' := s.doc ++ ['\n'] ++ output ++ prompt
  { doc := doc'
  , promptStart := doc'.length
  , cursor := doc'.length
  , vimMode := .insert }

theorem appendOutputAndPrompt_wf (s : TermShellState) (output prompt : List Char) :
    (appendOutputAndPrompt s output prompt).InsertCursorWf := by
  unfold appendOutputAndPrompt TermShellState.InsertCursorWf TermShellState.Wf
  simp

end Emaki.TermShell
