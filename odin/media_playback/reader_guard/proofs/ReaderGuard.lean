namespace ReaderGuard

inductive Phase where
  | ready | reading | closing | dead
  deriving DecidableEq, Repr

inductive Op where
  | enter | leave | emit | close | destroy
  deriving DecidableEq, Repr

inductive Effect where
  | reject | read | accept | discard | publish | drain | release | cancelRelease
  deriving DecidableEq, Repr

-- One owner. stopped is sampled anew at each decision.
def decide (p : Phase) (op : Op) (owner stopped drained running : Bool) :
    Phase × Effect :=
  if owner then
    match p, op with
    | .ready, .enter => if stopped then (p, .discard) else (.reading, .read)
    | .reading, .leave => (.ready, if stopped then .discard else .accept)
    | .ready, .emit => (p, if stopped then .discard else .publish)
    | .ready, .close => (.closing, .drain)
    | .closing, .destroy =>
      if drained then (.dead, if running then .cancelRelease else .release)
      else (p, .reject)
    | _, _ => (p, .reject)
  else (p, .reject)

theorem foreign_denied (p op s d r) :
    decide p op false s d r = (p, .reject) := by simp [decide]

theorem admission (p op a s d r) :
    (decide p op a s d r).2 = .read ↔
      p = .ready ∧ op = .enter ∧ a = true ∧ s = false := by
  cases p <;> cases op <;> cases a <;> cases s <;> simp [decide] <;>
    cases d <;> cases r <;> simp

theorem exclusion (op a s d r) :
    decide .reading op a s d r =
      if a = true ∧ op = .leave then (.ready, if s then .discard else .accept)
      else (.reading, .reject) := by
  cases op <;> cases a <;> simp [decide]

theorem no_stale_emit (p a d r) :
    (decide p .emit a true d r).2 ≠ .publish := by
  cases p <;> cases a <;> simp [decide]

theorem close_once (p op a s d r) :
    (decide p op a s d r).2 = .drain ↔
      p = .ready ∧ op = .close ∧ a = true := by
  cases p <;> cases op <;> cases a <;> simp [decide] <;>
    cases d <;> cases r <;> cases s <;> simp

theorem destruction (p op a s d r) :
    (decide p op a s d r).1 = .dead ↔
      p = .dead ∨ (p = .closing ∧ op = .destroy ∧ a = true ∧ d = true) := by
  cases p <;> cases op <;> cases a <;> simp [decide] <;>
    cases d <;> cases s <;> simp

theorem final_effect (d r s) :
    decide .closing .destroy true s d r =
      if d then (.dead, if r then .cancelRelease else .release)
      else (.closing, .reject) := by simp [decide]

theorem release_only (p op a s d r) :
    let e := (decide p op a s d r).2
    (e = .release ∨ e = .cancelRelease) ↔
      p = .closing ∧ op = .destroy ∧ a = true ∧ d = true := by
  cases p <;> cases op <;> cases a <;> simp [decide] <;>
    cases d <;> cases r <;> cases s <;> simp

theorem terminal (op a s d r) :
    decide .dead op a s d r = (.dead, .reject) := by
  cases op <;> cases a <;> simp [decide]

theorem closing_waits (op a s r) :
    decide .closing op a s false r = (.closing, .reject) := by
  cases op <;> cases a <;> simp [decide]

theorem cancelled_return (d r) :
    decide .reading .leave true true d r = (.ready, .discard) := rfl

structure Input where
  op : Op
  owner : Bool
  stopped : Bool
  drained : Bool
  running : Bool

def advance (p : Phase) (i : Input) :=
  decide p i.op i.owner i.stopped i.drained i.running

def releases : Phase → List Input → Nat
  | _, [] => 0
  | p, i :: rest =>
    let out := advance p i
    (if out.2 = .release ∨ out.2 = .cancelRelease then 1 else 0) +
      releases out.1 rest

theorem no_reuse (xs) : releases .dead xs = 0 := by
  induction xs with
  | nil => rfl
  | cons i xs ih => simp [releases, advance, terminal, ih]

theorem at_most_once (p xs) : releases p xs ≤ 1 := by
  induction xs generalizing p with
  | nil => simp [releases]
  | cons i xs ih =>
    simp only [releases]
    by_cases h : (advance p i).2 = .release ∨ (advance p i).2 = .cancelRelease
    · have hd := (release_only p i.op i.owner i.stopped i.drained i.running).mp h
      have dead : (advance p i).1 = .dead :=
        (destruction p i.op i.owner i.stopped i.drained i.running).mpr (Or.inr hd)
      rw [ite_eq_left h, dead, no_reuse]
      exact Nat.le_refl 1
    · rw [ite_eq_right h, Nat.zero_add]
      exact ih (advance p i).1

-- The interrupt owns a distinct reference. Only the winning release drops it.
inductive Handle where
  | live | signalled | released
  deriving DecidableEq, Repr

def callback (h : Handle) (dropRef : Bool) : Handle × Bool :=
  match h with
  | .released => (.released, false)
  | _ => if dropRef then (.released, true) else (.signalled, false)

theorem handle_drop (h b) :
    (callback h b).2 = true ↔ h ≠ .released ∧ b = true := by
  cases h <;> cases b <;> simp [callback]

theorem handle_once (h b) :
    (callback (callback h true).1 b) = (.released, false) := by
  cases h <;> rfl

theorem signal_idempotent (h) :
    callback (callback h false).1 false = callback h false := by
  cases h <;> rfl

end ReaderGuard
