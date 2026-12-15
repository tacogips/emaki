/-
  Chart.lean: mathematical model of the chart view viewport arithmetic with proofs.

  Scope. Functions over `Nat`/`Int` that restate odin/chart_view/interaction/pan.odin
  and the drag/wheel clamps of input.odin:

    * `resolve pinned x M`: M when pinned, otherwise `min x M`
      (Odin: resolve_offset) is bounded, idempotent, tracks growth when pinned
      and keeps an unpinned offset that already fits;
    * signed wheel and drag steps clamp into [0, M] (wheel_target, drag_step);
    * for positive integral slot width S and viewport width W with x + W <= N * S,
      slot i < N intersects [x, x + W) iff `x / S <= i < ceil ((x + W) / S)`
      (visible_range); the exclusive end is at most N, the first slot is a valid
      global index and rebased slot positions stay in (-S, W);
    * two independent worked examples (20 slots of 40 points in a 300 wide plot).

  Lengths are integers. Half points double every length: the statements are
  scale invariant and `half_witness` instantiates them at doubled lengths.

  Not covered (checked by the Odin tests, the Quint replay and review): f64 rounding,
  float to f32 conversion, allocation, event routing and pixels. This is a mathematical
  contract with no runtime Lean dependency. No sorry, admit or axiom is used.
-/

namespace Emaki.ChartView

/-! ## Scroll resolution -/

/-- Effective offset: pinned follows the maximum, otherwise clamp. -/
def resolve : Bool → Nat → Nat → Nat
  | true, _, m => m
  | false, x, m => min x m

theorem resolve_le (p : Bool) (x m : Nat) : resolve p x m ≤ m := by
  cases p
  · show min x m ≤ m
    omega
  · show m ≤ m
    omega

theorem resolve_idem (p : Bool) (x m : Nat) :
    resolve p (resolve p x m) m = resolve p x m := by
  cases p
  · show min (min x m) m = min x m
    omega
  · rfl

/-- A pinned viewport tracks the latest edge under growth. -/
theorem latest_tracks (x m m' : Nat) (_h : m ≤ m') : resolve true x m' = m' := rfl

/-- An unpinned offset that fits keeps its value, also when the content grows. -/
theorem unpinned_preserved (x m m' : Nat) (hx : x ≤ m) (h : m ≤ m') :
    resolve false x m' = x := by
  show min x m' = x
  omega

/-- Start unpins at zero even when there is no travel. -/
theorem start_zero (m : Nat) : resolve false 0 m = 0 := by
  show min 0 m = 0
  omega

/-- Resolving never grows an unpinned offset. -/
theorem unpinned_le (x m : Nat) : resolve false x m ≤ x := by
  show min x m ≤ x
  omega

/-! ## Signed wheel and drag steps -/

/-- Clamp into [lo, hi]. -/
def clampI (lo hi v : Int) : Int := max lo (min v hi)

/-- Wheel: the viewport moves by minus the delta, clamped into [0, M]. -/
def wheel (prev dx : Int) (m : Nat) : Int := clampI 0 m (prev - dx)

/-- Drag: the viewport moves by (last x - current x), clamped into [0, M]. -/
def drag (prev lastX x : Int) (m : Nat) : Int := clampI 0 m (prev + (lastX - x))

theorem wheel_in_range (prev dx : Int) (m : Nat) :
    0 ≤ wheel prev dx m ∧ wheel prev dx m ≤ (m : Int) := by
  unfold wheel clampI
  omega

theorem drag_in_range (prev lastX x : Int) (m : Nat) :
    0 ≤ drag prev lastX x m ∧ drag prev lastX x m ≤ (m : Int) := by
  unfold drag clampI
  omega

/-- Zero travel is a no-op for an in-range offset. -/
theorem wheel_zero (prev : Int) (m : Nat) (h0 : 0 ≤ prev) (h1 : prev ≤ (m : Int)) :
    wheel prev 0 m = prev := by
  unfold wheel clampI
  omega

theorem drag_still (prev lastX : Int) (m : Nat) (h0 : 0 ≤ prev) (h1 : prev ≤ (m : Int)) :
    drag prev lastX lastX m = prev := by
  unfold drag clampI
  omega

/-- Re-pinning: an offset within one point of M counts as the latest edge. -/
def repin (next : Int) (m : Nat) : Bool := decide ((m : Int) - next ≤ 1)

theorem repin_end (m : Nat) : repin m m = true := by
  unfold repin
  exact decide_eq_true (by omega)

/-! ## Outward edge accumulation -/

/-- The accumulator carried into a left edge step: a positive value clears on reversal. -/
def baseL (acc : Int) : Int := if acc > 0 then 0 else acc

/-- The accumulator carried into a right edge step: a negative value clears on reversal. -/
def baseR (acc : Int) : Int := if acc < 0 then 0 else acc

/-- Left edge: sums negative deltas, clears on reversal, emits once at the threshold. -/
def edgeLeft (acc delta thr : Int) : Int × Bool :=
  if thr > 0 ∧ baseL acc + delta ≤ -thr then (0, true) else (baseL acc + delta, false)

/-- Right edge: mirror image. -/
def edgeRight (acc delta thr : Int) : Int × Bool :=
  if thr > 0 ∧ baseR acc + delta ≥ thr then (0, true) else (baseR acc + delta, false)

theorem edgeLeft_emit_resets (acc delta thr : Int) (h : (edgeLeft acc delta thr).2 = true) :
    (edgeLeft acc delta thr).1 = 0 := by
  unfold edgeLeft at h ⊢
  by_cases hc : thr > 0 ∧ baseL acc + delta ≤ -thr
  · rw [ite_eq_left hc] <;> rfl
  · rw [ite_eq_right hc] at h
    simp at h

theorem edgeRight_emit_resets (acc delta thr : Int) (h : (edgeRight acc delta thr).2 = true) :
    (edgeRight acc delta thr).1 = 0 := by
  unfold edgeRight at h ⊢
  by_cases hc : thr > 0 ∧ baseR acc + delta ≥ thr
  · rw [ite_eq_left hc] <;> rfl
  · rw [ite_eq_right hc] at h
    simp at h

/-- An invalid threshold never emits. -/
theorem edgeLeft_invalid (acc delta thr : Int) (h : thr ≤ 0) :
    (edgeLeft acc delta thr).2 = false := by
  unfold edgeLeft
  have hn : ¬ (thr > 0 ∧ baseL acc + delta ≤ -thr) := by
    intro hh
    omega
  rw [ite_eq_right hn] <;> rfl

theorem edgeRight_invalid (acc delta thr : Int) (h : thr ≤ 0) :
    (edgeRight acc delta thr).2 = false := by
  unfold edgeRight
  have hn : ¬ (thr > 0 ∧ baseR acc + delta ≥ thr) := by
    intro hh
    omega
  rw [ite_eq_right hn] <;> rfl

/-! ## Visible slot window -/

theorem floor_le_iff (S x i : Nat) (hS : 0 < S) : x / S ≤ i ↔ x < (i + 1) * S := by
  have h : x / S < i + 1 ↔ x < (i + 1) * S := Nat.div_lt_iff_lt_mul hS
  constructor
  · intro hi
    exact h.mp (by omega)
  · intro hi
    have := h.mpr hi
    omega

theorem lt_ceil_iff (S a i : Nat) (hS : 0 < S) : i < (a + S - 1) / S ↔ i * S < a := by
  have h : (a + S - 1) / S < i + 1 ↔ a + S - 1 < (i + 1) * S := Nat.div_lt_iff_lt_mul hS
  have e : (i + 1) * S = i * S + S := by rw [Nat.add_mul, Nat.one_mul]
  rw [e] at h
  omega

/-- Slot i < N is in the half open range [x / S, ceil ((x + W) / S)) iff it intersects
the viewport [x, x + W). -/
theorem range_iff (S W x N i : Nat) (hS : 0 < S) (hW : 0 < W) (hx : x + W ≤ N * S) (hi : i < N) :
    (x / S ≤ i ∧ i < (x + W + S - 1) / S) ↔ (i * S < x + W ∧ x < (i + 1) * S) := by
  have _ := hW
  have _ := hx
  have _ := hi
  rw [floor_le_iff S x i hS, lt_ceil_iff S (x + W) i hS]
  exact ⟨fun h => ⟨h.2, h.1⟩, fun h => ⟨h.2, h.1⟩⟩

/-- The exclusive end never exceeds the slot count. -/
theorem end_le_count (S W x N : Nat) (hS : 0 < S) (hx : x + W ≤ N * S) :
    (x + W + S - 1) / S ≤ N := by
  have := lt_ceil_iff S (x + W) N hS
  omega

/-- A nonempty viewport inside the content starts at a valid global slot and the range
is nonempty. -/
theorem first_valid (S W x N : Nat) (hS : 0 < S) (hW : 0 < W) (hx : x + W ≤ N * S) :
    x / S < N ∧ x / S < (x + W + S - 1) / S := by
  have hle : x / S * S ≤ x := Nat.div_mul_le_self x S
  constructor
  · exact (Nat.div_lt_iff_lt_mul hS).mpr (by omega)
  · exact (lt_ceil_iff S (x + W) (x / S) hS).mpr (by omega)

/-- Rebasing a visible slot near the viewport keeps its local position in (-S, W). -/
theorem rebase_bounds (S W x i : Nat) (h1 : i * S < x + W) (h2 : x < (i + 1) * S) :
    -(S : Int) < ((i * S : Nat) : Int) - (x : Int) ∧ ((i * S : Nat) : Int) - (x : Int) < (W : Int) := by
  have e : (i + 1) * S = i * S + S := by rw [Nat.add_mul, Nat.one_mul]
  rw [e] at h2
  generalize i * S = t at h1 h2 ⊢
  omega

/-- Every index of the range is a valid global index. -/
theorem range_valid (S W x N i : Nat) (hS : 0 < S) (hx : x + W ≤ N * S)
    (hi : i < (x + W + S - 1) / S) : i < N := by
  have := end_le_count S W x N hS hx
  omega

/-! ## Worked examples shared with the Odin tests -/

/-- 20 slots of 40 in a 300 wide plot: M = 500. Wheel +60 gives 440, appending one slot
gives M = 540 and keeps 440, Latest gives 540 and Start gives 0. -/
theorem example_traces :
    resolve true 0 500 = 500 ∧
    wheel 500 60 500 = 440 ∧
    resolve false 440 540 = 440 ∧
    resolve true 440 540 = 540 ∧
    resolve false 0 540 = 0 := by
  decide

/-- The visible window of that content at offset 500: slots 12 through 19. -/
theorem example_window : 500 / 40 = 12 ∧ (500 + 300 + 40 - 1) / 40 = 20 := by
  decide

/-- Half points: the same window with every length doubled gives the same slot range. -/
theorem half_witness :
    (2 * 500) / (2 * 40) = 500 / 40 ∧ (2 * 500 + 2 * 300 + 2 * 40 - 1) / (2 * 40) = 20 := by
  decide

/-- From offset 0, dragging X 100 to 140 to 180 accumulates -40 then -80 and emits once
at the threshold 80. -/
theorem example_edge :
    (edgeLeft 0 (-40) 80).2 = false ∧ (edgeLeft (edgeLeft 0 (-40) 80).1 (-40) 80) = (0, true) := by
  decide

end Emaki.ChartView
