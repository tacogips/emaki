/-
  Verified.lean: integer facts behind `odin/page`.

  Scope. Universal statements about natural numbers:
    * pixel projection of normalized rectangles (`px_axis_low` / `px_axis_high` in coords.odin),
    * the u16 x u32 intermediate bound and result narrowing,
    * the six-byte `Q.RRRR` formatting digits,
    * closed-interval overlap, which is what an inclusive rectangle/lasso hit reduces to,
    * the interval merge step used by selection,
    * straight-alpha conversion of premultiplied RGBA8 bytes.
  Not covered here (tested independently in the Odin suite): float parsing and snapping, the
  Odin code generation, allocation and ownership, UTF-8 handling and general polygon predicates.
  No `sorry`, no admits, no added axioms.
-/

namespace Emaki.Page

/-! ## Projection of one axis, scale 10000 -/

/-- Low edge: `floor (a * d / 10000)`. -/
def lo (a d : Nat) : Nat := a * d / 10000

/-- High edge: `min d (ceil (b * d / 10000))`, with the ceiling written `(b*d + 9999) / 10000`. -/
def hi (b d : Nat) : Nat := min d ((b * d + 9999) / 10000)

/-- The projected low edge never exceeds the exact position. -/
theorem lo_mul_le (a d : Nat) : lo a d * 10000 ≤ a * d := by
  unfold lo
  omega

/-- The projected high edge covers the exact position (for a high edge at most the scale). -/
theorem le_hi_mul (b d : Nat) (hb : b ≤ 10000) : b * d ≤ hi b d * 10000 := by
  unfold hi
  have h2 : b * d ≤ 10000 * d := Nat.mul_le_mul_right d hb
  omega

/-- The high edge never exceeds the pixel extent. -/
theorem hi_le (b d : Nat) : hi b d ≤ d := by
  unfold hi
  omega

/-- For a well-formed pair `a ≤ b ≤ 10000` the projection is ordered and inside the extent. -/
theorem lo_le_hi {a b d : Nat} (hab : a ≤ b) (hb : b ≤ 10000) : lo a d ≤ hi b d := by
  unfold lo hi
  have h1 : a * d ≤ b * d := Nat.mul_le_mul_right d hab
  have h2 : b * d ≤ 10000 * d := Nat.mul_le_mul_right d hb
  omega

/-- Positive width on a positive extent projects to at least one pixel. -/
theorem lo_lt_hi {a b d : Nat} (hab : a < b) (hb : b ≤ 10000) (hd : 0 < d) :
    lo a d < hi b d := by
  unfold lo hi
  have hab' : a + 1 ≤ b := by omega
  have h1 : (a + 1) * d ≤ b * d := Nat.mul_le_mul_right d hab'
  have e : (a + 1) * d = a * d + d := by rw [Nat.add_mul, Nat.one_mul]
  have h2 : b * d ≤ 10000 * d := Nat.mul_le_mul_right d hb
  omega

/-- Both edges together cover the exact interval `[a*d, b*d]` measured in 1/10000 pixels. -/
theorem axis_covers {a b d : Nat} (hb : b ≤ 10000) :
    lo a d * 10000 ≤ a * d ∧ b * d ≤ hi b d * 10000 :=
  ⟨lo_mul_le a d, le_hi_mul b d hb⟩

/-! ## Rectangles -/

structure Rect where
  x0 : Nat
  y0 : Nat
  x1 : Nat
  y1 : Nat

/-- Ordered endpoints, both highs at most the scale. -/
def Rect.wf (r : Rect) : Prop :=
  r.x0 ≤ r.x1 ∧ r.y0 ≤ r.y1 ∧ r.x1 ≤ 10000 ∧ r.y1 ≤ 10000

/-- Positive area: both comparisons strict, both highs at most the scale. -/
def Rect.pos (r : Rect) : Prop :=
  r.x0 < r.x1 ∧ r.y0 < r.y1 ∧ r.x1 ≤ 10000 ∧ r.y1 ≤ 10000

/-- `norm_rect_to_px` over unbounded naturals. -/
def project (r : Rect) (w h : Nat) : Rect :=
  { x0 := lo r.x0 w, y0 := lo r.y0 h, x1 := hi r.x1 w, y1 := hi r.y1 h }

/-- A well-formed rectangle projects to an ordered rectangle inside the surface. -/
theorem project_in_bounds (r : Rect) (w h : Nat) (hr : r.wf) :
    (project r w h).x0 ≤ (project r w h).x1 ∧
    (project r w h).y0 ≤ (project r w h).y1 ∧
    (project r w h).x1 ≤ w ∧
    (project r w h).y1 ≤ h := by
  unfold Rect.wf at hr
  obtain ⟨h1, h2, h3, h4⟩ := hr
  exact ⟨lo_le_hi h1 h3, lo_le_hi h2 h4, hi_le _ _, hi_le _ _⟩

/-- A positive rectangle projects to at least one pixel on each positive axis. -/
theorem project_positive (r : Rect) (w h : Nat) (hr : r.pos) (hw : 0 < w) (hh : 0 < h) :
    (project r w h).x0 < (project r w h).x1 ∧
    (project r w h).y0 < (project r w h).y1 := by
  unfold Rect.pos at hr
  obtain ⟨h1, h2, h3, h4⟩ := hr
  exact ⟨lo_lt_hi h1 h3 hw, lo_lt_hi h2 h4 hh⟩

/-- A degenerate point rectangle on the grid still has an ordered projection. -/
theorem project_point_ordered (a b w h : Nat) (ha : a ≤ 10000) (hb : b ≤ 10000) :
    lo a w ≤ hi a w ∧ lo b h ≤ hi b h :=
  ⟨lo_le_hi (Nat.le_refl a) ha, lo_le_hi (Nat.le_refl b) hb⟩

/-- A zero extent maps to zero on both edges. -/
theorem project_zero_extent (a b : Nat) : lo a 0 = 0 ∧ hi b 0 = 0 := by
  unfold lo hi
  omega

/-! ## Machine width bounds -/

/-- u16 x u32 widened to u64 never overflows: even with the rounding term the sum stays below 2^48. -/
theorem widen_bound (a d : Nat) (ha : a ≤ 65535) (hd : d ≤ 4294967295) :
    a * d + 9999 < 281474976710656 := by
  have h : a * d ≤ 65535 * 4294967295 := Nat.mul_le_mul ha hd
  omega

/-- The high edge fits u32 whenever the extent does (the clamp makes the cast lossless). -/
theorem hi_fits_u32 (b d : Nat) (hd : d ≤ 4294967295) : hi b d ≤ 4294967295 := by
  have h := hi_le b d
  omega

/-- For a high edge at most the scale, the low edge also fits the extent, so for a
well-formed rectangle the narrowing of the low edge does not truncate. -/
theorem lo_fits_extent (a d : Nat) (ha : a ≤ 10000) : lo a d ≤ d := by
  unfold lo
  have h : a * d ≤ 10000 * d := Nat.mul_le_mul_right d ha
  omega

/-! ## Formatting `Q.RRRR` -/

/-- The quotient and four remainder digits of any u16 are single digits and reassemble the value.
The quotient of a u16 is at most 6, so one character suffices. -/
theorem format_digits (v : Nat) (hv : v ≤ 65535) :
    v / 10000 ≤ 6 ∧
    v % 10000 / 1000 < 10 ∧
    v % 10000 / 100 % 10 < 10 ∧
    v % 10000 / 10 % 10 < 10 ∧
    v % 10 < 10 ∧
    v = v / 10000 * 10000 + v % 10000 / 1000 * 1000 + v % 10000 / 100 % 10 * 100 +
        v % 10000 / 10 % 10 * 10 + v % 10 := by
  omega

/-! ## Closed intervals: inclusive overlap -/

/-- Closed intervals `[a0, a1]` and `[b0, b1]` intersect. -/
def overlap (a0 a1 b0 b1 : Nat) : Prop := a0 ≤ b1 ∧ b0 ≤ a1

theorem overlap_symm (a0 a1 b0 b1 : Nat) :
    overlap a0 a1 b0 b1 ↔ overlap b0 b1 a0 a1 := by
  unfold overlap
  omega

/-- For ordered intervals, overlap is exactly the existence of a common point. -/
theorem overlap_iff_common_point {a0 a1 b0 b1 : Nat} (h1 : a0 ≤ a1) (h2 : b0 ≤ b1) :
    overlap a0 a1 b0 b1 ↔ ∃ p, a0 ≤ p ∧ p ≤ a1 ∧ b0 ≤ p ∧ p ≤ b1 := by
  constructor
  · intro h
    unfold overlap at h
    exact ⟨max a0 b0, by omega, by omega, by omega, by omega⟩
  · rintro ⟨p, hp1, hp2, hp3, hp4⟩
    unfold overlap
    omega

/-- Two ordered closed boxes share a point iff their projections on both axes overlap.
This is the exact specification of the inclusive hit test for a rectangular lasso. -/
theorem boxes_share_point_iff {x0 x1 y0 y1 u0 u1 v0 v1 : Nat}
    (h1 : x0 ≤ x1) (h2 : y0 ≤ y1) (h3 : u0 ≤ u1) (h4 : v0 ≤ v1) :
    (∃ x y, x0 ≤ x ∧ x ≤ x1 ∧ y0 ≤ y ∧ y ≤ y1 ∧ u0 ≤ x ∧ x ≤ u1 ∧ v0 ≤ y ∧ y ≤ v1) ↔
    (overlap x0 x1 u0 u1 ∧ overlap y0 y1 v0 v1) := by
  constructor
  · rintro ⟨x, y, a1, a2, a3, a4, a5, a6, a7, a8⟩
    unfold overlap
    omega
  · rintro ⟨hx, hy⟩
    unfold overlap at hx hy
    exact ⟨max x0 u0, max y0 v0, by omega, by omega, by omega, by omega,
      by omega, by omega, by omega, by omega⟩

/-! ## Span merging -/

/-- Spans are half-open `[c0, c1)` and `[n0, n1)`, sorted so `c0 ≤ n0`. When the next one
starts no later than the current one ends, the merged end is `max c1 n1`. -/
def mergeEnd (c1 n1 : Nat) : Nat := max c1 n1

/-- The merged span `[c0, mergeEnd)` contains the current span. -/
theorem merge_covers_current (c1 n1 p : Nat) (hp : p < c1) : p < mergeEnd c1 n1 := by
  unfold mergeEnd
  omega

/-- The merged span `[c0, mergeEnd)` contains the next span (sorted, so `c0 ≤ n0`). -/
theorem merge_covers_next (c0 c1 n0 n1 p : Nat) (hs : c0 ≤ n0) (h1 : n0 ≤ p) (h2 : p < n1) :
    c0 ≤ p ∧ p < mergeEnd c1 n1 := by
  unfold mergeEnd
  omega

/-- No gap is introduced: every position of the merged span lies in one of the inputs. -/
theorem merge_no_gap (c1 n0 n1 p : Nat) (h : n0 ≤ c1) (hp : p < mergeEnd c1 n1) :
    p < c1 ∨ (n0 ≤ p ∧ p < n1) := by
  unfold mergeEnd at hp
  omega

/-- When the next span starts after the current one ends, the two are disjoint and stay apart. -/
theorem merge_disjoint (c1 n0 p : Nat) (h : c1 < n0) (hp : p < c1) : p < n0 := by
  omega

/-! ## Straight-alpha conversion for page bitmaps -/

def straightByte (p a : Nat) : Nat :=
  if a = 0 then 0 else min 255 ((255 * p + a / 2) / a)

theorem straight_zero (p : Nat) : straightByte p 0 = 0 := by
  simp [straightByte]

theorem straight_opaque (p : Nat) (hp : p ≤ 255) : straightByte p 255 = p := by
  simp [straightByte]
  omega

theorem straight_fits (p a : Nat) (hp : p ≤ 255) (ha : a ≤ 255) :
    255 * p + a / 2 ≤ 65152 ∧ straightByte p a ≤ 255 := by
  unfold straightByte
  split <;> omega

/-- Rounding by adding half the divisor agrees with inspecting twice the remainder.
    This also covers channel values greater than alpha, which must saturate. -/
theorem straight_nearest (p a : Nat) (ha : 0 < a) :
    straightByte p a =
      min 255 (255 * p / a + if a ≤ 2 * (255 * p % a) then 1 else 0) := by
  unfold straightByte
  rw [ite_eq_right (Nat.ne_of_gt ha)]
  have hmod := Nat.mod_lt (255 * p) ha
  have hd := Nat.div_add_mod (255 * p) a
  have hhalf : (255 * p + a / 2) / a =
      255 * p / a + (255 * p % a + a / 2) / a := by
    conv => lhs; rw [← hd, Nat.add_assoc, Nat.mul_add_div ha]
  rw [hhalf]
  have hr : (255 * p % a + a / 2) / a =
      (if a ≤ 2 * (255 * p % a) then 1 else 0) := by
    split
    · apply Nat.div_eq_of_lt_le <;> omega
    · apply Nat.div_eq_of_lt <;> omega
  rw [hr]

end Emaki.Page
