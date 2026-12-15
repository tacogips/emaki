/-
  Protocol.lean: abstract model of the protocol dispatcher and proofs of its
  substantive invariants (odin/protocol/design.md, "Proof and replay gates").

  Scope. Text is abstracted to the ordered list of registered marker identities
  plus a directed selection (a pair of byte offsets); the paired document and
  anchor image of one history entry is `Img`. Proved here, by case analysis over
  the reachable transitions:

    * live and saved identities are unique inside each image and strictly below
      the monotone issue counter (`inv_*`), so an abandoned identity can never be
      issued again (`fresh_after_undo`);
    * deletion removes the covered identities, any committed edit clears redo
      and advances the revision exactly once (`edit_*`, `identical_pushes`), an
      empty edit is skipped (`noop_skipped`);
    * undo/redo restore the paired image and the recorded selection (`undo_*`,
      `redo_*`) and never move the seek table; `seek` is guarded by liveness
      (`seek_live`, `seek_absent`), exactly like the dispatcher, so the latest
      seek survives for a restored identity and a stale seek between undo and
      redo is a miss (`pos_*`, `stale_seek_noop`, `stale_seek_keeps_restored`);
    * ordered stream rows get fresh identities from one counter and append and
      finish act only on the addressed active row (`start_*`, `append_*`,
      `finish_*`, `append_empty`, `append_miss`, `finish_miss`,
      `finish_idempotent`);
    * patches are connected to the modeled transitions: `proj` is the projection
      (Document: revision and history depths; Selection; Rich: live rows with
      position and the counter; Entries: stream rows), `patchOf` the groups that
      differ, `replay` refreshes only those groups. Proved: replay reconstructs
      the new projection (`replay_patchOf`, `transition_replay`), a patch is
      empty exactly when the projection is unchanged (`patchOf_empty_iff`), and
      explicit expected group sets for each transition, including no-ops and
      misses (`noop_patch`, `cut_patch_doc`, `undo_empty_patch`,
      `redo_empty_patch`, `undo_patch_doc`, `redo_patch_doc`, `insElem_patch`,
      `seek_absent_patch`, `seek_repeat_patch`, `seek_hit_patch`,
      `stale_seek_scenario`, `append_*_patch`, `finish_*_patch`). The generic
      `Fin 8` scaffold (`refresh_eq`, `patch_empty_iff`) is kept but proves
      nothing about the protocol by itself;
    * a one-step codec left-inverse premise lifts to agreement of the direct and
      coded folds on every prefix (`coded_eq_direct`, `prefix_agree`). This last
      result is CONDITIONAL on codec correctness.

  Not covered here (checked by the Odin tests and the Quint ITF replay):
  UTF-8 validation, machine integers and overflow, allocation failure
  atomicity, native decoding, aliasing, lifetimes, geometry and f32
  conversions, the entry cap and byte trimming (premises of the model:
  history is a list, trimming is dropping oldest entries and only shortens it).
  No `sorry`, no `admit`, no new axioms.
-/

namespace Emaki.Protocol

/-! ### Unique identities -/

inductive Uniq : List Nat → Prop
  | nil : Uniq []
  | cons (x : Nat) (l : List Nat) : x ∉ l → Uniq l → Uniq (x :: l)

theorem uniq_snoc (n : Nat) : ∀ {l : List Nat}, Uniq l → n ∉ l → Uniq (l ++ [n]) := by
  intro l h
  induction h with
  | nil => intro _; exact Uniq.cons n [] (by simp) Uniq.nil
  | cons x l hx hl ih =>
    intro hn
    have hnx : n ≠ x := fun e => hn (by simp [e])
    have hnl : n ∉ l := fun m => hn (by simp [m])
    refine Uniq.cons x (l ++ [n]) ?_ (ih hnl)
    intro hm
    simp at hm
    rcases hm with hm | hm
    · exact hx hm
    · exact hnx hm.symm

theorem uniq_filter (p : Nat → Bool) : ∀ {l : List Nat}, Uniq l → Uniq (l.filter p) := by
  intro l h
  induction h with
  | nil => exact Uniq.nil
  | cons x l hx hl ih =>
    by_cases hp : p x = true
    · have e : List.filter p (x :: l) = x :: List.filter p l := by simp [List.filter, hp]
      rw [e]
      exact Uniq.cons x _ (fun hm => hx (List.mem_filter.mp hm).1) ih
    · have e : List.filter p (x :: l) = List.filter p l := by simp [List.filter, hp]
      rw [e]
      exact ih

/-! ### Document, anchors, history, seeks -/

/-- One paired image: registered marker identities in order and the directed selection. -/
structure Img where
  ids : List Nat
  sel : Nat × Nat

/-- One history entry: the images before and after the committed edit. -/
structure Hist where
  b : Img
  a : Img

structure St where
  cur   : Img
  undo  : List Hist
  redo  : List Hist
  next  : Nat
  rev   : Nat
  seeks : List (Nat × Nat)

/-- Commit one edit: push the paired entry, clear redo, advance the revision once. -/
def pushHist (s : St) (a : Img) : St :=
  { s with cur := a, undo := ⟨s.cur, a⟩ :: s.undo, redo := [], rev := s.rev + 1 }

/-- Inline insertion: the new identity is the counter; the counter increments. -/
def insElem (s : St) (sel : Nat × Nat) : St :=
  let t := pushHist s ⟨s.cur.ids ++ [s.next], sel⟩
  { t with next := s.next + 1 }

/-- A text edit keeps exactly the identities `keep` (deleted or replaced markers vanish). -/
def edit (keep : Nat → Bool) (sel : Nat × Nat) (s : St) : St :=
  pushHist s ⟨s.cur.ids.filter keep, sel⟩

/-- An edit replaces [from, to) by `ins` bytes. -/
structure Cut where
  «from» : Nat
  «to»   : Nat
  ins    : Nat

/-- The dispatcher skips an empty cut with empty insertion before rc can advance. -/
def isNoop (c : Cut) : Bool := c.«from» == c.«to» && c.ins == 0

def applyCut (c : Cut) (keep : Nat → Bool) (sel : Nat × Nat) (s : St) : St :=
  if isNoop c then s else edit keep sel s

def undo (s : St) : St :=
  match s.undo with
  | [] => s
  | h :: t => { s with cur := h.b, undo := t, redo := h :: s.redo, rev := s.rev + 1 }

def redo (s : St) : St :=
  match s.redo with
  | [] => s
  | h :: t => { s with cur := h.a, redo := t, undo := h :: s.undo, rev := s.rev + 1 }

/-- A seek is recorded only for an identity that is live now (the dispatcher
    requires a live video with that identity); otherwise it is a legal miss and
    the state is untouched. The latest changed seek per identity is the first
    matching pair. -/
def seek (s : St) (id t : Nat) : St :=
  if id ∈ s.cur.ids then { s with seeks := (id, t) :: s.seeks } else s

def look : List (Nat × Nat) → Nat → Option Nat
  | [], _ => none
  | (k, v) :: r, id => if k = id then some v else look r id

/-- Current video position: only defined for an identity that is live now. -/
def pos (s : St) (id : Nat) : Option Nat :=
  if id ∈ s.cur.ids then look s.seeks id else none

theorem seek_live {s : St} {id t : Nat} (h : id ∈ s.cur.ids) :
    seek s id t = { s with seeks := (id, t) :: s.seeks } := by
  unfold seek
  exact ite_eq_left h

/-- A stale seek on an absent identity changes nothing at all. -/
theorem seek_absent {s : St} {id t : Nat} (h : id ∉ s.cur.ids) : seek s id t = s := by
  unfold seek
  exact ite_eq_right h

/-- Pushing a pair that already is the latest for its identity does not change any lookup. -/
theorem look_cons_same {l : List (Nat × Nat)} {id t : Nat} (hv : look l id = some t) (i : Nat) :
    look ((id, t) :: l) i = look l i := by
  by_cases h : id = i
  · subst h
    simp [look, hv]
  · simp [look, h]

/-! ### Invariants -/

abbrev ImgOk (n : Nat) (i : Img) : Prop := Uniq i.ids ∧ ∀ x ∈ i.ids, x < n
abbrev HistOk (n : Nat) (h : Hist) : Prop := ImgOk n h.b ∧ ImgOk n h.a

/-- Live and saved identities are unique per image and below the counter. -/
abbrev Inv (s : St) : Prop :=
  ImgOk s.next s.cur ∧ (∀ h ∈ s.undo, HistOk s.next h) ∧ (∀ h ∈ s.redo, HistOk s.next h)

theorem imgOk_mono {n m : Nat} {i : Img} (h : ImgOk n i) (hnm : n ≤ m) : ImgOk m i :=
  ⟨h.1, fun x hx => Nat.lt_of_lt_of_le (h.2 x hx) hnm⟩

theorem inv_seek {s : St} (h : Inv s) (id t : Nat) : Inv (seek s id t) := by
  unfold seek
  split <;> exact h

theorem inv_undo {s : St} (h : Inv s) : Inv (undo s) := by
  obtain ⟨hc, hu, hr⟩ := h
  unfold undo
  split
  · exact ⟨hc, hu, hr⟩
  · rename_i hd t heq
    rw [heq] at hu
    have hh : HistOk s.next hd := hu hd (by simp)
    refine ⟨hh.1, fun x hx => hu x (by simp [hx]), ?_⟩
    intro x hx
    simp at hx
    rcases hx with hx | hx
    · rw [hx]; exact hh
    · exact hr x hx

theorem inv_redo {s : St} (h : Inv s) : Inv (redo s) := by
  obtain ⟨hc, hu, hr⟩ := h
  unfold redo
  split
  · exact ⟨hc, hu, hr⟩
  · rename_i hd t heq
    rw [heq] at hr
    have hh : HistOk s.next hd := hr hd (by simp)
    refine ⟨hh.2, ?_, fun x hx => hr x (by simp [hx])⟩
    intro x hx
    simp at hx
    rcases hx with hx | hx
    · rw [hx]; exact hh
    · exact hu x hx

theorem inv_pushHist {s : St} (h : Inv s) (a : Img) (ha : ImgOk s.next a) : Inv (pushHist s a) := by
  obtain ⟨hc, hu, hr⟩ := h
  refine ⟨ha, ?_, ?_⟩
  · intro x hx
    simp [pushHist] at hx
    rcases hx with hx | hx
    · rw [hx]; exact ⟨hc, ha⟩
    · exact hu x hx
  · intro x hx
    simp [pushHist] at hx

theorem inv_edit {s : St} (h : Inv s) (keep : Nat → Bool) (sel : Nat × Nat) : Inv (edit keep sel s) := by
  apply inv_pushHist h
  exact ⟨uniq_filter keep h.1.1, fun x hx => h.1.2 x (List.mem_filter.mp hx).1⟩

theorem inv_insElem {s : St} (h : Inv s) (sel : Nat × Nat) : Inv (insElem s sel) := by
  have hfresh : s.next ∉ s.cur.ids := fun hm => absurd (h.1.2 _ hm) (Nat.lt_irrefl _)
  have hnew : ImgOk (s.next + 1) ⟨s.cur.ids ++ [s.next], sel⟩ := by
    refine ⟨uniq_snoc _ h.1.1 hfresh, ?_⟩
    intro x hx
    simp at hx
    rcases hx with hx | hx
    · exact Nat.lt_succ_of_lt (h.1.2 x hx)
    · rw [hx]; exact Nat.lt_succ_self _
  have hbump : ∀ {i : Img}, ImgOk s.next i → ImgOk (s.next + 1) i :=
    fun hi => imgOk_mono hi (Nat.le_succ _)
  obtain ⟨hc, hu, hr⟩ := h
  refine ⟨hnew, ?_, ?_⟩
  · intro x hx
    simp [insElem, pushHist] at hx
    rcases hx with hx | hx
    · rw [hx]; exact ⟨hbump hc, hnew⟩
    · exact ⟨hbump (hu x hx).1, hbump (hu x hx).2⟩
  · intro x hx
    simp [insElem, pushHist] at hx

/-! ### Identity and history semantics -/

/-- After undo, the next issued identity is above every live and saved identity,
    so the identities of the abandoned branch stay retired. -/
theorem fresh_after_undo {s : St} (h : Inv s) (sel : Nat × Nat) :
    (undo s).next = s.next ∧
    (∀ x ∈ (undo s).cur.ids, x < (undo s).next) ∧
    ((insElem (undo s) sel).next = s.next + 1) := by
  have hi := inv_undo h
  have hnext : (undo s).next = s.next := by
    unfold undo; split <;> rfl
  refine ⟨hnext, fun x hx => hi.1.2 x hx, ?_⟩
  simp [insElem, pushHist, hnext]

/-- The issued identity is not live and not saved in any image after an undo. -/
theorem issued_not_saved {s : St} (h : Inv s) :
    s.next ∉ (undo s).cur.ids ∧ (∀ x ∈ (undo s).undo, s.next ∉ x.b.ids ∧ s.next ∉ x.a.ids) ∧
    (∀ x ∈ (undo s).redo, s.next ∉ x.b.ids ∧ s.next ∉ x.a.ids) := by
  have hi := inv_undo h
  have hnext : (undo s).next = s.next := by
    unfold undo; split <;> rfl
  rw [← hnext]
  refine ⟨fun hm => absurd (hi.1.2 _ hm) (Nat.lt_irrefl _), ?_, ?_⟩
  · intro x hx
    exact ⟨fun hm => absurd ((hi.2.1 x hx).1.2 _ hm) (Nat.lt_irrefl _),
           fun hm => absurd ((hi.2.1 x hx).2.2 _ hm) (Nat.lt_irrefl _)⟩
  · intro x hx
    exact ⟨fun hm => absurd ((hi.2.2 x hx).1.2 _ hm) (Nat.lt_irrefl _),
           fun hm => absurd ((hi.2.2 x hx).2.2 _ hm) (Nat.lt_irrefl _)⟩

theorem edit_removes (keep : Nat → Bool) (sel : Nat × Nat) (s : St) (x : Nat) (hx : keep x = false) :
    x ∉ (edit keep sel s).cur.ids := by
  intro hm
  have := (List.mem_filter.mp hm).2
  simp [hx] at this

theorem edit_clears_redo (keep : Nat → Bool) (sel : Nat × Nat) (s : St) : (edit keep sel s).redo = [] := rfl

theorem edit_revision (keep : Nat → Bool) (sel : Nat × Nat) (s : St) :
    (edit keep sel s).rev = s.rev + 1 ∧ (edit keep sel s).undo.length = s.undo.length + 1 := ⟨rfl, rfl⟩

/-- A nonempty cut, even an identical replacement (from < to, same bytes), pushes
    exactly one entry and advances the revision once. -/
theorem identical_pushes (c : Cut) (hlt : c.«from» < c.«to») (keep : Nat → Bool) (sel : Nat × Nat) (s : St) :
    (applyCut c keep sel s).rev = s.rev + 1 ∧ (applyCut c keep sel s).undo.length = s.undo.length + 1 := by
  have hne : (c.«from» == c.«to») = false := by
    simp only [beq_eq_false_iff_ne, ne_eq]
    omega
  have hn : isNoop c = false := by simp [isNoop, hne]
  simp [applyCut, hn, edit, pushHist]

/-- An empty cut with empty insertion changes nothing (no revision, no history). -/
theorem noop_skipped (c : Cut) (h : isNoop c = true) (keep : Nat → Bool) (sel : Nat × Nat) (s : St) :
    applyCut c keep sel s = s := by
  simp [applyCut, h]

theorem undo_restores {s : St} {h : Hist} {t : List Hist} (e : s.undo = h :: t) :
    (undo s).cur = h.b ∧ (undo s).redo = h :: s.redo ∧ (undo s).rev = s.rev + 1 := by
  simp [undo, e]

theorem redo_restores {s : St} {h : Hist} {t : List Hist} (e : s.redo = h :: t) :
    (redo s).cur = h.a ∧ (redo s).undo = h :: s.undo ∧ (redo s).rev = s.rev + 1 := by
  simp [redo, e]

/-- Undo then redo returns to the image after the edit; edit then undo to the one before. -/
theorem redo_after_undo {s : St} {h : Hist} {t : List Hist} (e : s.undo = h :: t) :
    (redo (undo s)).cur = h.a := by
  simp [redo, undo, e]

theorem undo_after_edit (keep : Nat → Bool) (sel : Nat × Nat) (s : St) :
    (undo (edit keep sel s)).cur = s.cur := by
  simp [undo, edit, pushHist]

theorem undo_after_insElem (sel : Nat × Nat) (s : St) : (undo (insElem s sel)).cur = s.cur := by
  simp [undo, insElem, pushHist]

/-- The recorded directed selection is exactly the one live at the commit. -/
theorem undo_restores_selection (keep : Nat → Bool) (sel : Nat × Nat) (s : St) :
    (undo (edit keep sel s)).cur.sel = s.cur.sel := by
  simp [undo, edit, pushHist]

/-! ### Seeks -/

theorem undo_seeks (s : St) : (undo s).seeks = s.seeks := by
  unfold undo; split <;> rfl

theorem redo_seeks (s : St) : (redo s).seeks = s.seeks := by
  unfold redo; split <;> rfl

theorem edit_seeks (keep : Nat → Bool) (sel : Nat × Nat) (s : St) : (edit keep sel s).seeks = s.seeks := rfl

/-- A restored identity gets the latest seek, whichever image it returns from. -/
theorem pos_after_restore (s : St) (id v : Nat) (hv : look s.seeks id = some v) (hlive : id ∈ (undo s).cur.ids) :
    pos (undo s) id = some v := by
  simp [pos, hlive, undo_seeks, hv]

theorem pos_after_redo (s : St) (id v : Nat) (hv : look s.seeks id = some v) (hlive : id ∈ (redo s).cur.ids) :
    pos (redo s) id = some v := by
  simp [pos, hlive, redo_seeks, hv]

/-- A seek never applies to an absent identity. -/
theorem pos_absent (s : St) (id : Nat) (h : id ∉ s.cur.ids) : pos s id = none := by
  simp [pos, h]

theorem pos_seek (s : St) (id t : Nat) (hlive : id ∈ s.cur.ids) : pos (seek s id t) id = some t := by
  rw [seek_live hlive]
  simp [pos, look, hlive]

theorem pos_seek_other (s : St) (id t j : Nat) (hne : id ≠ j) : pos (seek s id t) j = pos s j := by
  by_cases hl : id ∈ s.cur.ids
  · rw [seek_live hl]
    simp [pos, look, hne]
  · rw [seek_absent hl]

/-- A seek never reaches an absent identity, so it cannot appear later either. -/
theorem seek_absent_pos (s : St) (id t : Nat) (h : id ∉ s.cur.ids) : pos (seek s id t) id = none := by
  rw [seek_absent h]
  exact pos_absent s id h

/-- Stale seek between undo and redo: a seek addressed to an identity that the
    undo removed is a miss, so the following redo sees exactly the state it
    would have seen without the seek. -/
theorem stale_seek_noop {s : St} {id t : Nat} (h : id ∉ (undo s).cur.ids) :
    redo (seek (undo s) id t) = redo (undo s) := by
  rw [seek_absent h]

/-- The restored identity gets the seek recorded before the undo, not the stale one:
    seek (live), undo (identity gone), stale seek, redo (identity back). -/
theorem stale_seek_keeps_restored {s : St} {id t t' : Nat}
    (hlive : id ∈ s.cur.ids)
    (habs : id ∉ (undo (seek s id t)).cur.ids)
    (hback : id ∈ (redo (undo (seek s id t))).cur.ids) :
    pos (redo (seek (undo (seek s id t)) id t')) id = some t := by
  rw [stale_seek_noop habs]
  apply pos_after_redo
  · rw [undo_seeks]
    simp [seek_live hlive, look]
  · exact hback

/-! ### Ordered stream rows -/

structure Row where
  id   : Nat
  live : Bool
  len  : Nat
  deriving DecidableEq

structure SS where
  rows : List Row
  next : Nat
  deriving DecidableEq

def startS (s : SS) : SS := { rows := s.rows ++ [⟨s.next, true, 0⟩], next := s.next + 1 }

def appendS (id n : Nat) (s : SS) : SS :=
  { s with rows := s.rows.map (fun r => if r.id = id ∧ r.live = true then { r with len := r.len + n } else r) }

def finishS (id : Nat) (s : SS) : SS :=
  { s with rows := s.rows.map (fun r => if r.id = id ∧ r.live = true then { r with live := false } else r) }

def SInv (s : SS) : Prop := Uniq (s.rows.map Row.id) ∧ ∀ r ∈ s.rows, r.id < s.next

theorem sinv_start {s : SS} (h : SInv s) : SInv (startS s) := by
  obtain ⟨hu, hb⟩ := h
  have hfresh : s.next ∉ s.rows.map Row.id := by
    intro hm
    obtain ⟨r, hr, e⟩ := List.mem_map.mp hm
    have := hb r hr
    omega
  refine ⟨?_, ?_⟩
  · have := uniq_snoc s.next hu hfresh
    simpa [startS] using this
  · intro r hr
    simp [startS] at hr
    rcases hr with hr | hr
    · exact Nat.lt_succ_of_lt (hb r hr)
    · rw [hr]; exact Nat.lt_succ_self _

/-- The issued stream identity is fresh and is the counter. -/
theorem start_fresh {s : SS} (h : SInv s) :
    (startS s).next = s.next + 1 ∧ s.next ∉ s.rows.map Row.id := by
  refine ⟨rfl, ?_⟩
  intro hm
  obtain ⟨r, hr, e⟩ := List.mem_map.mp hm
  have := h.2 r hr
  omega

/-- Append of zero bytes is a no-op (the dispatcher skips it and reports no change). -/
theorem append_empty (id : Nat) (s : SS) : appendS id 0 s = s := by
  cases s with
  | mk rows next =>
    simp only [appendS]
    congr 1
    induction rows with
    | nil => rfl
    | cons r rs ih =>
      simp only [List.map_cons, ih]
      split <;> simp

theorem append_ids (id n : Nat) (s : SS) : (appendS id n s).rows.map Row.id = s.rows.map Row.id := by
  simp only [appendS, List.map_map]
  apply List.map_congr_left
  intro r _
  try simp only [Function.comp]
  split <;> rfl

theorem finish_ids (id : Nat) (s : SS) : (finishS id s).rows.map Row.id = s.rows.map Row.id := by
  simp only [finishS, List.map_map]
  apply List.map_congr_left
  intro r _
  try simp only [Function.comp]
  split <;> rfl

/-- Append changes only the addressed active row: every other row is untouched. -/
theorem append_isolated (id n : Nat) (s : SS) :
    ∀ r' ∈ (appendS id n s).rows, (∃ r ∈ s.rows, r.id = id ∧ r.live = true ∧ r' = { r with len := r.len + n }) ∨ r' ∈ s.rows := by
  intro r' hm
  simp only [appendS, List.mem_map] at hm
  obtain ⟨r, hr, e⟩ := hm
  by_cases hc : r.id = id ∧ r.live = true
  · left
    rw [ite_eq_left hc] at e
    exact ⟨r, hr, hc.1, hc.2, e.symm⟩
  · right
    rw [ite_eq_right hc] at e
    rw [← e]; exact hr

theorem finish_isolated (id : Nat) (s : SS) :
    ∀ r' ∈ (finishS id s).rows, (∃ r ∈ s.rows, r.id = id ∧ r.live = true ∧ r' = { r with live := false }) ∨ r' ∈ s.rows := by
  intro r' hm
  simp only [finishS, List.mem_map] at hm
  obtain ⟨r, hr, e⟩ := hm
  by_cases hc : r.id = id ∧ r.live = true
  · left
    rw [ite_eq_left hc] at e
    exact ⟨r, hr, hc.1, hc.2, e.symm⟩
  · right
    rw [ite_eq_right hc] at e
    rw [← e]; exact hr

/-! ### Stream misses, hits and repeated finish -/

/-- Appending to a row that is absent, finished or not addressed (a legal miss)
    changes nothing. -/
theorem append_miss (id n : Nat) (s : SS) (h : ∀ r ∈ s.rows, ¬ (r.id = id ∧ r.live = true)) :
    appendS id n s = s := by
  have hm : s.rows.map (fun r => if r.id = id ∧ r.live = true then { r with len := r.len + n } else r)
      = s.rows.map (fun r => r) := by
    apply List.map_congr_left
    intro r hr
    show (if r.id = id ∧ r.live = true then { r with len := r.len + n } else r) = r
    first
      | exact ite_eq_right (h r hr)
      | exact ite_eq_right (h r hr)
  first
    | (unfold appendS; rw [hm]; simp; done)
    | (simp [appendS, hm]; done)

/-- Finishing a row that is absent or already finished (repeated finish) changes nothing. -/
theorem finish_miss (id : Nat) (s : SS) (h : ∀ r ∈ s.rows, ¬ (r.id = id ∧ r.live = true)) :
    finishS id s = s := by
  have hm : s.rows.map (fun r => if r.id = id ∧ r.live = true then { r with live := false } else r)
      = s.rows.map (fun r => r) := by
    apply List.map_congr_left
    intro r hr
    show (if r.id = id ∧ r.live = true then { r with live := false } else r) = r
    first
      | exact ite_eq_right (h r hr)
      | exact ite_eq_right (h r hr)
  first
    | (unfold finishS; rw [hm]; simp; done)
    | (simp [finishS, hm]; done)

/-- Appending a nonempty chunk to a live addressed row really changes the rows. -/
theorem append_rows_ne (id n : Nat) (hn : 0 < n) :
    ∀ (rows : List Row), (∃ r ∈ rows, r.id = id ∧ r.live = true) →
      rows.map (fun r => if r.id = id ∧ r.live = true then { r with len := r.len + n } else r) ≠ rows := by
  intro rows
  induction rows with
  | nil =>
    intro h
    obtain ⟨r, hr, _⟩ := h
    simp at hr
  | cons r rs ih =>
    intro h heq
    simp only [List.map_cons, List.cons.injEq] at heq
    by_cases hc : r.id = id ∧ r.live = true
    · have h1 := heq.1
      rw [ite_eq_left hc] at h1
      have h2 : r.len + n = r.len := congrArg Row.len h1
      omega
    · have hrs : ∃ x ∈ rs, x.id = id ∧ x.live = true := by
        obtain ⟨x, hx, hx2⟩ := h
        simp only [List.mem_cons] at hx
        rcases hx with hx | hx
        · rw [hx] at hx2
          exact absurd hx2 hc
        · exact ⟨x, hx, hx2⟩
      exact ih hrs heq.2

theorem append_ne (id n : Nat) (hn : 0 < n) (s : SS) (h : ∃ r ∈ s.rows, r.id = id ∧ r.live = true) :
    appendS id n s ≠ s := by
  intro heq
  exact append_rows_ne id n hn s.rows h (congrArg SS.rows heq)

/-- Finishing a live addressed row really changes the rows. -/
theorem finish_rows_ne (id : Nat) :
    ∀ (rows : List Row), (∃ r ∈ rows, r.id = id ∧ r.live = true) →
      rows.map (fun r => if r.id = id ∧ r.live = true then { r with live := false } else r) ≠ rows := by
  intro rows
  induction rows with
  | nil =>
    intro h
    obtain ⟨r, hr, _⟩ := h
    simp at hr
  | cons r rs ih =>
    intro h heq
    simp only [List.map_cons, List.cons.injEq] at heq
    by_cases hc : r.id = id ∧ r.live = true
    · have h1 := heq.1
      rw [ite_eq_left hc] at h1
      have h2 : false = r.live := congrArg Row.live h1
      rw [hc.2] at h2
      exact absurd h2 (by decide)
    · have hrs : ∃ x ∈ rs, x.id = id ∧ x.live = true := by
        obtain ⟨x, hx, hx2⟩ := h
        simp only [List.mem_cons] at hx
        rcases hx with hx | hx
        · rw [hx] at hx2
          exact absurd hx2 hc
        · exact ⟨x, hx, hx2⟩
      exact ih hrs heq.2

theorem finish_ne (id : Nat) (s : SS) (h : ∃ r ∈ s.rows, r.id = id ∧ r.live = true) :
    finishS id s ≠ s := by
  intro heq
  exact finish_rows_ne id s.rows h (congrArg SS.rows heq)

theorem finish_rows_idem (id : Nat) (rows : List Row) :
    (rows.map (fun r => if r.id = id ∧ r.live = true then { r with live := false } else r)).map
      (fun r => if r.id = id ∧ r.live = true then { r with live := false } else r)
    = rows.map (fun r => if r.id = id ∧ r.live = true then { r with live := false } else r) := by
  rw [List.map_map]
  apply List.map_congr_left
  intro r _
  by_cases hc : r.id = id ∧ r.live = true
  · first
      | (simp [Function.comp, hc]; done)
      | (simp only [Function.comp]; rw [ite_eq_left hc]; simp)
  · first
      | (simp [Function.comp, hc]; done)
      | (simp only [Function.comp]; rw [ite_eq_right hc]; exact ite_eq_right hc)

/-- Repeated finish of the same identity is idempotent. -/
theorem finish_idempotent (id : Nat) (s : SS) : finishS id (finishS id s) = finishS id s := by
  obtain ⟨rows, next⟩ := s
  have h := finish_rows_idem id rows
  simp only [finishS]
  first
    | rw [h]
    | simp [h]

theorem sinv_init : SInv ⟨[], 0⟩ := by
  refine ⟨?_, ?_⟩
  · first
      | exact Uniq.nil
      | (simp; exact Uniq.nil)
  · intro r hr
    simp at hr

theorem sinv_append {s : SS} (h : SInv s) (id n : Nat) : SInv (appendS id n s) := by
  obtain ⟨hu, hb⟩ := h
  refine ⟨?_, ?_⟩
  · rw [append_ids]
    exact hu
  · intro r hr
    rcases append_isolated id n s r hr with ⟨r0, hr0, _, _, e⟩ | hin
    · rw [e]
      exact hb r0 hr0
    · exact hb r hin

theorem sinv_finish {s : SS} (h : SInv s) (id : Nat) : SInv (finishS id s) := by
  obtain ⟨hu, hb⟩ := h
  refine ⟨?_, ?_⟩
  · rw [finish_ids]
    exact hu
  · intro r hr
    rcases finish_isolated id s r hr with ⟨r0, hr0, _, _, e⟩ | hin
    · rw [e]
      exact hb r0 hr0
    · exact hb r hin

/-! ### Generic patch scaffold (kept; the connected versions follow) -/

abbrev Group := Fin 8

/-- A group is in the patch iff its value differs between the two projections. -/
def inPatch (before after : Group → Nat) (g : Group) : Bool := decide (before g ≠ after g)

/-- Refreshing exactly the marked groups from the new snapshot. -/
def refresh (before after : Group → Nat) (g : Group) : Nat :=
  if inPatch before after g then after g else before g

theorem refresh_eq (before after : Group → Nat) : ∀ g, refresh before after g = after g := by
  intro g
  by_cases h : before g = after g
  · simp [refresh, inPatch, h]
  · simp [refresh, inPatch, h]

theorem patch_empty_iff (before after : Group → Nat) :
    (∀ g, inPatch before after g = false) ↔ ∀ g, before g = after g := by
  constructor
  · intro h g
    have := h g
    simp [inPatch] at this
    exact this
  · intro h g
    simp [inPatch, h g]

/-! ### Initial state -/

/-- The empty engine: no markers, empty history, counter 1, revision 0, no seeks. -/
def initSt : St := ⟨⟨[], (0, 0)⟩, [], [], 1, 0, []⟩

theorem inv_init : Inv initSt := by
  refine ⟨⟨?_, ?_⟩, ?_, ?_⟩
  · first
      | exact Uniq.nil
      | (simp [initSt]; exact Uniq.nil)
  · intro x hx
    simp [initSt] at hx
  · intro x hx
    simp [initSt] at hx
  · intro x hx
    simp [initSt] at hx

/-! ### Projection, patches and replay on the modeled transitions

  `proj s z` is the public projection of a model state `s` together with the
  stream rows `z`: the Document group is the revision with both history depths
  (every text change advances the revision, so the abstracted text is covered),
  the Selection group is the directed pair, the Rich group is the live rows with
  their current video position plus the issue counter, and the Entries group is
  the ordered stream rows with their counter. A patch is the set of groups whose
  projection differs. The expected effect of each transition is stated below as
  an explicit set of groups, independently of `patchOf`. -/

structure Proj where
  doc  : Nat × Nat × Nat
  sel  : Nat × Nat
  rich : List (Nat × Option Nat) × Nat
  ent  : SS
  deriving DecidableEq

def proj (s : St) (z : SS) : Proj :=
  ⟨(s.rev, s.undo.length, s.redo.length), s.cur.sel,
   (s.cur.ids.map (fun i => (i, look s.seeks i)), s.next), z⟩

structure Patch where
  doc  : Bool
  sel  : Bool
  rich : Bool
  ent  : Bool
  deriving DecidableEq

def noPatch : Patch := ⟨false, false, false, false⟩

/-- The groups whose projection differs. -/
def patchOf (a b : Proj) : Patch :=
  ⟨decide (a.doc ≠ b.doc), decide (a.sel ≠ b.sel), decide (a.rich ≠ b.rich), decide (a.ent ≠ b.ent)⟩

/-- Refresh exactly the groups of the patch from the new snapshot `b`. -/
def replay (a b : Proj) (p : Patch) : Proj :=
  ⟨if p.doc = true then b.doc else a.doc, if p.sel = true then b.sel else a.sel,
   if p.rich = true then b.rich else a.rich, if p.ent = true then b.ent else a.ent⟩

/-- Patch replay: refreshing the patched groups from the new snapshot reconstructs it. -/
theorem replay_patchOf (a b : Proj) : replay a b (patchOf a b) = b := by
  obtain ⟨d1, s1, r1, e1⟩ := a
  obtain ⟨d2, s2, r2, e2⟩ := b
  by_cases h1 : d1 = d2 <;> by_cases h2 : s1 = s2 <;> by_cases h3 : r1 = r2 <;>
    by_cases h4 : e1 = e2 <;> simp [replay, patchOf, h1, h2, h3, h4]

/-- A patch is empty exactly when the projection did not change. -/
theorem patchOf_empty_iff (a b : Proj) : patchOf a b = noPatch ↔ a = b := by
  obtain ⟨d1, s1, r1, e1⟩ := a
  obtain ⟨d2, s2, r2, e2⟩ := b
  first
    | (simp [patchOf, noPatch]; done)
    | (constructor <;> intro h <;> simp_all [patchOf, noPatch])

theorem patchOf_self (a : Proj) : patchOf a a = noPatch := by
  simp [patchOf, noPatch]

theorem patch_of_proj_eq {a b : Proj} (h : b = a) : patchOf a b = noPatch := by
  subst h
  exact patchOf_self _

/-- A transition that leaves the model state and the rows unchanged reports no group. -/
theorem patch_of_eq {s s' : St} {z z' : SS} (h : s' = s) (hz : z' = z) :
    patchOf (proj s z) (proj s' z') = noPatch := by
  subst h
  subst hz
  exact patchOf_self _

theorem patch_doc_of_rev {s s' : St} {z z' : SS} (h : s.rev ≠ s'.rev) :
    (patchOf (proj s z) (proj s' z')).doc = true := by
  have hne : (proj s z).doc ≠ (proj s' z').doc := by
    intro hh
    have h1 : (s.rev, s.undo.length, s.redo.length) = (s'.rev, s'.undo.length, s'.redo.length) := hh
    exact h (Prod.mk.inj h1).1
  simp [patchOf, hne]

theorem patch_rich_of_ne {a b : Proj} (h : a.rich ≠ b.rich) : (patchOf a b).rich = true := by
  simp [patchOf, h]

/-- Replay reconstructs the projection of the state after any modeled transition. -/
theorem transition_replay (s s' : St) (z z' : SS) :
    replay (proj s z) (proj s' z') (patchOf (proj s z) (proj s' z')) = proj s' z' :=
  replay_patchOf _ _

/-! Text edits and history -/

/-- An empty cut with empty insertion (the no-op) reports no group at all. -/
theorem noop_patch (c : Cut) (h : isNoop c = true) (keep : Nat → Bool) (sel : Nat × Nat)
    (s : St) (z : SS) :
    patchOf (proj s z) (proj (applyCut c keep sel s) z) = noPatch :=
  patch_of_eq (noop_skipped c h keep sel s) rfl

/-- Any other cut, including an identical replacement, reports the Document group. -/
theorem cut_patch_doc (c : Cut) (h : isNoop c = false) (keep : Nat → Bool) (sel : Nat × Nat)
    (s : St) (z : SS) :
    (patchOf (proj s z) (proj (applyCut c keep sel s) z)).doc = true := by
  have e : applyCut c keep sel s = edit keep sel s := by
    simp [applyCut, h]
  rw [e]
  apply patch_doc_of_rev
  have := (edit_revision keep sel s).1
  omega

/-- Undo and redo with an empty stack are legal misses: no group. -/
theorem undo_empty_patch {s : St} (z : SS) (e : s.undo = []) :
    patchOf (proj s z) (proj (undo s) z) = noPatch :=
  patch_of_eq (by simp [undo, e]) rfl

theorem redo_empty_patch {s : St} (z : SS) (e : s.redo = []) :
    patchOf (proj s z) (proj (redo s) z) = noPatch :=
  patch_of_eq (by simp [redo, e]) rfl

theorem undo_patch_doc {s : St} {h : Hist} {t : List Hist} (z : SS) (e : s.undo = h :: t) :
    (patchOf (proj s z) (proj (undo s) z)).doc = true := by
  apply patch_doc_of_rev
  have := (undo_restores e).2.2
  omega

theorem redo_patch_doc {s : St} {h : Hist} {t : List Hist} (z : SS) (e : s.redo = h :: t) :
    (patchOf (proj s z) (proj (redo s) z)).doc = true := by
  apply patch_doc_of_rev
  have := (redo_restores e).2.2
  omega

/-- Inline insertion reports Document and Rich and never the stream rows. -/
theorem insElem_patch (sel : Nat × Nat) (s : St) (z : SS) :
    (patchOf (proj s z) (proj (insElem s sel) z)).doc = true ∧
    (patchOf (proj s z) (proj (insElem s sel) z)).rich = true ∧
    (patchOf (proj s z) (proj (insElem s sel) z)).ent = false := by
  refine ⟨?_, ?_, ?_⟩
  · apply patch_doc_of_rev
    have : (insElem s sel).rev = s.rev + 1 := rfl
    omega
  · apply patch_rich_of_ne
    intro hh
    have h1 := congrArg (fun (p : List (Nat × Option Nat) × Nat) => p.1.length) hh
    first
      | (simp [proj, insElem, pushHist] at h1; done)
      | (simp [proj, insElem, pushHist] at h1; omega)
  · simp [patchOf, proj]

/-! Seeks -/

theorem proj_seek_live {s : St} {id t : Nat} (z : SS) (hlive : id ∈ s.cur.ids) :
    proj (seek s id t) z = ⟨(s.rev, s.undo.length, s.redo.length), s.cur.sel,
      (s.cur.ids.map (fun i => (i, look ((id, t) :: s.seeks) i)), s.next), z⟩ := by
  rw [seek_live hlive] <;> rfl

theorem proj_seek_same {s : St} {id t : Nat} (z : SS) (hlive : id ∈ s.cur.ids)
    (hv : look s.seeks id = some t) : proj (seek s id t) z = proj s z := by
  rw [proj_seek_live z hlive]
  simp [proj, look_cons_same hv]

/-- A stale seek (absent identity) reports no group. -/
theorem seek_absent_patch {s : St} {id t : Nat} (z : SS) (h : id ∉ s.cur.ids) :
    patchOf (proj s z) (proj (seek s id t) z) = noPatch :=
  patch_of_eq (seek_absent h) rfl

/-- A repeated seek to the position already held reports no group. -/
theorem seek_repeat_patch {s : St} {id t : Nat} (z : SS) (hlive : id ∈ s.cur.ids)
    (hv : look s.seeks id = some t) :
    patchOf (proj s z) (proj (seek s id t) z) = noPatch :=
  patch_of_proj_eq (proj_seek_same z hlive hv)

/-- A seek that changes the position reports exactly the Rich group. -/
theorem seek_hit_patch {s : St} {id t : Nat} (z : SS) (hlive : id ∈ s.cur.ids)
    (hv : look s.seeks id ≠ some t) :
    patchOf (proj s z) (proj (seek s id t) z) = ⟨false, false, true, false⟩ := by
  have e := proj_seek_live (t := t) z hlive
  have hr : (proj s z).rich ≠ (proj (seek s id t) z).rich := by
    intro h
    rw [e] at h
    have h' : (s.cur.ids.map (fun i => (i, look s.seeks i)), s.next) =
        (s.cur.ids.map (fun i => (i, look ((id, t) :: s.seeks) i)), s.next) := h
    have h1 := (Prod.mk.inj h').1
    have hm : (id, some t) ∈ s.cur.ids.map (fun i => (i, look ((id, t) :: s.seeks) i)) :=
      List.mem_map.mpr ⟨id, hlive, by simp [look]⟩
    have hm' : (id, some t) ∈ s.cur.ids.map (fun i => (i, look s.seeks i)) :=
      Eq.mp (congrArg (fun (l : List (Nat × Option Nat)) => (id, some t) ∈ l) h1.symm) hm
    obtain ⟨j, _, hj⟩ := List.mem_map.mp hm'
    have hj' := Prod.mk.inj hj
    have hj1 : j = id := hj'.1
    have hj2 : look s.seeks j = some t := hj'.2
    rw [hj1] at hj2
    exact hv hj2
  have hd : (proj s z).doc = (proj (seek s id t) z).doc := by rw [e] <;> rfl
  have hs : (proj s z).sel = (proj (seek s id t) z).sel := by rw [e] <;> rfl
  have he : (proj s z).ent = (proj (seek s id t) z).ent := by rw [e] <;> rfl
  simp [patchOf, hd, hs, he, hr]

/-- The stale-seek scenario of the dispatcher: seek (live), undo, stale seek, redo,
    each with its patch. The stale seek is a miss and redo restores the first seek. -/
theorem stale_seek_scenario {s : St} {id t t' : Nat} (z : SS)
    (hlive : id ∈ s.cur.ids)
    (habs : id ∉ (undo (seek s id t)).cur.ids)
    (hback : id ∈ (redo (undo (seek s id t))).cur.ids) :
    patchOf (proj (undo (seek s id t)) z) (proj (seek (undo (seek s id t)) id t') z) = noPatch ∧
    pos (redo (seek (undo (seek s id t)) id t')) id = some t :=
  ⟨seek_absent_patch z habs, stale_seek_keeps_restored hlive habs hback⟩

/-! Stream rows -/

/-- Appending an empty chunk reports no group. -/
theorem append_empty_patch (s : St) (z : SS) (id : Nat) :
    patchOf (proj s z) (proj s (appendS id 0 z)) = noPatch :=
  patch_of_eq rfl (append_empty id z)

/-- Appending to an absent or finished row reports no group. -/
theorem append_miss_patch (s : St) (z : SS) (id n : Nat)
    (h : ∀ r ∈ z.rows, ¬ (r.id = id ∧ r.live = true)) :
    patchOf (proj s z) (proj s (appendS id n z)) = noPatch :=
  patch_of_eq rfl (append_miss id n z h)

/-- Appending a nonempty chunk to a live addressed row reports exactly Entries. -/
theorem append_hit_patch (s : St) (z : SS) (id n : Nat) (hn : 0 < n)
    (h : ∃ r ∈ z.rows, r.id = id ∧ r.live = true) :
    patchOf (proj s z) (proj s (appendS id n z)) = ⟨false, false, false, true⟩ := by
  have hne : z ≠ appendS id n z := fun hh => append_ne id n hn z h hh.symm
  simp [patchOf, proj, hne]

/-- Finishing an absent or already finished row reports no group. -/
theorem finish_miss_patch (s : St) (z : SS) (id : Nat)
    (h : ∀ r ∈ z.rows, ¬ (r.id = id ∧ r.live = true)) :
    patchOf (proj s z) (proj s (finishS id z)) = noPatch :=
  patch_of_eq rfl (finish_miss id z h)

/-- Finishing a live addressed row reports exactly Entries. -/
theorem finish_hit_patch (s : St) (z : SS) (id : Nat)
    (h : ∃ r ∈ z.rows, r.id = id ∧ r.live = true) :
    patchOf (proj s z) (proj s (finishS id z)) = ⟨false, false, false, true⟩ := by
  have hne : z ≠ finishS id z := fun hh => finish_ne id z h hh.symm
  simp [patchOf, proj, hne]

/-- Repeated finish reports no group the second time. -/
theorem finish_repeat_patch (s : St) (z : SS) (id : Nat) :
    patchOf (proj s (finishS id z)) (proj s (finishS id (finishS id z))) = noPatch :=
  patch_of_eq rfl (finish_idempotent id z)

/-! ### Direct versus coded execution (conditional on the codec) -/

section Codec
variable {Cmd Bytes S : Type}

/-- Fold of the dispatcher over decoded bytes; an undecodable frame stops nothing here
    (the native sequence runner stops at the first error; the premise rules it out). -/
def runDirect (run : S → Cmd → S) (s : S) (cs : List Cmd) : S := cs.foldl run s

def runCoded (run : S → Cmd → S) (enc : Cmd → Bytes) (dec : Bytes → Option Cmd) (s : S) (cs : List Cmd) : S :=
  cs.foldl (fun s c => match dec (enc c) with | some c' => run s c' | none => s) s

/-- Under the one-step left-inverse premise the coded fold equals the direct fold. -/
theorem coded_eq_direct (run : S → Cmd → S) (enc : Cmd → Bytes) (dec : Bytes → Option Cmd)
    (hinv : ∀ c, dec (enc c) = some c) (cs : List Cmd) :
    ∀ s, runCoded run enc dec s cs = runDirect run s cs := by
  induction cs with
  | nil => intro s; rfl
  | cons c rest ih =>
    intro s
    have step : (match dec (enc c) with | some c' => run s c' | none => s) = run s c := by
      rw [hinv]
    show List.foldl _ (match dec (enc c) with | some c' => run s c' | none => s) rest
        = List.foldl run (run s c) rest
    rw [step]
    exact ih (run s c)

/-- Agreement after every prefix. -/
theorem prefix_agree (run : S → Cmd → S) (enc : Cmd → Bytes) (dec : Bytes → Option Cmd)
    (hinv : ∀ c, dec (enc c) = some c) (cs : List Cmd) (s : S) (n : Nat) :
    runCoded run enc dec s (cs.take n) = runDirect run s (cs.take n) :=
  coded_eq_direct run enc dec hinv (cs.take n) s

end Codec

end Emaki.Protocol
