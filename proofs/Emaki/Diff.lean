/-
  Emaki/Diff.lean: Formal specification of edit scripts, diff application soundness,
  and split-pane alignment (`src/diff/myers.ts`, `src/diff/split.ts`).
-/

namespace Emaki.Diff

/-- An atomic diff operation over elements of type `α`. -/
inductive DiffOp (α : Type) where
  | equal  (x : α)
  | delete (x : α)
  | insert (x : α)
  deriving Repr, DecidableEq

/-- Reconstruct the source sequence from an edit script. -/
def diffSource {α : Type} : List (DiffOp α) → List α
  | []                => []
  | .equal x  :: ops  => x :: diffSource ops
  | .delete x :: ops  => x :: diffSource ops
  | .insert _ :: ops  => diffSource ops

/-- Reconstruct the target sequence from an edit script. -/
def diffTarget {α : Type} : List (DiffOp α) → List α
  | []                => []
  | .equal x  :: ops  => x :: diffTarget ops
  | .delete _ :: ops  => diffTarget ops
  | .insert x :: ops  => x :: diffTarget ops

/-- Apply an edit script to a source sequence `a`, checking that equal/delete items match. -/
def applyDiff {α : Type} [DecidableEq α] : List (DiffOp α) → List α → Option (List α)
  | [], [] => some []
  | [], _ :: _ => none
  | .insert x :: ops, a =>
    (applyDiff ops a).map (x :: ·)
  | .equal x :: ops, y :: ys =>
    if x = y then (applyDiff ops ys).map (x :: ·) else none
  | .equal _ :: _, [] => none
  | .delete x :: ops, y :: ys =>
    if x = y then applyDiff ops ys else none
  | .delete _ :: _, [] => none

/-- Applying any valid edit script to its source sequence reconstructs its target sequence. -/
theorem applyDiff_sound {α : Type} [DecidableEq α] (ops : List (DiffOp α)) :
    applyDiff ops (diffSource ops) = some (diffTarget ops) := by
  induction ops with
  | nil => rfl
  | cons op rest ih =>
    cases op with
    | equal x =>
      simp [diffSource, diffTarget, applyDiff, ih]
    | delete x =>
      simp [diffSource, diffTarget, applyDiff, ih]
    | insert x =>
      simp [diffSource, diffTarget, applyDiff, ih]

/-- A diff hunk `[aFrom, aTo)` vs `[bFrom, bTo)`. -/
structure Hunk where
  aFrom : Nat
  aTo   : Nat
  bFrom : Nat
  bTo   : Nat
  deriving Repr, DecidableEq

/-- Split-pane filler counts for a single hunk (`src/diff/split.ts`). -/
structure SplitHunkAlignment where
  paired   : Nat
  removed  : Nat
  added    : Nat
  aFillers : Nat
  bFillers : Nat
  deriving Repr, DecidableEq

def alignHunk (h : Hunk) : SplitHunkAlignment :=
  let deleted  := h.aTo - h.aFrom
  let inserted := h.bTo - h.bFrom
  let paired   := min deleted inserted
  { paired   := paired
  , removed  := deleted - paired
  , added    := inserted - paired
  , aFillers := if inserted > deleted then inserted - deleted else 0
  , bFillers := if deleted > inserted then deleted - inserted else 0 }

/-- Split alignment keeps both panes balanced:
    `deleted + aFillers = inserted + bFillers = max deleted inserted`. -/
theorem alignHunk_balanced (h : Hunk) :
    let al := alignHunk h
    (h.aTo - h.aFrom) + al.aFillers = (h.bTo - h.bFrom) + al.bFillers ∧
    al.paired + al.removed = h.aTo - h.aFrom ∧
    al.paired + al.added = h.bTo - h.bFrom := by
  simp only [alignHunk]
  split <;> split <;> omega

end Emaki.Diff
