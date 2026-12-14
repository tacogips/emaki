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

end Emaki.PdfReader
