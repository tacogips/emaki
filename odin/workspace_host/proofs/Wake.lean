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

end Workspace.Wake
