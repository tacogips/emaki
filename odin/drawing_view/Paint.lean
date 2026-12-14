/-
  Paint.lean: exact integer models behind odin/drawing_view (geometry.odin, build.odin).

  Scope. Every statement is about unbounded `Int` and `Nat` values. Logical quantities are
  exact signed integer ticks over one common positive denominator, so every comparison
  below is the exact-arithmetic image of an Odin guard.

  1. Intersection (geometry.odin `box_intersect`, `validate_geometry`). Membership in the
     half-open intersection of viewport, clip and logical target is membership in all of
     them; empty and disjoint inputs give no member; the text box is intersected with the
     already intersected rectangle and the nesting is again membership in all four.
  2. Pixel mapping (Gekko `edge_to_pixel`, relied on by `metal.emit_quads`, the path clip
     and the sprite scissor). The edge `e` of an interval over `L` ticks maps to
     `clamp (ceil (e * N / L - 1/2)) 0 N` for an axis of `N` pixels. The mapped endpoints of
     ordered edges are ordered, lie in [0, N] and cover exactly the pixels whose center
     (2 j + 1) L / (2 N) lies in the half-open interval.
  3. Grid (geometry.odin `euclid_mod`, `grid_axis`, `grid_hit`; build.odin `build_grid`).
     The Euclidean phase lies in [0, s) for either sign of the pan term. A dot of width d at
     phase + k * step intersects the clipped local axis [l, h) iff l - d < p < h, and that
     holds for k >= 0 exactly on the index interval [kLo, kHi). The interval contains at
     most ceil ((h - l + d) / s) indices, the one-index padding used in Odin is a superset
     and adds at most two, and the division-guarded product is within its cap.
  4. Finite domain. Checked sum and product guards (`add_ok`, `mul_ok`) are equivalent to
     the bounds they enforce, and the projected world values stay exactly representable.

  Not covered: floating point rounding, trigonometry, allocation, ownership, the Gekko
  coverage lattice and Metal state. Those are tested natively (cpu_test.odin, gpu_test.odin).
  The hypotheses mention positive `L`, `N`, `s`, which are the Odin guards (logical axes in
  [1/8, 131072], pixel axes in 1..16384, step at least 8).

  No `sorry`, no `axiom`, no placeholders. Arithmetic is closed by `omega`; the integer
  division facts use the core lemmas `Int.le_ediv_iff_mul_le`, `Int.ediv_lt_iff_lt_mul`,
  `Int.emod_nonneg` and `Int.emod_lt_of_pos`.
-/

namespace Emaki.DrawingView

/-! ## 1. Half-open intersection -/

def In (lo hi x : Int) : Prop := lo ≤ x ∧ x < hi

/-- Viewport, clip and target: membership in the intersection is membership in all three. -/
theorem inter3_mem (a0 a1 b0 b1 c0 c1 x : Int) :
    In (max a0 (max b0 c0)) (min a1 (min b1 c1)) x ↔ In a0 a1 x ∧ In b0 b1 x ∧ In c0 c1 x := by
  unfold In; omega

/-- Disjoint inputs (one ends where the other starts or earlier) have no common member. -/
theorem inter_disjoint (a0 a1 b0 b1 x : Int) (h : a1 ≤ b0) :
    ¬ In (max a0 b0) (min a1 b1) x := by
  unfold In; omega

/-- An empty input interval gives an empty intersection. -/
theorem inter_empty_input (a0 a1 b0 b1 x : Int) (h : a1 ≤ a0) :
    ¬ In (max a0 b0) (min a1 b1) x := by
  unfold In; omega

/-- A positive-extent intersection has a member. -/
theorem inter_nonempty (a0 a1 b0 b1 : Int) (h : max a0 b0 < min a1 b1) :
    ∃ x, In (max a0 b0) (min a1 b1) x :=
  ⟨max a0 b0, by unfold In; omega⟩

/-- The text box intersected with the effective rectangle is membership in all four. -/
theorem nested_text_mem (v0 v1 c0 c1 t0 t1 b0 b1 x : Int) :
    In (max b0 (max v0 (max c0 t0))) (min b1 (min v1 (min c1 t1))) x ↔
      In v0 v1 x ∧ In c0 c1 x ∧ In t0 t1 x ∧ In b0 b1 x := by
  unfold In; omega

/-! ## 2. Pixel mapping -/

/-- Ceiling division by a positive divisor. -/
def cdiv (a b : Int) : Int := -((-a) / b)

/-- Floor division (Euclidean, equal to floor for a positive divisor), kept opaque to `omega`. -/
def fdiv (a b : Int) : Int := a / b

theorem cdiv_le_iff (a b j : Int) (hb : 0 < b) : cdiv a b ≤ j ↔ a ≤ j * b := by
  have h : -j ≤ (-a) / b ↔ -j * b ≤ -a := Int.le_ediv_iff_mul_le hb
  have h2 : -j * b = -(j * b) := Int.neg_mul j b
  unfold cdiv
  generalize (-a) / b = q at h ⊢
  omega

theorem fdiv_lt_iff (a b k : Int) (hb : 0 < b) : fdiv a b < k ↔ a < k * b := by
  unfold fdiv
  exact Int.ediv_lt_iff_lt_mul hb

theorem cdiv_mono (a1 a2 b : Int) (hb : 0 < b) (h : a1 ≤ a2) : cdiv a1 b ≤ cdiv a2 b := by
  have h1 := cdiv_le_iff a2 b (cdiv a2 b) hb
  have h2 := cdiv_le_iff a1 b (cdiv a2 b) hb
  omega

/-- `edge_to_pixel`: the first pixel whose center is not left of edge `e` (ticks over `L`),
    `clamp (ceil (e * N / L - 1/2)) 0 N`, with the ceiling written over the common
    denominator `2 L`. -/
def pixEdge (e L N : Int) : Int := min (max (cdiv (2 * e * N - L) (2 * L)) 0) N

/-- Numerator of the center of pixel `j` over the denominator `2 N`: `(2 j + 1) L`. -/
def ctrNum (L j : Int) : Int := j * (2 * L) + L

theorem pixEdge_range (e L N : Int) (hN : 0 ≤ N) : 0 ≤ pixEdge e L N ∧ pixEdge e L N ≤ N := by
  unfold pixEdge; omega

/-- A pixel index `j` in range is at or after the mapped edge iff its center is not left of
    the edge. -/
theorem pixEdge_le_iff (e L N j : Int) (hL : 0 < L) (hj0 : 0 ≤ j) (hjN : j < N) :
    pixEdge e L N ≤ j ↔ 2 * e * N ≤ ctrNum L j := by
  have h := cdiv_le_iff (2 * e * N - L) (2 * L) j (by omega)
  unfold pixEdge ctrNum
  omega

theorem pixEdge_mono (e1 e2 L N : Int) (hL : 0 < L) (hN : 0 ≤ N) (h : e1 ≤ e2) :
    pixEdge e1 L N ≤ pixEdge e2 L N := by
  have h1 : 2 * e1 * N ≤ 2 * e2 * N := Int.mul_le_mul_of_nonneg_right (by omega) hN
  have h2 := cdiv_mono (2 * e1 * N - L) (2 * e2 * N - L) (2 * L) (by omega) (by omega)
  unfold pixEdge
  omega

/-- The pixel `j` has its center inside the half-open interval `[lo, hi)` over `L`. -/
def Covered (lo hi L N j : Int) : Prop :=
  2 * lo * N ≤ ctrNum L j ∧ ctrNum L j < 2 * hi * N

/-- Mapping both clipped edges covers exactly the pixels whose centers are covered. -/
theorem span_exact (lo hi L N j : Int) (hL : 0 < L) (hj0 : 0 ≤ j) (hjN : j < N) :
    (pixEdge lo L N ≤ j ∧ j < pixEdge hi L N) ↔ Covered lo hi L N j := by
  have h1 := pixEdge_le_iff lo L N j hL hj0 hjN
  have h2 := pixEdge_le_iff hi L N j hL hj0 hjN
  unfold Covered
  omega

/-- Ordered clipped edges give ordered endpoints inside [0, N]. -/
theorem span_ordered (lo hi L N : Int) (hL : 0 < L) (hN : 0 ≤ N) (h : lo ≤ hi) :
    0 ≤ pixEdge lo L N ∧ pixEdge lo L N ≤ pixEdge hi L N ∧ pixEdge hi L N ≤ N := by
  have h1 := pixEdge_mono lo hi L N hL hN h
  have h2 := pixEdge_range lo L N hN
  have h3 := pixEdge_range hi L N hN
  omega

/-! ## 3. Grid -/

/-- Euclidean phase of a pan term of either sign lies in [0, s). -/
theorem phase_range (a s : Int) (hs : 0 < s) : 0 ≤ a % s ∧ a % s < s :=
  ⟨Int.emod_nonneg a (by omega), Int.emod_lt_of_pos a hs⟩

/-- The phase is congruent to the pan term: `a = phase + s * q` for an integer `q`. -/
theorem phase_congruent (a s : Int) : a % s + s * (a / s) = a := Int.emod_add_mul_ediv a s

/-- First index whose dot can reach past the left edge: `max 0 (floor ((l - d - r) / s) + 1)`. -/
def kLo (l d r s : Int) : Int := max 0 (fdiv (l - d - r) s + 1)

/-- Exclusive last index: `max 0 (ceil ((h - r) / s))`. -/
def kHi (h r s : Int) : Int := max 0 (cdiv (h - r) s)

/-- A dot of width `d` at `r + k * s` (k >= 0) strictly overlaps `[l, h)` iff `k` is in the
    index interval. -/
theorem grid_index_iff (l h d r s k : Int) (hs : 0 < s) (hk : 0 ≤ k) :
    (l - d < r + k * s ∧ r + k * s < h) ↔ (kLo l d r s ≤ k ∧ k < kHi h r s) := by
  have h1 := fdiv_lt_iff (l - d - r) s k hs
  have h2 := cdiv_le_iff (h - r) s k hs
  unfold kLo kHi
  omega

/-- The interval holds at most `ceil ((h - l + d) / s)` indices. -/
theorem grid_count_le (l h d r s : Int) (hs : 0 < s) (hlt : kLo l d r s < kHi h r s) :
    kHi h r s - kLo l d r s ≤ cdiv (h - l + d) s := by
  have ha0 : 0 ≤ kLo l d r s := by unfold kLo; omega
  have hA := (grid_index_iff l h d r s (kLo l d r s) hs ha0).2 ⟨Int.le_refl _, hlt⟩
  have hB := (grid_index_iff l h d r s (kHi h r s - 1) hs (by omega)).2 ⟨by omega, by omega⟩
  have hc := cdiv_le_iff (h - l + d) s (kHi h r s - kLo l d r s - 1) hs
  have hm : (kHi h r s - kLo l d r s - 1) * s = (kHi h r s - 1) * s - kLo l d r s * s := by
    rw [show kHi h r s - kLo l d r s - 1 = (kHi h r s - 1) - kLo l d r s from by omega, Int.sub_mul]
  omega

/-- Odin pads the interval by one index on each side (bounded below by zero) and rechecks
    each candidate: the padded interval is a superset. -/
theorem pad_superset (a b k : Int) (ha : 0 ≤ a) (h : a ≤ k ∧ k < b) :
    max (a - 1) 0 ≤ k ∧ k < b + 1 := by
  omega

/-- The padding adds at most two candidates. -/
theorem pad_count (a b : Int) (ha : 0 ≤ a) : (b + 1 - max (a - 1) 0) ≤ (b - a) + 2 := by
  omega

/-- A candidate that is rechecked by the strict overlap test is exactly an overlapping dot
    inside the viewport extent `e` (the local interval satisfies `h ≤ e`). -/
theorem recheck_sound (l h d p e : Int) (hh : h ≤ e) :
    (l - d < p ∧ p < h ∧ p < e) ↔ (l - d < p ∧ p < h) := by
  omega

/-! ## 4. Finite domain -/

/-- `mul_ok`: `b == 0 || a <= cap / b`. -/
def mulOk (a b cap : Nat) : Prop := b = 0 ∨ a ≤ cap / b

theorem mulOk_iff (a b cap : Nat) : mulOk a b cap ↔ (b = 0 ∨ a * b ≤ cap) := by
  unfold mulOk
  by_cases hb : b = 0
  · simp [hb]
  · have hp : 0 < b := Nat.pos_of_ne_zero hb
    rw [Nat.le_div_iff_mul_le hp]

/-- `add_ok`: `a <= cap && b <= cap - a`. -/
def addOk (a b cap : Nat) : Prop := a ≤ cap ∧ b ≤ cap - a

theorem addOk_iff (a b cap : Nat) : addOk a b cap ↔ (a + b ≤ cap ∧ a ≤ cap) := by
  unfold addOk; omega

/-- A guarded sum never exceeds its cap, so it cannot wrap in a fixed width. -/
theorem addOk_fits (a b cap : Nat) (h : addOk a b cap) : a + b ≤ cap := ((addOk_iff a b cap).1 h).1

/-- A world coordinate of magnitude at most 2^24 minus a pan of the same bound, times a zoom
    of at most 2^8, stays below 2^53 and is therefore exact in f64 together with the
    viewport origin. -/
theorem projection_exact : (2 ^ 24 + 2 ^ 24) * 2 ^ 8 + 2 ^ 24 < 2 ^ 53 := by decide

/-- The physical coordinate ceiling times the largest scale and the largest pixel axis do
    not overflow a signed 64-bit integer. -/
theorem physical_fits : 65536 * 8 * 16384 < 2 ^ 63 := by decide

end Emaki.DrawingView
