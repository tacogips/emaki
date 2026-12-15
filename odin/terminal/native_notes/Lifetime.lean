/-
  Lifetime.lean: lifetime, ownership and authority contract of the native terminal
  (odin/terminal/process, view, app). It is the Lean counterpart of native.qnt and of
  the decisions in process/ledger.odin, process/exec.odin and app/host.odin.

  Scope. A transition system `S` abstracts the production state to counters and flags.
  Every theorem is over ALL finite event lists starting from the empty state (`run`),
  by induction (`inv_run`):

    1. Dispatch authority.       started ≤ minted: a request starts only by consuming
                                 one fresh delivery credit (`start_needs_credit`).
    2. Conservation.             started = released + (live ? 1 : 0)  (`I1`).
    3. Stop excludes application. stopped → ¬applied-for-key (`I4`); an application
                                 is refused when a stop is recorded (`apply_refused_after_stop`).
    4. One application and one retirement per key (`apply_once`, `retire_once`,
                                 retired + pending ≤ applied).
    5. Signals require an unreaped child (`signal_requires_child`); a result is
                                 published only after the child is reaped (`I6`).
    6. Release implies no callbacks and no GPU frames (`I7`, `destroy_needs_quiescence`).
    7. Bounded prefix capture and checked projection endpoints
                                 (`capture_le_cap`, `capture_prefix`, `endpoint_in_bounds`).

  Assumptions stated separately (not proved here): the OS reports exit and pipe EOF
  truthfully; the allocator returns distinct live blocks; the event provenance supplied
  by AppKit identifies a physical key press (the host mints one credit per fresh
  delivery); the GPU completion handler eventually runs for every submitted frame
  (`finish` is enabled, not forced). AppKit behavior and pixels are not modeled.

  No `sorry`, no `admit`, no new axioms. Core Lean only (no Mathlib).
-/

namespace Lifetime

/-- Abstract production state.
  stage: 0 idle, 1 queued, 2 working, 3 published (ledger stages minus Held, which
  retains the published result and so is the same stage here). -/
structure S where
  stage     : Nat
  minted    : Nat     -- fresh deliveries minted by the host
  credit    : Nat     -- unused delivery credits (host-side, 0 or 1)
  started   : Nat     -- ledger acquisitions
  released  : Nat     -- ledger releases
  stopped   : Bool    -- a stop recorded against the live key
  applied   : Nat     -- results applied to the session (all keys)
  keyApplied: Bool    -- the live key's result was applied
  retired   : Nat     -- retirements (all keys)
  keyRetired: Bool    -- the live key was retired
  child     : Nat     -- 1 while a spawned child is unreaped
  refs      : Nat     -- active native callbacks
  gpu       : Nat     -- frames submitted and not yet retired
  closed    : Bool
  destroyed : Bool
  signals   : Nat

def S0 : S :=
  { stage := 0, minted := 0, credit := 0, started := 0, released := 0, stopped := false,
    applied := 0, keyApplied := false, retired := 0, keyRetired := false, child := 0,
    refs := 0, gpu := 0, closed := false, destroyed := false, signals := 0 }

inductive E where
  | mint | start | take | spawn | signal | reap | publish | stop | apply | retire
  | release | enter | exit | submit | finish | close | destroy
deriving DecidableEq

/-- One transition. Every guard failure is the identity (refusal). -/
def step (s : S) : E → S
  | .mint =>
    if s.credit = 0 ∧ ¬ s.closed then { s with minted := s.minted + 1, credit := 1 } else s
  | .start =>
    if s.stage = 0 ∧ s.credit = 1 ∧ ¬ s.closed then
      { s with stage := 1, credit := 0, started := s.started + 1, stopped := false,
               keyApplied := false, keyRetired := false }
    else s
  | .take => if s.stage = 1 then { s with stage := 2 } else s
  | .spawn => if s.stage = 2 ∧ s.child = 0 ∧ ¬ s.stopped then { s with child := 1 } else s
  | .signal => if s.child = 1 then { s with signals := s.signals + 1 } else s
  | .reap => if s.child = 1 then { s with child := 0 } else s
  | .publish => if s.stage = 2 ∧ s.child = 0 then { s with stage := 3 } else s
  | .stop => if s.stage = 1 ∨ s.stage = 2 then { s with stopped := true } else s
  | .apply =>
    if s.stage = 3 ∧ ¬ s.stopped ∧ ¬ s.keyApplied ∧ ¬ s.closed then
      { s with applied := s.applied + 1, keyApplied := true }
    else s
  | .retire =>
    if s.keyApplied ∧ ¬ s.keyRetired then
      { s with retired := s.retired + 1, keyRetired := true }
    else s
  | .release =>
    if s.stage = 3 then
      { s with stage := 0, released := s.released + 1, stopped := false }
    else s
  | .enter => if ¬ s.destroyed then { s with refs := s.refs + 1 } else s
  | .exit => if s.refs > 0 then { s with refs := s.refs - 1 } else s
  | .submit => if ¬ s.closed then { s with gpu := s.gpu + 1 } else s
  | .finish => if s.gpu > 0 then { s with gpu := s.gpu - 1 } else s
  | .close => { s with closed := true }
  | .destroy =>
    if s.closed ∧ s.refs = 0 ∧ s.gpu = 0 ∧ s.stage = 0 ∧ s.child = 0 then
      { s with destroyed := true }
    else s

def run (s : S) : List E → S
  | [] => s
  | e :: es => run (step s e) es

/-- The reviewed inductive invariant. -/
def Inv (s : S) : Prop :=
  s.stage ≤ 3 ∧
  -- I1 conservation
  s.started = s.released + (if s.stage = 0 then 0 else 1) ∧
  -- I0 dispatch authority
  s.started + s.credit = s.minted ∧ s.credit ≤ 1 ∧
  -- I4 stop excludes application
  (s.stopped = true → s.keyApplied = false) ∧
  (s.stopped = true → s.stage ≠ 0) ∧
  -- applied/retired accounting
  (s.keyApplied = true → s.stage ≠ 1 ∧ s.stage ≠ 2) ∧
  (s.keyRetired = true → s.keyApplied = true) ∧
  s.retired + (if s.keyApplied = true ∧ s.keyRetired = false then 1 else 0) ≤ s.applied ∧
  s.applied + (if s.stage ≠ 0 ∧ s.keyApplied = false then 1 else 0) ≤ s.started ∧
  -- I6 child and publication
  s.child ≤ 1 ∧ (s.child = 1 → s.stage = 2) ∧
  -- I7 quiescence
  (s.destroyed = true → s.closed = true ∧ s.refs = 0 ∧ s.gpu = 0 ∧ s.stage = 0 ∧ s.child = 0)

theorem inv_S0 : Inv S0 := by
  simp [Inv, S0]

theorem inv_step (s : S) (e : E) (h : Inv s) : Inv (step s e) := by
  obtain ⟨h0, h1, h2, h3, h4, h5, h6, h7, h8, h9, h10, h11, h12⟩ := h
  cases e <;> simp only [step] <;> (try split) <;> simp_all [Inv] <;> (try omega)
  case stop.isTrue =>
    cases hk : s.keyApplied <;> simp_all <;> omega

theorem inv_run (s : S) (es : List E) (h : Inv s) : Inv (run s es) := by
  induction es generalizing s with
  | nil => simpa [run] using h
  | cons e es ih => exact ih (step s e) (inv_step s e h)

/-- Every reachable state satisfies the invariant. -/
theorem reachable_inv (es : List E) : Inv (run S0 es) := inv_run S0 es inv_S0

/-- Dispatch implies a unique, previously minted, still-unused delivery. -/
theorem start_needs_credit (s : S) (h : step s .start ≠ s) : s.credit = 1 ∧ s.stage = 0 := by
  by_cases c : s.stage = 0 ∧ s.credit = 1 ∧ ¬ s.closed = true
  · exact ⟨c.2.1, c.1⟩
  · simp only [step, ite_eq_right c, ne_eq, not_true_eq_false] at h

theorem start_consumes_credit (s : S) (h : step s .start ≠ s) : (step s .start).credit = 0 := by
  by_cases c : s.stage = 0 ∧ s.credit = 1 ∧ ¬ s.closed = true
  · simp only [step, ite_eq_left c]
  · simp only [step, ite_eq_right c, ne_eq, not_true_eq_false] at h

theorem reachable_started_le_minted (es : List E) :
    (run S0 es).started ≤ (run S0 es).minted := by
  have h := reachable_inv es
  obtain ⟨_, _, h2, _⟩ := h
  omega

theorem reachable_conserved (es : List E) :
    (run S0 es).started = (run S0 es).released + (if (run S0 es).stage = 0 then 0 else 1) :=
  (reachable_inv es).2.1

/-- A recorded stop refuses application. -/
theorem apply_refused_after_stop (s : S) (h : s.stopped = true) : step s .apply = s := by
  simp [step, h]

/-- One application per key. -/
theorem apply_once (s : S) (h : s.keyApplied = true) : step s .apply = s := by
  simp [step, h]

/-- One retirement per key. -/
theorem retire_once (s : S) (h : s.keyRetired = true) : step s .retire = s := by
  simp [step, h]

/-- Signals require an unreaped child. -/
theorem signal_requires_child (s : S) (h : s.child = 0) : step s .signal = s := by
  simp [step, h]

/-- After the child is reaped no signal changes anything. -/
theorem signal_after_reap (s : S) (h : s.child = 1) : (step (step s .reap) .signal) = step s .reap := by
  simp [step, h]

/-- Publication needs the child reaped. -/
theorem publish_needs_reap (s : S) (h : s.child = 1) : step s .publish = s := by
  simp [step, h]

/-- Release of native objects implies no active callback or GPU frame. -/
theorem destroy_needs_quiescence (es : List E) (h : (run S0 es).destroyed = true) :
    (run S0 es).refs = 0 ∧ (run S0 es).gpu = 0 := by
  have hi := reachable_inv es
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, h12⟩ := hi
  have := h12 h
  exact ⟨this.2.1, this.2.2.1⟩

/-- Close refuses new dispatch credit, frames and applications. -/
theorem closed_refuses (s : S) (h : s.closed = true) :
    step s .mint = s ∧ step s .start = s ∧ step s .submit = s ∧ step s .apply = s := by
  simp [step, h]

/-- Bounded prefix capture: appending a chunk of `n` bytes to `cur ≤ cap` bytes keeps
  at most `cap` and always keeps a prefix of the chunk. -/
def capture (cur cap n : Nat) : Nat := cur + min n (cap - cur)

theorem capture_le_cap (cur cap n : Nat) (h : cur ≤ cap) : capture cur cap n ≤ cap := by
  unfold capture; omega

theorem capture_prefix (cur cap n : Nat) : capture cur cap n - cur ≤ n := by
  unfold capture; omega

theorem capture_mono (cur cap n : Nat) : cur ≤ capture cur cap n := by
  unfold capture; omega

/-- Checked projection endpoint: an offset `i` into a projection of `len` bytes that
  starts at the prompt start `p` of a document of `n` bytes maps to `p + i`, or is
  refused. The mapped value is within the document. -/
def endpoint (p len n i : Nat) : Option Nat :=
  if p + len ≤ n ∧ i ≤ len then some (p + i) else none

theorem endpoint_in_bounds (p len n i r : Nat) (h : endpoint p len n i = some r) :
    p ≤ r ∧ r ≤ n := by
  unfold endpoint at h
  by_cases c : p + len ≤ n ∧ i ≤ len
  · simp [c] at h
    omega
  · simp [c] at h

theorem endpoint_refuses_stale (p len n i : Nat) (h : n < p + len) : endpoint p len n i = none := by
  unfold endpoint
  have : ¬ (p + len ≤ n ∧ i ≤ len) := by omega
  simp [this]

end Lifetime
