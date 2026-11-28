/-
  Emaki/History.lean: Formal specification of bounded undo/redo history
  matching `src/core/undo-budget.ts` and `src/core/editor-core.ts`.
-/

import Emaki.Doc

namespace Emaki.History

open Emaki.Doc

/-- Default undo byte budget (32 MiB) from `src/core/undo-budget.ts`. -/
def defaultBudget : Nat := 32 * 1024 * 1024

/-- A single undoable transaction snapshot. -/
structure HistoryEntry where
  beforeDoc : List Char
  afterDoc  : List Char
  beforeSel : Selection
  afterSel  : Selection
  bytes     : Nat
  deriving Repr, DecidableEq

/-- Sum of retained bytes in a stack of history entries. -/
def stackBytes : List HistoryEntry → Nat
  | []      => 0
  | e :: es => e.bytes + stackBytes es

/-- Bounded undo/redo history.
    `done` stores entries oldest-last (head is most recent);
    `undone` stores entries most-recently-undone at head. -/
structure History where
  done    : List HistoryEntry
  undone  : List HistoryEntry
  budget  : Nat
  reduced : Bool
  deriving Repr, DecidableEq

def History.empty (budget : Nat := defaultBudget) : History :=
  { done := [], undone := [], budget := budget, reduced := false }

def History.totalBytes (h : History) : Nat :=
  stackBytes h.done + stackBytes h.undone

/-- Drop the oldest entry (last element of a non-empty list). -/
def dropOldest : List HistoryEntry → List HistoryEntry
  | []      => []
  | [_]     => []
  | x :: xs => x :: dropOldest xs

theorem dropOldest_length_lt {xs : List HistoryEntry} (h : xs ≠ []) :
    (dropOldest xs).length < xs.length := by
  match xs with
  | [] => contradiction
  | [_] => simp [dropOldest]
  | _ :: y :: ys =>
    have ih := dropOldest_length_lt (xs := y :: ys) (by simp)
    simp [dropOldest] at ih ⊢
    omega

theorem stackBytes_dropOldest_le (xs : List HistoryEntry) :
    stackBytes (dropOldest xs) ≤ stackBytes xs := by
  match xs with
  | [] => simp [dropOldest, stackBytes]
  | [_] => simp [dropOldest, stackBytes]
  | x :: y :: ys =>
    have ih := stackBytes_dropOldest_le (y :: ys)
    simp [dropOldest, stackBytes] at ih ⊢
    omega

/-- Trim oldest entries from `done` first, then `undone`, until `totalBytes ≤ budget`.
    Matches `trimUndoHistory` in `src/core/undo-budget.ts`. -/
def trimLoop (done undone : List HistoryEntry) (budget : Nat) (reduced : Bool) :
    List HistoryEntry × List HistoryEntry × Bool :=
  if stackBytes done + stackBytes undone ≤ budget then
    (done, undone, reduced)
  else
    match h1 : done with
    | head :: tail =>
      have : (dropOldest (head :: tail)).length < tail.length + 1 := by
        simpa using dropOldest_length_lt (xs := head :: tail) (by simp)
      trimLoop (dropOldest (head :: tail)) undone budget true
    | [] =>
      match h2 : undone with
      | head :: tail =>
        have : (dropOldest (head :: tail)).length < tail.length + 1 := by
          simpa using dropOldest_length_lt (xs := head :: tail) (by simp)
        trimLoop [] (dropOldest (head :: tail)) budget true
      | [] => ([], [], reduced)
termination_by done.length + undone.length

theorem trimLoop_le_budget (done undone : List HistoryEntry) (budget : Nat) (reduced : Bool) :
    let res := trimLoop done undone budget reduced
    stackBytes res.1 + stackBytes res.2.1 ≤ budget := by
  unfold trimLoop
  by_cases hle : stackBytes done + stackBytes undone ≤ budget
  · simp [hle]
  · simp only [hle, ↓reduceIte]
    cases done with
    | cons head tail =>
      have : (dropOldest (head :: tail)).length < tail.length + 1 := by
        simpa using dropOldest_length_lt (xs := head :: tail) (by simp)
      exact trimLoop_le_budget (dropOldest (head :: tail)) undone budget true
    | nil =>
      cases undone with
      | cons head tail =>
        have : (dropOldest (head :: tail)).length < tail.length + 1 := by
          simpa using dropOldest_length_lt (xs := head :: tail) (by simp)
        exact trimLoop_le_budget [] (dropOldest (head :: tail)) budget true
      | nil =>
        simp [stackBytes]
termination_by done.length + undone.length

def History.trim (h : History) : History :=
  let (d, u, r) := trimLoop h.done h.undone h.budget h.reduced
  { h with done := d, undone := u, reduced := r }

theorem History.trim_le_budget (h : History) : h.trim.totalBytes ≤ h.budget := by
  simpa [History.trim, History.totalBytes] using trimLoop_le_budget h.done h.undone h.budget h.reduced

/-- Push a new edit onto `done`, clearing `undone`, and enforce the byte budget. -/
def History.push (h : History) (e : HistoryEntry) : History :=
  ({ h with done := e :: h.done, undone := [] }).trim

theorem History.push_le_budget (h : History) (e : HistoryEntry) :
    (h.push e).totalBytes ≤ h.budget :=
  History.trim_le_budget _

/-- Pop the most recent entry from `done` and push it to `undone`. -/
def History.undo (h : History) : Option (HistoryEntry × History) :=
  match h.done with
  | []      => none
  | e :: ds => some (e, { h with done := ds, undone := e :: h.undone })

/-- Pop the most recently undone entry from `undone` and push it back to `done`. -/
def History.redo (h : History) : Option (HistoryEntry × History) :=
  match h.undone with
  | []      => none
  | e :: us => some (e, { h with done := e :: h.done, undone := us })

/-- Reset both undo and redo stacks (`EditorCore.resetHistory`). -/
def History.reset (h : History) : History :=
  { h with done := [], undone := [], reduced := false }

theorem History.reset_empty (h : History) :
    h.reset.done = [] ∧ h.reset.undone = [] ∧ h.reset.totalBytes = 0 ∧ h.reset.reduced = false := by
  simp [History.reset, History.totalBytes, stackBytes]

/-- If an entry fits within the remaining budget, pushing then undoing restores
    `beforeDoc`/`beforeSel` and redoing restores `afterDoc`/`afterSel`. -/
theorem History.undo_redo_roundtrip (h : History) (e : HistoryEntry)
    (hfit : e.bytes + stackBytes h.done ≤ h.budget) :
    ∃ h1 h2,
      (h.push e).undo = some (e, h1) ∧
      h1.redo = some (e, h2) ∧
      h2.done = e :: h.done ∧
      h2.undone = [] := by
  have htrim : trimLoop (e :: h.done) [] h.budget h.reduced = (e :: h.done, [], h.reduced) := by
    unfold trimLoop
    simp [stackBytes, hfit]
  refine ⟨{ h with done := h.done, undone := [e] }, { h with done := e :: h.done, undone := [] }, ?_, ?_, rfl, rfl⟩
  · simp [History.push, History.trim, htrim, History.undo]
  · simp [History.redo]

/-- Live editor state pairing document, selection, and bounded history. -/
structure EditorHistoryState where
  doc     : List Char
  sel     : Selection
  history : History
  deriving Repr, DecidableEq

def EditorHistoryState.applyEdit (st : EditorHistoryState) (e : Edit) (nextSel : Selection)
    (bytes : Nat) : EditorHistoryState :=
  let nextDoc := Emaki.Doc.applyEdit st.doc e
  let entry : HistoryEntry :=
    { beforeDoc := st.doc
    , afterDoc  := nextDoc
    , beforeSel := st.sel
    , afterSel  := nextSel
    , bytes     := bytes }
  { doc := nextDoc, sel := nextSel, history := st.history.push entry }

def EditorHistoryState.applyUndo (st : EditorHistoryState) : EditorHistoryState :=
  match st.history.undo with
  | none => st
  | some (e, h') => { doc := e.beforeDoc, sel := e.beforeSel, history := h' }

def EditorHistoryState.applyRedo (st : EditorHistoryState) : EditorHistoryState :=
  match st.history.redo with
  | none => st
  | some (e, h') => { doc := e.afterDoc, sel := e.afterSel, history := h' }

/-- Live-document undo/redo round-trip: applying an edit within budget, undoing, and redoing
    restores the exact live `doc` and `sel` at every step. -/
theorem EditorHistoryState.live_undo_redo_roundtrip (st : EditorHistoryState) (e : Edit)
    (nextSel : Selection) (bytes : Nat)
    (hfit : bytes + stackBytes st.history.done ≤ st.history.budget) :
    let st1 := st.applyEdit e nextSel bytes
    st1.applyUndo.doc = st.doc ∧
    st1.applyUndo.sel = st.sel ∧
    st1.applyUndo.applyRedo.doc = Emaki.Doc.applyEdit st.doc e ∧
    st1.applyUndo.applyRedo.sel = nextSel := by
  dsimp only [EditorHistoryState.applyEdit, EditorHistoryState.applyUndo, EditorHistoryState.applyRedo]
  have hrt := History.undo_redo_roundtrip st.history
    { beforeDoc := st.doc
    , afterDoc := Emaki.Doc.applyEdit st.doc e
    , beforeSel := st.sel
    , afterSel := nextSel
    , bytes := bytes } hfit
  rcases hrt with ⟨h1, h2, hu, hr, _, _⟩
  simp [hu, hr]

end Emaki.History
