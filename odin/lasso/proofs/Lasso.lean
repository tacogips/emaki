/-
  Lasso.lean: mathematical contract of odin/lasso (geometry.odin, sentence.odin,
  extract.odin, controller.odin).

  Scope. Everything here is about functions on `Int`, `Nat` and `List`. It does
  NOT cover the native i128 / uint types themselves, UTF-8 decoding, allocator
  behaviour, the adapter's fidelity to rich_layout or ownership; those are
  checked by the Odin tests (grid exhaustion, full-i32 fixtures, independent
  boundary sweeps, failing allocators, the Quint replay). No `sorry`, no
  `admit`, no added axioms; core Lean only (no Mathlib).

  Model.
    §1 numeric limits   exact bounds for i32 endpoint differences, products,
                        determinants (i128 headroom) and the truncating center.
    §2 segments         inclusive `onSeg`, endpoints, point segments, a
                        collinear-disjoint example and short-polygon exclusion.
    §3 hits             media provenance, crop enclosure (and absence exactly for
                        no hits) and span-envelope aggregation of reversed spans.
    §4 scalar index     boundaries are `off 0 < off 1 < ... < off m = n`. Floor,
                        reversed normalisation and both scans keep
                        0 ≤ lo ≤ f ≤ t ≤ hi ≤ m, hence the byte results are
                        boundaries inside [0, n].
    §5 controller       a reduced transition model of start/startAt, esc, publish and tick: emission
                        requires revision agreement, a miss on publish keeps the
                        budget, the budget never exceeds one tick while pending,
                        a terminal emission consumes the pending authority and
                        tokens never decrease.
-/

namespace Lasso

/-! ### §1 Numeric limits -/

/-- The difference of two i32 values has magnitude at most 2^32 - 1. -/
theorem diff_natAbs (a b : Int) (ha1 : -2147483648 ≤ a) (ha2 : a ≤ 2147483647)
    (hb1 : -2147483648 ≤ b) (hb2 : b ≤ 2147483647) :
    (b - a).natAbs ≤ 4294967295 := by
  omega

/-- The bound D = 2^32 - 1 is attained. -/
theorem diff_attained : (2147483647 : Int) - (-2147483648) = 4294967295 := by
  omega

/-- A product of two bounded differences has magnitude at most D*D. -/
theorem prod_natAbs (x y : Int) (hx : x.natAbs ≤ 4294967295) (hy : y.natAbs ≤ 4294967295) :
    (x * y).natAbs ≤ 18446744065119617025 := by
  rw [Int.natAbs_mul]
  exact Nat.le_trans (Nat.mul_le_mul hx hy) (by decide)

/-- Each independent term of a determinant is bounded by D*D, so the
    determinant is bounded by 2*D*D. -/
theorem det_natAbs (p q r s : Int)
    (hp : p.natAbs ≤ 4294967295) (hq : q.natAbs ≤ 4294967295)
    (hr : r.natAbs ≤ 4294967295) (hs : s.natAbs ≤ 4294967295) :
    (p * q - r * s).natAbs ≤ 36893488130239234050 := by
  have h1 := prod_natAbs p q hp hq
  have h2 := prod_natAbs r s hr hs
  first
    | omega
    | exact Nat.le_trans (Int.natAbs_sub_le _ _) (by omega)

/-- 2*D*D fits in i128 (< 2^127) with room to spare, so the widened
    arithmetic of `cross` cannot overflow. -/
theorem det_fits_i128 :
    (36893488130239234050 : Int) < 170141183460469231731687303715884105728 := by
  decide

/-- Three corners of the full i32 square reach D*D: no narrower type than
    i128 for the determinant would be safe, and i64 wraps for the product
    alone. -/
theorem det_attained :
    ((2147483647 : Int) - (-2147483648)) * ((2147483647 : Int) - (-2147483648)) -
      ((-2147483648 : Int) - (-2147483648)) * ((2147483647 : Int) - (-2147483648))
      = 18446744065119617025 := by
  decide

/-- The product D*D does not fit in i64 (2^63 - 1), which is why a 64-bit
    cross product is not enough. -/
theorem prod_exceeds_i64 : (9223372036854775807 : Int) < 18446744065119617025 := by
  decide

/-- Sum of two i32 values lies in [-2^32, 2^32 - 2]. -/
theorem center_sum_range (a b : Int) (ha1 : -2147483648 ≤ a) (ha2 : a ≤ 2147483647)
    (hb1 : -2147483648 ≤ b) (hb2 : b ≤ 2147483647) :
    -4294967296 ≤ a + b ∧ a + b ≤ 4294967294 := by
  omega

/-- Division by two truncating toward zero (Odin integer division). -/
def half (s : Int) : Int := if 0 ≤ s then s / 2 else -((-s) / 2)

theorem half_in_i32 (s : Int) (h1 : -4294967296 ≤ s) (h2 : s ≤ 4294967294) :
    -2147483648 ≤ half s ∧ half s ≤ 2147483647 := by
  unfold half
  split <;> omega

/-- For an ordered interval the integer center stays inside it. -/
theorem half_between (a b : Int) (h : a ≤ b) : a ≤ half (a + b) ∧ half (a + b) ≤ b := by
  unfold half
  split <;> omega

/-- Truncation toward zero, not flooring: (-3) / 2 = -1. -/
theorem half_neg_odd : half (-3) = -1 := by
  decide

/-! ### §2 Segments and short polygons -/

structure Pt where
  x : Int
  y : Int

def cross (a b c : Pt) : Int :=
  (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)

/-- Inclusive segment membership: collinear and inside the closed bounds. -/
def onSeg (a b p : Pt) : Prop :=
  cross a b p = 0 ∧ min a.x b.x ≤ p.x ∧ p.x ≤ max a.x b.x ∧
    min a.y b.y ≤ p.y ∧ p.y ≤ max a.y b.y

theorem onSeg_left (a b : Pt) : onSeg a b a := by
  unfold onSeg cross
  refine ⟨?_, ?_, ?_, ?_, ?_⟩
  all_goals first | omega | simp

theorem onSeg_right (a b : Pt) : onSeg a b b := by
  unfold onSeg cross
  have hc := Int.mul_comm (b.x - a.x) (b.y - a.y)
  refine ⟨?_, ?_, ?_, ?_, ?_⟩
  all_goals omega

/-- A point segment contains exactly its point. -/
theorem onSeg_point (a p : Pt) : onSeg a a p ↔ (p.x = a.x ∧ p.y = a.y) := by
  unfold onSeg cross
  constructor
  · intro h
    omega
  · intro h
    omega

/-- Collinear but disjoint: (6,0) is on the line through (0,0)-(5,0) but not on
    the segment. -/
theorem collinear_disjoint : ¬ onSeg ⟨0, 0⟩ ⟨5, 0⟩ ⟨6, 0⟩ := by
  simp only [onSeg, cross] <;> omega

/-- Overlap is a witness conjoined with the three-sample requirement. -/
def overlapsM (w : Prop) (poly : List Pt) : Prop := 3 ≤ poly.length ∧ w

theorem short_misses (w : Prop) (poly : List Pt) (h : poly.length < 3) :
    ¬ overlapsM w poly := by
  intro hh
  unfold overlapsM at hh
  exact Nat.lt_irrefl _ (Nat.lt_of_lt_of_le h hh.1)

/-! ### §3 Hits, media provenance, crop and envelopes -/

structure Box where
  x0 : Int
  y0 : Int
  x1 : Int
  y1 : Int

inductive Kind where
  | text (block lo hi : Nat)
  | media (id : Nat)

structure Tgt where
  box : Box
  kind : Kind

def mediaOf : Kind → Option Nat
  | .media i => some i
  | .text _ _ _ => none

def hits (ov : Box → Bool) (ts : List Tgt) : List Tgt :=
  ts.filter (fun t => ov t.box)

def mediaIds (hs : List Tgt) : List Nat :=
  hs.filterMap (fun t => mediaOf t.kind)

/-- Every reported media id comes from a target that overlaps. -/
theorem media_provenance (ov : Box → Bool) (ts : List Tgt) (i : Nat)
    (h : i ∈ mediaIds (hits ov ts)) :
    ∃ t, t ∈ ts ∧ ov t.box = true ∧ mediaOf t.kind = some i := by
  unfold mediaIds hits at h
  rw [List.mem_filterMap] at h
  obtain ⟨t, ht, hf⟩ := h
  rw [List.mem_filter] at ht
  exact ⟨t, ht.1, ht.2, hf⟩

def encl (o i : Box) : Prop := o.x0 ≤ i.x0 ∧ o.y0 ≤ i.y0 ∧ i.x1 ≤ o.x1 ∧ i.y1 ≤ o.y1

def joinBox (c b : Box) : Box :=
  ⟨min c.x0 b.x0, min c.y0 b.y0, max c.x1 b.x1, max c.y1 b.y1⟩

theorem encl_trans {a b c : Box} (h1 : encl a b) (h2 : encl b c) : encl a c := by
  unfold encl at *
  omega

theorem encl_joinBox_left (c b : Box) : encl (joinBox c b) c := by
  simp only [encl, joinBox] <;> omega

theorem encl_joinBox_right (c b : Box) : encl (joinBox c b) b := by
  simp only [encl, joinBox] <;> omega

theorem foldl_joinBox (bs : List Box) :
    ∀ c : Box, encl (bs.foldl joinBox c) c ∧ ∀ b, b ∈ bs → encl (bs.foldl joinBox c) b := by
  induction bs with
  | nil =>
    intro c
    refine ⟨?_, fun b hb => nomatch hb⟩
    show encl c c
    unfold encl
    omega
  | cons x xs ih =>
    intro c
    have ih' := ih (joinBox c x)
    refine ⟨?_, ?_⟩
    · exact encl_trans ih'.1 (encl_joinBox_left c x)
    · intro b hb
      rcases List.mem_cons.mp hb with h | h
      · rw [h]
        exact encl_trans ih'.1 (encl_joinBox_right c x)
      · exact ih'.2 b h

def cropOf : List Box → Option Box
  | [] => none
  | b :: bs => some (bs.foldl joinBox b)

/-- The crop is absent exactly for no hits. -/
theorem crop_none_iff (bs : List Box) : cropOf bs = none ↔ bs = [] := by
  cases bs <;> simp [cropOf]

/-- The crop encloses every hit box (media-only selections included). -/
theorem crop_encloses (bs : List Box) (c : Box) (h : cropOf bs = some c) :
    ∀ b, b ∈ bs → encl c b := by
  intro b hb
  cases bs with
  | nil => exact nomatch hb
  | cons x xs =>
    simp only [cropOf] at h
    cases h
    have key := foldl_joinBox xs x
    rcases List.mem_cons.mp hb with h' | h'
    · rw [h']
      exact key.1
    · exact key.2 b h'

/-- Merging a block's spans: each span first collapses at its own start
    (end := max start end), then the envelope takes min starts and max ends. -/
def mergeSpan (acc s : Nat × Nat) : Nat × Nat :=
  (min acc.1 s.1, max acc.2 (max s.1 s.2))

theorem merge_envelope (ss : List (Nat × Nat)) :
    ∀ acc : Nat × Nat,
      (ss.foldl mergeSpan acc).1 ≤ acc.1 ∧ acc.2 ≤ (ss.foldl mergeSpan acc).2 ∧
      ∀ s, s ∈ ss →
        (ss.foldl mergeSpan acc).1 ≤ s.1 ∧ max s.1 s.2 ≤ (ss.foldl mergeSpan acc).2 := by
  induction ss with
  | nil =>
    intro acc
    refine ⟨?_, ?_, fun s hs => nomatch hs⟩
    · exact Nat.le_refl _
    · exact Nat.le_refl _
  | cons x xs ih =>
    intro acc
    have ih' := ih (mergeSpan acc x)
    have e1 : (mergeSpan acc x).1 = min acc.1 x.1 := rfl
    have e2 : (mergeSpan acc x).2 = max acc.2 (max x.1 x.2) := rfl
    obtain ⟨i1, i2, i3⟩ := ih'
    have step : List.foldl mergeSpan acc (x :: xs) = List.foldl mergeSpan (mergeSpan acc x) xs := rfl
    rw [step]
    refine ⟨?_, ?_, ?_⟩
    · omega
    · omega
    · intro s hs
      rcases List.mem_cons.mp hs with h | h
      · rw [h]
        omega
      · exact i3 s h

/-- A reversed span (end < start) contributes its own start, never a smaller
    end: the corrected end is at least the start. -/
theorem reversed_collapse (f t : Nat) : f ≤ max f t := by
  omega

/-! ### §4 Scalar-index model of UTF-8 sentence expansion -/

/-- Greatest scalar index i ≤ k whose byte offset is ≤ p. -/
def floorIdx (off : Nat → Nat) (p : Nat) : Nat → Nat
  | 0 => 0
  | k + 1 => if off (k + 1) ≤ p then k + 1 else floorIdx off p k

theorem floor_spec (off : Nat → Nat) (h0 : off 0 = 0) (p : Nat) :
    ∀ k, floorIdx off p k ≤ k ∧ off (floorIdx off p k) ≤ p ∧
      ∀ j, j ≤ k → off j ≤ p → j ≤ floorIdx off p k := by
  intro k
  induction k with
  | zero =>
    have e0 : floorIdx off p 0 = 0 := rfl
    rw [e0]
    refine ⟨Nat.le_refl _, ?_, ?_⟩
    · rw [h0]
      exact Nat.zero_le _
    · intro j hj _
      exact hj
  | succ k ih =>
    obtain ⟨h1, h2, h3⟩ := ih
    have e : floorIdx off p (k + 1) = if off (k + 1) ≤ p then k + 1 else floorIdx off p k := rfl
    by_cases hc : off (k + 1) ≤ p
    · rw [e, ite_eq_left hc]
      exact ⟨Nat.le_refl _, hc, fun j hj _ => hj⟩
    · rw [e, ite_eq_right hc]
      refine ⟨by omega, h2, ?_⟩
      intro j hj hjp
      have hne : j ≠ k + 1 := by
        intro hx
        rw [hx] at hjp
        exact hc hjp
      exact h3 j (by omega) hjp

/-- Floor is monotone in the requested offset. -/
theorem floor_mono (off : Nat → Nat) (h0 : off 0 = 0) (m p q : Nat) (hpq : p ≤ q) :
    floorIdx off p m ≤ floorIdx off q m := by
  have hp := floor_spec off h0 p m
  have hq := floor_spec off h0 q m
  exact hq.2.2 _ hp.1 (Nat.le_trans hp.2.1 hpq)

/-- The left scan walks over preceding non-terminators and stops after a
    terminator (index k + 1 is one past it) or at 0. -/
def leftScan (term : Nat → Bool) : Nat → Nat
  | 0 => 0
  | k + 1 => if term k = true then k + 1 else leftScan term k

theorem leftScan_le (term : Nat → Bool) : ∀ k, leftScan term k ≤ k := by
  intro k
  induction k with
  | zero => exact Nat.le_refl _
  | succ k ih =>
    have e : leftScan term (k + 1) = if term k = true then k + 1 else leftScan term k := rfl
    by_cases hc : term k = true
    · rw [e, ite_eq_left hc]
      all_goals exact Nat.le_refl _
    · rw [e, ite_eq_right hc]
      omega

theorem leftScan_clean (term : Nat → Bool) :
    ∀ k i, leftScan term k ≤ i → i < k → term i = false := by
  intro k
  induction k with
  | zero =>
    intro i _ hi
    exact absurd hi (Nat.not_lt_zero _)
  | succ k ih =>
    intro i h1 h2
    have e : leftScan term (k + 1) = if term k = true then k + 1 else leftScan term k := rfl
    by_cases hc : term k = true
    · rw [e, ite_eq_left hc] at h1
      exact absurd h2 (by omega)
    · rw [e, ite_eq_right hc] at h1
      by_cases hik : i = k
      · rw [hik]
        simpa using hc
      · exact ih i h1 (by omega)

/-- The right scan consumes through the first terminator or stops at m. -/
def rightScan (term : Nat → Bool) (m : Nat) : Nat → Nat → Nat
  | 0, i => i
  | f + 1, i => if i < m then (if term i = true then i + 1 else rightScan term m f (i + 1)) else i

theorem rightScan_bounds (term : Nat → Bool) (m : Nat) :
    ∀ f i, i ≤ m → i ≤ rightScan term m f i ∧ rightScan term m f i ≤ m := by
  intro f
  induction f with
  | zero =>
    intro i hi
    have e : rightScan term m 0 i = i := rfl
    rw [e]
    exact ⟨Nat.le_refl _, hi⟩
  | succ f ih =>
    intro i hi
    have e : rightScan term m (f + 1) i =
        if i < m then (if term i = true then i + 1 else rightScan term m f (i + 1)) else i := rfl
    rw [e]
    by_cases hlt : i < m
    · rw [ite_eq_left hlt]
      by_cases ht : term i = true
      · rw [ite_eq_left ht]
        exact ⟨Nat.le_succ _, hlt⟩
      · rw [ite_eq_right ht]
        have := ih (i + 1) hlt
        exact ⟨Nat.le_trans (Nat.le_succ _) this.1, this.2⟩
    · rw [ite_eq_right hlt]
      exact ⟨Nat.le_refl _, hi⟩

/-- Exact stop condition of the right scan, with fuel at least the distance to
    the end (`m - i ≤ f`): it either reaches `m` having seen no terminator in
    `[i, m)`, or stops one past the first terminator `j`, with every scalar in
    `[i, j)` a non-terminator. This is the right-hand analogue of `leftScan_clean`. -/
theorem rightScan_stops (term : Nat → Bool) (m : Nat) :
    ∀ f i, i ≤ m → m - i ≤ f →
      (rightScan term m f i = m ∧ ∀ k, i ≤ k → k < m → term k = false) ∨
      (∃ j, i ≤ j ∧ j < m ∧ term j = true ∧ rightScan term m f i = j + 1 ∧
        ∀ k, i ≤ k → k < j → term k = false) := by
  intro f
  induction f with
  | zero =>
    intro i hi hf
    have e : rightScan term m 0 i = i := rfl
    left
    refine ⟨?_, ?_⟩
    · rw [e]
      omega
    · intro k h1 h2
      exact absurd h2 (by omega)
  | succ f ih =>
    intro i hi hf
    have e : rightScan term m (f + 1) i =
        if i < m then (if term i = true then i + 1 else rightScan term m f (i + 1)) else i := rfl
    by_cases hlt : i < m
    · by_cases ht : term i = true
      · right
        refine ⟨i, Nat.le_refl _, hlt, ht, ?_, ?_⟩
        · rw [e, ite_eq_left hlt, ite_eq_left ht]
        · intro k h1 h2
          exact absurd h2 (by omega)
      · have hnt : term i = false := by simpa using ht
        have step : rightScan term m (f + 1) i = rightScan term m f (i + 1) := by
          rw [e, ite_eq_left hlt, ite_eq_right ht]
        rcases ih (i + 1) hlt (by omega) with ⟨hr, hc⟩ | ⟨j, h1, h2, h3, h4, h5⟩
        · left
          refine ⟨by rw [step]; exact hr, ?_⟩
          intro k hk1 hk2
          by_cases hki : k = i
          · rw [hki]
            exact hnt
          · exact hc k (by omega) hk2
        · right
          refine ⟨j, by omega, h2, h3, by rw [step]; exact h4, ?_⟩
          intro k hk1 hk2
          by_cases hki : k = i
          · rw [hki]
            exact hnt
          · exact h5 k (by omega) hk2
    · left
      refine ⟨?_, ?_⟩
      · rw [e, ite_eq_right hlt]
        omega
      · intro k h1 h2
        exact absurd h2 (by omega)

/-- Expansion on scalar indices: f ≤ t ≤ m are the floored endpoints (a reversed
    request already collapsed at f). The scan starts at the scalar before t
    when f < t, else at t. -/
def expandIdx (term : Nat → Bool) (m f t : Nat) : Nat × Nat :=
  (leftScan term f,
   max (rightScan term m (m - (if f < t then t - 1 else t)) (if f < t then t - 1 else t)) t)

theorem expand_bounds (term : Nat → Bool) (m f t : Nat) (hft : f ≤ t) (htm : t ≤ m) :
    (expandIdx term m f t).1 ≤ f ∧ f ≤ t ∧ t ≤ (expandIdx term m f t).2 ∧
      (expandIdx term m f t).2 ≤ m := by
  unfold expandIdx
  have hl := leftScan_le term f
  by_cases hlt : f < t
  · have hb := rightScan_bounds term m (m - (t - 1)) (t - 1) (by omega)
    simp only [ite_eq_left hlt]
    refine ⟨hl, hft, ?_, ?_⟩
    · omega
    · omega
  · have hb := rightScan_bounds term m (m - t) t htm
    simp only [ite_eq_right hlt]
    refine ⟨hl, hft, ?_, ?_⟩
    · omega
    · omega

/-- A reversed request collapses at f: the normalized end is never below f. -/
theorem normalized_end (f floorTo : Nat) : f ≤ max f floorTo := by
  omega

/-- Byte-level result: with strictly monotone offsets from 0 to n, the
    expanded byte pair lies inside [0, n] and encloses the floored request. -/
theorem expand_bytes (off : Nat → Nat) (term : Nat → Bool) (m n f t : Nat)
    (hmono : ∀ i j, i ≤ j → off i ≤ off j) (hm : off m = n) (hft : f ≤ t) (htm : t ≤ m) :
    off (expandIdx term m f t).1 ≤ off f ∧ off f ≤ off t ∧ off t ≤ off (expandIdx term m f t).2 ∧
      off (expandIdx term m f t).2 ≤ n := by
  have hb := expand_bounds term m f t hft htm
  obtain ⟨b1, b2, b3, b4⟩ := hb
  refine ⟨hmono _ _ b1, hmono _ _ b2, hmono _ _ b3, ?_⟩
  rw [← hm]
  exact hmono _ _ b4

/-! ### §5 Revision-gated controller (reduced model) -/

inductive Phase where
  | idle
  | drawing
  | pending
  deriving DecidableEq

structure S where
  phase : Phase
  token : Nat
  n : Nat
  ticks : Nat

inductive Ev where
  | none
  | emitted (tok : Nat)
  | cancelled (tok why : Nat)

/-- An attempt is ready only with a frame, a snapshot, equal revisions and the
    block present; the revision check precedes every read. -/
def ready (hasF hasS : Bool) (fr sn : Nat) (blk : Bool) : Bool :=
  hasF && hasS && decide (fr = sn) && blk

theorem ready_agree (hasF hasS : Bool) (fr sn : Nat) (blk : Bool)
    (h : ready hasF hasS fr sn blk = true) :
    hasF = true ∧ hasS = true ∧ fr = sn ∧ blk = true := by
  unfold ready at h
  simp only [Bool.and_eq_true, decide_eq_true_eq] at h
  obtain ⟨⟨⟨a, b⟩, c⟩, d⟩ := h
  exact ⟨a, b, c, d⟩

/-- Pending authority is consumed by the first completed attempt. -/
def finish (s : S) : S := { s with phase := Phase.idle, n := 0, ticks := 0 }

def publish (s : S) (tok : Nat) (r : Bool) : S × Ev :=
  if s.phase = Phase.pending ∧ tok = s.token then
    if r = true then (finish s, Ev.emitted s.token) else (s, Ev.none)
  else (s, Ev.none)

def tick (s : S) (tok : Nat) (r : Bool) : S × Ev :=
  if s.phase = Phase.pending ∧ tok = s.token then
    if r = true then (finish s, Ev.emitted s.token)
    else if s.ticks + 1 ≥ 2 then (finish s, Ev.cancelled s.token 3)
    else ({ s with ticks := s.ticks + 1 }, Ev.none)
  else (s, Ev.none)

def start (s : S) : S :=
  { s with phase := Phase.drawing, token := s.token + 1, n := 1, ticks := 0 }

/-- A miss on publish preserves the whole state, tick budget included. -/
theorem publish_miss (s : S) (tok : Nat) (hp : s.phase = Phase.pending) (ht : tok = s.token) :
    publish s tok false = (s, Ev.none) := by
  simp [publish, hp, ht]

/-- A delayed event for an obsolete token changes nothing and emits nothing. -/
theorem publish_obsolete (s : S) (tok : Nat) (r : Bool) (h : tok ≠ s.token) :
    publish s tok r = (s, Ev.none) := by
  simp [publish, h]

theorem tick_obsolete (s : S) (tok : Nat) (r : Bool) (h : tok ≠ s.token) :
    tick s tok r = (s, Ev.none) := by
  simp [tick, h]

/-- Once a stroke completes, a second delivery of the same token is silent. -/
theorem emit_once (s : S) (hp : s.phase = Phase.pending) :
    (publish (publish s s.token true).1 s.token true).2 = Ev.none := by
  have h1 : (publish s s.token true).1 = finish s := by
    simp [publish, hp]
  rw [h1]
  simp [publish, finish]

/-- Emission needs a pending stroke of that token, a successful attempt, and
    reports that stroke's token. -/
theorem publish_emits_current_token (s : S) (tok : Nat) (r : Bool) (k : Nat)
    (h : (publish s tok r).2 = Ev.emitted k) :
    s.phase = Phase.pending ∧ tok = s.token ∧ r = true ∧ k = s.token := by
  unfold publish at h
  by_cases hc : s.phase = Phase.pending ∧ tok = s.token
  · rw [ite_eq_left hc] at h
    by_cases hr : r = true
    · rw [ite_eq_left hr] at h
      have hk : s.token = k := by simpa using h
      exact ⟨hc.1, hc.2, hr, hk.symm⟩
    · rw [ite_eq_right hr] at h
      exact absurd h (by simp)
  · rw [ite_eq_right hc] at h
    exact absurd h (by simp)

/-- The tick budget of a pending stroke never exceeds one. -/
theorem tick_budget (s : S) (tok : Nat) (r : Bool)
    (h : s.phase = Phase.pending → s.ticks ≤ 1) :
    (tick s tok r).1.phase = Phase.pending → (tick s tok r).1.ticks ≤ 1 := by
  unfold tick
  by_cases hc : s.phase = Phase.pending ∧ tok = s.token
  · rw [ite_eq_left hc]
    by_cases hr : r = true
    · rw [ite_eq_left hr]
      intro hph
      simp [finish] at hph
    · rw [ite_eq_right hr]
      by_cases hb : s.ticks + 1 ≥ 2
      · rw [ite_eq_left hb]
        intro hph
        simp [finish] at hph
      · rw [ite_eq_right hb]
        intro _
        show s.ticks + 1 ≤ 1
        omega
  · rw [ite_eq_right hc]
    exact h

/-- Tokens never decrease, and a start increases the token by exactly one. -/
theorem start_token (s : S) : (start s).token = s.token + 1 := rfl

theorem publish_token (s : S) (tok : Nat) (r : Bool) : (publish s tok r).1.token = s.token := by
  unfold publish
  by_cases hc : s.phase = Phase.pending ∧ tok = s.token
  · rw [ite_eq_left hc]
    by_cases hr : r = true
    · rw [ite_eq_left hr]
      all_goals rfl
    · rw [ite_eq_right hr]
      all_goals rfl
  · rw [ite_eq_right hc]
    all_goals rfl

theorem tick_token (s : S) (tok : Nat) (r : Bool) : (tick s tok r).1.token = s.token := by
  unfold tick
  by_cases hc : s.phase = Phase.pending ∧ tok = s.token
  · rw [ite_eq_left hc]
    by_cases hr : r = true
    · rw [ite_eq_left hr]
      all_goals rfl
    · rw [ite_eq_right hr]
      by_cases hb : s.ticks + 1 ≥ 2
      · rw [ite_eq_left hb]
        all_goals rfl
      · rw [ite_eq_right hb]
        all_goals rfl
  · rw [ite_eq_right hc]
    all_goals rfl

/-- Emission by tick also requires agreeing revisions through `ready`. -/
theorem emit_needs_agreement (hasF hasS : Bool) (fr sn : Nat) (blk : Bool) (s : S) (tok : Nat)
    (k : Nat) (h : (tick s tok (ready hasF hasS fr sn blk)).2 = Ev.emitted k) :
    hasF = true ∧ hasS = true ∧ fr = sn ∧ blk = true := by
  unfold tick at h
  by_cases hc : s.phase = Phase.pending ∧ tok = s.token
  · rw [ite_eq_left hc] at h
    by_cases hr : ready hasF hasS fr sn blk = true
    · exact ready_agree _ _ _ _ _ hr
    · rw [ite_eq_right hr] at h
      by_cases hb : s.ticks + 1 ≥ 2
      · rw [ite_eq_left hb] at h
        exact absurd h (by simp)
      · rw [ite_eq_right hb] at h
        exact absurd h (by simp)
  · rw [ite_eq_right hc] at h
    exact absurd h (by simp)

/-- Escape cancels a Drawing or Pending stroke once (reason 1) and is silent
    when Idle. -/
def esc (s : S) : S × Ev :=
  if s.phase = Phase.idle then (s, Ev.none) else (finish s, Ev.cancelled s.token 1)

theorem esc_once (s : S) : (esc (esc s).1).2 = Ev.none := by
  by_cases h : s.phase = Phase.idle
  · simp [esc, h]
  · simp [esc, h, finish]

/-- A start replaces the stroke; only a Pending predecessor yields one
    Stale_Layout (reason 3) cancellation, for the replaced token. -/
def startAt (s : S) : S × Ev :=
  (start s, if s.phase = Phase.pending then Ev.cancelled s.token 3 else Ev.none)

theorem start_cancels_only_pending (s : S) (tok why : Nat)
    (h : (startAt s).2 = Ev.cancelled tok why) :
    s.phase = Phase.pending ∧ tok = s.token ∧ why = 3 := by
  unfold startAt at h
  by_cases hp : s.phase = Phase.pending
  · rw [ite_eq_left hp] at h
    injection h with h1 h2
    exact ⟨hp, h1.symm, h2.symm⟩
  · rw [ite_eq_right hp] at h
    exact absurd h (by simp)

/-! ### Exact scope of this file

Proved here: exact `i32`/`i128` arithmetic bounds for the overlap predicate
(§1-§2), extraction invariants over abstract hit lists (§3), scalar-index
sentence expansion and its byte-level enclosure including both scan stop
conditions (§4), and the reduced controller model of §5: `publish`, `tick`,
`start`, `startAt` and `esc` as pure transition functions over (phase, token,
sample count, ticks), with the readiness gate `ready`.

Not proved here (covered only by `session.qnt` plus ITF replay and by the Odin
tests): `release`'s polygon-size check and endpoint rollback, allocation
failure atomicity, UTF-8 validation, the Odin implementations themselves
(these are models of them, not extractions), and the geometry loops' edge
enumeration. The bridge between this file and the Odin code is by design review
and differential tests, not by a mechanical refinement proof. -/

end Lasso
