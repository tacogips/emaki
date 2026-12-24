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

end MarkupView
