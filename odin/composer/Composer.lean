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

end Composer
