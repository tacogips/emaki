/-! Arithmetic of odin/markup_view. Lengths are integers: 1/64 point units for columns
and thousandths of the text size for baseline shifts. -/
namespace MarkupView

inductive Align | left | center | right

/-- Mirrors `cell_pads` in table.odin. -/
def before (a : Align) (column width : Nat) : Nat :=
  match a with
  | .left => 0
  | .center => (column - width) / 2
  | .right => column - width

def after (a : Align) (column width : Nat) : Nat := (column - width) - before a column width

/-- Both pads and the cell fill the column exactly. -/
theorem pads_fill (a : Align) (c w : Nat) (h : w ≤ c) : before a c w + w + after a c w = c := by
  cases a <;> simp only [before, after] <;> omega

theorem left_starts_at_column (c w : Nat) : before .left c w = 0 := rfl

theorem right_ends_at_column (c w : Nat) (h : w ≤ c) : before .right c w + w = c := by
  simp only [before]; omega

/-- The two sides of a centred cell differ by at most one unit. -/
theorem center_is_even (c w : Nat) :
    before .center c w ≤ after .center c w ∧ after .center c w ≤ before .center c w + 1 := by
  simp only [before, after]; omega

/-- With ascent `a` and descent `d` of the row in thousandths of the text size and a line
height of 1.25, glyphs scaled by 0.65 stay inside the row when raised by 0.35 and when
lowered by 0.15. The scaled face may have a smaller ascent `a'` or descent `d'`. -/
theorem raised_fits (a a' d : Nat) (ha : a' ≤ a) (h : 15 * a + 50 * d ≤ 27500) :
    2 * (100 * 350 + 65 * a') ≤ 2 * (100 * a) + 100 * (1250 - (a + d)) := by omega

theorem lowered_fits (a d d' : Nat) (hd : d' ≤ d) (hs : a + d ≤ 1250) (h : 50 * a + 15 * d ≤ 47500) :
    2 * (100 * 150 + 65 * d') ≤ 2 * (100 * d) + 100 * (1250 - (a + d)) := by omega

/-- Rows of the shipped Helvetica face, with and without the Hiragino fallback. -/
theorem shipped_faces_fit :
    ∀ m ∈ [(771, 230), (880, 120), (880, 230)],
      15 * m.1 + 50 * m.2 ≤ 27500 ∧ m.1 + m.2 ≤ 1250 ∧ 50 * m.1 + 15 * m.2 ≤ 47500 := by decide

/-- Widths under cap `c`, with one more unit for the first `extra` capped columns. -/
def share (c : Nat) : Nat → List Nat → List Nat
  | _, [] => []
  | extra, n :: ns => if c < n ∧ 0 < extra then (c + 1) :: share c (extra - 1) ns else min n c :: share c extra ns

def capped (c : Nat) (ns : List Nat) : Nat := (ns.filter fun n => decide (c < n)).length
def level (c : Nat) (ns : List Nat) : Nat := (ns.map fun n => min n c).sum

theorem share_sum (c : Nat) (ns : List Nat) : ∀ extra, extra ≤ capped c ns → (share c extra ns).sum = level c ns + extra := by
  induction ns with
  | nil => intro e h; simp [capped] at h; simp [share, level, h]
  | cons n ns ih =>
    intro e h
    unfold share
    by_cases hc : c < n
    · simp only [capped, List.filter_cons, hc, decide_true, ite_true, List.length_cons] at h
      by_cases he : 0 < e
      · have := ih (e - 1) (by simp only [capped]; omega)
        simp only [hc, he, and_self, ite_true, List.sum_cons, this, level, List.map_cons]
        omega
      · have := ih e (by simp only [capped]; omega)
        rw [ite_eq_right (by omega)]
        simp only [List.sum_cons, this, level, List.map_cons]; omega
    · simp only [capped, List.filter_cons, hc, decide_false] at h
      have := ih e (by simpa [capped] using h)
      rw [ite_eq_right (by omega)]
      simp only [List.sum_cons, this, level, List.map_cons]; omega

/-- No column is wider than its content and none falls below the smaller of content and cap. -/
theorem share_bounds (c : Nat) (ns : List Nat) : ∀ (extra i w n : Nat), (share c extra ns)[i]? = some w → ns[i]? = some n → min n c ≤ w ∧ w ≤ n := by
  induction ns with
  | nil => intro e i w n h1 h2; simp at h2
  | cons m ns ih =>
    intro e i w n h1 h2
    unfold share at h1
    cases i with
    | zero =>
      simp at h2; subst h2
      split at h1 <;> simp at h1 <;> omega
    | succ i =>
      simp at h2
      split at h1
      · simp at h1; exact ih _ _ _ _ h1 h2
      · simp at h1; exact ih _ _ _ _ h1 h2

theorem level_step (c : Nat) (ns : List Nat) : level (c + 1) ns = level c ns + capped c ns := by
  induction ns with
  | nil => rfl
  | cons n ns ih =>
    simp only [level, capped, List.map_cons, List.sum_cons, List.filter_cons] at ih ⊢
    by_cases h : c < n
    · simp only [h, decide_true, ite_true, List.length_cons]; omega
    · simp only [h, decide_false]; simp; omega

/-- With the largest cap that fits, the columns use the pane exactly. -/
theorem share_fills (c avail : Nat) (ns : List Nat) (h1 : level c ns ≤ avail) (h2 : avail < level (c + 1) ns) :
    (share c (avail - level c ns) ns).sum = avail := by
  rw [share_sum c ns _ (by rw [level_step] at h2; omega)]; omega

end MarkupView
