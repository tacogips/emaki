-- Publication authority of the workspace video mount. The exports cover only
-- the fixed-width epoch and predicate decisions. Ownership of GPU commands,
-- the Odin ABI and AVFoundation are assumptions outside these theorems.

namespace WorkspaceVideo

/-- Zero is the permanent exhausted value. -/
@[export raven_video_advance]
def advance (epoch : UInt64) : UInt64 :=
  if epoch = 0 then 0 else if epoch = 0xFFFFFFFFFFFFFFFF then 0 else epoch + 1

@[export raven_video_publishable]
def publishable (ticket epoch : UInt64) (closed eligible : Bool) : Bool :=
  decide (epoch ≠ 0) && decide (ticket = epoch) && !closed && eligible

theorem advance_toNat (e : UInt64) (h0 : e ≠ 0) (hm : e ≠ 0xFFFFFFFFFFFFFFFF) :
    (advance e).toNat = e.toNat + 1 := by
  have step : advance e = e + 1 := by
    simp [advance, h0, hm]
  have bound : e.toNat < 2 ^ 64 := e.toNat_lt
  have top : e.toNat ≠ 2 ^ 64 - 1 := by
    intro h
    exact hm (UInt64.toNat_inj.mp h)
  have one : (1 : UInt64).toNat = 1 := rfl
  rw [step, UInt64.toNat_add, one]
  exact Nat.mod_eq_of_lt (by omega)

theorem advance_exhausted : advance 0 = 0 := by decide

theorem advance_maximum : advance 0xFFFFFFFFFFFFFFFF = 0 := by decide

/-- Every ticket issued before the current epoch is strictly below it, or the
    authority is exhausted. -/
def Retired (ticket epoch : UInt64) : Prop :=
  epoch = 0 ∨ ticket.toNat < epoch.toNat

theorem retired_advance (t e : UInt64) (h : Retired t e) : Retired t (advance e) := by
  cases h with
  | inl h =>
    subst h
    exact Or.inl advance_exhausted
  | inr h =>
    by_cases hm : e = 0xFFFFFFFFFFFFFFFF
    · subst hm
      exact Or.inl advance_maximum
    · have h0 : e ≠ 0 := by
        intro z
        subst z
        exact absurd h (Nat.not_lt_zero _)
      right
      rw [advance_toNat e h0 hm]
      omega

theorem invalidation_retires (t e : UInt64) (h0 : e ≠ 0) (issued : t.toNat ≤ e.toNat) :
    Retired t (advance e) := by
  by_cases hm : e = 0xFFFFFFFFFFFFFFFF
  · subst hm
    exact Or.inl advance_maximum
  · right
    rw [advance_toNat e h0 hm]
    omega

def invalidations : Nat → UInt64 → UInt64
  | 0, e => e
  | n + 1, e => invalidations n (advance e)

theorem retired_forever (n : Nat) : ∀ t e : UInt64, Retired t e → Retired t (invalidations n e) := by
  induction n with
  | zero =>
    intro t e h
    exact h
  | succ n ih =>
    intro t e h
    exact ih t (advance e) (retired_advance t e h)

theorem retired_denied (t e : UInt64) (closed eligible : Bool) (h : Retired t e) :
    publishable t e closed eligible = false := by
  cases h with
  | inl h =>
    subst h
    simp [publishable]
  | inr h =>
    have different : t ≠ e := by
      intro q
      subst q
      omega
    simp [publishable, different]

/-- No earlier ticket passes after an invalidation, whatever slot or element
    identifier is reused, because neither is an input of the predicate. -/
theorem stale_ticket_never_publishes (n : Nat) (t e : UInt64) (closed eligible : Bool)
    (h0 : e ≠ 0) (issued : t.toNat ≤ e.toNat) :
    publishable t (invalidations n (advance e)) closed eligible = false :=
  retired_denied _ _ _ _ (retired_forever n t (advance e) (invalidation_retires t e h0 issued))

structure Authority where
  epoch : UInt64
  debt : Nat
  closed : Bool

def revoke (a : Authority) : Authority := { a with epoch := advance a.epoch }

def shut (a : Authority) : Authority := { revoke a with closed := true }

theorem revoke_keeps_debt (a : Authority) : (revoke a).debt = a.debt := rfl

theorem shut_keeps_debt (a : Authority) : (shut a).debt = a.debt ∧ (shut a).closed = true :=
  ⟨rfl, rfl⟩

theorem shut_denies (a : Authority) (ticket : UInt64) (eligible : Bool) :
    publishable ticket (shut a).epoch (shut a).closed eligible = false := by
  simp [publishable, shut]

#print axioms advance_toNat
#print axioms advance_exhausted
#print axioms advance_maximum
#print axioms retired_advance
#print axioms invalidation_retires
#print axioms retired_forever
#print axioms retired_denied
#print axioms stale_ticket_never_publishes
#print axioms revoke_keeps_debt
#print axioms shut_keeps_debt
#print axioms shut_denies

end WorkspaceVideo
