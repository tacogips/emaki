/-
  Shared.lean: the mathematical contract of `execute_json_borrowed` (shared_design.md "Proof and
  replay obligations"). Additive to `Command.lean`; it does not modify it.

  Observable state. At every serialized call boundary the window-owned state is
  `X = (cur, undo, redo, gen, cat, cam)`: current revision, ordered undo and redo chains, edit
  generation, catalog identity and camera. This is the only persistent state: the spatial index
  is *not* part of it. A borrowed call *enriches* `X` with the index `ix = idx cat cur` built
  from whatever revision is current at entry (`enrich`) and forgets it at exit (`project`).

  Proved (all steps are total functions on abstract types; no `sorry`, no `admit`, no `axiom`):
  * `project_enrich`: projection after enrichment is the identity;
  * `entry_coherent`, `entry_after_input`: the entry index is coherent with the current
    revision after *any* intervening change of `X` by the controller (any function `X → X`),
    and `entry_ignores_history` shows it depends on catalog and current revision only;
  * `borrowed_failure`, `borrowed_lift`: a failed entry or preparation projects to the original
    `X` (redo, camera, generation included); a lifted step publishes exactly `publish (step x) x`;
  * `liftE_coh`, `liftE_project`: every successful enriched step is coherent and projects to the
    plain step, so the proofs below about `X` describe the bridge;
  * `batchX_ok`: one more undo entry holding the old revision, redo emptied, generation + 1,
    catalog and camera preserved (a nonempty batch with zero touches still counts);
  * `undoX_done_shape`, `redoX_done_shape`, `undoX_gen_fresh`, `redoX_gen_fresh`: a history step
    moves exactly one entry between the stacks, takes the next generation and preserves catalog
    and camera;
  * `redo_after_undo`, `undo_after_batch`: cross-caller restoration. Controller and JSON
    callers use the same reducer transitions (an accepted input batch is a reducer outcome and
    controller undo/redo is `edit.undo`/`edit.redo`), so alternating them obeys these laws,
    restoring document, both chains, catalog and camera modulo two generations;
  * flags reflect the resulting stack depths; camera steps change the camera alone.

  NOT covered (native tests, the Quint model `shared.qnt` and the replay driver cover them):
  pointer lifetime and address stability, geometry, allocation behaviour and failure injection,
  the JSON codec, and the correspondence between this model and the Odin code. The transition
  laws repeat those of `Command.lean` on the smaller state `X` rather than importing them so
  that this file checks on its own.
-/

namespace Emaki.DiagramShared

/-! ## State -/

structure X (D K C : Type) where
  cur : D
  undo : List D
  redo : List D
  gen : Nat
  cat : K
  cam : C

/-- `X` extended with the per-call scene index. -/
structure Xe (D K C Ix : Type) where
  x : X D K C
  ix : Ix

inductive Fail where
  | prep
  | exhausted

inductive Hres (S : Type) where
  | unavailable
  | exhausted
  | prep
  | done (s : S)

/-- Entry: index of the revision current *now* with the borrowed catalog. -/
def enrich {D K C Ix : Type} (idx : K → D → Ix) (x : X D K C) : Xe D K C Ix :=
  { x := x, ix := idx x.cat x.cur }

/-- Exit: the entry scene dies; only `X` remains. -/
def project {D K C Ix : Type} (e : Xe D K C Ix) : X D K C := e.x

def coh {D K C Ix : Type} (idx : K → D → Ix) (e : Xe D K C Ix) : Prop :=
  e.ix = idx e.x.cat e.x.cur

def publish {S : Type} (r : Except Fail S) (s : S) : S :=
  match r with
  | Except.ok s' => s'
  | Except.error _ => s

/-- A plain step on `X` made into a step on the enriched state: the successor index is rebuilt
for the successor revision (the candidate scene prepared before publication). -/
def liftE {D K C Ix : Type} (idx : K → D → Ix) (r : Except Fail (X D K C)) :
    Except Fail (Xe D K C Ix) :=
  match r with
  | Except.ok x => Except.ok (enrich idx x)
  | Except.error e => Except.error e

/-- One borrowed call: enrich, run, publish the result or the entry state, project. -/
def borrowed {D K C Ix : Type} (idx : K → D → Ix) (x : X D K C)
    (run : Xe D K C Ix → Except Fail (Xe D K C Ix)) : X D K C :=
  project (publish (run (enrich idx x)) (enrich idx x))

/-! ## Entry and exit -/

theorem project_enrich {D K C Ix : Type} (idx : K → D → Ix) (x : X D K C) :
    project (enrich idx x) = x := rfl

theorem entry_coherent {D K C Ix : Type} (idx : K → D → Ix) (x : X D K C) :
    coh idx (enrich idx x) := rfl

/-- Whatever the controller did between two calls (`f` is any change of `X`), the next entry
index describes the resulting revision. -/
theorem entry_after_input {D K C Ix : Type} (idx : K → D → Ix) (f : X D K C → X D K C)
    (x : X D K C) : coh idx (enrich idx (f x)) := rfl

/-- The entry index carries no history: equal catalog and current revision, equal index. -/
theorem entry_ignores_history {D K C Ix : Type} (idx : K → D → Ix) (x y : X D K C)
    (hc : x.cat = y.cat) (hd : x.cur = y.cur) : (enrich idx x).ix = (enrich idx y).ix := by
  simp [enrich, hc, hd]

theorem borrowed_failure {D K C Ix : Type} (idx : K → D → Ix) (x : X D K C)
    (run : Xe D K C Ix → Except Fail (Xe D K C Ix)) (e : Fail)
    (h : run (enrich idx x) = Except.error e) : borrowed idx x run = x := by
  unfold borrowed
  rw [h]
  rfl

theorem borrowed_success {D K C Ix : Type} (idx : K → D → Ix) (x : X D K C)
    (run : Xe D K C Ix → Except Fail (Xe D K C Ix)) (e' : Xe D K C Ix)
    (h : run (enrich idx x) = Except.ok e') : borrowed idx x run = e'.x := by
  unfold borrowed
  rw [h]
  rfl

/-- A borrowed call that runs a plain step publishes `publish (step x) x`: the step on success,
the entry state on any failure. -/
theorem borrowed_lift {D K C Ix : Type} (idx : K → D → Ix)
    (step : X D K C → Except Fail (X D K C)) (x : X D K C) :
    borrowed idx x (fun e => liftE idx (step e.x)) = publish (step x) x := by
  show project (publish (liftE idx (step x)) (enrich idx x)) = publish (step x) x
  cases h : step x <;> rfl

theorem liftE_coh {D K C Ix : Type} (idx : K → D → Ix) (r : Except Fail (X D K C))
    (e' : Xe D K C Ix) (h : liftE idx r = Except.ok e') : coh idx e' := by
  cases r with
  | error e => simp [liftE] at h
  | ok x =>
      simp [liftE] at h
      subst h
      rfl

theorem liftE_project {D K C Ix : Type} (idx : K → D → Ix) (r : Except Fail (X D K C))
    (e' : Xe D K C Ix) (h : liftE idx r = Except.ok e') : r = Except.ok e'.x := by
  cases r with
  | error e => simp [liftE] at h
  | ok x =>
      simp [liftE] at h
      subst h
      rfl

/-! ## Transitions on the observable state -/

/-- A nonempty batch (from JSON or accepted from the controller) whose private work produced
`r` (`none`: preparation failed, for example the candidate scene could not be built). -/
def batchX {D K C : Type} (maxGen : Nat) (x : X D K C) (r : Option D) :
    Except Fail (X D K C) :=
  match r with
  | none => Except.error Fail.prep
  | some d =>
      if x.gen < maxGen then
        Except.ok { x with cur := d, undo := x.cur :: x.undo, redo := [], gen := x.gen + 1 }
      else Except.error Fail.exhausted

/-- Undo; `pr` is whether the target scene could be prepared. -/
def undoX {D K C : Type} (maxGen : Nat) (pr : Bool) (x : X D K C) : Hres (X D K C) :=
  match x.undo with
  | [] => Hres.unavailable
  | p :: rest =>
      if x.gen < maxGen then
        match pr with
        | true =>
            Hres.done { x with cur := p, undo := rest, redo := x.cur :: x.redo, gen := x.gen + 1 }
        | false => Hres.prep
      else Hres.exhausted

def redoX {D K C : Type} (maxGen : Nat) (pr : Bool) (x : X D K C) : Hres (X D K C) :=
  match x.redo with
  | [] => Hres.unavailable
  | n :: rest =>
      if x.gen < maxGen then
        match pr with
        | true =>
            Hres.done { x with cur := n, undo := x.cur :: x.undo, redo := rest, gen := x.gen + 1 }
        | false => Hres.prep
      else Hres.exhausted

/-- Camera success: the camera alone. -/
def camX {D K C : Type} (x : X D K C) (k : C) : X D K C := { x with cam := k }

theorem camera_only {D K C : Type} (x : X D K C) (k : C) :
    (camX x k).cur = x.cur ∧ (camX x k).undo = x.undo ∧ (camX x k).redo = x.redo ∧
      (camX x k).gen = x.gen ∧ (camX x k).cat = x.cat ∧ (camX x k).cam = k :=
  ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem undo_unavailable {D K C : Type} (maxGen : Nat) (pr : Bool) (x : X D K C)
    (he : x.undo = []) : undoX maxGen pr x = Hres.unavailable := by
  simp [undoX, he]

theorem redo_unavailable {D K C : Type} (maxGen : Nat) (pr : Bool) (x : X D K C)
    (he : x.redo = []) : redoX maxGen pr x = Hres.unavailable := by
  simp [redoX, he]

/-! ## Batch success -/

theorem batchX_ok {D K C : Type} (maxGen : Nat) (x x' : X D K C) (r : Option D)
    (h : batchX maxGen x r = Except.ok x') :
    x'.undo = x.cur :: x.undo ∧ x'.redo = [] ∧ x'.gen = x.gen + 1 ∧ x.gen < maxGen ∧
      x'.cat = x.cat ∧ x'.cam = x.cam := by
  cases r with
  | none => simp [batchX] at h
  | some d =>
      by_cases hg : x.gen < maxGen
      · simp [batchX, hg] at h
        subst h
        simp [hg]
      · simp [batchX, hg] at h

/-- A failed batch publishes the entry state, redo chain included. -/
theorem batch_failure_atomic {D K C : Type} (maxGen : Nat) (x : X D K C) (r : Option D)
    (e : Fail) (h : batchX maxGen x r = Except.error e) :
    publish (batchX maxGen x r) x = x := by
  rw [h]
  rfl

/-! ## History steps -/

theorem undoX_done_shape {D K C : Type} (maxGen : Nat) (pr : Bool) (x u : X D K C)
    (hu : undoX maxGen pr x = Hres.done u) :
    ∃ (p : D) (rest : List D), x.undo = p :: rest ∧ x.gen < maxGen ∧ u.cur = p ∧
      u.undo = rest ∧ u.redo = x.cur :: x.redo ∧ u.gen = x.gen + 1 ∧
      u.cat = x.cat ∧ u.cam = x.cam := by
  unfold undoX at hu
  cases hh : x.undo with
  | nil => rw [hh] at hu; simp at hu
  | cons p rest =>
      rw [hh] at hu
      by_cases hg : x.gen < maxGen
      · cases pr with
        | false => simp [hg] at hu
        | true =>
            simp [hg] at hu
            subst hu
            first
              | exact ⟨p, rest, hh, hg, rfl, rfl, rfl, rfl, rfl, rfl⟩
              | exact ⟨p, rest, rfl, hg, rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp [hg] at hu

theorem redoX_done_shape {D K C : Type} (maxGen : Nat) (pr : Bool) (x r : X D K C)
    (hr : redoX maxGen pr x = Hres.done r) :
    ∃ (n : D) (rest : List D), x.redo = n :: rest ∧ x.gen < maxGen ∧ r.cur = n ∧
      r.undo = x.cur :: x.undo ∧ r.redo = rest ∧ r.gen = x.gen + 1 ∧
      r.cat = x.cat ∧ r.cam = x.cam := by
  unfold redoX at hr
  cases hh : x.redo with
  | nil => rw [hh] at hr; simp at hr
  | cons n rest =>
      rw [hh] at hr
      by_cases hg : x.gen < maxGen
      · cases pr with
        | false => simp [hg] at hr
        | true =>
            simp [hg] at hr
            subst hr
            first
              | exact ⟨n, rest, hh, hg, rfl, rfl, rfl, rfl, rfl, rfl⟩
              | exact ⟨n, rest, rfl, hg, rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp [hg] at hr

/-- A changing history step takes a strictly newer generation: tokens are never reused. -/
theorem undoX_gen_fresh {D K C : Type} (maxGen : Nat) (pr : Bool) (x u : X D K C)
    (hu : undoX maxGen pr x = Hres.done u) : x.gen < u.gen := by
  obtain ⟨_, _, _, _, _, _, _, g, _, _⟩ := undoX_done_shape maxGen pr x u hu
  omega

theorem redoX_gen_fresh {D K C : Type} (maxGen : Nat) (pr : Bool) (x r : X D K C)
    (hr : redoX maxGen pr x = Hres.done r) : x.gen < r.gen := by
  obtain ⟨_, _, _, _, _, _, _, g, _, _⟩ := redoX_done_shape maxGen pr x r hr
  omega

/-! ## Cross-caller restoration -/

/-- Undo by one caller followed by redo by the other restores the revision, both chains, the
catalog and the camera; only the generation moves, two newer. -/
theorem redo_after_undo {D K C : Type} (maxGen : Nat) (p1 p2 : Bool) (x u r : X D K C)
    (hu : undoX maxGen p1 x = Hres.done u) (hr : redoX maxGen p2 u = Hres.done r) :
    r.cur = x.cur ∧ r.undo = x.undo ∧ r.redo = x.redo ∧ r.cat = x.cat ∧ r.cam = x.cam ∧
      r.gen = x.gen + 2 := by
  obtain ⟨p, rest, h1, _, c1, u1, r1, g1, cat1, cam1⟩ := undoX_done_shape maxGen p1 x u hu
  obtain ⟨n, rest', h2, _, c2, u2, r2, g2, cat2, cam2⟩ := redoX_done_shape maxGen p2 u r hr
  rw [r1] at h2
  obtain ⟨hn1, hn2⟩ := List.cons.inj h2
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
  · exact c2.trans hn1.symm
  · rw [u2, c1, u1, h1]
  · exact r2.trans hn2.symm
  · exact cat2.trans cat1
  · exact cam2.trans cam1
  · omega

/-- Undo right after a batch (either caller for each) restores the previous revision, undo
chain, catalog and camera, and leaves the batch result as the only redo entry. -/
theorem undo_after_batch {D K C : Type} (maxGen : Nat) (pr : Bool) (x x' u : X D K C)
    (r : Option D) (hb : batchX maxGen x r = Except.ok x')
    (hu : undoX maxGen pr x' = Hres.done u) :
    u.cur = x.cur ∧ u.undo = x.undo ∧ u.cat = x.cat ∧ u.cam = x.cam ∧ u.redo = [x'.cur] := by
  obtain ⟨b1, b2, _, _, b5, b6⟩ := batchX_ok maxGen x x' r hb
  obtain ⟨p, rest, h1, _, c1, u1, r1, _, cat1, cam1⟩ := undoX_done_shape maxGen pr x' u hu
  rw [b1] at h1
  obtain ⟨hp, hrest⟩ := List.cons.inj h1
  refine ⟨?_, ?_, ?_, ?_, ?_⟩
  · exact c1.trans hp.symm
  · exact u1.trans hrest.symm
  · exact cat1.trans b5
  · exact cam1.trans b6
  · rw [r1, b2]

/-! ## Flags -/

def canUndo {D K C : Type} (x : X D K C) : Prop := x.undo ≠ []

def canRedo {D K C : Type} (x : X D K C) : Prop := x.redo ≠ []

theorem batch_flags {D K C : Type} (maxGen : Nat) (x x' : X D K C) (r : Option D)
    (hb : batchX maxGen x r = Except.ok x') : canUndo x' ∧ ¬ canRedo x' := by
  obtain ⟨h1, h2, _⟩ := batchX_ok maxGen x x' r hb
  simp [canUndo, canRedo, h1, h2]

theorem undo_flags {D K C : Type} (maxGen : Nat) (pr : Bool) (x u : X D K C)
    (hu : undoX maxGen pr x = Hres.done u) :
    canRedo u ∧ (canUndo u ↔ x.undo.tail ≠ []) := by
  obtain ⟨p, rest, h1, _, _, u1, r1, _⟩ := undoX_done_shape maxGen pr x u hu
  refine ⟨?_, ?_⟩
  · simp [canRedo, r1]
  · simp [canUndo, u1, h1]

theorem redo_flags {D K C : Type} (maxGen : Nat) (pr : Bool) (x r : X D K C)
    (hr : redoX maxGen pr x = Hres.done r) :
    canUndo r ∧ (canRedo r ↔ x.redo.tail ≠ []) := by
  obtain ⟨n, rest, h1, _, _, u1, r1, _⟩ := redoX_done_shape maxGen pr x r hr
  refine ⟨?_, ?_⟩
  · simp [canUndo, u1]
  · simp [canRedo, r1, h1]

end Emaki.DiagramShared
