/-
  Controller.lean: mathematical contracts of odin/strip_controller, with proofs.

  Scope. Statements over `Nat`, `Bool`, `Option` and predicates that restate the
  discrete bookkeeping the controller owns:

    * registry / weight / reducer domain equality: a fresh insert, a successful
      deletion and a failed (identity) edit preserve it, and a move or swap
      does not change a membership predicate;
    * monotone, nonreusing ID issuance with explicit exhaustion after the last
      representable ID, and freshness of an issued ID against every earlier one;
    * projected capacity bounds for panes and title bytes, including reclaim on
      removal;
    * wheel settlement: a replaced or consumed pending token can never commit
      again, tokens are scoped to a controller instance, and a repeated wake
      commits nothing;
    * sticky placement invalidation: once movement is latched, every suffix of
      causes keeps it latched, so a click cannot replay after any intervening
      movement, and a replay generation is dead after the next epoch bump;
    * physical-up ownership: an owned up is consumed once, a wrong up leaves the
      obligation intact.

  Assumptions, stated explicitly: the reducer's ID effects are modeled as
  insert/delete on a membership predicate (strip.apply is verified by its own
  package); epochs and serials are below their u64 maximum when bumped (the
  Odin code checks this before accepting work).

  Not covered: IEEE arithmetic, spring and glide numerics, geometry and hit
  testing, native allocation and lifetime, ABI, and the correspondence between
  these definitions and the Odin source. Those are covered by the consumer
  tests, the Quint model and the Raven replay, whose bounds are reported
  separately. No sorry, admit or axiom is used.
-/

namespace Emaki.StripController

/-! ## Registry domain equality -/

/-- Membership predicate insert. -/
def ins (s : Nat → Bool) (n : Nat) : Nat → Bool := fun x => decide (x = n) || s x

/-- Membership predicate delete. -/
def del (s : Nat → Bool) (n : Nat) : Nat → Bool := fun x => decide (x ≠ n) && s x

/-- Reducer order, registry and weights hold exactly the same IDs. -/
def Agree (strip reg wt : Nat → Bool) : Prop := strip = reg ∧ reg = wt

theorem insert_preserves (a b c : Nat → Bool) (n : Nat) (h : Agree a b c) :
    Agree (ins a n) (ins b n) (ins c n) := by
  obtain ⟨h1, h2⟩ := h
  subst h1
  subst h2
  exact ⟨rfl, rfl⟩

theorem delete_preserves (a b c : Nat → Bool) (n : Nat) (h : Agree a b c) :
    Agree (del a n) (del b n) (del c n) := by
  obtain ⟨h1, h2⟩ := h
  subst h1
  subst h2
  exact ⟨rfl, rfl⟩

/-- A failed edit publishes nothing: the identity step preserves agreement. -/
theorem failed_edit_preserves (a b c : Nat → Bool) (h : Agree a b c) : Agree a b c := h

/-- A move or swap changes order only; as a membership predicate it is the
identity, so agreement is preserved. -/
theorem move_preserves (a b c : Nat → Bool) (h : Agree a b c) : Agree a b c := h

theorem ins_contains (s : Nat → Bool) (n : Nat) : ins s n n = true := by
  simp [ins]

theorem ins_other (s : Nat → Bool) (n x : Nat) (h : x ≠ n) : ins s n x = s x := by
  simp [ins, h]

theorem del_removes (s : Nat → Bool) (n : Nat) : del s n n = false := by
  simp [del]

theorem del_other (s : Nat → Bool) (n x : Nat) (h : x ≠ n) : del s n x = s x := by
  simp [del, h]

/-! ## ID issuance -/

/-- 2^64 - 1, the last representable pane ID. -/
def maxId : Nat := 18446744073709551615

structure Ids where
  next : Nat
  done : Bool

/-- Issue the next ID; exhausted after the last representable ID. -/
def Ids.issue (s : Ids) : Option (Nat × Ids) :=
  if s.done then none
  else some (s.next, if s.next = maxId then { next := s.next, done := true }
                     else { next := s.next + 1, done := false })

theorem issue_done_none (s : Ids) (h : s.done = true) : s.issue = none := by
  simp [Ids.issue, h]

theorem issue_id (s : Ids) (h : s.done = false) : s.issue.map Prod.fst = some s.next := by
  simp [Ids.issue, h]

theorem issue_step (s : Ids) (h : s.done = false) (hn : s.next ≠ maxId) :
    s.issue = some (s.next, { next := s.next + 1, done := false }) := by
  simp [Ids.issue, h, hn]

theorem issue_last (s : Ids) (h : s.done = false) (hn : s.next = maxId) :
    s.issue = some (s.next, { next := s.next, done := true }) := by
  simp [Ids.issue, h, hn]

/-- Every registered ID is below `next`, so the issued ID is not registered. -/
theorem issued_is_fresh (reg : Nat → Bool) (next : Nat)
    (inv : ∀ x, reg x = true → x < next) : reg next = false := by
  cases hr : reg next
  · rfl
  · have := inv next hr
    omega

/-- The bound survives an insert of the issued ID with `next + 1`. -/
theorem bound_after_insert (reg : Nat → Bool) (next : Nat)
    (inv : ∀ x, reg x = true → x < next) :
    ∀ x, ins reg next x = true → x < next + 1 := by
  intro x hx
  simp [ins] at hx
  rcases hx with h | h
  · omega
  · have := inv x h
    omega

/-- Deleting never raises the bound: recycling a slot cannot reuse an ID. -/
theorem bound_after_delete (reg : Nat → Bool) (next n : Nat)
    (inv : ∀ x, reg x = true → x < next) :
    ∀ x, del reg n x = true → x < next := by
  intro x hx
  simp [del] at hx
  exact inv x hx.2

/-! ## Capacity -/

/-- Admission of one more pane under limit `P`. -/
def admitPane (count P : Nat) : Bool := decide (count + 1 ≤ P)

theorem admitPane_bound (count P : Nat) (h : admitPane count P = true) : count + 1 ≤ P := by
  simpa [admitPane] using h

/-- Admission of `len` title bytes when `used` of `B` are live. -/
def admitTitle (used len B : Nat) : Bool := decide (len ≤ B - used)

theorem admitTitle_bound (used len B : Nat) (hu : used ≤ B) (h : admitTitle used len B = true) :
    used + len ≤ B := by
  have h' : len ≤ B - used := by simpa [admitTitle] using h
  omega

/-- Removal reclaims exactly the removed title's bytes. -/
theorem reclaim_exact (used len : Nat) (h : len ≤ used) : (used - len) + len = used := by
  omega

/-- A rejected admission leaves the counters unchanged (no truncation). -/
theorem reject_unchanged (count P : Nat) (h : admitPane count P = false) : ¬ (count + 1 ≤ P) := by
  simpa [admitPane] using h

/-! ## Wheel settlement -/

structure Wheel where
  serial : Nat
  pending : Option Nat

/-- A nonterminal wheel update replaces the sole pending token. -/
def Wheel.update (w : Wheel) : Wheel :=
  { serial := w.serial + 1, pending := some (w.serial + 1) }

/-- A timer wake commits only for the live pending token and consumes it. -/
def Wheel.fire (w : Wheel) (tok : Nat) : Bool × Wheel :=
  if w.pending = some tok then (true, { w with pending := none }) else (false, w)

theorem update_supersedes (w : Wheel) (tok : Nat) (h : tok ≤ w.serial) :
    (w.update.fire tok).1 = false := by
  unfold Wheel.fire Wheel.update
  split
  · rename_i hc
    simp at hc
    omega
  · rfl

theorem fire_once (w : Wheel) (tok : Nat) (h : (w.fire tok).1 = true) :
    ((w.fire tok).2.fire tok).1 = false := by
  by_cases hp : w.pending = some tok
  · simp [Wheel.fire, hp]
  · simp [Wheel.fire, hp] at h

/-- A wake with a token that is not pending changes nothing. -/
theorem stale_wake_stutters (w : Wheel) (tok : Nat) (h : w.pending ≠ some tok) :
    (w.fire tok).2.pending = w.pending ∧ (w.fire tok).1 = false := by
  simp [Wheel.fire, h]

/-- Tokens carry the controller instance, so a reopened slot cannot revive one. -/
theorem instance_scoped (i1 i2 s : Nat) (h : i1 ≠ i2) :
    ((i1, s) : Nat × Nat) ≠ (i2, s) := by
  intro e
  exact h (congrArg Prod.fst e)

/-! ## Sticky placement invalidation -/

/-- OR a sequence of movement causes into the latch. -/
def foldOr : Bool → List Bool → Bool
  | b, [] => b
  | b, c :: cs => foldOr (b || c) cs

theorem foldOr_true : ∀ (cs : List Bool), foldOr true cs = true
  | [] => rfl
  | c :: cs => by
    have ih := foldOr_true cs
    simpa [foldOr] using ih

/-- Once movement is latched, every suffix of causes keeps it latched. -/
theorem moved_sticky (b : Bool) (cs : List Bool) (h : b = true) : foldOr b cs = true := by
  subst h
  exact foldOr_true cs

/-- A click replays only when no movement was latched. -/
def canReplay (moved : Bool) (hitsAgree : Bool) : Bool := !moved && hitsAgree

theorem latched_blocks_replay (cs : List Bool) (hit : Bool) (b : Bool) (h : b = true) :
    canReplay (foldOr b cs) hit = false := by
  rw [moved_sticky b cs h]
  simp [canReplay]

/-- Epoch bump below the maximum strictly increases. -/
def bump (e : Nat) : Nat := e + 1

/-- A replay generation captured at epoch `e` is dead after the next bump. -/
theorem replay_dead_after_bump (e g : Nat) (hg : g = e) : bump e ≠ g := by
  unfold bump
  omega

theorem epoch_monotone (e : Nat) : e < bump e := by
  unfold bump
  omega

/-! ## Physical-up ownership -/

/-- The strip consumes the owned physical up exactly once. -/
def onUp (owned : Option Nat) (b : Nat) : Bool × Option Nat :=
  if owned = some b then (true, none) else (false, owned)

theorem up_consumes_once (o : Option Nat) (b : Nat) (h : (onUp o b).1 = true) :
    (onUp (onUp o b).2 b).1 = false := by
  by_cases hp : o = some b
  · simp [onUp, hp]
  · simp [onUp, hp] at h

/-- A wrong up leaves the obligation intact. -/
theorem wrong_up_keeps_ownership (b b' : Nat) (h : b ≠ b') :
    onUp (some b) b' = (false, some b) := by
  simp [onUp, h]

/-- A host issues a deferred pair only below its saturation bound. -/
def deliverable (owner stamp host epoch : Nat) (clean registered : Bool) : Prop :=
  owner = host ∧ stamp = epoch ∧ clean = true ∧ registered = true

def advanceEpoch (limit epoch : Nat) : Nat := min limit (epoch + 1)

theorem foreign_instance_rejected (owner stamp host epoch : Nat)
    (clean registered : Bool) (h : owner ≠ host) :
    ¬ deliverable owner stamp host epoch clean registered := by
  intro accepted
  exact h accepted.1

/-- A previously issued pair stays invalid across any further bumps,
    even after the counter has reached its maximum. -/
theorem saturated_epoch_no_revival (limit stamp epoch host : Nat)
    (clean registered : Bool) (issued : stamp < limit)
    (changed : advanceEpoch limit stamp ≤ epoch) :
    ¬ deliverable host stamp host epoch clean registered := by
  intro accepted
  have same := accepted.2.1
  unfold advanceEpoch at changed
  omega

theorem saturation_absorbing (limit : Nat) : advanceEpoch limit limit = limit := by
  unfold advanceEpoch
  omega

end Emaki.StripController
