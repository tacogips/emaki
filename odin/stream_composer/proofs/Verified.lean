/- Decision and submission state contracts. Native binding and allocator behavior require runtime tests. -/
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

/- A logical transaction model. The actual editor and stream implementation
   must establish that its staging and rollback refine these transitions. -/
structure Entry where
  id : Nat
  text : String
  deriving DecidableEq, Repr

structure SubmissionState where
  history : List Entry
  draft : String
  next : Nat
  events : List Entry
  deriving DecidableEq, Repr

def submitTransaction (s : SubmissionState) (commit : Bool) : SubmissionState :=
  if commit then
    let e := Entry.mk s.next s.draft
    ⟨s.history ++ [e], "", s.next + 1, s.events ++ [e]⟩
  else s

theorem submission_failure_preserves (s : SubmissionState) :
    submitTransaction s false = s := by
  rfl

theorem submission_success_publishes (s : SubmissionState) :
    let result := submitTransaction s true
    result.history = s.history ++ [⟨s.next, s.draft⟩] ∧
    result.events = s.events ++ [⟨s.next, s.draft⟩] ∧
    result.draft = "" ∧ result.next = s.next + 1 := by
  simp [submitTransaction]

theorem submission_success_increments_count (s : SubmissionState) :
    (submitTransaction s true).history.length = s.history.length + 1 := by
  simp [submitTransaction]

/-- The observer is invoked only after the committed state is installed. Its
    snapshot excludes the event queue, which is updated by notification itself. -/
structure ObserverSnapshot where
  history : List Entry
  draft : String
  next : Nat
  deriving DecidableEq, Repr

def observe (s : SubmissionState) : ObserverSnapshot :=
  ⟨s.history, s.draft, s.next⟩

def submitAndObserve (s : SubmissionState) : SubmissionState × ObserverSnapshot :=
  let committed := submitTransaction s true
  (committed, observe committed)

theorem reset_before_notify (s : SubmissionState) :
    let result := submitAndObserve s
    result.2.history = s.history ++ [⟨s.next, s.draft⟩] ∧
    result.2.draft = "" ∧ result.2.next = s.next + 1 ∧
    result.1.events = s.events ++ [⟨s.next, s.draft⟩] := by
  simp [submitAndObserve, observe, submitTransaction]

/-- Freshness follows when every existing identifier is below the next one. -/
theorem submission_fresh_id (s : SubmissionState)
    (h : ∀ e ∈ s.history, e.id < s.next) :
    ∀ e ∈ s.history, e.id ≠ (Entry.mk s.next s.draft).id := by
  intro e mem
  exact Nat.ne_of_lt (h e mem)

theorem submission_preserves_id_bound (s : SubmissionState)
    (h : ∀ e ∈ s.history, e.id < s.next) :
    ∀ e ∈ (submitTransaction s true).history,
      e.id < (submitTransaction s true).next := by
  intro e mem
  change e ∈ s.history ++ [⟨s.next, s.draft⟩] at mem
  change e.id < s.next + 1
  simp only [List.mem_append, List.mem_singleton] at mem
  rcases mem with old | fresh
  · exact Nat.lt_trans (h e old) (Nat.lt_succ_self s.next)
  · subst e
    exact Nat.lt_succ_self s.next

/-- Consecutive successful submissions preserve uniqueness when the existing
    history is unique and every existing identifier precedes the next ID. -/
theorem submission_preserves_unique_ids (s : SubmissionState)
    (unique : (s.history.map Entry.id).Nodup)
    (bound : ∀ e ∈ s.history, e.id < s.next) :
    ((submitTransaction s true).history.map Entry.id).Nodup := by
  change (List.map Entry.id (s.history ++ [⟨s.next, s.draft⟩])).Nodup
  simp only [List.map_append, List.map_cons, List.map_nil]
  rw [List.nodup_append]
  refine ⟨unique, by simp, ?_⟩
  intro id member other singleton
  simp only [List.mem_map] at member
  simp only [List.mem_singleton] at singleton
  obtain ⟨entry, present, eq⟩ := member
  have lt := bound entry present
  omega

/-- An arbitrary number of successful transactions preserves the history ID
    invariants. This is an abstract model, not a refinement of stream code. -/
def submitMany (s : SubmissionState) : Nat → SubmissionState
  | 0 => s
  | n + 1 => submitTransaction (submitMany s n) true

theorem submit_many_identity_invariants (s : SubmissionState) (count : Nat)
    (unique : (s.history.map Entry.id).Nodup)
    (bound : ∀ e ∈ s.history, e.id < s.next) :
    ((submitMany s count).history.map Entry.id).Nodup ∧
    (∀ e ∈ (submitMany s count).history, e.id < (submitMany s count).next) := by
  induction count with
  | zero => exact ⟨unique, bound⟩
  | succ n ih =>
    exact ⟨submission_preserves_unique_ids _ ih.1 ih.2,
      submission_preserves_id_bound _ ih.2⟩

/-- An exhausted identifier space must leave every observable unchanged. The
    limit is exclusive, matching `issue`; callers must maintain `next ≤ limit`. -/
def submitChecked (s : SubmissionState) (limit : Nat) (commit : Bool) : SubmissionState :=
  if s.next < limit then submitTransaction s commit else s

theorem exhausted_submission_inert (s : SubmissionState) (limit : Nat)
    (commit : Bool) (exhausted : limit ≤ s.next) :
    submitChecked s limit commit = s := by
  simp [submitChecked, Nat.not_lt.mpr exhausted]

theorem checked_submission_preserves_limit (s : SubmissionState) (limit : Nat)
    (commit : Bool) (bounded : s.next ≤ limit) :
    (submitChecked s limit commit).next ≤ limit := by
  unfold submitChecked
  split
  · rename_i available
    cases commit <;> simp [submitTransaction] <;> omega
  · exact bounded

/- The stream's first commit can leave a residual internal draft when its
   second commit fails. The editor draft is separate and must not be cleared.
   This model states the recovery obligation; it does not verify stream code. -/
structure StagedSubmission where
  visible : SubmissionState
  internalDraft : String
  deriving DecidableEq, Repr

def stageStreamDraft (s : StagedSubmission) : StagedSubmission :=
  { s with internalDraft := s.visible.draft }

def recoverStreamDraft (s : StagedSubmission) : StagedSubmission :=
  { s with internalDraft := "" }

theorem failed_second_commit_recovers (s : StagedSubmission)
    (empty : s.internalDraft = "") :
    recoverStreamDraft (stageStreamDraft s) = s := by
  cases s with
  | mk visible internalDraft =>
    simp_all [recoverStreamDraft, stageStreamDraft]

theorem recovery_preserves_visible_state (s : StagedSubmission) :
    (recoverStreamDraft s).visible = s.visible := by
  rfl

end Emaki.StreamComposer
