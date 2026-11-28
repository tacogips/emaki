import Emaki.Term

/-
Snapshot: the terminal state as a list of numbers, for reattaching to a session.

`decode (encode t) = some t` is proved below, and `check` decides the well-formedness invariant,
so a snapshot that passes `check` can be loaded without breaking any property of the screen.
`src/term/snapshot.ts` mirrors `encode`, `decode` and `check`; numbers travel as LEB128 varints.
-/
namespace Emaki.Snapshot

/-- A decoder consumes a prefix of the input. -/
abbrev Dec (α : Type) := List Nat → Option (α × List Nat)

def encBool (b : Bool) : Nat := if b then 1 else 0

def decNat : Dec Nat
  | n :: rest => some (n, rest)
  | [] => none

def decBool : Dec Bool
  | n :: rest => some (n != 0, rest)
  | [] => none

/-- `count` items, each read by `d`. -/
def decList {α : Type} (d : Dec α) : Nat → Dec (List α)
  | 0, input => some ([], input)
  | n + 1, input =>
    match d input with
    | none => none
    | some (a, rest) =>
      match decList d n rest with
      | none => none
      | some (as, rest) => some (a :: as, rest)

def encList {α : Type} (e : α → List Nat) (xs : List α) : List Nat := xs.length :: xs.flatMap e

def decCounted {α : Type} (d : Dec α) : Dec (List α)
  | n :: rest => decList d n rest
  | [] => none

/-! ### Cells are run-length encoded -/

def compress : List Cell → List (Nat × Cell)
  | [] => []
  | c :: cs =>
    match compress cs with
    | (n, d) :: rest => if c = d then (n + 1, d) :: rest else (1, c) :: (n, d) :: rest
    | [] => [(1, c)]

def expand (runs : List (Nat × Cell)) : List Cell := runs.flatMap fun r => List.replicate r.1 r.2

def encRun (r : Nat × Cell) : List Nat := [r.1, r.2.cp, r.2.fg, r.2.bg, r.2.flags]

def decRun : Dec (Nat × Cell)
  | n :: cp :: fg :: bg :: flags :: rest => some ((n, { cp, fg, bg, flags }), rest)
  | _ => none

def encRow (r : Row) : List Nat := encBool r.wrapped :: encList encRun (compress r.cells)

def decRow : Dec Row
  | w :: rest =>
    match decCounted decRun rest with
    | none => none
    | some (runs, rest) => some ({ cells := expand runs, wrapped := w != 0 }, rest)
  | [] => none

def encSaved (s : Saved) : List Nat :=
  [s.x, s.y, s.pen.fg, s.pen.bg, s.pen.flags, encBool s.origin, encBool s.wrapPending]

def decSaved : Dec Saved
  | x :: y :: fg :: bg :: flags :: origin :: wrapPending :: rest =>
    some ({ x, y, pen := { fg, bg, flags }, origin := origin != 0, wrapPending := wrapPending != 0 }, rest)
  | _ => none

def version : Nat := 1

def encode (t : Term) : List Nat :=
  let s := t.screen
  [version, s.cols, s.rows, s.x, s.y, encBool s.wrapPending, s.pen.fg, s.pen.bg, s.pen.flags,
   s.top, s.bottom, encBool s.origin, encBool s.autowrap, encBool s.insert, s.limit, encBool s.alt,
   encBool t.g0, encBool t.g1, encBool t.shiftOut, t.last]
  ++ encSaved s.saved ++ encSaved s.otherSaved
  ++ encList (fun b => [encBool b]) s.tabs
  ++ encList encRow s.lines ++ encList encRow s.other ++ encList encRow s.scrollback

def decode : Dec Term
  | v :: cols :: rows :: x :: y :: wrapPending :: fg :: bg :: flags :: top :: bottom :: origin :: autowrap ::
    insert :: limit :: alt :: g0 :: g1 :: shiftOut :: last :: rest =>
    if v ≠ version then none else
    match decSaved rest with
    | none => none
    | some (saved, rest) =>
    match decSaved rest with
    | none => none
    | some (otherSaved, rest) =>
    match decCounted decBool rest with
    | none => none
    | some (tabs, rest) =>
    match decCounted decRow rest with
    | none => none
    | some (lines, rest) =>
    match decCounted decRow rest with
    | none => none
    | some (other, rest) =>
    match decCounted decRow rest with
    | none => none
    | some (scrollback, rest) =>
      some ({ screen := { cols, rows, lines, x, y, wrapPending := wrapPending != 0, pen := { fg, bg, flags },
                          top, bottom, origin := origin != 0, autowrap := autowrap != 0, insert := insert != 0,
                          scrollback, limit, alt := alt != 0, other, saved, otherSaved, tabs },
              g0 := g0 != 0, g1 := g1 != 0, shiftOut := shiftOut != 0, last }, rest)
  | _ => none

/-- Decidable form of `WF`, used to validate a decoded snapshot before it is loaded. -/
def check (t : Term) : Bool :=
  let s := t.screen
  decide (0 < s.cols) && decide (0 < s.rows) &&
  s.lines.length == s.rows && s.lines.all (fun r => r.cells.length == s.cols) &&
  s.other.length == s.rows && s.other.all (fun r => r.cells.length == s.cols) &&
  decide (s.x < s.cols) && decide (s.y < s.rows) && decide (s.top ≤ s.bottom) && decide (s.bottom < s.rows) &&
  decide (s.scrollback.length ≤ s.limit) && s.tabs.length == s.cols

/-! ## Round trip -/

@[simp] theorem encBool_ne_zero (b : Bool) : (encBool b != 0) = b := by cases b <;> rfl

theorem decList_encode {α : Type} (d : Dec α) (e : α → List Nat)
    (h : ∀ a rest, d (e a ++ rest) = some (a, rest)) (xs : List α) (rest : List Nat) :
    decList d xs.length (xs.flatMap e ++ rest) = some (xs, rest) := by
  induction xs with
  | nil => simp [decList]
  | cons a as ih => simp [decList, List.flatMap_cons, List.append_assoc, h, ih]

theorem decCounted_encList {α : Type} (d : Dec α) (e : α → List Nat)
    (h : ∀ a rest, d (e a ++ rest) = some (a, rest)) (xs : List α) (rest : List Nat) :
    decCounted d (encList e xs ++ rest) = some (xs, rest) := by
  simp [decCounted, encList, decList_encode d e h]

theorem expand_compress (cs : List Cell) : expand (compress cs) = cs := by
  induction cs with
  | nil => rfl
  | cons c cs ih =>
    unfold compress
    split
    · rename_i n d rest heq
      rw [heq] at ih
      split
      · rename_i hcd
        subst hcd
        rw [← ih]
        simp [expand, List.flatMap_cons, List.replicate_succ]
      · rw [← ih]
        simp [expand, List.flatMap_cons]
    · rename_i heq
      rw [heq] at ih
      simp [expand] at ih ⊢
      exact ih

theorem decRun_encRun (r : Nat × Cell) (rest : List Nat) : decRun (encRun r ++ rest) = some (r, rest) := by
  simp [decRun, encRun]

theorem decRow_encRow (r : Row) (rest : List Nat) : decRow (encRow r ++ rest) = some (r, rest) := by
  simp [decRow, encRow, decCounted_encList decRun encRun decRun_encRun, expand_compress]

theorem decSaved_encSaved (s : Saved) (rest : List Nat) : decSaved (encSaved s ++ rest) = some (s, rest) := by
  simp [decSaved, encSaved]

theorem decBool_encBool (b : Bool) (rest : List Nat) : decBool ([encBool b] ++ rest) = some (b, rest) := by
  simp [decBool]

/-- Decoding an encoded terminal gives the terminal back, and leaves what follows it. -/
theorem decode_encode (t : Term) (rest : List Nat) : decode (encode t ++ rest) = some (t, rest) := by
  simp only [encode, List.cons_append, List.nil_append, List.append_assoc, decode]
  simp [version, decSaved_encSaved, decCounted_encList decBool (fun b => [encBool b]) decBool_encBool,
    decCounted_encList decRow encRow decRow_encRow]

/-- `check` is exactly the invariant. -/
theorem check_iff (t : Term) : check t = true ↔ WF t.screen := by
  constructor
  · intro h
    simp only [check, Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq, List.all_eq_true] at h
    obtain ⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨h1, h2⟩, h3⟩, h4⟩, h5⟩, h6⟩, h7⟩, h8⟩, h9⟩, h10⟩, h11⟩, h12⟩ := h
    exact ⟨h1, h2, h3, h4, h5, h6, h7, h8, h9, h10, h11, h12⟩
  · intro h
    simp only [check, Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq, List.all_eq_true]
    exact ⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨⟨h.cols_pos, h.rows_pos⟩, h.lines_len⟩, h.lines_ok⟩, h.other_len⟩, h.other_ok⟩,
      h.x_lt⟩, h.y_lt⟩, h.top_le⟩, h.bottom_lt⟩, h.scrollback_le⟩, h.tabs_len⟩

/-- Load a snapshot only when it decodes completely and is well formed. -/
def load (input : List Nat) : Option Term :=
  match decode input with
  | some (t, []) => if check t then some t else none
  | _ => none

/-- A snapshot of a well-formed terminal always loads, and loads to the same terminal. -/
theorem load_encode (t : Term) (h : WF t.screen) : load (encode t) = some t := by
  have := decode_encode t []
  rw [List.append_nil] at this
  simp [load, this, (check_iff t).mpr h]

/-- Whatever `load` accepts is well formed, even if the bytes came from somewhere else. -/
theorem load_wf (input : List Nat) (t : Term) (h : load input = some t) : WF t.screen := by
  unfold load at h
  split at h
  · split at h
    · rename_i hc
      simp at h; subst h
      exact (check_iff _).mp hc
    · simp at h
  · simp at h

/-! ## Reattaching

A session takes a checkpoint only between sequences (parser in the ground state). Loading that
checkpoint into a fresh session and feeding it the output that came after the checkpoint gives
exactly the state the original session reaches: nothing is lost by closing the window. -/

/-- The parser stays clean from the start of a session, whatever it is fed. -/
theorem session_clean (cols rows limit : Nat) (inputs : List (List Nat)) :
    Parser.Clean (inputs.foldl Session.write (Session.make cols rows limit)).parser := by
  suffices h : ∀ s : Session, Parser.Clean s.parser → Parser.Clean (inputs.foldl Session.write s).parser from
    h _ Parser.Clean.init
  induction inputs with
  | nil => intro s h; exact h
  | cons i is ih => intro s h; exact ih _ (Parser.feed_clean _ _ h)

theorem resume (s : Session) (hwf : WF s.term.screen) (hclean : Parser.Clean s.parser)
    (hidle : s.parser.state = .ground) (after : List Nat) :
    ∃ t, load (encode s.term) = some t ∧ ({ term := t } : Session).write after = s.write after := by
  refine ⟨s.term, load_encode s.term hwf, ?_⟩
  have hp : s.parser = {} := hclean.ground hidle
  obtain ⟨parser, term⟩ := s
  simp only at hp
  subst hp
  rfl

end Emaki.Snapshot
