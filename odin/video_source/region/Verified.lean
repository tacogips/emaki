/- Region decisions, bounded slot occupancy and receipt lifetimes.
   The host supplies observed pool outcomes and display freshness. -/
namespace Emaki.VideoSource.Region

inductive Phase where
  | vacant | ready | bound
  deriving DecidableEq

structure Effect where
  phase : Phase
  bound : Bool
  cancel : Bool
  deriving DecidableEq

def decideRegion (phase : Phase) (ok encoded : Bool) : Effect :=
  if phase != .ready then ⟨phase, false, false⟩
  else if ok && encoded then ⟨.bound, true, false⟩
  else ⟨.ready, false, true⟩

/- Stated separately as the allowed result for each observation. -/
def allowed (phase : Phase) (ok encoded : Bool) (effect : Effect) : Prop :=
  match phase, ok, encoded with
  | .vacant, _, _ => effect = ⟨.vacant, false, false⟩
  | .bound, _, _ => effect = ⟨.bound, false, false⟩
  | .ready, true, true => effect = ⟨.bound, true, false⟩
  | .ready, _, _ => effect = ⟨.ready, false, true⟩

theorem region_spec (phase : Phase) (ok encoded : Bool) (effect : Effect) :
    allowed phase ok encoded effect ↔ effect = decideRegion phase ok encoded := by
  cases phase <;> cases ok <;> cases encoded <;> simp [allowed, decideRegion]

theorem bind_iff (phase : Phase) (ok encoded : Bool) :
    (decideRegion phase ok encoded).bound = true ↔
      phase = .ready ∧ ok = true ∧ encoded = true := by
  cases phase <;> cases ok <;> cases encoded <;> decide

theorem cleanup_iff (phase : Phase) (ok encoded : Bool) :
    (decideRegion phase ok encoded).cancel = true ↔
      phase = .ready ∧ (ok = false ∨ encoded = false) := by
  cases phase <;> cases ok <;> cases encoded <;> decide

/- A successful invisible draw cannot create a command obligation.  Cleanup
   refusal leaves the ticket Ready, so it cannot authorize submission either. -/
theorem skip_safe :
    (decideRegion .ready true false).bound = false ∧
    (decideRegion .ready true false).cancel = true ∧
    (decideRegion .ready true false).phase = .ready := by
  decide

/- Cancellation changes the selected ticket only when the pool confirms
   retirement.  The key and primary status survive a refusal verbatim. -/
structure Ticket where
  phase : Phase
  key : Nat
  primary : Nat
  deriving DecidableEq

def cancelTicket (ticket : Ticket) (success : Bool) : Ticket × Bool :=
  if ticket.phase ≠ .vacant ∧ success then
    (⟨.vacant, ticket.key, ticket.primary⟩, true)
  else (ticket, false)

theorem cleanup_result (key primary : Nat) :
    cancelTicket ⟨.ready, key, primary⟩ false = (⟨.ready, key, primary⟩, false) ∧
    cancelTicket ⟨.ready, key, primary⟩ true = (⟨.vacant, key, primary⟩, true) ∧
    cancelTicket ⟨.vacant, key, primary⟩ true = (⟨.vacant, key, primary⟩, false) ∧
    let refused := (cancelTicket ⟨.ready, key, primary⟩ false).1
    let retried := cancelTicket refused true
    retried.2 = true ∧ (cancelTicket retried.1 true).2 = false := by
  simp [cancelTicket]

def eligible (phase : Phase) (matching fresh : Bool) : Bool :=
  phase == .bound && matching && fresh

theorem submit_safe (phase : Phase) (matching fresh : Bool) :
    eligible phase matching fresh = true ↔
      phase = .bound ∧ matching = true ∧ fresh = true := by
  cases phase <;> cases matching <;> cases fresh <;> decide

theorem skip_not_eligible (matching fresh : Bool) :
    eligible (decideRegion .ready true false).phase matching fresh = false := by
  cases matching <;> cases fresh <;> decide

inductive PollResult where
  | pending | otherError | ok | gpuError
  deriving DecidableEq

structure PollEffect where
  phase : Phase
  retired : Bool
  publishable : Bool
  deriving DecidableEq

def poll (phase : Phase) (result : PollResult) (fresh : Bool) : PollEffect :=
  if phase != .bound then ⟨phase, false, false⟩
  else match result with
    | .pending | .otherError => ⟨.bound, false, false⟩
    | .ok => ⟨.vacant, true, fresh⟩
    | .gpuError => ⟨.vacant, true, false⟩

theorem terminal_safe (result : PollResult) (fresh : Bool) :
    ((poll .bound result fresh).retired = true ↔
      result = .ok ∨ result = .gpuError) ∧
    ((poll .bound result fresh).publishable = true ↔
      result = .ok ∧ fresh = true) ∧
    ((poll .bound result fresh).retired = false →
      (poll .bound result fresh).phase = .bound) := by
  cases result <;> cases fresh <;> decide

/- A slot update is local even if the two slots hold identical tickets. -/
def updateSlot (slots : Nat → Ticket) (selected : Nat) (value : Ticket) : Nat → Ticket :=
  fun index => if index = selected then value else slots index

def occupied (ticket : Ticket) : Nat :=
  if ticket.phase = .vacant then 0 else 1

def occupancy (slots : Nat → Ticket) : Nat → Nat
  | 0 => 0
  | n + 1 => occupancy slots n + occupied (slots n)

theorem occupancy_bound (slots : Nat → Ticket) (capacity : Nat) :
    occupancy slots capacity ≤ capacity := by
  induction capacity with
  | zero => exact Nat.le_refl 0
  | succ n ih =>
    have h : occupied (slots n) ≤ 1 := by unfold occupied; split <;> decide
    rw [occupancy]
    omega

/- Prefixes ending before the selected index do not change. For later
   prefixes use addition on both sides to avoid truncated subtraction. -/
theorem prefix_update (slots : Nat → Ticket) (selected : Nat) (value : Ticket) (n : Nat) :
    let next := updateSlot slots selected value
    (n ≤ selected → occupancy next n = occupancy slots n) ∧
    (selected < n → occupancy next n + occupied (slots selected) =
      occupancy slots n + occupied value) := by
  dsimp only
  induction n with
  | zero => simp [occupancy]
  | succ n ih =>
    simp only [occupancy]
    by_cases eq : n = selected
    · subst n
      simp [updateSlot, ih.1 (Nat.le_refl selected), Nat.add_right_comm] <;> omega
    · have same := show updateSlot slots selected value n = slots n by simp [updateSlot, eq]
      rw [same]
      constructor
      · intro h
        rw [ih.1 (by omega)]
      · intro h
        have previous := ih.2 (by omega)
        omega

theorem slot_frame (slots : Nat → Ticket) (capacity selected sibling : Nat)
    (value : Ticket) (valid : selected < capacity) (different : sibling ≠ selected) :
    let next := updateSlot slots selected value
    next sibling = slots sibling ∧ next selected = value ∧
    occupancy next capacity ≤ capacity ∧
    occupancy next capacity + occupied (slots selected) =
      occupancy slots capacity + occupied value := by
  exact ⟨by simp [updateSlot, different], by simp [updateSlot],
    occupancy_bound _ _, (prefix_update slots selected value capacity).2 valid⟩

/- The key here is the selected slot generation. Retirement vacates the
   slot and counts one fewer live input without recycling that generation. -/
theorem retire_frame (slots : Nat → Ticket) (capacity selected : Nat)
    (valid : selected < capacity) (live : (slots selected).phase ≠ .vacant) :
    let retired := { slots selected with phase := Phase.vacant }
    let next := updateSlot slots selected retired
    (next selected).key = (slots selected).key ∧
    occupancy next capacity + 1 = occupancy slots capacity ∧
    (cancelTicket (next selected) true).2 = false := by
  let retired := { slots selected with phase := Phase.vacant }
  have count := (prefix_update slots selected retired capacity).2 valid
  have old : occupied (slots selected) = 1 := by simp [occupied, live]
  have empty : occupied retired = 0 := by simp [occupied, retired]
  rw [old, empty, Nat.add_zero] at count
  exact ⟨by simp [updateSlot], count, by simp [updateSlot, cancelTicket]⟩

inductive Operation where
  | current | discard | poll
  deriving DecidableEq

inductive Gate where
  | owner | stale | duplicate | phase | ok
  deriving DecidableEq

/- The booleans represent independently checked owner, index/generation and
   full stamp/route equality. The order is part of the public contract. -/
def receiptGate (owner identity : Bool) (phase : Phase)
    (key : Bool) (op : Operation) : Gate :=
  if !owner then .owner
  else if !identity then .stale
  else if phase = .vacant then .duplicate
  else if !key then .stale
  else if phase = .ready ∧ op != .discard then .phase
  else .ok

theorem receipt_safe (identity key : Bool) (phase : Phase) (op : Operation) :
    receiptGate false identity phase key op = .owner ∧
    receiptGate true false phase key op = .stale ∧
    receiptGate true true .vacant key op = .duplicate ∧
    receiptGate true true .ready false op = .stale ∧
    receiptGate true true .bound false op = .stale ∧
    receiptGate true true .bound true op = .ok ∧
    receiptGate true true .ready true .discard = .ok ∧
    receiptGate true true .ready true .current = .phase ∧
    receiptGate true true .ready true .poll = .phase := by
  cases identity <;> cases key <;> cases phase <;> cases op <;> decide

/- A skip contributes no new command debt. Updating another slot preserves
   the first slot, and both bound receipts must be fresh to publish. -/
theorem shared_safe (slots : Nat → Ticket) (first second : Nat)
    (value : Ticket) (different : first ≠ second) (freshA freshB : Bool) :
    updateSlot slots second value first = slots first ∧
    (decideRegion .ready true false).bound = false ∧
    (eligible .bound true freshA && eligible .bound true freshB = true ↔
      freshA = true ∧ freshB = true) := by
  constructor
  · simp [updateSlot, different]
  · cases freshA <;> cases freshB <;> decide

#print axioms region_spec
#print axioms bind_iff
#print axioms cleanup_iff
#print axioms skip_safe
#print axioms cleanup_result
#print axioms submit_safe
#print axioms skip_not_eligible
#print axioms terminal_safe
#print axioms occupancy_bound
#print axioms prefix_update
#print axioms slot_frame
#print axioms retire_frame
#print axioms receipt_safe
#print axioms shared_safe

end Emaki.VideoSource.Region
