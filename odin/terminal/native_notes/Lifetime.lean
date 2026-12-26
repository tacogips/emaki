/-
  Lifetime.lean: lifetime, ownership and authority contract of the native terminal
  (odin/terminal/process, view, app). It is the Lean counterpart of native.qnt and of
  the decisions in process/ledger.odin, process/exec.odin and app/host.odin.

  Scope. A transition system `S` abstracts the production state to counters and flags.
  Every theorem is over ALL finite event lists starting from the empty state (`run`),
  by induction (`inv_run`):

    1. Dispatch authority.  Every delivery credit is spent exactly once or withdrawn:
                            started + rejects + credit + withdrawn = minted, credit ≤ 1
                            (`I3`, `I4`). A ledger start or a refused `Runner.start`
                            consumes one fresh credit (`start_needs_credit`); close
                            withdraws an unused credit (the first revision lost it).
    2. Conservation.        started = released + (live ? 1 : 0)  (`I1`, `I2`).
    3. Apply XOR retire.    A job that completes normally is APPLIED (session `.Running`);
                            a job the user cancelled is RETIRED (session `.Cancelling`).
                            The two are mutually exclusive per key (`I9`, `apply_retire_exclusive`),
                            and applied + retired ≤ started with at most one resolution per
                            key (`I10`, `I11`). `apply` is refused while cancelling
                            (`apply_refused_when_cancelling`); `retire` needs `cancelling`.
    4. Stop excludes application. stopped → ¬keyApplied (`I5`); a stop can exist only
                            because the session is cancelling, was retired or is closed (`I7`).
    5. A key is released only after it is resolved (applied or retired) or the
                            session is closed (`release_needs_resolution`): a failed
                            application keeps the result held (`applyFail`, retries).
    6. A refused start (`rejectStart`) leaves the session running without a ledger job;
                            it completes (`completeRej`) or, when cancelled, retires from the
                            rejection itself (`retireRej`): it can never strand `cancelling`.
    7. Signals require an unreaped child (`signal_requires_child`); a result is
                            published only after the child is reaped.
    8. Release implies no callbacks and no GPU frames (`I18`, `destroy_needs_quiescence`).
    9. Bounded prefix capture and checked projection endpoints
                            (`capture_le_cap`, `capture_prefix`, `capture_streams_prefix`,
                            `endpoint_in_bounds`).

  Correspondence. `close` mirrors `ledger_shutdown` (a live key gets a stop) and
  `session_close` (no further credit, apply or retire). `cancel` is `session_cancel`
  (phase `.Cancelling`), `stop` is the forwarded `Runner.cancel`, which the host sends
  after the decision and which a late publication may overtake (`publish` then `stop`
  is refused by the stage guard, and the result is retired, not applied).

  Assumptions stated separately (not proved here): the OS reports exit and pipe EOF
  truthfully; the allocator returns distinct live blocks; the event provenance supplied
  by AppKit identifies a physical key press (the host mints one credit per fresh
  delivery); the GPU completion handler eventually runs for every submitted frame
  (`finish` is enabled, not forced). AppKit behavior and pixels are not modeled.

  No `sorry`, no `admit`, no new axioms. Core Lean only (no Mathlib).
-/

namespace Lifetime

/-- Abstract production state.
  stage: 0 idle, 1 queued, 2 working, 3 published or held (the ledger stages Published
  and Held are the same stage here: the result exists and is unreleased). -/
structure S where
  stage      : Nat
  minted     : Nat     -- fresh deliveries minted by the host
  credit     : Nat     -- unused delivery credits (host-side, 0 or 1)
  withdrawn  : Nat     -- credits revoked unused by close
  rejects    : Nat     -- credits spent by a refused Runner.start
  started    : Nat     -- ledger acquisitions
  released   : Nat     -- ledger releases
  stopped    : Bool    -- a stop recorded against the live key
  cancelling : Bool    -- the session is in phase Cancelling for the live job
  rej        : Bool    -- session Running on a refused start (no ledger job)
  applied    : Nat     -- results applied to the session (all keys)
  keyApplied : Bool    -- the live key's result was applied
  retired    : Nat     -- retirements (all keys)
  keyRetired : Bool    -- the live key was retired
  retries    : Nat     -- failed applications of the held result
  child      : Nat     -- 0 fresh, 1 live, 2 reaped until release
  refs       : Nat     -- active native callbacks
  gpu        : Nat     -- frames submitted and not yet retired
  closed     : Bool
  destroyed  : Bool
  signals    : Nat

def S0 : S :=
  { stage := 0, minted := 0, credit := 0, withdrawn := 0, rejects := 0, started := 0,
    released := 0, stopped := false, cancelling := false, rej := false, applied := 0,
    keyApplied := false, retired := 0, keyRetired := false, retries := 0, child := 0,
    refs := 0, gpu := 0, closed := false, destroyed := false, signals := 0 }

inductive E where
  | mint | start | rejectStart | take | spawn | signal | reap | publish | stop | cancel
  | apply | applyFail | retire | completeRej | retireRej | release
  | enter | exit | submit | finish | close | destroy
deriving DecidableEq

/-- One transition. Every guard failure is the identity (refusal). -/
def step (s : S) : E → S
  | .mint =>
    if s.credit = 0 ∧ ¬ s.closed then { s with minted := s.minted + 1, credit := 1 } else s
  | .start =>
    if s.stage = 0 ∧ s.credit = 1 ∧ ¬ s.closed ∧ ¬ s.rej then
      { s with stage := 1, credit := 0, started := s.started + 1, stopped := false,
               cancelling := false, keyApplied := false, keyRetired := false }
    else s
  | .rejectStart =>
    if s.stage = 0 ∧ s.credit = 1 ∧ ¬ s.closed ∧ ¬ s.rej then
      { s with credit := 0, rejects := s.rejects + 1, rej := true }
    else s
  | .take => if s.stage = 1 then { s with stage := 2 } else s
  | .spawn => if s.stage = 2 ∧ s.child = 0 ∧ ¬ s.stopped then { s with child := 1 } else s
  | .signal => if s.child = 1 then { s with signals := s.signals + 1 } else s
  | .reap => if s.child = 1 then { s with child := 2 } else s
  | .publish => if s.stage = 2 ∧ s.child ≠ 1 then { s with stage := 3 } else s
  | .stop =>
    if (s.stage = 1 ∨ s.stage = 2) ∧ (s.cancelling ∨ s.closed) then { s with stopped := true } else s
  | .cancel =>
    if (s.stage ≠ 0 ∨ s.rej) ∧ ¬ s.closed ∧ ¬ s.cancelling ∧ ¬ s.keyApplied ∧ ¬ s.keyRetired then
      { s with cancelling := true }
    else s
  | .apply =>
    if s.stage = 3 ∧ ¬ s.cancelling ∧ ¬ s.closed ∧ ¬ s.keyApplied ∧ ¬ s.keyRetired then
      { s with applied := s.applied + 1, keyApplied := true }
    else s
  | .applyFail =>
    if s.stage = 3 ∧ ¬ s.closed ∧ ¬ s.keyApplied ∧ ¬ s.keyRetired then
      { s with retries := s.retries + 1 }
    else s
  | .retire =>
    if s.stage = 3 ∧ s.cancelling ∧ ¬ s.closed ∧ ¬ s.keyApplied ∧ ¬ s.keyRetired then
      { s with retired := s.retired + 1, keyRetired := true, cancelling := false }
    else s
  | .completeRej =>
    if s.rej ∧ ¬ s.cancelling ∧ ¬ s.closed then { s with rej := false } else s
  | .retireRej =>
    if s.rej ∧ s.cancelling ∧ ¬ s.closed then { s with rej := false, cancelling := false } else s
  | .release =>
    if s.stage = 3 ∧ (s.keyApplied ∨ s.keyRetired ∨ s.closed) then
      { s with stage := 0, released := s.released + 1, stopped := false, cancelling := false,
               keyApplied := false, keyRetired := false, retries := 0, child := 0 }
    else s
  | .enter => if ¬ s.destroyed then { s with refs := s.refs + 1 } else s
  | .exit => if s.refs > 0 then { s with refs := s.refs - 1 } else s
  | .submit => if ¬ s.closed then { s with gpu := s.gpu + 1 } else s
  | .finish => if s.gpu > 0 then { s with gpu := s.gpu - 1 } else s
  | .close =>
    { s with closed := true, cancelling := false, withdrawn := s.withdrawn + s.credit, credit := 0,
             stopped := if s.stage = 1 ∨ s.stage = 2 then true else s.stopped }
  | .destroy =>
    if s.closed ∧ s.refs = 0 ∧ s.gpu = 0 ∧ s.stage = 0 ∧ s.child = 0 then
      { s with destroyed := true }
    else s

def run (s : S) : List E → S
  | [] => s
  | e :: es => run (step s e) es

/-- The reviewed inductive invariant (numbered a0..a18 in the proof). -/
def Inv (s : S) : Prop :=
  s.stage ≤ 3 ∧
  -- I1/I2 conservation of ledger acquisitions
  (s.stage = 0 → s.started = s.released) ∧
  (s.stage ≠ 0 → s.started = s.released + 1) ∧
  -- I3/I4 dispatch authority: every credit is spent, refused or withdrawn
  s.started + s.rejects + s.credit + s.withdrawn = s.minted ∧
  s.credit ≤ 1 ∧
  -- I5..I7 stop excludes application and has a cause
  (s.stopped = true → s.keyApplied = false) ∧
  (s.stopped = true → s.stage ≠ 0) ∧
  (s.stopped = true → (s.cancelling = true ∨ s.keyRetired = true ∨ s.closed = true)) ∧
  -- I8/I9 resolution flags describe a published result and exclude each other
  ((s.keyApplied = true ∨ s.keyRetired = true) → s.stage = 3) ∧
  (s.keyApplied = true → s.keyRetired = false) ∧
  -- I10/I11 at most one resolution per key
  s.applied + s.retired ≤ s.started ∧
  ((s.stage ≠ 0 ∧ s.keyApplied = false ∧ s.keyRetired = false) → s.applied + s.retired + 1 ≤ s.started) ∧
  -- I12/I13 cancelling describes a live, unresolved job (or a refused start)
  (s.cancelling = true → (s.stage ≠ 0 ∨ s.rej = true)) ∧
  (s.cancelling = true → (s.keyApplied = false ∧ s.keyRetired = false)) ∧
  (s.rej = true → s.stage = 0) ∧
  -- I15/I16 child and publication
  s.child ≤ 2 ∧
  (s.child = 1 → s.stage = 2) ∧
  -- I17 a held result retries only while it exists
  (s.retries > 0 → s.stage = 3) ∧
  -- I18 quiescence
  (s.destroyed = true → (s.closed = true ∧ s.refs = 0 ∧ s.gpu = 0 ∧ s.stage = 0 ∧ s.child = 0))

theorem inv_S0 : Inv S0 := by
  simp [Inv, S0]

theorem inv_step (s : S) (e : E) (h : Inv s) : Inv (step s e) := by
  obtain ⟨a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18⟩ := h
  cases e <;> simp only [step] <;> (try split) <;> simp_all [Inv] <;> (try omega)
  all_goals (cases hk : s.keyApplied <;> cases hr : s.keyRetired <;> simp_all <;> omega)

theorem inv_run (s : S) (es : List E) (h : Inv s) : Inv (run s es) := by
  induction es generalizing s with
  | nil => simpa [run] using h
  | cons e es ih => exact ih (step s e) (inv_step s e h)

/-- Every reachable state satisfies the invariant. -/
theorem reachable_inv (es : List E) : Inv (run S0 es) := inv_run S0 es inv_S0

/-- Dispatch implies a unique, previously minted, still-unused delivery. -/
theorem start_needs_credit (s : S) (h : step s .start ≠ s) : s.credit = 1 ∧ s.stage = 0 := by
  apply Classical.byContradiction
  intro hc
  apply h
  simp only [step]
  rw [ite_eq_right]
  intro hg
  exact hc ⟨hg.2.1, hg.1⟩

/-- A refused Runner.start spends the same single credit. -/
theorem reject_needs_credit (s : S) (h : step s .rejectStart ≠ s) : s.credit = 1 ∧ s.stage = 0 := by
  apply Classical.byContradiction
  intro hc
  apply h
  simp only [step]
  rw [ite_eq_right]
  intro hg
  exact hc ⟨hg.2.1, hg.1⟩

theorem reachable_started_le_minted (es : List E) :
    (run S0 es).started ≤ (run S0 es).minted := by
  have h := reachable_inv es
  obtain ⟨_, _, _, h3, _⟩ := h
  omega

/-- Every minted credit is accounted for: spent by a start, refused, unused or withdrawn. -/
theorem reachable_authority (es : List E) :
    (run S0 es).started + (run S0 es).rejects + (run S0 es).credit + (run S0 es).withdrawn
      = (run S0 es).minted ∧ (run S0 es).credit ≤ 1 := by
  have h := reachable_inv es
  obtain ⟨_, _, _, h3, h4, _⟩ := h
  exact ⟨h3, h4⟩

theorem reachable_conserved (es : List E) :
    ((run S0 es).stage = 0 → (run S0 es).started = (run S0 es).released) ∧
    ((run S0 es).stage ≠ 0 → (run S0 es).started = (run S0 es).released + 1) := by
  have h := reachable_inv es
  obtain ⟨_, h1, h2, _⟩ := h
  exact ⟨h1, h2⟩

/-- A recorded stop excludes application in every reachable state. -/
theorem reachable_stop_excludes_apply (es : List E) :
    (run S0 es).stopped = true → (run S0 es).keyApplied = false := by
  have h := reachable_inv es
  obtain ⟨_, _, _, _, _, h5, _⟩ := h
  exact h5

/-- Apply and retire are mutually exclusive for the live key. -/
theorem apply_retire_exclusive (es : List E) :
    (run S0 es).keyApplied = true → (run S0 es).keyRetired = false := by
  have h := reachable_inv es
  obtain ⟨_, _, _, _, _, _, _, _, _, h9, _⟩ := h
  exact h9

/-- Cancelling refuses application: a cancelled job is retired, never applied. -/
theorem apply_refused_when_cancelling (s : S) (h : s.cancelling = true) : step s .apply = s := by
  simp [step, h]

theorem apply_refused_after_retire (s : S) (h : s.keyRetired = true) : step s .apply = s := by
  simp [step, h]

theorem retire_refused_after_apply (s : S) (h : s.keyApplied = true) : step s .retire = s := by
  simp [step, h]

/-- Retirement needs a cancelling session. -/
theorem retire_needs_cancelling (s : S) (h : s.cancelling = false) : step s .retire = s := by
  simp [step, h]

/-- One application per key. -/
theorem apply_once (s : S) (h : s.keyApplied = true) : step s .apply = s := by
  simp [step, h]

/-- One retirement per key. -/
theorem retire_once (s : S) (h : s.keyRetired = true) : step s .retire = s := by
  simp [step, h]

/-- A cancelled refused start retires from the rejection. -/
theorem retire_rej_clears (s : S) (h : s.rej = true) (c : s.cancelling = true) (o : s.closed = false) :
    (step s .retireRej).rej = false ∧ (step s .retireRej).cancelling = false := by
  simp [step, h, c, o]

/-- A key is released only after resolution, or when the session is closed. -/
theorem release_needs_resolution (s : S) (h : step s .release ≠ s) :
    s.stage = 3 ∧ (s.keyApplied = true ∨ s.keyRetired = true ∨ s.closed = true) := by
  apply Classical.byContradiction
  intro hc
  apply h
  simp only [step]
  rw [ite_eq_right hc]

/-- Signals require an unreaped child. -/
theorem signal_requires_child (s : S) (h : s.child = 0) : step s .signal = s := by
  simp [step, h]

/-- After the child is reaped no signal changes anything. -/
theorem signal_after_reap (s : S) (h : s.child = 1) : (step (step s .reap) .signal) = step s .reap := by
  simp [step, h]

/-- Publication needs the child reaped. -/
theorem publish_needs_reap (s : S) (h : s.child = 1) : step s .publish = s := by
  simp [step, h]

/-- Once spawned, only release resets the per-dispatch child phase. -/
theorem child_nonzero_step (s : S) (e : E) (h : s.child ≠ 0) (hr : e ≠ .release) :
    (step s e).child ≠ 0 := by
  cases e <;> simp only [step] <;> (try split) <;> simp_all

theorem child_nonzero_run (s : S) (es : List E) (h : s.child ≠ 0)
    (hr : .release ∉ es) : (run s es).child ≠ 0 := by
  induction es generalizing s with
  | nil => simpa [run] using h
  | cons e es ih =>
    simp only [List.mem_cons, not_or] at hr
    exact ih (step s e) (child_nonzero_step s e h (Ne.symm hr.1)) hr.2

/-- After a successful spawn no further spawn can succeed before release, for any
    finite event list. A release restores phase zero for the next dispatch. -/
theorem no_second_spawn_before_release (s : S) (es : List E)
    (h : (step s .spawn).child ≠ 0) (hr : .release ∉ es) :
    step (run (step s .spawn) es) .spawn = run (step s .spawn) es := by
  have hc := child_nonzero_run (step s .spawn) es h hr
  generalize he : run (step s .spawn) es = state at *
  simp [step, hc]

theorem release_resets_child (s : S) (h : step s .release ≠ s) :
    (step s .release).child = 0 := by
  simp only [step] at h ⊢
  split <;> simp_all

/-- Release of native objects implies no active callback or GPU frame. -/
theorem destroy_needs_quiescence (es : List E) (h : (run S0 es).destroyed = true) :
    (run S0 es).refs = 0 ∧ (run S0 es).gpu = 0 := by
  have hi := reachable_inv es
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, h18⟩ := hi
  have := h18 h
  exact ⟨this.2.1, this.2.2.1⟩

/-- Close refuses new dispatch credit, frames, applications and retirements. -/
theorem closed_refuses (s : S) (h : s.closed = true) :
    step s .mint = s ∧ step s .start = s ∧ step s .rejectStart = s ∧ step s .submit = s ∧
    step s .apply = s ∧ step s .retire = s ∧ step s .cancel = s := by
  simp [step, h]

/-- Closing replaces the cancelling phase, even if a job remains live. -/
theorem close_ends_cancelling (s : S) : (step s .close).cancelling = false := by
  simp [step]

/-- Close withdraws an unused credit, so the authority sum stays exact. -/
theorem close_withdraws (s : S) : (step s .close).credit = 0 ∧
    (step s .close).withdrawn = s.withdrawn + s.credit := by
  simp [step]

/-- Bounded prefix capture: appending a chunk of `n` bytes to `cur ≤ cap` bytes keeps
  at most `cap` and always keeps a prefix of the chunk. -/
def capture (cur cap n : Nat) : Nat := cur + min n (cap - cur)

theorem capture_le_cap (cur cap n : Nat) (h : cur ≤ cap) : capture cur cap n ≤ cap := by
  unfold capture; omega

theorem capture_prefix (cur cap n : Nat) : capture cur cap n - cur ≤ n := by
  unfold capture; omega

theorem capture_mono (cur cap n : Nat) : cur ≤ capture cur cap n := by
  unfold capture; omega

/-- One stream's retention of a delivered chunk on allocation success (`capture` in
  process/exec.odin): the retained bytes, then what still fits of the chunk. -/
def keep {α} (cap : Nat) (kept chunk : List α) : List α := kept ++ chunk.take (cap - kept.length)

/-- Both streams over a delivery order; `true` names stderr. Each has its own allowance. -/
def captureStreams {α} (cap : Nat) : List (Bool × List α) → List α × List α → List α × List α
  | [], kept => kept
  | (false, chunk) :: rest, (out, err) => captureStreams cap rest (keep cap out chunk, err)
  | (true, chunk) :: rest, (out, err) => captureStreams cap rest (out, keep cap err chunk)

/-- Everything one stream was given, in order. -/
def delivered {α} (stream : Bool) : List (Bool × List α) → List α
  | [] => []
  | (s, chunk) :: rest => if s = stream then chunk ++ delivered stream rest else delivered stream rest

theorem keep_take {α} (cap : Nat) (all chunk : List α) :
    keep cap (all.take cap) chunk = (all ++ chunk).take cap := by
  unfold keep
  rw [List.take_append, List.length_take]
  congr 2
  omega

theorem captureStreams_from {α} (cap : Nat) (events : List (Bool × List α)) (out err : List α) :
    captureStreams cap events (out.take cap, err.take cap) =
      ((out ++ delivered false events).take cap, (err ++ delivered true events).take cap) := by
  induction events generalizing out err with
  | nil => simp [captureStreams, delivered]
  | cons event rest ih =>
    obtain ⟨stream, chunk⟩ := event
    cases stream <;> simp [captureStreams, delivered, keep_take, ih]

/-- Each stream retains exactly the first `cap` bytes of its own input, whatever the other
  stream delivered and in whatever order. -/
theorem capture_streams_prefix {α} (cap : Nat) (events : List (Bool × List α)) :
    captureStreams cap events ([], []) =
      ((delivered false events).take cap, (delivered true events).take cap) := by
  simpa using captureStreams_from cap events [] []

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
