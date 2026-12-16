/-
  Lifetime.lean: model and proofs of the one-slot painter frame lifetime.

  Scope. A Nat-only restatement of odin/chart_view/lifetime.odin (life_reserve,
  life_stage_failed, life_staged, life_discard, life_encode_aborted, life_encoded,
  life_reconcile, life_complete, life_timeout, life_close):

    * occupancy (acquired - retired) is 0 or 1, and 0 exactly in the idle phase;
    * the generation is the number of acquisitions, strictly increases only through a
      reservation, and is immutable while the frame is occupied;
    * a reservation succeeds only when every earlier acquisition is retired, so storage is
      never reused before abandonment or terminal evidence;
    * one step retires at most one acquisition, so there is at most one retirement per
      acquisition;
    * a stale token (a generation other than the outstanding one) changes nothing;
    * a faulted frame (GPU error, timeout, protocol violation) can only be left by a
      drained close;
    * the named success, abandonment and delayed-failure schedules reach their end states.

  Phases are Nat codes: 0 idle, 1 reserved, 2 prepared, 3 encoded, 4 submitted, 5 faulted.
  Flags are Nat 0 / 1. `settled` and `fail` are the window observations of
  life_reconcile; `ok` is the completion result of life_complete.

  Assumptions (not proved here): the host calls the operations from one thread; the window
  counters are those of Gekko session.odin (submitted + 1 is assigned before draw and the
  count is incremented only just before commit); a drained close is called only after the
  Gekko drain barrier. Nothing here is a claim about Metal execution, the u64 / u32 width of
  the Odin counters (the Odin code refuses a wrapping generation), allocation or pixels.
  No sorry, admit or axiom is used.
-/

namespace Emaki.ChartMetal

structure S where
  phase : Nat
  closed : Nat
  gen : Nat
  acquired : Nat
  retired : Nat
  seq : Nat
  deriving DecidableEq

def init : S := { phase := 0, closed := 0, gen := 0, acquired := 0, retired := 0, seq := 0 }

/-- The invariant of every reachable state. -/
def safe (s : S) : Prop :=
  s.gen = s.acquired ∧ s.retired ≤ s.acquired ∧ s.acquired ≤ s.retired + 1 ∧
  (s.phase = 0 ↔ s.acquired = s.retired) ∧ s.phase ≤ 5 ∧
  ((s.phase = 3 ∨ s.phase = 4) → 1 ≤ s.seq)

inductive Op where
  | reserve
  | stageFail (t : Nat)
  | staged (t : Nat)
  | discard (t : Nat)
  | encodeAbort (t : Nat)
  | encode (t q : Nat)
  | reconcile (n settled fail : Nat)
  | complete (t ok : Nat)
  | timeout
  | close (drained : Nat)

def step (s : S) : Op → S
  | .reserve =>
      if s.phase = 0 ∧ s.closed = 0 then
        { s with phase := 1, gen := s.gen + 1, acquired := s.acquired + 1 }
      else s
  | .stageFail t =>
      if s.phase = 1 ∧ t = s.gen then { s with phase := 0, retired := s.retired + 1 } else s
  | .staged t =>
      if s.phase = 1 ∧ t = s.gen then { s with phase := 2 } else s
  | .discard t =>
      if s.phase = 2 ∧ t = s.gen then { s with phase := 0, retired := s.retired + 1 } else s
  | .encodeAbort t =>
      if s.phase = 2 ∧ t = s.gen then { s with phase := 0, retired := s.retired + 1 } else s
  | .encode t q =>
      if s.phase = 2 ∧ t = s.gen ∧ 1 ≤ q then { s with phase := 3, seq := q } else s
  | .reconcile n settled fail =>
      if s.phase = 3 then
        if n + 1 = s.seq then { s with phase := 0, retired := s.retired + 1 }
        else if n = s.seq then
          (if fail = 1 then { s with phase := 5 }
           else if settled = 1 then { s with phase := 0, retired := s.retired + 1 }
           else { s with phase := 4 })
        else { s with phase := 5 }
      else if s.phase = 4 then
        (if fail = 1 then { s with phase := 5 }
         else if settled = 1 then { s with phase := 0, retired := s.retired + 1 }
         else s)
      else s
  | .complete t ok =>
      if (s.phase = 3 ∨ s.phase = 4) ∧ t = s.gen then
        (if ok = 1 then { s with phase := 0, retired := s.retired + 1 } else { s with phase := 5 })
      else s
  | .timeout =>
      if s.phase = 3 ∨ s.phase = 4 then { s with phase := 5 } else s
  | .close drained =>
      if s.phase = 0 then { s with closed := 1 }
      else if s.phase = 1 ∨ s.phase = 2 ∨ drained = 1 then
        { s with closed := 1, phase := 0, retired := s.retired + 1 }
      else { s with closed := 1 }

theorem init_safe : safe init := by
  simp [safe, init]

/-- Every operation preserves the invariant. -/
theorem step_safe (s : S) (op : Op) (h : safe s) : safe (step s op) := by
  cases op <;> simp only [step] <;> (repeat' split) <;> simp [safe] at * <;> omega

/-- Occupancy is a bit. -/
theorem occupancy_bit (s : S) (h : safe s) : s.acquired - s.retired ≤ 1 := by
  simp only [safe] at h
  omega

/-- The generation never decreases. -/
theorem gen_mono (s : S) (op : Op) : s.gen ≤ (step s op).gen := by
  cases op <;> simp only [step] <;> (repeat' split) <;> (try simp) <;> (try omega)

/-- The outstanding generation is immutable while the frame is occupied. -/
theorem gen_immutable (s : S) (op : Op) (h : s.phase ≠ 0) : (step s op).gen = s.gen := by
  cases op <;> simp only [step] <;> (repeat' split) <;> (try simp) <;> (try omega)

/-- A reservation takes a new generation only when every earlier acquisition is retired:
storage is never reused before abandonment or terminal evidence. -/
theorem no_reuse_before_retire (s : S) (h : safe s) (hg : (step s .reserve).gen ≠ s.gen) :
    s.acquired = s.retired := by
  simp only [step] at hg
  split at hg
  · simp only [safe] at h
    omega
  · exact absurd rfl hg

/-- One step retires at most one acquisition. -/
theorem retire_at_most_once (s : S) (op : Op) : (step s op).retired ≤ s.retired + 1 := by
  cases op <;> simp only [step] <;> (repeat' split) <;> (try simp) <;> (try omega)

/-- A retirement needs an occupied frame: the retired count never exceeds the acquired. -/
theorem retired_le_acquired (s : S) (op : Op) (h : safe s) : (step s op).retired ≤ (step s op).acquired := by
  have h2 := step_safe s op h
  simp only [safe] at h2
  omega

/-- A token that is not the outstanding generation changes nothing. -/
theorem stale_token_noop (s : S) (t : Nat) (h : t ≠ s.gen) :
    step s (.stageFail t) = s ∧ step s (.staged t) = s ∧ step s (.discard t) = s ∧
    step s (.encodeAbort t) = s ∧ (∀ q, step s (.encode t q) = s) ∧ step s (.complete t 1) = s ∧ step s (.complete t 0) = s := by
  simp [step, h]

/-- An old success or failure cannot affect a reused slot. The live completion
retires exactly one frame. Any subsequent completion leaves the idle slot alone. -/
theorem completion_after_reuse (s : S) (old result next outcome : Nat)
    (live : s.phase = 3 ∨ s.phase = 4) (other : old ≠ s.gen) :
    let pending := step s (.complete old result)
    let done := step pending (.complete s.gen 1)
    pending = s ∧ done = { s with phase := 0, retired := s.retired + 1 } ∧
      step done (.complete next outcome) = done := by
  simp [step, live, other]

/-- A faulted frame can only be released by close with drain evidence. -/
theorem faulted_sticky (s : S) (h : s.phase = 5) (op : Op) (hc : op ≠ .close 1) :
    (step s op).phase = 5 := by
  cases op <;> simp_all [step]

theorem faulted_drained (s : S) (h : s.phase = 5) :
    (step s (.close 1)).phase = 0 ∧ (step s (.close 1)).closed = 1 ∧
    (step s (.close 1)).retired = s.retired + 1 := by
  simp [step, h]

/-- Success schedule: reserve, stage, encode (sequence 3), the window commits it
(submitted = 3, settled) and the generation retires once. -/
theorem success_run :
    step (step (step (step init .reserve) (.staged 1)) (.encode 1 3)) (.reconcile 3 1 0) =
      { phase := 0, closed := 0, gen := 1, acquired := 1, retired := 1, seq := 3 } := by
  decide

/-- Abandonment schedule: submitted = s - 1 proves the attempt never committed. -/
theorem abandon_run :
    step (step (step (step init .reserve) (.staged 1)) (.encode 1 3)) (.reconcile 2 0 0) =
      { phase := 0, closed := 0, gen := 1, acquired := 1, retired := 1, seq := 3 } := by
  decide

/-- Delayed failure: committed, not yet settled, then an error: faulted and still occupied,
and only a drained close retires it. -/
theorem delayed_failure_run :
    step (step (step (step (step init .reserve) (.staged 1)) (.encode 1 3)) (.reconcile 3 0 0)) (.reconcile 3 0 1) =
      { phase := 5, closed := 0, gen := 1, acquired := 1, retired := 0, seq := 3 } ∧
    step (step (step (step (step (step init .reserve) (.staged 1)) (.encode 1 3)) (.reconcile 3 0 0)) (.reconcile 3 0 1)) (.close 1) =
      { phase := 0, closed := 1, gen := 1, acquired := 1, retired := 1, seq := 3 } := by
  decide

end Emaki.ChartMetal
