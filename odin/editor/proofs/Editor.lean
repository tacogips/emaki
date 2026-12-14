/-
  Editor.lean: selection safety of a replacement edit (Rust `EditorEngine::apply_edit`,
  Odin `engine_apply_edit`), with the restore-by-length-clamp consequence for undo/redo.

  Scope. This is a mathematical statement over lists of scalars with positive widths
  and unbounded `Nat` offsets. It does NOT cover Odin UTF-8 validation, finite
  `uint` arithmetic, allocation, history lifetimes, composition, scroll or the
  scene adapter; those are covered by tests and the bounded Quint replay.

  A text is a `List α` with a byte width `w : α → Nat` per scalar (UTF-8 widths are
  1..4). `B(xs)` is the set of prefix byte sums including 0; `IsB w xs p` says
  `p ∈ B(xs)`. `snap w xs p` is the largest member of `B(xs)` that is `≤ p`
  (and hence `≤ min p (bytes xs)`), which is what `document_clamp_char_boundary`
  computes on a scalar-boundary document.
-/

namespace Emaki.Editor

/-- Byte length of a list of scalars. -/
def bytes {α : Type} (w : α → Nat) : List α → Nat
  | []      => 0
  | x :: xs => w x + bytes w xs

/-- `IsB w xs p`: `p` is a prefix byte sum of `xs` (a scalar boundary), 0 included. -/
inductive IsB {α : Type} (w : α → Nat) : List α → Nat → Prop
  | zero (xs : List α) : IsB w xs 0
  | cons (x : α) (xs : List α) (p : Nat) : IsB w xs p → IsB w (x :: xs) (w x + p)

/-- Largest boundary at or below `p`. -/
def snap {α : Type} (w : α → Nat) : List α → Nat → Nat
  | [],      _ => 0
  | x :: xs, p => if w x ≤ p then w x + snap w xs (p - w x) else 0

/-- Every boundary lies within the text. -/
theorem isB_le_bytes {α : Type} (w : α → Nat) {xs : List α} {p : Nat}
    (h : IsB w xs p) : p ≤ bytes w xs := by
  induction h with
  | zero xs => exact Nat.zero_le _
  | cons x xs p _ ih =>
    have e : bytes w (x :: xs) = w x + bytes w xs := rfl
    omega

/-- Existence and membership: the snap is always a boundary. -/
theorem snap_isB {α : Type} (w : α → Nat) (xs : List α) :
    ∀ p, IsB w xs (snap w xs p) := by
  induction xs with
  | nil =>
    intro p
    have e : snap w ([] : List α) p = 0 := rfl
    rw [e]
    exact IsB.zero []
  | cons x xs ih =>
    intro p
    by_cases h : w x ≤ p
    · have e : snap w (x :: xs) p = w x + snap w xs (p - w x) := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_left h]
      rw [e]
      exact IsB.cons x xs _ (ih (p - w x))
    · have e : snap w (x :: xs) p = 0 := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_right h]
      rw [e]
      exact IsB.zero _

/-- The snap never exceeds the request. -/
theorem snap_le {α : Type} (w : α → Nat) (xs : List α) :
    ∀ p, snap w xs p ≤ p := by
  induction xs with
  | nil =>
    intro p
    have e : snap w ([] : List α) p = 0 := rfl
    omega
  | cons x xs ih =>
    intro p
    by_cases h : w x ≤ p
    · have e : snap w (x :: xs) p = w x + snap w xs (p - w x) := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_left h]
      have := ih (p - w x)
      omega
    · have e : snap w (x :: xs) p = 0 := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_right h]
      omega

/-- The snap never exceeds the text length. -/
theorem snap_le_bytes {α : Type} (w : α → Nat) (xs : List α) :
    ∀ p, snap w xs p ≤ bytes w xs := by
  intro p
  exact isB_le_bytes w (snap_isB w xs p)

/-- Greatestness: every boundary at or below `p` is at or below the snap. -/
theorem snap_greatest {α : Type} (w : α → Nat) (xs : List α) :
    ∀ p q, IsB w xs q → q ≤ p → q ≤ snap w xs p := by
  induction xs with
  | nil =>
    intro p q hq hqp
    have e : snap w ([] : List α) p = 0 := rfl
    cases hq with
    | zero => omega
  | cons x xs ih =>
    intro p q hq hqp
    cases hq with
    | zero => exact Nat.zero_le _
    | cons _ _ p' hp' =>
      have hle : w x ≤ p := by omega
      have e : snap w (x :: xs) p = w x + snap w xs (p - w x) := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_left hle]
      have := ih (p - w x) p' hp' (by omega)
      omega

/-- Identity on boundaries. -/
theorem snap_of_isB {α : Type} (w : α → Nat) {xs : List α} {p : Nat}
    (h : IsB w xs p) : snap w xs p = p :=
  Nat.le_antisymm (snap_le w xs p) (snap_greatest w xs p p h (Nat.le_refl p))

/-- Appending boundaries of the tail after a prefix. -/
theorem isB_append {α : Type} (w : α → Nat) (L : List α) {M : List α} {p : Nat}
    (h : IsB w M p) : IsB w (L ++ M) (bytes w L + p) := by
  induction L with
  | nil =>
    have e : bytes w ([] : List α) + p = p := by
      have : bytes w ([] : List α) = 0 := rfl
      omega
    rw [e]
    exact h
  | cons x L ih =>
    have h2 := IsB.cons x (L ++ M) _ ih
    have e : bytes w (x :: L) + p = w x + (bytes w L + p) := by
      have : bytes w (x :: L) = w x + bytes w L := rfl
      omega
    rw [e]
    exact h2

/-- The end of a prefix is a boundary of the whole text. -/
theorem isB_prefix {α : Type} (w : α → Nat) (M N : List α) :
    IsB w (M ++ N) (bytes w M) := by
  have h := isB_append w M (IsB.zero N)
  have e : bytes w M + 0 = bytes w M := Nat.add_zero _
  rw [e] at h
  exact h

/-- The end of the inserted text, `bytes L + bytes ins`, is a boundary of the new text `L ++ ins ++ R`. -/
theorem insertion_end_isB {α : Type} (w : α → Nat) (L ins R : List α) :
    IsB w (L ++ ins ++ R) (bytes w L + bytes w ins) := by
  have h := isB_append w L (isB_prefix w ins R)
  rw [List.append_assoc]
  exact h

/-- It is therefore fixed by the snap: composition mapping lands on a boundary already. -/
theorem insertion_end_fixed {α : Type} (w : α → Nat) (L ins R : List α) :
    snap w (L ++ ins ++ R) (bytes w L + bytes w ins) = bytes w L + bytes w ins :=
  snap_of_isB w (insertion_end_isB w L ins R)

/-- Clamping a boundary to the text length changes nothing. -/
theorem clamp_of_isB {α : Type} (w : α → Nat) {xs : List α} {p : Nat}
    (h : IsB w xs p) : min p (bytes w xs) = p := by
  have := isB_le_bytes w h
  omega

/--
Selection safety of a replacement. For `old = L ++ removed ++ R` and
`new = L ++ ins ++ R`, snapping any requested endpoints `a h` in `new` yields a valid
directed pair (both boundaries of `new`, both within `bytes new`), and the end of the
inserted text is already a boundary. If the old pair `(oa, oh)` is valid in `old`, then
restoring either snapshot by length clamp alone keeps the stored pair valid:
undo restores `(oa, oh)` in `old`, redo restores the snapped pair in `new`.
-/
theorem replace_selection_safe {α : Type} (w : α → Nat) (L removed ins R : List α)
    (a h oa oh : Nat)
    (hoa : IsB w (L ++ removed ++ R) oa) (hoh : IsB w (L ++ removed ++ R) oh) :
    -- valid directed pair in the new text
    IsB w (L ++ ins ++ R) (snap w (L ++ ins ++ R) a) ∧
    IsB w (L ++ ins ++ R) (snap w (L ++ ins ++ R) h) ∧
    snap w (L ++ ins ++ R) a ≤ bytes w (L ++ ins ++ R) ∧
    snap w (L ++ ins ++ R) h ≤ bytes w (L ++ ins ++ R) ∧
    -- the insertion end is already fixed
    snap w (L ++ ins ++ R) (bytes w L + bytes w ins) = bytes w L + bytes w ins ∧
    -- undo: the saved old pair survives a length clamp in the old text
    min oa (bytes w (L ++ removed ++ R)) = oa ∧
    min oh (bytes w (L ++ removed ++ R)) = oh ∧
    -- redo: the saved snapped pair survives a length clamp in the new text
    min (snap w (L ++ ins ++ R) a) (bytes w (L ++ ins ++ R)) = snap w (L ++ ins ++ R) a ∧
    min (snap w (L ++ ins ++ R) h) (bytes w (L ++ ins ++ R)) = snap w (L ++ ins ++ R) h := by
  refine ⟨snap_isB w _ a, snap_isB w _ h, snap_le_bytes w _ a, snap_le_bytes w _ h,
    insertion_end_fixed w L ins R, clamp_of_isB w hoa, clamp_of_isB w hoh,
    clamp_of_isB w (snap_isB w _ a), clamp_of_isB w (snap_isB w _ h)⟩

end Emaki.Editor
