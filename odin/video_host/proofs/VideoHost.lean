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

theorem recording_excludes_submission (f : Fact) :
    advance .recording f ≠ .submitted ∧ advance .recording f ≠ .succeeded ∧
    advance .recording f ≠ .failed := by
  cases f <;> decide

-- A quarantine is permanent for this key. Even a claimed drain is refused.
def admitDrain (pinned retired : Bool) : Bool := !pinned && retired

theorem drain_contract (pinned retired : Bool) :
    admitDrain pinned retired = true ↔ pinned = false ∧ retired = true := by
  cases pinned <;> cases retired <;> decide

-- Allow a different live key and eligibility flags at every observation.
abbrev Observation := Key × Fact × Key × Bool × Bool × Bool

def publications (a : Key) (p : Phase) : List Observation → Nat
  | [] => 0
  | (b, f, live, t, ok, opn) :: xs =>
    (if publish a b live p f t ok opn then 1 else 0) +
      publications a (step a b p f) xs

theorem publish_once (a : Key) (xs : List Observation) (p : Phase) :
    publications a p xs ≤ 1 := by
  let events := fun (ys : List Observation) => ys.map (fun x => (x.1, x.2.1))
  have bound : publications a p xs ≤ count a p (events xs) := by
    induction xs generalizing p with
    | nil => simp [events, publications, count]
    | cons x xs ih =>
      obtain ⟨b, f, live, t, ok, opn⟩ := x
      simp only [publications, events, List.map_cons, count]
      apply Nat.add_le_add _ (ih _)
      cases h : releases a b p f <;> simp [publish, h] <;> split <;> decide
  exact Nat.le_trans bound (Nat.le_trans (once a (events xs) p) (by split <;> decide))

end VideoHost
