import Std

/-!
Safety of unattended synthetic delivery (odin/silent_policy). The model is the
decision-level contract of `admit`, `decide`/`deliverable` and `step`; the replay in
tests/silent_editor/replay compares the production procedures against the independent
Quint model, so this file proves the properties that must hold for any such model:
admission exclusions, the necessary conditions of a delivery, terminal suppression,
one delivery per turn and retry progress.
-/

namespace SilentPolicy

-- ---- admission -----------------------------------------------------------------

structure AdmissionInput where
  driver : Bool
  unattended : Bool
  activate : Bool
  excluded : Bool
  reading : Bool

inductive Admission where
  | plain
  | driven
  | rejectMixed
  | rejectUnattended
  | rejectActivation
  | rejectConfig
  | rejectReading
  deriving DecidableEq

def admit (i : AdmissionInput) : Admission :=
  if i.unattended && i.activate then .rejectMixed
  else if !i.driver then .plain
  else if i.activate then .rejectActivation
  else if !i.unattended then .rejectUnattended
  else if i.excluded then .rejectConfig
  else if i.reading then .rejectReading
  else .driven

/-- A driver is admitted exactly when every exclusion is absent. -/
theorem driven_iff (i : AdmissionInput) :
    admit i = .driven ↔
      (i.driver = true ∧ i.unattended = true ∧ i.activate = false ∧
        i.excluded = false ∧ i.reading = false) := by
  rcases i with ⟨d, u, a, e, r⟩
  cases d <;> cases u <;> cases a <;> cases e <;> cases r <;> simp [admit]

/-- Unattended together with activation is rejected, with or without a driver. -/
theorem mixed_rejected (i : AdmissionInput) (hu : i.unattended = true) (ha : i.activate = true) :
    admit i = .rejectMixed := by
  simp [admit, hu, ha]

/-- Without a driver and without the mixed conflict nothing changes. -/
theorem undriven_is_plain (i : AdmissionInput) (hd : i.driver = false)
    (hm : (i.unattended && i.activate) = false) : admit i = .plain := by
  simp [admit, hd, hm]

/-- A driver never runs with activation, a reading handler, an excluded configuration
or without the unattended mode. -/
theorem driven_excludes (i : AdmissionInput) (h : admit i = .driven) :
    i.activate = false ∧ i.reading = false ∧ i.excluded = false ∧ i.unattended = true := by
  obtain ⟨_, hu, ha, he, hr⟩ := (driven_iff i).1 h
  exact ⟨ha, hr, he, hu⟩

-- ---- lifecycle -------------------------------------------------------------------

structure Facts where
  driver : Bool
  right : Bool
  live : Bool
  service : Bool
  depthZero : Bool
  idle : Bool
  inert : Bool
  hidden : Bool
  unfocused : Bool
  gpuOk : Bool
  settled : Bool

/-- `stopped` is any phase other than live (stopping or quiesced). -/
structure Life where
  stopped : Bool
  failed : Bool
  inTurn : Bool
  inDriver : Bool
  served : Bool
  retry : Bool
  deliveries : Nat
  wakes : Nat

inductive Event where
  | turnBegin | deliver | driverReturn | turnEnd | stop | fail | quiesce
  | busyDraw | settle | gpuError

def terminal (l : Life) : Bool := l.stopped || l.failed

def deliverable (l : Life) (f : Facts) : Bool :=
  !terminal l && f.driver && !l.inDriver && !l.served && f.right && f.live && f.service &&
  f.depthZero && f.idle && f.inert && f.hidden && f.unfocused && f.gpuOk

def stopping (l : Life) : Life := { l with stopped := true, retry := false }

/-- Outcome codes: 0 none, 1 run the driver, 2 request a display, 3 refused. -/
def step (l : Life) (e : Event) (f : Facts) : Life × Nat :=
  match e with
  | .turnBegin =>
    if terminal l || !f.right || l.inTurn || !f.service then (l, 3)
    else ({ l with inTurn := true, served := false }, 0)
  | .deliver =>
    if l.inTurn && deliverable l f then
      ({ l with inDriver := true, served := true, deliveries := l.deliveries + 1 }, 1)
    else (l, 3)
  | .driverReturn => ({ l with inDriver := false }, 0)
  | .turnEnd => ({ l with inTurn := false, inDriver := false }, 0)
  | .stop => (stopping l, 0)
  | .fail => ({ stopping l with failed := true }, 0)
  | .quiesce => ({ l with stopped := true, retry := false }, 0)
  | .busyDraw => (if terminal l then l else { l with retry := true }, 0)
  | .settle =>
    if l.retry && !terminal l && f.settled then
      (if f.gpuOk then ({ l with retry := false, wakes := l.wakes + 1 }, 2)
       else ({ l with failed := true, stopped := true, retry := false }, 3))
    else (l, 0)
  | .gpuError => ({ stopping l with failed := true }, 0)

/-- Every sampled fact and a live, unfinished run are necessary for a delivery. -/
theorem deliverable_necessary (l : Life) (f : Facts) (h : deliverable l f = true) :
    terminal l = false ∧ f.driver = true ∧ l.inDriver = false ∧ l.served = false ∧
    f.right = true ∧ f.live = true ∧ f.service = true ∧ f.depthZero = true ∧
    f.idle = true ∧ f.inert = true ∧ f.hidden = true ∧ f.unfocused = true ∧
    f.gpuOk = true := by
  simpa [deliverable, and_assoc] using h

/-- Terminal suppression: stop, failure and quiescence outrank every other fact. -/
theorem terminal_blocks (l : Life) (f : Facts) (h : terminal l = true) :
    deliverable l f = false := by
  simp [deliverable, h]

theorem terminal_never_runs (l : Life) (f : Facts) (h : terminal l = true) :
    (step l .deliver f).2 ≠ 1 := by
  have hb := terminal_blocks l f h
  simp [step, hb]

/-- Terminal is permanent under every event. -/
theorem terminal_sticky (l : Life) (e : Event) (f : Facts) (h : terminal l = true) :
    terminal (step l e f).1 = true := by
  cases e <;> simp only [step] <;> (try split) <;> (try split) <;> simp_all [stopping, terminal]

/-- At most one delivery per turn: a served turn never runs the driver again. -/
theorem one_per_turn (l : Life) (f : Facts) (h : l.served = true) :
    (step l .deliver f).2 ≠ 1 := by
  have hb : deliverable l f = false := by simp [deliverable, h]
  simp [step, hb]

/-- No reentry: a callback on the stack blocks another delivery and another turn. -/
theorem no_reentry (l : Life) (f : Facts) (h : l.inDriver = true) :
    (step l .deliver f).2 ≠ 1 := by
  have hb : deliverable l f = false := by simp [deliverable, h]
  simp [step, hb]

theorem nested_turn_refused (l : Life) (f : Facts) (h : l.inTurn = true) :
    (step l .turnBegin f).2 = 3 := by
  simp [step, h]

/-- A delivery needs an open turn. -/
theorem delivery_needs_turn (l : Life) (f : Facts) (h : l.inTurn = false) :
    (step l .deliver f).2 ≠ 1 := by
  simp [step, h]

/-- Stop, failure, quiescence and a GPU error each end delivery and clear the retry. -/
theorem stop_clears_retry (l : Life) (f : Facts) :
    (step l .stop f).1.retry = false ∧ terminal (step l .stop f).1 = true := by
  simp [step, stopping, terminal]

theorem fail_is_terminal (l : Life) (f : Facts) :
    terminal (step l .fail f).1 = true ∧ (step l .fail f).1.retry = false := by
  simp [step, stopping, terminal]

theorem quiesce_is_terminal (l : Life) (f : Facts) :
    terminal (step l .quiesce f).1 = true ∧ (step l .quiesce f).1.retry = false := by
  simp [step, terminal]

/-- Retry progress: a pending retry whose sequence settled without a GPU error wakes the
window exactly once and is consumed. -/
theorem retry_progress (l : Life) (f : Facts) (hr : l.retry = true) (ht : terminal l = false)
    (hs : f.settled = true) (hg : f.gpuOk = true) :
    (step l .settle f).2 = 2 ∧ (step l .settle f).1.retry = false ∧
      (step l .settle f).1.wakes = l.wakes + 1 := by
  simp only [terminal, Bool.or_eq_false_iff] at ht
  simp [step, terminal, hr, ht, hs, hg]

/-- A settled retry with a GPU error fails the run instead of waking it. -/
theorem retry_gpu_failure (l : Life) (f : Facts) (hr : l.retry = true) (ht : terminal l = false)
    (hs : f.settled = true) (hg : f.gpuOk = false) :
    (step l .settle f).2 = 3 ∧ terminal (step l .settle f).1 = true := by
  simp only [terminal, Bool.or_eq_false_iff] at ht
  simp [step, terminal, hr, ht, hs, hg]

/-- Nothing arms a retry once the run is terminal. -/
theorem no_retry_after_terminal (l : Life) (f : Facts) (h : terminal l = true) :
    (step l .busyDraw f).1.retry = l.retry := by
  simp [step, h]

end SilentPolicy
