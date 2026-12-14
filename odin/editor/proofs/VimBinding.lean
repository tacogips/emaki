/-
  VimBinding.lean: transition and authority laws of the optional Vim binding of the
  editor engine (Odin `engine_handle_vim_key`, `engine_set_vim_enabled`,
  `engine_set_doc`; see ../vim_design.md).

  Scope. The reducer (`../vim`) and the editor primitives (`engine_apply_edit`,
  `engine_undo`/`engine_redo`, `engine_set_selection`, `engine_scroll_to_caret`) are
  inputs: `step` takes the reducer's output (consumption, effect, next modal state) and
  the primitive's explicit outcome as parameters. This file proves what the binding
  does with them, by cases. Documents are abstract identities (`Nat`) except in the
  endpoint-safety section, which reuses the scalar-snapping argument of Editor.lean.

  Assumptions (they are Odin tests, not theorems):
    * the reducer's payload matches its kind and the selection precondition holds;
    * `Outcome.applied` carries the values the editor primitive would publish and is
      only produced when the primitive does not fail;
    * the replacement primitive denies exactly a read-only, document-changing edit
      (`replaceOutcome`), which precedes every resource failure;
    * allocation, borrowed-string lifetimes and the direct/candidate storage
      classification are not modeled.

  No `sorry`, no `admit`, no new axioms.
-/

namespace Emaki.VimBinding

/-! ## Host and modal state -/

/-- Reducer effect kinds. `replace` carries whether the edit changes the document. -/
inductive Effect where
  | none
  | move (a h : Nat)
  | replace (changed : Bool)
  | undo
  | redo
  | ex (name args : Nat)

/-- Explicit outcome of the host primitive the effect was routed to. -/
inductive Outcome where
  | applied (text selA selH : Nat)
  | rejected
  | failed

/-- Observable host state. `kind`: 0 initial, 1 edit, 2 reset. `scrolled` records that
the caret was revealed by the last key. -/
structure Host where
  rev : Nat
  kind : Nat
  trOld : Nat
  trNew : Nat
  text : Nat
  selA : Nat
  selH : Nat
  scrolled : Bool
  readOnly : Bool

structure Result (M : Type) where
  modal : Option M
  host : Host
  consumed : Bool
  ex : Option (Nat × Nat)
  err : Bool

/-! ## Editor primitives (abstract) -/

/-- The read-only filter runs first: a changing edit is denied, whatever else would
happen. An empty edit is never denied. -/
def deny (ro changed : Bool) : Bool := ro && changed

def replaceOutcome (ro changed : Bool) (o : Outcome) : Outcome :=
  match deny ro changed with
  | true => Outcome.rejected
  | false => o

def reveal (h : Host) : Host := { h with scrolled := true }

def applyEdit (h : Host) (text selA selH : Nat) : Host :=
  { h with text := text, selA := selA, selH := selH, rev := h.rev + 1,
           kind := 1, trOld := h.rev, trNew := h.rev + 1 }

def restoreHost (h : Host) (text selA selH : Nat) : Host :=
  { h with text := text, selA := selA, selH := selH, rev := h.rev + 1,
           kind := 2, trOld := h.rev, trNew := h.rev + 1, scrolled := true }

/-! ## The binding -/

def okR {M : Type} (m : M) (c : Bool) (h : Host) (ex : Option (Nat × Nat)) : Result M :=
  { modal := Option.some m, host := h, consumed := c, ex := ex, err := false }

/-- A recoverable error is the identity on both persistent states. -/
def failR {M : Type} (old : M) (h : Host) : Result M :=
  { modal := Option.some old, host := h, consumed := false, ex := Option.none, err := true }

def restoreStep {M : Type} (old next : M) (c : Bool) (o : Outcome) (h : Host) : Result M :=
  match o with
  | Outcome.applied t a b => okR next c (restoreHost h t a b) Option.none
  | Outcome.rejected => okR next c h Option.none
  | Outcome.failed => failR old h

/-- One enabled or disabled key: `m` is the modal state (none = disabled), `c`, `eff`,
`next` the reducer's output, `o` the host primitive's outcome. -/
def step {M : Type} (m : Option M) (c : Bool) (eff : Effect) (next : M) (o : Outcome)
    (h : Host) : Result M :=
  match m with
  | Option.none =>
    { modal := Option.none, host := h, consumed := false, ex := Option.none, err := false }
  | Option.some old =>
    match eff with
    | Effect.none => okR next c h Option.none
    | Effect.move a b => okR next c (reveal { h with selA := a, selH := b }) Option.none
    | Effect.replace changed =>
      match replaceOutcome h.readOnly changed o with
      | Outcome.applied t a b => okR next c (reveal (applyEdit h t a b)) Option.none
      | Outcome.rejected => okR next c (reveal h) Option.none
      | Outcome.failed => failR old h
    | Effect.undo => restoreStep old next c o h
    | Effect.redo => restoreStep old next c o h
    | Effect.ex n a => okR next c h (Option.some (n, a))

/-! ## Disabled identity -/

theorem disabled_identity {M : Type} (c : Bool) (eff : Effect) (next : M) (o : Outcome)
    (h : Host) :
    (step Option.none c eff next o h).modal = Option.none ∧
    (step Option.none c eff next o h).host = h ∧
    (step Option.none c eff next o h).consumed = false ∧
    (step Option.none c eff next o h).ex = Option.none ∧
    (step Option.none c eff next o h).err = false := by
  simp [step]

/-! ## Exact forwarding of Ex output and consumption -/

theorem ex_forwarded {M : Type} (old next : M) (c : Bool) (n a : Nat) (o : Outcome) (h : Host) :
    (step (Option.some old) c (Effect.ex n a) next o h).ex = Option.some (n, a) ∧
    (step (Option.some old) c (Effect.ex n a) next o h).consumed = c ∧
    (step (Option.some old) c (Effect.ex n a) next o h).host = h ∧
    (step (Option.some old) c (Effect.ex n a) next o h).modal = Option.some next ∧
    (step (Option.some old) c (Effect.ex n a) next o h).err = false := by
  simp [step, okR]

/-- Pass-through and `None` effects commit the controller state and touch nothing else,
scroll included. -/
theorem none_effect_commits_only_modal {M : Type} (old next : M) (c : Bool) (o : Outcome)
    (h : Host) :
    (step (Option.some old) c Effect.none next o h).modal = Option.some next ∧
    (step (Option.some old) c Effect.none next o h).host = h ∧
    (step (Option.some old) c Effect.none next o h).consumed = c ∧
    (step (Option.some old) c Effect.none next o h).ex = Option.none := by
  simp [step, okR]

/-! ## Move: selection, reveal, no revision change -/

theorem move_effect {M : Type} (old next : M) (c : Bool) (a b : Nat) (o : Outcome) (h : Host) :
    (step (Option.some old) c (Effect.move a b) next o h).host.selA = a ∧
    (step (Option.some old) c (Effect.move a b) next o h).host.selH = b ∧
    (step (Option.some old) c (Effect.move a b) next o h).host.scrolled = true ∧
    (step (Option.some old) c (Effect.move a b) next o h).host.rev = h.rev ∧
    (step (Option.some old) c (Effect.move a b) next o h).host.text = h.text ∧
    (step (Option.some old) c (Effect.move a b) next o h).host.kind = h.kind ∧
    (step (Option.some old) c (Effect.move a b) next o h).modal = Option.some next := by
  simp [step, okR, reveal]

/-! ## Replace: read-only protection with reveal, applied delta, failure identity -/

/-- Read-only denies a changing replacement: text, revision and transition are
preserved, the caret is still revealed and the controller state still advances. -/
theorem readonly_replace_protected {M : Type} (old next : M) (c : Bool) (o : Outcome)
    (h : Host) (hro : h.readOnly = true) :
    (step (Option.some old) c (Effect.replace true) next o h).host.text = h.text ∧
    (step (Option.some old) c (Effect.replace true) next o h).host.rev = h.rev ∧
    (step (Option.some old) c (Effect.replace true) next o h).host.kind = h.kind ∧
    (step (Option.some old) c (Effect.replace true) next o h).host.trOld = h.trOld ∧
    (step (Option.some old) c (Effect.replace true) next o h).host.trNew = h.trNew ∧
    (step (Option.some old) c (Effect.replace true) next o h).host.selA = h.selA ∧
    (step (Option.some old) c (Effect.replace true) next o h).host.selH = h.selH ∧
    (step (Option.some old) c (Effect.replace true) next o h).host.scrolled = true ∧
    (step (Option.some old) c (Effect.replace true) next o h).modal = Option.some next ∧
    (step (Option.some old) c (Effect.replace true) next o h).consumed = c ∧
    (step (Option.some old) c (Effect.replace true) next o h).err = false := by
  simp [step, okR, replaceOutcome, deny, reveal, hro]

/-- An accepted replacement bumps the revision once and publishes an Edit certificate. -/
theorem replace_applied {M : Type} (old next : M) (c changed : Bool) (t a b : Nat) (h : Host)
    (hallow : deny h.readOnly changed = false) :
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).host.rev
      = h.rev + 1 ∧
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).host.kind
      = 1 ∧
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).host.trOld
      = h.rev ∧
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).host.trNew
      = h.rev + 1 ∧
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).host.text
      = t ∧
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).host.selA
      = a ∧
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).host.selH
      = b ∧
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).host.scrolled
      = true ∧
    (step (Option.some old) c (Effect.replace changed) next (Outcome.applied t a b) h).modal
      = Option.some next := by
  simp [step, okR, replaceOutcome, reveal, applyEdit, hallow]

/-- A non-error rejection preserves revision and transition and still reveals. -/
theorem replace_rejected {M : Type} (old next : M) (c changed : Bool) (h : Host) :
    (step (Option.some old) c (Effect.replace changed) next Outcome.rejected h).host.rev = h.rev ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.rejected h).host.kind
      = h.kind ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.rejected h).host.text
      = h.text ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.rejected h).host.scrolled
      = true ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.rejected h).modal
      = Option.some next ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.rejected h).err = false := by
  cases hc : deny h.readOnly changed <;> simp [step, okR, replaceOutcome, reveal, hc]

/-- A resource error after the filter is the identity on both persistent states and
publishes nothing. -/
theorem replace_failure_identity {M : Type} (old next : M) (c changed : Bool) (h : Host)
    (hallow : deny h.readOnly changed = false) :
    (step (Option.some old) c (Effect.replace changed) next Outcome.failed h).modal
      = Option.some old ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.failed h).host = h ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.failed h).consumed = false ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.failed h).ex
      = Option.none ∧
    (step (Option.some old) c (Effect.replace changed) next Outcome.failed h).err = true := by
  simp [step, failR, replaceOutcome, hallow]

/-- After successful key reduction the host filter denies a changing edit before
    applying the primitive. This does not rule out earlier controller allocation errors. -/
theorem denied_edit_is_not_an_error {M : Type} (old next : M) (c : Bool) (o : Outcome)
    (h : Host) (hro : h.readOnly = true) :
    (step (Option.some old) c (Effect.replace true) next o h).err = false := by
  simp [step, okR, replaceOutcome, deny, reveal, hro]

/-! ## History restore: authority independent of writability -/

theorem restore_applied {M : Type} (old next : M) (c : Bool) (t a b : Nat) (h : Host) :
    (step (Option.some old) c Effect.undo next (Outcome.applied t a b) h).host.rev = h.rev + 1 ∧
    (step (Option.some old) c Effect.undo next (Outcome.applied t a b) h).host.kind = 2 ∧
    (step (Option.some old) c Effect.undo next (Outcome.applied t a b) h).host.trOld = h.rev ∧
    (step (Option.some old) c Effect.undo next (Outcome.applied t a b) h).host.trNew
      = h.rev + 1 ∧
    (step (Option.some old) c Effect.undo next (Outcome.applied t a b) h).host.text = t ∧
    (step (Option.some old) c Effect.undo next (Outcome.applied t a b) h).host.scrolled = true ∧
    (step (Option.some old) c Effect.redo next (Outcome.applied t a b) h).host.rev = h.rev + 1 ∧
    (step (Option.some old) c Effect.redo next (Outcome.applied t a b) h).host.kind = 2 ∧
    (step (Option.some old) c Effect.redo next (Outcome.applied t a b) h).host.text = t ∧
    (step (Option.some old) c Effect.redo next (Outcome.applied t a b) h).modal
      = Option.some next := by
  simp [step, restoreStep, okR, restoreHost]

/-- Empty history: consumed, nothing changes, no reveal. -/
theorem restore_empty {M : Type} (old next : M) (c : Bool) (h : Host) :
    (step (Option.some old) c Effect.undo next Outcome.rejected h).host = h ∧
    (step (Option.some old) c Effect.redo next Outcome.rejected h).host = h ∧
    (step (Option.some old) c Effect.undo next Outcome.rejected h).modal = Option.some next ∧
    (step (Option.some old) c Effect.undo next Outcome.rejected h).consumed = c := by
  simp [step, restoreStep, okR]

theorem restore_failure_identity {M : Type} (old next : M) (c : Bool) (h : Host) :
    (step (Option.some old) c Effect.undo next Outcome.failed h).modal = Option.some old ∧
    (step (Option.some old) c Effect.undo next Outcome.failed h).host = h ∧
    (step (Option.some old) c Effect.undo next Outcome.failed h).err = true ∧
    (step (Option.some old) c Effect.redo next Outcome.failed h).modal = Option.some old ∧
    (step (Option.some old) c Effect.redo next Outcome.failed h).host = h ∧
    (step (Option.some old) c Effect.redo next Outcome.failed h).err = true := by
  simp [step, restoreStep, failR]

/-- The published values of a restore do not depend on the read-only flag. -/
theorem restore_ignores_read_only {M : Type} (old next : M) (c ro : Bool) (o : Outcome)
    (h : Host) :
    (step (Option.some old) c Effect.undo next o { h with readOnly := ro }).host.text
      = (step (Option.some old) c Effect.undo next o h).host.text ∧
    (step (Option.some old) c Effect.undo next o { h with readOnly := ro }).host.rev
      = (step (Option.some old) c Effect.undo next o h).host.rev ∧
    (step (Option.some old) c Effect.undo next o { h with readOnly := ro }).consumed
      = (step (Option.some old) c Effect.undo next o h).consumed ∧
    (step (Option.some old) c Effect.redo next o { h with readOnly := ro }).host.text
      = (step (Option.some old) c Effect.redo next o h).host.text ∧
    (step (Option.some old) c Effect.redo next o { h with readOnly := ro }).host.rev
      = (step (Option.some old) c Effect.redo next o h).host.rev := by
  cases o <;> simp [step, restoreStep, okR, failR, restoreHost]

/-! ## Revision deltas -/

/-- Only an accepted replacement and a performed restore change the revision, by one. -/
theorem no_revision_change_without_text_authority {M : Type} (old next : M) (c : Bool)
    (a b n m : Nat) (o : Outcome) (h : Host) :
    (step (Option.some old) c Effect.none next o h).host.rev = h.rev ∧
    (step (Option.some old) c (Effect.move a b) next o h).host.rev = h.rev ∧
    (step (Option.some old) c (Effect.ex n m) next o h).host.rev = h.rev ∧
    (step Option.none c Effect.undo next o h).host.rev = h.rev := by
  simp [step, okR, reveal]

theorem revision_step_at_most_one {M : Type} (m : Option M) (c : Bool) (eff : Effect) (next : M)
    (o : Outcome) (h : Host) :
    (step m c eff next o h).host.rev = h.rev ∨ (step m c eff next o h).host.rev = h.rev + 1 := by
  cases m with
  | none => simp [step]
  | some old =>
    cases eff with
    | none => simp [step, okR]
    | move a b => simp [step, okR, reveal]
    | ex n a => simp [step, okR]
    | replace changed =>
      cases o with
      | applied t a b =>
        cases hc : deny h.readOnly changed <;>
          simp [step, okR, replaceOutcome, reveal, applyEdit, hc]
      | rejected =>
        cases hc : deny h.readOnly changed <;> simp [step, okR, replaceOutcome, reveal, hc]
      | failed =>
        cases hc : deny h.readOnly changed <;> simp [step, okR, failR, replaceOutcome, reveal, hc]
    | undo =>
      cases o <;> simp [step, restoreStep, okR, failR, restoreHost]
    | redo =>
      cases o <;> simp [step, restoreStep, okR, failR, restoreHost]

/-! ## Enable / disable and document-boundary laws -/

/-- `toggle`: `cap` is the largest revision value; an exhausted revision is an error
that changes nothing. A fresh controller is `fresh`. -/
def toggle {M : Type} (cap : Nat) (m : Option M) (enable : Bool) (fresh : M) (h : Host) :
    Option M × Host × Bool :=
  if h.rev = cap then (m, h, true)
  else
    (if enable then
      (match m with
       | Option.some x => Option.some x
       | Option.none => Option.some fresh)
     else Option.none,
     { h with rev := h.rev + 1 }, false)

theorem toggle_overflow_identity {M : Type} (cap : Nat) (m : Option M) (b : Bool) (fresh : M)
    (h : Host) (hcap : h.rev = cap) :
    toggle cap m b fresh h = (m, h, true) := by
  simp [toggle, hcap]

theorem toggle_enable_keeps_or_starts_fresh {M : Type} (cap : Nat) (old fresh : M) (h : Host)
    (hcap : h.rev ≠ cap) :
    (toggle cap (Option.some old) true fresh h).1 = Option.some old ∧
    (toggle cap Option.none true fresh h).1 = Option.some fresh ∧
    (toggle cap (Option.some old) false fresh h).1 = Option.none ∧
    (toggle cap Option.none false fresh h).1 = Option.none := by
  simp [toggle, hcap]

/-- A toggle changes only the revision: the last document transition is preserved by
value and may predate the revision. -/
theorem toggle_only_bumps_revision {M : Type} (cap : Nat) (m : Option M) (b : Bool) (fresh : M)
    (h : Host) (hcap : h.rev ≠ cap) :
    (toggle cap m b fresh h).2.1.rev = h.rev + 1 ∧
    (toggle cap m b fresh h).2.1.kind = h.kind ∧
    (toggle cap m b fresh h).2.1.trOld = h.trOld ∧
    (toggle cap m b fresh h).2.1.trNew = h.trNew ∧
    (toggle cap m b fresh h).2.1.text = h.text ∧
    (toggle cap m b fresh h).2.1.selA = h.selA ∧
    (toggle cap m b fresh h).2.1.selH = h.selH ∧
    (toggle cap m b fresh h).2.2 = false := by
  simp [toggle, hcap]

/-- A successful load: present controllers go through the document-boundary hook, absent
ones stay absent; the host publishes a Reset and bumps the revision once. -/
def setDoc {M : Type} (boundary : M → M) (m : Option M) (text : Nat) (h : Host) :
    Option M × Host :=
  (m.map boundary,
   { h with text := text, selA := 0, selH := 0, rev := h.rev + 1, kind := 2,
            trOld := h.rev, trNew := h.rev + 1, scrolled := false })

theorem set_doc_boundary {M : Type} (boundary : M → M) (x : M) (text : Nat) (h : Host) :
    (setDoc boundary (Option.some x) text h).1 = Option.some (boundary x) ∧
    (setDoc boundary Option.none text h).1 = Option.none ∧
    (setDoc boundary (Option.some x) text h).2.rev = h.rev + 1 ∧
    (setDoc boundary (Option.some x) text h).2.kind = 2 ∧
    (setDoc boundary (Option.some x) text h).2.selA = 0 ∧
    (setDoc boundary (Option.some x) text h).2.selH = 0 := by
  simp [setDoc]

/-- Blur is a pure modal event: the host is untouched. -/
def blurStep {M : Type} (blur : M → M) (m : Option M) (h : Host) : Option M × Host :=
  (m.map blur, h)

theorem blur_host_identity {M : Type} (blur : M → M) (m : Option M) (h : Host) :
    (blurStep blur m h).2 = h ∧ (blurStep blur Option.none h).1 = Option.none := by
  simp [blurStep]

/-! ## Text permission -/

/-- `engine_allows_text_input`: writable and (disabled or the controller permits). -/
def allowsText (readOnly : Bool) (enabled : Bool) (controller : Bool) : Bool :=
  (!readOnly) && ((!enabled) || controller)

theorem allows_text_disabled_equals_writable (ro ctl : Bool) :
    allowsText ro false ctl = !ro := by
  cases ro <;> simp [allowsText]

theorem allows_text_read_only_false (en ctl : Bool) : allowsText true en ctl = false := by
  simp [allowsText]

theorem allows_text_enabled (ro ctl : Bool) : allowsText ro true ctl = ((!ro) && ctl) := by
  simp [allowsText]

/-! ## Endpoint safety (scalar snapping) -/

/-- Byte length of a list of scalars. -/
def bytes {α : Type} (w : α → Nat) : List α → Nat
  | []      => 0
  | x :: xs => w x + bytes w xs

/-- `IsB w xs p`: `p` is a prefix byte sum of `xs` (a scalar boundary), 0 included. -/
inductive IsB {α : Type} (w : α → Nat) : List α → Nat → Prop
  | zero (xs : List α) : IsB w xs 0
  | cons (x : α) (xs : List α) (p : Nat) : IsB w xs p → IsB w (x :: xs) (w x + p)

/-- Largest boundary at or below `p` (`document_clamp_char_boundary`). -/
def snap {α : Type} (w : α → Nat) : List α → Nat → Nat
  | [],      _ => 0
  | x :: xs, p => if w x ≤ p then w x + snap w xs (p - w x) else 0

theorem isB_le_bytes {α : Type} (w : α → Nat) {xs : List α} {p : Nat}
    (h : IsB w xs p) : p ≤ bytes w xs := by
  induction h with
  | zero xs => exact Nat.zero_le _
  | cons x xs p _ ih =>
    have e : bytes w (x :: xs) = w x + bytes w xs := rfl
    omega

theorem snap_isB {α : Type} (w : α → Nat) (xs : List α) :
    ∀ p, IsB w xs (snap w xs p) := by
  induction xs with
  | nil =>
    intro p
    have e : snap w ([] : List α) p = 0 := rfl
    rw [e]
    exact IsB.zero []
  | cons x xs ih =>
    intro p
    by_cases h : w x ≤ p
    · have e : snap w (x :: xs) p = w x + snap w xs (p - w x) := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_left h]
      rw [e]
      exact IsB.cons x xs _ (ih (p - w x))
    · have e : snap w (x :: xs) p = 0 := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_right h]
      rw [e]
      exact IsB.zero _

theorem snap_le {α : Type} (w : α → Nat) (xs : List α) :
    ∀ p, snap w xs p ≤ p := by
  induction xs with
  | nil =>
    intro p
    have e : snap w ([] : List α) p = 0 := rfl
    omega
  | cons x xs ih =>
    intro p
    by_cases h : w x ≤ p
    · have e : snap w (x :: xs) p = w x + snap w xs (p - w x) := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_left h]
      have := ih (p - w x)
      omega
    · have e : snap w (x :: xs) p = 0 := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_right h]
      omega

theorem snap_le_bytes {α : Type} (w : α → Nat) (xs : List α) :
    ∀ p, snap w xs p ≤ bytes w xs := by
  intro p
  exact isB_le_bytes w (snap_isB w xs p)

theorem clamp_of_isB {α : Type} (w : α → Nat) {xs : List α} {p : Nat}
    (h : IsB w xs p) : min p (bytes w xs) = p := by
  have := isB_le_bytes w h
  omega

/-- Both directed endpoints of `engine_set_selection` (a Move effect, a stale visual
anchor included, or a replacement's `next_sel` such as a charwise paste cursor in the
middle of a scalar) land on scalar boundaries of the resulting text, at or below
`min request length`. Neither endpoint is sorted or swapped. -/
theorem endpoints_safe {α : Type} (w : α → Nat) (xs : List α) (anchor head : Nat) :
    IsB w xs (snap w xs anchor) ∧ IsB w xs (snap w xs head) ∧
    snap w xs anchor ≤ min anchor (bytes w xs) ∧ snap w xs head ≤ min head (bytes w xs) := by
  have ha := snap_le w xs anchor
  have hh := snap_le w xs head
  have hb := snap_le_bytes w xs anchor
  have hc := snap_le_bytes w xs head
  refine ⟨snap_isB w xs anchor, snap_isB w xs head, ?_, ?_⟩ <;> omega

/-- History restore keeps a stored pair valid: a pair that was a boundary pair in its
own snapshot survives the length clamp unchanged, for either direction of the pair. -/
theorem stored_pair_survives_clamp {α : Type} (w : α → Nat) (xs : List α) (oa oh : Nat)
    (hoa : IsB w xs oa) (hoh : IsB w xs oh) :
    min oa (bytes w xs) = oa ∧ min oh (bytes w xs) = oh :=
  ⟨clamp_of_isB w hoa, clamp_of_isB w hoh⟩

/-- Snapping is idempotent, so applying the host's clamp to an already clamped pair (a
Move after a reduction that used a valid selection) changes nothing. -/
theorem snap_greatest {α : Type} (w : α → Nat) (xs : List α) :
    ∀ p q, IsB w xs q → q ≤ p → q ≤ snap w xs p := by
  induction xs with
  | nil =>
    intro p q hq hqp
    have e : snap w ([] : List α) p = 0 := rfl
    cases hq with
    | zero => omega
  | cons x xs ih =>
    intro p q hq hqp
    cases hq with
    | zero => exact Nat.zero_le _
    | cons _ _ p' hp' =>
      have hle : w x ≤ p := by omega
      have e : snap w (x :: xs) p = w x + snap w xs (p - w x) := by
        show (if w x ≤ p then w x + snap w xs (p - w x) else 0) = _
        rw [ite_eq_left hle]
      have := ih (p - w x) p' hp' (by omega)
      omega

theorem snap_fixed_on_boundaries {α : Type} (w : α → Nat) (xs : List α) (p : Nat)
    (hp : IsB w xs p) : snap w xs p = p :=
  Nat.le_antisymm (snap_le w xs p) (snap_greatest w xs p p hp (Nat.le_refl p))

end Emaki.VimBinding
