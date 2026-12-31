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
  bytes     : Nat  -- Snapshot or edit charge supplied by the caller.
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

/-! ## The cached total of `history.odin`

`History.totalBytes` is recomputed from the stacks. The implementation instead keeps one
saturating counter, subtracts the redo charges, adds the new charge and evicts while the
counter exceeds the budget. `Cached` models that counter. -/

/-- `max(uint)`, where the counter saturates. -/
def maxTotal : Nat := 2 ^ 64 - 1

structure Cached where
  hist  : History
  total : Nat
  deriving Repr, DecidableEq

/-- Evict from the oldest end (the list is oldest first) while the counter exceeds the budget. -/
def dropFront (budget : Nat) : List HistoryEntry → Nat → Bool → List HistoryEntry × Nat × Bool
  | [], total, reduced => ([], total, reduced)
  | e :: es, total, reduced =>
    if total ≤ budget then (e :: es, total, reduced)
    else dropFront budget es (total - e.bytes) true

/-- `history_trim`: the oldest done entries first, then the oldest undone ones. -/
def cachedTrim (done undone : List HistoryEntry) (total budget : Nat) (reduced : Bool) : Cached :=
  let d := dropFront budget done.reverse total reduced
  let u := dropFront budget undone.reverse d.2.1 d.2.2
  { hist := { done := d.1.reverse, undone := u.1.reverse, budget := budget, reduced := u.2.2 }
    total := u.2.1 }

/-- `history_push`: remove the redo charges, add the new one with saturation, then trim. -/
def Cached.push (c : Cached) (e : HistoryEntry) : Cached :=
  cachedTrim (e :: c.hist.done) [] (min (c.total - stackBytes c.hist.undone + e.bytes) maxTotal)
    c.hist.budget c.hist.reduced

theorem stackBytes_append (xs ys : List HistoryEntry) :
    stackBytes (xs ++ ys) = stackBytes xs + stackBytes ys := by
  induction xs with
  | nil => simp [stackBytes]
  | cons x xs ih => simp [stackBytes, ih]; omega

theorem stackBytes_reverse (xs : List HistoryEntry) : stackBytes xs.reverse = stackBytes xs := by
  induction xs with
  | nil => rfl
  | cons x xs ih => simp [stackBytes_append, stackBytes, ih]; omega

theorem dropOldest_append_one (xs : List HistoryEntry) (e : HistoryEntry) :
    dropOldest (xs ++ [e]) = xs := by
  induction xs with
  | nil => rfl
  | cons x xs ih =>
    cases xs with
    | nil => rfl
    | cons y ys =>
      show x :: dropOldest ((y :: ys) ++ [e]) = x :: y :: ys
      rw [ih]

/-- One eviction step of the recomputing loop, stated on the oldest-first view. -/
theorem trimLoop_done_step (es undone : List HistoryEntry) (e : HistoryEntry) (budget : Nat)
    (reduced : Bool) (over : ¬ stackBytes (es.reverse ++ [e]) + stackBytes undone ≤ budget) :
    trimLoop (es.reverse ++ [e]) undone budget reduced = trimLoop es.reverse undone budget true := by
  have shrunk := dropOldest_append_one es.reverse e
  cases shape : es.reverse ++ [e] with
  | nil => simp at shape
  | cons head tail =>
    rw [shape] at over shrunk
    conv => lhs; rw [trimLoop.eq_def]
    simp only [ite_eq_right over, shrunk]

theorem trimLoop_undone_step (es : List HistoryEntry) (e : HistoryEntry) (budget : Nat)
    (reduced : Bool) (over : ¬ stackBytes (es.reverse ++ [e]) ≤ budget) :
    trimLoop [] (es.reverse ++ [e]) budget reduced = trimLoop [] es.reverse budget true := by
  have shrunk := dropOldest_append_one es.reverse e
  cases shape : es.reverse ++ [e] with
  | nil => simp at shape
  | cons head tail =>
    rw [shape] at over shrunk
    have whole : ¬ stackBytes [] + stackBytes (head :: tail) ≤ budget := by simpa [stackBytes] using over
    conv => lhs; rw [trimLoop.eq_def]
    simp only [ite_eq_right whole, shrunk]

theorem trimLoop_undone_eq (rs : List HistoryEntry) (budget : Nat) (reduced : Bool) :
    let u := dropFront budget rs (stackBytes rs) reduced
    trimLoop [] rs.reverse budget reduced = ([], u.1.reverse, u.2.2) ∧ u.2.1 = stackBytes u.1 := by
  induction rs generalizing reduced with
  | nil => rw [trimLoop.eq_def]; simp [dropFront, stackBytes]
  | cons e es ih =>
    by_cases fits : stackBytes (e :: es) ≤ budget
    · have whole : stackBytes (es.reverse ++ [e]) ≤ budget := by
        rw [← List.reverse_cons, stackBytes_reverse]; exact fits
      have here : dropFront budget (e :: es) (stackBytes (e :: es)) reduced
          = (e :: es, stackBytes (e :: es), reduced) := by simp [dropFront, fits]
      rw [trimLoop.eq_def, List.reverse_cons,
        ite_eq_left (show stackBytes [] + stackBytes (es.reverse ++ [e]) ≤ budget by simpa [stackBytes] using whole)]
      simp [here]
    · have over : ¬ stackBytes (es.reverse ++ [e]) ≤ budget := by
        rw [← List.reverse_cons, stackBytes_reverse]; exact fits
      have less : stackBytes (e :: es) - e.bytes = stackBytes es := by simp [stackBytes]
      simp only [dropFront, fits, ↓reduceIte, less, List.reverse_cons]
      rw [trimLoop_undone_step es e budget reduced over]
      exact ih true

/-- With an exact counter the cached loop and the recomputing loop agree, counter included. -/
theorem trimLoop_eq_cached (rs undone : List HistoryEntry) (budget : Nat) (reduced : Bool) :
    let c := cachedTrim rs.reverse undone (stackBytes rs + stackBytes undone) budget reduced
    trimLoop rs.reverse undone budget reduced = (c.hist.done, c.hist.undone, c.hist.reduced) ∧
      c.total = stackBytes c.hist.done + stackBytes c.hist.undone := by
  induction rs generalizing reduced with
  | nil =>
    have h := trimLoop_undone_eq undone.reverse budget reduced
    simp only [List.reverse_reverse, stackBytes_reverse] at h
    simpa [cachedTrim, dropFront, stackBytes, stackBytes_reverse] using h
  | cons e es ih =>
    by_cases fits : stackBytes (e :: es) + stackBytes undone ≤ budget
    · have whole : stackBytes (es.reverse ++ [e]) + stackBytes undone ≤ budget := by
        rw [← List.reverse_cons, stackBytes_reverse]; exact fits
      have kept : ∀ us, dropFront budget us (stackBytes (e :: es) + stackBytes undone) reduced
          = (us, stackBytes (e :: es) + stackBytes undone, reduced) := by
        intro us; cases us <;> simp [dropFront, fits]
      constructor
      · rw [trimLoop.eq_def, ite_eq_left (by rw [stackBytes_reverse]; exact fits)]
        simp only [cachedTrim, List.reverse_reverse, kept]
      · simp only [cachedTrim, List.reverse_reverse, kept, stackBytes_reverse]
    · have over : ¬ stackBytes (es.reverse ++ [e]) + stackBytes undone ≤ budget := by
        rw [← List.reverse_cons, stackBytes_reverse]; exact fits
      have less : stackBytes (e :: es) + stackBytes undone - e.bytes
          = stackBytes es + stackBytes undone := by simp [stackBytes]; omega
      have step : cachedTrim (e :: es).reverse undone (stackBytes (e :: es) + stackBytes undone)
          budget reduced = cachedTrim es.reverse undone (stackBytes es + stackBytes undone) budget true := by
        simp only [cachedTrim, List.reverse_reverse, dropFront, fits, ↓reduceIte, less]
      simp only [step]
      rw [List.reverse_cons, trimLoop_done_step es undone e budget reduced over]
      exact ih true

/-- Refinement: from an exact counter, with no intermediate sum above `max(uint)`, the cached
    push is the recomputing push and the counter stays exact. -/
theorem Cached.push_refines (c : Cached) (e : HistoryEntry)
    (exact : c.total = c.hist.totalBytes)
    (fits : stackBytes c.hist.done + e.bytes ≤ maxTotal) :
    (c.push e).hist = c.hist.push e ∧ (c.push e).total = (c.hist.push e).totalBytes := by
  have counter : min (c.total - stackBytes c.hist.undone + e.bytes) maxTotal
      = stackBytes (e :: c.hist.done).reverse + stackBytes [] := by
    have base : c.total - stackBytes c.hist.undone = stackBytes c.hist.done := by
      rw [exact]; simp [History.totalBytes]
    rw [base, stackBytes_reverse]; simp [stackBytes]; omega
  have agree := trimLoop_eq_cached (e :: c.hist.done).reverse [] c.hist.budget c.hist.reduced
  simp only [List.reverse_reverse] at agree
  have same : c.push e = cachedTrim (e :: c.hist.done) []
      (stackBytes (e :: c.hist.done).reverse + stackBytes []) c.hist.budget c.hist.reduced := by
    rw [Cached.push, counter]
  have budget : (c.push e).hist.budget = c.hist.budget := by rw [same]; rfl
  rw [← same] at agree
  have stacks : (c.push e).hist = c.hist.push e := by
    simp only [History.push, History.trim, agree.1]
    cases hp : (c.push e).hist
    rw [hp] at budget
    simp_all
  refine ⟨stacks, ?_⟩
  rw [← stacks, History.totalBytes]
  exact agree.2

/-! Saturated behaviour. Once the true sum exceeds `max(uint)` the counter is clamped there,
    so it undercounts what stays after an eviction, as in the Rust original. -/

/-- A budget of `max(uint)` never evicts: the clamped counter cannot exceed it. -/
theorem Cached.push_saturated_at_max (c : Cached) (e : HistoryEntry)
    (budget : c.hist.budget = maxTotal)
    (over : maxTotal ≤ c.total - stackBytes c.hist.undone + e.bytes) :
    (c.push e).hist.done = e :: c.hist.done ∧ (c.push e).total = maxTotal ∧
      (c.push e).hist.reduced = c.hist.reduced := by
  have clamped : min (c.total - stackBytes c.hist.undone + e.bytes) maxTotal = maxTotal := by omega
  have kept : ∀ us, dropFront maxTotal us maxTotal c.hist.reduced = (us, maxTotal, c.hist.reduced) := by
    intro us; cases us <;> simp [dropFront]
  simp [Cached.push, cachedTrim, clamped, budget, kept]

/-- The eviction loop only ever subtracts evicted charges from the clamped counter. -/
theorem dropFront_counter (budget : Nat) (es : List HistoryEntry) (total : Nat) (reduced : Bool) :
    ∃ evicted, es = evicted ++ (dropFront budget es total reduced).1 ∧
      (dropFront budget es total reduced).2.1 = total - stackBytes evicted := by
  induction es generalizing total reduced with
  | nil => exact ⟨[], by simp [dropFront, stackBytes]⟩
  | cons e es ih =>
    by_cases fits : total ≤ budget
    · exact ⟨[], by simp [dropFront, fits, stackBytes]⟩
    · obtain ⟨evicted, split, counter⟩ := ih (total - e.bytes) true
      refine ⟨e :: evicted, ?_, ?_⟩
      · simp only [dropFront, fits, ↓reduceIte, List.cons_append]
        rw [← split]
      · simp only [dropFront, fits, ↓reduceIte, stackBytes, counter]
        omega

/-- The reviewed witness: budget `M - 1`, charges `M - 1` then `2`, keeps `[2]` but counts `1`. -/
example :
    let entry (bytes : Nat) : HistoryEntry :=
      { beforeDoc := [], afterDoc := [], beforeSel := {anchor := 0, head := 0},
        afterSel := {anchor := 0, head := 0}, bytes := bytes }
    let c := ((Cached.mk (History.empty (maxTotal - 1)) 0).push (entry (maxTotal - 1))).push (entry 2)
    c.hist.done.map (·.bytes) = [2] ∧ c.total = 1 ∧ c.hist.reduced = true := by
  decide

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
