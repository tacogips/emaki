/-
  odin/document_host proofs: the integer decisions behind UTF-16 range checks, slot fitting,
  stack accumulation, the Vim count cap and prefix flooring.

  Each definition mirrors one production helper:

  * `checkedOk`, `checkedEnd` - `checked_end` in ranges.odin;
  * `fitW`, `fitH`            - `fit_slot` in geometry.odin (natural sizes are positive integers);
  * `stackOk`                 - `stack_step` in geometry.odin;
  * `capCount`                - the `COUNT_MAX` clamp in `vim_step` (vim.odin);
  * `floorPos`                - `floor_prefix` in ranges.odin over a strictly increasing unit list.

  NOT proved here: Unicode segmentation, native text metrics, float to lattice conversion, memory
  safety and pixels. The Oracle vectors compare the Odin helpers on those inputs.
-/

namespace Emaki.DocumentHost

def checkedOk (start len limit : Nat) : Bool := decide (start ≤ limit ∧ len ≤ limit - start)
def checkedEnd (start len : Nat) : Nat := start + len

theorem checkedOk_iff (start len limit : Nat) :
    checkedOk start len limit = true ↔ start + len ≤ limit := by
  unfold checkedOk
  rw [decide_eq_true_iff]
  constructor
  · intro h
    omega
  · intro h
    omega

theorem checkedEnd_contained (start len limit : Nat) (h : checkedOk start len limit = true) :
    start ≤ checkedEnd start len ∧ checkedEnd start len ≤ limit := by
  have := (checkedOk_iff start len limit).mp h
  unfold checkedEnd
  omega

def fitW (w avail : Nat) (fit : Bool) : Nat := if fit then min w avail else w

def fitH (h w w' : Nat) : Nat := if w' = w then h else max 1 (h * w' / w)

theorem fitW_le (w avail : Nat) (fit : Bool) : fitW w avail fit ≤ w := by
  unfold fitW
  split
  · exact Nat.min_le_left _ _
  · exact Nat.le_refl _

theorem fitW_pos (w avail : Nat) (fit : Bool) (hw : 1 ≤ w) (ha : 1 ≤ avail) :
    1 ≤ fitW w avail fit := by
  unfold fitW
  split
  · exact Nat.le_min.mpr ⟨hw, ha⟩
  · exact hw

theorem fitH_pos (h w w' : Nat) (hh : 1 ≤ h) : 1 ≤ fitH h w w' := by
  unfold fitH
  split
  · exact hh
  · omega

theorem fitH_le (h w w' : Nat) (hh : 1 ≤ h) (hw : w' ≤ w) : fitH h w w' ≤ h := by
  unfold fitH
  split
  · exact Nat.le_refl _
  · have hq : h * w' / w ≤ h := by
      apply Nat.div_le_of_le_mul
      rw [Nat.mul_comm w h]
      exact Nat.mul_le_mul_left h hw
    omega

def stackOk (total h limit : Nat) : Bool := decide (1 ≤ h ∧ total + h ≤ limit)

theorem stackOk_iff (total h limit : Nat) :
    stackOk total h limit = true ↔ (1 ≤ h ∧ total + h ≤ limit) := by
  unfold stackOk
  rw [decide_eq_true_iff]

theorem stackOk_grows (total h limit : Nat) (ok : stackOk total h limit = true) :
    total < total + h ∧ total + h ≤ limit := by
  have := (stackOk_iff total h limit).mp ok
  omega

def capCount (c d : Nat) : Nat := min (c * 10 + d) 10000

theorem capCount_le (c d : Nat) : capCount c d ≤ 10000 := by
  unfold capCount
  exact Nat.min_le_right _ _

/-- Each axis of `visible_intersection` is contained in both input intervals.
    This is a containment property even when the intersection has no area; the
    caller must separately require the lower endpoint to be strictly smaller. -/
theorem intersection_axis_contained (a0 a1 b0 b1 : Int) :
    a0 ≤ max a0 b0 ∧ b0 ≤ max a0 b0 ∧
    min a1 b1 ≤ a1 ∧ min a1 b1 ≤ b1 := by
  omega

/-- The identity fields used by the publication admission helper. -/
structure PublicationIdentity where
  lifetime : Nat
  sourceEpoch : Nat
  generation : Nat
  geometry : Nat
  textRevision : Nat
  serial : Nat
  deriving DecidableEq

def admission (current candidate : PublicationIdentity) (latest : Nat) (used : Bool) : Bool :=
  decide (used = false ∧ candidate = current ∧ candidate.serial = latest ∧ candidate.serial ≠ 0)

/-- Admission cannot accept a used, stale, or zero-serial ticket. -/
theorem admission_sound (current candidate : PublicationIdentity) (latest : Nat) (used : Bool)
    (h : admission current candidate latest used = true) :
    used = false ∧ candidate = current ∧ candidate.serial = latest ∧ candidate.serial ≠ 0 := by
  unfold admission at h
  rw [decide_eq_true_iff] at h
  exact h

/-- A current, unused, newest nonzero ticket is admitted. -/
theorem admission_complete (current candidate : PublicationIdentity) (latest : Nat) (used : Bool)
    (h : used = false ∧ candidate = current ∧ candidate.serial = latest ∧ candidate.serial ≠ 0) :
    admission current candidate latest used = true := by
  unfold admission
  rw [decide_eq_true_iff]
  exact h

/-- Number of prefix positions whose unit count is at most the request, minus one. For a list
    that starts with 0 and is strictly increasing this is the greatest such position. -/
def floorPos (us : List Nat) (want : Nat) : Nat := (us.filter (fun u => decide (u ≤ want))).length - 1

theorem floorPos_zero (us : List Nat) : floorPos us 0 ≤ us.length := by
  unfold floorPos
  have := List.length_filter_le (fun u => decide (u ≤ 0)) us
  omega

/-- The returned index is bounded for every request, not just zero.
    Greatest-prefix correctness under ordering and a passing head is
    proved below (`floorPos_take_eq_filter`, `floorPos_take_spec`). -/
theorem floorPos_bounded (us : List Nat) (want : Nat) : floorPos us want ≤ us.length := by
  unfold floorPos
  have := List.length_filter_le (fun u => decide (u ≤ want)) us
  omega

/-- `visible_intersection` has positive area exactly when both rectangles have positive area and overlap on both axes.
    Production `visible_intersection` in geometry.odin returns this positive
    intersection or ok = false. -/
theorem visible_intersection_pos (ax0 ay0 ax1 ay1 bx0 by0 bx1 by1 : Int) :
    (max ax0 bx0 < min ax1 bx1 ∧ max ay0 by0 < min ay1 by1) ↔
    (ax0 < ax1 ∧ ay0 < ay1 ∧ bx0 < bx1 ∧ by0 < by1 ∧
     ax0 < bx1 ∧ bx0 < ax1 ∧ ay0 < by1 ∧ by0 < ay1) := by
  omega

/-- Band tops/heights by index. The spec of `row_window` in geometry.odin:
    indices below n whose band intersects the nonempty clip (t, b). -/
def windowSpec (n : Nat) (y h : Nat → Int) (t b : Int) : List Nat :=
  (List.range n).filter (fun i => decide (t < b ∧ t < y i + h i ∧ y i < b))

theorem mem_windowSpec {n : Nat} {y h : Nat → Int} {t b : Int} {i : Nat} :
    i ∈ windowSpec n y h t b ↔ i < n ∧ t < b ∧ t < y i + h i ∧ y i < b := by
  simp only [windowSpec, List.mem_filter, List.mem_range, decide_eq_true_iff]

/-- An empty or reversed clip admits no band. -/
theorem windowSpec_empty_clip {n : Nat} {y h : Nat → Int} {t b : Int}
    (hempty : ¬ t < b) (i : Nat) : i ∉ windowSpec n y h t b := by
  intro hi
  have hmem := mem_windowSpec.mp hi
  exact hempty hmem.2.1

/-- No bands, no window: the binary-search cut indices of an empty stack
    are both zero, matching `row_window_rows`/`slot_window_rows` on empty
    installs. -/
theorem windowSpec_no_bands {y h : Nat → Int} {t b : Int} :
    windowSpec 0 y h t b = [] := by
  simp [windowSpec]

/-- The admitted window never exceeds the installed band count, whatever
    the clip: production cut indices satisfy `first ≤ last ≤ n`. -/
theorem windowSpec_length_le {n : Nat} {y h : Nat → Int} {t b : Int} :
    (windowSpec n y h t b).length ≤ n := by
  unfold windowSpec
  have hle := List.length_filter_le (fun i => decide (t < b ∧ t < y i + h i ∧ y i < b)) (List.range n)
  rw [List.length_range] at hle
  exact hle

/-- Clamping a window start into `[lo, hi]` stays inside the interval and
    never exceeds its bottom, the arithmetic behind `max(lo, first)` in
    the production window searches. -/
theorem window_clamp_bounds (first lo hi : Int) (_hlo : lo ≤ hi) :
    lo ≤ max first lo ∧ min (max first lo) hi ≤ hi ∧ max first lo ≤ max (max first lo) hi :=
  by omega

/-- A caret stop reduced to its comparison key: (distance, byte, secondary, ordinal).
    Production `choose_stop`/`stop_less` in geometry.odin minimises exactly this
    lexicographic key, with `sec01 = if secondary then 1 else 0` (primary wins). -/
structure StopKey where
  dist : Nat
  byte : Nat
  sec01 : Nat
  ord : Nat
  deriving DecidableEq

/-- Lexicographic strict order on numeric stop keys. -/
def lessQ (d1 b1 s1 o1 d2 b2 s2 o2 : Nat) : Prop :=
  d1 < d2 ∨ (d1 = d2 ∧ (b1 < b2 ∨ (b1 = b2 ∧ (s1 < s2 ∨ (s1 = s2 ∧ o1 < o2)))))

def lessKey (a b : StopKey) : Prop :=
  lessQ a.dist a.byte a.sec01 a.ord b.dist b.byte b.sec01 b.ord

instance (a b : StopKey) : Decidable (lessKey a b) := by
  unfold lessKey lessQ
  infer_instance

theorem lessKey_irrefl (a : StopKey) : ¬ lessKey a a := by
  intro h
  unfold lessKey lessQ at h
  omega

theorem lessKey_trans {a b c : StopKey} (h1 : lessKey a b) (h2 : lessKey b c) :
    lessKey a c := by
  unfold lessKey lessQ at *
  omega

theorem lessKey_asymm {a b : StopKey} (h1 : lessKey a b) : ¬ lessKey b a := by
  intro h2
  unfold lessKey lessQ at *
  omega

/-- The fold step of `choose_stop`: keep the better of incumbent and candidate. -/
def stepBest (best s : StopKey) : StopKey :=
  if lessKey s best then s else best

theorem stepBest_mem {best s : StopKey} :
    stepBest best s = best ∨ stepBest best s = s := by
  unfold stepBest
  split
  · exact Or.inr rfl
  · exact Or.inl rfl

theorem foldl_mem (best : StopKey) (xs l : List StopKey) (hb : best ∈ l)
    (hl : ∀ x ∈ xs, x ∈ l) : xs.foldl stepBest best ∈ l := by
  induction xs generalizing best with
  | nil => exact hb
  | cons x xs ih =>
    show xs.foldl stepBest (stepBest best x) ∈ l
    apply ih
    · cases stepBest_mem (best := best) (s := x) with
      | inl h => rw [h]; exact hb
      | inr h => rw [h]; exact hl x (by simp)
    · intro y hy
      exact hl y (List.mem_cons.mpr (Or.inr hy))

theorem foldl_min (best : StopKey) (xs : List StopKey) (s : StopKey) :
    s = best ∨ s ∈ xs → ¬ lessKey s (xs.foldl stepBest best) := by
  induction xs generalizing best s with
  | nil =>
    simp only [List.foldl_nil, List.not_mem_nil, or_false]
    rintro rfl
    exact lessKey_irrefl _
  | cons x xs ih =>
    simp only [List.foldl_cons, List.mem_cons]
    intro hs
    by_cases h : lessKey x best
    · rw [show stepBest best x = x from ite_eq_left h]
      rcases hs with rfl | hx
      · exact fun hl => ih x x (.inl rfl) (lessKey_trans h hl)
      · exact ih x s hx
    · rw [show stepBest best x = best from ite_eq_right h]
      rcases hs with hb | hx | ht
      · exact ih best s (.inl hb)
      · subst s
        have hn := ih best best (.inl rfl)
        unfold lessKey lessQ at *
        omega
      · exact ih best s (.inr ht)

/-- `choose_stop` over a nonempty stop list: fold from the head. -/
def chooseStop : List StopKey → Option StopKey
  | [] => none
  | x :: xs => some (xs.foldl stepBest x)

theorem chooseStop_mem {l : List StopKey} {w : StopKey}
    (hw : chooseStop l = some w) : w ∈ l := by
  cases l with
  | nil => simp [chooseStop] at hw
  | cons x xs =>
    simp only [chooseStop, Option.some.injEq] at hw
    rw [← hw]
    exact foldl_mem x xs (x :: xs) (by simp) (fun y hy => List.mem_cons.mpr (Or.inr hy))

/-- Winner minimality: no stop in the list is strictly better than the winner. -/
theorem chooseStop_minimal {l : List StopKey} {w s : StopKey}
    (hw : chooseStop l = some w) (hs : s ∈ l) : ¬ lessKey s w := by
  cases l with
  | nil => simp [chooseStop] at hw
  | cons x xs =>
    simp only [chooseStop, Option.some.injEq] at hw
    rw [← hw]
    apply foldl_min
    cases List.mem_cons.mp hs with
    | inl heq => exact Or.inl heq
    | inr hmem => exact Or.inr hmem

/-- Proportional fit error under one point, in integer form: the fitted
    height `q = h*w'/w` (floor) satisfies `q*w ≤ h*w' < (q+1)*w` whenever
    the natural width `w` is positive and the fitted width `w'` is used. -/
theorem fitH_error_lt (h w w' : Nat) (hw : 1 ≤ w) :
    (h * w' / w) * w ≤ h * w' ∧ h * w' < ((h * w' / w) + 1) * w := by
  have hmod : (h * w') % w < w := Nat.mod_lt _ (by omega)
  have hdiv := Nat.div_add_mod (h * w') w
  constructor
  · have hle : w * (h * w' / w) ≤ h * w' := by omega
    rw [Nat.mul_comm] at hle
    exact hle
  · have hsucc : ((h * w' / w) + 1) * w = w * (h * w' / w) + w := by rw [Nat.add_mul, Nat.one_mul, Nat.mul_comm (h * w' / w) w]
    rw [hsucc]
    omega

/-- `fitH` never exceeds the natural height and is exact when `w' = w`. -/
theorem fitH_exact_of_eq (h w w' : Nat) (heq : w' = w) : fitH h w w' = h := by
  unfold fitH
  rw [ite_eq_left heq]

/-- Filter length is monotone in the threshold (the `floorPos` count). -/
theorem filter_le_length_mono (us : List Nat) {a b : Nat} (hab : a ≤ b) :
    (us.filter (fun u => decide (u ≤ a))).length ≤
    (us.filter (fun u => decide (u ≤ b))).length := by
  induction us with
  | nil => simp
  | cons x xs ih =>
    by_cases hxa : x ≤ a
    · have hxb : x ≤ b := Nat.le_trans hxa hab
      simp only [List.filter_cons, ite_eq_left (show decide (x ≤ a) = true from by simp [hxa]),
        ite_eq_left (show decide (x ≤ b) = true from by simp [hxb]), List.length_cons]
      omega
    · by_cases hxb : x ≤ b
      · simp only [List.filter_cons, ite_eq_right (show ¬decide (x ≤ a) = true from by simp [hxa]),
          ite_eq_left (show decide (x ≤ b) = true from by simp [hxb]), List.length_cons]
        omega
      · simp only [List.filter_cons, ite_eq_right (show ¬decide (x ≤ a) = true from by simp [hxa]),
          ite_eq_right (show ¬decide (x ≤ b) = true from by simp [hxb])]
        exact ih

theorem floorPos_mono (us : List Nat) {a b : Nat} (hab : a ≤ b) :
    floorPos us a ≤ floorPos us b := by
  unfold floorPos
  have := filter_le_length_mono us hab
  omega

/-- For a strictly increasing unit list the filtered prefix is exactly a
    `take`, so `floorPos` is the greatest index whose unit count is at most
    the request (the head `0` passes every request). -/
theorem filter_eq_take_of_sorted (us : List Nat) (hsorted : us.Pairwise (· < ·)) (want : Nat) :
    us.filter (fun u => decide (u ≤ want)) = us.take (us.filter (fun u => decide (u ≤ want))).length := by
  revert hsorted
  induction us with
  | nil =>
    intro _
    simp
  | cons x xs ih =>
    intro hsorted
    obtain ⟨hxall, hxs⟩ := List.pairwise_cons.mp hsorted
    by_cases hx : x ≤ want
    · rw [List.filter_cons, ite_eq_left (show decide (x ≤ want) = true from by simp [hx])]
      have hlen : (x :: xs.filter (fun u => decide (u ≤ want))).length
          = (xs.filter (fun u => decide (u ≤ want))).length + 1 := rfl
      rw [hlen, List.take_succ_cons]
      exact congrArg (List.cons x) (ih hxs)
    · have hnil : xs.filter (fun u => decide (u ≤ want)) = [] := by
        rw [List.filter_eq_nil_iff]
        intro y hy
        have hxy : x < y := hxall y hy
        have hnot : ¬ y ≤ want := by omega
        simp [hnot]
      rw [List.filter_cons, ite_eq_right (show ¬decide (x ≤ want) = true from by simp [hx]), hnil]
      simp

/-- Greatest-prefix characterization of `floorPos`: when the head unit
    passes the request, the taken prefix of length `floorPos + 1` is
    exactly the filtered list of units at most the request. Together
    with `filter_eq_take_of_sorted` this says the element at index
    `floorPos` is the greatest unit at most the request, and the next
    element (if any) exceeds it. -/
theorem floorPos_succ_eq_filter_length (x : Nat) (xs : List Nat) (want : Nat) (hx : x ≤ want) :
    floorPos (x :: xs) want + 1 =
      ((x :: xs).filter (fun u => decide (u ≤ want))).length := by
  have hhead : (x :: xs).filter (fun u => decide (u ≤ want)) =
      x :: xs.filter (fun u => decide (u ≤ want)) := by
    simp [hx]
  unfold floorPos
  rw [hhead, List.length_cons]
  omega

theorem floorPos_take_eq_filter (x : Nat) (xs : List Nat) (want : Nat) (hx : x ≤ want)
    (hsorted : (x :: xs).Pairwise (· < ·)) :
    (x :: xs).take (floorPos (x :: xs) want + 1) =
      (x :: xs).filter (fun u => decide (u ≤ want)) := by
  rw [filter_eq_take_of_sorted _ hsorted]
  congr 1
  exact floorPos_succ_eq_filter_length x xs want hx

/-- Every element of the greatest prefix is at most the request, and
    every element of the list at most the request lies in the prefix:
    the prefix is exactly the units `≤ want`, so a request naming a
    unit present in the list round-trips to that unit's index. -/
theorem floorPos_take_spec (x : Nat) (xs : List Nat) (want : Nat) (hx : x ≤ want)
    (hsorted : (x :: xs).Pairwise (· < ·)) (y : Nat) :
    y ∈ (x :: xs).take (floorPos (x :: xs) want + 1) ↔ y ∈ (x :: xs) ∧ y ≤ want := by
  rw [floorPos_take_eq_filter x xs want hx hsorted]
  constructor
  · intro hy
    have hm := List.mem_filter.mp hy
    exact ⟨hm.1, of_decide_eq_true hm.2⟩
  · intro hy
    exact List.mem_filter.mpr ⟨hy.1, by simp [hy.2]⟩

theorem floorPos_roundtrip_take (x : Nat) (xs : List Nat) (want : Nat) (hx : x ≤ want)
    (hsorted : (x :: xs).Pairwise (· < ·)) (hmem : want ∈ (x :: xs)) :
    want ∈ (x :: xs).take (floorPos (x :: xs) want + 1) :=
  (floorPos_take_spec x xs want hx hsorted want).mpr ⟨hmem, Nat.le_refl want⟩

/-- Contained `visible_intersection` is idempotent, and translating both
    boxes by the same offset translates the intersection by that offset. -/
theorem visible_intersection_idem (ax0 ay0 ax1 ay1 bx0 by0 bx1 by1 : Int) :
    max (max ax0 bx0) bx0 = max ax0 bx0 ∧ min (min ax1 bx1) bx1 = min ax1 bx1 ∧
    max (max ay0 by0) by0 = max ay0 by0 ∧ min (min ay1 by1) by1 = min ay1 by1 := by
  omega

theorem visible_intersection_translate (ax0 ay0 ax1 ay1 bx0 by0 bx1 by1 d : Int) :
    max (ax0 + d) (bx0 + d) = max ax0 bx0 + d ∧
    min (ax1 + d) (bx1 + d) = min ax1 bx1 + d ∧
    max (ay0 + d) (by0 + d) = max ay0 by0 + d ∧
    min (ay1 + d) (by1 + d) = min ay1 by1 + d := by
  omega

/-- Interval property of `windowSpec` under ordered-band monotonicity: the
    admitted indices form a contiguous interval. Production `row_window`
    returns exactly the cut indices of this interval. -/
theorem windowSpec_interval {n : Nat} {y h : Nat → Int}
    (mono : ∀ a b : Nat, a ≤ b → y a ≤ y b ∧ y a + h a ≤ y b + h b)
    {t b i j k : Nat} (hi : i ∈ windowSpec n y h t b) (hk : k ∈ windowSpec n y h t b)
    (hij : i ≤ j) (hjk : j ≤ k) (hjn : j < n) : j ∈ windowSpec n y h t b := by
  rw [mem_windowSpec] at hi hk ⊢
  obtain ⟨_, h2⟩ := mono i j hij
  obtain ⟨h5, _⟩ := mono j k hjk
  omega

/-- The `chooseStop` winner belongs to the list and is minimal in it. -/
theorem chooseStop_spec {l : List StopKey} {w : StopKey}
    (hw : chooseStop l = some w) : w ∈ l ∧ ∀ s ∈ l, ¬ lessKey s w := by
  refine ⟨chooseStop_mem hw, fun s hs => chooseStop_minimal hw hs⟩

/-- Empty-list boundaries matching the production helpers: an empty unit
    index floors every request to position 0 (`floor_prefix` on an empty
    index), and an empty stop list has no winner (`choose_stop` empty). -/
theorem floorPos_nil (want : Nat) : floorPos [] want = 0 := by
  simp [floorPos]

theorem chooseStop_nil : chooseStop ([] : List StopKey) = none :=
  rfl

/-- Concrete `floorPos` values on the smallest strictly increasing lists:
    the singleton head passes every request, and a three-element list floors
    a request naming its middle unit to that unit's index. -/
theorem floorPos_singleton_zero (want : Nat) : floorPos [0] want = 0 := by
  simp [floorPos]

theorem floorPos_pair_middle : floorPos [0, 1, 2] 1 = 1 := by
  simp [floorPos]

/-- A singleton stop list wins itself, matching `choose_stop` on one stop. -/
theorem chooseStop_singleton (x : StopKey) : chooseStop [x] = some x :=
  rfl

/-- Without fitting, the fitted width is the natural width. -/
theorem fitW_no_fit (w avail : Nat) : fitW w avail false = w :=
  rfl

/-- A zero-length checked range ends where it starts. -/
theorem checkedEnd_zero_length (s : Nat) : checkedEnd s 0 = s := by
  simp [checkedEnd]

/-- The count cap absorbs any further digit once reached. -/
theorem capCount_absorbs_at_cap (d : Nat) (hd : d ≤ 9) : capCount 10000 d = 10000 := by
  unfold capCount
  omega

/-- When every unit exceeds the request the filtered prefix is empty, so
    `floorPos` is 0 by truncated subtraction; the greatest-prefix
    characterization above applies only once the head unit passes. -/
theorem filter_eq_nil_of_all_gt (us : List Nat) (want : Nat)
    (h : ∀ u ∈ us, want < u) :
    us.filter (fun u => decide (u ≤ want)) = [] := by
  rw [List.filter_eq_nil_iff]
  intro y hy
  have hnot : ¬ y ≤ want := by have := h y hy; omega
  simp [hnot]

/-- Below the cap the count step is the plain shift-and-add, matching the
    digit branch of `vim_step` before the `COUNT_MAX` clamp engages. -/
theorem capCount_below_cap (c d : Nat) (h : c * 10 + d ≤ 10000) :
    capCount c d = c * 10 + d := by
  unfold capCount
  omega

/-- A zero-length range starting inside the limit is always contained. -/
theorem checkedOk_zero_length (s limit : Nat) (h : s ≤ limit) :
    checkedOk s 0 limit = true := by
  unfold checkedOk
  rw [decide_eq_true_iff]
  exact ⟨h, Nat.zero_le _⟩

/-- Fitting a slot to its own natural width keeps the width. -/
theorem fitW_fit_self (w : Nat) : fitW w w true = w := by
  simp [fitW]

/-- Flooring a request naming the last unit of a three-element list lands
    on that last unit's index. -/
theorem floorPos_pair_last : floorPos [0, 1, 2] 2 = 2 := by
  simp [floorPos]

/-- A zero serial is never admitted, through the same soundness spec as
    `admission_sound`. -/
theorem admission_zero_serial_rejected (current candidate : PublicationIdentity)
    (latest : Nat) (used : Bool) (h0 : candidate.serial = 0) :
    admission current candidate latest used = false := by
  unfold admission
  rw [decide_eq_false_iff_not]
  rintro ⟨_, _, _, hne⟩
  exact hne h0

/-- A zero-height stack step is always rejected, matching `stack_step`
    requiring a positive step. -/
theorem stackOk_zero_height_rejected (total limit : Nat) :
    stackOk total 0 limit = false := by
  unfold stackOk
  rw [decide_eq_false_iff_not]
  rintro ⟨h1, _⟩
  omega

/-- A nonempty source range contained by a logical line can never
    belong to a disjoint line. The placement search may discard the
    opposite half even for a single-byte path or a multibyte path. -/
theorem preview_search (a b lo hi x y : Nat)
    (valid : a < b) (left : lo ≤ a) (right : b ≤ hi) :
    (y ≤ lo → y < b) ∧ (hi ≤ x → a < x) ∧
    (x ≤ a → b ≤ y → ¬ (y ≤ lo ∨ hi ≤ x)) := by
  omega

/-- Extracting the selected destination from a line preserves its
    absolute offset and length without adding placeholder bytes. -/
theorem preview_selection (lo a b hi : Nat)
    (left : lo ≤ a) (valid : a < b) (right : b ≤ hi) :
    lo + (a - lo) = a ∧ (b - lo) - (a - lo) = b - a ∧
    checkedOk (a - lo) (b - a) (hi - lo) = true := by
  rw [checkedOk_iff]
  omega

end Emaki.DocumentHost
