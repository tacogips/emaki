/-
  odin/pdf_embed proofs: integer rules of the crop mapping.

  A clamped coordinate q in [0, 10000] maps to `a + q * (b - a) / 10000` for the crop edges
  a <= b <= 10000. The theorems cover endpoints, monotonicity, containment and the product
  bound. They also cover ordered drag corners and the index rule for local pages.

  Outside the theorems and covered by native tests: binary32 rounding in
  page.norm_pt_from_local, clipping, text extraction and image hits.
  No axioms, `sorry` or `native_decide`.
-/

namespace Emaki.PdfEmbed

def cropAxis (q a b : Nat) : Nat := a + q * (b - a) / 10000

theorem cropAxis_zero (a b : Nat) : cropAxis 0 a b = a := by
  simp [cropAxis]

theorem cropAxis_end {a b : Nat} (h : a ≤ b) : cropAxis 10000 a b = b := by
  unfold cropAxis
  omega

theorem cropAxis_mono {q1 q2 : Nat} (a b : Nat) (h : q1 ≤ q2) :
    cropAxis q1 a b ≤ cropAxis q2 a b := by
  have h1 : q1 * (b - a) / 10000 ≤ q2 * (b - a) / 10000 :=
    Nat.div_le_div_right (Nat.mul_le_mul_right (b - a) h)
  unfold cropAxis
  omega

theorem cropAxis_contained {q a b : Nat} (hq : q ≤ 10000) (hab : a ≤ b) :
    a ≤ cropAxis q a b ∧ cropAxis q a b ≤ b := by
  have h1 : q * (b - a) / 10000 ≤ 10000 * (b - a) / 10000 :=
    Nat.div_le_div_right (Nat.mul_le_mul_right (b - a) hq)
  unfold cropAxis
  omega

theorem product_bound {q a b : Nat} (hq : q ≤ 10000) (hb : b ≤ 10000) :
    q * (b - a) ≤ 100000000 :=
  Nat.le_trans (Nat.mul_le_mul hq (show b - a ≤ 10000 by omega)) (by decide)

theorem drag_ordered (x1 x2 : Nat) : min x1 x2 ≤ max x1 x2 := by
  omega

theorem drag_bounded {x1 x2 lo hi : Nat} (h1 : lo ≤ x1 ∧ x1 ≤ hi) (h2 : lo ≤ x2 ∧ x2 ≤ hi) :
    lo ≤ min x1 x2 ∧ max x1 x2 ≤ hi := by
  omega

theorem range_index {lo hi i : Nat} (hi32 : hi ≤ 4294967295) (h : i < hi - lo) :
    lo + i < hi ∧ lo + i ≤ 4294967295 := by
  omega

/-- Running minimum and maximum of one axis of a polygon, folded from a start value. -/
def minL : List Nat → Nat → Nat
  | [], m => m
  | x :: xs, m => minL xs (min m x)

def maxL : List Nat → Nat → Nat
  | [], m => m
  | x :: xs, m => maxL xs (max m x)

theorem minL_le {B : Nat} (xs : List Nat) :
    ∀ m, m ≤ B → (∀ x ∈ xs, x ≤ B) → minL xs m ≤ B := by
  induction xs with
  | nil => intro m hm _; simpa [minL] using hm
  | cons x xs ih =>
    intro m hm hx
    simp only [minL]
    have hx0 : x ≤ B := hx x (by simp)
    exact ih _ (by omega) (fun y hy => hx y (List.mem_cons_of_mem x hy))

theorem maxL_ge {L : Nat} (xs : List Nat) :
    ∀ m, L ≤ m → (∀ x ∈ xs, L ≤ x) → L ≤ maxL xs m := by
  induction xs with
  | nil => intro m hm _; simpa [maxL] using hm
  | cons x xs ih =>
    intro m hm hx
    simp only [maxL]
    have hx0 : L ≤ x := hx x (by simp)
    exact ih _ (by omega) (fun y hy => hx y (List.mem_cons_of_mem x hy))

theorem maxL_le {B : Nat} (xs : List Nat) :
    ∀ m, m ≤ B → (∀ x ∈ xs, x ≤ B) → maxL xs m ≤ B := by
  induction xs with
  | nil => intro m hm _; simpa [maxL] using hm
  | cons x xs ih =>
    intro m hm hx
    simp only [maxL]
    have hx0 : x ≤ B := hx x (by simp)
    exact ih _ (by omega) (fun y hy => hx y (List.mem_cons_of_mem x hy))

/-- A nonempty polygon axis in [0, 10000] has its extrema inside [0, 10000]. -/
theorem polygon_extrema_inside (x : Nat) (xs : List Nat)
    (h : ∀ v ∈ x :: xs, v ≤ 10000) :
    minL xs x ≤ 10000 ∧ maxL xs x ≤ 10000 :=
  ⟨minL_le xs x (h x (by simp)) (fun v hv => h v (List.mem_cons_of_mem x hv)),
   maxL_le xs x (h x (by simp)) (fun v hv => h v (List.mem_cons_of_mem x hv))⟩

/-- A nonzero signed area (twice the area, an integer) has positive absolute area. -/
theorem fallback_area_pos (s : Int) (h : s ≠ 0) : 0 < s.natAbs := by
  omega

/-- Ordered drag corners of both axes stay inside the same page box. -/
theorem drag_corners_inside {x1 y1 x2 y2 B : Nat}
    (hx1 : x1 ≤ B) (hx2 : x2 ≤ B) (hy1 : y1 ≤ B) (hy2 : y2 ≤ B) :
    min x1 x2 ≤ B ∧ max x1 x2 ≤ B ∧ min y1 y2 ≤ B ∧ max y1 y2 ≤ B := by
  omega

/-- Both axes of a nonempty accepted polygon have their extrema inside [0, 10000]. -/
theorem polygon_both_axes_inside (p : Nat × Nat) (ps : List (Nat × Nat))
    (h : ∀ v ∈ p :: ps, v.1 ≤ 10000 ∧ v.2 ≤ 10000) :
    (minL (ps.map Prod.fst) p.1 ≤ 10000 ∧ maxL (ps.map Prod.fst) p.1 ≤ 10000) ∧
    (minL (ps.map Prod.snd) p.2 ≤ 10000 ∧ maxL (ps.map Prod.snd) p.2 ≤ 10000) := by
  have hx : ∀ v ∈ p.1 :: ps.map Prod.fst, v ≤ 10000 := by
    intro v hv
    simp only [List.mem_cons, List.mem_map] at hv
    rcases hv with hv | ⟨q, hq, hqv⟩
    · rw [hv]; exact (h p (by simp)).1
    · rw [← hqv]; exact (h q (List.mem_cons_of_mem p hq)).1
  have hy : ∀ v ∈ p.2 :: ps.map Prod.snd, v ≤ 10000 := by
    intro v hv
    simp only [List.mem_cons, List.mem_map] at hv
    rcases hv with hv | ⟨q, hq, hqv⟩
    · rw [hv]; exact (h p (by simp)).2
    · rw [← hqv]; exact (h q (List.mem_cons_of_mem p hq)).2
  exact ⟨polygon_extrema_inside p.1 (ps.map Prod.fst) hx,
         polygon_extrema_inside p.2 (ps.map Prod.snd) hy⟩

/-- Twice the signed area of the axis-aligned rectangle spanned by two drag corners. -/
def twiceArea (x0 y0 x1 y1 : Int) : Int := (x1 - x0) * (y1 - y0)

/-- Distinct corners on both axes give a positive fallback area. -/
theorem fallback_rect_area_pos {x0 y0 x1 y1 : Int} (hx : x0 ≠ x1) (hy : y0 ≠ y1) :
    0 < (twiceArea x0 y0 x1 y1).natAbs := by
  apply fallback_area_pos
  unfold twiceArea
  intro h0
  rcases Int.mul_eq_zero.mp h0 with h | h
  · omega
  · omega

/-- A crop edge value fits the u16 field of a normalized point. -/
theorem cropAxis_fits_u16 {q a b : Nat} (hq : q ≤ 10000) (hab : a ≤ b) (hb : b ≤ 10000) :
    cropAxis q a b < 65536 := by
  have h := (cropAxis_contained hq hab).2
  omega

/-- Absolute page of a local index in a range clamped to the page count, as a natural number. -/
def absRef (count start stop idx : Nat) : Option Nat :=
  if idx < min stop count - min start (min stop count) then
    some (min start (min stop count) + idx)
  else none

theorem absRef_in_range {count start stop idx v : Nat} (hc : count ≤ 4294967295)
    (h : absRef count start stop idx = some v) :
    v < min stop count ∧ v ≤ 4294967295 := by
  unfold absRef at h
  split at h
  · have hv : min start (min stop count) + idx = v := Option.some.inj h
    omega
  · cases h

end Emaki.PdfEmbed
