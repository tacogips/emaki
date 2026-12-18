import Std.Tactic

namespace VideoHost

-- Components are lossless encodings of value tuples, never hashes.
structure Key where
  lifetime : Nat
  surface : Nat
  frame : Nat
  batch : Nat
  layout : Nat
  damage : Nat
  placements : Nat
  deriving DecidableEq

inductive Phase where
  | recording | uncertain | submitted | discarded | succeeded | failed | gone
  deriving DecidableEq

inductive Fact where
  | authorize | abandon | submit | success | error | drained
  deriving DecidableEq

-- drained certifies that the composer has retired every obligation.
def advance (p : Phase) (f : Fact) : Phase :=
  match p, f with
  | .recording, .authorize => .uncertain
  | .recording, .abandon | .uncertain, .abandon => .discarded
  | .uncertain, .submit => .submitted
  | .uncertain, .success | .submitted, .success => .succeeded
  | .uncertain, .error | .submitted, .error => .failed
  | .discarded, .drained | .succeeded, .drained | .failed, .drained => .gone
  | q, _ => q

def step (owner supplied : Key) (p : Phase) (f : Fact) : Phase :=
  if owner = supplied then advance p f else p

def releases (owner supplied : Key) (p : Phase) (f : Fact) : Bool :=
  decide (p ≠ .gone ∧ step owner supplied p f = .gone)

def publish (owner supplied live : Key) (p : Phase) (f : Fact)
    (token passOK openNow : Bool) : Bool :=
  releases owner supplied p f && decide (p = .succeeded) &&
    decide (owner = live) && token && passOK && openNow

theorem stale_ignored (a b : Key) (p : Phase) (f : Fact) (h : a ≠ b) :
    step a b p f = p ∧ releases a b p f = false := by
  by_cases hg : p = .gone <;> simp [releases, step, h, hg]

theorem release_contract (a b : Key) (p : Phase) (f : Fact) :
    releases a b p f = true ↔ a = b ∧ f = .drained ∧
      (p = .discarded ∨ p = .succeeded ∨ p = .failed) := by
  by_cases h : a = b
  · subst b
    cases p <;> cases f <;> simp [releases, step, advance]
  · simp [h, (stale_ignored a b p f h).2]

theorem publication_contract (a b live : Key) (p : Phase) (f : Fact)
    (token ok active : Bool) :
    publish a b live p f token ok active = true ↔
      a = b ∧ a = live ∧ p = .succeeded ∧ f = .drained ∧
      token = true ∧ ok = true ∧ active = true := by
  simp only [publish, Bool.and_eq_true, release_contract, decide_eq_true_eq]
  constructor
  · rintro ⟨⟨⟨⟨⟨⟨hab, hf, _⟩, hp⟩, hl⟩, ht⟩, ho⟩, ha⟩
    exact ⟨hab, hl, hp, hf, ht, ho, ha⟩
  · rintro ⟨hab, hl, hp, hf, ht, ho, ha⟩
    exact ⟨⟨⟨⟨⟨⟨hab, hf, Or.inr (Or.inl hp)⟩, hp⟩, hl⟩, ht⟩, ho⟩, ha⟩

theorem no_publication (a b live : Key) (p : Phase) (f : Fact)
    (t ok active : Bool)
    (bad : a ≠ b ∨ a ≠ live ∨ p ≠ .succeeded ∨ t = false ∨ ok = false ∨ active = false) :
    publish a b live p f t ok active ≠ true := by
  intro h
  obtain ⟨rfl, rfl, rfl, _, rfl, rfl, rfl⟩ := (publication_contract a b live p f t ok active).mp h
  simp at bad

-- A submitted path cannot cross onto the discard path, even after failure.
def committed (p : Phase) : Bool :=
  match p with
  | .submitted | .succeeded | .failed | .gone => true
  | _ => false

theorem exclusive (p : Phase) (f : Fact) :
    (committed p = true → committed (advance p f) = true) ∧
    (p = .discarded → advance p f = .discarded ∨ advance p f = .gone) ∧
    (advance p f = .succeeded → p = .succeeded ∨
      ((p = .uncertain ∨ p = .submitted) ∧ f = .success)) := by
  cases p <;> cases f <;> decide

def count (a : Key) (p : Phase) : List (Key × Fact) → Nat
  | [] => 0
  | (b, f) :: xs =>
    (if releases a b p f then 1 else 0) + count a (step a b p f) xs

theorem once (a : Key) (xs : List (Key × Fact)) (p : Phase) :
    count a p xs ≤ if p = .gone then 0 else 1 := by
  induction xs generalizing p with
  | nil => simp [count]
  | cons x xs ih =>
    obtain ⟨b, f⟩ := x
    have bound := ih (step a b p f)
    by_cases hg : p = .gone
    · subst p
      have fixed : step a b .gone f = .gone := by cases f <;> simp [step, advance]
      simpa [count, releases, fixed] using bound
    · by_cases hn : step a b p f = .gone
      · simp [hn] at bound
        simp [count, releases, hg, hn, bound]
      · simpa [count, releases, hg, hn] using bound

end VideoHost
