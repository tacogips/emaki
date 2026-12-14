/-
  Command.lean: the mathematical contract of `odin/diagram_command` (command.rs `apply_ops`,
  `undo`, `redo`, camera commands, catalog replacement; design.md "Proof and replay obligations").

  State. A session is (history, catalog, camera, index): `h` is the `diagram_edit` history
  (current document, undo and redo stacks top first, generation), `cat` the borrowed catalog,
  `cam` the camera, `ix` the spatial index of the prepared default scene. The Odin code builds
  the index from the candidate revision *before* publishing (`prepare`), and `commit` only
  transfers pointers. The model keeps that split: `idx : Cat → D → Ix` is the (abstract, total)
  scene builder, and a failed preparation is an explicit `Fail.prep` value that publishes
  nothing.

  Scope. Documents, catalogs, cameras and indexes are abstract types; the ten reducer
  operations, geometry and JSON are not modelled (native tests cover them). What is proved:
  * `coh`: the index always equals the builder applied to the current catalog and document, on
    every state reachable through any sequence of commands (`reach_coh`);
  * a failed batch, undo, redo or reload publishes the original state (`publish`), so the redo
    stack survives; an empty batch is the identity;
  * a successful nonempty batch pushes exactly one undo entry, clears redo and takes the next
    generation; undo after a batch restores the document, the index and the catalog;
  * camera commands change the camera only (history, generation, catalog and index are equal);
  * catalog replacement keeps document and both stacks, takes the next generation and rebuilds
    the index for the new catalog;
  * preflight reports the least invalid position (`firstBad_spec`), the order in which the
    wire decoder checks `ops[i]` before `ops[j]` for `i < j`.

  NOT covered: ownership, allocator behaviour, floating point, the correspondence between this
  model and the Odin code (checked by tests, the Quint model and the replay driver).

  No `sorry`, no `admit`, no `axiom`.
-/

namespace Emaki.DiagramCommand

/-! ## State -/

structure Hist (D : Type) where
  cur : D
  undo : List D
  redo : List D
  gen : Nat

structure St (D Cat Cam Ix : Type) where
  h : Hist D
  cat : Cat
  cam : Cam
  ix : Ix

/-- Failures that publish nothing. -/
inductive Fail where
  | prep
  | exhausted

/-- History step outcome: nothing to do is not a failure and not a change. -/
inductive Hres (S : Type) where
  | unavailable
  | exhausted
  | prep
  | done (s : S)

/-- The index describes the current catalog and document. -/
def coh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (s : St D Cat Cam Ix) : Prop :=
  s.ix = idx s.cat s.h.cur

/-- The state a caller observes: the new state on success, the original on any failure. -/
def publish {S : Type} (r : Except Fail S) (s : S) : S :=
  match r with
  | Except.ok s' => s'
  | Except.error _ => s

/-! ## Transitions -/

def initSt {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (cat : Cat) (cam0 : Cam) (d : D) :
    St D Cat Cam Ix :=
  { h := { cur := d, undo := [], redo := [], gen := 1 }, cat := cat, cam := cam0, ix := idx cat d }

/-- Camera commands: the camera and nothing else. -/
def setCamera {D Cat Cam Ix : Type} (s : St D Cat Cam Ix) (k : Cam) : St D Cat Cam Ix :=
  { s with cam := k }

/-- A nonempty batch whose private work produced `r` (`none`: preparation failed, for example
the scene could not be built). One undo entry, redo cleared, next generation, index rebuilt
for the new document. -/
def batchStep {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s : St D Cat Cam Ix) (r : Option D) : Except Fail (St D Cat Cam Ix) :=
  match r with
  | none => Except.error Fail.prep
  | some d =>
      if s.h.gen < maxGen then
        Except.ok
          { h := { cur := d, undo := s.h.cur :: s.h.undo, redo := [], gen := s.h.gen + 1 },
            cat := s.cat, cam := s.cam, ix := idx s.cat d }
      else Except.error Fail.exhausted

/-- The empty batch is not a revision. -/
def batchEmpty {S : Type} (s : S) : Except Fail S := Except.ok s

def undoStep {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s : St D Cat Cam Ix) : Hres (St D Cat Cam Ix) :=
  match s.h.undo with
  | [] => Hres.unavailable
  | p :: rest =>
      if s.h.gen < maxGen then
        Hres.done
          { h := { cur := p, undo := rest, redo := s.h.cur :: s.h.redo, gen := s.h.gen + 1 },
            cat := s.cat, cam := s.cam, ix := idx s.cat p }
      else Hres.exhausted

def redoStep {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s : St D Cat Cam Ix) : Hres (St D Cat Cam Ix) :=
  match s.h.redo with
  | [] => Hres.unavailable
  | n :: rest =>
      if s.h.gen < maxGen then
        Hres.done
          { h := { cur := n, undo := s.h.cur :: s.h.undo, redo := rest, gen := s.h.gen + 1 },
            cat := s.cat, cam := s.cam, ix := idx s.cat n }
      else Hres.exhausted

/-- Catalog replacement: `ok` is whether the index for `c'` could be prepared. -/
def reloadStep {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s : St D Cat Cam Ix) (c' : Cat) (ok : Bool) : Except Fail (St D Cat Cam Ix) :=
  match ok with
  | false => Except.error Fail.prep
  | true =>
      if s.h.gen < maxGen then
        Except.ok
          { h := { cur := s.h.cur, undo := s.h.undo, redo := s.h.redo, gen := s.h.gen + 1 },
            cat := c', cam := s.cam, ix := idx c' s.h.cur }
      else Except.error Fail.exhausted

/-! ## Atomicity -/

theorem publish_error {S : Type} (e : Fail) (s : S) : publish (Except.error e) s = s := rfl

theorem publish_ok {S : Type} (s' s : S) : publish (Except.ok s') s = s' := rfl

/-- Every failed batch leaves the observed state, redo stack included, exactly as it was. -/
theorem batch_failure_atomic {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s : St D Cat Cam Ix) (r : Option D) (e : Fail)
    (hr : batchStep idx maxGen s r = Except.error e) :
    publish (batchStep idx maxGen s r) s = s := by
  rw [hr]
  rfl

theorem reload_failure_atomic {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s : St D Cat Cam Ix) (c' : Cat) (ok : Bool) (e : Fail)
    (hr : reloadStep idx maxGen s c' ok = Except.error e) :
    publish (reloadStep idx maxGen s c' ok) s = s := by
  rw [hr]
  rfl

theorem batch_empty_identity {S : Type} (s : S) : publish (batchEmpty s) s = s := rfl

/-- Unavailable undo/redo and exhaustion publish nothing: only `done` carries a state. -/
theorem undo_unavailable {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s : St D Cat Cam Ix) (he : s.h.undo = []) : undoStep idx maxGen s = Hres.unavailable := by
  simp [undoStep, he]

theorem redo_unavailable {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s : St D Cat Cam Ix) (he : s.h.redo = []) : redoStep idx maxGen s = Hres.unavailable := by
  simp [redoStep, he]

/-! ## Batch success -/

/-- A successful batch: one more undo entry holding the old document, empty redo, the next
generation, and the same catalog and camera. -/
theorem batch_ok {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s s' : St D Cat Cam Ix) (r : Option D)
    (hr : batchStep idx maxGen s r = Except.ok s') :
    s'.h.undo = s.h.cur :: s.h.undo ∧ s'.h.redo = [] ∧ s'.h.gen = s.h.gen + 1 ∧
      s.h.gen < maxGen ∧ s'.cat = s.cat ∧ s'.cam = s.cam ∧ s'.ix = idx s.cat s'.h.cur := by
  cases r with
  | none => simp [batchStep] at hr
  | some d =>
      by_cases hg : s.h.gen < maxGen
      · simp [batchStep, hg] at hr
        subst hr
        simp [hg]
      · simp [batchStep, hg] at hr

theorem batch_undo_depth {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s s' : St D Cat Cam Ix) (r : Option D)
    (hr : batchStep idx maxGen s r = Except.ok s') :
    s'.h.undo.length = s.h.undo.length + 1 := by
  obtain ⟨hu, _, _, _, _, _, _⟩ := batch_ok idx maxGen s s' r hr
  rw [hu]
  simp

/-- A changing history step issues a strictly newer generation: tokens are never reused. -/
theorem undo_gen_fresh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s u : St D Cat Cam Ix) (hu : undoStep idx maxGen s = Hres.done u) : s.h.gen < u.h.gen := by
  unfold undoStep at hu
  cases hh : s.h.undo with
  | nil => rw [hh] at hu; simp at hu
  | cons p rest =>
      rw [hh] at hu
      by_cases hg : s.h.gen < maxGen
      · simp [hg] at hu
        subst hu
        simp
      · simp [hg] at hu

theorem redo_gen_fresh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s r : St D Cat Cam Ix) (hr : redoStep idx maxGen s = Hres.done r) : s.h.gen < r.h.gen := by
  unfold redoStep at hr
  cases hh : s.h.redo with
  | nil => rw [hh] at hr; simp at hr
  | cons n rest =>
      rw [hh] at hr
      by_cases hg : s.h.gen < maxGen
      · simp [hg] at hr
        subst hr
        simp
      · simp [hg] at hr

/-- Undo right after a batch restores the previous document, catalog, index and undo stack. -/
theorem undo_after_batch {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s s' u : St D Cat Cam Ix) (r : Option D) (hs : coh idx s)
    (hb : batchStep idx maxGen s r = Except.ok s')
    (hu : undoStep idx maxGen s' = Hres.done u) :
    u.h.cur = s.h.cur ∧ u.h.undo = s.h.undo ∧ u.cat = s.cat ∧ u.ix = s.ix ∧
      u.h.redo = [s'.h.cur] := by
  obtain ⟨h1, h2, _, _, h4, _, _⟩ := batch_ok idx maxGen s s' r hb
  unfold undoStep at hu
  cases hh : s'.h.undo with
  | nil => rw [h1] at hh; simp at hh
  | cons p rest =>
      rw [hh] at hu
      by_cases hg : s'.h.gen < maxGen
      · simp [hg] at hu
        subst hu
        rw [h1] at hh
        simp at hh
        obtain ⟨hp, hrest⟩ := hh
        subst hp
        subst hrest
        refine ⟨rfl, rfl, h4, ?_, ?_⟩
        · show idx s'.cat s.h.cur = s.ix
          rw [h4]
          exact hs.symm
        · simp [h2]
      · simp [hg] at hu

/-! ## History steps: shape, redo after undo, history flags -/

/-- What a successful undo did: popped `p` from the undo stack, pushed the old document on the
redo stack, took the next generation and rebuilt the index for `p`. -/
theorem undo_done_shape {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s u : St D Cat Cam Ix) (hu : undoStep idx maxGen s = Hres.done u) :
    ∃ (p : D) (rest : List D), s.h.undo = p :: rest ∧ s.h.gen < maxGen ∧ u.h.cur = p ∧
      u.h.undo = rest ∧ u.h.redo = s.h.cur :: s.h.redo ∧ u.h.gen = s.h.gen + 1 ∧
      u.cat = s.cat ∧ u.cam = s.cam ∧ u.ix = idx s.cat p := by
  unfold undoStep at hu
  cases hh : s.h.undo with
  | nil => rw [hh] at hu; simp at hu
  | cons p rest =>
      rw [hh] at hu
      by_cases hg : s.h.gen < maxGen
      · simp [hg] at hu
        subst hu
        first
          | exact ⟨p, rest, hh, hg, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
          | exact ⟨p, rest, rfl, hg, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp [hg] at hu

/-- What a successful redo did: popped `n` from the redo stack, pushed the old document on the
undo stack, took the next generation and rebuilt the index for `n`. -/
theorem redo_done_shape {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s r : St D Cat Cam Ix) (hr : redoStep idx maxGen s = Hres.done r) :
    ∃ (n : D) (rest : List D), s.h.redo = n :: rest ∧ s.h.gen < maxGen ∧ r.h.cur = n ∧
      r.h.undo = s.h.cur :: s.h.undo ∧ r.h.redo = rest ∧ r.h.gen = s.h.gen + 1 ∧
      r.cat = s.cat ∧ r.cam = s.cam ∧ r.ix = idx s.cat n := by
  unfold redoStep at hr
  cases hh : s.h.redo with
  | nil => rw [hh] at hr; simp at hr
  | cons n rest =>
      rw [hh] at hr
      by_cases hg : s.h.gen < maxGen
      · simp [hg] at hr
        subst hr
        first
          | exact ⟨n, rest, hh, hg, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
          | exact ⟨n, rest, rfl, hg, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp [hg] at hr

/-- Undo followed by redo restores the document, both stacks, the catalog, the camera and the
index; only the generation moves (it is two newer, see `undo_gen_fresh`/`redo_gen_fresh`). -/
theorem redo_after_undo {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s u r : St D Cat Cam Ix) (hs : coh idx s)
    (hu : undoStep idx maxGen s = Hres.done u)
    (hr : redoStep idx maxGen u = Hres.done r) :
    r.h.cur = s.h.cur ∧ r.h.undo = s.h.undo ∧ r.h.redo = s.h.redo ∧ r.cat = s.cat ∧
      r.cam = s.cam ∧ r.ix = s.ix ∧ r.h.gen = s.h.gen + 2 := by
  obtain ⟨p, rest, h1, _, c1, u1, r1, g1, cat1, cam1, _⟩ := undo_done_shape idx maxGen s u hu
  obtain ⟨n, rest', h2, _, c2, u2, r2, g2, cat2, cam2, ix2⟩ := redo_done_shape idx maxGen u r hr
  rw [r1] at h2
  obtain ⟨hn1, hn2⟩ := List.cons.inj h2
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · exact c2.trans hn1.symm
  · rw [u2, c1, u1, h1]
  · exact r2.trans hn2.symm
  · exact cat2.trans cat1
  · exact cam2.trans cam1
  · rw [ix2, cat1, ← hn1]
    exact (show s.ix = idx s.cat s.h.cur from hs).symm
  · omega

/-- The flags the caller sees: whether a stack is nonempty. -/
def canUndo {D Cat Cam Ix : Type} (s : St D Cat Cam Ix) : Prop := s.h.undo ≠ []

def canRedo {D Cat Cam Ix : Type} (s : St D Cat Cam Ix) : Prop := s.h.redo ≠ []

/-- After a successful batch, undo is available and redo is not. -/
theorem batch_flags {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s s' : St D Cat Cam Ix) (r : Option D)
    (hb : batchStep idx maxGen s r = Except.ok s') : canUndo s' ∧ ¬ canRedo s' := by
  obtain ⟨h1, h2, _⟩ := batch_ok idx maxGen s s' r hb
  simp [canUndo, canRedo, h1, h2]

/-- After a successful undo, redo is available; undo is available iff an older entry is left. -/
theorem undo_flags {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s u : St D Cat Cam Ix) (hu : undoStep idx maxGen s = Hres.done u) :
    canRedo u ∧ (canUndo u ↔ s.h.undo.tail ≠ []) := by
  obtain ⟨p, rest, h1, _, _, u1, r1, _⟩ := undo_done_shape idx maxGen s u hu
  refine ⟨?_, ?_⟩
  · simp [canRedo, r1]
  · simp [canUndo, u1, h1]

/-- After a successful redo, undo is available; redo is available iff a newer entry is left. -/
theorem redo_flags {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s r : St D Cat Cam Ix) (hr : redoStep idx maxGen s = Hres.done r) :
    canUndo r ∧ (canRedo r ↔ s.h.redo.tail ≠ []) := by
  obtain ⟨n, rest, h1, _, _, u1, r1, _⟩ := redo_done_shape idx maxGen s r hr
  refine ⟨?_, ?_⟩
  · simp [canUndo, u1]
  · simp [canRedo, r1, h1]

theorem camera_flags {D Cat Cam Ix : Type} (s : St D Cat Cam Ix) (k : Cam) :
    (canUndo (setCamera s k) ↔ canUndo s) ∧ (canRedo (setCamera s k) ↔ canRedo s) :=
  ⟨Iff.rfl, Iff.rfl⟩

/-! ## Camera -/

theorem camera_only {D Cat Cam Ix : Type} (s : St D Cat Cam Ix) (k : Cam) :
    (setCamera s k).h.cur = s.h.cur ∧ (setCamera s k).h.undo = s.h.undo ∧
      (setCamera s k).h.redo = s.h.redo ∧ (setCamera s k).h.gen = s.h.gen ∧
      (setCamera s k).cat = s.cat ∧ (setCamera s k).ix = s.ix ∧ (setCamera s k).cam = k :=
  ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

/-! ## Catalog replacement -/

theorem reload_ok {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s s' : St D Cat Cam Ix) (c' : Cat) (ok : Bool)
    (hr : reloadStep idx maxGen s c' ok = Except.ok s') :
    s'.h.cur = s.h.cur ∧ s'.h.undo = s.h.undo ∧ s'.h.redo = s.h.redo ∧
      s'.h.gen = s.h.gen + 1 ∧ s.h.gen < maxGen ∧ s'.cat = c' ∧ s'.cam = s.cam ∧
      s'.ix = idx c' s.h.cur := by
  cases ok with
  | false => simp [reloadStep] at hr
  | true =>
      by_cases hg : s.h.gen < maxGen
      · simp [reloadStep, hg] at hr
        subst hr
        simp [hg]
      · simp [reloadStep, hg] at hr

/-- Catalog replacement keeps both flags. -/
theorem reload_flags {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s s' : St D Cat Cam Ix) (c' : Cat) (ok : Bool)
    (hr : reloadStep idx maxGen s c' ok = Except.ok s') :
    (canUndo s' ↔ canUndo s) ∧ (canRedo s' ↔ canRedo s) := by
  obtain ⟨_, h2, h3, _⟩ := reload_ok idx maxGen s s' c' ok hr
  simp [canUndo, canRedo, h2, h3]

/-! ## Index coherence of every reachable state -/

theorem init_coh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (cat : Cat) (cam0 : Cam) (d : D) :
    coh idx (initSt idx cat cam0 d) := rfl

theorem camera_coh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (s : St D Cat Cam Ix) (k : Cam)
    (h : coh idx s) : coh idx (setCamera s k) := h

theorem batch_coh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s s' : St D Cat Cam Ix) (r : Option D)
    (hr : batchStep idx maxGen s r = Except.ok s') : coh idx s' := by
  obtain ⟨_, _, _, _, h4, _, h7⟩ := batch_ok idx maxGen s s' r hr
  unfold coh
  rw [h7, h4]

theorem reload_coh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s s' : St D Cat Cam Ix) (c' : Cat) (ok : Bool)
    (hr : reloadStep idx maxGen s c' ok = Except.ok s') : coh idx s' := by
  obtain ⟨h1, _, _, _, _, h6, _, h8⟩ := reload_ok idx maxGen s s' c' ok hr
  unfold coh
  rw [h8, h6, h1]

theorem undo_coh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s u : St D Cat Cam Ix) (hu : undoStep idx maxGen s = Hres.done u) : coh idx u := by
  unfold undoStep at hu
  cases hh : s.h.undo with
  | nil => rw [hh] at hu; simp at hu
  | cons p rest =>
      rw [hh] at hu
      by_cases hg : s.h.gen < maxGen
      · simp [hg] at hu
        subst hu
        unfold coh
        rfl
      · simp [hg] at hu

theorem redo_coh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat)
    (s r : St D Cat Cam Ix) (hr : redoStep idx maxGen s = Hres.done r) : coh idx r := by
  unfold redoStep at hr
  cases hh : s.h.redo with
  | nil => rw [hh] at hr; simp at hr
  | cons n rest =>
      rw [hh] at hr
      by_cases hg : s.h.gen < maxGen
      · simp [hg] at hr
        subst hr
        unfold coh
        rfl
      · simp [hg] at hr

/-- States reachable by successful commands. Failed commands are not constructors: they publish
the original state (`publish_error`), which is already reachable. -/
inductive Reach {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat) (cat0 : Cat)
    (cam0 : Cam) : St D Cat Cam Ix → Prop where
  | init (d : D) : Reach idx maxGen cat0 cam0 (initSt idx cat0 cam0 d)
  | camera (s : St D Cat Cam Ix) (k : Cam) :
      Reach idx maxGen cat0 cam0 s → Reach idx maxGen cat0 cam0 (setCamera s k)
  | batch (s s' : St D Cat Cam Ix) (r : Option D) :
      Reach idx maxGen cat0 cam0 s → batchStep idx maxGen s r = Except.ok s' →
        Reach idx maxGen cat0 cam0 s'
  | undo (s u : St D Cat Cam Ix) :
      Reach idx maxGen cat0 cam0 s → undoStep idx maxGen s = Hres.done u →
        Reach idx maxGen cat0 cam0 u
  | redo (s r : St D Cat Cam Ix) :
      Reach idx maxGen cat0 cam0 s → redoStep idx maxGen s = Hres.done r →
        Reach idx maxGen cat0 cam0 r
  | reload (s s' : St D Cat Cam Ix) (c' : Cat) (ok : Bool) :
      Reach idx maxGen cat0 cam0 s → reloadStep idx maxGen s c' ok = Except.ok s' →
        Reach idx maxGen cat0 cam0 s'

/-- After any sequence of commands the spatial index is the one of the current catalog and
document. -/
theorem reach_coh {D Cat Cam Ix : Type} (idx : Cat → D → Ix) (maxGen : Nat) (cat0 : Cat)
    (cam0 : Cam) (s : St D Cat Cam Ix) (h : Reach idx maxGen cat0 cam0 s) : coh idx s := by
  induction h with
  | init d => exact init_coh idx cat0 cam0 d
  | camera s k _ ih => exact camera_coh idx s k ih
  | batch s s' r _ hb _ => exact batch_coh idx maxGen s s' r hb
  | undo s u _ hu _ => exact undo_coh idx maxGen s u hu
  | redo s r _ hr _ => exact redo_coh idx maxGen s r hr
  | reload s s' c' ok _ hr _ => exact reload_coh idx maxGen s s' c' ok hr

/-! ## Preflight: least invalid position -/

/-- First index (offset by `i`) whose validity flag is false. -/
def firstBad : Nat → List Bool → Option Nat
  | _, [] => none
  | i, true :: t => firstBad (i + 1) t
  | i, false :: _ => some i

/-- A reported position follows a valid prefix and names an invalid entry; nothing earlier
is invalid, so a decoder checking in order reports the least invalid position. -/
theorem firstBad_spec : ∀ (l : List Bool) (i r : Nat), firstBad i l = some r →
    ∃ (p rest : List Bool), l = p ++ false :: rest ∧ (∀ b, b ∈ p → b = true) ∧
      r = i + p.length
  | [], i, r, h => by simp [firstBad] at h
  | true :: t, i, r, h => by
      have h' : firstBad (i + 1) t = some r := by simpa [firstBad] using h
      obtain ⟨p, rest, hl, hall, hr⟩ := firstBad_spec t (i + 1) r h'
      refine ⟨true :: p, rest, by simp [hl], ?_, ?_⟩
      · intro b hb
        rcases List.mem_cons.mp hb with h1 | h1
        · exact h1
        · exact hall b h1
      · simp only [List.length_cons]
        omega
  | false :: t, i, r, h => by
      refine ⟨[], t, by simp, by simp, ?_⟩
      simp [firstBad] at h
      simp only [List.length_nil]
      omega

/-- No invalid entry: no position is reported. -/
theorem firstBad_none : ∀ (l : List Bool) (i : Nat), (∀ b, b ∈ l → b = true) →
    firstBad i l = none
  | [], _, _ => by simp [firstBad]
  | true :: t, i, h => by
      have h' : ∀ b, b ∈ t → b = true := fun b hb => h b (List.mem_cons_of_mem _ hb)
      simp [firstBad, firstBad_none t (i + 1) h']
  | false :: t, i, h => by
      have := h false (by simp)
      simp at this

end Emaki.DiagramCommand
