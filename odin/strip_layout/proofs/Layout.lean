/-
  Layout.lean: mathematical contracts of odin/strip_layout, with proofs.

  Scope. Statements over `Nat`/`Int` that restate the integer and scaled-integer
  formulas behind the layout kernels:

    * equal-share conservation (stack height solver, narrow case),
    * the clamped-partition step: including the next pane keeps the unclamped
      group at or above the floor exactly when its share does, and the floor
      and conservation of the resulting partition (conditional lemmas),
    * divider drag: the new split stays within the floors and pair weights are
      conserved,
    * the transition ease 1 - (1 - t)^3 in scaled integers: exact endpoints
      and monotonicity on [0, 1],
    * overview clamp, initial position and saturated exit bounds,
    * equivalence of "within r of the contiguous active range" with distance
      from some active index,
    * first-minimum snap selection, including a minimum that first occurs
      later in the scan (`scan_first_later`), and the order-preserving
      doubled centers,
    * the multi-pane unclamped group: `grow` models the solver's loop over the
      descending weights and `group_floor` / `group_share` prove that every
      member of the final group keeps `80 ≤ R_k * w_j / S_k`.

  Not covered: IEEE arithmetic, `exp`, the radix passes, allocation, ABI, and
  the correspondence between these definitions and the Odin source; the native
  solver's correctness is argued by tests and replay, not by this file. The
  partition lemmas are conditional on their explicit sum and threshold
  hypotheses. No sorry, admit or axiom is used.
-/

namespace Emaki.StripLayout

local notation "MAXC" => 18446744073709551615

/-! ## Equal shares -/

/-- n equal floor shares plus the remainder conserve the available height. -/
theorem equal_share_conserve (a n : Nat) : n * (a / n) + a % n = a :=
  Nat.div_add_mod a n

/-- An equal share never exceeds the whole. -/
theorem equal_share_le (a n : Nat) : a / n ≤ a :=
  Nat.div_le_self a n

/-! ## Clamped partition (conditional lemmas) -/

/-- Reserving the floor for the `n - k` pane outside the leading group leaves
a residual that, with the reservations, adds up to the available height. -/
theorem partition_conserve (a n k : Nat) (_hk : k ≤ n) (ha : 80 * (n - k) ≤ a) :
    80 * (n - k) + (a - 80 * (n - k)) = a := by
  omega

/-- The residual is at least the floor when at least one pane is in the group
and the available height reaches the floor times n. -/
theorem residual_floor (a n k : Nat) (hk1 : 1 ≤ k) (hk : k ≤ n) (ha : 80 * n ≤ a) :
    80 ≤ a - 80 * (n - k) := by
  omega

/-- Growing the group by one pane (weight `w`, current weight sum `s`, residual
`r` before the pane joins) keeps the new pane at or above the floor exactly when
its share at the old scale does. Scaled form of `r * w / s >= 80`. -/
theorem include_iff (r s w : Int) :
    80 * (s + w) ≤ (r + 80) * w ↔ 80 * s ≤ r * w := by
  simp only [Int.mul_add, Int.add_mul]
  constructor <;> intro h <;> omega

/-- Weights are normalized and ordered descending: once one pane fails the
test, every smaller weight fails too (monotone in the weight). -/
theorem include_monotone (r s w w' : Int) (hr : 0 ≤ r) (hw : w' ≤ w)
    (h : r * w < 80 * s) : r * w' < 80 * s := by
  have : r * w' ≤ r * w := Int.mul_le_mul_of_nonneg_left hw hr
  omega

/-! ## Divider drag -/

/-- Clamp used for the first pane's new height. -/
def clampI (x lo hi : Int) : Int := max lo (min x hi)

theorem clampI_bounds (x lo hi : Int) (h : lo ≤ hi) : lo ≤ clampI x lo hi ∧ clampI x lo hi ≤ hi := by
  unfold clampI
  omega

/-- With pair height `t >= 160`, both panes keep at least the floor. -/
theorem drag_bounds (hk dy t : Int) (ht : 160 ≤ t) :
    80 ≤ clampI (hk + dy) 80 (t - 80) ∧ t - clampI (hk + dy) 80 (t - 80) ≥ 80 := by
  unfold clampI
  omega

/-- Pair conservation: the two new weights always add up to the signed pair
sum `b`, whatever the first one is. -/
theorem drag_pair_conserved (b first : Int) : first + (b - first) = b := by
  omega

/-- The drag is a no-op at the guard: `k + 1 >= n` leaves no divider. -/
theorem drag_guard (n k : Nat) (h : n ≤ k + 1) : ¬ (k < n - 1) := by
  omega

/-! ## Ease 1 - (1 - t)^3 in scaled integers

Time is `t` out of `d` ticks; the eased value is out of `d^3`. -/

def easeN (d t : Nat) : Nat := d ^ 3 - (d - t) ^ 3

theorem easeN_zero (d : Nat) : easeN d 0 = 0 := by
  show d ^ 3 - (d - 0) ^ 3 = 0
  rw [Nat.sub_zero, Nat.sub_self]

theorem easeN_end (d : Nat) : easeN d d = d ^ 3 := by
  show d ^ 3 - (d - d) ^ 3 = d ^ 3
  have h0 : (0 : Nat) ^ 3 = 0 := by decide
  rw [Nat.sub_self, h0, Nat.sub_zero]

theorem easeN_mono (d a b : Nat) (hab : a ≤ b) (hb : b ≤ d) : easeN d a ≤ easeN d b := by
  unfold easeN
  have h1 : (d - b) ^ 3 ≤ (d - a) ^ 3 := Nat.pow_le_pow_left (by omega) 3
  have h2 : (d - a) ^ 3 ≤ d ^ 3 := Nat.pow_le_pow_left (by omega) 3
  omega

theorem easeN_le (d t : Nat) : easeN d t ≤ d ^ 3 := by
  unfold easeN
  omega

/-- A convex combination between integer endpoints stays between them. -/
theorem lerp_between (a b e dd : Nat) (hab : a ≤ b) (he : e ≤ dd) (hd : 0 < dd) :
    a ≤ a + (b - a) * e / dd ∧ a + (b - a) * e / dd ≤ b := by
  constructor
  · exact Nat.le_add_right _ _
  · have h1 : (b - a) * e ≤ (b - a) * dd := Nat.mul_le_mul_left (b - a) he
    have h2 : (b - a) * e / dd ≤ (b - a) * dd / dd := Nat.div_le_div_right h1
    have h3 : (b - a) * dd / dd = b - a := Nat.mul_div_cancel (b - a) hd
    omega

/-! ## Overview -/

/-- Saturating subtraction on coordinates. -/
def satSub (a b : Nat) : Nat := a - b

/-- Largest overview position: max(0, S - E). -/
def ovLimit (s e : Nat) : Nat := satSub s e

/-- Clamp of an overview position to [0, limit]. -/
def ovClamp (pos s e : Nat) : Nat := min pos (ovLimit s e)

theorem ovClamp_le (pos s e : Nat) : ovClamp pos s e ≤ ovLimit s e := by
  unfold ovClamp
  omega

theorem ovClamp_idem (pos s e : Nat) : ovClamp (ovClamp pos s e) s e = ovClamp pos s e := by
  unfold ovClamp
  omega

/-- D = floor(max(0, E - V) / 2). -/
def ovD (e v : Nat) : Nat := (e - v) / 2

theorem ovD_le (e v : Nat) : ovD e v ≤ e := by
  unfold ovD
  omega

/-- Initial position: camera - D, clamped. Never beyond the limit. -/
def ovInitial (cam e v s : Nat) : Nat := ovClamp (cam - ovD e v) s e

theorem ovInitial_le (cam e v s : Nat) : ovInitial cam e v s ≤ ovLimit s e := by
  unfold ovInitial
  exact ovClamp_le _ s e

/-- Exit start: clamped position + D, saturated at MAXC. -/
def exitStart (pos s e v : Nat) : Nat := min (ovClamp pos s e + ovD e v) MAXC

theorem exitStart_le_max (pos s e v : Nat) : exitStart pos s e v ≤ MAXC := by
  unfold exitStart
  omega

/-- The captured start never lies left of the clamped position when that
position is a valid coordinate. -/
theorem exitStart_ge (pos s e v : Nat) (h : ovClamp pos s e ≤ MAXC) :
    ovClamp pos s e ≤ exitStart pos s e v := by
  unfold exitStart
  omega

/-- Without saturation the start is the exact sum. -/
theorem exitStart_exact (pos s e v : Nat) (h : ovClamp pos s e + ovD e v ≤ MAXC) :
    exitStart pos s e v = ovClamp pos s e + ovD e v := by
  unfold exitStart
  omega

/-! ## Contiguous active range and radius expansion -/

def absDiff (i j : Nat) : Nat := (i - j) + (j - i)

/-- A column is within `r` of some active index of [a, b] exactly when it lies
in the range expanded once by `r` on each side. -/
theorem near_iff (a b i r : Nat) (hab : a ≤ b) :
    (∃ j, a ≤ j ∧ j ≤ b ∧ absDiff i j ≤ r) ↔ (a ≤ i + r ∧ i ≤ b + r) := by
  constructor
  · intro h
    obtain ⟨j, h1, h2, h3⟩ := h
    unfold absDiff at h3
    omega
  · intro h
    refine ⟨max a (min i b), ?_, ?_, ?_⟩
    · omega
    · omega
    · unfold absDiff
      omega

/-- Active overrides Overscan: an index inside the range has distance zero. -/
theorem active_distance_zero (a b i : Nat) (h1 : a ≤ i) (h2 : i ≤ b) :
    ∃ j, a ≤ j ∧ j ≤ b ∧ absDiff i j = 0 := by
  refine ⟨i, h1, h2, ?_⟩
  unfold absDiff
  omega

/-! ## Snap selection (first minimum) -/

/-- Distances (doubled) of each column center, scanned in index order; the
running best is (index, distance) and only a strictly smaller distance wins. -/
def scan : List Int → Nat → Nat → Int → Nat × Int
  | [], _, bi, bd => (bi, bd)
  | d :: rest, i, bi, bd => if d < bd then scan rest (i + 1) i d else scan rest (i + 1) bi bd

theorem scan_le_init : ∀ (ds : List Int) (i bi : Nat) (bd : Int), (scan ds i bi bd).2 ≤ bd := by
  intro ds
  induction ds with
  | nil =>
    intro i bi bd
    simp [scan]
  | cons d rest ih =>
    intro i bi bd
    by_cases h : d < bd
    · have h1 := ih (i + 1) i d
      simp [scan, h]
      omega
    · have h1 := ih (i + 1) bi bd
      simp [scan, h]
      exact h1

/-- The result is a minimum of everything scanned. -/
theorem scan_min : ∀ (ds : List Int) (i bi : Nat) (bd : Int), ∀ x ∈ ds, (scan ds i bi bd).2 ≤ x := by
  intro ds
  induction ds with
  | nil =>
    intro i bi bd x hx
    simp at hx
  | cons d rest ih =>
    intro i bi bd x hx
    have hx' : x = d ∨ x ∈ rest := by simpa using hx
    by_cases h : d < bd
    · simp [scan, h]
      rcases hx' with h2 | h2
      · rw [h2]
        exact scan_le_init rest (i + 1) i d
      · exact ih (i + 1) i d x h2
    · simp [scan, h]
      rcases hx' with h2 | h2
      · rw [h2]
        have h1 := scan_le_init rest (i + 1) bi bd
        omega
      · exact ih (i + 1) bi bd x h2

/-- First wins ties: when no scanned distance is strictly below the current
best, the index stays. -/
theorem scan_first : ∀ (ds : List Int) (i bi : Nat) (bd : Int), (∀ x ∈ ds, bd ≤ x) →
    (scan ds i bi bd).1 = bi := by
  intro ds
  induction ds with
  | nil =>
    intro i bi bd _
    simp [scan]
  | cons d rest ih =>
    intro i bi bd hall
    have hd : bd ≤ d := hall d (by simp)
    have h : ¬ d < bd := by omega
    simp [scan, h]
    exact ih (i + 1) bi bd (fun x hx => hall x (by simp [hx]))

/-- The scan result is at least any lower bound of the start and of every
scanned distance. -/
theorem scan_ge : ∀ (ds : List Int) (i bi : Nat) (bd m : Int), m ≤ bd → (∀ x ∈ ds, m ≤ x) →
    m ≤ (scan ds i bi bd).2 := by
  intro ds
  induction ds with
  | nil =>
    intro i bi bd m hm _
    simpa [scan] using hm
  | cons d rest ih =>
    intro i bi bd m hm hall
    have hd : m ≤ d := hall d (by simp)
    have hrest : ∀ x ∈ rest, m ≤ x := fun x hx => hall x (by simp [hx])
    by_cases h : d < bd
    · simp [scan, h]
      exact ih (i + 1) i d m hd hrest
    · simp [scan, h]
      exact ih (i + 1) bi bd m hm hrest

/-- First minimum wins when the minimum occurs later: if every distance before
the first occurrence of the minimum `m` is strictly above it, every later one
is at least `m`, and the starting candidate is strictly above `m`, the scan
returns exactly the index of that first occurrence and the value `m`. -/
theorem scan_first_later : ∀ (pre post : List Int) (m : Int) (i bi : Nat) (bd : Int),
    m < bd → (∀ x ∈ pre, m < x) → (∀ x ∈ post, m ≤ x) →
    scan (pre ++ m :: post) i bi bd = (i + pre.length, m) := by
  intro pre
  induction pre with
  | nil =>
    intro post m i bi bd hbd _ hpost
    have h1 : (scan post (i + 1) i m).1 = i := scan_first post (i + 1) i m hpost
    have h2 : (scan post (i + 1) i m).2 = m := by
      have a := scan_le_init post (i + 1) i m
      have b := scan_ge post (i + 1) i m m (Int.le_refl m) hpost
      omega
    simp [scan, hbd, Prod.ext_iff, h1, h2] <;> omega
  | cons d rest ih =>
    intro post m i bi bd hbd hpre hpost
    have hd : m < d := hpre d (by simp)
    have hrest : ∀ x ∈ rest, m < x := fun x hx => hpre x (by simp [hx])
    by_cases h : d < bd
    · have hih := ih post m (i + 1) i d hd hrest hpost
      simp [scan, h, hih] <;> omega
    · have hih := ih post m (i + 1) bi bd hbd hrest hpost
      simp [scan, h, hih] <;> omega

/-! ## Unclamped group floor

The height solver orders the positive normalized weights descending and grows
a leading group while the next weight keeps its share at or above the floor.
With residual `r` (the height left after reserving the floor for the panes
outside the group) and weight sum `s`, member `w` has share `r * w / s`; the
share is at least 80 exactly when `80 * s ≤ r * w`. Admitting a pane raises the
residual by 80 and the sum by its weight. -/

/-- Every member of the group `g` keeps the floor at residual `r`, sum `s`. -/
def Floor (r s : Int) (g : List Int) : Prop := ∀ w ∈ g, 80 * s ≤ r * w

/-- Admitting a weight that is no larger than every member and keeps its own
floor keeps the floor of every earlier member at the grown residual and sum. -/
theorem floor_grow (r s wm : Int) (g : List Int) (hdesc : ∀ w ∈ g, wm ≤ w)
    (hfl : Floor r s g) (hm : 80 * s ≤ r * wm) : Floor (r + 80) (s + wm) (wm :: g) := by
  unfold Floor at hfl ⊢
  intro w hw
  have hw' : w = wm ∨ w ∈ g := by simpa using hw
  rcases hw' with h | h
  · rw [h]
    exact (include_iff r s wm).mpr hm
  · have h1 := hfl w h
    have h2 := hdesc w h
    simp only [Int.mul_add, Int.add_mul]
    omega

/-- The loop of the native solver: `rest` are the remaining descending weights,
`r` the residual, `s` the sum and `g` the members. A weight joins exactly when
it is positive and keeps its floor; the first failure ends the group. -/
def grow : List Int → Int → Int → List Int → (List Int × Int × Int)
  | [], r, s, g => (g, r, s)
  | w :: rest, r, s, g =>
    if 0 < w ∧ 80 * s ≤ r * w then grow rest (r + 80) (s + w) (w :: g) else (g, r, s)

theorem grow_floor : ∀ (rest : List Int) (r s : Int) (g : List Int),
    Floor r s g → (∀ x ∈ g, ∀ y ∈ rest, y ≤ x) → rest.Pairwise (fun a b => b ≤ a) →
    Floor (grow rest r s g).2.1 (grow rest r s g).2.2 (grow rest r s g).1 := by
  intro rest
  induction rest with
  | nil =>
    intro r s g hf _ _
    simpa [grow] using hf
  | cons w rest ih =>
    intro r s g hf hd hp
    have hp' := List.pairwise_cons.mp hp
    by_cases h : 0 < w ∧ 80 * s ≤ r * w
    · have hw : ∀ x ∈ g, w ≤ x := fun x hx => hd x hx w (by simp)
      have hf' := floor_grow r s w g hw hf h.2
      have hd' : ∀ x ∈ w :: g, ∀ y ∈ rest, y ≤ x := by
        intro x hx y hy
        rcases List.mem_cons.mp hx with hx | hx
        · rw [hx]
          exact hp'.1 y hy
        · exact hd x hx y (by simp [hy])
      have hih := ih (r + 80) (s + w) (w :: g) hf' hd' hp'.2
      simp only [grow, ite_eq_left h]
      exact hih
    · simp only [grow, ite_eq_right h]
      exact hf

/-- The grown sum stays positive. -/
theorem grow_sum_pos : ∀ (rest : List Int) (r s : Int) (g : List Int),
    0 < s → 0 < (grow rest r s g).2.2 := by
  intro rest
  induction rest with
  | nil =>
    intro r s g hs
    simpa [grow] using hs
  | cons w rest ih =>
    intro r s g hs
    by_cases h : 0 < w ∧ 80 * s ≤ r * w
    · have hw := h.1
      have hih := ih (r + 80) (s + w) (w :: g) (by omega)
      simp only [grow, ite_eq_left h]
      exact hih
    · simp only [grow, ite_eq_right h]
      exact hs

/-- The seed group `[w0]` at the residual of the all-floor reservation keeps
the floor whenever that residual is at least 80. -/
theorem floor_init (r w : Int) (hr : 80 ≤ r) (hw : 0 ≤ w) : Floor r w [w] := by
  unfold Floor
  intro x hx
  have h : x = w := by simpa using hx
  rw [h]
  exact Int.mul_le_mul_of_nonneg_right hr hw

/-- Scaled share to the divided share: `80 * s ≤ r * w` with `0 < s` gives
`80 ≤ r * w / s`. -/
theorem floor_share (r s w : Int) (hs : 0 < s) (h : 80 * s ≤ r * w) : 80 ≤ r * w / s := by
  first
    | exact Int.le_ediv_of_mul_le hs h
    | exact (Int.le_ediv_iff_mul_le hs).mpr h

/-- The solver's group: starting from the largest weight `w0 > 0` with residual
`r1 ≥ 80` (guaranteed by `80 n ≤ a`, see `residual_floor`) over the remaining
descending weights, every member of the final group keeps the floor. -/
theorem group_floor (w0 : Int) (ws : List Int) (r1 : Int) (hr : 80 ≤ r1) (hw : 0 < w0)
    (hp : (w0 :: ws).Pairwise (fun a b => b ≤ a)) :
    Floor (grow ws r1 w0 [w0]).2.1 (grow ws r1 w0 [w0]).2.2 (grow ws r1 w0 [w0]).1 := by
  have hp' := List.pairwise_cons.mp hp
  refine grow_floor ws r1 w0 [w0] (floor_init r1 w0 hr (Int.le_of_lt hw)) ?_ hp'.2
  intro x hx y hy
  have h : x = w0 := by simpa using hx
  rw [h]
  exact hp'.1 y hy

/-- The multi-pane statement: every member `w` of the unclamped group has
`80 ≤ R_k * w / S_k`. -/
theorem group_share (w0 : Int) (ws : List Int) (r1 : Int) (hr : 80 ≤ r1) (hw : 0 < w0)
    (hp : (w0 :: ws).Pairwise (fun a b => b ≤ a)) :
    ∀ w ∈ (grow ws r1 w0 [w0]).1,
      80 ≤ (grow ws r1 w0 [w0]).2.1 * w / (grow ws r1 w0 [w0]).2.2 := by
  intro w hmem
  exact floor_share _ _ _ (grow_sum_pos ws r1 w0 [w0] hw) (group_floor w0 ws r1 hr hw hp w hmem)

/-- Doubled centers preserve the order of distances (the native code compares
2 * center differences so odd widths and half pixels stay exact). -/
theorem doubled_order (x y : Int) : (2 * x).natAbs ≤ (2 * y).natAbs ↔ x.natAbs ≤ y.natAbs := by
  omega

theorem doubled_tie (x y : Int) : (2 * x).natAbs = (2 * y).natAbs ↔ x.natAbs = y.natAbs := by
  omega

end Emaki.StripLayout
