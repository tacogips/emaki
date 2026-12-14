/-
  Drawing input: abstract transition model of odin/drawing_input/input.odin.

  Scope. The model is over validated points and abstract drawing operations:
  coordinates are integers; geometry failures, allocation failures, f32
  rounding and the selection field are outside it. A rejected command is the
  identity (`Cmd.reject`). Checked successor and the atomic drawing add are
  definitions here. Native tests cover f32, ownership and allocation failure;
  the Quint model and the replay cover correspondence with production. The
  file uses no sorry, admit or axioms.

  Paths are stored newest first (`path.head?` is the last sample), so a move is
  a cons and the published Pen points are `path.reverse`.
-/

namespace Emaki.DrawingInput

structure Pt where
  x : Int
  y : Int
  deriving Repr, DecidableEq

inductive Tool where
  | select | pen | rect | ellipse | line | arrow
  deriving Repr, DecidableEq

inductive Shape where
  | freehand (pts : List Pt)
  | rect (a b : Pt)
  | ellipse (a b : Pt)
  | line (a b : Pt)
  | arrow (a b : Pt)
  deriving Repr, DecidableEq

/-- Rust `gesture_to_shape` over validated samples. -/
def convert (tool : Tool) (start fin : Pt) (path : List Pt) : Option Shape :=
  match tool with
  | .select => none
  | .pen => if 2 ≤ path.length then some (.freehand path) else none
  | .rect => if start.x ≠ fin.x ∧ start.y ≠ fin.y then some (.rect start fin) else none
  | .ellipse => if start.x ≠ fin.x ∧ start.y ≠ fin.y then some (.ellipse start fin) else none
  | .line => some (.line start fin)
  | .arrow => some (.arrow start fin)

theorem convert_select (s e : Pt) (p : List Pt) : convert .select s e p = none := rfl

theorem convert_pen_some (s e : Pt) (p : List Pt) (h : 2 ≤ p.length) :
    convert .pen s e p = some (.freehand p) := by
  show (if 2 ≤ p.length then some (Shape.freehand p) else none) = some (Shape.freehand p)
  rw [ite_eq_left h]

theorem convert_pen_none (s e : Pt) (p : List Pt) (h : ¬ 2 ≤ p.length) :
    convert .pen s e p = none := by
  show (if 2 ≤ p.length then some (Shape.freehand p) else none) = none
  rw [ite_eq_right h]

/-- Pen eligibility and order: the shape holds exactly the supplied path. -/
theorem convert_pen_points (s e : Pt) (p : List Pt) (sh : Shape)
    (h : convert .pen s e p = some sh) : sh = .freehand p ∧ 2 ≤ p.length := by
  have h' : (if 2 ≤ p.length then some (Shape.freehand p) else none) = some sh := h
  by_cases hl : 2 ≤ p.length
  · rw [ite_eq_left hl] at h'
    exact ⟨(Option.some.inj h').symm, hl⟩
  · rw [ite_eq_right hl] at h'
    cases h'

theorem convert_rect_some (s e : Pt) (p : List Pt) (h : s.x ≠ e.x ∧ s.y ≠ e.y) :
    convert .rect s e p = some (.rect s e) := by
  show (if s.x ≠ e.x ∧ s.y ≠ e.y then some (Shape.rect s e) else none) = some (Shape.rect s e)
  rw [ite_eq_left h]

theorem convert_rect_none (s e : Pt) (p : List Pt) (h : ¬ (s.x ≠ e.x ∧ s.y ≠ e.y)) :
    convert .rect s e p = none := by
  show (if s.x ≠ e.x ∧ s.y ≠ e.y then some (Shape.rect s e) else none) = none
  rw [ite_eq_right h]

theorem convert_ellipse_some (s e : Pt) (p : List Pt) (h : s.x ≠ e.x ∧ s.y ≠ e.y) :
    convert .ellipse s e p = some (.ellipse s e) := by
  show (if s.x ≠ e.x ∧ s.y ≠ e.y then some (Shape.ellipse s e) else none) = some (Shape.ellipse s e)
  rw [ite_eq_left h]

theorem convert_ellipse_none (s e : Pt) (p : List Pt) (h : ¬ (s.x ≠ e.x ∧ s.y ≠ e.y)) :
    convert .ellipse s e p = none := by
  show (if s.x ≠ e.x ∧ s.y ≠ e.y then some (Shape.ellipse s e) else none) = none
  rw [ite_eq_right h]

theorem convert_line (s e : Pt) (p : List Pt) : convert .line s e p = some (.line s e) := rfl
theorem convert_arrow (s e : Pt) (p : List Pt) : convert .arrow s e p = some (.arrow s e) := rfl

/-- Rect eligibility does not depend on the drag direction. -/
theorem convert_rect_symm (s e : Pt) (p : List Pt) :
    (convert .rect s e p).isSome = (convert .rect e s p).isSome := by
  by_cases h : s.x ≠ e.x ∧ s.y ≠ e.y
  · have h' : e.x ≠ s.x ∧ e.y ≠ s.y := ⟨fun q => h.1 q.symm, fun q => h.2 q.symm⟩
    rw [convert_rect_some s e p h, convert_rect_some e s p h']
    rfl
  · have h' : ¬ (e.x ≠ s.x ∧ e.y ≠ s.y) := fun q => h ⟨fun r => q.1 r.symm, fun r => q.2 r.symm⟩
    rw [convert_rect_none s e p h, convert_rect_none e s p h']

/-! ### Path storage -/

/-- Endpoint append: only when different from the last sample. -/
def finish (path : List Pt) (e : Pt) : List Pt :=
  if path.head? = some e then path else e :: path

theorem finish_head (path : List Pt) (e : Pt) : (finish path e).head? = some e := by
  by_cases h : path.head? = some e
  · unfold finish
    rw [ite_eq_left h]
    exact h
  · simp [finish, h]

theorem finish_same (path : List Pt) (e : Pt) (h : path.head? = some e) : finish path e = path := by
  unfold finish
  rw [ite_eq_left h]

theorem finish_distinct (path : List Pt) (e : Pt) (h : ¬ path.head? = some e) :
    finish path e = e :: path := by
  unfold finish
  rw [ite_eq_right h]

theorem finish_length (path : List Pt) (e : Pt) :
    path.length ≤ (finish path e).length ∧ (finish path e).length ≤ path.length + 1 := by
  by_cases h : path.head? = some e
  · rw [finish_same path e h]
    exact ⟨Nat.le_refl _, Nat.le_succ _⟩
  · rw [finish_distinct path e h]
    exact ⟨Nat.le_succ _, Nat.le_refl _⟩

def addSamples (path : List Pt) (moves : List Pt) : List Pt :=
  moves.foldl (fun acc q => q :: acc) path

/-- Every move is appended in order: the first sample and all earlier ones stay. -/
theorem addSamples_reverse (path moves : List Pt) :
    (addSamples path moves).reverse = path.reverse ++ moves := by
  induction moves generalizing path with
  | nil => simp [addSamples]
  | cons m ms ih =>
    have h := ih (m :: path)
    unfold addSamples at h ⊢
    simp only [List.foldl_cons]
    rw [h]
    simp [List.reverse_cons, List.append_assoc]

/-- The last sample is the last accepted move, duplicates included. -/
theorem addSamples_last (path moves : List Pt) (m : Pt) :
    (addSamples path (moves ++ [m])).head? = some m := by
  simp [addSamples, List.foldl_append]

theorem addSamples_length (path moves : List Pt) :
    (addSamples path moves).length = path.length + moves.length := by
  have h := congrArg List.length (addSamples_reverse path moves)
  simp only [List.length_reverse, List.length_append] at h
  exact h

/-- The first sample of a nonempty path survives every move. -/
theorem addSamples_first (path moves : List Pt) (p0 : Pt) (h : path.reverse.head? = some p0) :
    (addSamples path moves).reverse.head? = some p0 := by
  rw [addSamples_reverse]
  cases hp : path.reverse with
  | nil => rw [hp] at h; simp at h
  | cons a rest =>
    rw [hp] at h
    simp at h
    simp [h]

/-- Doubling from 8: the points copied by all growths before capacity `8 * 2^k`. -/
def copied : Nat → Nat
  | 0 => 0
  | k + 1 => copied k + 8 * 2 ^ k

theorem copied_closed (k : Nat) : copied k + 8 = 8 * 2 ^ k := by
  induction k with
  | zero => simp [copied]
  | succ k ih =>
    simp only [copied, Nat.pow_succ]
    omega

/-- Linear bound: all copies stay below twice the capacity that preceded the last growth. -/
theorem copied_linear (k : Nat) : copied (k + 1) < 2 * (8 * 2 ^ k) := by
  have h := copied_closed (k + 1)
  rw [Nat.pow_succ] at h
  omega

/-! ### Transition system -/

structure St where
  editable : Bool
  bounds : Bool
  left : Nat
  middle : Nat
  counter : Nat
  tool : Tool
  start : Pt
  cur : Pt
  path : List Pt
  shapes : List Shape
  undo : List (List Shape)
  redo : List (List Shape)
  next : Nat
  changed : Bool
  added : Option Nat

/-- The largest token. -/
def cap : Nat := 18446744073709551615

/-- Checked successor. -/
def issue? (s : St) : Option Nat :=
  if s.counter < cap then some (s.counter + 1) else none

def zero : Pt := ⟨0, 0⟩

def dropLeft (s : St) : St :=
  { s with left := 0, start := zero, cur := zero, path := [] }

/-- One synchronous dispatch. `reject` stands for every error. -/
inductive Cmd where
  | reject
  | setBounds (present : Bool)
  | setEditable (b : Bool)
  | setTool (t : Tool)
  | downL (p : Pt)
  | downM
  | moveL (tok : Nat) (p : Pt)
  | moveM (tok : Nat)
  | upL (tok : Nat) (e : Pt)
  | upM (tok : Nat)
  | cancel
  | undo
  | redo

def clearOut (s : St) : St := { s with changed := false, added := none }

def doEditable (s : St) (b : Bool) : St :=
  if b = s.editable then s
  else if b = true then { s with editable := true }
  else { dropLeft s with editable := false }

def doTool (s : St) (t : Tool) : St :=
  if s.editable = false then s
  else if t = s.tool then s
  else { dropLeft s with tool := t }

def doUndo (s : St) : St :=
  if s.editable = false then s
  else
    match s.undo with
    | [] => dropLeft s
    | p :: tl => { dropLeft s with shapes := p, undo := tl, redo := s.shapes :: s.redo, changed := true }

def doRedo (s : St) : St :=
  if s.editable = false then s
  else
    match s.redo with
    | [] => dropLeft s
    | p :: tl => { dropLeft s with shapes := p, undo := s.shapes :: s.undo, redo := tl, changed := true }

def seed (s : St) (p : Pt) : List Pt := if s.tool = .pen then [p] else []

def doDownL (s : St) (p : Pt) : St :=
  if s.editable = true ∧ s.left = 0 ∧ s.bounds = true ∧ s.tool ≠ .select then
    match issue? s with
    | none => s
    | some k => { s with counter := k, left := k, start := p, cur := p, path := seed s p }
  else s

def doDownM (s : St) : St :=
  if s.middle ≠ 0 then s
  else
    match issue? s with
    | none => s
    | some k => { s with counter := k, middle := k }

def doMoveL (s : St) (tok : Nat) (p : Pt) : St :=
  if s.middle = 0 ∧ s.left ≠ 0 ∧ tok = s.left ∧ s.bounds = true then
    { s with cur := p, path := if s.tool = .pen then p :: s.path else s.path }
  else s

def endpoint (s : St) (e : Pt) : Pt := if s.bounds = true then e else s.cur

def finalPath (s : St) (e : Pt) : List Pt :=
  if s.tool = .pen then finish s.path (endpoint s e) else s.path

/-- A matching left release. The add is the single history call. -/
def doUpL (s : St) (tok : Nat) (e : Pt) : St :=
  if tok ≠ 0 ∧ tok = s.left then
    match convert s.tool s.start (endpoint s e) (finalPath s e).reverse with
    | some sh =>
      { dropLeft s with
        shapes := s.shapes ++ [sh], undo := s.shapes :: s.undo, redo := [],
        next := s.next + 1, changed := true, added := some s.next }
    | none => dropLeft s
  else s

def doUpM (s : St) (tok : Nat) : St :=
  if tok ≠ 0 ∧ tok = s.middle then { s with middle := 0 } else s

def step (s : St) : Cmd → St
  | .reject => s
  | .setBounds b => { clearOut s with bounds := b }
  | .setEditable b => doEditable (clearOut s) b
  | .setTool t => doTool (clearOut s) t
  | .downL p => doDownL (clearOut s) p
  | .downM => doDownM (clearOut s)
  | .moveL tok p => doMoveL (clearOut s) tok p
  | .moveM _ => clearOut s
  | .upL tok e => doUpL (clearOut s) tok e
  | .upM tok => doUpM (clearOut s) tok
  | .cancel => { dropLeft (clearOut s) with middle := 0 }
  | .undo => doUndo (clearOut s)
  | .redo => doRedo (clearOut s)

/-- A rejected command, including every failed allocation or overflow, is the identity. -/
theorem reject_identity (s : St) : step s .reject = s := rfl

/-! ### Token invariants -/

/-- Tokens never exceed the counter and the two captures are distinct. -/
def TokOk (s : St) : Prop :=
  s.left ≤ s.counter ∧ s.middle ≤ s.counter ∧ (s.left ≠ 0 → s.left ≠ s.middle)

theorem issue_fresh (s : St) (k : Nat) (h : issue? s = some k) : k = s.counter + 1 ∧ k ≤ cap := by
  unfold issue? at h
  by_cases hc : s.counter < cap
  · rw [ite_eq_left hc] at h
    have hk : s.counter + 1 = k := Option.some.inj h
    exact ⟨hk.symm, by omega⟩
  · rw [ite_eq_right hc] at h
    cases h

/-- A freshly issued token exceeds every earlier one, so an old release is stale. -/
theorem fresh_token_beats_old (s : St) (tok : Nat) (htok : tok ≤ s.counter) (k : Nat)
    (hi : issue? s = some k) : tok ≠ k := by
  have h := (issue_fresh s k hi).1
  omega

theorem tokOk_dropLeft (s : St) (h : TokOk s) : TokOk (dropLeft s) := by
  obtain ⟨a, b, c⟩ := h
  refine ⟨?_, ?_, ?_⟩
  · show 0 ≤ s.counter
    exact Nat.zero_le _
  · exact b
  · intro hl
    exact (hl rfl).elim

theorem tokOk_downL (s : St) (p : Pt) (h : TokOk s) : TokOk (doDownL s p) := by
  obtain ⟨a, b, c⟩ := h
  unfold doDownL
  by_cases hg : s.editable = true ∧ s.left = 0 ∧ s.bounds = true ∧ s.tool ≠ .select
  · rw [ite_eq_left hg]
    cases hi : issue? s with
    | none => exact ⟨a, b, c⟩
    | some k =>
      have hk := (issue_fresh s k hi).1
      refine ⟨?_, ?_, ?_⟩
      · show k ≤ k
        exact Nat.le_refl _
      · show s.middle ≤ k
        omega
      · intro _
        show k ≠ s.middle
        omega
  · rw [ite_eq_right hg]
    exact ⟨a, b, c⟩

theorem tokOk_downM (s : St) (h : TokOk s) : TokOk (doDownM s) := by
  obtain ⟨a, b, c⟩ := h
  unfold doDownM
  by_cases hm : s.middle ≠ 0
  · rw [ite_eq_left hm]
    exact ⟨a, b, c⟩
  · rw [ite_eq_right hm]
    cases hi : issue? s with
    | none => exact ⟨a, b, c⟩
    | some k =>
      have hk := (issue_fresh s k hi).1
      refine ⟨?_, ?_, ?_⟩
      · show s.left ≤ k
        omega
      · show k ≤ k
        exact Nat.le_refl _
      · intro _
        show s.left ≠ k
        omega

theorem tokOk_upM (s : St) (tok : Nat) (h : TokOk s) : TokOk (doUpM s tok) := by
  obtain ⟨a, b, c⟩ := h
  unfold doUpM
  by_cases h1 : tok ≠ 0 ∧ tok = s.middle
  · rw [ite_eq_left h1]
    refine ⟨a, ?_, ?_⟩
    · show 0 ≤ s.counter
      exact Nat.zero_le _
    · intro hl
      show s.left ≠ 0
      exact hl
  · rw [ite_eq_right h1]
    exact ⟨a, b, c⟩

theorem tokOk_upL (s : St) (tok : Nat) (e : Pt) (h : TokOk s) : TokOk (doUpL s tok e) := by
  unfold doUpL
  by_cases h1 : tok ≠ 0 ∧ tok = s.left
  · rw [ite_eq_left h1]
    have hd := tokOk_dropLeft s h
    cases hv : convert s.tool s.start (endpoint s e) (finalPath s e).reverse with
    | none => exact hd
    | some sh => exact hd
  · rw [ite_eq_right h1]
    exact h

theorem tokOk_step (s : St) (c : Cmd) (h : TokOk s) : TokOk (step s c) := by
  have hc : TokOk (clearOut s) := h
  cases c with
  | reject => exact h
  | setBounds b => exact hc
  | setEditable b =>
    show TokOk (doEditable (clearOut s) b)
    unfold doEditable
    by_cases h1 : b = (clearOut s).editable
    · rw [ite_eq_left h1]
      exact hc
    · rw [ite_eq_right h1]
      by_cases h2 : b = true
      · rw [ite_eq_left h2]
        exact hc
      · rw [ite_eq_right h2]
        exact tokOk_dropLeft (clearOut s) hc
  | setTool t =>
    show TokOk (doTool (clearOut s) t)
    unfold doTool
    by_cases h1 : (clearOut s).editable = false
    · rw [ite_eq_left h1]
      exact hc
    · rw [ite_eq_right h1]
      by_cases h2 : t = (clearOut s).tool
      · rw [ite_eq_left h2]
        exact hc
      · rw [ite_eq_right h2]
        exact tokOk_dropLeft (clearOut s) hc
  | downL p => exact tokOk_downL (clearOut s) p hc
  | downM => exact tokOk_downM (clearOut s) hc
  | moveL tok p =>
    show TokOk (doMoveL (clearOut s) tok p)
    unfold doMoveL
    by_cases h1 : (clearOut s).middle = 0 ∧ (clearOut s).left ≠ 0 ∧ tok = (clearOut s).left ∧
        (clearOut s).bounds = true
    · rw [ite_eq_left h1]
      exact hc
    · rw [ite_eq_right h1]
      exact hc
  | moveM tok => exact hc
  | upL tok e => exact tokOk_upL (clearOut s) tok e hc
  | upM tok => exact tokOk_upM (clearOut s) tok hc
  | cancel =>
    obtain ⟨a, _, _⟩ := tokOk_dropLeft (clearOut s) hc
    refine ⟨a, ?_, ?_⟩
    · show 0 ≤ s.counter
      exact Nat.zero_le _
    · intro hl
      exact (hl rfl).elim
  | undo =>
    show TokOk (doUndo (clearOut s))
    unfold doUndo
    by_cases h1 : (clearOut s).editable = false
    · rw [ite_eq_left h1]
      exact hc
    · rw [ite_eq_right h1]
      cases hu : (clearOut s).undo with
      | nil => exact tokOk_dropLeft (clearOut s) hc
      | cons p tl => exact tokOk_dropLeft (clearOut s) hc
  | redo =>
    show TokOk (doRedo (clearOut s))
    unfold doRedo
    by_cases h1 : (clearOut s).editable = false
    · rw [ite_eq_left h1]
      exact hc
    · rw [ite_eq_right h1]
      cases hu : (clearOut s).redo with
      | nil => exact tokOk_dropLeft (clearOut s) hc
      | cons p tl => exact tokOk_dropLeft (clearOut s) hc

/-! ### Stale continuations and cancellation -/

/-- A stale release changes nothing but the output flags. -/
theorem stale_upL (s : St) (tok : Nat) (e : Pt) (h : tok = 0 ∨ tok ≠ s.left) :
    step s (.upL tok e) = clearOut s := by
  show doUpL (clearOut s) tok e = clearOut s
  unfold doUpL
  have h1 : ¬ (tok ≠ 0 ∧ tok = (clearOut s).left) := by
    intro hh
    rcases h with h | h
    · exact hh.1 h
    · exact h hh.2
  rw [ite_eq_right h1]

/-- A stale move changes nothing but the output flags. -/
theorem stale_moveL (s : St) (tok : Nat) (p : Pt) (h : tok ≠ s.left) :
    step s (.moveL tok p) = clearOut s := by
  show doMoveL (clearOut s) tok p = clearOut s
  unfold doMoveL
  have h1 : ¬ ((clearOut s).middle = 0 ∧ (clearOut s).left ≠ 0 ∧ tok = (clearOut s).left ∧
      (clearOut s).bounds = true) := by
    intro hh
    exact h hh.2.2.1
  rw [ite_eq_right h1]

/-- Cancel clears both captures and every sample and reports nothing. -/
theorem cancel_clears (s : St) :
    (step s .cancel).left = 0 ∧ (step s .cancel).middle = 0 ∧ (step s .cancel).path = [] ∧
    (step s .cancel).changed = false ∧ (step s .cancel).added = none := by
  exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-- Cancel keeps the counter, so a fresh capture after cancel gets a token above
every token issued before: an old release is stale against it, even after re-enable. -/
theorem cancel_keeps_counter (s : St) : (step s .cancel).counter = s.counter := rfl

theorem cancel_then_fresh_old_stale (s : St) (tok : Nat) (htok : tok ≤ s.counter) (k : Nat)
    (hi : issue? (step s .cancel) = some k) : tok ≠ k :=
  fresh_token_beats_old (step s .cancel) tok htok k hi

/-- Disabling edits drops left but never the counter or the middle capture. -/
theorem disable_keeps_middle (s : St) (he : s.editable = true) :
    (step s (.setEditable false)).left = 0 ∧ (step s (.setEditable false)).middle = s.middle ∧
    (step s (.setEditable false)).counter = s.counter := by
  simp only [step]
  unfold doEditable
  have h1 : ¬ (false = (clearOut s).editable) := by
    intro hh
    have h2 : s.editable = false := hh.symm
    rw [he] at h2
    cases h2
  have h2 : ¬ (false = true) := by
    intro hh
    cases hh
  rw [ite_eq_right h1, ite_eq_right h2]
  exact ⟨rfl, rfl, rfl⟩

/-! ### Read-only safety -/

/-- Left active implies editable and not Select (invariant 1). -/
def LeftOk (s : St) : Prop := s.left ≠ 0 → s.editable = true ∧ s.tool ≠ .select

/-- While read-only the document-affecting fields cannot change (invariant 4). -/
theorem readonly_frozen (s : St) (c : Cmd) (hro : s.editable = false) (hl : LeftOk s) :
    (step s c).shapes = s.shapes ∧ (step s c).undo = s.undo ∧ (step s c).redo = s.redo ∧
    (step s c).next = s.next ∧ (step s c).tool = s.tool := by
  have hz : s.left = 0 := by
    by_cases h : s.left = 0
    · exact h
    · have h3 := (hl h).1
      rw [hro] at h3
      cases h3
  cases c with
  | reject => exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | setBounds b => exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | setEditable b =>
    show (doEditable (clearOut s) b).shapes = s.shapes ∧ (doEditable (clearOut s) b).undo = s.undo ∧
      (doEditable (clearOut s) b).redo = s.redo ∧ (doEditable (clearOut s) b).next = s.next ∧
      (doEditable (clearOut s) b).tool = s.tool
    unfold doEditable
    by_cases h1 : b = (clearOut s).editable
    · rw [ite_eq_left h1]
      exact ⟨rfl, rfl, rfl, rfl, rfl⟩
    · rw [ite_eq_right h1]
      by_cases h2 : b = true
      · rw [ite_eq_left h2]
        exact ⟨rfl, rfl, rfl, rfl, rfl⟩
      · rw [ite_eq_right h2]
        exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | setTool t =>
    show (doTool (clearOut s) t).shapes = s.shapes ∧ (doTool (clearOut s) t).undo = s.undo ∧
      (doTool (clearOut s) t).redo = s.redo ∧ (doTool (clearOut s) t).next = s.next ∧
      (doTool (clearOut s) t).tool = s.tool
    unfold doTool
    have h1 : (clearOut s).editable = false := hro
    rw [ite_eq_left h1]
    exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | downL p =>
    show (doDownL (clearOut s) p).shapes = s.shapes ∧ (doDownL (clearOut s) p).undo = s.undo ∧
      (doDownL (clearOut s) p).redo = s.redo ∧ (doDownL (clearOut s) p).next = s.next ∧
      (doDownL (clearOut s) p).tool = s.tool
    unfold doDownL
    have h1 : ¬ ((clearOut s).editable = true ∧ (clearOut s).left = 0 ∧ (clearOut s).bounds = true ∧
        (clearOut s).tool ≠ .select) := by
      intro hh
      have h3 : s.editable = true := hh.1
      rw [hro] at h3
      cases h3
    rw [ite_eq_right h1]
    exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | downM =>
    show (doDownM (clearOut s)).shapes = s.shapes ∧ (doDownM (clearOut s)).undo = s.undo ∧
      (doDownM (clearOut s)).redo = s.redo ∧ (doDownM (clearOut s)).next = s.next ∧
      (doDownM (clearOut s)).tool = s.tool
    unfold doDownM
    by_cases hm : (clearOut s).middle ≠ 0
    · rw [ite_eq_left hm]
      exact ⟨rfl, rfl, rfl, rfl, rfl⟩
    · rw [ite_eq_right hm]
      cases hi : issue? (clearOut s) with
      | none => exact ⟨rfl, rfl, rfl, rfl, rfl⟩
      | some k => exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | moveL tok p =>
    show (doMoveL (clearOut s) tok p).shapes = s.shapes ∧ (doMoveL (clearOut s) tok p).undo = s.undo ∧
      (doMoveL (clearOut s) tok p).redo = s.redo ∧ (doMoveL (clearOut s) tok p).next = s.next ∧
      (doMoveL (clearOut s) tok p).tool = s.tool
    unfold doMoveL
    by_cases h1 : (clearOut s).middle = 0 ∧ (clearOut s).left ≠ 0 ∧ tok = (clearOut s).left ∧
        (clearOut s).bounds = true
    · exact absurd hz h1.2.1
    · rw [ite_eq_right h1]
      exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | moveM tok => exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | upL tok e =>
    have h1 : tok = 0 ∨ tok ≠ s.left := by
      by_cases h : tok = 0
      · exact Or.inl h
      · right
        intro h3
        exact h (h3.trans hz)
    rw [stale_upL s tok e h1]
    exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | upM tok =>
    show (doUpM (clearOut s) tok).shapes = s.shapes ∧ (doUpM (clearOut s) tok).undo = s.undo ∧
      (doUpM (clearOut s) tok).redo = s.redo ∧ (doUpM (clearOut s) tok).next = s.next ∧
      (doUpM (clearOut s) tok).tool = s.tool
    unfold doUpM
    by_cases h1 : tok ≠ 0 ∧ tok = (clearOut s).middle
    · rw [ite_eq_left h1]
      exact ⟨rfl, rfl, rfl, rfl, rfl⟩
    · rw [ite_eq_right h1]
      exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | cancel => exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | undo =>
    show (doUndo (clearOut s)).shapes = s.shapes ∧ (doUndo (clearOut s)).undo = s.undo ∧
      (doUndo (clearOut s)).redo = s.redo ∧ (doUndo (clearOut s)).next = s.next ∧
      (doUndo (clearOut s)).tool = s.tool
    unfold doUndo
    have h1 : (clearOut s).editable = false := hro
    rw [ite_eq_left h1]
    exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  | redo =>
    show (doRedo (clearOut s)).shapes = s.shapes ∧ (doRedo (clearOut s)).undo = s.undo ∧
      (doRedo (clearOut s)).redo = s.redo ∧ (doRedo (clearOut s)).next = s.next ∧
      (doRedo (clearOut s)).tool = s.tool
    unfold doRedo
    have h1 : (clearOut s).editable = false := hro
    rw [ite_eq_left h1]
    exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-! ### History -/

/-- Undo with U = P :: T gives (P, T, S :: R, N), with Changed. -/
theorem undo_step (s : St) (p : List Shape) (tl : List (List Shape)) (he : s.editable = true)
    (hu : s.undo = p :: tl) :
    (step s .undo).shapes = p ∧ (step s .undo).undo = tl ∧ (step s .undo).redo = s.shapes :: s.redo ∧
    (step s .undo).next = s.next ∧ (step s .undo).changed = true := by
  show (doUndo (clearOut s)).shapes = p ∧ (doUndo (clearOut s)).undo = tl ∧
    (doUndo (clearOut s)).redo = s.shapes :: s.redo ∧ (doUndo (clearOut s)).next = s.next ∧
    (doUndo (clearOut s)).changed = true
  unfold doUndo
  have h1 : ¬ (clearOut s).editable = false := by
    intro h
    have h2 : s.editable = false := h
    rw [he] at h2
    cases h2
  rw [ite_eq_right h1]
  have hu' : (clearOut s).undo = p :: tl := hu
  rw [hu']
  exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-- Redo with R = P :: T gives (P, S :: U, T, N), with Changed. -/
theorem redo_step (s : St) (p : List Shape) (tl : List (List Shape)) (he : s.editable = true)
    (hr : s.redo = p :: tl) :
    (step s .redo).shapes = p ∧ (step s .redo).undo = s.shapes :: s.undo ∧ (step s .redo).redo = tl ∧
    (step s .redo).next = s.next ∧ (step s .redo).changed = true := by
  show (doRedo (clearOut s)).shapes = p ∧ (doRedo (clearOut s)).undo = s.shapes :: s.undo ∧
    (doRedo (clearOut s)).redo = tl ∧ (doRedo (clearOut s)).next = s.next ∧
    (doRedo (clearOut s)).changed = true
  unfold doRedo
  have h1 : ¬ (clearOut s).editable = false := by
    intro h
    have h2 : s.editable = false := h
    rw [he] at h2
    cases h2
  rw [ite_eq_right h1]
  have hr' : (clearOut s).redo = p :: tl := hr
  rw [hr']
  exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-- Empty source leaves S, U, R and N unchanged and reports no Changed. -/
theorem undo_empty (s : St) (he : s.editable = true) (hu : s.undo = []) :
    (step s .undo).shapes = s.shapes ∧ (step s .undo).undo = s.undo ∧ (step s .undo).redo = s.redo ∧
    (step s .undo).next = s.next ∧ (step s .undo).changed = false := by
  show (doUndo (clearOut s)).shapes = s.shapes ∧ (doUndo (clearOut s)).undo = s.undo ∧
    (doUndo (clearOut s)).redo = s.redo ∧ (doUndo (clearOut s)).next = s.next ∧
    (doUndo (clearOut s)).changed = false
  unfold doUndo
  have h1 : ¬ (clearOut s).editable = false := by
    intro h
    have h2 : s.editable = false := h
    rw [he] at h2
    cases h2
  rw [ite_eq_right h1]
  have hu' : (clearOut s).undo = [] := hu
  rw [hu']
  exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-- Successful release (invariant 2): exactly one push, redo invalidated, left
cleared, Changed with the fresh ID, counter and other fields unchanged. -/
theorem release_success (s : St) (tok : Nat) (e : Pt) (sh : Shape)
    (h1 : tok ≠ 0) (h2 : tok = s.left)
    (hc : convert s.tool s.start (endpoint s e) (finalPath s e).reverse = some sh) :
    step s (.upL tok e) =
      { dropLeft s with
        shapes := s.shapes ++ [sh], undo := s.shapes :: s.undo, redo := [],
        next := s.next + 1, changed := true, added := some s.next } := by
  have h3 : tok ≠ 0 ∧ tok = (clearOut s).left := ⟨h1, h2⟩
  have hc' : convert (clearOut s).tool (clearOut s).start (endpoint (clearOut s) e)
      (finalPath (clearOut s) e).reverse = some sh := hc
  show doUpL (clearOut s) tok e = _
  unfold doUpL
  rw [ite_eq_left h3]
  simp only [hc']
  all_goals rfl

/-- An ineligible release only clears left: history values untouched, no Changed. -/
theorem release_none (s : St) (tok : Nat) (e : Pt)
    (h1 : tok ≠ 0) (h2 : tok = s.left)
    (hc : convert s.tool s.start (endpoint s e) (finalPath s e).reverse = none) :
    step s (.upL tok e) = { dropLeft s with changed := false, added := none } := by
  have h3 : tok ≠ 0 ∧ tok = (clearOut s).left := ⟨h1, h2⟩
  have hc' : convert (clearOut s).tool (clearOut s).start (endpoint (clearOut s) e)
      (finalPath (clearOut s) e).reverse = none := hc
  show doUpL (clearOut s) tok e = _
  unfold doUpL
  rw [ite_eq_left h3]
  simp only [hc']
  all_goals rfl

/-- Immediate undo after a successful release restores S and puts the new list atop
the redo stack; redo restores that list; the counter never rewinds. -/
theorem undo_redo_after_release (s : St) (tok : Nat) (e : Pt) (sh : Shape)
    (he : s.editable = true) (h1 : tok ≠ 0) (h2 : tok = s.left)
    (hc : convert s.tool s.start (endpoint s e) (finalPath s e).reverse = some sh) :
    (step (step s (.upL tok e)) .undo).shapes = s.shapes ∧
    (step (step s (.upL tok e)) .undo).undo = s.undo ∧
    (step (step s (.upL tok e)) .undo).redo = [s.shapes ++ [sh]] ∧
    (step (step (step s (.upL tok e)) .undo) .redo).shapes = s.shapes ++ [sh] ∧
    (step (step (step s (.upL tok e)) .undo) .redo).undo = s.shapes :: s.undo ∧
    (step (step (step s (.upL tok e)) .undo) .redo).redo = [] ∧
    (step (step (step s (.upL tok e)) .undo) .redo).next = s.next + 1 := by
  have e1 := release_success s tok e sh h1 h2 hc
  have he1 : (step s (.upL tok e)).editable = true := (congrArg St.editable e1).trans he
  have hu1 : (step s (.upL tok e)).undo = s.shapes :: s.undo := congrArg St.undo e1
  have hs1 : (step s (.upL tok e)).shapes = s.shapes ++ [sh] := congrArg St.shapes e1
  have hr1 : (step s (.upL tok e)).redo = [] := congrArg St.redo e1
  have hn1 : (step s (.upL tok e)).next = s.next + 1 := congrArg St.next e1
  obtain ⟨b1, b2, b3, b4, b5⟩ := undo_step (step s (.upL tok e)) s.shapes s.undo he1 hu1
  have he2 : (step (step s (.upL tok e)) .undo).editable = true := by
    show (doUndo (clearOut (step s (.upL tok e)))).editable = true
    unfold doUndo
    have h4 : ¬ (clearOut (step s (.upL tok e))).editable = false := by
      intro h
      have h5 : (step s (.upL tok e)).editable = false := h
      rw [he1] at h5
      cases h5
    rw [ite_eq_right h4]
    have hu' : (clearOut (step s (.upL tok e))).undo = s.shapes :: s.undo := hu1
    rw [hu']
    exact he1
  have hr2 : (step (step s (.upL tok e)) .undo).redo = [s.shapes ++ [sh]] := by
    rw [b3, hs1, hr1]
  obtain ⟨c1, c2, c3, c4, c5⟩ :=
    redo_step (step (step s (.upL tok e)) .undo) (s.shapes ++ [sh]) [] he2 hr2
  refine ⟨b1, b2, hr2, c1, ?_, c3, ?_⟩
  · rw [c2, b1, b2]
  · rw [c4, b4, hn1]

/-- Empty source leaves S, U, R and N unchanged and reports no Changed. -/
theorem redo_empty (s : St) (he : s.editable = true) (hr : s.redo = []) :
    (step s .redo).shapes = s.shapes ∧ (step s .redo).undo = s.undo ∧ (step s .redo).redo = s.redo ∧
    (step s .redo).next = s.next ∧ (step s .redo).changed = false := by
  show (doRedo (clearOut s)).shapes = s.shapes ∧ (doRedo (clearOut s)).undo = s.undo ∧
    (doRedo (clearOut s)).redo = s.redo ∧ (doRedo (clearOut s)).next = s.next ∧
    (doRedo (clearOut s)).changed = false
  unfold doRedo
  have h1 : ¬ (clearOut s).editable = false := by
    intro h
    have h2 : s.editable = false := h
    rw [he] at h2
    cases h2
  rw [ite_eq_right h1]
  have hr' : (clearOut s).redo = [] := hr
  rw [hr']
  exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-! ### Counter monotonicity -/

theorem counter_mono_editable (s : St) (b : Bool) : s.counter ≤ (doEditable s b).counter := by
  unfold doEditable
  by_cases h1 : b = s.editable
  · rw [ite_eq_left h1]
    exact Nat.le_refl _
  · rw [ite_eq_right h1]
    by_cases h2 : b = true
    · rw [ite_eq_left h2]
      exact Nat.le_refl _
    · rw [ite_eq_right h2]
      exact Nat.le_refl _

theorem counter_mono_tool (s : St) (t : Tool) : s.counter ≤ (doTool s t).counter := by
  unfold doTool
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact Nat.le_refl _
  · rw [ite_eq_right h1]
    by_cases h2 : t = s.tool
    · rw [ite_eq_left h2]
      exact Nat.le_refl _
    · rw [ite_eq_right h2]
      exact Nat.le_refl _

theorem counter_mono_downL (s : St) (p : Pt) : s.counter ≤ (doDownL s p).counter := by
  unfold doDownL
  by_cases hg : s.editable = true ∧ s.left = 0 ∧ s.bounds = true ∧ s.tool ≠ .select
  · rw [ite_eq_left hg]
    cases hi : issue? s with
    | none => exact Nat.le_refl _
    | some k =>
      have hk := (issue_fresh s k hi).1
      show s.counter ≤ k
      omega
  · rw [ite_eq_right hg]
    exact Nat.le_refl _

theorem counter_mono_downM (s : St) : s.counter ≤ (doDownM s).counter := by
  unfold doDownM
  by_cases hm : s.middle ≠ 0
  · rw [ite_eq_left hm]
    exact Nat.le_refl _
  · rw [ite_eq_right hm]
    cases hi : issue? s with
    | none => exact Nat.le_refl _
    | some k =>
      have hk := (issue_fresh s k hi).1
      show s.counter ≤ k
      omega

theorem counter_mono_moveL (s : St) (tok : Nat) (p : Pt) : s.counter ≤ (doMoveL s tok p).counter := by
  unfold doMoveL
  by_cases h1 : s.middle = 0 ∧ s.left ≠ 0 ∧ tok = s.left ∧ s.bounds = true
  · rw [ite_eq_left h1]
    exact Nat.le_refl _
  · rw [ite_eq_right h1]
    exact Nat.le_refl _

theorem counter_mono_upL (s : St) (tok : Nat) (e : Pt) : s.counter ≤ (doUpL s tok e).counter := by
  unfold doUpL
  by_cases h1 : tok ≠ 0 ∧ tok = s.left
  · rw [ite_eq_left h1]
    cases hv : convert s.tool s.start (endpoint s e) (finalPath s e).reverse with
    | none => exact Nat.le_refl _
    | some sh => exact Nat.le_refl _
  · rw [ite_eq_right h1]
    exact Nat.le_refl _

theorem counter_mono_upM (s : St) (tok : Nat) : s.counter ≤ (doUpM s tok).counter := by
  unfold doUpM
  by_cases h1 : tok ≠ 0 ∧ tok = s.middle
  · rw [ite_eq_left h1]
    exact Nat.le_refl _
  · rw [ite_eq_right h1]
    exact Nat.le_refl _

theorem counter_mono_undo (s : St) : s.counter ≤ (doUndo s).counter := by
  unfold doUndo
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact Nat.le_refl _
  · rw [ite_eq_right h1]
    cases hu : s.undo with
    | nil => exact Nat.le_refl _
    | cons p tl => exact Nat.le_refl _

theorem counter_mono_redo (s : St) : s.counter ≤ (doRedo s).counter := by
  unfold doRedo
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact Nat.le_refl _
  · rw [ite_eq_right h1]
    cases hu : s.redo with
    | nil => exact Nat.le_refl _
    | cons p tl => exact Nat.le_refl _

/-- No command rewinds the token counter, so an old token never becomes valid again. -/
theorem counter_mono (s : St) (c : Cmd) : s.counter ≤ (step s c).counter := by
  cases c with
  | reject => exact Nat.le_refl _
  | setBounds b => exact Nat.le_refl _
  | setEditable b => exact counter_mono_editable (clearOut s) b
  | setTool t => exact counter_mono_tool (clearOut s) t
  | downL p => exact counter_mono_downL (clearOut s) p
  | downM => exact counter_mono_downM (clearOut s)
  | moveL tok p => exact counter_mono_moveL (clearOut s) tok p
  | moveM tok => exact Nat.le_refl _
  | upL tok e => exact counter_mono_upL (clearOut s) tok e
  | upM tok => exact counter_mono_upM (clearOut s) tok
  | cancel => exact Nat.le_refl _
  | undo => exact counter_mono_undo (clearOut s)
  | redo => exact counter_mono_redo (clearOut s)

/-! ### Navigation never touches history

Pan, zoom and layout are camera and binding changes: the model has no command
that edits the document for them, and zoom (`Zoom_In`, `Zoom_Out`) lives in the
document camera outside this transition system. The commands that stand for
layout and the middle capture (`setBounds`, `downM`, `moveM`, `upM`) leave the
shapes, both stacks, the next ID and the output flags alone, for every state
(editable or not). -/

def Navigation : Cmd → Prop
  | .setBounds _ => True
  | .downM => True
  | .moveM _ => True
  | .upM _ => True
  | _ => False

theorem nav_downM (s : St) :
    (doDownM s).shapes = s.shapes ∧ (doDownM s).undo = s.undo ∧ (doDownM s).redo = s.redo ∧
    (doDownM s).next = s.next ∧ (doDownM s).changed = s.changed ∧ (doDownM s).added = s.added := by
  unfold doDownM
  by_cases hm : s.middle ≠ 0
  · rw [ite_eq_left hm]
    exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  · rw [ite_eq_right hm]
    cases hi : issue? s with
    | none => exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
    | some k => exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem nav_upM (s : St) (tok : Nat) :
    (doUpM s tok).shapes = s.shapes ∧ (doUpM s tok).undo = s.undo ∧ (doUpM s tok).redo = s.redo ∧
    (doUpM s tok).next = s.next ∧ (doUpM s tok).changed = s.changed ∧
    (doUpM s tok).added = s.added := by
  unfold doUpM
  by_cases h1 : tok ≠ 0 ∧ tok = s.middle
  · rw [ite_eq_left h1]
    exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  · rw [ite_eq_right h1]
    exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem navigation_preserves_history (s : St) (c : Cmd) (hn : Navigation c) :
    (step s c).shapes = s.shapes ∧ (step s c).undo = s.undo ∧ (step s c).redo = s.redo ∧
    (step s c).next = s.next ∧ (step s c).changed = false ∧ (step s c).added = none := by
  cases c with
  | reject => exact False.elim hn
  | setBounds b => exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  | setEditable b => exact False.elim hn
  | setTool t => exact False.elim hn
  | downL p => exact False.elim hn
  | downM => exact nav_downM (clearOut s)
  | moveL tok p => exact False.elim hn
  | moveM tok => exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  | upL tok e => exact False.elim hn
  | upM tok => exact nav_upM (clearOut s) tok
  | cancel => exact False.elim hn
  | undo => exact False.elim hn
  | redo => exact False.elim hn

/-! ### Capture invariants across every command -/

theorem leftOk_editable (s : St) (b : Bool) (h : LeftOk s) : LeftOk (doEditable s b) := by
  unfold doEditable
  by_cases h1 : b = s.editable
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    by_cases h2 : b = true
    · rw [ite_eq_left h2]
      exact fun hl => ⟨rfl, (h hl).2⟩
    · rw [ite_eq_right h2]
      exact fun hl => (hl rfl).elim

theorem leftOk_tool (s : St) (t : Tool) (h : LeftOk s) : LeftOk (doTool s t) := by
  unfold doTool
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    by_cases h2 : t = s.tool
    · rw [ite_eq_left h2]
      exact h
    · rw [ite_eq_right h2]
      exact fun hl => (hl rfl).elim

theorem leftOk_downL (s : St) (p : Pt) (h : LeftOk s) : LeftOk (doDownL s p) := by
  unfold doDownL
  by_cases hg : s.editable = true ∧ s.left = 0 ∧ s.bounds = true ∧ s.tool ≠ .select
  · rw [ite_eq_left hg]
    cases hi : issue? s with
    | none => exact h
    | some k => exact fun _ => ⟨hg.1, hg.2.2.2⟩
  · rw [ite_eq_right hg]
    exact h

theorem leftOk_downM (s : St) (h : LeftOk s) : LeftOk (doDownM s) := by
  unfold doDownM
  by_cases hm : s.middle ≠ 0
  · rw [ite_eq_left hm]
    exact h
  · rw [ite_eq_right hm]
    cases hi : issue? s with
    | none => exact h
    | some k => exact h

theorem leftOk_moveL (s : St) (tok : Nat) (p : Pt) (h : LeftOk s) : LeftOk (doMoveL s tok p) := by
  unfold doMoveL
  by_cases h1 : s.middle = 0 ∧ s.left ≠ 0 ∧ tok = s.left ∧ s.bounds = true
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    exact h

theorem leftOk_upL (s : St) (tok : Nat) (e : Pt) (h : LeftOk s) : LeftOk (doUpL s tok e) := by
  unfold doUpL
  by_cases h1 : tok ≠ 0 ∧ tok = s.left
  · rw [ite_eq_left h1]
    cases hv : convert s.tool s.start (endpoint s e) (finalPath s e).reverse with
    | none => exact fun hl => (hl rfl).elim
    | some sh => exact fun hl => (hl rfl).elim
  · rw [ite_eq_right h1]
    exact h

theorem leftOk_upM (s : St) (tok : Nat) (h : LeftOk s) : LeftOk (doUpM s tok) := by
  unfold doUpM
  by_cases h1 : tok ≠ 0 ∧ tok = s.middle
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    exact h

theorem leftOk_undo (s : St) (h : LeftOk s) : LeftOk (doUndo s) := by
  unfold doUndo
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    cases hu : s.undo with
    | nil => exact fun hl => (hl rfl).elim
    | cons p tl => exact fun hl => (hl rfl).elim

theorem leftOk_redo (s : St) (h : LeftOk s) : LeftOk (doRedo s) := by
  unfold doRedo
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    cases hu : s.redo with
    | nil => exact fun hl => (hl rfl).elim
    | cons p tl => exact fun hl => (hl rfl).elim

/-- A left capture implies edits are enabled and the tool is not Select, after every command. -/
theorem leftOk_step (s : St) (c : Cmd) (h : LeftOk s) : LeftOk (step s c) := by
  have hc : LeftOk (clearOut s) := h
  cases c with
  | reject => exact h
  | setBounds b => exact hc
  | setEditable b => exact leftOk_editable (clearOut s) b hc
  | setTool t => exact leftOk_tool (clearOut s) t hc
  | downL p => exact leftOk_downL (clearOut s) p hc
  | downM => exact leftOk_downM (clearOut s) hc
  | moveL tok p => exact leftOk_moveL (clearOut s) tok p hc
  | moveM tok => exact hc
  | upL tok e => exact leftOk_upL (clearOut s) tok e hc
  | upM tok => exact leftOk_upM (clearOut s) tok hc
  | cancel => exact fun hl => (hl rfl).elim
  | undo => exact leftOk_undo (clearOut s) hc
  | redo => exact leftOk_redo (clearOut s) hc

/-- Path law: without a left capture the path is empty; with one, a Pen path starts at
the start, ends at the current sample, and any other tool keeps no path. -/
def PathOk (s : St) : Prop :=
  (s.left = 0 → s.path = []) ∧
  (s.left ≠ 0 → s.tool = .pen → s.path.head? = some s.cur ∧ s.path.reverse.head? = some s.start) ∧
  (s.left ≠ 0 → s.tool ≠ .pen → s.path = [])

theorem pathOk_of_dropped (s : St) (hl : s.left = 0) (hp : s.path = []) : PathOk s :=
  ⟨fun _ => hp, fun hn => (hn hl).elim, fun hn => (hn hl).elim⟩

/-- Appending one sample keeps the first sample. -/
theorem cons_first (path : List Pt) (p p0 : Pt) (h : path.reverse.head? = some p0) :
    (p :: path).reverse.head? = some p0 := by
  rw [List.reverse_cons]
  cases hp : path.reverse with
  | nil => rw [hp] at h; simp at h
  | cons a rest =>
    rw [hp] at h
    simp at h
    simp [h]

theorem pathOk_editable (s : St) (b : Bool) (h : PathOk s) : PathOk (doEditable s b) := by
  unfold doEditable
  by_cases h1 : b = s.editable
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    by_cases h2 : b = true
    · rw [ite_eq_left h2]
      exact h
    · rw [ite_eq_right h2]
      refine pathOk_of_dropped _ ?_ ?_ <;> rfl

theorem pathOk_tool (s : St) (t : Tool) (h : PathOk s) : PathOk (doTool s t) := by
  unfold doTool
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    by_cases h2 : t = s.tool
    · rw [ite_eq_left h2]
      exact h
    · rw [ite_eq_right h2]
      refine pathOk_of_dropped _ ?_ ?_ <;> rfl

theorem pathOk_downL (s : St) (p : Pt) (h : PathOk s) : PathOk (doDownL s p) := by
  unfold doDownL
  by_cases hg : s.editable = true ∧ s.left = 0 ∧ s.bounds = true ∧ s.tool ≠ .select
  · rw [ite_eq_left hg]
    cases hi : issue? s with
    | none => exact h
    | some k =>
      have hk := (issue_fresh s k hi).1
      refine ⟨?_, ?_, ?_⟩
      · intro hz
        have hz' : k = 0 := hz
        omega
      · intro _ ht
        have ht' : s.tool = .pen := ht
        show (seed s p).head? = some p ∧ (seed s p).reverse.head? = some p
        have e : seed s p = [p] := by
          unfold seed
          rw [ite_eq_left ht']
        rw [e]
        exact ⟨rfl, rfl⟩
      · intro _ ht
        have ht' : ¬ s.tool = .pen := ht
        show seed s p = []
        unfold seed
        rw [ite_eq_right ht']
  · rw [ite_eq_right hg]
    exact h

theorem pathOk_downM (s : St) (h : PathOk s) : PathOk (doDownM s) := by
  unfold doDownM
  by_cases hm : s.middle ≠ 0
  · rw [ite_eq_left hm]
    exact h
  · rw [ite_eq_right hm]
    cases hi : issue? s with
    | none => exact h
    | some k => exact h

theorem pathOk_moveL (s : St) (tok : Nat) (p : Pt) (h : PathOk s) : PathOk (doMoveL s tok p) := by
  unfold doMoveL
  by_cases h1 : s.middle = 0 ∧ s.left ≠ 0 ∧ tok = s.left ∧ s.bounds = true
  · rw [ite_eq_left h1]
    refine ⟨?_, ?_, ?_⟩
    · intro hz
      exact (h1.2.1 hz).elim
    · intro _ ht
      have ht' : s.tool = .pen := ht
      show (if s.tool = .pen then p :: s.path else s.path).head? = some p ∧
        (if s.tool = .pen then p :: s.path else s.path).reverse.head? = some s.start
      rw [ite_eq_left ht']
      exact ⟨rfl, cons_first s.path p s.start (h.2.1 h1.2.1 ht').2⟩
    · intro _ ht
      have ht' : ¬ s.tool = .pen := ht
      show (if s.tool = .pen then p :: s.path else s.path) = []
      rw [ite_eq_right ht']
      exact h.2.2 h1.2.1 ht'
  · rw [ite_eq_right h1]
    exact h

theorem pathOk_upL (s : St) (tok : Nat) (e : Pt) (h : PathOk s) : PathOk (doUpL s tok e) := by
  unfold doUpL
  by_cases h1 : tok ≠ 0 ∧ tok = s.left
  · rw [ite_eq_left h1]
    cases hv : convert s.tool s.start (endpoint s e) (finalPath s e).reverse with
    | none => refine pathOk_of_dropped _ ?_ ?_ <;> rfl
    | some sh => refine pathOk_of_dropped _ ?_ ?_ <;> rfl
  · rw [ite_eq_right h1]
    exact h

theorem pathOk_upM (s : St) (tok : Nat) (h : PathOk s) : PathOk (doUpM s tok) := by
  unfold doUpM
  by_cases h1 : tok ≠ 0 ∧ tok = s.middle
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    exact h

theorem pathOk_undo (s : St) (h : PathOk s) : PathOk (doUndo s) := by
  unfold doUndo
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    cases hu : s.undo with
    | nil => refine pathOk_of_dropped _ ?_ ?_ <;> rfl
    | cons p tl => refine pathOk_of_dropped _ ?_ ?_ <;> rfl

theorem pathOk_redo (s : St) (h : PathOk s) : PathOk (doRedo s) := by
  unfold doRedo
  by_cases h1 : s.editable = false
  · rw [ite_eq_left h1]
    exact h
  · rw [ite_eq_right h1]
    cases hu : s.redo with
    | nil => refine pathOk_of_dropped _ ?_ ?_ <;> rfl
    | cons p tl => refine pathOk_of_dropped _ ?_ ?_ <;> rfl

theorem pathOk_step (s : St) (c : Cmd) (h : PathOk s) : PathOk (step s c) := by
  have hc : PathOk (clearOut s) := h
  cases c with
  | reject => exact h
  | setBounds b => exact hc
  | setEditable b => exact pathOk_editable (clearOut s) b hc
  | setTool t => exact pathOk_tool (clearOut s) t hc
  | downL p => exact pathOk_downL (clearOut s) p hc
  | downM => exact pathOk_downM (clearOut s) hc
  | moveL tok p => exact pathOk_moveL (clearOut s) tok p hc
  | moveM tok => exact hc
  | upL tok e => exact pathOk_upL (clearOut s) tok e hc
  | upM tok => exact pathOk_upM (clearOut s) tok hc
  | cancel =>
    refine pathOk_of_dropped _ ?_ ?_ <;> rfl
  | undo => exact pathOk_undo (clearOut s) hc
  | redo => exact pathOk_redo (clearOut s) hc

/-! ### The joint invariant over every reachable state -/

def Inv (s : St) : Prop := TokOk s ∧ LeftOk s ∧ PathOk s

theorem inv_step (s : St) (c : Cmd) (h : Inv s) : Inv (step s c) :=
  ⟨tokOk_step s c h.1, leftOk_step s c h.2.1, pathOk_step s c h.2.2⟩

/-- A fresh binding has no capture, no path and a zero counter; every later state is
the result of finitely many commands. -/
inductive Reach : St → Prop
  | fresh (s : St) (hl : s.left = 0) (hm : s.middle = 0) (hc : s.counter = 0) (hp : s.path = []) :
      Reach s
  | after (s : St) (c : Cmd) (h : Reach s) : Reach (step s c)

theorem reach_inv (s : St) (h : Reach s) : Inv s := by
  induction h with
  | fresh s hl hm hc hp =>
    refine ⟨?_, ?_, ?_⟩
    · exact ⟨by omega, by omega, fun hn => (hn hl).elim⟩
    · exact fun hn => (hn hl).elim
    · exact pathOk_of_dropped s hl hp
  | after s c _ ih => exact inv_step s c ih

/-- Read-only safety over every reachable state: no command edits the document or the tool. -/
theorem readonly_reachable (s : St) (h : Reach s) (hro : s.editable = false) (c : Cmd) :
    (step s c).shapes = s.shapes ∧ (step s c).undo = s.undo ∧ (step s c).redo = s.redo ∧
    (step s c).next = s.next ∧ (step s c).tool = s.tool :=
  readonly_frozen s c hro (reach_inv s h).2.1

/-- Tokens never repeat: after any command the counter is at least the old counter. -/
theorem reach_counter_mono (s : St) (c : Cmd) : s.counter ≤ (step s c).counter :=
  counter_mono s c

end Emaki.DrawingInput
