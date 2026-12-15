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
      `redo_*`) and never move the seek table, so the latest seek survives for a
      restored identity and never applies to an absent one (`pos_*`);
    * ordered stream rows get fresh identities from one counter and append and
      finish act only on the addressed active row (`start_*`, `append_*`,
      `finish_*`, `append_empty`);
    * a patch computed as "the groups that differ" reconstructs the new
      projection from the old one and is empty exactly when nothing changed
      (`refresh_eq`, `patch_empty_iff`);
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

/-- The latest changed seek per identity is the first matching pair. -/
def seek (s : St) (id t : Nat) : St := { s with seeks := (id, t) :: s.seeks }

def look : List (Nat × Nat) → Nat → Option Nat
  | [], _ => none
  | (k, v) :: r, id => if k = id then some v else look r id

/-- Current video position: only defined for an identity that is live now. -/
def pos (s : St) (id : Nat) : Option Nat :=
  if id ∈ s.cur.ids then look s.seeks id else none

/-! ### Invariants -/

abbrev ImgOk (n : Nat) (i : Img) : Prop := Uniq i.ids ∧ ∀ x ∈ i.ids, x < n
abbrev HistOk (n : Nat) (h : Hist) : Prop := ImgOk n h.b ∧ ImgOk n h.a

/-- Live and saved identities are unique per image and below the counter. -/
abbrev Inv (s : St) : Prop :=
  ImgOk s.next s.cur ∧ (∀ h ∈ s.undo, HistOk s.next h) ∧ (∀ h ∈ s.redo, HistOk s.next h)

theorem imgOk_mono {n m : Nat} {i : Img} (h : ImgOk n i) (hnm : n ≤ m) : ImgOk m i :=
  ⟨h.1, fun x hx => Nat.lt_of_lt_of_le (h.2 x hx) hnm⟩

theorem inv_seek {s : St} (h : Inv s) (id t : Nat) : Inv (seek s id t) := h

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
  simp [pos, seek, look, hlive]

theorem pos_seek_other (s : St) (id t j : Nat) (hne : id ≠ j) : pos (seek s id t) j = pos s j := by
  simp [pos, seek, look, hne]

/-! ### Ordered stream rows -/

structure Row where
  id   : Nat
  live : Bool
  len  : Nat

structure SS where
  rows : List Row
  next : Nat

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

/-! ### Patch reconstruction and exact emptiness -/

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
