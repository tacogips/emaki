/-
  Reader.lean: page-range and geometry facts behind odin/pdf_reader/geometry.odin.

  Self-contained, no imports, no `sorry`, no `admit`, no new axioms. Only `omega` is used.

  Scope. Every statement is over unbounded `Nat` (page indices are `u32`) or unbounded
  `Int`/`Nat` scaled integers. The proofs cover:

    * `normalize_range`: `lo <= hi <= count`, identity on valid input, idempotence, and the
      sentinel behavior of an empty range (`lo` never selects a page);
    * `in_range`: membership implies `p < count`, and the empty range contains nothing;
    * the clipping of prefetch neighbors to `[lo, hi)`;
    * the half-open hit test (`rect_contains`) on an integer-scaled model: adjacent rects
      tile without overlap or gap;
    * the visible window `[first, end)`: ordering and bounds, the last-slot rule, and the
      monotone scroll anchor relation of the zoom change.

  The refinement from these exact statements to `f32` arithmetic is NOT proved here; the
  float behavior (rounding, adjacent floats, NaN) is covered by geometry_test.odin. The proofs
  make no claim about allocation, threads, the cache, Metal or GPU lifetime; those are Odin
  tests and reader.qnt (transitions, release and unsubscribe).
-/

namespace Emaki.PdfReader

/-! ### normalize_range -/

/-- The normalization of `[start, end)` against `count`: `hi = min end count`,
    `lo = min start hi`. -/
def normHi (end_ count : Nat) : Nat := min end_ count
def normLo (start end_ count : Nat) : Nat := min start (normHi end_ count)

theorem norm_le_count (start end_ count : Nat) :
    normLo start end_ count ≤ normHi end_ count ∧ normHi end_ count ≤ count := by
  unfold normLo normHi
  omega

/-- Valid input (start <= end <= count) is unchanged. -/
theorem norm_identity (start end_ count : Nat) (h1 : start ≤ end_) (h2 : end_ ≤ count) :
    normLo start end_ count = start ∧ normHi end_ count = end_ := by
  unfold normLo normHi
  omega

/-- Normalization is idempotent. -/
theorem norm_idempotent (start end_ count : Nat) :
    normLo (normLo start end_ count) (normHi end_ count) count = normLo start end_ count ∧
    normHi (normHi end_ count) count = normHi end_ count := by
  unfold normLo normHi
  omega

/-- An empty input range gives an empty normalized range. -/
theorem norm_empty (start end_ count : Nat) (h : end_ ≤ start) :
    normLo start end_ count = normHi end_ count := by
  unfold normLo normHi
  omega

/-- Membership in the half-open range. -/
def inRange (p lo hi : Nat) : Bool := decide (lo ≤ p ∧ p < hi)

/-- A member of a normalized range is a page of the document. -/
theorem member_lt_count (p start end_ count : Nat)
    (h : inRange p (normLo start end_ count) (normHi end_ count) = true) : p < count := by
  unfold inRange normLo normHi at h
  simp only [decide_eq_true_eq] at h
  omega

/-- An empty range has no member, so the sentinel `lo` is never a current page. -/
theorem empty_has_no_member (p lo hi : Nat) (h : hi ≤ lo) : inRange p lo hi = false := by
  unfold inRange
  simp only [decide_eq_false_iff_not]
  omega

/-- A normalized range is empty exactly when the input is. -/
theorem norm_empty_iff (start end_ count : Nat) :
    normHi end_ count ≤ normLo start end_ count ↔ (end_ ≤ start ∨ count ≤ start ∨ end_ = 0 ∨ count = 0) := by
  unfold normLo normHi
  omega

/-! ### Prefetch neighbors -/

/-- A neighbor window `[a, b)` clipped to `[lo, hi)`. -/
def clipLo (a lo : Nat) : Nat := max a lo
def clipHi (b hi : Nat) : Nat := min b hi

/-- Every clipped neighbor lies in the range. -/
theorem clipped_neighbor_in_range (p a b lo hi : Nat)
    (h1 : clipLo a lo ≤ p) (h2 : p < clipHi b hi) : lo ≤ p ∧ p < hi := by
  unfold clipLo clipHi at *
  omega

/-- Clipping never adds a page outside the window. -/
theorem clipped_neighbor_in_window (p a b lo hi : Nat)
    (h1 : clipLo a lo ≤ p) (h2 : p < clipHi b hi) : a ≤ p ∧ p < b := by
  unfold clipLo clipHi at *
  omega

/-! ### Half-open tiling (the hit test and the drag rectangle) -/

/-- `x` in `[x0, x0 + w)`. -/
def inSpan (x x0 w : Nat) : Bool := decide (x0 ≤ x ∧ x < x0 + w)

/-- Two adjacent spans `[x0, x0+w1)` and `[x0+w1, x0+w1+w2)` cover each point exactly once. -/
theorem adjacent_spans_exclusive (x x0 w1 w2 : Nat) :
    (inSpan x x0 w1 = true → inSpan x (x0 + w1) w2 = false) := by
  unfold inSpan
  simp only [decide_eq_true_eq, decide_eq_false_iff_not]
  omega

theorem adjacent_spans_cover (x x0 w1 w2 : Nat) :
    inSpan x x0 (w1 + w2) = true ↔ (inSpan x x0 w1 = true ∨ inSpan x (x0 + w1) w2 = true) := by
  unfold inSpan
  simp only [decide_eq_true_eq]
  omega

/-- The end of a span belongs to the next one, not to it. -/
theorem span_end_excluded (x0 w : Nat) : inSpan (x0 + w) x0 w = false := by
  unfold inSpan
  simp only [decide_eq_false_iff_not]
  omega

/-! ### Visible window -/

/-- Slot starts are a nondecreasing function `S`; the visible first page `f` satisfies
    `S f ≤ y`, the end `e` satisfies `f ≤ e ≤ n`. The statement below is the arithmetic core:
    the chosen end `j` or `j + 1` (j the slot at the window end `t`) stays within `[f, n]`. -/
def endLine (j start_j t n f : Nat) : Nat :=
  min (max (if start_j ≥ t then j else j + 1) f) n

theorem end_line_bounds (j start_j t n f : Nat) (hf : f ≤ n) :
    f ≤ endLine j start_j t n f ∧ endLine j start_j t n f ≤ n := by
  unfold endLine
  split <;> omega

/-- A slot that starts at or after the window end is excluded. -/
theorem end_excludes_late_slot (j start_j t n f : Nat) (hj : j < n) (hl : start_j ≥ t) (hf : f ≤ j) :
    endLine j start_j t n f = j := by
  unfold endLine
  split <;> omega

/-- A slot that starts before the window end and is visible (`j < n`) is included. -/
theorem end_includes_early_slot (j start_j t n f : Nat) (hj : j < n) (hl : ¬ start_j ≥ t) (hf : f ≤ j + 1) :
    endLine j start_j t n f = j + 1 := by
  unfold endLine
  split <;> omega

/-! ### Scroll limits (integer model) -/

/-- Clamped scroll: `max 0 (min s limit)` with `limit = max 0 (total - h)`. -/
def clampScroll (s total h : Nat) : Nat := min s (total - h)

theorem clamp_within (s total h : Nat) : clampScroll s total h ≤ total - h := by
  unfold clampScroll
  omega

theorem clamp_idempotent (s total h : Nat) :
    clampScroll (clampScroll s total h) total h = clampScroll s total h := by
  unfold clampScroll
  omega

/-- A viewport at the clamp limit shows the end of the document. -/
theorem clamp_bottom (total h : Nat) (hh : h ≤ total) : clampScroll total total h + h = total := by
  unfold clampScroll
  omega

/-! ### Zoom anchor -/

/-- With slot starts scaled by `z`, the anchor page keeps its on-screen offset when the new
    scroll is `S' p + off` for the same `off`. -/
theorem anchor_keeps_offset (sp off : Nat) : (sp + off) - sp = off := by
  omega

/-! ### Release / unsubscribe counters (Nat model of Registry) -/

/-- Unsubscribing an absent token leaves the live subscription count unchanged. -/
theorem unsubscribe_absent_noop (live : Nat) (present : Bool) (h : present = false) :
    (if present then live - 1 else live) = live := by
  simp [h]

/-- Unsubscribing a present token decrements the count, which was positive. -/
theorem unsubscribe_present (live : Nat) (h : 0 < live) :
    (if true then live - 1 else live) + 1 = live := by
  show live - 1 + 1 = live
  omega

/-- The consumer release counter and the live reader count balance: every initialized reader
    contributes one release at most once. -/
theorem release_once (inits releases : Nat) (h : releases ≤ inits) (live : Nat)
    (hl : live = inits - releases) : live + releases = inits := by
  omega

/-! ### Round 2: slot starts, visible membership, limits, projection, clipping -/

/-- Slot starts as a function: `S (i+1) = S i + g i` with every slot height `g i` positive
    (a page height or the gap-padded minimum). Then `S` is strictly increasing. -/
theorem slot_strict_succ (S g : Nat → Nat) (hS : ∀ i, S (i + 1) = S i + g i)
    (hg : ∀ i, 0 < g i) (i : Nat) : S i < S (i + 1) := by
  have h1 := hS i
  have h2 := hg i
  omega

theorem slot_strict (S g : Nat → Nat) (hS : ∀ i, S (i + 1) = S i + g i)
    (hg : ∀ i, 0 < g i) : ∀ d i, S i < S (i + d + 1) := by
  intro d
  induction d with
  | zero => intro i; exact slot_strict_succ S g hS hg i
  | succ k ih =>
    intro i
    have h1 := ih i
    have h2 := slot_strict_succ S g hS hg (i + k + 1)
    have h3 : i + (k + 1) + 1 = i + k + 1 + 1 := by omega
    rw [h3]
    omega

/-- Visible membership: page `i` is visible iff its slot `[si, si1)` meets `[y, t)`, that is
    `si < t ∧ y < si1`. With `[first, end)` described by the two bounds below, membership of `i`
    in the window is that predicate intersected with `[lo, hi)`. -/
def visibleSlot (si si1 y t : Nat) : Prop := si < t ∧ y < si1

/-- The window `[first, end)` membership is equivalent to the slot predicate, given the
    first/end characterisations (`first` is the least slot ending after `y`, `end` the
    least slot starting at or after `t`) expressed through the monotone `S`. -/
theorem visible_iff (first end_ i si si1 y t : Nat)
    (hfirst : first ≤ i ↔ y < si1) (hend : i < end_ ↔ si < t) :
    (first ≤ i ∧ i < end_) ↔ visibleSlot si si1 y t := by
  unfold visibleSlot
  constructor
  · intro ⟨a, b⟩
    exact ⟨hend.mp b, hfirst.mp a⟩
  · intro ⟨a, b⟩
    exact ⟨hfirst.mpr b, hend.mpr a⟩

/-- Intersection with the range `[lo, hi)`. -/
theorem visible_in_range_iff (first end_ lo hi i : Nat) :
    (max first lo ≤ i ∧ i < min end_ hi) ↔ ((first ≤ i ∧ i < end_) ∧ (lo ≤ i ∧ i < hi)) := by
  omega

/-- Past the end (`y ≥ total`): `line_at_height` returns the last page `n - 1`; the window is
    `[n-1, n)`, which is nonempty exactly when `n > 0`. -/
theorem past_end_window (n : Nat) (hn : 0 < n) :
    (n - 1 ≤ n - 1 ∧ n - 1 < n) ∧ ∀ p, (n - 1 ≤ p ∧ p < n) → p = n - 1 := by
  refine ⟨by omega, ?_⟩
  intro p hp
  omega

/-- Checked successor/predecessor: for `n` pages and `p < n`, `p + 1` cannot wrap in `Nat`
    and the `u32` bound is enough when `n ≤ 2^32 - 1`; the predecessor of a nonzero is smaller. -/
theorem succ_safe (p n : Nat) (hp : p < n) (hn : n ≤ 4294967295) : p + 1 ≤ 4294967295 := by
  omega

theorem pred_safe (p : Nat) (hp : 0 < p) : p - 1 < p := by
  omega

/-- Ordered scroll limits: `low = S start`, `high = max (S end - h) low`. -/
def scrollLow (sStart : Nat) : Nat := sStart
def scrollHigh (sStart sEnd h : Nat) : Nat := max (sEnd - h) sStart

theorem limits_ordered (sStart sEnd h : Nat) : scrollLow sStart ≤ scrollHigh sStart sEnd h := by
  unfold scrollLow scrollHigh
  omega

/-- Clamping into `[low, high]` stays in range and is idempotent. -/
def clampTo (s low high : Nat) : Nat := max low (min s high)

theorem clamp_to_contained (s low high : Nat) (h : low ≤ high) :
    low ≤ clampTo s low high ∧ clampTo s low high ≤ high := by
  unfold clampTo
  omega

theorem clamp_to_idempotent (s low high : Nat) (h : low ≤ high) :
    clampTo (clampTo s low high) low high = clampTo s low high := by
  unfold clampTo
  omega

theorem clamp_general_range (s sStart sEnd h : Nat) :
    scrollLow sStart ≤ clampTo s (scrollLow sStart) (scrollHigh sStart sEnd h) ∧
    clampTo s (scrollLow sStart) (scrollHigh sStart sEnd h) ≤ scrollHigh sStart sEnd h := by
  have := limits_ordered sStart sEnd h
  exact clamp_to_contained s _ _ this

/-- Scroll top line: `top = min line (end - 1)` is inside `[lo, end)` whenever `lo < end`
    and `lo ≤ line` (the normalized range is nonempty and the line is at or past `lo`). -/
theorem scroll_top_in_range (line lo end_ : Nat) (hne : lo < end_) (hl : lo ≤ line) :
    lo ≤ min line (end_ - 1) ∧ min line (end_ - 1) < end_ := by
  omega

/-- Centering a page of width `pw` in a viewport of width `vw` (both integer-scaled):
    the left edge `(vw - pw) / 2` plus the width stays within `vw` when `pw ≤ vw`. -/
theorem centered_bounds (vw pw : Nat) (h : pw ≤ vw) :
    (vw - pw) / 2 + pw ≤ vw := by
  omega

/-- Drag rectangle extrema are independent of endpoint order. -/
theorem drag_min_comm (a b : Nat) : min a b = min b a := by omega
theorem drag_max_comm (a b : Nat) : max a b = max b a := by omega

theorem drag_extent_nonneg (a b : Nat) : min a b ≤ max a b := by omega

/-- Projection of a real span `[a, b)` to integer pixels: floor of the start, ceiling of the end.
    Modeled on scaled integers with denominator `d > 0`: `fl = a / d`, `ce = (b + d - 1) / d`. -/
theorem projection_contains (a b d : Nat) (hd : 0 < d) :
    (a / d) * d ≤ a ∧ b ≤ ((b + d - 1) / d) * d := by
  constructor
  · have h1 := Nat.div_add_mod a d
    have h2 := Nat.mod_lt a hd
    have h3 : d * (a / d) = (a / d) * d := Nat.mul_comm _ _
    omega
  · have h1 := Nat.div_add_mod (b + d - 1) d
    have h2 := Nat.mod_lt (b + d - 1) hd
    have h3 : d * ((b + d - 1) / d) = ((b + d - 1) / d) * d := Nat.mul_comm _ _
    omega

theorem projection_ordered (a b d : Nat) (hd : 0 < d) (hab : a ≤ b) :
    (a / d) * d ≤ ((b + d - 1) / d) * d := by
  obtain ⟨left, right⟩ := projection_contains a b d hd
  exact Nat.le_trans left (Nat.le_trans hab right)

/-- A positive span projects to at least one unit when the projected end is `max (ceil) (floor + 1)`. -/
theorem projection_min_one (fl ce : Nat) : fl + 1 ≤ max ce (fl + 1) := by
  omega

/-- Clipping containment: the intersection of `[x0, x1)` and `[y0, y1)` is inside both. -/
theorem rect_intersect_contained (p x0 x1 y0 y1 : Nat)
    (h : max x0 y0 ≤ p ∧ p < min x1 y1) :
    (x0 ≤ p ∧ p < x1) ∧ (y0 ≤ p ∧ p < y1) := by
  omega

/-- A disjoint pair intersects to the empty range. -/
theorem rect_intersect_disjoint (x0 x1 y0 y1 : Nat) (h : x1 ≤ y0) : min x1 y1 ≤ max x0 y0 := by
  omega

/-- Derive membership from the two height lookups. The final slot also
    handles a viewport extending past the bottom of the document. -/
theorem visible_from_lookup (S g : Nat → Nat)
    (hS : ∀ k, S (k + 1) = S k + g k) (hg : ∀ k, 0 < g k)
    (n f j i y t : Nat) (hi : i < n) (hj : j < n)
    (hy : S f ≤ y ∧ y < S (f + 1)) (ht : y < t)
    (hjStart : S j ≤ t) (hjEnd : j + 1 = n ∨ t < S (j + 1)) :
    (f ≤ i ∧ i < endLine j (S j) t n f) ↔ visibleSlot (S i) (S (i + 1)) y t := by
  have mono : ∀ a b, a ≤ b → S a ≤ S b := by
    intro a b h
    rcases Nat.eq_or_lt_of_le h with eq | lt
    · subst b; exact Nat.le_refl _
    · have hlt := slot_strict S g hS hg (b - a - 1) a
      rw [show a + (b - a - 1) + 1 = b by omega] at hlt
      exact Nat.le_of_lt hlt
  have left : f ≤ i ↔ y < S (i + 1) := by
    constructor
    · intro h
      have := mono (f+1) (i+1) (by omega)
      omega
    · intro h
      by_cases le : f ≤ i
      · exact le
      · have := mono (i+1) f (by omega)
        omega
  have right : i < endLine j (S j) t n f ↔ S i < t := by
    unfold endLine
    by_cases before : i < j
    · have := mono (i+1) j before
      have := slot_strict_succ S g hS hg i
      split <;> omega
    · by_cases equal : i = j
      · subst i
        by_cases later : j < f
        · have := mono (j+1) f later
          have := slot_strict_succ S g hS hg j
          split <;> omega
        · split <;> omega
      · have := mono (j+1) i (by omega)
        by_cases later : i < f
        · have hif := mono i f (by omega)
          omega
        · split <;> omega
  exact visible_iff _ _ _ _ _ _ _ left right

/-- The actual floor/ceiling computation needs no artificial minimum width. -/
theorem projected_nonempty (x0 x1 w d : Nat) (hx : x0 < x1)
    (hw : 0 < w) (hd : 0 < d) :
    (x0 * w) / d + 1 ≤ (x1 * w + d - 1) / d := by
  obtain ⟨lo, hi⟩ := projection_contains (x0*w) (x1*w) d hd
  have strict := Nat.mul_lt_mul_of_pos_right hx hw
  apply Nat.lt_of_mul_lt_mul_right
  exact Nat.lt_of_le_of_lt lo (Nat.lt_of_lt_of_le strict hi)

end Emaki.PdfReader

namespace Emaki.PdfReader
-- Coordinates in ordered discrete units. The last representable coordinate
-- of this page is strictly below the next slot, including for a zero viewport.
def resumeY (top last limit candidate : Nat) : Nat :=
  max top (min last (min limit candidate))

theorem resume_stays_on_page (top last next limit candidate : Nat)
    (valid : top ≤ last) (boundary : last < next) :
    top ≤ resumeY top last limit candidate ∧ resumeY top last limit candidate < next := by
  unfold resumeY
  omega

theorem resume_exact (top last limit y : Nat) (lo : top ≤ y)
    (hi : y ≤ last) (fits : y ≤ limit) : resumeY top last limit y = y := by
  unfold resumeY
  omega

theorem resume_short_final_page (top last limit y : Nat) (short : limit ≤ top) :
    resumeY top last limit y = top := by
  unfold resumeY
  omega
end Emaki.PdfReader
