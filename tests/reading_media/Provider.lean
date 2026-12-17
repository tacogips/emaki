import tests.reading_session.Session

namespace ReadingMedia
open ReadingSession

-- Instrument an owner trace with synchronous callback results. A rejected
-- encode reaches the stop gate before any subsequent owner decision.
inductive Input where
  | owner (e : Event)
  | draw (accepted : Bool)

def erase : Input → List Event
  | .owner e => [e]
  | .draw true => []
  | .draw false => [.stop]

def advance (n : Nat) (s : State) : Input → State
  | .owner e => step n s e
  | .draw true => s
  | .draw false => step n s .stop

theorem projection (n : Nat) (s : State) (xs : List Input) :
    xs.foldl (advance n) s = (xs.flatMap erase).foldl (step n) s := by
  induction xs generalizing s with
  | nil => rfl
  | cons x xs ih =>
    rw [List.foldl_cons, ih, List.flatMap_cons, List.foldl_append]
    cases x with
    | owner => rfl
    | draw b => cases b <;> rfl

theorem accounting (n : Nat) (xs : List Input) :
    Inv n (xs.foldl (advance n) {}) := by
  rw [projection]
  exact trace_bound n _

-- Even a suffix containing successful draws and otherwise eligible
-- retirements cannot spend a credit or turn a failed draw into success.
theorem rejection_freezes (n : Nat) (s : State) (xs : List Input) :
    (Input.draw false :: xs).foldl (advance n) s = {s with failed := true} := by
  rw [List.foldl_cons, projection]
  exact failure_sticks n s _

-- Every new credit must come from a real owner observation. Compare it
-- with the fence at the beginning of any intervening mixed trace.
theorem credit_source (n : Nat) (s : State) (xs : List Input) (i : Input)
    (paid : (advance n (xs.foldl (advance n) s) i).credits >
      (xs.foldl (advance n) s).credits) :
    ∃ x ok, i = .owner (.observe x ok) ∧ x.fatal = false ∧
      eligible (xs.foldl (advance n) s) x = true ∧
      x.latest = x.retired ∧ x.retired.generation = x.liveGen ∧
      s.lastSeq < x.retired.seq ∧ x.retired.seq = x.submitted ∧
      x.finished = x.submitted ∧ x.completed = x.submitted ∧ x.errors = 0 := by
  have fence : s.lastSeq ≤ (xs.foldl (advance n) s).lastSeq := by
    rw [projection]
    exact fence_monotone n s _
  generalize xs.foldl (advance n) s = t at *
  cases i with
  | draw b => cases b <;> simp [advance, step] at paid <;> grind
  | owner e =>
    cases e with
    | stop | invalidate => simp [advance, step] at paid <;> grind
    | observe x ok =>
      have gates : x.fatal = false ∧ eligible t x = true := by
        simp only [advance, step] at paid
        (repeat' split at paid) <;> grind
      have := fresh gates.2
      exact ⟨x, ok, rfl, gates.1, gates.2, by grind⟩

-- The replacement key consumes the initial credit. No number of draws,
-- resizes or later owner events can make that sequence spendable again.
theorem after_key (n : Nat) (s : State) (x y : Sample) (xs : List Input)
    (live : s.failed = false) (running : s.closed = false)
    (more : s.cursor < n) (good : x.fatal = false) (ready : eligible s x = true)
    (old : y.retired.seq ≤ x.retired.seq) :
    let r := advance n s (.owner (.observe x true))
    r.cursor = s.cursor + 1 ∧ r.credits = s.credits + 1 ∧
      eligible (xs.foldl (advance n) r) y = false := by
  obtain ⟨paid, seq, moved, _⟩ := progress n s x live running good ready
  simp only [advance, projection]
  exact ⟨by simpa [Nat.ne_of_lt more] using moved, paid,
    no_replay n _ _ y (by rw [seq]; exact old)⟩

end ReadingMedia
