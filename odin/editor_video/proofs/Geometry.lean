import Std

-- Integer obligations for one axis. The floating-point conversion and the
-- native implementation are outside this contract. Apply each theorem to x
-- and y independently.
theorem destination_axis (lo hi : Int)
    (hlo : -(2^52) ≤ lo) (hhi : hi ≤ 2^52) (hlt : lo < hi) :
    0 < hi - lo ∧ hi - lo ≤ 2^53 ∧
    -(2^63) ≤ lo ∧ hi - lo ≤ 2^63 - 1 ∧
    lo ≤ (2^63 - 1) - (hi - lo) ∧ lo + (hi - lo) = hi := by
  omega

theorem clip_axis (left right target : Int)
    (htarget : 0 ≤ target ∧ target ≤ 16384)
    (hleft : 0 ≤ left) (horder : left ≤ right) (hright : right ≤ target) :
    0 ≤ left ∧ left ≤ right ∧ right ≤ target ∧
    0 ≤ right - left ∧ right - left ≤ 16384 ∧
    left ≤ (2^63 - 1) - (right - left) := by
  omega

theorem nonempty_clip_axis (left right : Int) (h : left < right) :
    0 < right - left := by
  omega

-- Derive the clip bounds from the intersection itself, rather than assuming
-- those bounds at the call site. The overlap hypothesis excludes empty clips.
theorem intersect_axis (lo hi target : Int)
    (htarget : 0 ≤ target ∧ target ≤ 16384)
    (hoverlap : max 0 lo < min target hi) :
    let left := max 0 lo
    let right := min target hi
    0 ≤ left ∧ left < right ∧ right ≤ target ∧
    0 < right - left ∧ right - left ≤ 16384 ∧
    left ≤ (2^63 - 1) - (right - left) := by
  dsimp
  omega

-- The production region also clips to a separately supplied interval.  Even
-- when that interval extends outside the target, a nonempty intersection
-- remains in bounds and its origin plus extent cannot overflow i64.
theorem intersect_clipped_axis (lo hi clipLo clipHi target : Int)
    (htarget : 0 ≤ target ∧ target ≤ 16384)
    (hoverlap : max (max 0 lo) clipLo < min (min target hi) clipHi) :
    let left := max (max 0 lo) clipLo
    let right := min (min target hi) clipHi
    0 ≤ left ∧ left < right ∧ right ≤ target ∧
    0 < right - left ∧ right - left ≤ 16384 ∧
    left ≤ (2^63 - 1) - (right - left) := by
  dsimp
  omega

-- The region planner computes both forward and reversed source offsets from
-- the first visible target pixel.  Besides being in range, those intermediate
-- subtractions must fit i64 before the orientation is applied.
theorem visible_source_offsets (lo hi first : Int)
    (hlo : -(2^52) ≤ lo) (hhi : hi ≤ 2^52)
    (hfirst : lo ≤ first ∧ first < hi) :
    0 ≤ first - lo ∧ first - lo < hi - lo ∧
    0 ≤ hi - first - 1 ∧ hi - first - 1 < hi - lo ∧
    first - lo ≤ 2^63 - 1 ∧ hi - first ≤ 2^63 - 1 := by
  omega

#print axioms destination_axis
#print axioms clip_axis
#print axioms nonempty_clip_axis
#print axioms intersect_axis
#print axioms intersect_clipped_axis
#print axioms visible_source_offsets
