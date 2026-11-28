/-
Screen buffer model: the grid, cursor, scroll region, scrollback and the alternate buffer.

This file is the source of truth for `src/term/screen.ts`; every `def` here has a method of the
same name there. Operations are written index-wise (`mapIdx`, `List.range … |>.map`) so that
"the grid keeps its dimensions" is evident from their shape.
-/
namespace Emaki

structure Cell where
  cp : Nat := 0
  fg : Nat := 0
  bg : Nat := 0
  flags : Nat := 0
  deriving DecidableEq, Repr, Inhabited

structure Pen where
  fg : Nat := 0
  bg : Nat := 0
  flags : Nat := 0
  deriving DecidableEq, Repr, Inhabited

structure Row where
  cells : List Cell
  wrapped : Bool := false
  deriving DecidableEq, Repr, Inhabited

/-- Flag bit of the first cell of a double-width character. -/
def flagWide : Nat := 256
/-- Flag bit of the second cell of a double-width character. -/
def flagTrail : Nat := 512

def isLead (c : Cell) : Bool := c.flags / flagWide % 2 == 1
def isTrail (c : Cell) : Bool := c.flags / flagTrail % 2 == 1

def blankCell (bg : Nat) : Cell := { bg := bg }
def blankRow (cols bg : Nat) : Row := { cells := List.replicate cols (blankCell bg) }

/-! ## Cells of one row -/

def cellAt (cs : List Cell) (i : Nat) : Cell := cs[i]?.getD {}

/-- Turn one half of a double-width character into an empty cell, keeping its colours. -/
def unwide (c : Cell) : Cell := { c with cp := 0, flags := c.flags % flagWide }

/-- Make `x` a clean boundary: if a double-width character straddles `x - 1 | x`, blank both halves. -/
def severAt (cs : List Cell) (x : Nat) : List Cell :=
  if isTrail (cellAt cs x) then cs.mapIdx fun i c => if i + 1 = x ∨ i = x then unwide c else c else cs

/-- A lead cell in the last column has lost its trail; blank it. -/
def fixTail (cs : List Cell) : List Cell :=
  cs.mapIdx fun i c => if i + 1 = cs.length ∧ isLead c then unwide c else c

def eraseRange (cs : List Cell) (a b bg : Nat) : List Cell :=
  cs.mapIdx fun i c => if a ≤ i ∧ i < b then blankCell bg else c

/-- Erase `[a, b)`, first splitting any double-width character on either edge. -/
def eraseCells (cs : List Cell) (a b bg : Nat) : List Cell :=
  eraseRange (severAt (severAt cs a) b) a b bg

def setAt (cs : List Cell) (x : Nat) (c : Cell) : List Cell :=
  cs.mapIdx fun i old => if i = x then c else old

def shiftRight (cs : List Cell) (x n bg : Nat) : List Cell :=
  (List.range cs.length).map fun i =>
    if i < x then cellAt cs i else if i < x + n then blankCell bg else cellAt cs (i - n)

def shiftLeft (cs : List Cell) (x n bg : Nat) : List Cell :=
  (List.range cs.length).map fun i =>
    if i < x then cellAt cs i else if i + n < cs.length then cellAt cs (i + n) else blankCell bg

def insertCells (cs : List Cell) (x n bg : Nat) : List Cell :=
  fixTail (shiftRight (severAt cs x) x n bg)

def deleteCells (cs : List Cell) (x n bg : Nat) : List Cell :=
  shiftLeft (severAt (severAt cs x) (x + n)) x n bg

def putNarrow (cs : List Cell) (x : Nat) (c : Cell) : List Cell :=
  setAt (severAt (severAt cs x) (x + 1)) x c

def putWide (cs : List Cell) (x : Nat) (lead trail : Cell) : List Cell :=
  setAt (setAt (severAt (severAt cs x) (x + 2)) x lead) (x + 1) trail

/-! ## Rows of one buffer -/

def rowAt (ls : List Row) (i : Nat) (blank : Row) : Row := ls[i]?.getD blank

/-- Rows `[a, b]` move up by `n`; blank rows enter at the bottom of the range. -/
def shiftUp (ls : List Row) (a b n : Nat) (blank : Row) : List Row :=
  (List.range ls.length).map fun i =>
    if i < a ∨ b < i then rowAt ls i blank else if i + n ≤ b then rowAt ls (i + n) blank else blank

/-- Rows `[a, b]` move down by `n`; blank rows enter at the top of the range. -/
def shiftDown (ls : List Row) (a b n : Nat) (blank : Row) : List Row :=
  (List.range ls.length).map fun i =>
    if i < a ∨ b < i then rowAt ls i blank else if a + n ≤ i then rowAt ls (i - n) blank else blank

def mapRow (ls : List Row) (y : Nat) (f : List Cell → List Cell) : List Row :=
  ls.mapIdx fun i r => if i = y then { r with cells := f r.cells } else r

def setWrapped (ls : List Row) (y : Nat) (w : Bool) : List Row :=
  ls.mapIdx fun i r => if i = y then { r with wrapped := w } else r

def eraseRows (ls : List Row) (a b : Nat) (blank : Row) : List Row :=
  ls.mapIdx fun i r => if a ≤ i ∧ i < b then blank else r

/-- Exactly `rows` rows: the first rows of `ls`, padded with `blank`. -/
def fitRows (ls : List Row) (rows : Nat) (blank : Row) : List Row :=
  (List.range rows).map fun i => rowAt ls i blank

def resizeRow (cols : Nat) (r : Row) : Row :=
  { r with cells := fixTail ((List.range cols).map fun i => cellAt r.cells i) }

/-! ## Screen -/

structure Saved where
  x : Nat := 0
  y : Nat := 0
  pen : Pen := {}
  origin : Bool := false
  wrapPending : Bool := false
  deriving DecidableEq, Repr, Inhabited

structure Screen where
  cols : Nat
  rows : Nat
  /-- Rows of the active buffer. -/
  lines : List Row
  x : Nat := 0
  y : Nat := 0
  /-- The cursor sits in the last column after printing there; the next character wraps first. -/
  wrapPending : Bool := false
  pen : Pen := {}
  top : Nat := 0
  bottom : Nat
  origin : Bool := false
  autowrap : Bool := true
  insert : Bool := false
  /-- Oldest row first. Only the main buffer feeds it. -/
  scrollback : List Row := []
  limit : Nat
  alt : Bool := false
  /-- Rows of the inactive buffer. -/
  other : List Row
  saved : Saved := {}
  otherSaved : Saved := {}
  tabs : List Bool
  deriving DecidableEq, Repr

def defaultTabs (cols : Nat) : List Bool := (List.range cols).map fun i => i % 8 == 0

def Screen.make (cols rows limit : Nat) : Screen :=
  let cols := max cols 1
  let rows := max rows 1
  { cols, rows, limit
    lines := List.replicate rows (blankRow cols 0)
    other := List.replicate rows (blankRow cols 0)
    bottom := rows - 1
    tabs := defaultTabs cols }

namespace Screen

def blank (s : Screen) : Row := blankRow s.cols s.pen.bg

def setLines (s : Screen) (ls : List Row) : Screen := { s with lines := ls }
/-- Place the cursor; the caller has already clamped. -/
def setCursor (s : Screen) (x y : Nat) (wrapPending : Bool) : Screen := { s with x, y, wrapPending }
def editRow (s : Screen) (f : List Cell → List Cell) : Screen := s.setLines (mapRow s.lines s.y f)

/-- Move the cursor, clamped to the screen. -/
def moveTo (s : Screen) (x y : Nat) : Screen := s.setCursor (min x (s.cols - 1)) (min y (s.rows - 1)) false

def pushScrollback (s : Screen) (rows : List Row) : Screen :=
  let sb := s.scrollback ++ rows
  { s with scrollback := sb.drop (sb.length - s.limit) }

/-- Scroll the region up by `n`. Rows leaving the top of the main buffer go to the scrollback. -/
def scrollUp (s : Screen) (n : Nat) : Screen :=
  let n := min n (s.bottom + 1 - s.top)
  let pushed := if s.top = 0 ∧ s.alt = false then s.lines.take n else []
  (s.pushScrollback pushed).setLines (shiftUp s.lines s.top s.bottom n s.blank)

def scrollDown (s : Screen) (n : Nat) : Screen :=
  s.setLines (shiftDown s.lines s.top s.bottom n s.blank)

/-- Line feed: move down, scrolling at the bottom margin. -/
def index (s : Screen) : Screen :=
  if s.y = s.bottom then (s.scrollUp 1).setCursor s.x s.y false
  else if s.y + 1 < s.rows then s.setCursor s.x (s.y + 1) false
  else s.setCursor s.x s.y false

def reverseIndex (s : Screen) : Screen :=
  if s.y = s.top then (s.scrollDown 1).setCursor s.x s.y false
  else if 0 < s.y then s.setCursor s.x (s.y - 1) false
  else s.setCursor s.x s.y false

def carriageReturn (s : Screen) : Screen := s.setCursor 0 s.y false

def backspace (s : Screen) : Screen := s.setCursor (s.x - 1) s.y false

/-- Autowrap: mark the row as continued and start the next one. -/
def wrap (s : Screen) : Screen :=
  ((s.setLines (setWrapped s.lines s.y true)).setCursor 0 s.y false).index

def cursorUp (s : Screen) (n : Nat) : Screen :=
  let limit := if s.top ≤ s.y then s.top else 0
  s.setCursor s.x (max limit (s.y - n)) false

def cursorDown (s : Screen) (n : Nat) : Screen :=
  let limit := if s.y ≤ s.bottom then s.bottom else s.rows - 1
  s.setCursor s.x (min limit (s.y + n)) false

def cursorForward (s : Screen) (n : Nat) : Screen := s.moveTo (s.x + n) s.y
def cursorBackward (s : Screen) (n : Nat) : Screen := s.setCursor (s.x - n) s.y false

/-- CUP with zero-based coordinates; in origin mode rows are relative to the region. -/
def cursorPosition (s : Screen) (row col : Nat) : Screen :=
  if s.origin then s.moveTo col (min (s.top + row) s.bottom) else s.moveTo col row

def cursorColumn (s : Screen) (col : Nat) : Screen := s.moveTo col s.y
def cursorRow (s : Screen) (row : Nat) : Screen := s.cursorPosition row s.x

def home (s : Screen) : Screen := s.cursorPosition 0 0

/-- Print one character of width 1 or 2 with the current pen. -/
def print (s : Screen) (cp width : Nat) : Screen :=
  if width = 2 ∧ s.cols < 2 then s else
  let s := if s.wrapPending then s.wrap else s
  let s :=
    if width = 2 ∧ s.x + 1 = s.cols then
      if s.autowrap then (s.editRow fun cs => eraseCells cs s.x s.cols s.pen.bg).wrap
      else s.setCursor (s.cols - 2) s.y false
    else s
  let s := if s.insert then s.editRow fun cs => insertCells cs s.x (if width = 2 then 2 else 1) s.pen.bg else s
  let flags := s.pen.flags % flagWide
  let s :=
    if width = 2 then
      s.editRow fun cs => putWide cs s.x
        { cp, fg := s.pen.fg, bg := s.pen.bg, flags := flags + flagWide }
        { cp := 0, fg := s.pen.fg, bg := s.pen.bg, flags := flags + flagTrail }
    else s.editRow fun cs => putNarrow cs s.x { cp, fg := s.pen.fg, bg := s.pen.bg, flags }
  let next := s.x + (if width = 2 then 2 else 1)
  if s.cols ≤ next then s.setCursor (s.cols - 1) s.y s.autowrap else s.setCursor next s.y false

def eraseInLine (s : Screen) (mode : Nat) : Screen :=
  let s := s.setCursor s.x s.y false
  if mode = 0 then s.editRow fun cs => eraseCells cs s.x s.cols s.pen.bg
  else if mode = 1 then s.editRow fun cs => eraseCells cs 0 (s.x + 1) s.pen.bg
  else if mode = 2 then s.editRow fun cs => eraseCells cs 0 s.cols s.pen.bg
  else s

def eraseInDisplay (s : Screen) (mode : Nat) : Screen :=
  if mode = 0 then
    let s := s.eraseInLine 0
    s.setLines (eraseRows s.lines (s.y + 1) s.rows s.blank)
  else if mode = 1 then
    let s := s.eraseInLine 1
    s.setLines (eraseRows s.lines 0 s.y s.blank)
  else if mode = 2 then (s.setLines (eraseRows s.lines 0 s.rows s.blank)).setCursor s.x s.y false
  else if mode = 3 then { s with scrollback := [] }
  else s

def eraseChars (s : Screen) (n : Nat) : Screen :=
  (s.setCursor s.x s.y false).editRow fun cs => eraseCells cs s.x (s.x + max n 1) s.pen.bg

def insertChars (s : Screen) (n : Nat) : Screen :=
  (s.setCursor s.x s.y false).editRow fun cs => insertCells cs s.x (max n 1) s.pen.bg

def deleteChars (s : Screen) (n : Nat) : Screen :=
  (s.setCursor s.x s.y false).editRow fun cs => deleteCells cs s.x (max n 1) s.pen.bg

def insertLines (s : Screen) (n : Nat) : Screen :=
  if s.top ≤ s.y ∧ s.y ≤ s.bottom then
    (s.setLines (shiftDown s.lines s.y s.bottom (max n 1) s.blank)).setCursor 0 s.y false
  else s

def deleteLines (s : Screen) (n : Nat) : Screen :=
  if s.top ≤ s.y ∧ s.y ≤ s.bottom then
    (s.setLines (shiftUp s.lines s.y s.bottom (max n 1) s.blank)).setCursor 0 s.y false
  else s

/-- DECSTBM with zero-based, inclusive margins. An invalid pair is ignored. -/
def setRegion (s : Screen) (top bottom : Nat) : Screen :=
  if top < bottom ∧ bottom < s.rows then ({ s with top, bottom } : Screen).home else s

def setPen (s : Screen) (pen : Pen) : Screen := { s with pen }
def setOrigin (s : Screen) (on : Bool) : Screen := ({ s with origin := on } : Screen).home
def setAutowrap (s : Screen) (on : Bool) : Screen := { s with autowrap := on, wrapPending := false }
def setInsert (s : Screen) (on : Bool) : Screen := { s with insert := on }

def saveCursor (s : Screen) : Screen :=
  { s with saved := { x := s.x, y := s.y, pen := s.pen, origin := s.origin, wrapPending := s.wrapPending } }

def restoreCursor (s : Screen) : Screen :=
  ({ s with pen := s.saved.pen, origin := s.saved.origin } : Screen).setCursor
    (min s.saved.x (s.cols - 1)) (min s.saved.y (s.rows - 1)) (s.saved.wrapPending && s.saved.x + 1 == s.cols)

/-- Switch to the alternate buffer, which starts empty. -/
def enterAlt (s : Screen) (save : Bool) : Screen :=
  if s.alt then s else
  let s := if save then s.saveCursor else s
  { s with alt := true, lines := List.replicate s.rows (blankRow s.cols 0), other := s.lines
           saved := s.otherSaved, otherSaved := s.saved, top := 0, bottom := s.rows - 1 }

def exitAlt (s : Screen) (restore : Bool) : Screen :=
  if s.alt then
    let s : Screen := { s with alt := false, lines := s.other, other := s.lines
                               saved := s.otherSaved, otherSaved := s.saved, top := 0, bottom := s.rows - 1 }
    if restore then s.restoreCursor else s
  else s

def tabStop (s : Screen) (i : Nat) : Bool := s.tabs[i]?.getD false

def tab (s : Screen) : Screen :=
  let next := ((List.range s.cols).find? fun i => s.x < i && s.tabStop i).getD (s.cols - 1)
  s.setCursor (min next (s.cols - 1)) s.y false

def setTab (s : Screen) : Screen := { s with tabs := s.tabs.mapIdx fun i t => if i = s.x then true else t }
def clearTab (s : Screen) (all : Bool) : Screen :=
  { s with tabs := s.tabs.mapIdx fun i t => if all ∨ i = s.x then false else t }

/-- Resize both buffers. Shrinking drops rows below the cursor first, then moves rows off the top
    into the scrollback; growing adds blank rows at the bottom. Rows are cut or padded, not reflowed. -/
def resize (s : Screen) (cols rows : Nat) : Screen :=
  let cols := max cols 1
  let rows := max rows 1
  let excess := s.rows - rows
  let dropTop := excess - min excess (s.rows - 1 - s.y)
  let blank := blankRow cols 0
  let s := if s.alt then s else s.pushScrollback (s.lines.take dropTop)
  { s with
    cols, rows
    lines := fitRows ((s.lines.drop dropTop).map (resizeRow cols)) rows blank
    other := fitRows (s.other.map (resizeRow cols)) rows blank
    x := min s.x (cols - 1), y := min (s.y - dropTop) (rows - 1), wrapPending := false
    top := 0, bottom := rows - 1
    tabs := defaultTabs cols }

def reset (s : Screen) : Screen := Screen.make s.cols s.rows s.limit

/-- DECSTR: reset modes, margins, pen and the saved cursor; the grid and cursor stay. -/
def softReset (s : Screen) : Screen :=
  { s with pen := {}, origin := false, autowrap := true, insert := false, wrapPending := false
           top := 0, bottom := s.rows - 1, saved := {} }

end Screen

/-! ## Invariant -/

def RowsOk (cols : Nat) (ls : List Row) : Prop := ∀ r ∈ ls, r.cells.length = cols

/-- Well-formedness: the grid has `rows × cols` cells, the cursor and the scroll region are
    inside it, and the scrollback respects its limit. -/
structure WF (s : Screen) : Prop where
  cols_pos : 0 < s.cols
  rows_pos : 0 < s.rows
  lines_len : s.lines.length = s.rows
  lines_ok : RowsOk s.cols s.lines
  other_len : s.other.length = s.rows
  other_ok : RowsOk s.cols s.other
  x_lt : s.x < s.cols
  y_lt : s.y < s.rows
  top_le : s.top ≤ s.bottom
  bottom_lt : s.bottom < s.rows
  scrollback_le : s.scrollback.length ≤ s.limit
  tabs_len : s.tabs.length = s.cols

end Emaki
