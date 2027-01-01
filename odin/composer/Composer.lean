import Lean

namespace Composer

inductive Role where
  | user | assistant
  deriving DecidableEq, Repr

structure Entry where
  id : Nat
  role : Role
  text : String
  live : Bool
  deriving DecidableEq, Repr

structure State where
  draft : String
  selection : Nat × Nat
  rich : Nat
  focus : Bool
  marked : Bool
  history : List Entry
  nextId : Nat
  scratch : String
  events : List Entry
  deriving DecidableEq, Repr

/-- The stream owner allocates the current next ID and advances it once. -/
def insertedUser (s : State) : Entry := ⟨s.nextId, .user, s.draft, false⟩

def cleanScratch (s : State) : State := { s with scratch := "" }

inductive InsertResult where
  | failed | inserted
  deriving DecidableEq

/-- Staging is private; an unsuccessful insertion clears stream scratch. -/
def submit (s : State) (staged : Bool) (result : InsertResult) : State :=
  if !s.focus || s.marked || s.draft == "" then s
  else if !staged then s
  else match result with
    | .failed => cleanScratch s
    | .inserted =>
      let e := insertedUser s
      { s with draft := "", selection := (0, 0), rich := 0, history := s.history ++ [e], nextId := s.nextId + 1, scratch := "", events := s.events ++ [e] }

/-- Public boundaries have empty private stream scratch. -/
def Boundary (s : State) : Prop := s.scratch = ""

/-- Existing IDs are below the stream's next allocation. -/
def Fresh (s : State) : Prop := ∀ e ∈ s.history, e.id < s.nextId

theorem submit_failure_preserves (s : State) (staged : Bool)
    (boundary : Boundary s) : submit s staged .failed = s := by
  cases s with
  | mk draft selection rich focus marked history nextId scratch events =>
    simp only [Boundary] at boundary
    subst scratch
    simp [submit, cleanScratch]

theorem submit_success (s : State) (focused : s.focus = true)
    (unmarked : s.marked = false) (nonempty : s.draft ≠ "") :
    let t := submit s true .inserted
    t.history = s.history ++ [⟨s.nextId, .user, s.draft, false⟩] ∧
    t.nextId = s.nextId + 1 ∧ t.draft = "" ∧ t.scratch = "" ∧
    t.focus = s.focus ∧ t.events = s.events ++ [insertedUser s] := by
  simp [submit, insertedUser, focused, unmarked, nonempty]

theorem submit_fresh_id (s : State) (fresh : Fresh s) :
    ∀ e ∈ s.history, e.id ≠ (insertedUser s).id := by
  intro e member equal
  have h := fresh e member
  simp [insertedUser] at equal
  omega

/-- Delivery occurs only after the committed state has been cleared. -/
def deliver (s : State) : State × List Entry := (s, s.events)

theorem submit_delivery_cleared (s : State) (focused : s.focus = true)
    (unmarked : s.marked = false) (nonempty : s.draft ≠ "") :
    (deliver (submit s true .inserted)).1.draft = "" ∧
    (deliver (submit s true .inserted)).2 = s.events ++ [insertedUser s] := by
  simp [deliver, submit, focused, unmarked, nonempty]

/-- Append and finish act only on a live matching assistant. Empty append is valid. -/
def changeEntry (target : Nat) (chunk : String) (finish : Bool) (e : Entry) : Entry :=
  if e.id = target ∧ e.role = .assistant ∧ e.live then
    if finish then { e with live := false } else { e with text := e.text ++ chunk }
  else e

def streamChange (s : State) (target : Nat) (chunk : String) (finish : Bool) : State :=
  { s with history := s.history.map (changeEntry target chunk finish) }

theorem change_non_target (target : Nat) (chunk : String) (finish : Bool)
    (e : Entry) (different : e.id ≠ target) :
    changeEntry target chunk finish e = e := by
  simp [changeEntry, different]

theorem stream_preserves_composer (s : State) (id : Nat) (chunk : String) (finish : Bool) :
    (streamChange s id chunk finish).draft = s.draft ∧
    (streamChange s id chunk finish).events = s.events ∧
    (streamChange s id chunk finish).nextId = s.nextId := by
  simp [streamChange]

theorem interleaved_non_target (a b : Nat) (x y : String) (f g : Bool)
    (e : Entry) (ha : e.id ≠ a) (hb : e.id ≠ b) :
    changeEntry b y g (changeEntry a x f e) = e := by
  simp [change_non_target, ha, hb]

/- Equal panes. A rational height n / d is measured in units of 1 / (2 d), so the
whole height is 2 n units and the shared edge is exactly n. -/
inductive Pane where
  | history | input
  deriving DecidableEq, Repr

def paneAt (n y : Nat) : Option Pane :=
  if y < n then some .history else if y < 2 * n then some .input else none

theorem history_owns (n y : Nat) : paneAt n y = some .history ↔ y < n := by
  by_cases h1 : y < n <;> by_cases h2 : y < 2 * n <;> simp [paneAt, h1, h2] <;> omega

theorem input_owns (n y : Nat) : paneAt n y = some .input ↔ n ≤ y ∧ y < 2 * n := by
  by_cases h1 : y < n <;> by_cases h2 : y < 2 * n <;> simp [paneAt, h1, h2] <;> omega

theorem outside_misses (n y : Nat) : paneAt n y = none ↔ 2 * n ≤ y := by
  by_cases h1 : y < n <;> by_cases h2 : y < 2 * n <;> simp [paneAt, h1, h2] <;> omega

theorem zero_height_misses (y : Nat) : paneAt 0 y = none := by
  simp [paneAt]

/-- Drawable rows: the history end is floored and the input takes the rest. -/
def historyRows (p : Nat) : Nat := p / 2
def inputRows (p : Nat) : Nat := p - historyRows p

theorem rows_partition (p : Nat) : historyRows p + inputRows p = p := by
  unfold inputRows historyRows; omega

theorem spare_row_is_input (p : Nat) : inputRows p = historyRows p + p % 2 := by
  unfold inputRows historyRows; omega

/-- A focus request needs both AppKit acceptance and exact responder identity. -/
def grant (accepted exactView : Bool) : Bool := accepted && exactView

/-- Input needs logical focus and the native responder together. -/
def effective (logical responder : Bool) : Bool := logical && responder

theorem grant_requires_both (accepted exactView : Bool) :
    grant accepted exactView = true ↔ accepted = true ∧ exactView = true := by
  simp [grant]

theorem rejected_grant_is_ineffective (accepted exactView responder : Bool)
    (rejected : grant accepted exactView = false) :
    effective (grant accepted exactView) responder = false := by
  simp [effective, rejected]

theorem effective_requires_both (logical responder : Bool) :
    effective logical responder = true ↔ logical = true ∧ responder = true := by
  simp [effective]

/-- A Rich insertion offset needs an emitted primary stop with exact UTF-16
units outside a CRLF pair. -/
def admitStop (emitted primary exactUnits crlfInterior : Bool) : Bool :=
  emitted && primary && exactUnits && !crlfInterior

theorem admitStop_exact (emitted primary exactUnits crlfInterior : Bool) :
    admitStop emitted primary exactUnits crlfInterior = true ↔
      emitted = true ∧ primary = true ∧ exactUnits = true ∧ crlfInterior = false := by
  cases emitted <;> cases primary <;> cases exactUnits <;> cases crlfInterior <;> simp [admitStop]

/-- The vertical part of a row inside a viewport of height `view`. -/
def visibleSpan (top height view : Int) : Option (Int × Int) :=
  if max top 0 < min (top + height) view then some (max top 0, min (top + height) view)
  else none

theorem visibleSpan_inside (top height view lo hi : Int)
    (h : visibleSpan top height view = some (lo, hi)) :
    0 ≤ lo ∧ lo < hi ∧ hi ≤ view ∧ top ≤ lo ∧ hi ≤ top + height := by
  unfold visibleSpan at h
  split at h
  · simp only [Option.some.injEq, Prod.mk.injEq] at h
    refine ⟨?_, ?_, ?_, ?_, ?_⟩ <;> omega
  · cases h

/-- History offset after a layout or refresh. A following view sits at the limit;
    otherwise the anchored offset stays, bounded by the limit. Mirrors
    `history_follow_offset` in native/embedded.odin. -/
def followOffset (offset limit : Int) (follow : Bool) : Int :=
  if follow then max 0 limit else max 0 (min offset (max 0 limit))

theorem followOffset_bounded (offset limit : Int) (follow : Bool) (h : 0 ≤ limit) :
    0 ≤ followOffset offset limit follow ∧ followOffset offset limit follow ≤ limit := by
  unfold followOffset
  cases follow <;> simp <;> omega

theorem followOffset_following (offset limit : Int) (h : 0 ≤ limit) :
    followOffset offset limit true = limit := by
  simp [followOffset]; omega

theorem followOffset_growth (offset limit grown : Int)
    (low : 0 ≤ offset) (within : offset ≤ limit) (growth : limit ≤ grown) :
    followOffset offset grown false = offset := by
  simp [followOffset]; omega

variable {α : Type}

def preview (D E : List α) (f t : Nat) : List α := D.take f ++ E ++ D.drop t

theorem take_split (P : List α) {a b : Nat} (h : a ≤ b) :
    P.take a ++ (P.drop a).take (b - a) = P.take b := by
  have := List.take_add (l := P) (i := a) (j := b - a)
  rw [show a + (b - a) = b by omega] at this
  exact this.symm

theorem drop_split (P : List α) {a b : Nat} (h : a ≤ b) :
    (P.drop a).take (b - a) ++ P.drop b = P.drop a := by
  have := List.take_append_drop (b - a) (P.drop a)
  rw [List.drop_drop, show a + (b - a) = b by omega] at this
  exact this

theorem preview_take (D E : List α) (f t n : Nat) (hf : f ≤ D.length) (hn : n ≤ f) :
    (preview D E f t).take n = D.take n := by
  simp only [preview, List.append_assoc]
  rw [List.take_append_of_le_length (by simp; omega), List.take_take, Nat.min_eq_left hn]

theorem preview_drop (D E : List α) (f t k : Nat) (hf : f ≤ D.length) :
    (preview D E f t).drop (f + E.length + k) = D.drop (t + k) := by
  have hl : (D.take f ++ E).length = f + E.length := by simp; omega
  rw [preview, ← hl, List.drop_append, List.drop_of_length_le (Nat.le_add_right _ _)]
  simp only [List.nil_append, List.drop_drop]
  congr 1
  omega

/-- Replacing `[lo, hi)` of the preview is one replacement in the committed draft. -/
theorem splice_preview (D E X : List α) (f t lo hi : Nat) (hf : f ≤ D.length) :
    let P := preview D E f t
    let tail := max hi (f + E.length)
    let from' := min lo f
    let to' := t + (tail - (f + E.length))
    let body := (P.drop from').take (lo - from') ++ X ++ (P.drop hi).take (tail - hi)
    D.take from' ++ body ++ D.drop to' = P.take lo ++ X ++ P.drop hi := by
  intro P tail from' to' body
  have h1 : D.take from' = P.take from' := (preview_take D E f t from' hf (Nat.min_le_right _ _)).symm
  have h2 : D.drop to' = P.drop tail := by
    have := preview_drop D E f t (tail - (f + E.length)) hf
    rw [show f + E.length + (tail - (f + E.length)) = tail by omega] at this
    exact this.symm
  have a := take_split P (Nat.min_le_left lo f)
  have b := drop_split P (Nat.le_max_left hi (f + E.length))
  rw [h1, h2]
  calc _ = (P.take from' ++ (P.drop from').take (lo - from')) ++ X ++ ((P.drop hi).take (tail - hi) ++ P.drop tail) := by
        simp [body, List.append_assoc]
    _ = _ := by rw [a, b]

end Composer
