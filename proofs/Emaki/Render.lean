import Emaki.Screen

/-
What the renderer is given: the text of a row, its style runs, and the difference between two
frames. Mirrored by `src/term/render.ts`.

The GPU is outside this model. What is proved is the data handed to it: applying a frame's edit to
the previous frame gives exactly the new frame, style runs cover the text without gaps, and columns
map to text offsets monotonically.
-/
namespace Emaki.Render

/-! ## Frame difference -/

section Diff
variable {α : Type} [DecidableEq α]

/-- Length of the longest common prefix. -/
def commonPrefix : List α → List α → Nat
  | a :: as, b :: bs => if a = b then commonPrefix as bs + 1 else 0
  | _, _ => 0

/-- One frame's edit to a list of lines: drop `trimmed` lines from the front (they left the
    scrollback), keep `head` lines, replace the middle with `insert`, keep the last `tail` lines. -/
structure Edit (α : Type) where
  trimmed : Nat
  head : Nat
  tail : Nat
  insert : List α

def diff (old new : List α) (trimmed : Nat) : Edit α :=
  let o := old.drop trimmed
  let head := commonPrefix o new
  let tail := commonPrefix (o.drop head).reverse (new.drop head).reverse
  { trimmed, head, tail, insert := (new.drop head).take (new.length - head - tail) }

def apply (old : List α) (e : Edit α) : List α :=
  let o := old.drop e.trimmed
  o.take e.head ++ e.insert ++ o.drop (o.length - e.tail)

theorem commonPrefix_le_left (a b : List α) : commonPrefix a b ≤ a.length := by
  induction a generalizing b with
  | nil => simp [commonPrefix]
  | cons x xs ih =>
    cases b with
    | nil => simp [commonPrefix]
    | cons y ys =>
      simp only [commonPrefix]; split
      · have := ih ys; simp only [List.length_cons]; omega
      · omega

theorem commonPrefix_le_right (a b : List α) : commonPrefix a b ≤ b.length := by
  induction a generalizing b with
  | nil => simp [commonPrefix]
  | cons x xs ih =>
    cases b with
    | nil => simp [commonPrefix]
    | cons y ys =>
      simp only [commonPrefix]; split
      · have := ih ys; simp only [List.length_cons]; omega
      · omega

theorem take_commonPrefix (a b : List α) : a.take (commonPrefix a b) = b.take (commonPrefix a b) := by
  induction a generalizing b with
  | nil => simp [commonPrefix]
  | cons x xs ih =>
    cases b with
    | nil => simp [commonPrefix]
    | cons y ys =>
      simp only [commonPrefix]; split
      · rename_i h; subst h; simp [ih ys]
      · simp

/-- The common prefix is maximal: the lines right after it differ (or one list ends). -/
theorem commonPrefix_maximal (a b : List α) (x y : α)
    (hx : a[commonPrefix a b]? = some x) (hy : b[commonPrefix a b]? = some y) : x ≠ y := by
  induction a generalizing b with
  | nil => simp at hx
  | cons u us ih =>
    cases b with
    | nil => simp at hy
    | cons v vs =>
      simp only [commonPrefix] at hx hy
      split at hx
      · rename_i h
        simp only [h, ↓reduceIte, List.getElem?_cons_succ] at hx hy
        exact ih vs hx hy
      · rename_i h
        simp only [h, ↓reduceIte, List.getElem?_cons_zero, Option.some.injEq] at hx hy
        subst hx; subst hy; exact h

/-- Applying the edit computed for a frame to the previous frame yields the new frame. -/
theorem apply_diff (old new : List α) (trimmed : Nat) : apply old (diff old new trimmed) = new := by
  simp only [apply, diff]
  generalize old.drop trimmed = o
  generalize hp : commonPrefix o new = p
  generalize hq : commonPrefix (o.drop p).reverse (new.drop p).reverse = q
  have hq1 : q ≤ (o.drop p).length := by
    have := commonPrefix_le_left (o.drop p).reverse (new.drop p).reverse
    rw [hq, List.length_reverse] at this; exact this
  have hq2 : q ≤ (new.drop p).length := by
    have := commonPrefix_le_right (o.drop p).reverse (new.drop p).reverse
    rw [hq, List.length_reverse] at this; exact this
  have hsuffix : (o.drop p).drop ((o.drop p).length - q) = (new.drop p).drop ((new.drop p).length - q) := by
    have := take_commonPrefix (o.drop p).reverse (new.drop p).reverse
    rw [hq, List.take_reverse, List.take_reverse] at this
    exact List.reverse_inj.mp this
  have hprefix : o.take p = new.take p := by rw [← hp]; exact take_commonPrefix o new
  have hlen : new.length - p - q = (new.drop p).length - q := by simp [List.length_drop]
  have hp1 : p ≤ o.length := by rw [← hp]; exact commonPrefix_le_left o new
  have htail : o.drop (o.length - q) = (o.drop p).drop ((o.drop p).length - q) := by
    rw [List.drop_drop]
    simp only [List.length_drop] at hq1 ⊢
    congr 1
    omega
  rw [htail, hsuffix, hprefix, hlen, List.append_assoc, List.take_append_drop, List.take_append_drop]

end Diff

/-! ## Row text and style runs -/

/-- UTF-16 code units of a code point. -/
def units (cp : Nat) : Nat := if cp < 0x10000 then 1 else 2

/-- The visible style of a cell: colours and attributes without the width bits. -/
structure Style where
  fg : Nat
  bg : Nat
  flags : Nat
  deriving DecidableEq, Repr

def styleOf (c : Cell) : Style := { fg := c.fg, bg := c.bg, flags := c.flags % flagWide }

/-- A blank cell with nothing to show; such cells are trimmed from the end of a row. -/
def plainBlank (c : Cell) : Bool := c.cp == 0 && c.bg == 0 && c.flags == 0

/-- Number of leading cells to draw: everything up to the last cell that shows something,
    but at least `minCols` (so the cursor has a position). -/
def keptCols (cs : List Cell) (minCols : Nat) : Nat :=
  max (min minCols cs.length) (cs.length - (cs.reverse.takeWhile plainBlank).length)

/-- Text contribution of each drawn cell: its UTF-16 length and style. The second half of a
    double-width character contributes nothing. -/
def segments (cs : List Cell) : List (Nat × Style) :=
  (cs.filter fun c => !isTrail c).map fun c => (units c.cp, styleOf c)

/-- Merge neighbouring segments of equal style. -/
def merge : List (Nat × Style) → List (Nat × Style)
  | [] => []
  | (n, s) :: rest =>
    match merge rest with
    | (m, t) :: tail => if s = t then (n + m, t) :: tail else (n, s) :: (m, t) :: tail
    | [] => [(n, s)]

def total (segs : List (Nat × Style)) : Nat := (segs.map (·.1)).sum

/-- Text offset (UTF-16) of column `col`. -/
def offsetOfCol (cs : List Cell) (col : Nat) : Nat := total (segments (cs.take col))

/-- Style runs of the first `n` columns, as lengths in text order. -/
def runs (cs : List Cell) (n : Nat) : List (Nat × Style) := merge (segments (cs.take n))

/-- Merging keeps the total length: the runs cover the text exactly. -/
theorem total_merge (segs : List (Nat × Style)) : total (merge segs) = total segs := by
  induction segs with
  | nil => rfl
  | cons seg rest ih =>
    obtain ⟨n, s⟩ := seg
    unfold merge
    split
    · rename_i m t tail heq
      rw [heq] at ih
      split
      · simp only [total, List.map_cons, List.sum_cons] at ih ⊢; omega
      · simp only [total, List.map_cons, List.sum_cons] at ih ⊢; omega
    · rename_i heq
      rw [heq] at ih
      simp only [total, List.map_cons, List.sum_cons] at ih ⊢; omega

/-- Neighbouring runs have different styles: no run could be merged further. -/
theorem merge_distinct (segs : List (Nat × Style)) :
    ∀ a b tail, merge segs = a :: b :: tail → a.2 ≠ b.2 := by
  induction segs with
  | nil => intro a b tail h; simp [merge] at h
  | cons seg rest ih =>
    obtain ⟨n, s⟩ := seg
    intro a b tail h
    unfold merge at h
    split at h
    · rename_i m t tl heq
      split at h
      · simp only [List.cons.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        exact ih (m, t) b tail heq
      · rename_i hne
        simp only [List.cons.injEq] at h
        obtain ⟨rfl, rfl, rfl⟩ := h
        exact hne
    · simp at h

/-- The runs of a row add up to the length of its text. -/
theorem runs_total (cs : List Cell) (n : Nat) : total (runs cs n) = offsetOfCol cs n := total_merge _

theorem total_append (a b : List (Nat × Style)) : total (a ++ b) = total a + total b := by
  simp [total, List.map_append, List.sum_append]

/-- Columns map to text offsets monotonically, so a cursor column always has an offset inside
    the text of the columns kept. -/
theorem offsetOfCol_mono (cs : List Cell) {a b : Nat} (h : a ≤ b) : offsetOfCol cs a ≤ offsetOfCol cs b := by
  obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le h
  simp only [offsetOfCol, segments]
  rw [List.take_add, List.filter_append, List.map_append, total_append]
  omega

theorem keptCols_le (cs : List Cell) (minCols : Nat) : keptCols cs minCols ≤ cs.length := by
  unfold keptCols; omega

theorem keptCols_ge (cs : List Cell) (minCols : Nat) : min minCols cs.length ≤ keptCols cs minCols := by
  unfold keptCols; omega

end Emaki.Render
