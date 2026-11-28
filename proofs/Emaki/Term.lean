import Emaki.Parser
import Emaki.ScreenProofs
import Emaki.Width
import Emaki.Sgr

/-
The terminal: parser events applied to the screen. Mirrored by `Terminal` in `src/term/terminal.ts`.
-/
namespace Emaki

/-- DEC special graphics: the characters selected by `ESC ( 0` for 0x5F–0x7E. -/
def graphics : List Nat := [
  0x0020, 0x25C6, 0x2592, 0x2409, 0x240C, 0x240D, 0x240A, 0x00B0, 0x00B1, 0x2424, 0x240B,
  0x2518, 0x2510, 0x250C, 0x2514, 0x253C, 0x23BA, 0x23BB, 0x2500, 0x23BC, 0x23BD, 0x251C,
  0x2524, 0x2534, 0x252C, 0x2502, 0x2264, 0x2265, 0x03C0, 0x2260, 0x00A3, 0x00B7]

structure Term where
  screen : Screen
  /-- G0 is DEC special graphics. -/
  g0 : Bool := false
  g1 : Bool := false
  /-- G1 is invoked (SO) instead of G0 (SI). -/
  shiftOut : Bool := false
  /-- The last printed character (after charset translation), for REP; 0 when there is none. -/
  last : Nat := 0
  deriving DecidableEq, Repr

def Term.make (cols rows limit : Nat) : Term := { screen := Screen.make cols rows limit }

namespace Term

def translate (t : Term) (c : Nat) : Nat :=
  if (if t.shiftOut then t.g1 else t.g0) ∧ 0x5F ≤ c ∧ c ≤ 0x7E then graphics[c - 0x5F]?.getD c else c

def print (t : Term) (c : Nat) : Term :=
  let c := t.translate c
  let w := Width.width c
  if w = 0 then t else { t with screen := t.screen.print c w, last := c }

/-- REP: print the last character `n` more times. -/
def repeatLast (t : Term) (n : Nat) : Term :=
  if t.last = 0 then t
  else { t with screen := (List.range n).foldl (fun s _ => s.print t.last (Width.width t.last)) t.screen }

def execute (t : Term) (c : Nat) : Term :=
  if c = 0x08 then { t with screen := t.screen.backspace }
  else if c = 0x09 then { t with screen := t.screen.tab }
  else if c = 0x0A ∨ c = 0x0B ∨ c = 0x0C then { t with screen := t.screen.index }
  else if c = 0x0D then { t with screen := t.screen.carriageReturn }
  else if c = 0x0E then { t with shiftOut := true }
  else if c = 0x0F then { t with shiftOut := false }
  else t

/-- Parameter `i`, or `d` when it is omitted or zero. -/
def param (ps : List Nat) (i d : Nat) : Nat :=
  let v := ps[i]?.getD 0
  if v = 0 then d else v

def ansiMode (s : Screen) (on : Bool) (mode : Nat) : Screen :=
  if mode = 4 then s.setInsert on else s

def decMode (s : Screen) (on : Bool) (mode : Nat) : Screen :=
  if mode = 6 then s.setOrigin on
  else if mode = 7 then s.setAutowrap on
  else if mode = 47 ∨ mode = 1047 then (if on then s.enterAlt false else s.exitAlt false)
  else if mode = 1049 then (if on then s.enterAlt true else s.exitAlt true)
  else s

def csiPlain (s : Screen) (final : Nat) (params : List (Nat × Bool)) : Screen :=
  let ps := params.map (·.1)
  let n := param ps 0 1
  let mode := ps[0]?.getD 0
  if final = 0x40 then s.insertChars n
  else if final = 0x41 then s.cursorUp n
  else if final = 0x42 ∨ final = 0x65 then s.cursorDown n
  else if final = 0x43 ∨ final = 0x61 then s.cursorForward n
  else if final = 0x44 then s.cursorBackward n
  else if final = 0x45 then (s.cursorDown n).carriageReturn
  else if final = 0x46 then (s.cursorUp n).carriageReturn
  else if final = 0x47 ∨ final = 0x60 then s.cursorColumn (n - 1)
  else if final = 0x48 ∨ final = 0x66 then s.cursorPosition (n - 1) (param ps 1 1 - 1)
  else if final = 0x4A then s.eraseInDisplay mode
  else if final = 0x4B then s.eraseInLine mode
  else if final = 0x4C then s.insertLines n
  else if final = 0x4D then s.deleteLines n
  else if final = 0x50 then s.deleteChars n
  else if final = 0x53 then s.scrollUp n
  else if final = 0x54 then s.scrollDown n
  else if final = 0x58 then s.eraseChars n
  else if final = 0x64 then s.cursorRow (n - 1)
  else if final = 0x67 then (if mode = 0 then s.clearTab false else if mode = 3 then s.clearTab true else s)
  else if final = 0x68 then ps.foldl (ansiMode · true) s
  else if final = 0x6C then ps.foldl (ansiMode · false) s
  else if final = 0x6D then s.setPen (Sgr.apply s.pen params)
  else if final = 0x72 then s.setRegion (n - 1) (param ps 1 s.rows - 1)
  else if final = 0x73 then s.saveCursor
  else if final = 0x75 then s.restoreCursor
  else s

def csiPrivate (s : Screen) (final : Nat) (params : List (Nat × Bool)) : Screen :=
  let ps := params.map (·.1)
  if final = 0x68 then ps.foldl (decMode · true) s
  else if final = 0x6C then ps.foldl (decMode · false) s
  else s

def csi (t : Term) (final : Nat) (collect : List Nat) (params : List (Nat × Bool)) : Term :=
  if collect = [] then
    if final = 0x62 then t.repeatLast (param (params.map (·.1)) 0 1)
    else { t with screen := csiPlain t.screen final params }
  else if collect = [0x3F] then { t with screen := csiPrivate t.screen final params }
  else if collect = [0x21] then (if final = 0x70 then { t with screen := t.screen.softReset } else t)
  else t

def esc (t : Term) (final : Nat) (collect : List Nat) : Term :=
  if collect = [] then
    if final = 0x37 then { t with screen := t.screen.saveCursor }
    else if final = 0x38 then { t with screen := t.screen.restoreCursor }
    else if final = 0x44 then { t with screen := t.screen.index }
    else if final = 0x45 then { t with screen := t.screen.index.carriageReturn }
    else if final = 0x48 then { t with screen := t.screen.setTab }
    else if final = 0x4D then { t with screen := t.screen.reverseIndex }
    else if final = 0x63 then { screen := t.screen.reset }
    else t
  else if collect = [0x28] then { t with g0 := final == 0x30 }
  else if collect = [0x29] then { t with g1 := final == 0x30 }
  else t

def apply (t : Term) : Parser.Event → Term
  | .print c => t.print c
  | .execute c => t.execute c
  | .csi final collect params => t.csi final collect params
  | .esc final collect => t.esc final collect
  | .osc _ => t

def resize (t : Term) (cols rows : Nat) : Term := { t with screen := t.screen.resize cols rows }

end Term

/-- A terminal with its parser: the state between two chunks of input. -/
structure Session where
  parser : Parser.Parser := {}
  term : Term

def Session.make (cols rows limit : Nat) : Session := { term := Term.make cols rows limit }

/-- Feed code points: parse, then apply every event in order. -/
def Session.write (s : Session) (input : List Nat) : Session :=
  let r := Parser.feed s.parser input
  { parser := r.1, term := r.2.foldl Term.apply s.term }

def Session.resize (s : Session) (cols rows : Nat) : Session := { s with term := s.term.resize cols rows }

/-! ## Well-formedness is preserved by everything a byte stream can do -/

theorem foldl_wf {α : Type} (f : Screen → α → Screen) (hf : ∀ s a, WF s → WF (f s a)) (l : List α) (s : Screen)
    (h : WF s) : WF (l.foldl f s) := by
  induction l generalizing s with
  | nil => exact h
  | cons a l ih => exact ih _ (hf s a h)

theorem wf_ite {c : Prop} [Decidable c] {a b : Screen} (ha : WF a) (hb : WF b) : WF (if c then a else b) := by
  split <;> assumption

theorem wf_ite_term {c : Prop} [Decidable c] {a b : Term} (ha : WF a.screen) (hb : WF b.screen) :
    WF (if c then a else b).screen := by
  split <;> assumption

theorem Term.ansiMode_wf {s : Screen} (h : WF s) (on : Bool) (mode : Nat) : WF (ansiMode s on mode) := by
  unfold ansiMode; split
  · exact h.setInsert on
  · exact h

theorem Term.decMode_wf {s : Screen} (h : WF s) (on : Bool) (mode : Nat) : WF (decMode s on mode) := by
  unfold decMode
  repeat' first
    | exact h
    | exact h.setOrigin _
    | exact h.setAutowrap _
    | exact h.enterAlt _
    | exact h.exitAlt _
    | apply wf_ite
    | apply wf_ite_term

theorem Term.csiPlain_wf {s : Screen} (h : WF s) (final : Nat) (params : List (Nat × Bool)) :
    WF (csiPlain s final params) := by
  unfold csiPlain
  simp only
  repeat' first
    | exact h
    | exact h.insertChars _
    | exact h.cursorUp _
    | exact h.cursorDown _
    | exact h.cursorForward _
    | exact h.cursorBackward _
    | exact (h.cursorDown _).carriageReturn
    | exact (h.cursorUp _).carriageReturn
    | exact h.cursorColumn _
    | exact h.cursorPosition _ _
    | exact h.eraseInDisplay _
    | exact h.eraseInLine _
    | exact h.insertLines _
    | exact h.deleteLines _
    | exact h.deleteChars _
    | exact h.scrollUp _
    | exact h.scrollDown _
    | exact h.eraseChars _
    | exact h.cursorRow _
    | exact h.clearTab _
    | exact foldl_wf _ (fun s a hs => ansiMode_wf hs _ a) _ _ h
    | exact h.setPen _
    | exact h.setRegion _ _
    | exact h.saveCursor
    | exact h.restoreCursor
    | apply wf_ite
    | apply wf_ite_term

theorem Term.csiPrivate_wf {s : Screen} (h : WF s) (final : Nat) (params : List (Nat × Bool)) :
    WF (csiPrivate s final params) := by
  unfold csiPrivate
  simp only
  repeat' first
    | exact h
    | exact foldl_wf _ (fun s a hs => decMode_wf hs _ a) _ _ h
    | apply wf_ite
    | apply wf_ite_term

theorem Term.apply_wf (t : Term) (e : Parser.Event) (h : WF t.screen) : WF (t.apply e).screen := by
  cases e with
  | print c =>
    simp only [apply, print]
    split
    · exact h
    · exact h.print _ _
  | execute c =>
    simp only [apply, execute]
    repeat' first
      | exact h
      | exact h.backspace
      | exact h.tab
      | exact h.index
      | exact h.carriageReturn
      | apply wf_ite_term
  | csi final collect params =>
    simp only [apply, csi, repeatLast]
    repeat' first
      | exact h
      | exact h.softReset
      | exact foldl_wf _ (fun s _ hs => hs.print _ _) _ _ h
      | exact csiPlain_wf h _ _
      | exact csiPrivate_wf h _ _
      | apply wf_ite_term
  | esc final collect =>
    simp only [apply, esc]
    repeat' first
      | exact h
      | exact h.saveCursor
      | exact h.restoreCursor
      | exact h.index
      | exact h.index.carriageReturn
      | exact h.setTab
      | exact h.reverseIndex
      | exact h.reset
      | apply wf_ite_term
  | osc _ => exact h

theorem Term.foldl_apply_wf (events : List Parser.Event) (t : Term) (h : WF t.screen) :
    WF (events.foldl Term.apply t).screen := by
  induction events generalizing t with
  | nil => exact h
  | cons e es ih => exact ih _ (t.apply_wf e h)

/-- Any input keeps the screen well formed. -/
theorem Session.write_wf (s : Session) (input : List Nat) (h : WF s.term.screen) :
    WF (s.write input).term.screen :=
  Term.foldl_apply_wf _ _ h

theorem Session.resize_wf (s : Session) (cols rows : Nat) (h : WF s.term.screen) :
    WF (s.resize cols rows).term.screen :=
  h.resize cols rows

theorem Session.make_wf (cols rows limit : Nat) : WF (Session.make cols rows limit).term.screen :=
  WF.make cols rows limit

/-- Splitting the input into chunks does not change the result. -/
theorem Session.write_append (s : Session) (a b : List Nat) :
    s.write (a ++ b) = (s.write a).write b := by
  simp [Session.write, Parser.feed_append, List.foldl_append]

end Emaki
