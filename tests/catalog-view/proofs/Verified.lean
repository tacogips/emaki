/-
  Verified.lean: mathematical contract of the pure queries of odin/catalog_view/nav.odin.

  Definitions are over unbounded Nat and Int. Oracle.lean evaluates exactly these definitions on
  case lines, and check.py compares them case by case with the public Odin procedures
  window_slot, focus_step and nearest_offset.

  Proved for every input (nothing is sampled):

    * windowSlot succeeds exactly for start <= id < stop <= 2^32 - 1 with length = stop - start.
      The offset is below length, start + offset = id, offsets are unique, every valid offset
      is the image of start + offset, and advancing past the last slot cannot wrap.
    * focusStep (four arrows) is defined exactly on a canonical nonempty document with a member
      focus and a positive column count. The result is a member, equals the saturated step
      (max start (focus - k) or min (stop - 1) (focus + k)), edges are stable and the grid row
      of a local index i is i / cols with row * cols <= i < (row + 1) * cols and row < rows.
    * nearestAB (nearest row reveal): the result is legal (0 <= r <= M), ordered clamp
      endpoints lo <= hi hold, the projection is idempotent, keeps every already optimal offset,
      and moves a non optimal offset exactly to the nearest endpoint. A row that fits is fully
      inside the viewport, an oversized row leaves the viewport inside the row.

  Not covered here: the correspondence between these definitions and the Odin source (checked by
  the oracle comparison), IEEE rounding, allocation, concurrency and any GPU behaviour.
-/

namespace CatalogView

/-! ## Checked window slot -/

def windowSlot (start stop id length : Nat) : Option Nat :=
  if start ≤ id ∧ id < stop ∧ stop ≤ 4294967295 ∧ length = stop - start then
    some (id - start)
  else
    none

theorem windowSlot_sound {start stop id length off : Nat}
    (h : windowSlot start stop id length = some off) :
    start ≤ id ∧ id < stop ∧ stop ≤ 4294967295 ∧ length = stop - start ∧
      off < length ∧ start + off = id := by
  unfold windowSlot at h
  split at h
  · rename_i hc
    have h' : id - start = off := Option.some.inj h
    omega
  · simp at h

theorem windowSlot_complete {start stop id length : Nat}
    (h : start ≤ id ∧ id < stop ∧ stop ≤ 4294967295 ∧ length = stop - start) :
    windowSlot start stop id length = some (id - start) := by
  unfold windowSlot
  simp [h]

theorem windowSlot_none {start stop id length : Nat}
    (h : ¬ (start ≤ id ∧ id < stop ∧ stop ≤ 4294967295 ∧ length = stop - start)) :
    windowSlot start stop id length = none := by
  unfold windowSlot
  simp [h]

theorem windowSlot_inverse {start stop length off : Nat}
    (hs : stop ≤ 4294967295) (hl : length = stop - start) (ho : off < length) :
    windowSlot start stop (start + off) length = some off := by
  have hc : start ≤ start + off ∧ start + off < stop ∧ stop ≤ 4294967295 ∧
      length = stop - start := by omega
  rw [windowSlot_complete hc]
  simp

theorem windowSlot_unique {start stop a b length off : Nat}
    (h1 : windowSlot start stop a length = some off)
    (h2 : windowSlot start stop b length = some off) : a = b := by
  have s1 := windowSlot_sound h1
  have s2 := windowSlot_sound h2
  omega

theorem windowSlot_no_wrap {start stop id length off : Nat}
    (h : windowSlot start stop id length = some off) :
    off + 1 ≤ length ∧ length ≤ 4294967295 := by
  have s := windowSlot_sound h
  omega

theorem windowSlot_rejects_outside {start stop id length : Nat}
    (h : id < start ∨ stop ≤ id) : windowSlot start stop id length = none := by
  apply windowSlot_none
  omega

/-! ## Focus step -/

inductive Dir where
  | left
  | right
  | up
  | down

def stepSize (cols : Nat) : Dir → Nat
  | .left => 1
  | .right => 1
  | .up => cols
  | .down => cols

def target (n i k : Nat) : Dir → Nat
  | .left => i - k
  | .up => i - k
  | .right => min (n - 1) (i + k)
  | .down => min (n - 1) (i + k)

def focusStep (start stop cols focus : Nat) (d : Dir) : Option Nat :=
  if 0 < cols ∧ start ≤ focus ∧ focus < stop ∧ stop ≤ 4294967295 then
    some (start + target (stop - start) (focus - start) (stepSize cols d) d)
  else
    none

theorem focusStep_left {start stop cols focus r : Nat}
    (h : focusStep start stop cols focus .left = some r) :
    r = max start (focus - 1) ∧ start ≤ r ∧ r < stop ∧
      0 < cols ∧ start ≤ focus ∧ focus < stop := by
  unfold focusStep at h
  split at h
  · rename_i hc
    have hr : start + (focus - start - 1) = r := Option.some.inj h
    omega
  · simp at h

theorem focusStep_up {start stop cols focus r : Nat}
    (h : focusStep start stop cols focus .up = some r) :
    r = max start (focus - cols) ∧ start ≤ r ∧ r < stop ∧
      0 < cols ∧ start ≤ focus ∧ focus < stop := by
  unfold focusStep at h
  split at h
  · rename_i hc
    have hr : start + (focus - start - cols) = r := Option.some.inj h
    omega
  · simp at h

theorem focusStep_right {start stop cols focus r : Nat}
    (h : focusStep start stop cols focus .right = some r) :
    r = min (stop - 1) (focus + 1) ∧ start ≤ r ∧ r < stop ∧
      0 < cols ∧ start ≤ focus ∧ focus < stop := by
  unfold focusStep at h
  split at h
  · rename_i hc
    have hr : start + min (stop - start - 1) (focus - start + 1) = r := Option.some.inj h
    omega
  · simp at h

theorem focusStep_down {start stop cols focus r : Nat}
    (h : focusStep start stop cols focus .down = some r) :
    r = min (stop - 1) (focus + cols) ∧ start ≤ r ∧ r < stop ∧
      0 < cols ∧ start ≤ focus ∧ focus < stop := by
  unfold focusStep at h
  split at h
  · rename_i hc
    have hr : start + min (stop - start - 1) (focus - start + cols) = r := Option.some.inj h
    omega
  · simp at h

/-- Edge stability: the first page cannot move left or up, the last cannot move right or down. -/
theorem focusStep_left_edge {start stop cols r : Nat}
    (h : focusStep start stop cols start .left = some r) : r = start := by
  have s := focusStep_left h
  omega

theorem focusStep_up_edge {start stop cols r : Nat}
    (h : focusStep start stop cols start .up = some r) : r = start := by
  have s := focusStep_up h
  omega

theorem focusStep_right_edge {start stop cols r : Nat}
    (h : focusStep start stop cols (stop - 1) .right = some r) : r = stop - 1 := by
  have s := focusStep_right h
  omega

theorem focusStep_down_edge {start stop cols r : Nat}
    (h : focusStep start stop cols (stop - 1) .down = some r) : r = stop - 1 := by
  have s := focusStep_down h
  omega

theorem focusStep_none_of_empty {start stop cols focus : Nat} (d : Dir)
    (h : stop ≤ start) : focusStep start stop cols focus d = none := by
  unfold focusStep
  have hn : ¬ (0 < cols ∧ start ≤ focus ∧ focus < stop ∧ stop ≤ 4294967295) := by omega
  simp [hn]

theorem focusStep_none_of_zero_cols {start stop focus : Nat} (d : Dir) :
    focusStep start stop 0 focus d = none := by
  unfold focusStep
  simp

/-- Widening the local index and column count before addition fits in 64 bits. -/
theorem focus_intermediate_bound {start stop focus cols : Nat}
    (hs : stop ≤ 4294967295) (hf : start ≤ focus ∧ focus < stop)
    (hc : cols ≤ 4294967295) :
    (focus - start) + cols ≤ 8589934590 ∧
      (focus - start) + cols < 18446744073709551616 := by
  omega

/-! ## Grid rows -/

def rowCount (n cols : Nat) : Nat := (n + cols - 1) / cols

theorem row_bounds (i cols : Nat) (hc : 0 < cols) :
    (i / cols) * cols ≤ i ∧ i < (i / cols + 1) * cols := by
  have h1 := Nat.div_add_mod i cols
  have h2 := Nat.mod_lt i hc
  have e : (i / cols + 1) * cols = cols * (i / cols) + cols := by
    rw [Nat.add_mul, Nat.one_mul, Nat.mul_comm]
  have e2 : i / cols * cols = cols * (i / cols) := Nat.mul_comm _ _
  constructor <;> omega

theorem row_lt_rowCount {i n cols : Nat} (hc : 0 < cols) (hi : i < n) :
    i / cols < rowCount n cols := by
  unfold rowCount
  have h1 : i / cols ≤ (n - 1) / cols := Nat.div_le_div_right (by omega)
  have e : n + cols - 1 = (n - 1) + cols := by omega
  have h2 : (n - 1) / cols < (n - 1 + cols) / cols := by
    rw [Nat.add_div_right _ hc]
    omega
  rw [e]
  omega

/-- A row boundary computed from two u32-sized factors fits in u64.
    The successor boundary requires the separate premise `r + 1 ≤ limit`. -/
theorem row_product_u64 (r d : Nat) (hr : r ≤ 4294967295)
    (hd : d ≤ 4294967295) : r * d < 18446744073709551616 := by
  have bound : r * d ≤ 4294967295 * 4294967295 := Nat.mul_le_mul hr hd
  omega

theorem row_successor_product_u64 (r d : Nat) (hr : r + 1 ≤ 4294967295)
    (hd : d ≤ 4294967295) : (r + 1) * d < 18446744073709551616 := by
  exact row_product_u64 (r + 1) d hr hd

/-- For a row within a representable document, both row boundaries and the
    truncated maximum scroll are bounded by the document's total stride.
    This is an integer bound; it makes no claim about f64 exactness. -/
theorem document_row_product_bounds (r rows d height : Nat)
    (hr : r < rows) (hrows : rows ≤ 4294967295) (hd : d ≤ 4294967295) :
    r * d ≤ (r + 1) * d ∧ (r + 1) * d ≤ rows * d ∧
    rows * d - height ≤ rows * d ∧ rows * d < 18446744073709551616 := by
  have hnext : r + 1 ≤ rows := by omega
  have hfirst : r * d ≤ (r + 1) * d := Nat.mul_le_mul_right d (by omega)
  have hsecond : (r + 1) * d ≤ rows * d := Nat.mul_le_mul_right d hnext
  exact ⟨hfirst, hsecond, Nat.sub_le _ _, row_product_u64 rows d hrows hd⟩

/-! ## Nearest row reveal -/

def clampI (lo hi x : Int) : Int := min hi (max lo x)

def nlo (a b h M : Int) : Int := clampI 0 M (min a (b - h))

def nhi (a b h M : Int) : Int := clampI 0 M (max a (b - h))

def nearestAB (s a b h M : Int) : Int := clampI (nlo a b h M) (nhi a b h M) s

theorem nlo_le_nhi (a b h M : Int) (_hM : 0 ≤ M) : nlo a b h M ≤ nhi a b h M := by
  unfold nlo nhi clampI
  omega

theorem nearest_legal (s a b h M : Int) (_hM : 0 ≤ M) :
    0 ≤ nearestAB s a b h M ∧ nearestAB s a b h M ≤ M := by
  unfold nearestAB nlo nhi clampI
  omega

theorem nearest_between (s a b h M : Int) (_hM : 0 ≤ M) :
    nlo a b h M ≤ nearestAB s a b h M ∧ nearestAB s a b h M ≤ nhi a b h M := by
  unfold nearestAB nlo nhi clampI
  omega

theorem nearest_idempotent (s a b h M : Int) (hM : 0 ≤ M) :
    nearestAB (nearestAB s a b h M) a b h M = nearestAB s a b h M := by
  unfold nearestAB nlo nhi clampI
  omega

theorem nearest_preserves (s a b h M : Int) (_hM : 0 ≤ M)
    (h1 : nlo a b h M ≤ s) (h2 : s ≤ nhi a b h M) : nearestAB s a b h M = s := by
  unfold nearestAB clampI
  omega

theorem nearest_low (s a b h M : Int) (hM : 0 ≤ M)
    (h1 : s ≤ nlo a b h M) : nearestAB s a b h M = nlo a b h M := by
  have := nlo_le_nhi a b h M hM
  unfold nearestAB clampI
  omega

theorem nearest_high (s a b h M : Int) (hM : 0 ≤ M)
    (h1 : nhi a b h M ≤ s) : nearestAB s a b h M = nhi a b h M := by
  have := nlo_le_nhi a b h M hM
  unfold nearestAB clampI
  omega

/-- The selected offset is the unique closest member of the optimal interval. -/
def displacement (x y : Int) : Int := max (x - y) (y - x)

/-- Length of the intersection of a row and viewport, in integer coordinates. -/
def overlap (a b h x : Int) : Int := max 0 (min b (x + h) - max a x)

/-- If the row can be reached within the legal scroll range, the optimal
    offsets are exactly the clamped reveal interval. This includes a viewport
    taller than the whole document (where the only legal offset is zero). -/
theorem maximum_overlap_iff (a b h M x : Int)
    (_hM : 0 ≤ M) (ha : 0 ≤ a) (hab : a ≤ b) (hh : 0 ≤ h)
    (hfit : b - h ≤ M) (hx0 : 0 ≤ x) (hxM : x ≤ M)
    (hpositive : 0 < min (b - a) h) :
    overlap a b h x = min (b - a) h ↔ nlo a b h M ≤ x ∧ x ≤ nhi a b h M := by
  unfold overlap nlo nhi clampI
  omega

theorem nearest_minimum (s a b h M t : Int) (hM : 0 ≤ M)
    (htlo : nlo a b h M ≤ t) (hthi : t ≤ nhi a b h M) :
    displacement (nearestAB s a b h M) s ≤ displacement t s := by
  have horder := nlo_le_nhi a b h M hM
  unfold displacement nearestAB clampI
  omega

theorem nearest_unique_minimum (s a b h M t : Int) (hM : 0 ≤ M)
    (htlo : nlo a b h M ≤ t) (hthi : t ≤ nhi a b h M)
    (hclosest : displacement t s ≤ displacement (nearestAB s a b h M) s) :
    t = nearestAB s a b h M := by
  have := nlo_le_nhi a b h M hM
  unfold displacement nearestAB clampI at *
  omega

/-- Among legal offsets with maximum overlap, reveal selects the unique one
    with minimum displacement.  The overlap characterization assumes a
    positive row and viewport; empty geometry is handled separately. -/
theorem nearest_optimal_unique (s a b h M t : Int)
    (hM : 0 ≤ M) (ha : 0 ≤ a) (hab : a ≤ b) (hh : 0 ≤ h)
    (hfit : b - h ≤ M) (ht0 : 0 ≤ t) (htM : t ≤ M)
    (hpositive : 0 < min (b - a) h)
    (ht : overlap a b h t = min (b - a) h) :
    overlap a b h (nearestAB s a b h M) = min (b - a) h ∧
    displacement (nearestAB s a b h M) s ≤ displacement t s ∧
    (displacement t s ≤ displacement (nearestAB s a b h M) s →
      t = nearestAB s a b h M) := by
  have ht_bounds := (maximum_overlap_iff a b h M t hM ha hab hh hfit ht0 htM hpositive).mp ht
  have hn_legal := nearest_legal s a b h M hM
  have hn_bounds := nearest_between s a b h M hM
  refine ⟨(maximum_overlap_iff a b h M _ hM ha hab hh hfit hn_legal.1 hn_legal.2 hpositive).mpr hn_bounds, ?_, ?_⟩
  · exact nearest_minimum s a b h M t hM ht_bounds.1 ht_bounds.2
  · exact nearest_unique_minimum s a b h M t hM ht_bounds.1 ht_bounds.2

/-- A row that fits (viewport height h >= stride) ends fully inside the viewport. -/
theorem nearest_contains_row (s a b h M : Int) (_hM : 0 ≤ M) (ha : 0 ≤ a) (_hab : a ≤ b)
    (_h0 : 0 ≤ h) (hfit : b - h ≤ M) (htall : b ≤ a + h) :
    nearestAB s a b h M ≤ a ∧ b ≤ nearestAB s a b h M + h := by
  unfold nearestAB nlo nhi clampI
  omega

/-- An oversized row (h < stride) leaves the viewport inside the row. -/
theorem nearest_inside_row (s a b h M : Int) (_hM : 0 ≤ M) (ha : 0 ≤ a)
    (_h0 : 0 ≤ h) (hfit : b - h ≤ M) (hshort : a + h ≤ b) :
    a ≤ nearestAB s a b h M ∧ nearestAB s a b h M + h ≤ b := by
  unfold nearestAB nlo nhi clampI
  omega

/-- Integer length of the visible part of the row. -/
def rowOverlap (x a b h : Int) : Int := max 0 (min b (x + h) - max a x)

def distance (x s : Int) : Int := max (x - s) (s - x)

theorem projection_strict (lo hi s x : Int) (hx : lo ≤ x) (hy : x ≤ hi)
    (hne : x ≠ clampI lo hi s) :
    distance (clampI lo hi s) s < distance x s := by
  unfold clampI at hne
  unfold distance clampI
  omega

theorem overlap_bound (x a b h : Int) (hab : a < b) (hh : 0 < h) :
    rowOverlap x a b h ≤ min (b - a) h := by
  unfold rowOverlap
  omega

theorem overlap_iff_contained (x a b h : Int) (hab : a < b) (hh : 0 < h) :
    rowOverlap x a b h = min (b - a) h ↔
      (if b - a ≤ h then x ≤ a ∧ b ≤ x + h else a ≤ x ∧ x + h ≤ b) := by
  unfold rowOverlap
  split <;> omega

theorem full_overlap_iff (x a b h M : Int) (ha : 0 ≤ a) (hab : a < b)
    (hh : 0 < h) (hfit : b - h ≤ M) (hx : 0 ≤ x) (hm : x ≤ M) :
    rowOverlap x a b h = min (b - a) h ↔ nlo a b h M ≤ x ∧ x ≤ nhi a b h M := by
  rw [overlap_iff_contained x a b h hab hh]
  unfold nlo nhi clampI
  split <;> omega

theorem nearest_maximum (s a b h M : Int) (ha : 0 ≤ a) (hab : a < b)
    (hh : 0 < h) (hfit : b - h ≤ M) (hm : 0 ≤ M) :
    rowOverlap (nearestAB s a b h M) a b h = min (b - a) h := by
  obtain ⟨hl, hu⟩ := nearest_legal s a b h M hm
  exact (full_overlap_iff _ a b h M ha hab hh hfit hl hu).mpr (nearest_between s a b h M hm)

theorem optimal_iff_interval (x a b h M : Int) (ha : 0 ≤ a) (hab : a < b)
    (hh : 0 < h) (hfit : b - h ≤ M) (hx : 0 ≤ x) (hm : x ≤ M) :
    (∀ y : Int, 0 ≤ y → y ≤ M → rowOverlap y a b h ≤ rowOverlap x a b h) ↔
      nlo a b h M ≤ x ∧ x ≤ nhi a b h M := by
  rw [← full_overlap_iff x a b h M ha hab hh hfit hx hm]
  constructor
  · intro best
    have hM : 0 ≤ M := by omega
    obtain ⟨hl, hu⟩ := nearest_legal x a b h M hM
    have hb := best _ hl hu
    rw [nearest_maximum x a b h M ha hab hh hfit hM] at hb
    exact Int.le_antisymm (overlap_bound x a b h hab hh) hb
  · intro he y _ _
    rw [he]
    exact overlap_bound y a b h hab hh

theorem nearest_unique (s x a b h M : Int) (ha : 0 ≤ a) (hab : a < b)
    (hh : 0 < h) (hfit : b - h ≤ M) (hx : 0 ≤ x) (hm : x ≤ M)
    (best : ∀ y : Int, 0 ≤ y → y ≤ M → rowOverlap y a b h ≤ rowOverlap x a b h)
    (hne : x ≠ nearestAB s a b h M) :
    distance (nearestAB s a b h M) s < distance x s := by
  obtain ⟨hl, hu⟩ := (optimal_iff_interval x a b h M ha hab hh hfit hx hm).mp best
  exact projection_strict _ _ s x hl hu hne

theorem row_products (r rows d : Nat) (hr : r < rows) (hd : 0 < d)
    (bound : rows * d ≤ 2^53) :
    r*d < (r+1)*d ∧ (r+1)*d ≤ rows*d ∧ (r+1)*d ≤ 2^53 := by
  have hb := Nat.mul_le_mul_right d hr
  rw [Nat.succ_mul] at hb
  rw [Nat.succ_mul]
  omega

theorem viewport_covers_document (s total h : Int) (a b : Int) (hc : total ≤ h) :
    nearestAB s a b h (max 0 (total - h)) = 0 := by
  have := nearest_legal s a b h (max 0 (total - h)) (by omega)
  omega

theorem row_reveal_unique (r rows d : Nat) (h s x : Int) (hr : r < rows)
    (hd : 0 < d) (hh : 0 < h) (bound : rows * d ≤ 2^53) :
    let a : Int := Int.ofNat (r*d)
    let b : Int := Int.ofNat ((r+1)*d)
    let M := max 0 (Int.ofNat (rows*d) - h)
    0 ≤ x → x ≤ M →
    (∀ y : Int, 0 ≤ y → y ≤ M → rowOverlap y a b h ≤ rowOverlap x a b h) →
    x ≠ nearestAB s a b h M → distance (nearestAB s a b h M) s < distance x s := by
  obtain ⟨hab, hb, _⟩ := row_products r rows d hr hd bound
  intro a b M hx hm best hne
  exact nearest_unique s x a b h M (Int.natCast_nonneg _) (Int.ofNat_lt.mpr hab)
    hh (Int.le_trans (Int.sub_le_sub_right (Int.ofNat_le.mpr hb) h) (Int.le_max_right _ _)) hx hm best hne

/-- Every successful movement has a representable absolute result and a local
    row in the document, even when its last row is incomplete. -/
theorem focusStep_result_row {start stop cols focus r : Nat} {d : Dir}
    (h : focusStep start stop cols focus d = some r) :
    let i := r - start
    let row := i / cols
    start ≤ r ∧ r < stop ∧ r ≤ 4294967295 ∧
      row * cols ≤ i ∧ i < (row + 1) * cols ∧ row < rowCount (stop - start) cols := by
  have valid : start ≤ r ∧ r < stop ∧ 0 < cols := by
    cases d with
    | left => have := focusStep_left h; omega
    | right => have := focusStep_right h; omega
    | up => have := focusStep_up h; omega
    | down => have := focusStep_down h; omega
  have bound : stop ≤ 4294967295 := by
    unfold focusStep at h
    split at h
    · omega
    · contradiction
  obtain ⟨lo, hi, hc⟩ := valid
  obtain ⟨a, b⟩ := row_bounds (r - start) cols hc
  exact ⟨lo, hi, by omega, a, b, row_lt_rowCount hc (by omega)⟩

theorem focusStep_invalid_iff (start stop cols focus : Nat) (d : Dir) :
    focusStep start stop cols focus d = none ↔
      cols = 0 ∨ focus < start ∨ stop ≤ focus ∨ 4294967295 < stop := by
  unfold focusStep
  split
  · simp only [Option.some_ne_none, false_iff]
    omega
  · simp only [true_iff]
    omega

/-- Down past the available cells of a partial last row lands on the last
    absolute page, including for nonzero document starts. -/
theorem focusStep_down_saturates {start stop cols focus : Nat}
    (hc : 0 < cols) (hs : start ≤ focus) (hf : focus < stop)
    (hu : stop ≤ 4294967295) (hp : stop ≤ focus + cols) :
    focusStep start stop cols focus .down = some (stop - 1) := by
  unfold focusStep
  rw [ite_eq_left ⟨hc, hs, hf, hu⟩]
  simp only [stepSize, target, Option.some.injEq]
  omega

/-- The refusal buffer is indexed by absolute page modulo its capacity.
    A nonempty window no longer than the buffer cannot alias two pages,
    even if the order of visible and overscan keys changes. -/
theorem refusal_slot_unique {start stop capacity a b : Nat}
    (bounded : stop - start ≤ capacity)
    (ha : start ≤ a ∧ a < stop) (hb : start ≤ b ∧ b < stop)
    (slot : a % capacity = b % capacity) :
    a = b ∧ a % capacity < capacity := by
  have pos : 0 < capacity := by omega
  have ea := Nat.div_add_mod a capacity
  have eb := Nat.div_add_mod b capacity
  refine ⟨?_, Nat.mod_lt _ pos⟩
  rcases Nat.lt_trichotomy (a / capacity) (b / capacity) with h | h | h
  · have gap := Nat.mul_le_mul_left capacity (Nat.succ_le_of_lt h)
    rw [Nat.mul_succ] at gap
    omega
  · rw [h, slot] at ea
    omega
  · have gap := Nat.mul_le_mul_left capacity (Nat.succ_le_of_lt h)
    rw [Nat.mul_succ] at gap
    omega

end CatalogView
