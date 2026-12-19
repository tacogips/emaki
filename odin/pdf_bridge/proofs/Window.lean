import Std

namespace PdfWindow
inductive Phase where
  | idle | encoded | submitted
  deriving DecidableEq

def occupied (p : Phase) : Nat := if p = .idle then 0 else 1

-- A replacement can only become active when the old frame no longer
-- owns a pin. A completion before host reconciliation also proves submission.
theorem admit_drained (p : Phase) (made released : Nat)
    (balanced : made = released + occupied p) (free : p = .idle) :
    made = released := by
  simp [occupied, free] at balanced
  exact balanced

theorem retire_once (p : Phase) (made released : Nat)
    (balanced : made = released + occupied p) (live : p ≠ .idle) :
    made = released + 1 ∧ made ≠ released + 2 := by
  simp [occupied, live] at balanced
  omega

def current (encoded active requested : Nat) (sameKeys : Bool) : Prop :=
  encoded = active ∧ active = requested ∧ sameKeys = true

theorem pending_preserves_damage (encoded active requested : Nat) (sameKeys : Bool)
    (pending : active < requested) : ¬ current encoded active requested sameKeys := by
  intro h
  exact Nat.ne_of_lt pending h.2.1

theorem new_request_invalidates (encoded active requested : Nat) (sameKeys : Bool)
    (before : current encoded active requested sameKeys) :
    ¬ current encoded active (requested + 1) sameKeys := by
  unfold current at *
  omega
end PdfWindow
