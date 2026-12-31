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

/-! The one replacement that turns a committed document into a proposed one. Documents are
UTF-8 bytes and every cut is a byte offset, as in `code_ime.replacement`. -/

def continuation (b : Nat) : Bool := b / 64 == 2

def scalarStart (s : List Nat) (i : Nat) : Bool :=
  i == 0 || i == s.length || !continuation (s.getD i 0)

/-- Length of the common prefix. -/
def shared : List Nat → List Nat → Nat
  | x :: xs, y :: ys => if x = y then shared xs ys + 1 else 0
  | _, _ => 0

/-- The largest candidate at or below `k` that satisfies `ok`, or zero. -/
def back (ok : Nat → Bool) : Nat → Nat
  | 0 => 0
  | k + 1 => if ok (k + 1) then k + 1 else back ok k

def headCut (a z : List Nat) : Nat :=
  back (fun h => scalarStart a h && scalarStart z h) (shared a z)

/-- The suffix is capped so that it never overlaps the prefix, then moved to scalar starts. -/
def tailCut (a z : List Nat) : Nat :=
  back (fun t => scalarStart a (a.length - t) && scalarStart z (z.length - t))
    (min (shared a.reverse z.reverse) (min a.length z.length - headCut a z))

structure Splice where
  start : Nat
  stop : Nat
  insert : List Nat

def replacement (a z : List Nat) : Splice :=
  { start := headCut a z
    stop := a.length - tailCut a z
    insert := (z.drop (headCut a z)).take (z.length - tailCut a z - headCut a z) }

def spliced (a : List Nat) (r : Splice) : List Nat := a.take r.start ++ r.insert ++ a.drop r.stop

theorem back_le (ok : Nat → Bool) : ∀ k, back ok k ≤ k
  | 0 => Nat.le_refl 0
  | k + 1 => by
    unfold back
    split
    · exact Nat.le_refl _
    · exact Nat.le_succ_of_le (back_le ok k)

theorem back_ok (ok : Nat → Bool) (zero : ok 0 = true) : ∀ k, ok (back ok k) = true
  | 0 => zero
  | k + 1 => by
    unfold back
    split
    · assumption
    · exact back_ok ok zero k

theorem shared_le_left : ∀ a z : List Nat, shared a z ≤ a.length
  | [], z => by cases z <;> exact Nat.le_refl 0
  | _ :: _, [] => Nat.zero_le _
  | x :: xs, y :: ys => by
    unfold shared
    split
    · exact Nat.succ_le_succ (shared_le_left xs ys)
    · exact Nat.zero_le _

theorem shared_le_right : ∀ a z : List Nat, shared a z ≤ z.length
  | [], z => by cases z <;> exact Nat.zero_le _
  | _ :: _, [] => Nat.le_refl 0
  | x :: xs, y :: ys => by
    unfold shared
    split
    · exact Nat.succ_le_succ (shared_le_right xs ys)
    · exact Nat.zero_le _

theorem shared_take : ∀ (a z : List Nat) (k : Nat), k ≤ shared a z → a.take k = z.take k
  | _, _, 0, _ => by simp
  | [], z, k + 1, h => by cases z <;> exact absurd h (Nat.not_succ_le_zero k)
  | _ :: _, [], k + 1, h => absurd h (Nat.not_succ_le_zero k)
  | x :: xs, y :: ys, k + 1, h => by
    unfold shared at h
    split at h
    · rename_i same
      subst same
      simp [shared_take xs ys k (Nat.le_of_succ_le_succ h)]
    · exact absurd h (Nat.not_succ_le_zero k)

theorem shared_drop (a z : List Nat) (t : Nat) (h : t ≤ shared a.reverse z.reverse) :
    a.drop (a.length - t) = z.drop (z.length - t) := by
  have same := shared_take a.reverse z.reverse t h
  rw [List.take_reverse, List.take_reverse] at same
  exact List.reverse_inj.mp same

/-- Both cuts are ordered inside both documents. -/
theorem cuts_ordered (a z : List Nat) :
    headCut a z + tailCut a z ≤ a.length ∧ headCut a z + tailCut a z ≤ z.length := by
  have head : headCut a z ≤ shared a z := back_le _ _
  have left := shared_le_left a z
  have right := shared_le_right a z
  have tail : tailCut a z ≤ min (shared a.reverse z.reverse) (min a.length z.length - headCut a z) :=
    back_le _ _
  omega

/-- Both cuts fall on scalar starts of both documents. -/
theorem cuts_on_scalar_starts (a z : List Nat) :
    scalarStart a (replacement a z).start = true ∧ scalarStart z (replacement a z).start = true ∧
      scalarStart a (replacement a z).stop = true ∧
      scalarStart z (z.length - tailCut a z) = true := by
  have head := back_ok (fun h => scalarStart a h && scalarStart z h) (by simp [scalarStart])
    (shared a z)
  have tail := back_ok
    (fun t => scalarStart a (a.length - t) && scalarStart z (z.length - t)) (by simp [scalarStart])
    (min (shared a.reverse z.reverse) (min a.length z.length - headCut a z))
  simp only [Bool.and_eq_true] at head tail
  exact ⟨head.1, head.2, tail.1, tail.2⟩

/-- Splicing the replacement into the committed bytes rebuilds the proposed bytes exactly, so a
valid UTF-8 proposal gives a valid UTF-8 document. -/
theorem replacement_reconstructs (a z : List Nat) : spliced a (replacement a z) = z := by
  have ordered := cuts_ordered a z
  have head : a.take (headCut a z) = z.take (headCut a z) := shared_take a z _ (back_le _ _)
  have tail : a.drop (a.length - tailCut a z) = z.drop (z.length - tailCut a z) := by
    apply shared_drop
    have capped : tailCut a z ≤
        min (shared a.reverse z.reverse) (min a.length z.length - headCut a z) := back_le _ _
    omega
  show a.take (headCut a z) ++ (z.drop (headCut a z)).take (z.length - tailCut a z - headCut a z)
    ++ a.drop (a.length - tailCut a z) = z
  rw [head, tail, ← List.take_add]
  have whole : headCut a z + (z.length - tailCut a z - headCut a z) = z.length - tailCut a z := by
    omega
  rw [whole, List.take_append_drop]

/-! Settlement under the undo byte budget. An entry is charged 128 bytes plus the removed and
the inserted bytes of its one replacement.
The history keeps the newest entries that fit and refuses a change whose own entry does not. -/

def charge (changed : Nat) : Nat := 128 + changed

/-- Bytes that the replacement removes and inserts. -/
def changed (a z : List Nat) : Nat :=
  ((replacement a z).stop - (replacement a z).start) + (replacement a z).insert.length

/-- The charge never exceeds the one of two whole documents, so no undo step is lost. -/
theorem changed_le (a z : List Nat) : changed a z ≤ a.length + z.length := by
  simp only [changed, replacement, List.length_take, List.length_drop]
  omega

/-- The newest-first entries that fit the budget. -/
def keep {β : Type} (cost : β → Nat) : Nat → List β → List β
  | _, [] => []
  | budget, e :: es => if cost e ≤ budget then e :: keep cost (budget - cost e) es else []

structure Budgeted (α : Type) where
  committed : α
  preview : Option α
  undo : List (α × α)
  redo : List (α × α)
  effects : Nat

def cost {α : Type} (size : α → α → Nat) (e : α × α) : Nat := charge (size e.1 e.2)

def settleIn {α : Type} [DecidableEq α] (budget : Nat) (size : α → α → Nat) (d : Budgeted α) :
    Budgeted α :=
  match d.preview with
  | none => d
  | some x =>
    if x = d.committed then { d with preview := none, effects := d.effects + 1 }
    else if charge (size d.committed x) ≤ budget then
      { committed := x, preview := none, undo := keep (cost size) budget ((d.committed, x) :: d.undo),
        redo := [], effects := d.effects + 1 }
    else d

/-- A change that cannot be undone is refused with the preview, both histories and the effect
count as they were, so a later attempt or a cancellation starts from the same state. -/
theorem refusal_preserves {α : Type} [DecidableEq α] (budget : Nat) (size : α → α → Nat)
    (d : Budgeted α) (x : α) (shown : d.preview = some x) (differs : x ≠ d.committed)
    (over : budget < charge (size d.committed x)) : settleIn budget size d = d := by
  have not_fit : ¬ charge (size d.committed x) ≤ budget := by omega
  simp [settleIn, shown, differs, not_fit]

/-- An accepted change keeps its own entry newest; only older ones can be evicted. -/
theorem accepted_retains_newest {α : Type} [DecidableEq α] (budget : Nat) (size : α → α → Nat)
    (d : Budgeted α) (x : α) (shown : d.preview = some x) (differs : x ≠ d.committed)
    (fits : charge (size d.committed x) ≤ budget) :
    (settleIn budget size d).committed = x ∧ (settleIn budget size d).preview = none ∧
      (settleIn budget size d).effects = d.effects + 1 ∧
      (settleIn budget size d).undo =
        (d.committed, x) ::
          keep (cost size) (budget - charge (size d.committed x)) d.undo := by
  simp [settleIn, shown, differs, fits, keep, cost]

theorem keep_is_prefix {β : Type} (size : β → Nat) :
    ∀ (budget : Nat) (es : List β), keep size budget es <+: es
  | _, [] => List.prefix_refl []
  | budget, e :: es => by
    unfold keep
    split
    · exact List.cons_prefix_cons.mpr ⟨rfl, keep_is_prefix size _ es⟩
    · exact List.nil_prefix

theorem equal_adds_no_history {α : Type} [DecidableEq α] (budget : Nat) (size : α → α → Nat)
    (d : Budgeted α) (shown : d.preview = some d.committed) :
    (settleIn budget size d).undo = d.undo ∧ (settleIn budget size d).redo = d.redo ∧
      (settleIn budget size d).preview = none := by
  simp [settleIn, shown]

end Emaki.Workspace.CodeIme
