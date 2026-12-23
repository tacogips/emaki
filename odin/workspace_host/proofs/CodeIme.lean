/-! Code pane text session decisions. See ../code-ime.md.

Native observations are assumptions here. The caller reports whether a
publication is attached and whether a pin is held. UTF-16 widths of the
document scalars are inputs. -/
namespace Emaki.Workspace.CodeIme

structure Owner where
  publication : Nat
  revoked : Bool
  pinned : Bool
  bound : Bool

def admits (o : Owner) (scope : Nat) : Prop :=
  o.bound = true ∧ o.revoked = false ∧ scope = o.publication

def revoke (o : Owner) : Owner := { o with revoked := true }

def unwind (o : Owner) : Owner :=
  { o with pinned := false, bound := o.bound && !o.revoked }

def publish (o : Owner) : Owner :=
  { o with publication := o.publication + 1, revoked := false, bound := true }

theorem exclusive_admission (o : Owner) (a b : Nat) (ha : admits o a) (hb : admits o b) :
    a = b :=
  ha.2.2.trans hb.2.2.symm

theorem revoked_refuses (o : Owner) (scope : Nat) : ¬ admits (revoke o) scope := by
  intro h
  exact Bool.noConfusion h.2.1

theorem revoked_through_unwind (o : Owner) (scope : Nat) :
    ¬ admits (unwind (revoke o)) scope := by
  intro h
  exact Bool.noConfusion h.2.1

theorem stale_publication_refuses (o : Owner) : ¬ admits (publish o) o.publication := by
  intro h
  have same : o.publication = o.publication + 1 := h.2.2
  omega

def total : List Nat → Nat
  | [] => 0
  | x :: xs => x + total xs

/-- The scalar index at a UTF-16 offset. Offsets inside a scalar have none. -/
def scalarAt : List Nat → Nat → Option Nat
  | _, 0 => some 0
  | [], _ + 1 => none
  | x :: xs, u + 1 =>
    if x ≤ u + 1 then (scalarAt xs (u + 1 - x)).map (· + 1) else none

theorem conversion_exact :
    ∀ (w : List Nat) (u k : Nat), scalarAt w u = some k → total (w.take k) = u
  | w, 0, k, h => by
    have first : scalarAt w 0 = some 0 := by
      cases w <;> rfl
    have zero : k = 0 := Option.some.inj (h.symm.trans first)
    subst zero
    rfl
  | [], _ + 1, _, h => nomatch h
  | x :: xs, u + 1, k, h => by
    have unfolded :
        (if x ≤ u + 1 then (scalarAt xs (u + 1 - x)).map (· + 1) else none) = some k := h
    by_cases fits : x ≤ u + 1
    · cases found : scalarAt xs (u + 1 - x) with
      | none =>
        rw [found] at unfolded
        simp [fits] at unfolded
      | some j =>
        rw [found] at unfolded
        simp [fits] at unfolded
        subst unfolded
        have rest := conversion_exact xs (u + 1 - x) j found
        show x + total (xs.take j) = u + 1
        omega
    · simp [fits] at unfolded

theorem total_take_le : ∀ (w : List Nat) (k : Nat), total (w.take k) ≤ total w
  | [], k => by
    cases k <;> exact Nat.le_refl _
  | _ :: _, 0 => Nat.zero_le _
  | x :: xs, k + 1 => Nat.add_le_add_left (total_take_le xs k) x

theorem conversion_bounded (w : List Nat) (u k : Nat) (h : scalarAt w u = some k) :
    u ≤ total w := by
  have exact_units := conversion_exact w u k h
  have bound := total_take_le w k
  omega

theorem surrogate_interior_refused : scalarAt [2] 1 = none := rfl

structure Doc (α : Type) where
  committed : α
  preview : Option α
  history : List α

def propose {α : Type} (d : Doc α) (x : α) : Doc α := { d with preview := some x }

def rollback {α : Type} (d : Doc α) : Doc α := { d with preview := none }

def settle {α : Type} [DecidableEq α] (d : Doc α) : Doc α :=
  match d.preview with
  | none => d
  | some x =>
    if x = d.committed then { d with preview := none }
    else { committed := x, preview := none, history := d.committed :: d.history }

theorem rollback_restores {α : Type} (d : Doc α) (x y : α) :
    rollback (propose (propose d x) y) = rollback d := rfl

theorem settle_once {α : Type} [DecidableEq α] (d : Doc α) :
    settle (settle d) = settle d := by
  cases d with
  | mk committed preview history =>
    cases preview with
    | none => rfl
    | some x =>
      by_cases same : x = committed
      · simp [settle, same]
      · simp [settle, same]

theorem at_most_one_entry {α : Type} [DecidableEq α] (d : Doc α) :
    (settle d).history.length ≤ d.history.length + 1 := by
  cases d with
  | mk committed preview history =>
    cases preview with
    | none => exact Nat.le_succ _
    | some x =>
      by_cases same : x = committed
      · simp [settle, same]
      · simp [settle, same]

/-! Marked bytes on one visible row. Both ranges are half open document bytes.
Shaping, clipping and native delivery are observed separately. -/

def markSpan (present : Bool) (markFrom markTo rowFrom rowTo : Nat) : Option (Nat × Nat) :=
  if present = true ∧ max markFrom rowFrom < min markTo rowTo then
    some (max markFrom rowFrom - rowFrom, min markTo rowTo - rowFrom)
  else
    none

def covers : Option (Nat × Nat) → Nat → Prop
  | none, _ => False
  | some (lo, hi), i => lo ≤ i ∧ i < hi

theorem mark_span_exact (present : Bool) (markFrom markTo rowFrom rowTo i : Nat) :
    covers (markSpan present markFrom markTo rowFrom rowTo) i ↔
      present = true ∧ (markFrom ≤ rowFrom + i ∧ rowFrom + i < markTo) ∧
        (rowFrom ≤ rowFrom + i ∧ rowFrom + i < rowTo) := by
  unfold markSpan
  split
  · rename_i h
    obtain ⟨shown, overlap⟩ := h
    simp only [covers]
    constructor
    · intro inside
      have low := inside.1
      have high := inside.2
      exact ⟨shown, ⟨by omega, by omega⟩, ⟨by omega, by omega⟩⟩
    · intro claimed
      have marked := claimed.2.1
      have row := claimed.2.2
      exact ⟨by omega, by omega⟩
  · rename_i h
    simp only [covers]
    constructor
    · intro impossible
      exact impossible.elim
    · intro claimed
      have marked := claimed.2.1
      have row := claimed.2.2
      exact absurd ⟨claimed.1, by omega⟩ h

/-- A span is nonempty, its subtractions are safe and it rebuilds the row's
document bytes without leaving either interval. -/
theorem mark_span_rebuilds (present : Bool) (markFrom markTo rowFrom rowTo lo hi : Nat)
    (h : markSpan present markFrom markTo rowFrom rowTo = some (lo, hi)) :
    lo < hi ∧ rowFrom ≤ max markFrom rowFrom ∧ rowFrom ≤ min markTo rowTo ∧
      rowFrom + lo = max markFrom rowFrom ∧ rowFrom + hi = min markTo rowTo := by
  unfold markSpan at h
  split at h
  · rename_i inside
    obtain ⟨_, overlap⟩ := inside
    injection h with pair
    injection pair with first second
    omega
  · cases h

theorem mark_span_bounded (present : Bool) (markFrom markTo rowFrom rowTo lo hi limit : Nat)
    (h : markSpan present markFrom markTo rowFrom rowTo = some (lo, hi))
    (bounded : rowTo ≤ limit) : rowFrom + hi ≤ limit := by
  have rebuilt := mark_span_rebuilds present markFrom markTo rowFrom rowTo lo hi h
  omega

theorem absent_mark_has_no_span (markFrom markTo rowFrom rowTo : Nat) :
    markSpan false markFrom markTo rowFrom rowTo = none := by
  simp [markSpan]

theorem touching_mark_has_no_span (markFrom edge rowTo : Nat) :
    markSpan true markFrom edge edge rowTo = none := by
  unfold markSpan
  split
  · rename_i h
    obtain ⟨_, overlap⟩ := h
    exfalso
    omega
  · rfl

end Emaki.Workspace.CodeIme
