/-
  Commands.lean: the mathematical contract of `odin/window_commands` (design.md "Proof and
  replay"; dispatch.odin).

  Scope. An independent pure transition over the facts the Odin dispatcher decides on:
  the admission fact, the permission fact (`!read_only && lc.editable && ctrl.editable`), the
  decoded command kind (a classification, never text), the outcome of preparation (the bridge
  succeeded: validation, allocation and reply rendering), the current document identity, the
  ordered undo and redo stacks, the bounded generation and the camera.

  `dispatch` is the whole call: unauthorized or failed calls change nothing; an authorized,
  prepared call performs exactly one bridge outcome (`exec`). `Act` adds the window's own
  authorized native commits so that composition with them can be proved.

  Proved (no `sorry`, no `admit`, no new axioms):
  * `deny_unadmitted`        no kind runs without admission (closed, unbound, busy, stale ...);
  * `readonly_excludes_writers`  Apply_Ops, Undo and Redo never run without write permission;
  * `reject_preserves`       a failed preparation (decode, allocation, rendering) is inert;
  * `nonwriter_preserves_doc`  queries, exports and navigation never touch document, history
                             or generation;
  * `publishes_succ`, `no_publish_same`  the generation advances by exactly one iff a nonempty
                             apply or an available history transfer publishes below the bound;
  * `dispatch_gen_bounds`, `at_max_unchanged`  monotone, never above the bound, no wrap;
  * `undo_unavailable`, `redo_unavailable`  unavailable history changes nothing;
  * `fault_independent`      a later host fault never changes the published state;
  * `run_readonly`, `run_gen_bounds`  composition with authorized native commits: with no write
                             permission nothing in the document changes, and generation stays
                             monotone and bounded.

  Assumed, not proved: the Odin decoder agrees with `classOf` (one decode per call, last
  duplicate wins, shared with the bridge), calls are serialized on the main thread, and the
  bridge commit semantics are the ones modelled by `exec`. Not covered: Odin memory safety,
  wire encoding, the controller's selection and gesture rules, display scheduling and GPU
  behavior; these are exercised by the real-host tests and the Quint replay.
-/

namespace Emaki.WindowCommands

inductive Kind where
  | nothing
  | applyOps
  | undo
  | redo
  | setCamera
  | zoomAt
  | fit
  | listShapes
  | outline
  | getElement
  | exportSvg
  | exportJsonl

inductive Class where
  | deny
  | read
  | exp
  | nav
  | write

def classOf : Kind → Class
  | .nothing => .deny
  | .applyOps => .write
  | .undo => .write
  | .redo => .write
  | .setCamera => .nav
  | .zoomAt => .nav
  | .fit => .nav
  | .listShapes => .read
  | .outline => .read
  | .getElement => .read
  | .exportSvg => .exp
  | .exportJsonl => .exp

def permit : Class → Bool → Bool
  | .deny, _ => false
  | .write, mw => mw
  | .read, _ => true
  | .exp, _ => true
  | .nav, _ => true

structure Facts where
  admitted : Bool
  mayWrite : Bool

structure Prep where
  ok : Bool
  nonempty : Bool
  cand : Nat
  cam : Nat

structure W where
  cur : Nat
  undo : List Nat
  redo : List Nat
  gen : Nat
  cam : Nat

def authorized (f : Facts) (k : Kind) : Bool :=
  f.admitted && permit (classOf k) f.mayWrite

def applyStep (G : Nat) (p : Prep) (w : W) : W :=
  if p.nonempty = true ∧ w.gen < G then
    { w with cur := p.cand, undo := w.cur :: w.undo, redo := [], gen := w.gen + 1 }
  else w

def undoStep (G : Nat) (w : W) : W :=
  match w.undo with
  | [] => w
  | u :: us =>
    if w.gen < G then
      { w with cur := u, undo := us, redo := w.cur :: w.redo, gen := w.gen + 1 }
    else w

def redoStep (G : Nat) (w : W) : W :=
  match w.redo with
  | [] => w
  | r :: rs =>
    if w.gen < G then
      { w with cur := r, redo := rs, undo := w.cur :: w.undo, gen := w.gen + 1 }
    else w

/-- One bridge outcome of an authorized, successfully prepared call. -/
def exec (G : Nat) (p : Prep) (k : Kind) (w : W) : W :=
  match k with
  | .applyOps => applyStep G p w
  | .undo => undoStep G w
  | .redo => redoStep G w
  | .setCamera => { w with cam := p.cam }
  | .zoomAt => { w with cam := p.cam }
  | .fit => { w with cam := p.cam }
  | _ => w

def dispatch (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W) : W :=
  if authorized f k = true ∧ p.ok = true then exec G p k w else w

theorem dispatch_cases (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W) :
    dispatch G f p k w = w ∨ dispatch G f p k w = exec G p k w := by
  unfold dispatch
  by_cases h : authorized f k = true ∧ p.ok = true
  · rw [ite_eq_left h]; right; rfl
  · rw [ite_eq_right h]; left; rfl

/-! ## Authorization -/

theorem deny_unadmitted (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (h : f.admitted = false) : dispatch G f p k w = w := by
  have ha : authorized f k = false := by simp [authorized, h]
  simp [dispatch, ha]

theorem class_write_iff (k : Kind) :
    classOf k = Class.write ↔ (k = Kind.applyOps ∨ k = Kind.undo ∨ k = Kind.redo) := by
  cases k <;> simp [classOf]

theorem readonly_excludes_writers (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (hw : f.mayWrite = false) (hk : classOf k = Class.write) : dispatch G f p k w = w := by
  have ha : authorized f k = false := by simp [authorized, permit, hk, hw]
  simp [dispatch, ha]

theorem nothing_denied (f : Facts) : authorized f Kind.nothing = false := by
  simp [authorized, classOf, permit]

theorem reject_preserves (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (h : p.ok = false) : dispatch G f p k w = w := by
  simp [dispatch, h]

/-! ## The three permission bits

The host writes only when `!read_only`, `lc.editable` and `ctrl.editable` all hold. `Facts`
carries their conjunction; these theorems tie it to the bits one by one. -/

def writeBits (readOnly lcEditable ctrlEditable : Bool) : Bool :=
  !readOnly && lcEditable && ctrlEditable

theorem write_bits_conjunctive (r l c : Bool) :
    writeBits r l c = true ↔ (r = false ∧ l = true ∧ c = true) := by
  cases r <;> cases l <;> cases c <;> simp [writeBits]

theorem each_bit_denies (r l c : Bool) (hb : r = true ∨ l = false ∨ c = false) :
    writeBits r l c = false := by
  rcases hb with h | h | h <;> simp [writeBits, h]

theorem each_bit_excludes_writers (G : Nat) (adm r l c : Bool) (p : Prep) (k : Kind) (w : W)
    (hk : classOf k = Class.write) (hb : r = true ∨ l = false ∨ c = false) :
    dispatch G ⟨adm, writeBits r l c⟩ p k w = w :=
  readonly_excludes_writers G ⟨adm, writeBits r l c⟩ p k w (each_bit_denies r l c hb) hk

/-! ## Reads, exports and navigation -/

theorem exec_nonwriter (G : Nat) (p : Prep) (k : Kind) (w : W) (hk : classOf k ≠ Class.write) :
    (exec G p k w).cur = w.cur ∧ (exec G p k w).undo = w.undo ∧
    (exec G p k w).redo = w.redo ∧ (exec G p k w).gen = w.gen := by
  cases k <;> simp_all [classOf, exec]

theorem nonwriter_preserves_doc (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (hk : classOf k ≠ Class.write) :
    (dispatch G f p k w).cur = w.cur ∧ (dispatch G f p k w).undo = w.undo ∧
    (dispatch G f p k w).redo = w.redo ∧ (dispatch G f p k w).gen = w.gen := by
  rcases dispatch_cases G f p k w with h | h
  · rw [h]; exact ⟨rfl, rfl, rfl, rfl⟩
  · rw [h]; exact exec_nonwriter G p k w hk

/-! ## Generation -/

theorem applyStep_gen (G : Nat) (p : Prep) (w : W) :
    (applyStep G p w).gen = w.gen ∨ ((applyStep G p w).gen = w.gen + 1 ∧ w.gen < G) := by
  unfold applyStep
  by_cases h : p.nonempty = true ∧ w.gen < G
  · rw [ite_eq_left h]; right; exact ⟨rfl, h.2⟩
  · rw [ite_eq_right h]; left; rfl

theorem undoStep_gen (G : Nat) (w : W) :
    (undoStep G w).gen = w.gen ∨ ((undoStep G w).gen = w.gen + 1 ∧ w.gen < G) := by
  unfold undoStep
  cases hu : w.undo with
  | nil => left; rfl
  | cons u us =>
    by_cases h : w.gen < G
    · simp [h]
    · simp [h]

theorem redoStep_gen (G : Nat) (w : W) :
    (redoStep G w).gen = w.gen ∨ ((redoStep G w).gen = w.gen + 1 ∧ w.gen < G) := by
  unfold redoStep
  cases hr : w.redo with
  | nil => left; rfl
  | cons r rs =>
    by_cases h : w.gen < G
    · simp [h]
    · simp [h]

theorem exec_gen (G : Nat) (p : Prep) (k : Kind) (w : W) :
    (exec G p k w).gen = w.gen ∨ ((exec G p k w).gen = w.gen + 1 ∧ w.gen < G) := by
  cases k
  case applyOps => exact applyStep_gen G p w
  case undo => exact undoStep_gen G w
  case redo => exact redoStep_gen G w
  all_goals (left; rfl)

theorem dispatch_gen (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W) :
    (dispatch G f p k w).gen = w.gen ∨ ((dispatch G f p k w).gen = w.gen + 1 ∧ w.gen < G) := by
  rcases dispatch_cases G f p k w with h | h
  · rw [h]; left; rfl
  · rw [h]; exact exec_gen G p k w

/-- Monotone, bounded, and never wrapping. -/
theorem dispatch_gen_bounds (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (hb : w.gen ≤ G) :
    w.gen ≤ (dispatch G f p k w).gen ∧ (dispatch G f p k w).gen ≤ G := by
  rcases dispatch_gen G f p k w with h | ⟨h1, h2⟩ <;> omega

theorem at_max_unchanged (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (hm : w.gen = G) : (dispatch G f p k w).gen = w.gen := by
  rcases dispatch_gen G f p k w with h | ⟨h1, h2⟩
  · exact h
  · omega

/-- A call publishes when it is admitted, authorized, prepared, below the bound, and either a
    nonempty apply or an available history transfer. -/
def publishes (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W) : Prop :=
  authorized f k = true ∧ p.ok = true ∧ w.gen < G ∧
    ((k = Kind.applyOps ∧ p.nonempty = true) ∨ (k = Kind.undo ∧ w.undo ≠ []) ∨
      (k = Kind.redo ∧ w.redo ≠ []))

theorem publishes_succ (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (h : publishes G f p k w) : (dispatch G f p k w).gen = w.gen + 1 := by
  obtain ⟨ha, hp, hg, hk⟩ := h
  have hd : dispatch G f p k w = exec G p k w := by simp [dispatch, ha, hp]
  rw [hd]
  rcases hk with ⟨hk, hn⟩ | ⟨hk, hu⟩ | ⟨hk, hr⟩
  · subst hk
    simp [exec, applyStep, hn, hg]
  · subst hk
    cases hu' : w.undo with
    | nil => exact absurd hu' hu
    | cons u us => simp [exec, undoStep, hu', hg]
  · subst hk
    cases hr' : w.redo with
    | nil => exact absurd hr' hr
    | cons r rs => simp [exec, redoStep, hr', hg]

theorem no_publish_same (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (hn : ¬ publishes G f p k w) : (dispatch G f p k w).gen = w.gen := by
  by_cases ha : authorized f k = true ∧ p.ok = true
  · have hd : dispatch G f p k w = exec G p k w := by simp [dispatch, ha.1, ha.2]
    rw [hd]
    cases k
    case applyOps =>
      by_cases hc : p.nonempty = true ∧ w.gen < G
      · exfalso
        exact hn ⟨ha.1, ha.2, hc.2, Or.inl ⟨rfl, hc.1⟩⟩
      · simp [exec, applyStep, hc]
    case undo =>
      cases hu : w.undo with
      | nil => simp [exec, undoStep, hu]
      | cons u us =>
        by_cases hg : w.gen < G
        · exfalso
          exact hn ⟨ha.1, ha.2, hg, Or.inr (Or.inl ⟨rfl, by simp [hu]⟩)⟩
        · simp [exec, undoStep, hu, hg]
    case redo =>
      cases hr : w.redo with
      | nil => simp [exec, redoStep, hr]
      | cons r rs =>
        by_cases hg : w.gen < G
        · exfalso
          exact hn ⟨ha.1, ha.2, hg, Or.inr (Or.inr ⟨rfl, by simp [hr]⟩)⟩
        · simp [exec, redoStep, hr, hg]
    all_goals simp [exec]
  · have hd : dispatch G f p k w = w := by simp [dispatch, ha]
    rw [hd]

theorem undo_unavailable (G : Nat) (f : Facts) (p : Prep) (w : W) (h : w.undo = []) :
    dispatch G f p Kind.undo w = w := by
  rcases dispatch_cases G f p Kind.undo w with hd | hd
  · exact hd
  · rw [hd]; simp [exec, undoStep, h]

theorem redo_unavailable (G : Nat) (f : Facts) (p : Prep) (w : W) (h : w.redo = []) :
    dispatch G f p Kind.redo w = w := by
  rcases dispatch_cases G f p Kind.redo w with hd | hd
  · exact hd
  · rw [hd]; simp [exec, redoStep, h]

/-! ## Publication versus host faults -/

structure Reply where
  state : W
  succeeded : Bool
  fault : Bool

/-- A host fault after publication is reported separately and never alters the state or the
    success of the command. -/
def dispatchF (G : Nat) (f : Facts) (p : Prep) (k : Kind) (fault : Bool) (w : W) : Reply :=
  let ok := authorized f k && p.ok
  { state := dispatch G f p k w, succeeded := ok, fault := ok && fault }

theorem fault_independent (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W) :
    (dispatchF G f p k true w).state = (dispatchF G f p k false w).state ∧
    (dispatchF G f p k true w).succeeded = (dispatchF G f p k false w).succeeded := by
  simp [dispatchF]

theorem fault_only_after_success (G : Nat) (f : Facts) (p : Prep) (k : Kind) (w : W)
    (h : (dispatchF G f p k true w).succeeded = false) :
    (dispatchF G f p k true w).fault = false := by
  simpa [dispatchF] using h

/-! ## Composition with authorized native commits -/

def nativeCommit (G : Nat) (mw : Bool) (c : Nat) (w : W) : W :=
  if mw = true ∧ w.gen < G then
    { w with cur := c, undo := w.cur :: w.undo, redo := [], gen := w.gen + 1 }
  else w

inductive Act where
  | json (f : Facts) (p : Prep) (k : Kind)
  | native (mw : Bool) (c : Nat)

def Act.mayWrite : Act → Bool
  | .json f _ _ => f.mayWrite
  | .native mw _ => mw

def stepAct (G : Nat) : Act → W → W
  | .json f p k, w => dispatch G f p k w
  | .native mw c, w => nativeCommit G mw c w

def run (G : Nat) : List Act → W → W
  | [], w => w
  | a :: as, w => run G as (stepAct G a w)

theorem stepAct_readonly (G : Nat) (a : Act) (w : W) (h : a.mayWrite = false) :
    (stepAct G a w).cur = w.cur ∧ (stepAct G a w).undo = w.undo ∧
    (stepAct G a w).redo = w.redo ∧ (stepAct G a w).gen = w.gen := by
  cases a with
  | json f p k =>
    simp only [Act.mayWrite] at h
    simp only [stepAct]
    by_cases hk : classOf k = Class.write
    · rw [readonly_excludes_writers G f p k w h hk]; exact ⟨rfl, rfl, rfl, rfl⟩
    · exact nonwriter_preserves_doc G f p k w hk
  | native mw c =>
    simp only [Act.mayWrite] at h
    simp [stepAct, nativeCommit, h]

theorem run_readonly (G : Nat) (as : List Act) (w : W)
    (h : ∀ a, a ∈ as → a.mayWrite = false) :
    (run G as w).cur = w.cur ∧ (run G as w).undo = w.undo ∧
    (run G as w).redo = w.redo ∧ (run G as w).gen = w.gen := by
  induction as generalizing w with
  | nil => exact ⟨rfl, rfl, rfl, rfl⟩
  | cons a rest ih =>
    have ha : a.mayWrite = false := h a (by simp)
    have hr : ∀ b, b ∈ rest → b.mayWrite = false := fun b hb => h b (by simp [hb])
    obtain ⟨h1, h2, h3, h4⟩ := stepAct_readonly G a w ha
    obtain ⟨i1, i2, i3, i4⟩ := ih (stepAct G a w) hr
    simp only [run]
    exact ⟨by rw [i1, h1], by rw [i2, h2], by rw [i3, h3], by rw [i4, h4]⟩

theorem stepAct_gen_bounds (G : Nat) (a : Act) (w : W) (hb : w.gen ≤ G) :
    w.gen ≤ (stepAct G a w).gen ∧ (stepAct G a w).gen ≤ G := by
  cases a with
  | json f p k => exact dispatch_gen_bounds G f p k w hb
  | native mw c =>
    simp only [stepAct, nativeCommit]
    by_cases h : mw = true ∧ w.gen < G
    · rw [ite_eq_left h]
      have hlt : w.gen < G := h.2
      show w.gen ≤ w.gen + 1 ∧ w.gen + 1 ≤ G
      omega
    · rw [ite_eq_right h]
      exact ⟨Nat.le_refl _, hb⟩

theorem run_gen_bounds (G : Nat) (as : List Act) (w : W) (hb : w.gen ≤ G) :
    w.gen ≤ (run G as w).gen ∧ (run G as w).gen ≤ G := by
  induction as generalizing w with
  | nil => exact ⟨Nat.le_refl _, hb⟩
  | cons a rest ih =>
    obtain ⟨s1, s2⟩ := stepAct_gen_bounds G a w hb
    obtain ⟨r1, r2⟩ := ih (stepAct G a w) s2
    simp only [run]
    exact ⟨Nat.le_trans s1 r1, r2⟩

end Emaki.WindowCommands
