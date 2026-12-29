/-
  Scalar widths and ink ordinals for a half-open text range. The model retains
  spaces inside a cut and discards spaces at either edge. UTF-8 decoding and
  geometry are checked in the native tests.
-/

namespace Emaki.TextPlace

structure Scalar where
  width : Nat
  ink : Bool
  value : Nat

def inkCount (xs : List Scalar) : Nat := (xs.filter Scalar.ink).length

-- first and last are remaining ink ordinals. started records whether ink was
-- already selected to the left, so an intervening space belongs to the cut.
def select : List Scalar → Nat → Nat → Bool → List Scalar
  | [], _, _, _ => []
  | x :: xs, first, last, started =>
    if x.ink then
      if first = 0 ∧ 0 < last then x :: select xs 0 (last - 1) true
      else select xs (first - 1) (last - 1) started
    else
      let tail := select xs first last started
      if started && !tail.isEmpty then x :: tail else tail

def cut (xs : List Scalar) (before first last : Nat) : List Scalar :=
  select xs (first - before) (last - before) false

private theorem select_count (xs : List Scalar) (first last : Nat) (started : Bool) :
    inkCount (select xs first last started) = min (inkCount xs) last - first := by
  induction xs generalizing first last started with
  | nil => simp [select, inkCount]
  | cons x xs ih =>
    cases hx : x.ink with
    | false =>
      simp only [select, hx, Bool.false_eq_true, ↓reduceIte]
      have space_cons (ys : List Scalar) : inkCount (x :: ys) = inkCount ys := by
        simp [inkCount, hx]
      rw [space_cons]
      split <;> simp [space_cons, ih]
    | true =>
      have count_cons : inkCount (x :: xs) = inkCount xs + 1 := by simp [inkCount, hx]
      simp only [select, hx, ↓reduceIte]
      split
      next h =>
        rw [count_cons, h.1]
        have step : inkCount (x :: select xs 0 (last - 1) true) =
            inkCount (select xs 0 (last - 1) true) + 1 := by simp [inkCount, hx]
        rw [step, ih]
        omega
      next h =>
        rw [count_cons, ih]
        omega

theorem cut_count (xs : List Scalar) (before first last : Nat) :
    inkCount (cut xs before first last) =
      min (before + inkCount xs) last - max before first := by
  unfold cut
  rw [select_count]
  omega

private theorem cons_last (x : Scalar) (xs : List Scalar) :
    (x :: xs).getLast? = (if xs.isEmpty then some x else xs.getLast?) := by
  cases xs <;> rfl

private theorem select_edges (xs : List Scalar) (first last : Nat) (started : Bool) :
    (∀ x, (select xs first last started).head? = some x → started = false → x.ink = true) ∧
    (∀ x, (select xs first last started).getLast? = some x → x.ink = true) := by
  induction xs generalizing first last started with
  | nil => simp [select]
  | cons a xs ih =>
    cases ha : a.ink with
    | true =>
      simp only [select, ha, ↓reduceIte]
      split
      · constructor
        · intro x hx _
          simp at hx
          simpa [← hx] using ha
        · intro x hx
          rw [cons_last] at hx
          split at hx
          · simp at hx
            simpa [← hx] using ha
          · exact (ih 0 (last - 1) true).2 x hx
      · exact ih (first - 1) (last - 1) started
    | false =>
      simp only [select, ha, Bool.false_eq_true, ↓reduceIte]
      split
      next h =>
        have h' := Bool.and_eq_true_iff.mp h
        constructor
        · intro _ _ hs
          simp [hs] at h'
        · intro x hx
          have nonempty : (select xs first last started).isEmpty = false := by
            cases e : (select xs first last started).isEmpty <;> simp_all
          simp [cons_last, nonempty] at hx
          exact (ih first last started).2 x hx
      · exact ih first last started

theorem cut_edges (xs : List Scalar) (before first last : Nat) (a b : Scalar)
    (head : (cut xs before first last).head? = some a)
    (tail : (cut xs before first last).getLast? = some b) : a.ink = true ∧ b.ink = true := by
  obtain ⟨left, right⟩ := select_edges xs (first - before) (last - before) false
  exact ⟨left a head rfl, right b tail⟩

private theorem select_zero (xs : List Scalar) (first : Nat) (started : Bool) :
    select xs first 0 started = [] := by
  induction xs generalizing first with
  | nil => rfl
  | cons x xs ih => cases hx : x.ink <;> simp [select, hx, ih]

private theorem select_prefix (xs : List Scalar) (last : Nat) :
    ∃ post, xs = select xs 0 last true ++ post := by
  induction xs generalizing last with
  | nil => exact ⟨[], rfl⟩
  | cons x xs ih =>
    cases hx : x.ink with
    | true =>
      cases last with
      | zero => exact ⟨x :: xs, by simp [select_zero]⟩
      | succ n =>
        obtain ⟨post, hp⟩ := ih n
        exact ⟨post, by simpa [select, hx] using congrArg (List.cons x) hp⟩
    | false =>
      cases hs : (select xs 0 last true).isEmpty with
      | true =>
        have empty := List.isEmpty_iff.mp hs
        exact ⟨x :: xs, by simp [select, hx, empty]⟩
      | false =>
        obtain ⟨post, hp⟩ := ih last
        exact ⟨post, by simpa [select, hx, hs] using congrArg (List.cons x) hp⟩

private theorem select_interval (xs : List Scalar) (first last : Nat) :
    ∃ pre post, xs = pre ++ select xs first last false ++ post := by
  induction xs generalizing first last with
  | nil => exact ⟨[], [], rfl⟩
  | cons x xs ih =>
    cases hx : x.ink with
    | false =>
      obtain ⟨pre, post, hp⟩ := ih first last
      exact ⟨x :: pre, post, by simpa [select, hx] using congrArg (List.cons x) hp⟩
    | true =>
      by_cases h : first = 0 ∧ 0 < last
      · obtain ⟨post, hp⟩ := select_prefix xs (last - 1)
        exact ⟨[], post, by simpa [select, hx, h] using congrArg (List.cons x) hp⟩
      · obtain ⟨pre, post, hp⟩ := ih (first - 1) (last - 1)
        exact ⟨x :: pre, post, by simpa [select, hx, h] using congrArg (List.cons x) hp⟩

def bytes (xs : List Scalar) : Nat := (xs.map Scalar.width).sum

private theorem bytes_pos (xs : List Scalar) (nonempty : xs ≠ [])
    (positive : ∀ x ∈ xs, 0 < x.width) : 0 < bytes xs := by
  cases xs with
  | nil => contradiction
  | cons x xs =>
    have hx := positive x (by simp)
    simp [bytes]
    omega

-- A nonempty cut is a contiguous part, with positive byte width and both
-- boundaries inside the original text.
theorem cut_bytes (xs : List Scalar) (before first last : Nat)
    (nonempty : cut xs before first last ≠ []) (positive : ∀ x ∈ xs, 0 < x.width) :
    ∃ pre post, xs = pre ++ cut xs before first last ++ post ∧
      bytes pre < bytes (pre ++ cut xs before first last) ∧
      bytes (pre ++ cut xs before first last) ≤ bytes xs := by
  obtain ⟨pre, post, hp⟩ := select_interval xs (first - before) (last - before)
  change xs = pre ++ cut xs before first last ++ post at hp
  have hm := bytes_pos (cut xs before first last) nonempty (fun x hx => positive x (by rw [hp]; simp [hx]))
  refine ⟨pre, post, hp, ?_, ?_⟩
  · simp [bytes, List.sum_append] at hm ⊢
    omega
  · calc
      bytes (pre ++ cut xs before first last) ≤ bytes ((pre ++ cut xs before first last) ++ post) := by
        simp [bytes, List.sum_append]
      _ = bytes xs := congrArg bytes hp.symm

def partsCount : List (List Scalar) → Nat → Nat → Nat → Nat
  | [], _, _, _ => 0
  | xs :: parts, before, first, last =>
    inkCount (cut xs before first last) + partsCount parts (before + inkCount xs) first last

private theorem parts_count (parts : List (List Scalar)) (before first last : Nat) (ordered : first ≤ last) :
    partsCount parts before first last =
      min (before + (parts.map inkCount).sum) last - max before first := by
  induction parts generalizing before with
  | nil =>
    simp only [partsCount, List.map_nil, List.sum_nil, Nat.add_zero]
    omega
  | cons xs parts ih =>
    simp only [partsCount, List.map_cons, List.sum_cons]
    rw [cut_count, ih]
    omega

theorem parts_total (parts : List (List Scalar)) (first last : Nat)
    (ordered : first ≤ last) (inside : last ≤ (parts.map inkCount).sum) :
    partsCount parts 0 first last = last - first := by
  rw [parts_count parts 0 first last ordered]
  omega

def inkValues (xs : List Scalar) : List Nat := (xs.filter Scalar.ink).map Scalar.value

theorem same_ink (xs ys : List Scalar) (equal : inkValues xs = inkValues ys) (k : Nat) :
    (inkValues xs)[k]? = (inkValues ys)[k]? := by rw [equal]

end Emaki.TextPlace
