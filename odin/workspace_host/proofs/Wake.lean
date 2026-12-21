namespace Workspace.Wake

-- A one-shot delivery may be deferred across a busy strip call. Its
-- deadline, controller lifetime and serial must all survive unchanged.
structure Ticket where
  deadline : Nat
  lifetime : Nat
  serial : Nat
  deriving DecidableEq

def resolve (saved current : Ticket) (live due busy : Bool) : Bool × Bool :=
  if live && due && decide (saved = current) then (busy, !busy)
  else (false, false)

theorem exclusive (s c : Ticket) (live due busy : Bool) :
    ((resolve s c live due busy).1 && (resolve s c live due busy).2) = false := by
  cases busy <;> simp [resolve] <;> split <;> simp

theorem stopped (s c : Ticket) (due busy : Bool) :
    resolve s c false due busy = (false, false) := by simp [resolve]

theorem stale (s c : Ticket) (live due busy : Bool) (h : s ≠ c) :
    resolve s c live due busy = (false, false) := by simp [resolve, h]

theorem busy_then_ready (s : Ticket) :
    let deferred := resolve s s true true true
    deferred = (true, false) ∧ resolve s s true deferred.1 false = (false, true) := by
  simp [resolve]

theorem once (s : Ticket) (busy : Bool) :
    let spent := resolve s s true true false
    resolve s s true spent.1 busy = (false, false) := by simp [resolve]

-- An unattended scheduler has no timer. It polls its clock against the armed
-- deadline and then resolves exactly like a timer fire. Before the deadline
-- it is a plain poll that cannot start work.
def reached (deadline now : Nat) : Bool := decide (deadline ≤ now)

def sweep (s c : Ticket) (live busy : Bool) (now : Nat) : Bool × Bool :=
  resolve s c live (reached s.deadline now) busy

theorem sweep_early (s : Ticket) (busy : Bool) (now : Nat) (h : now < s.deadline) :
    sweep s s true busy now = (false, false) := by
  have : ¬ s.deadline ≤ now := Nat.not_le.mpr h
  simp [sweep, reached, resolve, this]

theorem sweep_reached (s : Ticket) (now : Nat) (h : s.deadline ≤ now) :
    sweep s s true false now = (false, true) := by
  simp [sweep, reached, resolve, h]

theorem sweep_busy (s : Ticket) (now : Nat) (h : s.deadline ≤ now) :
    sweep s s true true now = (true, false) := by
  simp [sweep, reached, resolve, h]

theorem sweep_stale (s c : Ticket) (live busy : Bool) (now : Nat) (h : s ≠ c) :
    sweep s c live busy now = (false, false) := by
  simp [sweep, resolve, h]

theorem sweep_stopped (s c : Ticket) (busy : Bool) (now : Nat) :
    sweep s c false busy now = (false, false) := by
  simp [sweep, resolve]

-- A poll at or after the deadline coincides with a timer fire.
theorem sweep_is_fire (s : Ticket) (live busy : Bool) (now : Nat) (h : s.deadline ≤ now) :
    sweep s s live busy now = resolve s s live true busy := by
  simp [sweep, reached, h]

end Workspace.Wake
