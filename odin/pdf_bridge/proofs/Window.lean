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

-- A candidate is still private until both its committed document and
-- ordered media keys agree with the source observed at publication.
def publishable (ticketRev committedRev encoded active requested : Nat)
    (sameKeys : Bool) : Prop :=
  ticketRev = committedRev ∧ current encoded active requested sameKeys

theorem publication_rejects_change (ticketRev committedRev encoded active requested : Nat)
    (sameKeys : Bool)
    (changed : ticketRev ≠ committedRev ∨ encoded ≠ active ∨ active ≠ requested ∨ sameKeys = false) :
    ¬ publishable ticketRev committedRev encoded active requested sameKeys := by
  rintro ⟨r, e, a, k⟩
  simp [r, e, a, k] at changed

theorem unchanged_publishable (rev epoch : Nat) :
    publishable rev rev epoch epoch epoch true := by
  exact ⟨rfl, rfl, rfl, rfl⟩

inductive Attempt where
  | stale | abandon | confirm | tick
  deriving DecidableEq

def retry (used : Bool) : Attempt → Option Bool
  | .stale => if used then none else some true
  | .confirm => some false
  | .abandon | .tick => some used

theorem first_stale : retry false .stale = some true := rfl

theorem no_spin (events : List Attempt) (absent : Attempt.confirm ∉ events) :
    (events.foldl (fun s e => s.bind (fun u => retry u e)) (some true)).bind
      (fun u => retry u .stale) = none := by
  induction events with
  | nil => rfl
  | cons e es ih =>
    simp only [List.mem_cons, not_or] at absent
    cases e with
    | confirm => exact False.elim (absent.1 rfl)
    | tick | abandon => exact ih absent.2
    | stale =>
      have stopped : ∀ xs : List Attempt, xs.foldl (fun s e =>
          s.bind (fun u => retry u e)) (none : Option Bool) = none := by
        intro xs
        induction xs with
        | nil => rfl
        | cons _ _ h => exact h
      change (es.foldl _ (none : Option Bool)).bind _ = none
      rw [stopped]
      rfl

theorem confirmed_resets (used : Bool) :
    (retry used .confirm).bind (fun u => retry u .stale) = some true := rfl
end PdfWindow

namespace PdfWindow

-- Classification after a successful top-level prepare. A valid page and
-- a content placeholder both permit rendering. State errors reject it.
inductive Severity where
  | render | reject | gpu
  deriving DecidableEq

def combine (prior next : Severity) : Severity :=
  match prior, next with
  | .gpu, _ | _, .gpu => .gpu
  | .reject, _ | _, .reject => .reject
  | _, _ => .render

theorem gpu_absorbs (xs : List Severity) : xs.foldl combine .gpu = .gpu := by
  induction xs with
  | nil => rfl
  | cons _ _ ih => exact ih

theorem upload_failure_wins (before after : List Severity) :
    (before ++ .gpu :: after).foldl combine .render = .gpu := by
  rw [List.foldl_append, List.foldl_cons]
  cases before.foldl combine Severity.render <;> exact gpu_absorbs after

theorem render_iff (xs : List Severity) (start : Severity) :
    xs.foldl combine start = .render ↔ start = .render ∧ ∀ x ∈ xs, x = .render := by
  induction xs generalizing start with
  | nil => simp
  | cons x xs ih =>
    rw [List.foldl_cons, ih]
    cases start <;> cases x <;> simp [combine]
end PdfWindow
