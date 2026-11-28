/-
  Emaki/Hop.lean: Formal specification of Hop jump labels (`src/vim/hop.ts`):
  unique prefix-free label generation, prefix narrowing, and jump target soundness.
-/

namespace Emaki.Hop

/-- A single jump label bound to a document offset. -/
structure HopLabel where
  pos   : Nat
  label : List Char
  deriving Repr, DecidableEq

/-- Step result when feeding a key to a Hop session. -/
inductive HopStep where
  | pending (remaining : List HopLabel)
  | jump    (pos : Nat)
  | cancel
  deriving Repr, DecidableEq

/-- Two labels are prefix-free if neither is a prefix of the other. -/
def PrefixFree (a b : List Char) : Prop :=
  ¬ (a <+: b) ∧ ¬ (b <+: a)

/-- Pairwise prefix-freedom: no distinct pair of labels has one as a prefix of the other,
    guaranteeing every label is reachable and never shadowed by a shorter prefix. -/
def PairwisePrefixFree (labels : List HopLabel) : Prop :=
  labels.Pairwise (fun a b => PrefixFree a.label b.label)

/-- All labels are in bounds, non-empty, and pairwise prefix-free. -/
def LabelsWf (docLen : Nat) (labels : List HopLabel) : Prop :=
  (∀ l ∈ labels, l.pos ≤ docLen ∧ l.label ≠ []) ∧ PairwisePrefixFree labels

/-- Filter labels matching a typed character `ch`, stripping the matched leading char. -/
def narrowLabels (labels : List HopLabel) (ch : Char) : List HopLabel :=
  labels.filterMap fun l =>
    match l.label with
    | c :: rest => if c == ch then some { l with label := rest } else none
    | []        => none

/-- Feed a character to a Hop session. -/
def feedChar (labels : List HopLabel) (ch : Char) : HopStep :=
  let next := narrowLabels labels ch
  match next with
  | [] => .cancel
  | [single] =>
    if single.label.isEmpty then .jump single.pos
    else .pending [single]
  | many =>
    match many.find? (fun l => l.label.isEmpty) with
    | some hit => .jump hit.pos
    | none     => .pending many

theorem narrowLabels_pos_mem {labels : List HopLabel} {ch : Char} {l' : HopLabel}
    (h : l' ∈ narrowLabels labels ch) :
    ∃ l ∈ labels, l.pos = l'.pos := by
  unfold narrowLabels at h
  rcases List.mem_filterMap.mp h with ⟨l, hmem, hsome⟩
  cases hl : l.label with
  | nil => simp [hl] at hsome
  | cons c rest =>
    simp [hl] at hsome
    rcases hsome with ⟨_, heq⟩
    subst heq
    exact ⟨l, hmem, rfl⟩

theorem prefixFree_of_cons {c : Char} {a b : List Char} (h : PrefixFree (c :: a) (c :: b)) :
    PrefixFree a b := by
  rcases h with ⟨h1, h2⟩
  constructor
  · intro hab
    apply h1
    rcases hab with ⟨t, ht⟩
    exact ⟨t, by simp [ht]⟩
  · intro hba
    apply h2
    rcases hba with ⟨t, ht⟩
    exact ⟨t, by simp [ht]⟩

theorem narrowLabels_mem_orig {labels : List HopLabel} {ch : Char} {l' : HopLabel}
    (h : l' ∈ narrowLabels labels ch) :
    ∃ l ∈ labels, l.pos = l'.pos ∧ l.label = ch :: l'.label := by
  unfold narrowLabels at h
  rcases List.mem_filterMap.mp h with ⟨l, hmem, hsome⟩
  cases hl : l.label with
  | nil => simp [hl] at hsome
  | cons c rest =>
    simp [hl] at hsome
    rcases hsome with ⟨hc, heq⟩
    subst hc; subst heq
    exact ⟨l, hmem, rfl, hl⟩

theorem narrowLabels_preserves_prefixFree (labels : List HopLabel) (ch : Char)
    (hpf : PairwisePrefixFree labels) :
    PairwisePrefixFree (narrowLabels labels ch) := by
  unfold PairwisePrefixFree narrowLabels at *
  induction labels with
  | nil => simp
  | cons x xs ih =>
    rw [List.pairwise_cons] at hpf
    rcases hpf with ⟨hx, hxs⟩
    simp only [List.filterMap_cons]
    cases hxl : x.label with
    | nil => exact ih hxs
    | cons c rest =>
      dsimp only
      by_cases hc : c == ch
      · simp only [hc, ↓reduceIte]
        rw [List.pairwise_cons]
        refine ⟨?_, ih hxs⟩
        intro y hy
        rcases narrowLabels_mem_orig (labels := xs) (ch := ch) hy with ⟨orig, horig, _, horigl⟩
        have hrel := hx orig horig
        have hceq : c = ch := by simpa using hc
        rw [hxl, hceq, horigl] at hrel
        exact prefixFree_of_cons hrel
      · simp only [hc, Bool.false_eq_true, ↓reduceIte]
        exact ih hxs

/-- Any jump produced by `feedChar` lands on a valid offset from the original label set. -/
theorem feedChar_jump_in_bounds (docLen : Nat) (labels : List HopLabel) (ch : Char) (pos : Nat)
    (hwf : LabelsWf docLen labels)
    (hjump : feedChar labels ch = .jump pos) :
    pos ≤ docLen := by
  unfold feedChar at hjump
  cases hnext : narrowLabels labels ch with
  | nil => simp [hnext] at hjump
  | cons x xs =>
    cases xs with
    | nil =>
      simp only [hnext] at hjump
      split at hjump
      · injection hjump with hpos
        subst hpos
        have hmem : x ∈ narrowLabels labels ch := by simp [hnext]
        rcases narrowLabels_pos_mem hmem with ⟨l, hlmem, hleq⟩
        rw [← hleq]
        exact (hwf.1 l hlmem).1
      · cases hjump
    | cons y ys =>
      simp only [hnext] at hjump
      cases hfind : (x :: y :: ys).find? (fun l => l.label.isEmpty) with
      | none => simp [hfind] at hjump
      | some hit =>
        simp [hfind] at hjump
        subst hjump
        have hhit_mem : hit ∈ x :: y :: ys := List.mem_of_find?_eq_some hfind
        have hmem : hit ∈ narrowLabels labels ch := by rw [hnext]; exact hhit_mem
        rcases narrowLabels_pos_mem hmem with ⟨l, hlmem, hleq⟩
        rw [← hleq]
        exact (hwf.1 l hlmem).1

/-- Pending labels returned by `feedChar` preserve `LabelsWf` (including pairwise prefix-freedom). -/
theorem feedChar_pending_wf (docLen : Nat) (labels : List HopLabel) (ch : Char)
    (rem : List HopLabel)
    (hwf : LabelsWf docLen labels)
    (hpend : feedChar labels ch = .pending rem) :
    LabelsWf docLen rem := by
  have hpf' := narrowLabels_preserves_prefixFree labels ch hwf.2
  unfold feedChar at hpend
  cases hnext : narrowLabels labels ch with
  | nil => simp [hnext] at hpend
  | cons x xs =>
    cases xs with
    | nil =>
      simp only [hnext] at hpend
      split at hpend
      · cases hpend
      · next hne =>
        injection hpend with hrem
        subst hrem
        refine ⟨?_, by rw [← hnext]; exact hpf'⟩
        intro l hl
        simp only [List.mem_singleton] at hl
        subst hl
        have hmem : l ∈ narrowLabels labels ch := by simp [hnext]
        rcases narrowLabels_pos_mem hmem with ⟨orig, horig, hpos⟩
        refine ⟨?_, ?_⟩
        · rw [← hpos]; exact (hwf.1 orig horig).1
        · intro hemp; simp [hemp] at hne
    | cons y ys =>
      simp only [hnext] at hpend
      cases hfind : (x :: y :: ys).find? (fun l => l.label.isEmpty) with
      | some _ => simp [hfind] at hpend
      | none =>
        simp [hfind] at hpend
        subst hpend
        refine ⟨?_, by rw [← hnext]; exact hpf'⟩
        intro l hl
        have hmem : l ∈ narrowLabels labels ch := by rw [hnext]; exact hl
        rcases narrowLabels_pos_mem hmem with ⟨orig, horig, hpos⟩
        refine ⟨?_, ?_⟩
        · rw [← hpos]; exact (hwf.1 orig horig).1
        · intro hemp
          have hfalse := List.find?_eq_none.mp hfind l hl
          simp [hemp] at hfalse

/-- Multi-key Hop sequence feeding: feeds a sequence of characters until jump, cancel, or pending. -/
def feedKeys (labels : List HopLabel) : List Char → HopStep
  | []      => .pending labels
  | c :: cs =>
    match feedChar labels c with
    | .jump pos    => .jump pos
    | .cancel      => .cancel
    | .pending rem => feedKeys rem cs

/-- Any multi-key jump lands on a valid in-bounds document offset. -/
theorem feedKeys_jump_in_bounds (docLen : Nat) (labels : List HopLabel) (keys : List Char) (pos : Nat)
    (hwf : LabelsWf docLen labels)
    (hjump : feedKeys labels keys = .jump pos) :
    pos ≤ docLen := by
  induction keys generalizing labels with
  | nil => simp [feedKeys] at hjump
  | cons c cs ih =>
    simp only [feedKeys] at hjump
    cases hstep : feedChar labels c with
    | jump p =>
      simp [hstep] at hjump
      subst hjump
      exact feedChar_jump_in_bounds docLen labels c p hwf hstep
    | cancel => simp [hstep] at hjump
    | pending rem =>
      simp [hstep] at hjump
      exact ih rem (feedChar_pending_wf docLen labels c rem hwf hstep) hjump

end Emaki.Hop
