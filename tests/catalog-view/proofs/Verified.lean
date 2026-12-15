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

end CatalogView
