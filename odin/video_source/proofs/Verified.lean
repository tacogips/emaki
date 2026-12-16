/- Independent safety properties for bridge resource retirement.
   These abstract results do not establish FFI lifetime or GPU behavior. -/
namespace Emaki.VideoSource

inductive Phase where
  | vacant | ready | bound
  deriving DecidableEq

inductive Completion where
  | pending | ok | gpuError | otherError
  deriving DecidableEq

def retires (phase : Phase) (completion : Completion) : Bool :=
  phase == .bound && (completion == .ok || completion == .gpuError)

def mayCancel (phase : Phase) (discardedUnsubmitted : Bool) : Bool :=
  phase == .ready || (phase == .bound && discardedUnsubmitted)

def cancelRetires (phase : Phase) (succeeded : Bool) : Bool :=
  succeeded && (phase == .ready || phase == .bound)

theorem refused_cancel_preserves_debt (phase : Phase) :
    cancelRetires phase false = false := by
  cases phase <;> decide

theorem cancel_retirement_requires_success (phase : Phase) (succeeded : Bool)
    (h : cancelRetires phase succeeded = true) :
    succeeded = true ∧ (phase = .ready ∨ phase = .bound) := by
  cases phase <;> cases succeeded <;> simp_all [cancelRetires]

def mayPublish (phase : Phase) (completion : Completion)
    (stampMatches displayCurrent : Bool) : Bool :=
  retires phase completion && completion == .ok && stampMatches && displayCurrent

theorem pending_never_retires (phase : Phase) : retires phase .pending = false := by
  cases phase <;> decide

theorem cancel_requires_safe_phase (phase : Phase) (discarded : Bool)
    (h : mayCancel phase discarded = true) :
    phase = .ready ∨ (phase = .bound ∧ discarded = true) := by
  cases phase <;> cases discarded <;> simp_all [mayCancel]

theorem publication_requires_current_success (phase : Phase) (completion : Completion)
    (stampMatches displayCurrent : Bool)
    (h : mayPublish phase completion stampMatches displayCurrent = true) :
    phase = .bound ∧ completion = .ok ∧ stampMatches = true ∧ displayCurrent = true := by
  cases phase <;> cases completion <;> cases stampMatches <;> cases displayCurrent <;>
    simp_all [mayPublish, retires]

#print axioms pending_never_retires
#print axioms refused_cancel_preserves_debt
#print axioms cancel_retirement_requires_success
#print axioms cancel_requires_safe_phase
#print axioms publication_requires_current_success
end Emaki.VideoSource

namespace Emaki.VideoSource

/- Abstract reference accounting: a handoff adds a pool reference while the
   provider is live. This says nothing about atomicity or native callbacks. -/
theorem handoff_preserves_pool_reference (providerRefs : Nat)
    (live : 0 < providerRefs) :
    0 < providerRefs + 1 ∧ 0 < (providerRefs + 1) - providerRefs := by
  omega

theorem emissions_and_run_release (emissions : Nat) :
    (1 + emissions) - emissions - 1 = 0 := by
  omega

theorem no_early_zero_before_final_release (remaining : Nat) :
    0 < 1 + remaining := by
  omega

#print axioms handoff_preserves_pool_reference
#print axioms emissions_and_run_release
#print axioms no_early_zero_before_final_release
end Emaki.VideoSource

namespace Emaki.VideoSource

/- The active pixel rectangle is indexed relative to its active base. These
   natural-number results describe the arithmetic contract, not native memory. -/
theorem guarded_subtraction_iff (offset span size : Nat) (h : offset ≤ size) :
    span ≤ size - offset ↔ offset + span ≤ size := by
  omega

theorem active_channel_below_span (w h pitch x y : Nat)
    (hx : x < w) (hy : y < h) :
    y * pitch + 4 * x + 3 < (h - 1) * pitch + 4 * w := by
  have hy' : y ≤ h - 1 := by omega
  have hp := Nat.mul_le_mul_right pitch hy'
  omega

theorem active_channel_below_allocation (w h pitch x y offset size : Nat)
    (hx : x < w) (hy : y < h)
    (bound : offset + ((h - 1) * pitch + 4 * w) ≤ size) :
    offset + (y * pitch + 4 * x + 3) < size := by
  have channel := active_channel_below_span w h pitch x y hx hy
  omega

#print axioms guarded_subtraction_iff
#print axioms active_channel_below_span
#print axioms active_channel_below_allocation
end Emaki.VideoSource

namespace Emaki.VideoSource

-- All inputs arrive as u64. Only after these sums are computed can the
-- signed int guards in active_bounds be applied.
theorem margin_arithmetic (w h l r t b : Nat)
    (hw : w < 2^64) (hh : h < 2^64) (hl : l < 2^64) (hr : r < 2^64)
    (ht : t < 2^64) (hb : b < 2^64) :
    l + w + r < 2^128 ∧ t + h + b < 2^128 ∧ 4 * (l + w + r) < 2^128 := by
  omega

-- Even invalid layouts are safe to evaluate after the width, height and
-- pitch checks. No assumption about a successful final bounds check.
theorem intermediate_products (w h l r t b pitch : Nat)
    (width : 4 * (l + w + r) < 2^63) (height : t + h + b < 2^63)
    (stride : pitch < 2^63) :
    t * pitch + 4 * l < 2^128 ∧ (h - 1) * pitch + 4 * w < 2^128 ∧
    (t * pitch + 4 * l) + ((h - 1) * pitch + 4 * w) < 2^128 := by
  have hp := Nat.mul_le_mul (show t ≤ 2^63 by omega) (Nat.le_of_lt stride)
  have hq := Nat.mul_le_mul (show h - 1 ≤ 2^63 by omega) (Nat.le_of_lt stride)
  omega

theorem slice_access (w h x y pitch offset size : Nat)
    (hx : x < w) (hy : y < h) (signed : size < 2^63)
    (start : offset ≤ size) (fits : (h-1)*pitch + 4*w ≤ size-offset) :
    let span := (h-1)*pitch + 4*w
    let channel := y*pitch + 4*x + 3
    channel < span ∧ offset + channel < offset + span ∧
    offset + span ≤ size ∧ span < 2^63 := by
  have hit := active_channel_below_span w h pitch x y hx hy
  have bound := (guarded_subtraction_iff offset ((h-1)*pitch + 4*w) size start).mp fits
  dsimp
  omega

#print axioms margin_arithmetic
#print axioms intermediate_products
#print axioms slice_access
end Emaki.VideoSource
