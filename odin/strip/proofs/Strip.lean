/-
  Strip.lean: mathematical model of odin/strip geometry and index repair, with proofs.

  Scope. Everything here is about functions over `Nat`/`Int` that restate the
  integer formulas in odin/strip/geometry.odin and strip.odin:

    * saturated column prefixes (monotone, separated, plateau at MAXC),
    * the widened ratio width `min (v * n / d) MAXC` and its exact floor bounds,
    * the camera target: for every center mode a fitting span stays contained,
    * clamped signed focus and active-index shifts, including i64 extremes,
    * active-index and focus repair after removing one position,
    * the early-stopping visibility scan is exactly "nonempty intersection".

  `MAXC` is 2^64 - 1; `Nat` is unbounded, so a product such as `v * n` is the
  exact (widened) product the native code forms in u128.

  Not covered (checked by Odin tests, Quint replay and review): native memory,
  allocator failure atomicity, aliasing, event order, and the correspondence
  between these functions and the Odin source. No sorry, admit or axiom is used.
-/

namespace Emaki.Strip

local notation "MAXC" => 18446744073709551615

/-! ## Saturated prefixes -/

/-- Saturating coordinate addition. -/
def satAdd (a b : Nat) : Nat := min (a + b) MAXC

/-- Clipped right edge of a column at left edge `l` with resolved width `w`. -/
def rightEdge (l w : Nat) : Nat := satAdd l w

/-- Left edge of the next column: right edge plus the gap, saturated. -/
def nextLeft (g l w : Nat) : Nat := satAdd (satAdd l w) g

theorem satAdd_le (a b : Nat) : satAdd a b ≤ MAXC := by
  unfold satAdd
  omega

theorem le_satAdd (a b : Nat) (ha : a ≤ MAXC) : a ≤ satAdd a b := by
  unfold satAdd
  omega

/-- A column never ends before it starts. -/
theorem left_le_right (l w : Nat) (hl : l ≤ MAXC) : l ≤ rightEdge l w := by
  unfold rightEdge
  exact le_satAdd l w hl

/-- Separation: a column ends no later than the next one starts. -/
theorem right_le_next (g l w : Nat) : rightEdge l w ≤ nextLeft g l w := by
  unfold rightEdge nextLeft satAdd
  omega

theorem right_le_max (l w : Nat) : rightEdge l w ≤ MAXC := satAdd_le l w

theorem next_le_max (g l w : Nat) : nextLeft g l w ≤ MAXC := satAdd_le _ _

theorem left_le_next (g l w : Nat) (hl : l ≤ MAXC) : l ≤ nextLeft g l w :=
  Nat.le_trans (left_le_right l w hl) (right_le_next g l w)

/-- Away from saturation the prefix is the exact sum. -/
theorem next_exact (g l w : Nat) (h : l + w + g ≤ MAXC) : nextLeft g l w = l + w + g := by
  unfold nextLeft satAdd
  omega

/-- A positive width that does not saturate gives a nonempty span. -/
theorem right_strict (l w : Nat) (hw : 1 ≤ w) (h : l + w ≤ MAXC) : l < rightEdge l w := by
  unfold rightEdge satAdd
  omega

/-- Once a prefix reaches MAXC it stays there (a saturated tail is [MAXC, MAXC)). -/
theorem plateau (g w : Nat) : nextLeft g MAXC w = MAXC := by
  unfold nextLeft satAdd
  omega

/-- Left edge after laying out a list of resolved widths. -/
def edgeAfter (g : Nat) : Nat → List Nat → Nat
  | l, [] => l
  | l, w :: ws => edgeAfter g (nextLeft g l w) ws

theorem edgeAfter_le_max (g : Nat) : ∀ (ws : List Nat) (l : Nat), l ≤ MAXC → edgeAfter g l ws ≤ MAXC := by
  intro ws
  induction ws with
  | nil =>
    intro l hl
    simp only [edgeAfter]
    exact hl
  | cons w ws ih =>
    intro l _
    simp only [edgeAfter]
    exact ih (nextLeft g l w) (next_le_max g l w)

theorem edgeAfter_ge (g : Nat) : ∀ (ws : List Nat) (l : Nat), l ≤ MAXC → l ≤ edgeAfter g l ws := by
  intro ws
  induction ws with
  | nil =>
    intro l _
    simp only [edgeAfter]
    exact Nat.le_refl l
  | cons w ws ih =>
    intro l hl
    simp only [edgeAfter]
    exact Nat.le_trans (left_le_next g l w hl) (ih (nextLeft g l w) (next_le_max g l w))

/-- (index, left, right) for each column, as the forward scan produces them. -/
def mkSpans (g : Nat) : Nat → Nat → List Nat → List (Nat × Nat × Nat)
  | _, _, [] => []
  | i, l, w :: ws => (i, l, rightEdge l w) :: mkSpans g (i + 1) (nextLeft g l w) ws

theorem mkSpans_lefts_ge (g : Nat) :
    ∀ (ws : List Nat) (i l : Nat), l ≤ MAXC → ∀ a ∈ mkSpans g i l ws, l ≤ a.2.1 := by
  intro ws
  induction ws with
  | nil =>
    intro i l _ a ha
    simp [mkSpans] at ha
  | cons w ws ih =>
    intro i l hl a ha
    simp only [mkSpans] at ha
    rcases List.mem_cons.mp ha with h | h
    · subst h
      exact Nat.le_refl l
    · exact Nat.le_trans (left_le_next g l w hl) (ih (i + 1) (nextLeft g l w) (next_le_max g l w) a h)

/-- Monotone prefixes: left edges never decrease along the strip. -/
theorem mkSpans_monotone (g : Nat) :
    ∀ (ws : List Nat) (i l : Nat), l ≤ MAXC →
      List.Pairwise (fun (a b : Nat × Nat × Nat) => a.2.1 ≤ b.2.1) (mkSpans g i l ws) := by
  intro ws
  induction ws with
  | nil =>
    intro i l _
    simp [mkSpans]
  | cons w ws ih =>
    intro i l hl
    simp only [mkSpans]
    rw [List.pairwise_cons]
    refine ⟨?_, ih (i + 1) (nextLeft g l w) (next_le_max g l w)⟩
    intro a' ha'
    exact Nat.le_trans (left_le_next g l w hl)
      (mkSpans_lefts_ge g ws (i + 1) (nextLeft g l w) (next_le_max g l w) a' ha')

/-- Separation: every earlier column ends no later than any later column starts. -/
theorem mkSpans_separated (g : Nat) :
    ∀ (ws : List Nat) (i l : Nat), l ≤ MAXC →
      List.Pairwise (fun (a b : Nat × Nat × Nat) => a.2.2 ≤ b.2.1) (mkSpans g i l ws) := by
  intro ws
  induction ws with
  | nil =>
    intro i l _
    simp [mkSpans]
  | cons w ws ih =>
    intro i l _
    simp only [mkSpans]
    rw [List.pairwise_cons]
    refine ⟨?_, ih (i + 1) (nextLeft g l w) (next_le_max g l w)⟩
    intro a' ha'
    exact Nat.le_trans (right_le_next g l w)
      (mkSpans_lefts_ge g ws (i + 1) (nextLeft g l w) (next_le_max g l w) a' ha')

/-! ## Widened ratio widths -/

/-- Width of a proportion: the exact quotient of the widened product, saturated. -/
def ratio (v n d : Nat) : Nat := min (v * n / d) MAXC

theorem ratio_le_max (v n d : Nat) : ratio v n d ≤ MAXC := by
  unfold ratio
  exact Nat.min_le_right _ _

theorem ratio_exact (v n d : Nat) (h : v * n / d ≤ MAXC) : ratio v n d = v * n / d := by
  unfold ratio
  exact Nat.min_eq_left h

theorem ratio_saturates (v n d : Nat) (h : MAXC < v * n / d) : ratio v n d = MAXC := by
  unfold ratio
  exact Nat.min_eq_right (Nat.le_of_lt h)

/-- Exact floor bounds: `ratio * d ≤ v * n < (ratio + 1) * d` when unsaturated. -/
theorem ratio_floor (v n d : Nat) (hd : 0 < d) (h : v * n / d ≤ MAXC) :
    ratio v n d * d ≤ v * n ∧ v * n < (ratio v n d + 1) * d := by
  rw [ratio_exact v n d h]
  exact ⟨Nat.div_mul_le_self (v * n) d, (Nat.div_lt_iff_lt_mul hd).mp (Nat.lt_add_one _)⟩

/-- The widened product of a u64 viewport and a u32 numerator fits in u128. -/
theorem product_fits (v n : Nat) (hv : v ≤ MAXC) (hn : n ≤ 4294967295) :
    v * n < 340282366920938463463374607431768211456 :=
  Nat.lt_of_le_of_lt (Nat.mul_le_mul hv hn) (by decide)

theorem ratio_max_double : ratio MAXC 2 2 = MAXC := by decide

theorem ratio_max_two_thirds : ratio MAXC 2 3 = 12297829382473034410 := by decide

/-! ## Camera target -/

inductive Center where
  | never
  | always
  | onOverflow

def centered (l r v : Nat) : Nat := l - (v - (r - l)) / 2

/-- Automatic camera target for the span [l, r) in a viewport of width `v`
at camera `x`. A span at least as wide as the viewport aligns left. -/
def target : Center → Nat → Nat → Nat → Nat → Nat
  | .always, l, r, v, _ => if v ≤ r - l then l else centered l r v
  | .onOverflow, l, r, v, x =>
      if v ≤ r - l then l
      else if l < x ∨ min (x + v) MAXC < r then centered l r v else x
  | .never, l, r, v, x =>
      if v ≤ r - l then l
      else if l < x then l
      else if min (x + v) MAXC < r then r - v else x

/-- For every mode and every camera, a fitting span ends up fully contained. -/
theorem target_contains (c : Center) (l r v x : Nat) (hlr : l ≤ r) (hr : r ≤ MAXC)
    (hfit : r - l < v) :
    target c l r v x ≤ l ∧ r ≤ min (target c l r v x + v) MAXC := by
  cases c <;> simp only [target, centered] <;> (repeat' split) <;> omega

/-- Exact fit (`r - l = v`) and every fitting span: the span stays contained. -/
theorem target_contains_le (c : Center) (l r v x : Nat) (hlr : l ≤ r) (hr : r ≤ MAXC)
    (hfit : r - l ≤ v) :
    target c l r v x ≤ l ∧ r ≤ min (target c l r v x + v) MAXC := by
  cases c <;> simp only [target, centered] <;> (repeat' split) <;> omega

theorem target_wide (c : Center) (l r v x : Nat) (h : v ≤ r - l) : target c l r v x = l := by
  cases c <;> simp only [target] <;> (repeat' split) <;> omega

theorem target_never_example : target .never 300 400 200 0 = 200 := by decide

theorem target_always_example : target .always 300 400 200 0 = 250 := by decide

theorem target_overflow_example : target .onOverflow 300 400 200 0 = 250 := by decide

/-- Never keeps a camera that already contains the span. -/
theorem target_never_stable (l r v x : Nat) (hl : x ≤ l) (hr : r ≤ min (x + v) MAXC)
    (hfit : r - l < v) : target .never l r v x = x := by
  simp only [target]
  repeat' split
  all_goals omega

/-! ## Clamped signed shifts -/

/-- New index after moving `d` (any sign) inside `n` slots; slots are 0..n-1. -/
def shifted (i : Nat) (d : Int) (n : Nat) : Nat :=
  (max 0 (min ((i : Int) + d) ((n : Int) - 1))).toNat

theorem shifted_lt (i : Nat) (d : Int) (n : Nat) (hn : 0 < n) : shifted i d n < n := by
  unfold shifted
  omega

theorem shifted_zero (i n : Nat) (hi : i < n) : shifted i 0 n = i := by
  unfold shifted
  omega

theorem shifted_low (i : Nat) (d : Int) (n : Nat) (h : d ≤ -(i : Int)) :
    shifted i d n = 0 := by
  unfold shifted
  omega

theorem shifted_high (i : Nat) (d : Int) (n : Nat) (hn : 0 < n) (h : (n : Int) ≤ (i : Int) + d) :
    shifted i d n = n - 1 := by
  unfold shifted
  omega

/-- i64 minimum and maximum clamp to the first and last slot. -/
theorem shifted_i64_min (i n : Nat) (hi : i ≤ 9223372036854775807) :
    shifted i (-9223372036854775808) n = 0 := by
  unfold shifted
  omega

theorem shifted_i64_max (i n : Nat) (hn : 0 < n) (hnn : n ≤ 9223372036854775807) :
    shifted i 9223372036854775807 n = n - 1 := by
  unfold shifted
  omega

/-- The i128 sum of a native index and an i64 step cannot overflow. -/
theorem shift_sum_fits (i : Nat) (d : Int) (hi : i ≤ 9223372036854775807)
    (hd1 : -9223372036854775808 ≤ d) (hd2 : d ≤ 9223372036854775807) :
    -170141183460469231731687303715884105728 ≤ (i : Int) + d ∧
      (i : Int) + d < 170141183460469231731687303715884105728 := by
  omega

/-! ## Active-index and focus repair -/

/-- Index after removing position `j` from a stack with active `a`; `cnt` is
the surviving count (at least one). -/
def repair (a j cnt : Nat) : Nat := min (a - (if j < a then 1 else 0)) (cnt - 1)

/-- The old index of the element now at new index `k` after removing `j`. -/
def oldIndex (j k : Nat) : Nat := if k < j then k else k + 1

theorem repair_lt (a j cnt : Nat) (hc : 0 < cnt) : repair a j cnt < cnt := by
  unfold repair
  repeat' split
  all_goals omega

/-- A surviving active pane stays the same pane. -/
theorem repair_survivor (a j n : Nat) (hj : j ≠ a) (ha : a < n) (hjn : j < n) :
    oldIndex j (repair a j (n - 1)) = a := by
  unfold repair oldIndex
  repeat' split
  all_goals omega

/-- Removing the active pane selects its successor when there is one. -/
theorem repair_successor (a n : Nat) (ha : a + 1 < n) :
    oldIndex a (repair a a (n - 1)) = a + 1 := by
  unfold repair oldIndex
  repeat' split
  all_goals omega

/-- Otherwise its predecessor. -/
theorem repair_predecessor (a n : Nat) (ha : a < n) (hlast : ¬ a + 1 < n) (h2 : 2 ≤ n) :
    oldIndex a (repair a a (n - 1)) = a - 1 := by
  unfold repair oldIndex
  repeat' split
  all_goals omega

/-- The same rule keeps the focused column in range after a column removal. -/
theorem focus_repair_lt (f i n : Nat) (hn : 2 ≤ n) : repair f i (n - 1) < n - 1 :=
  repair_lt f i (n - 1) (by omega)

/-! ## Visibility scan -/

/-- Nonempty intersection test used by the scan. -/
abbrev Hit (s e l r : Nat) : Prop := l < r ∧ l < e ∧ s < r

/-- With a nonempty query interval the test is the pixel-level intersection. -/
theorem hit_iff (s e l r : Nat) (hse : s < e) :
    Hit s e l r ↔ ∃ x, l ≤ x ∧ x < r ∧ s ≤ x ∧ x < e := by
  unfold Hit
  constructor
  · intro h
    exact ⟨max l s, by omega, by omega, by omega, by omega⟩
  · intro h
    obtain ⟨x, h1, h2, h3, h4⟩ := h
    omega

/-- Early-stopping scan over (index, left, right): stop at the first left edge
at or beyond `e`; emit columns with a nonempty intersection. -/
def scanX (s e : Nat) : List (Nat × Nat × Nat) → List Nat
  | [] => []
  | (i, l, r) :: t =>
      if e ≤ l then []
      else if l < r ∧ s < r then i :: scanX s e t
      else scanX s e t

theorem scanX_sound (s e : Nat) :
    ∀ (xs : List (Nat × Nat × Nat)) (j : Nat), j ∈ scanX s e xs →
      ∃ l r, (j, l, r) ∈ xs ∧ Hit s e l r := by
  intro xs
  induction xs with
  | nil =>
    intro j hj
    simp [scanX] at hj
  | cons x t ih =>
    rcases x with ⟨i, l0, r0⟩
    intro j hj
    simp only [scanX] at hj
    by_cases h1 : e ≤ l0
    · rw [ite_eq_left h1] at hj
      simp at hj
    · rw [ite_eq_right h1] at hj
      by_cases h2 : l0 < r0 ∧ s < r0
      · rw [ite_eq_left h2] at hj
        rcases List.mem_cons.mp hj with h | h
        · subst h
          exact ⟨l0, r0, List.mem_cons.mpr (Or.inl rfl), h2.1, Nat.lt_of_not_le h1, h2.2⟩
        · obtain ⟨l, r, hm, hh⟩ := ih j h
          exact ⟨l, r, List.mem_cons.mpr (Or.inr hm), hh⟩
      · rw [ite_eq_right h2] at hj
        obtain ⟨l, r, hm, hh⟩ := ih j hj
        exact ⟨l, r, List.mem_cons.mpr (Or.inr hm), hh⟩

/-- Completeness needs only monotone left edges (see `mkSpans_monotone`). -/
theorem scanX_complete (s e : Nat) :
    ∀ (xs : List (Nat × Nat × Nat)),
      List.Pairwise (fun (a b : Nat × Nat × Nat) => a.2.1 ≤ b.2.1) xs →
      ∀ (j l r : Nat), (j, l, r) ∈ xs → Hit s e l r → j ∈ scanX s e xs := by
  intro xs
  induction xs with
  | nil =>
    intro _ j l r hm _
    simp at hm
  | cons x t ih =>
    rcases x with ⟨i, l0, r0⟩
    intro hp j l r hm hh
    rw [List.pairwise_cons] at hp
    obtain ⟨hall, ht⟩ := hp
    simp only [scanX]
    rcases List.mem_cons.mp hm with h | h
    · -- the head itself
      have hj : j = i := by
        have := congrArg Prod.fst h
        simpa using this
      have hl : l = l0 := by
        have := congrArg (fun p => p.2.1) h
        simpa using this
      have hr : r = r0 := by
        have := congrArg (fun p => p.2.2) h
        simpa using this
      subst hj
      subst hl
      subst hr
      have h1 : ¬ e ≤ l := Nat.not_le_of_lt hh.2.1
      have h2 : l < r ∧ s < r := ⟨hh.1, hh.2.2⟩
      rw [ite_eq_right h1, ite_eq_left h2]
      exact List.mem_cons.mpr (Or.inl rfl)
    · have hl0 : l0 ≤ l := hall _ h
      have h1 : ¬ e ≤ l0 := by
        have := hh.2.1
        omega
      rw [ite_eq_right h1]
      by_cases h2 : l0 < r0 ∧ s < r0
      · rw [ite_eq_left h2]
        exact List.mem_cons.mpr (Or.inr (ih ht j l r h hh))
      · rw [ite_eq_right h2]
        exact ih ht j l r h hh

/-- The scan over the real spans is exactly the set of columns that intersect. -/
theorem scan_exact (g s e : Nat) (ws : List Nat) (l : Nat) (hl : l ≤ MAXC) (j : Nat) :
    j ∈ scanX s e (mkSpans g 0 l ws) ↔ ∃ l' r', (j, l', r') ∈ mkSpans g 0 l ws ∧ Hit s e l' r' :=
  ⟨scanX_sound s e _ j, fun ⟨l', r', hm, hh⟩ =>
    scanX_complete s e _ (mkSpans_monotone g ws 0 l hl) j l' r' hm hh⟩

end Emaki.Strip
