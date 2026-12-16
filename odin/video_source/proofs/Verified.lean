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

-- The phase remains bound for a pending observation, independently of the
-- display's freshness. This models the decision, not the GPU command itself.
def phaseAfterPoll (phase : Phase) (completion : Completion) : Phase :=
  if retires phase completion then .vacant else phase

theorem pending_preserves_bound : phaseAfterPoll .bound .pending = .bound := by
  decide

theorem retirement_only_from_bound (phase : Phase) (completion : Completion)
    (h : retires phase completion = true) :
    phase = .bound ∧ (completion = .ok ∨ completion = .gpuError) := by
  cases phase <;> cases completion <;> simp_all [retires]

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
#print axioms pending_preserves_bound
#print axioms retirement_only_from_bound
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

namespace Emaki.VideoSource

structure Input where
  prefer : Nat := 1
  present : Nat := 1
  bgra : Nat := 1
  planar : Nat := 0
  isOpaque : Nat := 1
  surface : Nat := 1
  planes : Nat := 0
  w : Nat := 2
  h : Nat := 2
  iw : Nat := 2
  ih : Nat := 2
  ow : Nat := 2
  oh : Nat := 2
  rotation : Nat := 0
  l : Nat := 0
  r : Nat := 0
  t : Nat := 0
  b : Nat := 0
  pitch : Nat := 16
  size : Nat := 24

def Input.startByte (i : Input) := i.t * i.pitch + 4 * i.l
def Input.spanBytes (i : Input) := (i.h - 1) * i.pitch + 4 * i.w
def Input.row (i : Input) := 4 * (i.l + i.w + i.r)
def Input.rows (i : Input) := i.t + i.h + i.b

def Input.supported (i : Input) : Bool :=
  i.bgra == 1 && i.planar == 0 && i.planes == 0 &&
  (0 < i.w && i.w ≤ 16384) && (0 < i.h && i.h ≤ 16384) &&
  i.iw == i.w && i.ih == i.h && i.rotation ≤ 3

def Input.signedFit (i : Input) : Bool :=
  i.row < 2^63 && i.rows < 2^63 && i.pitch < 2^63 && i.size < 2^63

def Input.safe (i : Input) : Prop :=
  i.present = 1 ∧ i.supported = true ∧ 0 < i.ow ∧ 0 < i.oh ∧
  4*i.ow*i.oh ≤ 2^26 ∧ i.signedFit = true ∧ i.row ≤ i.pitch ∧
  i.startByte + i.spanBytes ≤ i.size

def Input.eligible (i : Input) : Prop :=
  i.prefer = 1 ∧ i.rotation = 0 ∧ i.ow = i.w ∧ i.oh = i.h ∧
  i.isOpaque = 1 ∧ i.l+i.r+i.t+i.b = 0 ∧ i.surface = 1

def Input.fault (i : Input) : Nat :=
  if i.present ≠ 1 then 6
  else if i.supported = false then 3
  else if i.ow = 0 ∨ i.oh = 0 then 2
  else if 4*i.ow*i.oh > 2^26 then 9
  else if i.signedFit = false then 9
  else if i.pitch < i.row then 2
  else if i.startByte + i.spanBytes > i.size then 7
  else 0

def Input.reason (i : Input) : Nat :=
  if i.prefer ≠ 1 then 1
  else if i.rotation ≠ 0 ∨ i.ow ≠ i.w ∨ i.oh ≠ i.h then 2
  else if i.isOpaque ≠ 1 then 3
  else if i.l+i.r+i.t+i.b ≠ 0 then 4
  else if i.surface ≠ 1 then 5
  else 0

inductive Route where
  | reject | direct | software
  deriving DecidableEq

def classify (i : Input) : Route :=
  if i.fault ≠ 0 then .reject else if i.reason = 0 then .direct else .software

theorem split_value {α : Type} (p : Prop) [Decidable p] (a b c : α) :
    (if p then a else b) = c ↔ (p ∧ a = c) ∨ (¬ p ∧ b = c) := by
  by_cases h : p <;> simp [h]

#print axioms split_value

theorem valid_iff (i : Input) : i.fault = 0 ↔ i.safe := by
  simp [Input.fault, Input.safe, split_value, Nat.pos_iff_ne_zero]
  <;> grind

theorem eligible_iff (i : Input) : i.reason = 0 ↔ i.eligible := by
  simp [Input.reason, Input.eligible, split_value] <;> grind

theorem direct_iff (i : Input) : classify i = .direct ↔ i.safe ∧ i.eligible := by
  simp [classify, split_value, valid_iff, eligible_iff]

theorem software_iff (i : Input) :
    classify i = .software ↔ i.safe ∧ ¬ i.eligible := by
  simp [classify, split_value, valid_iff, eligible_iff]

theorem rejected_iff (i : Input) : classify i = .reject ↔ ¬ i.safe := by
  simp [classify, split_value, valid_iff]

theorem unique_route (i : Input) :
    (i.safe ∧ i.eligible) ∨ (i.safe ∧ ¬ i.eligible) ∨ ¬ i.safe := by
  rw [← direct_iff, ← software_iff, ← rejected_iff]
  cases classify i <;> simp

theorem division_guard (h pitch size row : Nat) (p : 0 < pitch) (fits : row ≤ size) :
    h-1 ≤ (size-row)/pitch ↔ (h-1)*pitch + row ≤ size := by
  rw [Nat.le_div_iff_mul_le p]
  omega

theorem scratch_limit (w h : Nat) (axis : w ≤ 16384)
    (accepted : 4*w*h ≤ 2^26) : 4*w ≤ 65536 ∧ 4*w*h < 2^63 := by
  omega

-- Flags denote required decoder work in the abstract plan.
def cpuWork (route : Route) : Bool × Bool × Bool :=
  let copy := route == .software
  (copy, copy, copy)

theorem direct_avoids_cpu (i : Input) (ok : i.safe) (ready : i.eligible) :
    cpuWork (classify i) = (false, false, false) := by
  rw [(direct_iff i).mpr ⟨ok, ready⟩]
  rfl

#print axioms valid_iff
#print axioms eligible_iff
#print axioms direct_iff
#print axioms software_iff
#print axioms rejected_iff
#print axioms unique_route
#print axioms division_guard
#print axioms scratch_limit
#print axioms direct_avoids_cpu
end Emaki.VideoSource
