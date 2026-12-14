/-
  Diff.lean: model and proofs for odin/diff (Myers script, checked application,
  split-pane alignment), derived from crates/emaki-core/src/diff.rs and
  .raven/emaki-baseline/proofs/Emaki/Diff.lean.

  Scope. Core Lean only (lists, Nat/Int arithmetic, omega); no Mathlib. Proved:
    * checked application: `applyDiff ops a = some b` iff the source projection
      is `a` and the target projection is `b`; rejection iff the source differs;
      every accepted prefix of a script consumes a prefix of `a`;
    * projection and cost laws under concatenation; script balance
      `n + m = 2 * equals + cost` and the length-gap lower bound that justifies
      the early `Limit_Exceeded` rejection;
    * reconstruction: a script built from an initial equal run and successive
      single edits each followed by an equal run projects to the accumulated
      sequences and costs exactly the number of edits; the backward accumulator
      used by the Odin walk reverses to this forward order;
    * frontier arithmetic: the interior predecessor rule yields
      `max (left.x + 1) right.x` with the stated tie cases, diagonal slot
      indices stay inside the previous row, a matching run keeps the diagonal,
      and the unsigned slot recovery used by the walk is exact;
    * split alignment: balance, both padded heights equal the maximum, paired
      decompositions, filler identities, and agreement of the branching form
      used by the Odin code with the truncated-subtraction definition.
  Not proved here (checked by Odin tests, the Rust-recurrence transcription,
  the exhaustive minimum-cost oracle and the Quint replay): global optimality
  of the shortest script, machine integer ranges, allocator behavior,
  aliasing and lifetimes.
-/

namespace Emaki.DiffOdin

inductive DiffOp (α : Type) where
  | equal  (x : α)
  | delete (x : α)
  | insert (x : α)
  deriving Repr, DecidableEq

def diffSource {α : Type} : List (DiffOp α) → List α
  | []                => []
  | .equal x  :: ops  => x :: diffSource ops
  | .delete x :: ops  => x :: diffSource ops
  | .insert _ :: ops  => diffSource ops

def diffTarget {α : Type} : List (DiffOp α) → List α
  | []                => []
  | .equal x  :: ops  => x :: diffTarget ops
  | .delete _ :: ops  => diffTarget ops
  | .insert x :: ops  => x :: diffTarget ops

/-- Checked application (Rust `apply_diff`, Odin `apply_diff`). -/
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

/-- Number of inserts plus deletes. -/
def cost {α : Type} : List (DiffOp α) → Nat
  | []                => 0
  | .equal _ :: ops   => cost ops
  | .delete _ :: ops  => cost ops + 1
  | .insert _ :: ops  => cost ops + 1

def eqCount {α : Type} : List (DiffOp α) → Nat
  | []                => 0
  | .equal _ :: ops   => eqCount ops + 1
  | .delete _ :: ops  => eqCount ops
  | .insert _ :: ops  => eqCount ops

def delCount {α : Type} : List (DiffOp α) → Nat
  | []                => 0
  | .equal _ :: ops   => delCount ops
  | .delete _ :: ops  => delCount ops + 1
  | .insert _ :: ops  => delCount ops

def insCount {α : Type} : List (DiffOp α) → Nat
  | []                => 0
  | .equal _ :: ops   => insCount ops
  | .delete _ :: ops  => insCount ops
  | .insert _ :: ops  => insCount ops + 1

/-! ## Checked application -/

theorem applyDiff_sound {α : Type} [DecidableEq α] (ops : List (DiffOp α)) :
    applyDiff ops (diffSource ops) = some (diffTarget ops) := by
  induction ops with
  | nil => rfl
  | cons op rest ih =>
    cases op with
    | equal x => simp [diffSource, diffTarget, applyDiff, ih]
    | delete x => simp [diffSource, diffTarget, applyDiff, ih]
    | insert x => simp [diffSource, diffTarget, applyDiff, ih]

/-- Accepted scripts have exactly the projected source and target. -/
theorem applyDiff_complete {α : Type} [DecidableEq α] (ops : List (DiffOp α)) :
    ∀ (a b : List α), applyDiff ops a = some b →
      diffSource ops = a ∧ diffTarget ops = b := by
  induction ops with
  | nil =>
    intro a b h
    cases a with
    | nil =>
      simp [applyDiff] at h
      subst h
      simp [diffSource, diffTarget]
    | cons y ys =>
      simp [applyDiff] at h
  | cons op rest ih =>
    intro a b h
    cases op with
    | insert x =>
      cases hr : applyDiff rest a with
      | none => simp [applyDiff, hr] at h
      | some c =>
        simp [applyDiff, hr] at h
        have ih' := ih a c hr
        subst h
        simp [diffSource, diffTarget, ih'.1, ih'.2]
    | equal x =>
      cases a with
      | nil => simp [applyDiff] at h
      | cons y ys =>
        by_cases hxy : x = y
        · subst hxy
          cases hr : applyDiff rest ys with
          | none => simp [applyDiff, hr] at h
          | some c =>
            simp [applyDiff, hr] at h
            have ih' := ih ys c hr
            subst h
            simp [diffSource, diffTarget, ih'.1, ih'.2]
        · simp [applyDiff, hxy] at h
    | delete x =>
      cases a with
      | nil => simp [applyDiff] at h
      | cons y ys =>
        by_cases hxy : x = y
        · subst hxy
          have ih' := ih ys b (by simpa [applyDiff] using h)
          simp [diffSource, diffTarget, ih'.1, ih'.2]
        · simp [applyDiff, hxy] at h

theorem applyDiff_of_source {α : Type} [DecidableEq α] (ops : List (DiffOp α)) (a : List α)
    (h : diffSource ops = a) : applyDiff ops a = some (diffTarget ops) := by
  subst h
  exact applyDiff_sound ops

/-- Checked application succeeds with `b` iff the projections are `a` and `b`. -/
theorem applyDiff_iff {α : Type} [DecidableEq α] (ops : List (DiffOp α)) (a b : List α) :
    applyDiff ops a = some b ↔ (diffSource ops = a ∧ diffTarget ops = b) := by
  constructor
  · exact applyDiff_complete ops a b
  · intro h
    have h1 := applyDiff_of_source ops a h.1
    rw [h1, h.2]

/-- Rejection happens exactly when the source projection differs from the input. -/
theorem applyDiff_none_iff {α : Type} [DecidableEq α] (ops : List (DiffOp α)) (a : List α) :
    applyDiff ops a = none ↔ diffSource ops ≠ a := by
  constructor
  · intro h hs
    have h1 := applyDiff_of_source ops a hs
    rw [h] at h1
    simp at h1
  · intro hne
    cases h : applyDiff ops a with
    | none => rfl
    | some b => exact absurd (applyDiff_complete ops a b h).1 hne

/-! ## Projection and cost laws -/

theorem diffSource_append {α : Type} (xs ys : List (DiffOp α)) :
    diffSource (xs ++ ys) = diffSource xs ++ diffSource ys := by
  induction xs with
  | nil => simp [diffSource]
  | cons op rest ih => cases op <;> simp [diffSource, ih]

theorem diffTarget_append {α : Type} (xs ys : List (DiffOp α)) :
    diffTarget (xs ++ ys) = diffTarget xs ++ diffTarget ys := by
  induction xs with
  | nil => simp [diffTarget]
  | cons op rest ih => cases op <;> simp [diffTarget, ih]

theorem cost_append {α : Type} (xs ys : List (DiffOp α)) :
    cost (xs ++ ys) = cost xs + cost ys := by
  induction xs with
  | nil => simp [cost]
  | cons op rest ih => cases op <;> simp [cost, ih] <;> omega

/-- Every prefix of an accepted script consumes a prefix of the input. -/
theorem diffSource_take_prefix {α : Type} (ops : List (DiffOp α)) (k : Nat) :
    List.IsPrefix (diffSource (ops.take k)) (diffSource ops) := by
  have h := diffSource_append (ops.take k) (ops.drop k)
  rw [List.take_append_drop] at h
  rw [h]
  exact List.prefix_append _ _

theorem len_source {α : Type} (ops : List (DiffOp α)) :
    (diffSource ops).length = eqCount ops + delCount ops := by
  induction ops with
  | nil => simp [diffSource, eqCount, delCount]
  | cons op rest ih => cases op <;> simp [diffSource, eqCount, delCount, ih] <;> omega

theorem len_target {α : Type} (ops : List (DiffOp α)) :
    (diffTarget ops).length = eqCount ops + insCount ops := by
  induction ops with
  | nil => simp [diffTarget, eqCount, insCount]
  | cons op rest ih => cases op <;> simp [diffTarget, eqCount, insCount, ih] <;> omega

theorem cost_eq_counts {α : Type} (ops : List (DiffOp α)) :
    cost ops = delCount ops + insCount ops := by
  induction ops with
  | nil => simp [cost, delCount, insCount]
  | cons op rest ih => cases op <;> simp [cost, delCount, insCount, ih] <;> omega

/-- `n + m = 2 * equals + cost`. -/
theorem script_balance {α : Type} (ops : List (DiffOp α)) :
    (diffSource ops).length + (diffTarget ops).length = 2 * eqCount ops + cost ops := by
  rw [len_source, len_target, cost_eq_counts]
  omega

/-- Length-gap lower bound: a script within budget `L` bounds the length gap,
    so the early rejection `|n - m| > L` never discards a valid script. -/
theorem gap_bound {α : Type} (ops : List (DiffOp α)) (L : Nat) (h : cost ops ≤ L) :
    (diffSource ops).length ≤ (diffTarget ops).length + L ∧
    (diffTarget ops).length ≤ (diffSource ops).length + L := by
  rw [len_source, len_target]
  rw [cost_eq_counts] at h
  omega

/-! ## Reconstruction from an initial run and single edits with equal runs -/

inductive Edit (α : Type) where
  | del (x : α)
  | ins (x : α)

def Edit.toOp {α : Type} : Edit α → DiffOp α
  | .del x => .delete x
  | .ins x => .insert x

def Edit.src {α : Type} : Edit α → List α
  | .del x => [x]
  | .ins _ => []

def Edit.tgt {α : Type} : Edit α → List α
  | .del _ => []
  | .ins x => [x]

def eqRun {α : Type} (xs : List α) : List (DiffOp α) := xs.map DiffOp.equal

/-- Forward order: the initial equal run, then each edit followed by its run. -/
def build {α : Type} : List α → List (Edit α × List α) → List (DiffOp α)
  | init, [] => eqRun init
  | init, (e, r) :: steps => eqRun init ++ e.toOp :: build r steps

def buildSrc {α : Type} : List α → List (Edit α × List α) → List α
  | init, [] => init
  | init, (e, r) :: steps => init ++ (e.src ++ buildSrc r steps)

def buildTgt {α : Type} : List α → List (Edit α × List α) → List α
  | init, [] => init
  | init, (e, r) :: steps => init ++ (e.tgt ++ buildTgt r steps)

theorem diffSource_eqRun {α : Type} (xs : List α) : diffSource (eqRun xs) = xs := by
  induction xs with
  | nil => simp [eqRun, diffSource]
  | cons x rest ih =>
    simp only [eqRun, List.map_cons, diffSource]
    simp only [eqRun] at ih
    rw [ih]

theorem diffTarget_eqRun {α : Type} (xs : List α) : diffTarget (eqRun xs) = xs := by
  induction xs with
  | nil => simp [eqRun, diffTarget]
  | cons x rest ih =>
    simp only [eqRun, List.map_cons, diffTarget]
    simp only [eqRun] at ih
    rw [ih]

theorem cost_eqRun {α : Type} (xs : List α) : cost (eqRun xs) = 0 := by
  induction xs with
  | nil => simp [eqRun, cost]
  | cons x rest ih =>
    simp only [eqRun, List.map_cons, cost]
    simp only [eqRun] at ih
    rw [ih]

theorem build_source {α : Type} (steps : List (Edit α × List α)) :
    ∀ init : List α, diffSource (build init steps) = buildSrc init steps := by
  induction steps with
  | nil => intro init; simp [build, buildSrc, diffSource_eqRun]
  | cons s rest ih =>
    intro init
    obtain ⟨e, r⟩ := s
    cases e with
    | del x => simp [build, buildSrc, Edit.toOp, Edit.src, diffSource_append, diffSource_eqRun, diffSource, ih]
    | ins x => simp [build, buildSrc, Edit.toOp, Edit.src, diffSource_append, diffSource_eqRun, diffSource, ih]

theorem build_target {α : Type} (steps : List (Edit α × List α)) :
    ∀ init : List α, diffTarget (build init steps) = buildTgt init steps := by
  induction steps with
  | nil => intro init; simp [build, buildTgt, diffTarget_eqRun]
  | cons s rest ih =>
    intro init
    obtain ⟨e, r⟩ := s
    cases e with
    | del x => simp [build, buildTgt, Edit.toOp, Edit.tgt, diffTarget_append, diffTarget_eqRun, diffTarget, ih]
    | ins x => simp [build, buildTgt, Edit.toOp, Edit.tgt, diffTarget_append, diffTarget_eqRun, diffTarget, ih]

/-- The reconstructed script costs exactly its number of edits (the search depth). -/
theorem build_cost {α : Type} (steps : List (Edit α × List α)) :
    ∀ init : List α, cost (build init steps) = steps.length := by
  induction steps with
  | nil => intro init; simp [build, cost_eqRun]
  | cons s rest ih =>
    intro init
    obtain ⟨e, r⟩ := s
    cases e with
    | del x => simp [build, Edit.toOp, cost_append, cost_eqRun, cost, ih] <;> omega
    | ins x => simp [build, Edit.toOp, cost_append, cost_eqRun, cost, ih] <;> omega

/-- A reconstructed script is accepted on its accumulated source and yields
    its accumulated target. -/
theorem build_apply {α : Type} [DecidableEq α] (init : List α) (steps : List (Edit α × List α)) :
    applyDiff (build init steps) (buildSrc init steps) = some (buildTgt init steps) := by
  have h := applyDiff_sound (build init steps)
  rw [build_source, build_target] at h
  exact h

/-- Emission order of the backward walk: the last edit first, each preceded by
    its equal run read from the end. -/
def back {α : Type} : List α → List (Edit α × List α) → List (DiffOp α)
  | init, [] => (eqRun init).reverse
  | init, (e, r) :: steps => back r steps ++ e.toOp :: (eqRun init).reverse

/-- Reversing the backward emission yields the forward order. -/
theorem back_reverse {α : Type} (steps : List (Edit α × List α)) :
    ∀ init : List α, (back init steps).reverse = build init steps := by
  induction steps with
  | nil => intro init; simp [back, build]
  | cons s rest ih =>
    intro init
    obtain ⟨e, r⟩ := s
    simp [back, build, List.reverse_append, ih]

/-! ## Frontier arithmetic -/

/-- Interior rule: insertion exactly when `left.x < right.x`; the advanced x. -/
def advanceX (l r : Nat) : Nat := if l < r then r else l + 1

theorem advanceX_eq_max (l r : Nat) : advanceX l r = max (l + 1) r := by
  unfold advanceX
  split <;> omega

theorem advanceX_ge_candidates (l r : Nat) : l + 1 ≤ advanceX l r ∧ r ≤ advanceX l r := by
  rw [advanceX_eq_max]
  omega

/-- Equal predecessor x chooses deletion. -/
theorem advanceX_equal (l : Nat) : advanceX l l = l + 1 := by
  unfold advanceX
  split <;> omega

/-- If both advanced x values tie, insertion wins. -/
theorem tie_prefers_insertion (l r : Nat) (h : l + 1 = r) : l < r ∧ advanceX l r = r := by
  unfold advanceX
  split <;> omega

/-- Slot j of row d lies on diagonal 2j - d. Insertion from row d-1 slot j and
    deletion from slot j-1 both land on it. -/
theorem slot_insert (j d : Nat) (hd : 1 ≤ d) :
    (2 * (j : Int) - ((d - 1 : Nat) : Int)) - 1 = 2 * (j : Int) - (d : Int) := by
  omega

theorem slot_delete (j d : Nat) (hj : 1 ≤ j) (hd : 1 ≤ d) :
    (2 * ((j - 1 : Nat) : Int) - ((d - 1 : Nat) : Int)) + 1 = 2 * (j : Int) - (d : Int) := by
  omega

/-- Forced and interior reads stay inside the previous row (indices 0 .. d-1). -/
theorem boundary_slots_valid (j d : Nat) (hd : 1 ≤ d) (_hj : j ≤ d) :
    (j = 0 → 0 < d) ∧ (j = d → d - 1 < d) ∧ (0 < j → j < d → j - 1 < d ∧ j < d) :=
  ⟨fun _ => by omega, fun _ => by omega, fun _ _ => by omega⟩

/-- A matching run keeps the diagonal. -/
theorem extend_diag (x y e : Nat) :
    ((x + e : Nat) : Int) - ((y + e : Nat) : Int) = (x : Int) - (y : Int) := by
  omega

/-- Unsigned slot recovery used by the walk: from `x - y = 2j - step`. -/
theorem slot_recovery (j step x y : Nat) (h : (x : Int) - (y : Int) = 2 * (j : Int) - (step : Int)) :
    y ≤ x + step ∧ (x + step - y) % 2 = 0 ∧ (x + step - y) / 2 = j := by
  omega

/-- Retreating over a matching run of length `e` after an insertion stops at
    `(px, py + 1)`, and the next test `cx = px` selects insertion. -/
theorem retreat_insert (px py e : Nat) :
    (px + e) - e = px ∧ (py + 1 + e) - e = py + 1 := by
  omega

/-- After a deletion the run stops at `(px + 1, py)` and `cx ≠ px`. -/
theorem retreat_delete (px py e : Nat) :
    (px + 1 + e) - e = px + 1 ∧ (py + e) - e = py ∧ (px + 1 + e) - e ≠ px := by
  omega

/-- The retreat loop runs while both coordinates exceed the predecessor, so it
    performs exactly `e` iterations on either kind of endpoint. -/
theorem retreat_count (px py e : Nat) :
    min (px + e - px) (py + 1 + e - py) = e ∧ min (px + 1 + e - px) (py + e - py) = e := by
  omega

/-! ## Split-pane alignment -/

structure Hunk where
  aFrom : Nat
  aTo   : Nat
  bFrom : Nat
  bTo   : Nat
  deriving Repr, DecidableEq

structure SplitHunkAlignment where
  paired   : Nat
  removed  : Nat
  added    : Nat
  aFillers : Nat
  bFillers : Nat
  deriving Repr, DecidableEq

/-- Definition from the baseline (truncated subtraction = saturating). -/
def alignHunk (h : Hunk) : SplitHunkAlignment :=
  let deleted  := h.aTo - h.aFrom
  let inserted := h.bTo - h.bFrom
  let paired   := min deleted inserted
  { paired   := paired
  , removed  := deleted - paired
  , added    := inserted - paired
  , aFillers := if inserted > deleted then inserted - deleted else 0
  , bFillers := if deleted > inserted then deleted - inserted else 0 }

/-- The branching form implemented in Odin: branch before subtracting, fillers
    are the excess of the other side. -/
def alignOdin (h : Hunk) : SplitHunkAlignment :=
  let deleted  := if h.aTo > h.aFrom then h.aTo - h.aFrom else 0
  let inserted := if h.bTo > h.bFrom then h.bTo - h.bFrom else 0
  let paired   := min deleted inserted
  { paired   := paired
  , removed  := deleted - paired
  , added    := inserted - paired
  , aFillers := inserted - paired
  , bFillers := deleted - paired }

theorem alignHunk_balanced (h : Hunk) :
    let al := alignHunk h
    (h.aTo - h.aFrom) + al.aFillers = (h.bTo - h.bFrom) + al.bFillers ∧
    al.paired + al.removed = h.aTo - h.aFrom ∧
    al.paired + al.added = h.bTo - h.bFrom := by
  simp only [alignHunk]
  split <;> split <;> omega

/-- Both padded heights equal the larger side. -/
theorem alignHunk_heights (h : Hunk) :
    (h.aTo - h.aFrom) + (alignHunk h).aFillers = max (h.aTo - h.aFrom) (h.bTo - h.bFrom) ∧
    (h.bTo - h.bFrom) + (alignHunk h).bFillers = max (h.aTo - h.aFrom) (h.bTo - h.bFrom) := by
  simp only [alignHunk]
  split <;> split <;> omega

/-- At most one excess is positive, and the paired count is the smaller side. -/
theorem alignHunk_excess (h : Hunk) :
    ((alignHunk h).aFillers = 0 ∨ (alignHunk h).bFillers = 0) ∧
    ((alignHunk h).removed = 0 ∨ (alignHunk h).added = 0) ∧
    (alignHunk h).paired = min (h.aTo - h.aFrom) (h.bTo - h.bFrom) := by
  by_cases h₁ : h.bTo - h.bFrom > h.aTo - h.aFrom <;>
    by_cases h₂ : h.aTo - h.aFrom > h.bTo - h.bFrom <;>
    simp [alignHunk, h₁, h₂] <;> omega

/-- The Odin branching form agrees with the baseline definition. -/
theorem alignOdin_eq (h : Hunk) : alignOdin h = alignHunk h := by
  have e1 : (if h.aTo > h.aFrom then h.aTo - h.aFrom else 0) = h.aTo - h.aFrom := by
    split <;> omega
  have e2 : (if h.bTo > h.bFrom then h.bTo - h.bFrom else 0) = h.bTo - h.bFrom := by
    split <;> omega
  have hA : ∀ d i : Nat, i - min d i = if i > d then i - d else 0 := by
    intro d i
    split <;> omega
  have hB : ∀ d i : Nat, d - min d i = if d > i then d - i else 0 := by
    intro d i
    split <;> omega
  simp only [alignOdin, alignHunk, e1, e2, hA, hB]

/-- Reversed ranges are empty: no deletion and no insertion of that side. -/
theorem alignHunk_reversed_a (h : Hunk) (hr : h.aTo ≤ h.aFrom) :
    (alignHunk h).paired = 0 ∧ (alignHunk h).removed = 0 ∧
    (alignHunk h).aFillers = h.bTo - h.bFrom := by
  simp only [alignHunk]
  split <;> omega

end Emaki.DiffOdin
