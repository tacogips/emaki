/-
  odin/file_editor proofs: the abstract authorization, discard and completion decisions.

  Each definition mirrors one public pure decision of odin/file_editor/session.odin:

  * `discardPermitted` - `discard_permitted`: clean never asks, dirty needs force or an
    explicit accept for this request;
  * `writeAuthorized`  - `write_authorized`: a live grant for exactly this operation and a
    target that still matches what was authorized;
  * `ticketValid`      - `ticket_valid`: tokens are single use and bound to one session, one
    pending save and one document generation;
  * `isDirty`          - `is_dirty`: byte inequality with the clean snapshot (bytes are Nat
    lists here);
  * `complete`         - the publication step of `finish_inner`: a verified success installs the
    captured snapshot as baseline and the destination as binding, a failure changes nothing;
  * `finishSave`       - one `finish_save` call: ticket consumption and the save block that an
    unverified publication puts on the bound file.

  NOT proved here: any filesystem, allocator, compiler or Darwin behavior, path confinement,
  identity comparison, UTF-8 validity, the editor engine or Vim. Those are covered by native
  tests, the Quint replay and the mutation controls.
-/

namespace Emaki.FileEditor

inductive Choice where
  | decline
  | accept
  | failed
  deriving DecidableEq, Repr

inductive Op where
  | openDoc
  | save
  | saveAsExisting
  | saveAsCreate
  deriving DecidableEq, Repr

def discardPermitted (dirty force : Bool) (c : Choice) : Bool :=
  decide (dirty = false ∨ force = true ∨ c = Choice.accept)

def writeAuthorized (live : Bool) (granted requested : Op) (target : Bool) : Bool :=
  decide (live = true ∧ granted = requested ∧ target = true)

def ticketValid (pending : Bool) (pid pgen id gen : Nat) (owner : Bool) : Bool :=
  decide (pending = true ∧ owner = true ∧ id ≠ 0 ∧ id = pid ∧ gen = pgen)

def isDirty (live snap : List Nat) : Bool :=
  decide (live ≠ snap)

structure Doc where
  live : List Nat
  base : List Nat
  path : Nat
  bound : Bool

def complete (ok : Bool) (snap : List Nat) (newPath : Nat) (d : Doc) : Doc :=
  if ok then { d with base := snap, path := newPath, bound := true } else d

/-- An unauthorized request cannot commit. -/
theorem unauthorized_cannot_commit (live : Bool) (g r : Op) (t : Bool)
    (h : writeAuthorized live g r t = true) : live = true ∧ g = r ∧ t = true :=
  of_decide_eq_true h

/-- The wrong operation never commits, even with a live grant and a matching target. -/
theorem wrong_operation_denied (g r : Op) (t : Bool) (h : g ≠ r) :
    writeAuthorized true g r t = false := by
  unfold writeAuthorized
  exact decide_eq_false (fun hh => h hh.2.1)

/-- A missing or expired grant never commits. -/
theorem no_grant_denied (g r : Op) (t : Bool) : writeAuthorized false g r t = false := by
  unfold writeAuthorized
  exact decide_eq_false (fun hh => by simp at hh)

/-- A grant for exactly this operation and a matching target commits. -/
theorem exact_grant_commits (r : Op) : writeAuthorized true r r true = true :=
  decide_eq_true ⟨rfl, rfl, rfl⟩

/-- Dirty replacement requires force or explicit consent. -/
theorem dirty_needs_consent (force : Bool) (c : Choice)
    (h : discardPermitted true force c = true) : force = true ∨ c = Choice.accept := by
  have h' := of_decide_eq_true h
  rcases h' with h1 | h1 | h1
  · exact absurd h1 (by decide)
  · exact Or.inl h1
  · exact Or.inr h1

/-- A declined, failed or missing consent vetoes a dirty replacement without force. -/
theorem refusal_vetoes (c : Choice) (h : c ≠ Choice.accept) :
    discardPermitted true false c = false := by
  unfold discardPermitted
  exact decide_eq_false (fun hh => by
    rcases hh with h1 | h1 | h1
    · exact absurd h1 (by decide)
    · exact absurd h1 (by decide)
    · exact h h1)

/-- A clean document never needs consent. -/
theorem clean_skips_confirmation (force : Bool) (c : Choice) :
    discardPermitted false force c = true :=
  decide_eq_true (Or.inl rfl)

/-- A ticket validates only against its own pending save, session and generation. -/
theorem ticket_valid_sound (p : Bool) (pid pgen id gen : Nat) (o : Bool)
    (h : ticketValid p pid pgen id gen o = true) :
    p = true ∧ o = true ∧ id ≠ 0 ∧ id = pid ∧ gen = pgen :=
  of_decide_eq_true h

/-- With no pending save no ticket is valid. -/
theorem no_pending_no_ticket (pid pgen id gen : Nat) (o : Bool) :
    ticketValid false pid pgen id gen o = false := by
  unfold ticketValid
  exact decide_eq_false (fun hh => by simp at hh)

/-- A failed completion preserves binding, baseline and live text. -/
theorem failed_completion_preserves (snap : List Nat) (p : Nat) (d : Doc) :
    complete false snap p d = d := by
  simp [complete]

/-- A successful completion never touches the live text. -/
theorem success_live_unchanged (snap : List Nat) (p : Nat) (d : Doc) :
    (complete true snap p d).live = d.live := by
  simp [complete]

/-- After success the document is dirty exactly when its live text differs from the snapshot. -/
theorem success_dirty_iff (snap : List Nat) (p : Nat) (d : Doc) :
    isDirty (complete true snap p d).live (complete true snap p d).base = true ↔ d.live ≠ snap := by
  simp [complete, isDirty]

/-- Edit then revert to the snapshot reads clean. -/
theorem revert_reads_clean (snap : List Nat) (p : Nat) (d : Doc) (h : d.live = snap) :
    isDirty (complete true snap p d).live (complete true snap p d).base = false := by
  simp [complete, isDirty, h]

/-- Newer edits made while the save was pending stay dirty. -/
theorem newer_edits_stay_dirty (snap : List Nat) (p : Nat) (d : Doc) (h : d.live ≠ snap) :
    isDirty (complete true snap p d).live (complete true snap p d).base = true := by
  simp [complete, isDirty, h]

/-- A matching success installs the destination and the captured snapshot as baseline. -/
theorem success_installs_binding (snap : List Nat) (p : Nat) (d : Doc) :
    (complete true snap p d).base = snap ∧ (complete true snap p d).path = p ∧
      (complete true snap p d).bound = true := by
  simp [complete]

/-- How one `finish_save` call ends. `refused` is any failure before publication, `uncertain`
a publication that could not be verified. Which bytes the disk then holds is not modelled. -/
inductive Result where
  | stale
  | refused
  | uncertain
  | verified
  deriving DecidableEq, Repr

structure Saving where
  pending : Bool
  blocked : Bool
  doc : Doc

/-- The completion step of `finish_save`. `affects` says that the destination is the bound file,
decided before publication. -/
def finishSave (r : Result) (affects : Bool) (snap : List Nat) (newPath : Nat) (s : Saving) : Saving :=
  match r with
  | .stale => s
  | .refused => { s with pending := false }
  | .uncertain => { s with pending := false, blocked := s.blocked || affects }
  | .verified => { pending := false, blocked := false, doc := complete true snap newPath s.doc }

/-- A rejected ticket has no effect at all. -/
theorem stale_ticket_inert (a : Bool) (snap : List Nat) (p : Nat) (s : Saving) :
    finishSave .stale a snap p s = s := rfl

/-- Every ticket that reaches the disk step is consumed. -/
theorem valid_ticket_consumed (r : Result) (a : Bool) (snap : List Nat) (p : Nat) (s : Saving)
    (h : r ≠ .stale) : (finishSave r a snap p s).pending = false := by
  cases r <;> simp_all [finishSave]

/-- No outcome touches the live text. -/
theorem finish_live_unchanged (r : Result) (a : Bool) (snap : List Nat) (p : Nat) (s : Saving) :
    (finishSave r a snap p s).doc.live = s.doc.live := by
  cases r <;> simp [finishSave, complete]

/-- Only a verified save moves the baseline or the binding. -/
theorem unverified_preserves_doc (r : Result) (a : Bool) (snap : List Nat) (p : Nat) (s : Saving)
    (h : r ≠ .verified) : (finishSave r a snap p s).doc = s.doc := by
  cases r <;> simp_all [finishSave]

/-- Uncertainty blocks exactly the affected binding, whatever the live text is by then. -/
theorem uncertain_blocks_affected (a : Bool) (snap : List Nat) (p : Nat) (s : Saving) :
    (finishSave .uncertain a snap p s).blocked = (s.blocked || a) := rfl

/-- A failure before publication never changes the block. -/
theorem refused_keeps_block (a : Bool) (snap : List Nat) (p : Nat) (s : Saving) :
    (finishSave .refused a snap p s).blocked = s.blocked := rfl

/-- A verified save leaves a usable binding. -/
theorem verified_unblocks (a : Bool) (snap : List Nat) (p : Nat) (s : Saving) :
    (finishSave .verified a snap p s).blocked = false := rfl

end Emaki.FileEditor
