import Emaki.Screen

/-
Every screen operation preserves well-formedness (`WF`): whatever byte stream arrives, the grid
keeps its dimensions, the cursor and scroll region stay inside it, and the scrollback stays bounded.
-/
namespace Emaki

/-! ## Row cells keep their length -/

@[simp] theorem severAt_length (cs : List Cell) (x : Nat) : (severAt cs x).length = cs.length := by
  unfold severAt; split <;> simp

@[simp] theorem fixTail_length (cs : List Cell) : (fixTail cs).length = cs.length := by simp [fixTail]

@[simp] theorem eraseRange_length (cs : List Cell) (a b bg : Nat) : (eraseRange cs a b bg).length = cs.length := by
  simp [eraseRange]

@[simp] theorem eraseCells_length (cs : List Cell) (a b bg : Nat) : (eraseCells cs a b bg).length = cs.length := by
  simp [eraseCells]

@[simp] theorem setAt_length (cs : List Cell) (x : Nat) (c : Cell) : (setAt cs x c).length = cs.length := by
  simp [setAt]

@[simp] theorem shiftRight_length (cs : List Cell) (x n bg : Nat) : (shiftRight cs x n bg).length = cs.length := by
  simp [shiftRight]

@[simp] theorem shiftLeft_length (cs : List Cell) (x n bg : Nat) : (shiftLeft cs x n bg).length = cs.length := by
  simp [shiftLeft]

@[simp] theorem insertCells_length (cs : List Cell) (x n bg : Nat) : (insertCells cs x n bg).length = cs.length := by
  simp [insertCells]

@[simp] theorem deleteCells_length (cs : List Cell) (x n bg : Nat) : (deleteCells cs x n bg).length = cs.length := by
  simp [deleteCells]

@[simp] theorem putNarrow_length (cs : List Cell) (x : Nat) (c : Cell) : (putNarrow cs x c).length = cs.length := by
  simp [putNarrow]

@[simp] theorem putWide_length (cs : List Cell) (x : Nat) (a b : Cell) : (putWide cs x a b).length = cs.length := by
  simp [putWide]

/-! ## Row lists keep their shape -/

theorem blankRow_ok (cols bg : Nat) : (blankRow cols bg).cells.length = cols := by simp [blankRow]

theorem RowsOk.rowAt {cols : Nat} {ls : List Row} (h : RowsOk cols ls) {blank : Row}
    (hb : blank.cells.length = cols) (i : Nat) : (rowAt ls i blank).cells.length = cols := by
  unfold Emaki.rowAt
  cases hi : ls[i]? with
  | none => simpa using hb
  | some r => simpa using h r (List.mem_of_getElem? hi)

theorem RowsOk.replicate (cols n : Nat) {r : Row} (h : r.cells.length = cols) : RowsOk cols (List.replicate n r) := by
  intro q hq
  rw [List.mem_replicate] at hq
  rw [hq.2]; exact h

@[simp] theorem shiftUp_length (ls : List Row) (a b n : Nat) (blank : Row) : (shiftUp ls a b n blank).length = ls.length := by
  simp [shiftUp]

@[simp] theorem shiftDown_length (ls : List Row) (a b n : Nat) (blank : Row) : (shiftDown ls a b n blank).length = ls.length := by
  simp [shiftDown]

@[simp] theorem mapRow_length (ls : List Row) (y : Nat) (f : List Cell → List Cell) : (mapRow ls y f).length = ls.length := by
  simp [mapRow]

@[simp] theorem setWrapped_length (ls : List Row) (y : Nat) (w : Bool) : (setWrapped ls y w).length = ls.length := by
  simp [setWrapped]

@[simp] theorem eraseRows_length (ls : List Row) (a b : Nat) (blank : Row) : (eraseRows ls a b blank).length = ls.length := by
  simp [eraseRows]

@[simp] theorem fitRows_length (ls : List Row) (rows : Nat) (blank : Row) : (fitRows ls rows blank).length = rows := by
  simp [fitRows]

theorem RowsOk.shiftUp {cols : Nat} {ls : List Row} (h : RowsOk cols ls) (a b n : Nat) {blank : Row}
    (hb : blank.cells.length = cols) : RowsOk cols (shiftUp ls a b n blank) := by
  intro r hr
  simp only [Emaki.shiftUp, List.mem_map, List.mem_range] at hr
  obtain ⟨i, _, rfl⟩ := hr
  split
  · exact h.rowAt hb _
  · split
    · exact h.rowAt hb _
    · exact hb

theorem RowsOk.shiftDown {cols : Nat} {ls : List Row} (h : RowsOk cols ls) (a b n : Nat) {blank : Row}
    (hb : blank.cells.length = cols) : RowsOk cols (shiftDown ls a b n blank) := by
  intro r hr
  simp only [Emaki.shiftDown, List.mem_map, List.mem_range] at hr
  obtain ⟨i, _, rfl⟩ := hr
  split
  · exact h.rowAt hb _
  · split
    · exact h.rowAt hb _
    · exact hb

theorem RowsOk.mapRow {cols : Nat} {ls : List Row} (h : RowsOk cols ls) (y : Nat) {f : List Cell → List Cell}
    (hf : ∀ cs, (f cs).length = cs.length) : RowsOk cols (mapRow ls y f) := by
  intro r hr
  simp only [Emaki.mapRow, List.mem_mapIdx] at hr
  obtain ⟨i, hi, rfl⟩ := hr
  have := h _ (List.getElem_mem hi)
  split
  · simpa [hf] using this
  · exact this

theorem RowsOk.setWrapped {cols : Nat} {ls : List Row} (h : RowsOk cols ls) (y : Nat) (w : Bool) :
    RowsOk cols (setWrapped ls y w) := by
  intro r hr
  simp only [Emaki.setWrapped, List.mem_mapIdx] at hr
  obtain ⟨i, hi, rfl⟩ := hr
  have := h _ (List.getElem_mem hi)
  split <;> exact this

theorem RowsOk.eraseRows {cols : Nat} {ls : List Row} (h : RowsOk cols ls) (a b : Nat) {blank : Row}
    (hb : blank.cells.length = cols) : RowsOk cols (eraseRows ls a b blank) := by
  intro r hr
  simp only [Emaki.eraseRows, List.mem_mapIdx] at hr
  obtain ⟨i, hi, rfl⟩ := hr
  split
  · exact hb
  · exact h _ (List.getElem_mem hi)

theorem resizeRow_ok (cols : Nat) (r : Row) : (resizeRow cols r).cells.length = cols := by simp [resizeRow]

theorem RowsOk.fitRows {cols : Nat} {ls : List Row} (h : RowsOk cols ls) (rows : Nat) {blank : Row}
    (hb : blank.cells.length = cols) : RowsOk cols (fitRows ls rows blank) := by
  intro r hr
  simp only [Emaki.fitRows, List.mem_map, List.mem_range] at hr
  obtain ⟨i, _, rfl⟩ := hr
  exact h.rowAt hb _

theorem RowsOk.resized (cols : Nat) (ls : List Row) : RowsOk cols (ls.map (resizeRow cols)) := by
  intro r hr
  simp only [List.mem_map] at hr
  obtain ⟨q, _, rfl⟩ := hr
  exact resizeRow_ok cols q

/-! ## Screen operations preserve `WF` -/

namespace WF

variable {s : Screen}

theorem make (cols rows limit : Nat) : WF (Screen.make cols rows limit) := by
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> simp only [Screen.make] <;>
    first
    | exact RowsOk.replicate _ _ (blankRow_ok _ _)
    | (simp [defaultTabs]; done)
    | (simp; omega)
    | omega

theorem blank_ok (s : Screen) : s.blank.cells.length = s.cols := blankRow_ok _ _

theorem setLines (h : WF s) {ls : List Row} (hl : ls.length = s.rows) (hok : RowsOk s.cols ls) : WF (s.setLines ls) :=
  { h with lines_len := hl, lines_ok := hok }

theorem setCursor (h : WF s) {x y : Nat} (hx : x < s.cols) (hy : y < s.rows) (w : Bool) : WF (s.setCursor x y w) :=
  { h with x_lt := hx, y_lt := hy }

theorem editRow (h : WF s) {f : List Cell → List Cell} (hf : ∀ cs, (f cs).length = cs.length) : WF (s.editRow f) :=
  h.setLines (by simp [h.lines_len]) (h.lines_ok.mapRow _ hf)

theorem moveTo (h : WF s) (x y : Nat) : WF (s.moveTo x y) :=
  h.setCursor (by have := h.cols_pos; omega) (by have := h.rows_pos; omega) _

theorem pushScrollback (h : WF s) (rows : List Row) : WF (s.pushScrollback rows) :=
  { h with scrollback_le := by simp only [Screen.pushScrollback, List.length_drop]; omega }

theorem scrollUp (h : WF s) (n : Nat) : WF (s.scrollUp n) :=
  (h.pushScrollback _).setLines (by simp [Screen.pushScrollback, h.lines_len])
    (h.lines_ok.shiftUp _ _ _ (blank_ok s))

theorem scrollDown (h : WF s) (n : Nat) : WF (s.scrollDown n) :=
  h.setLines (by simp [h.lines_len]) (h.lines_ok.shiftDown _ _ _ (blank_ok s))

theorem index (h : WF s) : WF s.index := by
  unfold Screen.index
  split
  · exact (h.scrollUp 1).setCursor h.x_lt h.y_lt _
  · split
    · exact h.setCursor h.x_lt (by assumption) _
    · exact h.setCursor h.x_lt h.y_lt _

theorem reverseIndex (h : WF s) : WF s.reverseIndex := by
  unfold Screen.reverseIndex
  split
  · exact (h.scrollDown 1).setCursor h.x_lt h.y_lt _
  · split
    · exact h.setCursor h.x_lt (by have := h.y_lt; omega) _
    · exact h.setCursor h.x_lt h.y_lt _

theorem carriageReturn (h : WF s) : WF s.carriageReturn := h.setCursor h.cols_pos h.y_lt _

theorem backspace (h : WF s) : WF s.backspace := h.setCursor (by have := h.x_lt; omega) h.y_lt _

theorem wrap (h : WF s) : WF s.wrap :=
  ((h.setLines (by simp [h.lines_len]) (h.lines_ok.setWrapped _ _)).setCursor h.cols_pos h.y_lt _).index

theorem cursorUp (h : WF s) (n : Nat) : WF (s.cursorUp n) := by
  unfold Screen.cursorUp
  refine h.setCursor h.x_lt ?_ _
  have := h.y_lt; have := h.top_le; have := h.bottom_lt
  split <;> omega

theorem cursorDown (h : WF s) (n : Nat) : WF (s.cursorDown n) := by
  unfold Screen.cursorDown
  refine h.setCursor h.x_lt ?_ _
  have := h.y_lt; have := h.bottom_lt; have := h.rows_pos
  split <;> omega

theorem cursorForward (h : WF s) (n : Nat) : WF (s.cursorForward n) := h.moveTo _ _

theorem cursorBackward (h : WF s) (n : Nat) : WF (s.cursorBackward n) :=
  h.setCursor (by have := h.x_lt; omega) h.y_lt _

theorem cursorPosition (h : WF s) (row col : Nat) : WF (s.cursorPosition row col) := by
  unfold Screen.cursorPosition; split <;> exact h.moveTo _ _

theorem cursorColumn (h : WF s) (col : Nat) : WF (s.cursorColumn col) := h.moveTo _ _
theorem cursorRow (h : WF s) (row : Nat) : WF (s.cursorRow row) := h.cursorPosition _ _
theorem home (h : WF s) : WF s.home := h.cursorPosition 0 0

theorem print (h : WF s) (cp width : Nat) : WF (s.print cp width) := by
  unfold Screen.print
  split
  · exact h
  · have h1 : WF (if s.wrapPending then s.wrap else s) := by split; exact h.wrap; exact h
    generalize (if s.wrapPending then s.wrap else s) = s1 at h1
    simp only
    have h2 : WF (if width = 2 ∧ s1.x + 1 = s1.cols then
        if s1.autowrap then (s1.editRow fun cs => eraseCells cs s1.x s1.cols s1.pen.bg).wrap
        else s1.setCursor (s1.cols - 2) s1.y false
      else s1) := by
      split
      · split
        · exact (h1.editRow (by simp)).wrap
        · exact h1.setCursor (by have := h1.cols_pos; omega) h1.y_lt _
      · exact h1
    generalize (if width = 2 ∧ s1.x + 1 = s1.cols then
        if s1.autowrap then (s1.editRow fun cs => eraseCells cs s1.x s1.cols s1.pen.bg).wrap
        else s1.setCursor (s1.cols - 2) s1.y false
      else s1) = s2 at h2
    have h3 : WF (if s2.insert then s2.editRow fun cs => insertCells cs s2.x (if width = 2 then 2 else 1) s2.pen.bg else s2) := by
      split
      · exact h2.editRow (by simp)
      · exact h2
    generalize (if s2.insert then s2.editRow fun cs => insertCells cs s2.x (if width = 2 then 2 else 1) s2.pen.bg else s2) = s3 at h3
    have h4 : WF (if width = 2 then
        s3.editRow fun cs => putWide cs s3.x
          { cp, fg := s3.pen.fg, bg := s3.pen.bg, flags := s3.pen.flags % flagWide + flagWide }
          { cp := 0, fg := s3.pen.fg, bg := s3.pen.bg, flags := s3.pen.flags % flagWide + flagTrail }
      else s3.editRow fun cs => putNarrow cs s3.x { cp, fg := s3.pen.fg, bg := s3.pen.bg, flags := s3.pen.flags % flagWide }) := by
      split <;> exact h3.editRow (by simp)
    generalize (if width = 2 then
        s3.editRow fun cs => putWide cs s3.x
          { cp, fg := s3.pen.fg, bg := s3.pen.bg, flags := s3.pen.flags % flagWide + flagWide }
          { cp := 0, fg := s3.pen.fg, bg := s3.pen.bg, flags := s3.pen.flags % flagWide + flagTrail }
      else s3.editRow fun cs => putNarrow cs s3.x { cp, fg := s3.pen.fg, bg := s3.pen.bg, flags := s3.pen.flags % flagWide }) = s4 at h4
    generalize (s4.x + if width = 2 then 2 else 1) = nx
    split
    · exact h4.setCursor (by have := h4.cols_pos; omega) h4.y_lt _
    · exact h4.setCursor (by omega) h4.y_lt _

theorem eraseInLine (h : WF s) (mode : Nat) : WF (s.eraseInLine mode) := by
  unfold Screen.eraseInLine
  have h0 := h.setCursor h.x_lt h.y_lt false
  simp only
  split
  · exact h0.editRow (by simp)
  · split
    · exact h0.editRow (by simp)
    · split
      · exact h0.editRow (by simp)
      · exact h0

theorem eraseInDisplay (h : WF s) (mode : Nat) : WF (s.eraseInDisplay mode) := by
  unfold Screen.eraseInDisplay
  split
  · have h1 := h.eraseInLine 0
    exact h1.setLines (by simp [h1.lines_len]) (h1.lines_ok.eraseRows _ _ (blank_ok _))
  · split
    · have h1 := h.eraseInLine 1
      exact h1.setLines (by simp [h1.lines_len]) (h1.lines_ok.eraseRows _ _ (blank_ok _))
    · split
      · exact (h.setLines (by simp [h.lines_len]) (h.lines_ok.eraseRows _ _ (blank_ok _))).setCursor h.x_lt h.y_lt _
      · split
        · exact { h with scrollback_le := by simp }
        · exact h

theorem eraseChars (h : WF s) (n : Nat) : WF (s.eraseChars n) :=
  (h.setCursor h.x_lt h.y_lt false).editRow (by simp)

theorem insertChars (h : WF s) (n : Nat) : WF (s.insertChars n) :=
  (h.setCursor h.x_lt h.y_lt false).editRow (by simp)

theorem deleteChars (h : WF s) (n : Nat) : WF (s.deleteChars n) :=
  (h.setCursor h.x_lt h.y_lt false).editRow (by simp)

theorem insertLines (h : WF s) (n : Nat) : WF (s.insertLines n) := by
  unfold Screen.insertLines
  split
  · exact (h.setLines (by simp [h.lines_len]) (h.lines_ok.shiftDown _ _ _ (blank_ok s))).setCursor h.cols_pos h.y_lt _
  · exact h

theorem deleteLines (h : WF s) (n : Nat) : WF (s.deleteLines n) := by
  unfold Screen.deleteLines
  split
  · exact (h.setLines (by simp [h.lines_len]) (h.lines_ok.shiftUp _ _ _ (blank_ok s))).setCursor h.cols_pos h.y_lt _
  · exact h

theorem setRegion (h : WF s) (top bottom : Nat) : WF (s.setRegion top bottom) := by
  unfold Screen.setRegion
  split
  · rename_i hc
    exact home (s := { s with top, bottom }) { h with top_le := Nat.le_of_lt hc.1, bottom_lt := hc.2 }
  · exact h

theorem setPen (h : WF s) (pen : Pen) : WF (s.setPen pen) := { h with }
theorem setOrigin (h : WF s) (on : Bool) : WF (s.setOrigin on) := home (s := { s with origin := on }) { h with }
theorem setAutowrap (h : WF s) (on : Bool) : WF (s.setAutowrap on) := { h with }
theorem setInsert (h : WF s) (on : Bool) : WF (s.setInsert on) := { h with }
theorem saveCursor (h : WF s) : WF s.saveCursor := { h with }

theorem restoreCursor (h : WF s) : WF s.restoreCursor :=
  setCursor (s := { s with pen := s.saved.pen, origin := s.saved.origin }) { h with }
    (by have := h.cols_pos; show min _ (s.cols - 1) < s.cols; omega)
    (by have := h.rows_pos; show min _ (s.rows - 1) < s.rows; omega) _

theorem enterAlt (h : WF s) (save : Bool) : WF (s.enterAlt save) := by
  unfold Screen.enterAlt
  split
  · exact h
  · have h1 : WF (if save then s.saveCursor else s) := by split; exact h.saveCursor; exact h
    generalize (if save then s.saveCursor else s) = s1 at h1
    exact { h1 with
      lines_len := by simp
      lines_ok := RowsOk.replicate _ _ (blankRow_ok _ _)
      other_len := h1.lines_len
      other_ok := h1.lines_ok
      top_le := Nat.zero_le _
      bottom_lt := by have := h1.rows_pos; show s1.rows - 1 < s1.rows; omega }

theorem exitAlt (h : WF s) (restore : Bool) : WF (s.exitAlt restore) := by
  unfold Screen.exitAlt
  split
  · have h1 : WF ({ s with alt := false, lines := s.other, other := s.lines
                           saved := s.otherSaved, otherSaved := s.saved, top := 0, bottom := s.rows - 1 } : Screen) :=
      { h with
        lines_len := h.other_len
        lines_ok := h.other_ok
        other_len := h.lines_len
        other_ok := h.lines_ok
        top_le := Nat.zero_le _
        bottom_lt := by have := h.rows_pos; show s.rows - 1 < s.rows; omega }
    simp only
    split
    · exact h1.restoreCursor
    · exact h1
  · exact h

theorem tab (h : WF s) : WF s.tab :=
  h.setCursor (by have := h.cols_pos; show min _ (s.cols - 1) < s.cols; omega) h.y_lt _

theorem setTab (h : WF s) : WF s.setTab := { h with tabs_len := by simp [Screen.setTab, h.tabs_len] }
theorem clearTab (h : WF s) (all : Bool) : WF (s.clearTab all) :=
  { h with tabs_len := by simp [Screen.clearTab, h.tabs_len] }

theorem resize (h : WF s) (cols rows : Nat) : WF (s.resize cols rows) := by
  unfold Screen.resize
  simp only
  have h1 : WF (if s.alt then s else s.pushScrollback (s.lines.take
      (s.rows - max rows 1 - min (s.rows - max rows 1) (s.rows - 1 - s.y)))) := by
    split
    · exact h
    · exact h.pushScrollback _
  have hb : (blankRow (max cols 1) 0).cells.length = max cols 1 := blankRow_ok _ _
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · show 0 < max cols 1; omega
  · show 0 < max rows 1; omega
  · simp
  · exact (RowsOk.resized _ _).fitRows _ hb
  · simp
  · exact (RowsOk.resized _ _).fitRows _ hb
  · show min _ (max cols 1 - 1) < max cols 1; omega
  · show min _ (max rows 1 - 1) < max rows 1; omega
  · exact Nat.zero_le _
  · show max rows 1 - 1 < max rows 1; omega
  · exact h1.scrollback_le
  · simp [defaultTabs]

theorem reset (_h : WF s) : WF s.reset := make _ _ _

theorem softReset (h : WF s) : WF s.softReset :=
  { h with top_le := Nat.zero_le _, bottom_lt := by have := h.rows_pos; show s.rows - 1 < s.rows; omega }

end WF

end Emaki
