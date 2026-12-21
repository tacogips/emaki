import Std

namespace ReadingSession

-- One ticket per encoded attempt. Even abandoned attempts consume an incarnation.
structure Ticket where
  epoch : Nat
  generation : Nat
  inc : Nat
  seq : Nat
  deriving DecidableEq, Repr

structure State where
  cursor : Nat := 0
  credits : Nat := 0
  epoch : Nat := 0
  lastSeq : Nat := 0
  closed : Bool := false
  failed : Bool := false
  deriving Repr

-- Owner sample after draining. The two tickets come from distinct observations,
-- the most recent encode and the successful retirement of an actual slot.
structure Sample where
  latest : Ticket
  retired : Ticket
  liveGen : Nat
  submitted : Nat
  finished : Nat
  completed : Nat
  errors : Nat
  stable : Bool
  drained : Bool
  clean : Bool
  inert : Bool -- unattended eligibility; never actual native focus
  fatal : Bool
  deriving Repr

def eligible (s : State) (x : Sample) : Bool :=
  x.stable && x.drained && x.clean && x.inert &&
  x.latest == x.retired && x.retired.epoch == s.epoch &&
  x.retired.generation == x.liveGen && x.retired.inc != 0 &&
  s.lastSeq < x.retired.seq && x.retired.seq == x.submitted &&
  x.finished == x.submitted && x.completed == x.submitted && x.errors == 0

inductive Event where
  | invalidate
  | stop
  | observe (x : Sample) (handlerOK : Bool)

def spend (n : Nat) (s : State) (t : Ticket) (ok : Bool) : State :=
  let paid := {s with credits := s.credits + 1, lastSeq := t.seq}
  if s.cursor = n then {paid with closed := true}
  else if ok then {paid with cursor := s.cursor + 1, epoch := s.epoch + 1}
  else {paid with failed := true}

def step (n : Nat) (s : State) (e : Event) : State :=
  if s.failed then s
  else match e with
  | .stop => {s with failed := true}
  | .invalidate => if s.closed then s else {s with epoch := s.epoch + 1}
  | .observe x ok =>
    if x.fatal || x.errors != 0 then {s with failed := true}
    else if s.closed then s
    else if eligible s x then spend n s x.retired ok else s

-- A failed handler can have consumed its prerequisite without advancing.
def Inv (n : Nat) (s : State) : Prop :=
  s.cursor ≤ n ∧ s.cursor ≤ s.credits ∧ s.credits ≤ s.cursor + 1 ∧
  s.credits ≤ s.lastSeq ∧ s.cursor ≤ s.epoch ∧
  (s.closed = true → s.cursor = n ∧ s.credits = n + 1) ∧
  (s.failed = false → s.closed = false → s.credits = s.cursor)

theorem fresh {s : State} {x : Sample} (h : eligible s x = true) :
    x.latest = x.retired ∧ x.retired.epoch = s.epoch ∧
    x.retired.generation = x.liveGen ∧ s.lastSeq < x.retired.seq ∧
    x.retired.seq = x.submitted ∧ x.finished = x.submitted ∧
    x.completed = x.submitted ∧ x.errors = 0 := by
  simp [eligible] at h
  grind

theorem preserves (n : Nat) (s : State) (e : Event) (h : Inv n s) :
    Inv n (step n s e) := by
  cases e with
  | stop | invalidate =>
    simp only [step, Inv] at *
    (repeat' split) <;> simp_all <;> grind
  | observe x ok =>
    have hf := @fresh s x
    simp only [step, spend, Inv] at *
    (repeat' split) <;> simp_all <;> grind

theorem trace_bound (n : Nat) (es : List Event) :
    Inv n (es.foldl (step n) {}) := by
  suffices ∀ s, Inv n s → Inv n (es.foldl (step n) s) from
    this {} (by simp [Inv])
  induction es with
  | nil => exact fun _ h => h
  | cons e es ih => exact fun s h => ih _ (preserves n s e h)

theorem stale (n : Nat) (s : State) (x : Sample) (ok : Bool)
    (bad : x.latest ≠ x.retired ∨ x.retired.epoch ≠ s.epoch ∨
      x.retired.generation ≠ x.liveGen ∨ x.retired.seq ≤ s.lastSeq ∨
      x.retired.seq ≠ x.submitted ∨ x.finished ≠ x.submitted ∨
      x.completed ≠ x.submitted) :
    let r := step n s (.observe x ok)
    r.credits = s.credits ∧ r.cursor = s.cursor ∧ r.closed = s.closed := by
  have no : eligible s x ≠ true := by
    intro h
    have := fresh h
    grind
  simp [step, no]
  (repeat' split) <;> simp

theorem progress (n : Nat) (s : State) (x : Sample)
    (live : s.failed = false) (openGate : s.closed = false)
    (good : x.fatal = false) (ready : eligible s x = true) :
    let r := step n s (.observe x true)
    r.credits = s.credits + 1 ∧ r.lastSeq = x.retired.seq ∧
    r.cursor = (if s.cursor = n then n else s.cursor + 1) ∧
    r.closed = decide (s.cursor = n) ∧ eligible r x = false := by
  have zero := (fresh ready).2.2.2.2.2.2.2
  simp [step, live, openGate, good, zero, ready, spend]
  split <;> simp_all [eligible]

theorem failure_sticks (n : Nat) (s : State) (es : List Event) :
    es.foldl (step n) (step n s .stop) = {s with failed := true} := by
  have hs : step n s .stop = {s with failed := true} := by
    cases s <;> simp [step] <;> split <;> simp_all
  rw [hs]
  induction es with
  | nil => rfl
  | cons e es ih => simpa [step] using ih

theorem close_requires_final (n : Nat) (s : State) (e : Event)
    (before : s.closed = false) (after : (step n s e).closed = true) :
    s.cursor = n ∧ ∃ x ok, e = .observe x ok ∧ eligible s x = true ∧
      x.fatal = false ∧ (step n s e).lastSeq = x.retired.seq := by
  cases e with
  | stop | invalidate => simp [step, before] at after <;> grind
  | observe x ok =>
    simp only [step, spend] at after
    (repeat' split at after) <;> simp_all [step, spend] <;> grind

theorem rejected_handler (n : Nat) (s : State) (x : Sample)
    (live : s.failed = false) (running : s.closed = false)
    (more : s.cursor < n) (good : x.fatal = false) (ready : eligible s x = true) :
    let r := step n s (.observe x false)
    r.failed = true ∧ r.closed = false ∧ r.cursor = s.cursor ∧
    r.credits = s.credits + 1 := by
  have zero := (fresh ready).2.2.2.2.2.2.2
  simp [step, live, running, good, zero, ready, spend, Nat.ne_of_lt more]

-- No intervening resize, failed sample or later progress can roll the
-- sequence fence back and make a once-consumed completion spendable again.
theorem fence_monotone (n : Nat) (s : State) (es : List Event) :
    s.lastSeq ≤ (es.foldl (step n) s).lastSeq := by
  induction es generalizing s with
  | nil => exact Nat.le_refl _
  | cons e es ih =>
    apply Nat.le_trans _ (ih (step n s e))
    cases e with
    | stop | invalidate => simp only [step] <;> (repeat' split) <;> simp
    | observe x ok =>
      have hf := @fresh s x
      simp only [step, spend]
      (repeat' split) <;> simp <;> grind

theorem no_replay (n : Nat) (s : State) (es : List Event) (x : Sample)
    (old : x.retired.seq ≤ s.lastSeq) :
    eligible (es.foldl (step n) s) x = false := by
  have bound := Nat.le_trans old (fence_monotone n s es)
  simp [eligible, Nat.not_lt.mpr bound]

-- Unattended eligibility, separate from native observation. Mirrors
-- `session_inert_decide`: a safety violation wins over missing observations
-- and a missing observation can never establish eligibility.
structure Obs where
  observed : Bool
  processInert : Bool
  serviceActive : Bool
  depthZero : Bool
  visible : Bool
  key : Bool
  main : Bool
  effectiveFocus : Bool
  hostActive : Bool
  panelFocused : Bool

inductive Verdict where
  | unobserved | eligible | violated
  deriving DecidableEq, Repr

def violation (o : Obs) : Bool :=
  o.visible || o.key || o.main || o.effectiveFocus || o.hostActive ||
  o.panelFocused || (o.observed && !o.processInert)

def decide' (o : Obs) : Verdict :=
  if violation o then .violated
  else if !o.observed || !o.serviceActive || !o.depthZero then .unobserved
  else .eligible

theorem inert_success (o : Obs) (h : decide' o = .eligible) :
    o.observed = true ∧ o.processInert = true ∧ o.serviceActive = true ∧
    o.depthZero = true ∧ o.visible = false ∧ o.key = false ∧ o.main = false ∧
    o.effectiveFocus = false ∧ o.hostActive = false ∧ o.panelFocused = false := by
  unfold decide' violation at h
  obtain ⟨a, b, c, d, e, f, g, k, l, m⟩ := o
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;>
    cases g <;> cases k <;> cases l <;> cases m <;> simp_all

theorem each_violation_denies (o : Obs)
    (h : o.visible = true ∨ o.key = true ∨ o.main = true ∨
      o.effectiveFocus = true ∨ o.hostActive = true ∨ o.panelFocused = true ∨
      (o.observed = true ∧ o.processInert = false)) :
    decide' o = .violated := by
  unfold decide' violation
  obtain ⟨a, b, c, d, e, f, g, k, l, m⟩ := o
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;>
    cases g <;> cases k <;> cases l <;> cases m <;> simp_all

theorem unobserved_never_eligible (o : Obs)
    (h : o.observed = false ∨ o.serviceActive = false ∨ o.depthZero = false) :
    decide' o ≠ .eligible := by
  unfold decide' violation
  obtain ⟨a, b, c, d, e, f, g, k, l, m⟩ := o
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;>
    cases g <;> cases k <;> cases l <;> cases m <;> simp_all

-- Focus alone never grants progress: the sample's `inert` flag is the sole gate.
theorem no_progress_without_inert (n : Nat) (s : State) (x : Sample) (ok : Bool)
    (hx : x.inert = false) (good : x.fatal = false) (noerr : x.errors = 0) :
    (step n s (.observe x ok)).credits = s.credits := by
  have no : eligible s x = false := by simp [eligible, hx]
  simp [step, no, good, noerr]

end ReadingSession
