/- Scalar contracts only. Native owners, allocation, and submission are not modeled here. -/
import Std

namespace Emaki.StreamComposer

inductive Gate where | blocked | empty | send deriving DecidableEq, Repr
inductive Action where | publish | clear | discard deriving DecidableEq, Repr
inductive Release where | hold | complete | abandon deriving DecidableEq, Repr

def submitGate (ready marked : Bool) (bytes : Nat) : Gate :=
  if !ready || marked then .blocked else if bytes = 0 then .empty else .send

theorem submit_eligible (ready marked : Bool) (bytes : Nat) :
    (submitGate ready marked bytes = .send ↔ ready ∧ ¬marked ∧ bytes > 0) ∧
    (submitGate ready marked bytes = .empty ↔ ready ∧ ¬marked ∧ bytes = 0) := by
  cases ready <;> cases marked <;> cases bytes <;> simp [submitGate]

def issue (next max : Nat) : Nat × Nat × Bool :=
  if next = max then (0, next, false) else (next, next + 1, true)

theorem issue_exact (next max : Nat) (_h : next ≤ max) :
    (next < max → issue next max = (next, next + 1, true)) ∧
    (next = max → issue next max = (0, next, false)) := by
  constructor
  · intro lt; simp [issue, Nat.ne_of_lt lt]
  · intro eq; simp [issue, eq]

def live (found assistant streaming : Bool) : Bool := found && assistant && streaming

theorem stale_inert (found assistant streaming : Bool) (state : α) (change : α → α)
    (h : live found assistant streaming = false) :
    (if live found assistant streaming then change state else state) = state := by
  simp [h]

def settle (ok residual : Bool) : Action :=
  if ok then .publish else if residual then .clear else .discard

theorem settle_exact (ok residual : Bool) :
    (settle ok residual = .publish ↔ ok) ∧
    (settle ok residual = .clear ↔ ¬ok ∧ residual) ∧
    (settle ok residual = .discard ↔ ¬ok ∧ ¬residual) := by
  cases ok <;> cases residual <;> simp [settle]

def extent (rows added limit : Nat) : Nat × Bool :=
  if rows > limit || added > limit - rows then (0, false) else ((rows + added) * 20, true)

theorem extent_checked (rows added limit : Nat) :
    extent rows added limit = if rows + added ≤ limit then ((rows + added) * 20, true) else (0, false) := by
  unfold extent
  by_cases h : rows + added ≤ limit
  · have a : ¬ rows > limit := by omega
    have b : ¬ added > limit - rows := by omega
    simp [h, a, b]
  · by_cases a : rows > limit
    · simp [h, a]
    · have b : added > limit - rows := by omega
      simp [h, b]

def split (height : Nat) : Nat × Nat := (height / 2, height - height / 2)

theorem split_partition (height : Nat) :
    (split height).1 + (split height).2 = height ∧
    (split height).2 - (split height).1 ≤ 1 := by
  simp only [split]
  omega

def clampTop (want total viewport : Nat) (follow : Bool) : Nat :=
  let maximum := total - viewport
  if follow || want > maximum then maximum else want

theorem anchor_bounded (want total viewport : Nat) (follow : Bool) :
    clampTop want total viewport follow =
      (if follow then total - viewport else min want (total - viewport)) := by
  cases follow <;> simp [clampTop, Nat.min_def] <;> split <;> split <;> omega

def retire (matching encoded reconciled submitted completed : Bool) : Release :=
  if !matching || !encoded then .hold
  else if completed then .complete
  else if reconciled && !submitted then .abandon else .hold

theorem release_conditions (m e r s c : Bool) :
    (retire m e r s c = .complete ↔ m ∧ e ∧ c) ∧
    (retire m e r s c = .abandon ↔ m ∧ e ∧ ¬c ∧ r ∧ ¬s) := by
  cases m <;> cases e <;> cases r <;> cases s <;> cases c <;> simp [retire]

/-- The owner must consume the encoded bit on either release. This models
    the adapter contract, which still needs a native replay check. -/
def remaining (encoded : Bool) (action : Release) : Bool :=
  match action with
  | .hold => encoded
  | .complete | .abandon => false

theorem release_once (m e r s c m' r' s' c' : Bool)
    (released : retire m e r s c ≠ .hold) :
    retire m' (remaining e (retire m e r s c)) r' s' c' = .hold := by
  cases h : retire m e r s c <;> simp_all [remaining, retire]

end Emaki.StreamComposer
