/-
  Input.lean: the mathematical contract of `odin/diagram_input` (design.md "Proof, model and
  verification evidence"; input.rs gesture capture, release and cancellation).

  Scope. A pure transition system over the live binding key K = (session epoch, generation,
  catalog epoch), one captured interaction (key and serial), edit authority, the camera and the
  published history stacks. The document type `D` and the edit `e : D → D` are abstract: every
  theorem holds for any document type and any reducer that succeeds atomically (a failing
  reducer is the "rejected" branch, which changes nothing). Counters are `Nat`: the checked
  successor of the implementation is the explicit precondition that a counter is not at its
  maximum, which `Nat` makes vacuous.

  Proved here:
  * publication needs every K component, the interaction serial, the release token and
    editability to match (`complete_authorized`, `no_publish_*`);
  * cancellation disables completion until a new start (`cancel_blocks`, `start_reenables`);
  * a rejected completion preserves the full session (`rejected_preserves`, `rejected_unchanged`);
  * navigation preserves the session and so its history (`nav_preserves`);
  * an accepted batch is one history step with redo cleared (`publish_facts`) and an available
    undo restores the prior document (`publish_then_undo`, `publish_then_undo_redo`);
  * an external edit, history step or catalog replacement invalidates a captured gesture
    (`external_invalidates`, `catalog_invalidates`, `swap_invalidates`).

  NOT covered: floating-point geometry, hit testing, ownership and allocator behavior, and the
  correspondence between this model and the Odin code. Native tests, the Quint model and the
  replay establish those.

  No `sorry`, no `admit`, no `axiom`.
-/

namespace Emaki.DiagramInput

structure Key where
  sess : Nat
  gen : Nat
  cat : Nat

/-- The history of the published session: current document, undo and redo stacks (top first)
    and the generation. -/
structure Hist (D : Type) where
  cur : D
  undo : List D
  redo : List D
  gen : Nat

structure Session (D : Type) where
  hist : Hist D
  sessEpoch : Nat
  catEpoch : Nat

structure Capture where
  key : Key
  serial : Nat

/-- Controller state: the live session, at most one captured interaction, the interaction
    serial, editability, the camera and the overlay revision. -/
structure Ctl (D : Type) where
  s : Session D
  cap : Option Capture
  serial : Nat
  editable : Bool
  cam : Nat
  rev : Nat

def liveKey {D : Type} (s : Session D) : Key := ⟨s.sessEpoch, s.hist.gen, s.catEpoch⟩

/-- A new press or draft: captured under the live key with a fresh serial. -/
def start {D : Type} (c : Ctl D) : Ctl D :=
  { c with cap := some ⟨liveKey c.s, c.serial + 1⟩, serial := c.serial + 1, rev := c.rev + 1 }

/-- Escape, outside release, focus loss, tool switch and loss of editability. -/
def cancel {D : Type} (c : Ctl D) : Ctl D := { c with cap := none, rev := c.rev + 1 }

/-- Camera actions only change the camera. -/
def nav {D : Type} (c : Ctl D) (z : Nat) : Ctl D := { c with cam := z }

/-- An accepted nonempty batch: old document onto the undo stack once, redo cleared, one new
    generation. -/
def publish {D : Type} (s : Session D) (e : D → D) : Session D :=
  { s with hist := { cur := e s.hist.cur, undo := s.hist.cur :: s.hist.undo, redo := [],
                     gen := s.hist.gen + 1 } }

def undoS {D : Type} (s : Session D) : Option (Session D) :=
  match s.hist.undo with
  | [] => none
  | p :: rest =>
      some { s with hist := { cur := p, undo := rest, redo := s.hist.cur :: s.hist.redo,
                              gen := s.hist.gen + 1 } }

def redoS {D : Type} (s : Session D) : Option (Session D) :=
  match s.hist.redo with
  | [] => none
  | n :: rest =>
      some { s with hist := { cur := n, undo := s.hist.cur :: s.hist.undo, redo := rest,
                              gen := s.hist.gen + 1 } }

/-- Another party edits the session: one more generation, same stacks. -/
def bump {D : Type} (s : Session D) : Session D :=
  { s with hist := { s.hist with gen := s.hist.gen + 1 } }

/-- A catalog replacement: one more generation and a newer catalog epoch. -/
def reload {D : Type} (s : Session D) : Session D :=
  { s with hist := { s.hist with gen := s.hist.gen + 1 }, catEpoch := s.catEpoch + 1 }

/-- A session swap: a fresh owner (new epoch), restarting at generation one. -/
def swap {D : Type} (s : Session D) (d : D) : Session D :=
  { hist := { cur := d, undo := [], redo := [], gen := 1 }, sessEpoch := s.sessEpoch + 1,
    catEpoch := s.catEpoch }

/-- Authority to consume the capture `k` with release token `tok`. -/
abbrev Auth {D : Type} (c : Ctl D) (tok : Nat) (k : Capture) : Prop :=
  k.key.sess = c.s.sessEpoch ∧ k.key.gen = c.s.hist.gen ∧ k.key.cat = c.s.catEpoch ∧
    k.serial = c.serial ∧ tok = c.serial ∧ c.editable = true

/-- Completion (release, Enter) of the captured interaction with the typed edit `e`. `none`
    is a rejection. The key is never refreshed at release. -/
def complete {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) : Option (Ctl D) :=
  match c.cap with
  | none => none
  | some k =>
      if Auth c tok k then
        some { c with s := publish c.s e, cap := none, rev := c.rev + 1 }
      else none

/-- Applying a completion: a rejection leaves the controller as it was. -/
def applyC {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) : Ctl D :=
  (complete c tok e).getD c

/-! ## Authority -/

theorem no_publish_of_not_auth {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hn : ¬ Auth c tok k) : complete c tok e = none := by
  first
    | (unfold complete; rw [hc]; simp [hn])
    | simp [complete, hc, hn]

theorem complete_authorized {D : Type} (c c' : Ctl D) (tok : Nat) (e : D → D)
    (h : complete c tok e = some c') : ∃ k, c.cap = some k ∧ Auth c tok k := by
  cases hc : c.cap with
  | none => simp [complete, hc] at h
  | some k =>
      refine ⟨k, rfl, ?_⟩
      exact Classical.byContradiction fun hn => by
        rw [no_publish_of_not_auth c tok e k hc hn] at h
        cases h

theorem no_publish_sess {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hne : k.key.sess ≠ c.s.sessEpoch) : complete c tok e = none :=
  no_publish_of_not_auth c tok e k hc (fun h => hne h.1)

theorem no_publish_gen {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hne : k.key.gen ≠ c.s.hist.gen) : complete c tok e = none :=
  no_publish_of_not_auth c tok e k hc (fun h => hne h.2.1)

theorem no_publish_cat {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hne : k.key.cat ≠ c.s.catEpoch) : complete c tok e = none :=
  no_publish_of_not_auth c tok e k hc (fun h => hne h.2.2.1)

theorem no_publish_serial {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hne : k.serial ≠ c.serial) : complete c tok e = none :=
  no_publish_of_not_auth c tok e k hc (fun h => hne h.2.2.2.1)

theorem no_publish_token {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hne : tok ≠ c.serial) : complete c tok e = none :=
  no_publish_of_not_auth c tok e k hc (fun h => hne h.2.2.2.2.1)

theorem no_publish_read_only {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hne : c.editable = false) : complete c tok e = none :=
  no_publish_of_not_auth c tok e k hc (fun h => by
    have h6 : c.editable = true := h.2.2.2.2.2
    rw [hne] at h6
    cases h6)

theorem no_publish_without_capture {D : Type} (c : Ctl D) (tok : Nat) (e : D → D)
    (hc : c.cap = none) : complete c tok e = none := by
  simp [complete, hc]

/-! ## Cancellation -/

/-- A canceled interaction cannot complete: a later release or Enter publishes nothing. -/
theorem cancel_blocks {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) :
    complete (cancel c) tok e = none :=
  no_publish_without_capture (cancel c) tok e rfl

/-- Cancellation never touches the session. -/
theorem cancel_preserves {D : Type} (c : Ctl D) : (cancel c).s = c.s := rfl

/-- A new start re-enables completion of exactly that interaction. -/
theorem start_reenables {D : Type} (c : Ctl D) (e : D → D) (hed : c.editable = true) :
    ∃ c', complete (start c) (c.serial + 1) e = some c' := by
  have h : Auth (start c) (c.serial + 1) ⟨liveKey c.s, c.serial + 1⟩ :=
    ⟨rfl, rfl, rfl, rfl, rfl, hed⟩
  first
    | exact ⟨_, ite_eq_left h⟩
    | exact ⟨_, by simp [complete, start, h]⟩

/-- A start that is not followed by the matching token cannot be completed by an older one. -/
theorem old_token_rejected {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (hold : tok ≠ c.serial + 1) :
    complete (start c) tok e = none :=
  no_publish_token (start c) tok e ⟨liveKey c.s, c.serial + 1⟩ rfl hold

/-! ## Rejection preserves the session -/

theorem rejected_preserves {D : Type} (c : Ctl D) (tok : Nat) (e : D → D)
    (h : complete c tok e = none) : (applyC c tok e).s = c.s := by
  simp [applyC, h]

theorem rejected_unchanged {D : Type} (c : Ctl D) (tok : Nat) (e : D → D)
    (h : complete c tok e = none) : applyC c tok e = c := by
  simp [applyC, h]

/-! ## Accepted batches -/

theorem complete_publishes {D : Type} (c c' : Ctl D) (tok : Nat) (e : D → D)
    (h : complete c tok e = some c') :
    c'.s = publish c.s e ∧ c'.cap = none ∧ c'.rev = c.rev + 1 := by
  obtain ⟨k, hc, ha⟩ := complete_authorized c c' tok e h
  have h2 : complete c tok e = some { c with s := publish c.s e, cap := none, rev := c.rev + 1 } := by
    first
      | (unfold complete; rw [hc]; exact ite_eq_left ha)
      | (unfold complete; rw [hc]; simp [ha])
      | simp [complete, hc, ha]
  rw [h2] at h
  have h3 := Option.some.inj h
  subst h3
  exact ⟨rfl, rfl, rfl⟩

/-- One accepted batch is exactly one undo entry, redo cleared and one new generation. -/
theorem publish_facts {D : Type} (s : Session D) (e : D → D) :
    (publish s e).hist.undo = s.hist.cur :: s.hist.undo ∧ (publish s e).hist.redo = [] ∧
      (publish s e).hist.gen = s.hist.gen + 1 ∧ (publish s e).hist.cur = e s.hist.cur ∧
      (publish s e).sessEpoch = s.sessEpoch ∧ (publish s e).catEpoch = s.catEpoch :=
  ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

/-- An accepted batch followed by the available undo restores the prior document, with a
    strictly newer generation (an old generation is never restored). -/
theorem publish_then_undo {D : Type} (s : Session D) (e : D → D) :
    ∃ u, undoS (publish s e) = some u ∧ u.hist.cur = s.hist.cur ∧ u.hist.undo = s.hist.undo ∧
      u.hist.gen = s.hist.gen + 2 ∧ u.hist.redo = [e s.hist.cur] :=
  ⟨{ publish s e with
      hist := { cur := s.hist.cur, undo := s.hist.undo, redo := [e s.hist.cur],
                gen := s.hist.gen + 1 + 1 } },
    rfl, rfl, rfl, rfl, rfl⟩

/-- Redo after that undo re-applies the edit. -/
theorem publish_then_undo_redo {D : Type} (s : Session D) (e : D → D) :
    ∃ u r, undoS (publish s e) = some u ∧ redoS u = some r ∧ r.hist.cur = e s.hist.cur ∧
      r.hist.undo = s.hist.cur :: s.hist.undo ∧ r.hist.gen = s.hist.gen + 3 :=
  ⟨{ publish s e with
      hist := { cur := s.hist.cur, undo := s.hist.undo, redo := [e s.hist.cur],
                gen := s.hist.gen + 1 + 1 } },
    { publish s e with
      hist := { cur := e s.hist.cur, undo := s.hist.cur :: s.hist.undo, redo := [],
                gen := s.hist.gen + 1 + 1 + 1 } },
    rfl, rfl, rfl, rfl, rfl⟩

/-- Unavailable history is not a state change. -/
theorem undo_unavailable {D : Type} (s : Session D) (h : s.hist.undo = []) : undoS s = none := by
  simp [undoS, h]

theorem redo_unavailable {D : Type} (s : Session D) (h : s.hist.redo = []) : redoS s = none := by
  simp [redoS, h]

/-- Undo and redo issue a strictly newer generation. -/
theorem undo_gen_fresh {D : Type} (s u : Session D) (h : undoS s = some u) :
    s.hist.gen < u.hist.gen := by
  cases hu : s.hist.undo with
  | nil => simp [undoS, hu] at h
  | cons p rest =>
      simp [undoS, hu] at h
      subst h
      simp

/-! ## Navigation -/

/-- Camera actions never touch the session, the history or the capture. -/
theorem nav_preserves {D : Type} (c : Ctl D) (z : Nat) :
    (nav c z).s = c.s ∧ (nav c z).cap = c.cap ∧ (nav c z).serial = c.serial :=
  ⟨rfl, rfl, rfl⟩

theorem nav_preserves_history {D : Type} (c : Ctl D) (z : Nat) :
    (nav c z).s.hist.undo = c.s.hist.undo ∧ (nav c z).s.hist.redo = c.s.hist.redo ∧
      (nav c z).s.hist.gen = c.s.hist.gen :=
  ⟨rfl, rfl, rfl⟩

/-! ## Invalidation by changes the controller did not make -/

/-- An external edit or history step invalidates a gesture captured before it, even though
    every document ID may survive. -/
theorem external_invalidates {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hk : k.key.gen = c.s.hist.gen) :
    complete { c with s := bump c.s } tok e = none := by
  apply no_publish_gen { c with s := bump c.s } tok e k hc
  intro h
  have h2 : k.key.gen = c.s.hist.gen + 1 := h
  omega

/-- A successful catalog replacement invalidates it too. -/
theorem catalog_invalidates {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (hk : k.key.gen = c.s.hist.gen) :
    complete { c with s := reload c.s } tok e = none := by
  apply no_publish_gen { c with s := reload c.s } tok e k hc
  intro h
  have h2 : k.key.gen = c.s.hist.gen + 1 := h
  omega

/-- A swapped session (fresh epoch) invalidates it even at the same generation. -/
theorem swap_invalidates {D : Type} (c : Ctl D) (tok : Nat) (e : D → D) (k : Capture) (d : D)
    (hc : c.cap = some k) (hk : k.key.sess = c.s.sessEpoch) :
    complete { c with s := swap c.s d } tok e = none := by
  apply no_publish_sess { c with s := swap c.s d } tok e k hc
  intro h
  have h2 : k.key.sess = c.s.sessEpoch + 1 := h
  omega

/-- A swapped session restarts with an empty history: nothing of the old session remains. -/
theorem swap_resets {D : Type} (s : Session D) (d : D) :
    (swap s d).hist.undo = [] ∧ (swap s d).hist.redo = [] ∧ (swap s d).hist.gen = 1 ∧
      (swap s d).hist.cur = d :=
  ⟨rfl, rfl, rfl, rfl⟩

/-! ## Correspondence with the Odin implementation

  The sections below close the gaps between the model above and `events.odin`,
  `gesture.odin` and `edit_ops.odin`:

  * `resolve`: a raw event token of zero means "the current interaction" (the wildcard in
    `Pointer_Move/Up/Exit`, `Text_Input` and `Key_Event`); a nonzero token must equal the serial.
  * `undoC` / `redoC`: history steps at the controller level (`history_step`): editability gate,
    the capture ends, the camera and serial are preserved, and an older capture can no longer
    complete.
  * `release`: one pointer release (`apply_up`) with the three outcomes the implementation
    distinguishes: an obsolete token changes nothing; a stale key or a read-only controller ends
    the capture (`finish_drag`, a cancellation, not a rejection); an edit the reducer or the
    allocator rejects changes nothing (the drag keeps its preview, sample and revision, so the
    host can retry or cancel).
-/

/-- Raw token: zero is the current interaction. -/
def resolve {D : Type} (c : Ctl D) (raw : Nat) : Nat := if raw = 0 then c.serial else raw

theorem resolve_zero {D : Type} (c : Ctl D) : resolve c 0 = c.serial := by
  simp [resolve]

theorem resolve_nonzero {D : Type} (c : Ctl D) (raw : Nat) (h : raw ≠ 0) : resolve c raw = raw := by
  simp [resolve, h]

/-- A nonzero token that is not the current serial never publishes. -/
theorem obsolete_raw_token_rejected {D : Type} (c : Ctl D) (raw : Nat) (e : D → D) (k : Capture)
    (hc : c.cap = some k) (h0 : raw ≠ 0) (h1 : raw ≠ c.serial) :
    complete c (resolve c raw) e = none := by
  rw [resolve_nonzero c raw h0]
  exact no_publish_token c raw e k hc h1

/-- Controller-level undo: editable, a prior state exists, the capture ends, the camera and
    serial stay. -/
def undoC {D : Type} (c : Ctl D) : Option (Ctl D) :=
  match undoS c.s with
  | none => none
  | some s' => if c.editable = true then some { c with s := s', cap := none, rev := c.rev + 1 } else none

def redoC {D : Type} (c : Ctl D) : Option (Ctl D) :=
  match redoS c.s with
  | none => none
  | some s' => if c.editable = true then some { c with s := s', cap := none, rev := c.rev + 1 } else none

theorem undoC_read_only {D : Type} (c : Ctl D) (h : c.editable = false) : undoC c = none := by
  cases hs : undoS c.s <;> simp [undoC, hs, h]

theorem redoC_read_only {D : Type} (c : Ctl D) (h : c.editable = false) : redoC c = none := by
  cases hs : redoS c.s <;> simp [redoC, hs, h]

theorem undoC_keeps_view {D : Type} (c c' : Ctl D) (h : undoC c = some c') :
    c'.cam = c.cam ∧ c'.serial = c.serial ∧ c'.cap = none := by
  cases hs : undoS c.s with
  | none => simp [undoC, hs] at h
  | some s' =>
      by_cases he : c.editable = true
      · simp [undoC, hs, he] at h
        subst h
        exact ⟨rfl, rfl, rfl⟩
      · simp [undoC, hs, he] at h

theorem redoC_keeps_view {D : Type} (c c' : Ctl D) (h : redoC c = some c') :
    c'.cam = c.cam ∧ c'.serial = c.serial ∧ c'.cap = none := by
  cases hs : redoS c.s with
  | none => simp [redoC, hs] at h
  | some s' =>
      by_cases he : c.editable = true
      · simp [redoC, hs, he] at h
        subst h
        exact ⟨rfl, rfl, rfl⟩
      · simp [redoC, hs, he] at h

/-- After a controller undo, a capture taken earlier cannot complete. -/
theorem undoC_blocks_old_capture {D : Type} (c c' : Ctl D) (h : undoC c = some c') (tok : Nat)
    (e : D → D) : complete c' tok e = none :=
  no_publish_without_capture c' tok e (undoC_keeps_view c c' h).2.2

theorem redoC_blocks_old_capture {D : Type} (c c' : Ctl D) (h : redoC c = some c') (tok : Nat)
    (e : D → D) : complete c' tok e = none :=
  no_publish_without_capture c' tok e (redoC_keeps_view c c' h).2.2

theorem undoC_catalog_epoch {D : Type} (s s' : Session D) (h : undoS s = some s') :
    s'.sessEpoch = s.sessEpoch ∧ s'.catEpoch = s.catEpoch := by
  cases hu : s.hist.undo with
  | nil => simp [undoS, hu] at h
  | cons p rest =>
      simp [undoS, hu] at h
      subst h
      simp

/-- One pointer release. `e` is the typed edit: `none` is a rejection by the reducer or the
    allocator. Obsolete token: nothing changes. Read-only controller or stale key: the capture
    ends. Accepted: one history step. -/
def release {D : Type} (c : Ctl D) (raw : Nat) (e : D → Option D) : Ctl D :=
  match c.cap with
  | none => c
  | some k =>
      if raw ≠ 0 ∧ raw ≠ c.serial then c
      else if c.editable = false then cancel c
      else if k.key.sess = c.s.sessEpoch ∧ k.key.gen = c.s.hist.gen ∧ k.key.cat = c.s.catEpoch ∧
          k.serial = c.serial then
        match e c.s.hist.cur with
        | none => c
        | some d =>
            { c with
              s := { c.s with hist := { cur := d, undo := c.s.hist.cur :: c.s.hist.undo, redo := [],
                                        gen := c.s.hist.gen + 1 } },
              cap := none, rev := c.rev + 1 }
      else cancel c

theorem release_obsolete_token {D : Type} (c : Ctl D) (raw : Nat) (e : D → Option D) (k : Capture)
    (hc : c.cap = some k) (h0 : raw ≠ 0) (h1 : raw ≠ c.serial) : release c raw e = c := by
  simp [release, hc, h0, h1]

theorem release_read_only {D : Type} (c : Ctl D) (e : D → Option D) (k : Capture)
    (hc : c.cap = some k) (he : c.editable = false) : release c 0 e = cancel c := by
  simp [release, hc, he]

theorem release_stale_generation {D : Type} (c : Ctl D) (e : D → Option D) (k : Capture)
    (hc : c.cap = some k) (he : c.editable = true) (hne : k.key.gen ≠ c.s.hist.gen) :
    release c 0 e = cancel c := by
  simp [release, hc, he, hne]

theorem release_rejected_edit {D : Type} (c : Ctl D) (e : D → Option D) (k : Capture)
    (hc : c.cap = some k) (he : c.editable = true) (h1 : k.key.sess = c.s.sessEpoch)
    (h2 : k.key.gen = c.s.hist.gen) (h3 : k.key.cat = c.s.catEpoch) (h4 : k.serial = c.serial)
    (hn : e c.s.hist.cur = none) : release c 0 e = c := by
  simp [release, hc, he, h1, h2, h3, h4, hn]

/-! ## Overlay revision -/

/-- The overlay revision advances exactly once for every publication or cancellation. -/
theorem revision_monotone {D : Type} (c c' : Ctl D) (tok : Nat) (e : D → D)
    (h : complete c tok e = some c') : c.rev < c'.rev := by
  obtain ⟨_, _, hr⟩ := complete_publishes c c' tok e h
  omega

end Emaki.DiagramInput
