/-
  odin/file_window lifecycle proofs. `step` mirrors `lifecycle_step` in
  odin/file_window/lifecycle.odin. The theorems assume the facts are read faithfully and
  say nothing about AppKit, the session or the filesystem.
-/

namespace Emaki.FileWindow

inductive Phase where
  | live
  | closing
  | released
  deriving DecidableEq, Repr

inductive Request where
  | close
  | complete
  | other
  deriving DecidableEq, Repr

inductive Answer where
  | decline
  | accept
  | failed
  deriving DecidableEq, Repr

structure State where
  phase : Phase
  binding : Nat
  live : List Nat
  base : List Nat

structure Facts where
  busy : Bool
  marked : Bool
  answer : Answer
  permitted : Bool

structure Effects where
  close : Bool
  release : Bool

def approves (s : State) (f : Facts) : Bool :=
  decide (f.busy = false ∧ f.marked = false ∧ f.permitted = true ∧
    (s.live = s.base ∨ f.answer = Answer.accept))

def step (s : State) (r : Request) (f : Facts) : State × Effects :=
  match s.phase, r with
  | .live, .close =>
    if approves s f then ({ s with phase := .closing }, ⟨true, false⟩) else (s, ⟨false, false⟩)
  | .closing, .complete => ({ s with phase := .released }, ⟨false, true⟩)
  | _, _ => (s, ⟨false, false⟩)

def releaseCount (s : State) : List (Request × Facts) → Nat
  | [] => 0
  | e :: es =>
    (if (step s e.1 e.2).2.release then 1 else 0) + releaseCount (step s e.1 e.2).1 es

/-- A close request leaves Live exactly when idle, unmarked, approved and either byte-clean
    or explicitly consenting. -/
theorem close_advances_iff (s : State) (f : Facts) (h : s.phase = Phase.live) :
    (step s Request.close f).1.phase = Phase.closing ↔
      (f.busy = false ∧ f.marked = false ∧ f.permitted = true ∧
        (s.live = s.base ∨ f.answer = Answer.accept)) := by
  have ha : approves s f = true ↔
      (f.busy = false ∧ f.marked = false ∧ f.permitted = true ∧
        (s.live = s.base ∨ f.answer = Answer.accept)) := by
    simp [approves]
  rw [← ha]
  unfold step
  rw [h]
  cases hc : approves s f
  · simp [h]
  · simp

/-- A step with no close and no release, which includes every veto, preserves the phase,
    binding and bytes. -/
theorem no_effect_preserves (s : State) (r : Request) (f : Facts)
    (hc : (step s r f).2.close = false) (hr : (step s r f).2.release = false) :
    (step s r f).1 = s := by
  obtain ⟨p, b, l, k⟩ := s
  cases p <;> cases r <;> try rfl
  · cases ha : approves ⟨Phase.live, b, l, k⟩ f
    · simp [step, ha]
    · simp [step, ha] at hc
  · simp [step] at hr

/-- Only completion of an approved close releases, and it ends in Released. -/
theorem release_only_from_closing (s : State) (r : Request) (f : Facts)
    (h : (step s r f).2.release = true) :
    s.phase = Phase.closing ∧ r = Request.complete ∧ (step s r f).1.phase = Phase.released := by
  obtain ⟨p, b, l, k⟩ := s
  cases p
  · cases r
    · cases ha : approves ⟨Phase.live, b, l, k⟩ f <;> simp [step, ha] at h
    · simp [step] at h
    · simp [step] at h
  · cases r
    · simp [step] at h
    · exact ⟨rfl, rfl, rfl⟩
    · simp [step] at h
  · cases r <;> simp [step] at h

theorem released_absorbing (b : Nat) (l k : List Nat) (r : Request) (f : Facts) :
    step ⟨Phase.released, b, l, k⟩ r f = (⟨Phase.released, b, l, k⟩, ⟨false, false⟩) := by
  cases r <;> rfl

theorem released_releases_nothing (es : List (Request × Facts)) :
    ∀ s : State, s.phase = Phase.released → releaseCount s es = 0 := by
  induction es with
  | nil => intro s _; rfl
  | cons e es ih =>
    intro s h
    obtain ⟨p, b, l, k⟩ := s
    have hp : p = Phase.released := h
    subst hp
    simp [releaseCount, released_absorbing, ih]

/-- At most one release over any event sequence. -/
theorem release_at_most_once (es : List (Request × Facts)) :
    ∀ s : State, releaseCount s es ≤ 1 := by
  induction es with
  | nil => intro s; simp [releaseCount]
  | cons e es ih =>
    intro s
    cases hr : (step s e.1 e.2).2.release
    · simp [releaseCount, hr, ih]
    · have hz := (release_only_from_closing s e.1 e.2 hr).2.2
      simp [releaseCount, hr, released_releases_nothing es _ hz]

end Emaki.FileWindow
