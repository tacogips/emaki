import Emaki.History

namespace Emaki.EditHistory
open Emaki.Doc Emaki.History

structure Step where
  start : Nat
  removed : List Char
  inserted : List Char
  deriving Repr, DecidableEq

def Step.edit (s : Step) : Edit := { fromPos := s.start, toPos := s.start + s.removed.length, insert := s.inserted }
def Step.inverse (s : Step) : Step := { start := s.start, removed := s.inserted, inserted := s.removed }

/-- `s` turns `a` into `b`: the removed text stands at the start in `a`. -/
def Moves (s : Step) (a b : List Char) : Prop :=
  ∃ p q, p.length = s.start ∧ a = p ++ s.removed ++ q ∧ b = p ++ s.inserted ++ q

theorem moves_forward {s : Step} {a b : List Char} (h : Moves s a b) : applyEdit a s.edit = b := by
  obtain ⟨p, q, hp, ha, hb⟩ := h
  subst ha hb
  have cut : (p ++ s.removed).length = s.start + s.removed.length := by simp [hp]
  show (p ++ s.removed ++ q).take s.start ++ s.inserted ++ (p ++ s.removed ++ q).drop (s.start + s.removed.length) = _
  rw [← cut, List.drop_left, ← hp, List.append_assoc p, List.take_left]

theorem moves_inverse {s : Step} {a b : List Char} (h : Moves s a b) : Moves s.inverse b a := by
  obtain ⟨p, q, hp, ha, hb⟩ := h
  exact ⟨p, q, hp, hb, ha⟩

theorem moves_backward {s : Step} {a b : List Char} (h : Moves s a b) :
    applyEdit b s.inverse.edit = a := moves_forward (moves_inverse h)

/-- The step an applied edit records. -/
def Step.of (doc : List Char) (e : Edit) : Step :=
  { start := e.fromPos, removed := (doc.drop e.fromPos).take (e.toPos - e.fromPos), inserted := e.insert }

theorem of_moves (doc : List Char) (e : Edit) (h : e.Wf doc.length) :
    Moves (Step.of doc e) doc (applyEdit doc e) := by
  refine ⟨doc.take e.fromPos, doc.drop e.toPos, ?_, ?_, ?_⟩
  · simp [Step.of]; have := h.1; have := h.2; omega
  · have h1 := h.1
    have : doc.drop e.toPos = (doc.drop e.fromPos).drop (e.toPos - e.fromPos) := by
      rw [List.drop_drop]; congr 1; omega
    show doc = _ ++ List.take (e.toPos - e.fromPos) (doc.drop e.fromPos) ++ _
    rw [this, List.append_assoc, List.take_append_drop, List.take_append_drop]
  · rfl

/-- The inverse-edit law. -/
theorem inverse_edit (doc : List Char) (e : Edit) (h : e.Wf doc.length) :
    applyEdit (applyEdit doc e) (Step.of doc e).inverse.edit = doc :=
  moves_backward (of_moves doc e h)

inductive Path : List Step → List Char → List Char → Prop
  | nil (a) : Path [] a a
  | cons {s ss a b c} : Moves s a b → Path ss b c → Path (s :: ss) a c

theorem Path.append {xs ys : List Step} {a b c : List Char} (h : Path xs a b) (g : Path ys b c) :
    Path (xs ++ ys) a c := by
  induction h with
  | nil => exact g
  | cons m _ ih => exact .cons m (ih g)

def forward (ss : List Step) (a : List Char) : List Char := ss.foldl (fun d s => applyEdit d s.edit) a
def backward (ss : List Step) (b : List Char) : List Char :=
  ss.reverse.foldl (fun d s => applyEdit d s.inverse.edit) b

theorem Path.forward_eq {ss a b} (h : Path ss a b) : forward ss a = b := by
  induction h with
  | nil => rfl
  | cons m _ ih => simpa [forward, moves_forward m] using ih

theorem Path.backward_eq {ss a b} (h : Path ss a b) : backward ss b = a := by
  induction h with
  | nil => rfl
  | cons m _ ih =>
    simp only [backward, List.reverse_cons, List.foldl_append, List.foldl_cons, List.foldl_nil] at ih ⊢
    rw [ih]; exact moves_backward m

structure Entry where
  bridge : List Step
  step : Step
  beforeSel : Selection
  afterSel : Selection
  bytes : Nat

/-- One entry stands for one snapshot. -/
def Same (d : Entry) (s : HistoryEntry) : Prop :=
  Moves d.step s.beforeDoc s.afterDoc ∧ d.beforeSel = s.beforeSel ∧ d.afterSel = s.afterSel ∧ d.bytes = s.bytes

/-- Done entries, newest first, below a document `a` that is the after text of the newest. -/
inductive Down : List Char → List Entry → List HistoryEntry → Prop
  | nil (a) : Down a [] []
  | last {a d s} : s.afterDoc = a → Same d s → Down a [d] [s]
  | cons {a d s d' s' ds ss} : s.afterDoc = a → Same d s → Path d.bridge s'.afterDoc s.beforeDoc →
      Down s'.afterDoc (d' :: ds) (s' :: ss) → Down a (d :: d' :: ds) (s :: s' :: ss)

/-- Undone entries, next redo first, above a document `b` that is the before text of the next. -/
inductive Up : List Char → List Entry → List HistoryEntry → Prop
  | nil (b) : Up b [] []
  | last {b d s} : s.beforeDoc = b → Same d s → Up b [d] [s]
  | cons {b d s d' s' ds ss} : s.beforeDoc = b → Same d s → Path d'.bridge s.afterDoc s'.beforeDoc →
      Up s'.beforeDoc (d' :: ds) (s' :: ss) → Up b (d :: d' :: ds) (s :: s' :: ss)

theorem Down.drop {a ds ss} (h : Down a ds ss) : Down a ds.dropLast (dropOldest ss) := by
  induction h with
  | nil => exact .nil _
  | last => exact .nil _
  | @cons a d s d' s' ds ss ha hs hp hd ih =>
    cases hd with
    | last => exact .last ha hs
    | cons h1 h2 h3 h4 => exact .cons ha hs hp ih

theorem Up.drop {b ds ss} (h : Up b ds ss) : Up b ds.dropLast (dropOldest ss) := by
  induction h with
  | nil => exact .nil _
  | last => exact .nil _
  | @cons b d s d' s' ds ss hb hs hp hd ih =>
    cases hd with
    | last => exact .last hb hs
    | cons h1 h2 h3 h4 => exact .cons hb hs hp ih

/-- The live document, the unrecorded steps since the anchor and both stacks. The anchor is the before
    text of the next redo entry when `atBefore`, else the after text of the newest done entry. -/
structure State where
  live : List Char
  pending : List Step
  atBefore : Bool
  done : List Entry
  undone : List Entry

inductive Rep : State → List HistoryEntry → List HistoryEntry → Prop
  | fresh {a live p ds ts} : Path p a live → Down a ds ts → Rep ⟨live, p, false, ds, []⟩ ts []
  | redone {a b live p ds ts u us s ss} : Path p a live → Down a ds ts → Path u.bridge a b →
      Up b (u :: us) (s :: ss) → s.beforeDoc = b → Rep ⟨live, p, false, ds, u :: us⟩ ts (s :: ss)
  | bottom {a live p u us s ss} : Path p a live → Up a (u :: us) (s :: ss) → s.beforeDoc = a →
      Rep ⟨live, p, true, [], u :: us⟩ [] (s :: ss)
  | undone {a live p d ds t ts u us s ss} : Path p a live → Up a (u :: us) (s :: ss) → s.beforeDoc = a →
      Path u.bridge t.afterDoc a → Down t.afterDoc (d :: ds) (t :: ts) →
      Rep ⟨live, p, true, d :: ds, u :: us⟩ (t :: ts) (s :: ss)

def topBridge : List Entry → List Step
  | [] => []
  | u :: _ => u.bridge

/-- The document of the newest done entry's after text. -/
def State.back (st : State) : List Char :=
  let a := backward st.pending st.live
  if st.atBefore then backward (topBridge st.undone) a else a

def State.undo (st : State) : Option State :=
  match st.done with
  | [] => none
  | d :: ds => some ⟨applyEdit st.back d.step.inverse.edit, [], true, ds, d :: st.undone⟩

def State.redo (st : State) : Option State :=
  match st.undone with
  | [] => none
  | u :: us =>
    let a := backward st.pending st.live
    let b := if st.atBefore then a else forward u.bridge a
    some ⟨applyEdit b u.step.edit, [], false, u :: st.done, us⟩

/-- The steps that a new entry must bridge; none when nothing older is retained. -/
def State.bridge (st : State) : List Step :=
  if st.done.isEmpty then [] else (if st.atBefore then topBridge st.undone else []) ++ st.pending

def State.record (st : State) (e : Edit) (bs as : Selection) (bytes : Nat) : State :=
  let entry := { bridge := st.bridge, step := Step.of st.live e, beforeSel := bs, afterSel := as, bytes := bytes }
  ⟨applyEdit st.live e, [], false, entry :: st.done, []⟩

def State.unrecorded (st : State) (e : Edit) : State :=
  { st with live := applyEdit st.live e, pending := st.pending ++ [Step.of st.live e] }

/-- Undo restores the recorded before text, whatever was edited since. -/
theorem undo_refines {st : State} {t : HistoryEntry} {ts us} (h : Rep st (t :: ts) us) :
    ∃ n, st.undo = some n ∧ n.live = t.beforeDoc ∧ Rep n ts (t :: us) := by
  cases h with
  | fresh hp hd =>
    cases hd with
    | last ha hs =>
      subst ha
      refine ⟨_, rfl, ?_, ?_⟩
      · simp [State.back, hp.backward_eq, moves_backward hs.1]
      · simp only [State.back, hp.backward_eq, moves_backward hs.1, Bool.false_eq_true, ↓reduceIte]
        exact .bottom (.nil _) (.last rfl hs) rfl
    | cons ha hs hb hr =>
      subst ha
      refine ⟨_, rfl, ?_, ?_⟩
      · simp [State.back, hp.backward_eq, moves_backward hs.1]
      · simp only [State.back, hp.backward_eq, moves_backward hs.1, Bool.false_eq_true, ↓reduceIte]
        exact .undone (.nil _) (.last rfl hs) rfl hb hr
  | redone hp hd hu hup hs0 =>
    cases hd with
    | last ha hs =>
      subst ha; subst hs0
      refine ⟨_, rfl, ?_, ?_⟩
      · simp [State.back, hp.backward_eq, moves_backward hs.1]
      · simp only [State.back, hp.backward_eq, moves_backward hs.1, Bool.false_eq_true, ↓reduceIte]
        exact .bottom (.nil _) (.cons rfl hs hu hup) rfl
    | cons ha hs hb hr =>
      subst ha; subst hs0
      refine ⟨_, rfl, ?_, ?_⟩
      · simp [State.back, hp.backward_eq, moves_backward hs.1]
      · simp only [State.back, hp.backward_eq, moves_backward hs.1, Bool.false_eq_true, ↓reduceIte]
        exact .undone (.nil _) (.cons rfl hs hu hup) rfl hb hr
  | undone hp hup hs0 hu hd =>
    cases hd with
    | last ha hs =>
      subst hs0
      refine ⟨_, rfl, ?_, ?_⟩
      · simp [State.back, topBridge, hp.backward_eq, hu.backward_eq, moves_backward hs.1]
      · simp only [State.back, topBridge, hp.backward_eq, hu.backward_eq, moves_backward hs.1, ↓reduceIte]
        exact .bottom (.nil _) (.cons rfl hs hu hup) rfl
    | cons ha hs hb hr =>
      subst hs0
      refine ⟨_, rfl, ?_, ?_⟩
      · simp [State.back, topBridge, hp.backward_eq, hu.backward_eq, moves_backward hs.1]
      · simp only [State.back, topBridge, hp.backward_eq, hu.backward_eq, moves_backward hs.1, ↓reduceIte]
        exact .undone (.nil _) (.cons rfl hs hu hup) rfl hb hr

/-- A done stack below the after text of an entry that is put back on it. -/
theorem Down.push {a : List Char} {ds ts} {d : Entry} {s : HistoryEntry} (h : Down a ds ts) (hs : Same d s)
    (hb : ds ≠ [] → Path d.bridge a s.beforeDoc) : Down s.afterDoc (d :: ds) (s :: ts) := by
  cases h with
  | nil => exact .last rfl hs
  | last ha hx => subst ha; exact .cons rfl hs (hb (by simp)) (.last rfl hx)
  | cons ha hx hp hr => subst ha; exact .cons rfl hs (hb (by simp)) (.cons rfl hx hp hr)

theorem after_redo {u : Entry} {us : List Entry} {s : HistoryEntry} {ss ds ts}
    (hup : Up s.beforeDoc (u :: us) (s :: ss)) (hd : Down s.afterDoc (u :: ds) (s :: ts)) :
    Rep ⟨s.afterDoc, [], false, u :: ds, us⟩ (s :: ts) ss := by
  cases hup with
  | last _ _ => exact .fresh (.nil _) hd
  | cons _ _ hp hr => exact .redone (.nil _) hd hp hr rfl

/-- Redo restores the recorded after text, whatever was edited since. -/
theorem redo_refines {st : State} {s : HistoryEntry} {ts ss} (h : Rep st ts (s :: ss)) :
    ∃ n, st.redo = some n ∧ n.live = s.afterDoc ∧ Rep n (s :: ts) ss := by
  have same : ∀ {b u us}, Up b (u :: us) (s :: ss) → Same u s := by
    intro b u us hu; cases hu <;> assumption
  cases h with
  | redone hp hd hu hup hs0 =>
    subst hs0
    have hs := same hup
    refine ⟨_, rfl, ?_, ?_⟩
    · simp [hp.backward_eq, hu.forward_eq, moves_forward hs.1]
    · simp only [hp.backward_eq, hu.forward_eq, moves_forward hs.1, Bool.false_eq_true, ↓reduceIte]
      exact after_redo hup (hd.push hs (fun _ => hu))
  | bottom hp hup hs0 =>
    subst hs0
    have hs := same hup
    refine ⟨_, rfl, ?_, ?_⟩
    · simp [hp.backward_eq, moves_forward hs.1]
    · simp only [hp.backward_eq, moves_forward hs.1, ↓reduceIte]
      exact after_redo hup (.last rfl hs)
  | undone hp hup hs0 hu hd =>
    subst hs0
    have hs := same hup
    refine ⟨_, rfl, ?_, ?_⟩
    · simp [hp.backward_eq, moves_forward hs.1]
    · simp only [hp.backward_eq, moves_forward hs.1, ↓reduceIte]
      exact after_redo hup (hd.push hs (fun _ => hu))

/-- A recorded edit is a snapshot push of both whole texts. -/
theorem record_refines {st : State} {ts ss} (h : Rep st ts ss) (e : Edit) (wf : e.Wf st.live.length)
    (bs as : Selection) (bytes : Nat) :
    Rep (st.record e bs as bytes)
      ({ beforeDoc := st.live, afterDoc := applyEdit st.live e, beforeSel := bs, afterSel := as, bytes := bytes } :: ts) [] := by
  have hm := of_moves st.live e wf
  cases h with
  | fresh hp hd =>
    refine .fresh (.nil _) (hd.push (s := ⟨_, _, bs, as, bytes⟩) ⟨hm, rfl, rfl, rfl⟩ ?_)
    intro ne; simpa [State.bridge, ne] using hp
  | redone hp hd _ _ _ =>
    refine .fresh (.nil _) (hd.push (s := ⟨_, _, bs, as, bytes⟩) ⟨hm, rfl, rfl, rfl⟩ ?_)
    intro ne; simpa [State.bridge, ne] using hp
  | bottom _ _ _ => exact .fresh (.nil _) (.last rfl ⟨hm, rfl, rfl, rfl⟩)
  | undone hp _ _ hu hd =>
    refine .fresh (.nil _) (hd.push (s := ⟨_, _, bs, as, bytes⟩) ⟨hm, rfl, rfl, rfl⟩ ?_)
    intro _; simpa [State.bridge, topBridge] using hu.append hp

/-- An unrecorded edit or a load leaves both snapshot stacks alone. -/
theorem unrecorded_refines {st : State} {ts ss} (h : Rep st ts ss) (e : Edit) (wf : e.Wf st.live.length) :
    Rep (st.unrecorded e) ts ss := by
  have hm := Path.cons (of_moves st.live e wf) (.nil _)
  cases h with
  | fresh hp hd => exact .fresh (hp.append hm) hd
  | redone hp hd hu hup hs => exact .redone (hp.append hm) hd hu hup hs
  | bottom hp hup hs => exact .bottom (hp.append hm) hup hs
  | undone hp hup hs hu hd => exact .undone (hp.append hm) hup hs hu hd

/-- Evicting the oldest done entry evicts the oldest done snapshot. -/
theorem drop_done_refines {st : State} {ts ss} (h : Rep st ts ss) :
    Rep { st with done := st.done.dropLast } (dropOldest ts) ss := by
  cases h with
  | fresh hp hd => exact .fresh hp hd.drop
  | redone hp hd hu hup hs => exact .redone hp hd.drop hu hup hs
  | bottom hp hup hs => exact .bottom hp hup hs
  | undone hp hup hs hu hd =>
    cases hd with
    | last _ _ => exact .bottom hp hup hs
    | cons ha hx hb hr =>
      have := (Down.cons ha hx hb hr).drop
      cases hr with
      | last _ _ => exact .undone hp hup hs hu this
      | cons _ _ _ _ => exact .undone hp hup hs hu this

/-- Evicting an undone entry that is not the last one evicts the oldest undone snapshot. -/
theorem drop_undone_refines {st : State} {ts s s' ss} (h : Rep st ts (s :: s' :: ss)) :
    Rep { st with undone := st.undone.dropLast } ts (dropOldest (s :: s' :: ss)) := by
  have cut : ∀ {b u us}, Up b (u :: us) (s :: s' :: ss) →
      ∃ v vs, (u :: us).dropLast = u :: vs ∧ us = v :: (us.drop 1) ∧ Up b (u :: vs) (dropOldest (s :: s' :: ss)) := by
    intro b u us hu
    have hd := hu.drop
    cases hu with
    | cons _ _ _ _ => exact ⟨_, _, rfl, rfl, hd⟩
  cases h with
  | redone hp hd hu hup hs =>
    obtain ⟨_, vs, e, _, hu'⟩ := cut hup
    simp only [e]; exact .redone hp hd hu hu' hs
  | bottom hp hup hs =>
    obtain ⟨_, vs, e, _, hu'⟩ := cut hup
    simp only [e]; exact .bottom hp hu' hs
  | undone hp hup hs hu hd =>
    obtain ⟨_, vs, e, _, hu'⟩ := cut hup
    simp only [e]; exact .undone hp hu' hs hu hd

/-- With nothing retained the state starts again without a bridge. -/
theorem empty_refines (live : List Char) : Rep ⟨live, [], false, [], []⟩ [] [] := .fresh (.nil _) (.nil _)

/-! The charge: 128 bytes, the removed and the inserted text, and for each bridged step 24 bytes of
record plus its two texts. `size` is the byte length of a text. -/

def stepCharge (size : List Char → Nat) (s : Step) : Nat := size s.removed + size s.inserted

def pathCharge (size : List Char → Nat) : List Step → Nat
  | [] => 0
  | s :: ss => 24 + stepCharge size s + pathCharge size ss

def charge (size : List Char → Nat) (bridge : List Step) (s : Step) : Nat :=
  128 + stepCharge size s + pathCharge size bridge

theorem pathCharge_append (size : List Char → Nat) (xs ys : List Step) :
    pathCharge size (xs ++ ys) = pathCharge size xs + pathCharge size ys := by
  induction xs with
  | nil => simp [pathCharge]
  | cons x xs ih => simp only [List.cons_append, pathCharge, ih]; omega

/-- Without unrecorded edits an entry never costs more than its two whole texts, so the same budget
    keeps at least the same steps. -/
theorem charge_le_snapshot (size : List Char → Nat) (add : ∀ x y, size (x ++ y) = size x + size y)
    {s : Step} {a b : List Char} (h : Moves s a b) : charge size [] s ≤ 128 + size a + size b := by
  obtain ⟨p, q, _, ha, hb⟩ := h
  subst ha hb
  simp only [charge, stepCharge, pathCharge, add]
  omega

end Emaki.EditHistory
