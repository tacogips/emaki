/-
  Emaki/Doc.lean: Formal specification of the Emaki text document, edits,
  position mapping, selection clamping, read-only filtering, and composition range.
-/

namespace Emaki.Doc

/-- Association bias when mapping a position through an edit. -/
inductive Assoc where
  | before  -- -1: stick to the left of insertions at the boundary
  | after   -- +1: move past insertions at the boundary
  deriving Repr, DecidableEq

/-- A single replacement edit replacing `[fromPos, toPos)` with `insert`. -/
structure Edit where
  fromPos : Nat
  toPos   : Nat
  insert  : List Char
  deriving Repr, DecidableEq

/-- An edit is well-formed for a document of length `len`. -/
def Edit.Wf (e : Edit) (len : Nat) : Prop :=
  e.fromPos ≤ e.toPos ∧ e.toPos ≤ len

/-- Apply an edit to a document represented as a list of characters. -/
def applyEdit (doc : List Char) (e : Edit) : List Char :=
  doc.take e.fromPos ++ e.insert ++ doc.drop e.toPos

/-- Document length after applying a well-formed edit. -/
theorem applyEdit_length (doc : List Char) (e : Edit) (h : e.Wf doc.length) :
    (applyEdit doc e).length = doc.length - (e.toPos - e.fromPos) + e.insert.length := by
  rcases h with ⟨hft, htl⟩
  simp [applyEdit, List.length_append, List.length_take, List.length_drop]
  omega

/-- Map a character offset through a single edit with association bias.
    Matches CodeMirror `@codemirror/state` `ChangeSet.mapPos`:
    - Pure insertion (`fromPos = toPos`): `pos = fromPos` uses `assoc` (`.before => fromPos`, `.after => fromPos + insert.length`).
    - Replacement (`fromPos < toPos`): left endpoint `pos = fromPos` stays at `fromPos`, right endpoint `pos = toPos` maps to `fromPos + insert.length` for both biases; strictly interior positions `(fromPos, toPos)` use `assoc`. -/
def mapPos (e : Edit) (assoc : Assoc) (pos : Nat) : Nat :=
  if pos < e.fromPos then
    pos
  else if pos > e.toPos then
    pos - (e.toPos - e.fromPos) + e.insert.length
  else if e.fromPos < e.toPos then
    if pos = e.fromPos then e.fromPos
    else if pos = e.toPos then e.fromPos + e.insert.length
    else
      match assoc with
      | .before => e.fromPos
      | .after  => e.fromPos + e.insert.length
  else
    match assoc with
    | .before => e.fromPos
    | .after  => e.fromPos + e.insert.length

/-- Concrete CodeMirror parity check: replacing `[1, 2)` with `"XY"` maps `1 -> 1` and `2 -> 3`
    regardless of association bias. -/
theorem mapPos_replace_endpoints (assoc : Assoc) :
    let e : Edit := { fromPos := 1, toPos := 2, insert := ['X', 'Y'] }
    mapPos e assoc 1 = 1 ∧ mapPos e assoc 2 = 3 := by
  cases assoc <;> decide

/-- Mapping any valid document position produces a valid position in the new document. -/
theorem mapPos_le_newLen (doc : List Char) (e : Edit) (assoc : Assoc) (pos : Nat)
    (he : e.Wf doc.length) (hp : pos ≤ doc.length) :
    mapPos e assoc pos ≤ (applyEdit doc e).length := by
  rw [applyEdit_length doc e he]
  rcases he with ⟨hft, htl⟩
  cases assoc <;> dsimp only [mapPos] <;> repeat (split <;> try omega)

/-- Position mapping is monotonic for a fixed association bias. -/
theorem mapPos_mono (e : Edit) (assoc : Assoc) {p1 p2 : Nat}
    (hft : e.fromPos ≤ e.toPos) (h : p1 ≤ p2) :
    mapPos e assoc p1 ≤ mapPos e assoc p2 := by
  cases assoc <;> dsimp only [mapPos] <;> repeat (split <;> try omega)

/-- A text selection with anchor and head offsets. -/
structure Selection where
  anchor : Nat
  head   : Nat
  deriving Repr, DecidableEq

def Selection.fromPos (s : Selection) : Nat := min s.anchor s.head
def Selection.toPos (s : Selection) : Nat := max s.anchor s.head
def Selection.isEmpty (s : Selection) : Bool := s.anchor == s.head

def Selection.clamp (s : Selection) (len : Nat) : Selection :=
  { anchor := min s.anchor len, head := min s.head len }

def Selection.Wf (s : Selection) (len : Nat) : Prop :=
  s.anchor ≤ len ∧ s.head ≤ len

theorem Selection.clamp_wf (s : Selection) (len : Nat) :
    (s.clamp len).Wf len := by
  exact ⟨Nat.min_le_right _ _, Nat.min_le_right _ _⟩

theorem Selection.range_wf (s : Selection) (len : Nat) (h : s.Wf len) :
    s.fromPos ≤ s.toPos ∧ s.toPos ≤ len := by
  rcases h with ⟨ha, hh⟩
  simp [Selection.fromPos, Selection.toPos]
  omega

/-- Number of lines in a document (1 + number of newline characters). -/
def lineCount (doc : List Char) : Nat :=
  1 + (doc.filter (· == '\n')).length

theorem lineCount_pos (doc : List Char) : 0 < lineCount doc := by
  unfold lineCount
  omega

/-- User event classification for read-only transaction filtering. -/
inductive UserEvent where
  | inputType
  | inputPaste
  | deleteBackward
  | deleteForward
  | selection
  | programmatic
  deriving Repr, DecidableEq

def UserEvent.isUserEdit : UserEvent → Bool
  | .inputType      => true
  | .inputPaste     => true
  | .deleteBackward => true
  | .deleteForward  => true
  | .selection      => false
  | .programmatic   => false

/-- Read-only filter matches `src/editor.ts`: rejects doc-changing user input/delete events,
    allows selection changes and programmatic dispatches. -/
def allowTransaction (readOnly : Bool) (docChanged : Bool) (ev : UserEvent) : Bool :=
  !(readOnly && docChanged && ev.isUserEdit)

theorem readonly_rejects_user_edit (ev : UserEvent) (h : ev.isUserEdit = true) :
    allowTransaction true true ev = false := by
  simp [allowTransaction, h]

theorem readonly_allows_selection :
    allowTransaction true false .selection = true := by
  rfl

theorem readonly_allows_programmatic (docChanged : Bool) :
    allowTransaction true docChanged .programmatic = true := by
  cases docChanged <;> rfl

/-- Composition range `[fromPos, toPos]` with deferred-write overlap check. -/
structure Range where
  fromPos : Nat
  toPos   : Nat
  deriving Repr, DecidableEq

def Range.overlaps (a b : Range) : Bool :=
  a.fromPos ≤ b.toPos && a.toPos ≥ b.fromPos

def Range.mapThrough (r : Range) (e : Edit) : Range :=
  { fromPos := mapPos e .before r.fromPos
  , toPos   := mapPos e .after r.toPos }

theorem Range.mapThrough_wf (doc : List Char) (r : Range) (e : Edit)
    (he : e.Wf doc.length) (hr : r.fromPos ≤ r.toPos ∧ r.toPos ≤ doc.length) :
    (r.mapThrough e).fromPos ≤ (r.mapThrough e).toPos ∧
    (r.mapThrough e).toPos ≤ (applyEdit doc e).length := by
  rcases he with ⟨hft, htl⟩
  rcases hr with ⟨hr1, hr2⟩
  dsimp only [Range.mapThrough]
  constructor
  · have h1 : mapPos e .before r.fromPos ≤ mapPos e .before r.toPos :=
      mapPos_mono e .before hft hr1
    have h2 : mapPos e .before r.toPos ≤ mapPos e .after r.toPos := by
      dsimp only [mapPos]
      repeat (split <;> try omega)
    omega
  · exact mapPos_le_newLen doc e .after r.toPos ⟨hft, htl⟩ hr2

end Emaki.Doc
