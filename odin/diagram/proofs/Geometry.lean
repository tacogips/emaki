/-
  Geometry.lean: exact integer model of the diagram geometry behind `odin/diagram`
  (camera.odin, port.odin, spatial.odin, routing.odin, hit_test.odin).

  Scope. Every statement is about unbounded `Int` (and `List`) values, i.e. exact scaled
  integers. Positions are hundredths, scales are 10000, angles are 60000 per degree. Where
  Odin computes with f64 (world coordinates, trigonometry, thresholds such as 1e-9, distances)
  the claim is the exact-arithmetic statement and the Odin tests compare f64 results against
  independent oracles with tolerances. NOT covered here: machine widths (the i128 widening and
  the low-64-bit casts are tested separately), floating point rounding, the sine and arctangent
  tables, allocation, ownership, UTF-8 bytes and ordering of strings, and route cleanup
  (collapsing nearly equal points), whose claims are pre-cleanup. Truncating division is
  modelled by `tdiv10k` and `truncDiv`, floor division by `Int` division with a positive
  divisor.

  No `sorry`, no `axiom`, no placeholders and no deprecated conditional lemmas: case splits use
  `by_cases` and `simp` with the hypotheses. Arithmetic is closed by `omega`, which treats a
  product of two variables as an atom, so each nonlinear step first states its distributed
  form (`Int.mul_sub`, `Int.sub_mul`) and non-negativity (`Int.mul_nonneg`).
-/

namespace Emaki.Diagram

/-! ## Closed intervals and boxes -/

/-- `x` lies in the closed interval `[lo, hi]`. -/
def inIv (lo hi x : Int) : Prop := lo ≤ x ∧ x ≤ hi

/-- Closed intervals overlap (the per-axis part of `rect_intersects`). -/
def ivOverlap (a0 a1 b0 b1 : Int) : Prop := a0 ≤ b1 ∧ b0 ≤ a1

/-- Normalizing a signed extent by extrema contains both endpoints and is ordered. -/
theorem norm_contains (x w : Int) :
    min x (x + w) ≤ x ∧ x ≤ max x (x + w) ∧ min x (x + w) ≤ x + w ∧ x + w ≤ max x (x + w) := by
  omega

theorem norm_ordered (x w : Int) : min x (x + w) ≤ max x (x + w) := by
  omega

/-- The componentwise union encloses its left operand. -/
theorem union_encloses_left (a0 a1 b0 b1 x : Int) (h : inIv a0 a1 x) :
    inIv (min a0 b0) (max a1 b1) x := by
  unfold inIv at h ⊢
  omega

/-- The componentwise union encloses its right operand. -/
theorem union_encloses_right (a0 a1 b0 b1 x : Int) (h : inIv b0 b1 x) :
    inIv (min a0 b0) (max a1 b1) x := by
  unfold inIv at h ⊢
  omega

/-- Closed overlap of ordered intervals is equivalent to a common point. -/
theorem ivOverlap_iff (a0 a1 b0 b1 : Int) (ha : a0 ≤ a1) (hb : b0 ≤ b1) :
    ivOverlap a0 a1 b0 b1 ↔ ∃ x, inIv a0 a1 x ∧ inIv b0 b1 x := by
  unfold ivOverlap inIv
  constructor
  · intro h
    exact ⟨max a0 b0, by omega⟩
  · rintro ⟨x, ⟨h1, h2⟩, ⟨h3, h4⟩⟩
    omega

/-- Two boxes intersect exactly when they share a point (both axes together). -/
theorem boxOverlap_iff (ax0 ax1 bx0 bx1 ay0 ay1 cy0 cy1 : Int)
    (hax : ax0 ≤ ax1) (hbx : bx0 ≤ bx1) (hay : ay0 ≤ ay1) (hcy : cy0 ≤ cy1) :
    (ivOverlap ax0 ax1 bx0 bx1 ∧ ivOverlap ay0 ay1 cy0 cy1) ↔
      ∃ x y, (inIv ax0 ax1 x ∧ inIv ay0 ay1 y) ∧ (inIv bx0 bx1 x ∧ inIv cy0 cy1 y) := by
  constructor
  · rintro ⟨hx, hy⟩
    obtain ⟨x, hx1, hx2⟩ := (ivOverlap_iff ax0 ax1 bx0 bx1 hax hbx).1 hx
    obtain ⟨y, hy1, hy2⟩ := (ivOverlap_iff ay0 ay1 cy0 cy1 hay hcy).1 hy
    exact ⟨x, y, ⟨hx1, hy1⟩, ⟨hx2, hy2⟩⟩
  · rintro ⟨x, y, ⟨h1, h2⟩, ⟨h3, h4⟩⟩
    exact ⟨(ivOverlap_iff ax0 ax1 bx0 bx1 hax hbx).2 ⟨x, h1, h3⟩,
           (ivOverlap_iff ay0 ay1 cy0 cy1 hay hcy).2 ⟨y, h2, h4⟩⟩

/-- Signed expansion by a non-negative padding keeps every contained point. -/
theorem expand_contains (lo hi x pad : Int) (h : inIv lo hi x) (hp : 0 ≤ pad) :
    inIv (lo - pad) (hi + pad) x := by
  unfold inIv at h ⊢
  omega

/-- A point query with padding is the box test against the expanded interval. -/
theorem pointPad_iff (p pad b0 b1 : Int) :
    ivOverlap (p - pad) (p + pad) b0 b1 ↔ b0 - pad ≤ p ∧ p ≤ b1 + pad := by
  unfold ivOverlap
  constructor <;> intro h <;> omega

/-! ## Grid cells and candidate filtering -/

/-- Floor division by the cell size (`Int` division by a positive divisor is the floor). -/
theorem cell_floor (v : Int) : 256 * (v / 256) ≤ v ∧ v < 256 * (v / 256) + 256 := by
  omega

/-- Floor is monotone, so the cell range of an interval is ordered. -/
theorem cell_mono (a b : Int) (h : a ≤ b) : a / 256 ≤ b / 256 := by
  omega

/-- A point common to two intervals has its cell inside both intervals' cell ranges: any two
intersecting ordinary boxes share the bucket of their common point. Negative values floor. -/
theorem shared_point_shared_cell (a0 a1 b0 b1 p : Int)
    (h1 : a0 ≤ p) (h2 : p ≤ a1) (h3 : b0 ≤ p) (h4 : p ≤ b1) :
    (a0 / 256 ≤ p / 256 ∧ p / 256 ≤ a1 / 256) ∧ (b0 / 256 ≤ p / 256 ∧ p / 256 ≤ b1 / 256) := by
  omega

/-- If the candidate list contains every exact match and only members of the full list, then
exact filtering of the candidates equals the brute-force result (as sets). This is the
correctness argument of a bucket query once `shared_point_shared_cell` supplies `hsub`. -/
theorem filter_candidates_eq {α : Type} (all cand : List α) (p : α → Bool)
    (hsub : ∀ x, x ∈ all → p x = true → x ∈ cand)
    (hcand : ∀ x, x ∈ cand → x ∈ all) :
    ∀ x, x ∈ cand.filter p ↔ x ∈ all.filter p := by
  intro x
  simp only [List.mem_filter]
  constructor
  · rintro ⟨hc, hp⟩
    exact ⟨hcand x hc, hp⟩
  · rintro ⟨ha, hp⟩
    exact ⟨hsub x ha hp, hp⟩

/-- Oversized query fallback: scanning every entry is trivially complete. -/
theorem scan_all_complete {α : Type} (all : List α) (x : α) (h : x ∈ all) : x ∈ all := h

/-- Oversized entry fallback: entries kept in the oversized list are candidates of every
ordinary query, whatever the bucket contents are. -/
theorem oversized_included {α : Type} (over buckets : List α) (x : α) (h : x ∈ over) :
    x ∈ over ++ buckets := by
  simp [h]

/-- Bucket members are included as well. -/
theorem bucket_included {α : Type} (over buckets : List α) (x : α) (h : x ∈ buckets) :
    x ∈ over ++ buckets := by
  simp [h]

/-! ## Closed axis-aligned segments against a closed box -/

/-- A vertical segment at `x` between `y1` and `y2` against the box
`[rx0, rx1] × [ry0, ry1]`: the comparison used by `route_collision`. -/
def vHit (x y1 y2 rx0 rx1 ry0 ry1 : Int) : Prop :=
  rx0 ≤ x ∧ x ≤ rx1 ∧ min y1 y2 ≤ ry1 ∧ ry0 ≤ max y1 y2

/-- The vertical comparison is equivalent to the segment sharing a point with the box. -/
theorem vHit_iff (x y1 y2 rx0 rx1 ry0 ry1 : Int) (hr : ry0 ≤ ry1) :
    vHit x y1 y2 rx0 rx1 ry0 ry1 ↔
      ∃ y, inIv (min y1 y2) (max y1 y2) y ∧ inIv ry0 ry1 y ∧ rx0 ≤ x ∧ x ≤ rx1 := by
  unfold vHit inIv
  constructor
  · rintro ⟨h1, h2, h3, h4⟩
    exact ⟨max (min y1 y2) ry0, by omega⟩
  · rintro ⟨y, ⟨h1, h2⟩, ⟨h3, h4⟩, h5, h6⟩
    omega

/-- A horizontal segment at `y` between `x1` and `x2` against the box. -/
def hHit (y x1 x2 rx0 rx1 ry0 ry1 : Int) : Prop :=
  ry0 ≤ y ∧ y ≤ ry1 ∧ min x1 x2 ≤ rx1 ∧ rx0 ≤ max x1 x2

theorem hHit_iff (y x1 x2 rx0 rx1 ry0 ry1 : Int) (hr : rx0 ≤ rx1) :
    hHit y x1 x2 rx0 rx1 ry0 ry1 ↔
      ∃ x, inIv (min x1 x2) (max x1 x2) x ∧ inIv rx0 rx1 x ∧ ry0 ≤ y ∧ y ≤ ry1 := by
  unfold hHit inIv
  constructor
  · rintro ⟨h1, h2, h3, h4⟩
    exact ⟨max (min x1 x2) rx0, by omega⟩
  · rintro ⟨x, ⟨h1, h2⟩, ⟨h3, h4⟩, h5, h6⟩
    omega

/-! ## Orthogonal route shape (before cleanup and obstacle avoidance) -/

/-- Two consecutive points share an axis coordinate. -/
def aligned (p q : Int × Int) : Prop := p.1 = q.1 ∨ p.2 = q.2

/-- Horizontal route `start, a, (mid, a.y), (mid, b.y), b, end`: the three interior segments are
axis aligned and consecutive points are connected through the shared coordinates. -/
theorem horiz_interior_aligned (a b : Int × Int) (mid : Int) :
    aligned a (mid, a.2) ∧ aligned (mid, a.2) (mid, b.2) ∧ aligned (mid, b.2) b := by
  refine ⟨?_, ?_, ?_⟩ <;> simp [aligned]

/-- Vertical route `start, a, (a.x, mid), (b.x, mid), b, end`. -/
theorem vert_interior_aligned (a b : Int × Int) (mid : Int) :
    aligned a (a.1, mid) ∧ aligned (a.1, mid) (b.1, mid) ∧ aligned (b.1, mid) b := by
  refine ⟨?_, ?_, ?_⟩ <;> simp [aligned]

/-- The bend coordinate `a + (b - a) * n / D` with `0 ≤ n ≤ D`, scaled by `D`, lies between the
scaled endpoints. Hence the interior bend never leaves the endpoint hull, so the route's
bounds are contained in the box of the supplied stub endpoints (lane and avoidance offsets
excluded). -/
theorem bend_bounds (a b n D : Int) (hn : 0 ≤ n) (hnD : n ≤ D) :
    (a ≤ b → a * D ≤ a * D + (b - a) * n ∧ a * D + (b - a) * n ≤ b * D) ∧
    (b ≤ a → b * D ≤ a * D + (b - a) * n ∧ a * D + (b - a) * n ≤ a * D) := by
  constructor
  · intro h
    have h1 : 0 ≤ (b - a) * n := Int.mul_nonneg (by omega) hn
    have h2 : 0 ≤ (b - a) * (D - n) := Int.mul_nonneg (by omega) (by omega)
    have e1 : (b - a) * (D - n) = (b - a) * D - (b - a) * n := Int.mul_sub (b - a) D n
    have e2 : (b - a) * D = b * D - a * D := Int.sub_mul b a D
    omega
  · intro h
    have h1 : 0 ≤ (a - b) * n := Int.mul_nonneg (by omega) hn
    have h2 : 0 ≤ (a - b) * (D - n) := Int.mul_nonneg (by omega) (by omega)
    have e1 : (a - b) * (D - n) = (a - b) * D - (a - b) * n := Int.mul_sub (a - b) D n
    have e2 : (a - b) * D = a * D - b * D := Int.sub_mul a b D
    have e3 : (b - a) * n = b * n - a * n := Int.sub_mul b a n
    have e4 : (a - b) * n = a * n - b * n := Int.sub_mul a b n
    omega

/-! ## Ordered search over candidate routes -/

/-- The first candidate accepted by `clear`, or the fallback when none is. Models both
avoidance loops: primary candidates in order, then the alternate-axis candidates, with the last
primary candidate as the fallback. -/
def firstClear {α : Type} (clear : α → Bool) (fallback : α) : List α → α
  | [] => fallback
  | c :: cs => if clear c = true then c else firstClear clear fallback cs

/-- If some candidate is clear, the result is clear. -/
theorem firstClear_clear {α : Type} (clear : α → Bool) (fb : α) (l : List α)
    (h : ∃ x, x ∈ l ∧ clear x = true) : clear (firstClear clear fb l) = true := by
  induction l with
  | nil =>
    obtain ⟨x, hx, _⟩ := h
    simp at hx
  | cons c cs ih =>
    by_cases hc : clear c = true
    · simp [firstClear, hc]
    · have h' : ∃ x, x ∈ cs ∧ clear x = true := by
        obtain ⟨x, hx, hcx⟩ := h
        simp only [List.mem_cons] at hx
        rcases hx with rfl | hx
        · exact absurd hcx hc
        · exact ⟨x, hx, hcx⟩
      simp [firstClear, hc, ih h']

/-- The result is the earliest clear candidate: with a clear candidate `c` preceded only by
blocked ones, the search returns exactly `c`. -/
theorem firstClear_first {α : Type} (clear : α → Bool) (fb : α) (pre : List α) (c : α)
    (post : List α) (hpre : ∀ x, x ∈ pre → clear x = false) (hc : clear c = true) :
    firstClear clear fb (pre ++ c :: post) = c := by
  induction pre with
  | nil => simp [firstClear, hc]
  | cons p ps ih =>
    have hp : clear p = false := hpre p (by simp)
    have hps : ∀ x, x ∈ ps → clear x = false := fun x hx => hpre x (by simp [hx])
    simp [firstClear, hp, ih hps]

/-- When every candidate is blocked the fallback is returned. -/
theorem firstClear_none {α : Type} (clear : α → Bool) (fb : α) (l : List α)
    (hnone : ∀ x, x ∈ l → clear x = false) : firstClear clear fb l = fb := by
  induction l with
  | nil => simp [firstClear]
  | cons c cs ih =>
    have hc : clear c = false := hnone c (by simp)
    have hcs : ∀ x, x ∈ cs → clear x = false := fun x hx => hnone x (by simp [hx])
    simp [firstClear, hc, ih hcs]

/-- If every primary candidate is blocked the search continues in the alternates: the two-stage
search equals one search over the concatenation. -/
theorem firstClear_concat {α : Type} (clear : α → Bool) (fb : α) (l1 l2 : List α)
    (hnone : ∀ x, x ∈ l1 → clear x = false) :
    firstClear clear fb (l1 ++ l2) = firstClear clear fb l2 := by
  induction l1 with
  | nil => simp
  | cons c cs ih =>
    have hc : clear c = false := hnone c (by simp)
    have hcs : ∀ x, x ∈ cs → clear x = false := fun x hx => hnone x (by simp [hx])
    simp [firstClear, hc, ih hcs]

/-- Offset of the k-th lane candidate: 0, +12, -12, +24, -24, ... (k = 0 .. 32). -/
def candOffset (k : Nat) : Int :=
  if k % 2 = 1 then (((k + 1) / 2 : Nat) : Int) * 12 else -((((k + 1) / 2 : Nat) : Int) * 12)

/-- The candidate offsets are pairwise distinct, so no lane is tried twice. -/
theorem candOffset_injective (i j : Nat) (h : candOffset i = candOffset j) : i = j := by
  unfold candOffset at h
  split at h <;> split at h <;> omega

/-- Every candidate offset stays within ±192 for the 33 candidates. -/
theorem candOffset_bounded (k : Nat) (hk : k ≤ 32) : -192 ≤ candOffset k ∧ candOffset k ≤ 192 := by
  unfold candOffset
  split <;> omega

/-! ## Span interpolation (truncating division by 10000) -/

/-- Division by 10000 truncating toward zero, as a floor division on the magnitude. -/
def tdiv10k (x : Int) : Int := if 0 ≤ x then x / 10000 else -((-x) / 10000)

theorem tdiv10k_nonneg (x : Int) (h : 0 ≤ x) : tdiv10k x = x / 10000 := by
  unfold tdiv10k
  simp [h]

theorem tdiv10k_neg (x : Int) (h : x < 0) : tdiv10k x = -((-x) / 10000) := by
  unfold tdiv10k
  have h' : ¬ (0 ≤ x) := by omega
  simp [h']

/-- `a + T((b - a) * pos / 10000)`: the span point at quantized position `pos`. -/
def lerp (a b pos : Int) : Int := a + tdiv10k ((b - a) * pos)

/-- Position zero is the first end of the span. -/
theorem lerp_zero (a b : Int) : lerp a b 0 = a := by
  unfold lerp
  have h : (b - a) * 0 = 0 := by omega
  rw [h, tdiv10k_nonneg 0 (by omega)]
  omega

/-- Position 10000 is the second end of the span. -/
theorem lerp_full (a b : Int) : lerp a b 10000 = b := by
  unfold lerp
  by_cases h : 0 ≤ b - a
  · have h1 : 0 ≤ (b - a) * 10000 := by omega
    rw [tdiv10k_nonneg _ h1]
    omega
  · have h1 : (b - a) * 10000 < 0 := by omega
    rw [tdiv10k_neg _ h1]
    omega

/-- For a position in `[0, 10000]` the interpolated coordinate stays between the ends. -/
theorem lerp_between (a b pos : Int) (h0 : 0 ≤ pos) (h1 : pos ≤ 10000) :
    (a ≤ b → a ≤ lerp a b pos ∧ lerp a b pos ≤ b) ∧
    (b ≤ a → b ≤ lerp a b pos ∧ lerp a b pos ≤ a) := by
  unfold lerp
  constructor
  · intro h
    have n0 : 0 ≤ (b - a) * pos := Int.mul_nonneg (by omega) h0
    have n1 : 0 ≤ (b - a) * (10000 - pos) := Int.mul_nonneg (by omega) (by omega)
    have e1 : (b - a) * (10000 - pos) = (b - a) * 10000 - (b - a) * pos :=
      Int.mul_sub (b - a) 10000 pos
    rw [tdiv10k_nonneg _ n0]
    omega
  · intro h
    have n0 : 0 ≤ (a - b) * pos := Int.mul_nonneg (by omega) h0
    have n1 : 0 ≤ (a - b) * (10000 - pos) := Int.mul_nonneg (by omega) (by omega)
    have e1 : (a - b) * (10000 - pos) = (a - b) * 10000 - (a - b) * pos :=
      Int.mul_sub (a - b) 10000 pos
    have e2 : (b - a) * pos = b * pos - a * pos := Int.sub_mul b a pos
    have e3 : (a - b) * pos = a * pos - b * pos := Int.sub_mul a b pos
    by_cases hz : (b - a) * pos < 0
    · rw [tdiv10k_neg _ hz]
      omega
    · have hz' : 0 ≤ (b - a) * pos := by omega
      rw [tdiv10k_nonneg _ hz']
      omega

/-! ## Ports: reflection and direction -/

/-- Reflection about `k = T(size / 2)`: `2k - v`. Odd sizes truncate before reflection, which
is why `k` is arbitrary here. -/
def flipAxis (k v : Int) : Int := 2 * k - v

theorem flipAxis_involutive (k v : Int) : flipAxis k (flipAxis k v) = v := by
  unfold flipAxis
  omega

/-- A direction reduced modulo a full turn is in `[0, 21600000)`, whatever the flips and rotation
add up to. -/
theorem dir_range (d : Int) : 0 ≤ d % 21600000 ∧ d % 21600000 < 21600000 := by
  omega

/-- X reflection `10800000 - angle` applied twice returns the angle. -/
theorem dir_flip_x_involutive (d : Int) : (10800000 - (10800000 - d)) % 21600000 = d % 21600000 := by
  omega

/-- Rotation by a whole number of turns does not change the direction. -/
theorem dir_rotation_periodic (d rot : Int) (k : Int) :
    (d + rot + 21600000 * k) % 21600000 = (d + rot) % 21600000 := by
  omega

/-! ## Camera -/

/-- The zoom clamp. -/
def clampZoom (z : Int) : Int := max 500 (min z 160000)

theorem clampZoom_range (z : Int) : 500 ≤ clampZoom z ∧ clampZoom z ≤ 160000 := by
  unfold clampZoom
  omega

theorem clampZoom_idem (z : Int) : clampZoom (clampZoom z) = clampZoom z := by
  unfold clampZoom
  omega

/-- Fit zoom: the lesser ratio, clamped, is always a valid zoom. -/
theorem fitZoom_range (zw zh : Int) :
    500 ≤ clampZoom (min zw zh) ∧ clampZoom (min zw zh) ≤ 160000 :=
  clampZoom_range (min zw zh)

/-- Truncating division (toward zero) of a numerator by a POSITIVE divisor `d` (the camera
inverse term; zoom is clamped positive). For `d ≤ 0` this is not `Int.tdiv`; not used there. -/
def truncDiv (n d : Int) : Int := if 0 ≤ n then n / d else -((-n) / d)

/-- One axis of `screen_to_world`: `pan + T(v * 10000 / zoom)`. -/
def screenToWorldAxis (pan v zoom : Int) : Int := truncDiv (v * 10000) zoom + pan

/-- One axis of the new pan of `zoom_at`: old world anchor minus the new inverse displacement. -/
def zoomAtPan (pan v zoom zoom' : Int) : Int :=
  screenToWorldAxis pan v zoom - truncDiv (v * 10000) zoom'

/-- Zooming at a screen point keeps its world coordinate: the same truncated term is added and
subtracted, so no rounding error enters (the Odin arithmetic is checked against this by the
anchor rows and by wide random cases). -/
theorem zoom_at_preserves_anchor (pan v zoom zoom' : Int) :
    screenToWorldAxis (zoomAtPan pan v zoom zoom') v zoom' = screenToWorldAxis pan v zoom := by
  simp only [screenToWorldAxis, zoomAtPan]
  omega

end Emaki.Diagram

namespace Emaki.Diagram

/- Represent both coordinate conventions by a world-space origin. In the
   following identities displacement is the inverse-scaled logical cursor.
   It can be truncated (Bukko) or expressed in common units (Nodetto).
   Floating-point roundoff is measured separately by the Odin tests. -/
def reanchor (origin before after : Int) := origin + before - after

theorem cursor_stable (origin before after : Int) :
    reanchor origin before after + after = origin + before := by
  unfold reanchor
  omega

theorem offset_convention (offset before after : Int) :
    -reanchor (-offset) before after = after - (before - offset) := by
  unfold reanchor
  omega

theorem repeated_zoom (origin a b c : Int) :
    reanchor (reanchor origin a b) b c = reanchor origin a c := by
  unfold reanchor
  omega

theorem fixed_application (pan v z z' : Int) :
    reanchor pan (truncDiv (v * 10000) z) (truncDiv (v * 10000) z') =
      zoomAtPan pan v z z' := by
  unfold reanchor zoomAtPan screenToWorldAxis
  omega

def representable (v : Int) : Prop := -(2^63) ≤ v ∧ v < 2^63
instance (v : Int) : Decidable (representable v) := by unfold representable; infer_instance

def tryAnchor (origin before after : Int) : Option Int :=
  if representable (origin + before) ∧ representable (reanchor origin before after)
  then some (reanchor origin before after) else none

theorem accepted_anchor (origin before after next : Int)
    (h : tryAnchor origin before after = some next) :
    representable next ∧ representable (next + after) ∧
    next + after = origin + before := by
  unfold tryAnchor at h
  split at h
  · rename_i valid
    cases h
    rw [cursor_stable]
    exact ⟨valid.2, valid.1, rfl⟩
  · contradiction

end Emaki.Diagram

namespace Emaki.Diagram

/-- Logical points with a common integer denominator. Result is a world
coordinate multiplied by the positive gesture zoom in ticks. -/
def dragged (pos press cursor ticks scale : Int) :=
  pos * ticks + (cursor - press) * scale

theorem drag_preserves_grab (pos press cursor ticks scale : Int) :
    cursor * scale - dragged pos press cursor ticks scale =
    press * scale - pos * ticks := by
  unfold dragged
  rw [Int.sub_mul]
  omega

theorem drag_home (pos press ticks scale : Int) :
    dragged pos press press ticks scale = pos * ticks := by
  simp [dragged]

theorem drag_independent_of_pan (pos press cursor pan ticks scale : Int) :
    dragged pos (press + pan) (cursor + pan) ticks scale =
    dragged pos press cursor ticks scale := by
  have h : cursor + pan - (press + pan) = cursor - press := by omega
  simp [dragged, h]

end Emaki.Diagram

namespace Emaki.Diagram

def hitAxis (lo hi x : Int) : Prop := lo ≤ x ∧ x < hi

/-- A vertical rectangle side contributes one crossing exactly when the
query ray starts to its left and the half-open vertical range contains y.
XOR of the two vertical crossings gives half-open containment. -/
theorem rect_crossings (l r t b x y : Int) (width : l ≤ r) :
    ((hitAxis t b y ∧ x < l) ↔ ¬(hitAxis t b y ∧ x < r)) ↔
      hitAxis l r x ∧ hitAxis t b y := by
  unfold hitAxis
  omega

theorem hit_is_candidate (l r x : Int) (h : hitAxis l r x) : ivOverlap l r x x := by
  unfold hitAxis at h
  unfold ivOverlap
  omega

theorem disjoint_at_seam (l m r x : Int) : ¬(hitAxis l m x ∧ hitAxis m r x) := by
  unfold hitAxis
  omega

end Emaki.Diagram
