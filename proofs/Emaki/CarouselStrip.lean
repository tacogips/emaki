namespace Emaki.CarouselStrip

/-!
# Emaki Carousel Strip (Niri-Style Scrollable Horizontal Tiling)

Formal specification for `emaki`'s niri-inspired horizontal sliding carousel
window/pane layout. Any Emaki surface (Text/Code Editor, Markdown/Rich Document
View, PDF Reader/Catalog, Scanned Page Images, Draw Canvas) lives inside a
vertically stacked `Column` placed on an infinite horizontal strip.

Key invariants proved:
1. Non-overlapping monotonic column layout (`colLeft_strict_mono`, `colRight_le_stripWidth`).
2. Focused-column visibility guarantee for `never` and `always` camera centering
   modes (`targetCameraX_never_visible`, `targetCameraX_always_visible`), plus
   zero-jitter stability when already visible (`targetCameraX_never_noop_when_visible`).
3. Structural invariants (`StripState.Wf`: non-empty columns, valid active pane,
   valid focused column) preserved by `insertColumnAfter`, `focusStep`,
   `swapColumns`, `consumeRightIntoFocused`, and `expelActiveFromFocused`.
4. Sound viewport culling (`visibleColumns_sound`) for GPUI virtualization.
-/

/-- Kind of Emaki view hosted inside a strip pane. -/
inductive PaneKind where
  | codeEditor
  | documentView
  | richEditor
  | pdfReader
  | pdfCatalog
  | pageImages
  | drawCanvas
  | custom
  deriving DecidableEq, Repr

/-- Logical pane identifier owned by the host / strip manager. -/
abbrev PaneId := Nat

/-- Column width specification, modeled on niri's proportion and fixed presets. -/
inductive WidthSpec where
  | proportion (num den : Nat)
  | fixed (px : Nat)
  deriving DecidableEq, Repr

/-- Resolve a `WidthSpec` into logical pixels, clamped below by `minW`. -/
def resolveWidth (spec : WidthSpec) (viewportW minW : Nat) : Nat :=
  let raw :=
    match spec with
    | .proportion num den =>
      if den = 0 then viewportW else (viewportW * num) / den
    | .fixed px => px
  Nat.max minW raw

/-- A vertical stack of one or more panes on the horizontal strip. -/
structure Column where
  panes      : List PaneId
  activePane : Nat
  width      : WidthSpec
  maximized  : Bool := false
  deriving DecidableEq, Repr

/-- Well-formedness of a column: never empty, and `activePane` is in bounds. -/
def Column.Wf (c : Column) : Prop :=
  c.panes ≠ [] ∧ c.activePane < c.panes.length

/-- Effective width of a column in logical pixels. -/
def colWidth (c : Column) (viewportW minW : Nat) : Nat :=
  if c.maximized then Nat.max minW viewportW
  else resolveWidth c.width viewportW minW

theorem colWidth_ge_min (c : Column) (viewportW minW : Nat) :
    minW ≤ colWidth c viewportW minW := by
  unfold colWidth resolveWidth
  split
  · exact Nat.le_max_left _ _
  · exact Nat.le_max_left _ _

/-- Horizontal camera centering policy (niri `center-focused-column`). -/
inductive CenterMode where
  | never
  | always
  | onOverflow
  deriving DecidableEq, Repr

/-- Strip presentation mode: 1:1 normal strip or zoomed-out Overview. -/
inductive StripMode where
  | normal
  | overview (zoomPct : Nat)
  deriving DecidableEq, Repr

/-- Complete state of the horizontal carousel strip. -/
structure StripState where
  columns    : List Column
  focusedCol : Nat
  cameraX    : Nat
  gap        : Nat
  minColW    : Nat
  centerMode : CenterMode := .never
  mode       : StripMode  := .normal
  deriving DecidableEq, Repr

/-- Global strip invariant. -/
def StripState.Wf (st : StripState) : Prop :=
  0 < st.minColW ∧
  (∀ c ∈ st.columns, c.Wf) ∧
  (st.columns ≠ [] → st.focusedCol < st.columns.length)

/-! ## 1. Column Strip Geometry -/

/-- Left X coordinate of column `idx` on the horizontal strip. -/
def colLeft (cols : List Column) (viewportW minW gap : Nat) : Nat → Nat
  | 0 => 0
  | i + 1 =>
    match cols[i]? with
    | some c => colLeft cols viewportW minW gap i + colWidth c viewportW minW + gap
    | none   => colLeft cols viewportW minW gap i

/-- Right X coordinate of column `idx` on the horizontal strip. -/
def colRight (cols : List Column) (viewportW minW gap : Nat) (idx : Nat) : Nat :=
  match cols[idx]? with
  | some c => colLeft cols viewportW minW gap idx + colWidth c viewportW minW
  | none   => colLeft cols viewportW minW gap idx

/-- Total horizontal span of the strip. -/
def stripWidth (cols : List Column) (viewportW minW gap : Nat) : Nat :=
  colLeft cols viewportW minW gap cols.length

theorem colLeft_step (cols : List Column) (viewportW minW gap i : Nat)
    (hi : i < cols.length) :
    colLeft cols viewportW minW gap (i + 1) =
      colLeft cols viewportW minW gap i + colWidth cols[i] viewportW minW + gap := by
  simp [colLeft, List.getElem?_eq_getElem hi]

theorem colRight_le_colLeft_succ (cols : List Column) (viewportW minW gap i : Nat)
    (hi : i < cols.length) :
    colRight cols viewportW minW gap i ≤ colLeft cols viewportW minW gap (i + 1) := by
  simp only [colRight, colLeft, List.getElem?_eq_getElem hi]
  omega

theorem colLeft_mono (cols : List Column) (viewportW minW gap : Nat)
    {i j : Nat} (hij : i ≤ j) :
    colLeft cols viewportW minW gap i ≤ colLeft cols viewportW minW gap j := by
  induction hij with
  | refl => exact Nat.le_refl _
  | @step k _ ih =>
    have hstep : colLeft cols viewportW minW gap k ≤ colLeft cols viewportW minW gap (k + 1) := by
      simp only [colLeft]
      cases cols[k]? <;> dsimp only <;> omega
    exact Nat.le_trans ih hstep

/-- Columns never overlap: for `i < j < cols.length`, column `i`'s right edge
    is at or before column `j`'s left edge. -/
theorem colRight_le_colLeft_of_lt (cols : List Column) (viewportW minW gap : Nat)
    {i j : Nat} (hij : i < j) (hj : j ≤ cols.length) :
    colRight cols viewportW minW gap i ≤ colLeft cols viewportW minW gap j := by
  have hi : i < cols.length := Nat.lt_of_lt_of_le hij hj
  calc colRight cols viewportW minW gap i
      ≤ colLeft cols viewportW minW gap (i + 1) :=
        colRight_le_colLeft_succ cols viewportW minW gap i hi
    _ ≤ colLeft cols viewportW minW gap j :=
        colLeft_mono cols viewportW minW gap hij

/-- Strict monotonicity of column left edges when `0 < minW`. -/
theorem colLeft_strict_mono (cols : List Column) (viewportW minW gap : Nat)
    (hmin : 0 < minW) {i j : Nat} (hij : i < j) (hj : j ≤ cols.length) :
    colLeft cols viewportW minW gap i < colLeft cols viewportW minW gap j := by
  have hi : i < cols.length := Nat.lt_of_lt_of_le hij hj
  have hw : minW ≤ colWidth cols[i] viewportW minW := colWidth_ge_min _ _ _
  have h1 : colLeft cols viewportW minW gap i < colRight cols viewportW minW gap i := by
    simp only [colRight, List.getElem?_eq_getElem hi]
    omega
  exact Nat.lt_of_lt_of_le h1 (colRight_le_colLeft_of_lt cols viewportW minW gap hij hj)

theorem colRight_le_stripWidth (cols : List Column) (viewportW minW gap i : Nat)
    (hi : i < cols.length) :
    colRight cols viewportW minW gap i ≤ stripWidth cols viewportW minW gap :=
  colRight_le_colLeft_of_lt cols viewportW minW gap hi (Nat.le_refl _)

/-! ## 2. Camera Scroll Target & Visibility Invariants -/

/-- Compute target horizontal camera offset for a focused column `[left, right]`. -/
def targetCameraX (mode : CenterMode) (left right viewportW cameraX : Nat) : Nat :=
  let w := right - left
  if w ≥ viewportW then
    left
  else
    match mode with
    | .never =>
      if left < cameraX then left
      else if right > cameraX + viewportW then right - viewportW
      else cameraX
    | .always =>
      left - (viewportW - w) / 2
    | .onOverflow =>
      if left < cameraX ∨ right > cameraX + viewportW then
        left - (viewportW - w) / 2
      else
        cameraX

/-- Under `CenterMode.never`, any column fitting within the viewport is fully
    visible after scrolling to `targetCameraX`. -/
theorem targetCameraX_never_visible (left right viewportW cameraX : Nat)
    (hle : left ≤ right) (hfit : right - left ≤ viewportW) :
    let cam := targetCameraX .never left right viewportW cameraX
    cam ≤ left ∧ right ≤ cam + viewportW := by
  simp only [targetCameraX]
  split
  · omega
  · split
    · omega
    · split <;> omega

/-- Zero-jitter stability: if the focused column is already inside the viewport,
    `CenterMode.never` keeps `cameraX` unchanged. -/
theorem targetCameraX_never_noop_when_visible (left right viewportW cameraX : Nat)
    (h1 : cameraX ≤ left) (h2 : right ≤ cameraX + viewportW) (hstrict : right - left < viewportW) :
    targetCameraX .never left right viewportW cameraX = cameraX := by
  simp only [targetCameraX]
  split
  · omega
  · split
    · omega
    · split <;> omega

/-- Under `CenterMode.always`, any column fitting within the viewport is also
    guaranteed to be fully visible after centering. -/
theorem targetCameraX_always_visible (left right viewportW cameraX : Nat)
    (hle : left ≤ right) (hfit : right - left ≤ viewportW) :
    let cam := targetCameraX .always left right viewportW cameraX
    cam ≤ left ∧ right ≤ cam + viewportW := by
  simp only [targetCameraX]
  split <;> omega

/-- Under `CenterMode.onOverflow`, any column fitting within the viewport is
    guaranteed to be fully visible after scrolling. -/
theorem targetCameraX_onOverflow_visible (left right viewportW cameraX : Nat)
    (hle : left ≤ right) (hfit : right - left ≤ viewportW) :
    let cam := targetCameraX .onOverflow left right viewportW cameraX
    cam ≤ left ∧ right ≤ cam + viewportW := by
  simp only [targetCameraX]
  split
  · omega
  · split <;> omega

/-! ## 3. Niri Strip Operations & Well-Formedness Preservation -/

/-- Insert a new 1-pane column right after `focusedCol` (or at 0 if empty) and focus it. -/
def insertColumnAfter (st : StripState) (pane : PaneId) (w : WidthSpec) : StripState :=
  let newCol : Column := { panes := [pane], activePane := 0, width := w }
  if st.columns.isEmpty then
    { st with columns := [newCol], focusedCol := 0 }
  else
    let pos := Nat.min (st.focusedCol + 1) st.columns.length
    let left := st.columns.take pos
    let right := st.columns.drop pos
    { st with columns := left ++ [newCol] ++ right, focusedCol := pos }

theorem insertColumnAfter_wf (st : StripState) (pane : PaneId) (w : WidthSpec)
    (hwf : st.Wf) : (insertColumnAfter st pane w).Wf := by
  rcases hwf with ⟨hmin, hcols, _⟩
  unfold insertColumnAfter
  have hnew : ({ panes := [pane], activePane := 0, width := w } : Column).Wf := by
    simp [Column.Wf]
  split
  · refine ⟨hmin, ?_, ?_⟩
    · intro c hc
      simp only [List.mem_singleton] at hc
      subst hc
      exact hnew
    · intro _; simp
  · refine ⟨hmin, ?_, ?_⟩
    · intro c hc
      simp only [List.mem_append, List.mem_singleton] at hc
      rcases hc with (hl | rfl) | hr
      · exact hcols c (List.mem_of_mem_take hl)
      · exact hnew
      · exact hcols c (List.mem_of_mem_drop hr)
    · intro _
      simp only [List.length_append, List.length_singleton, List.length_take, List.length_drop,
        Nat.min_def]
      split <;> (try simp) <;> omega

/-- Move focus left or right along the strip, clamped to valid column indices. -/
def focusStep (st : StripState) (delta : Int) : StripState :=
  if st.columns.isEmpty then st
  else
    let next : Int := Int.ofNat st.focusedCol + delta
    let clamped : Nat :=
      if next < 0 then 0
      else Nat.min next.toNat (st.columns.length - 1)
    { st with focusedCol := clamped }

theorem focusStep_wf (st : StripState) (delta : Int) (hwf : st.Wf) :
    (focusStep st delta).Wf := by
  rcases hwf with ⟨hmin, hcols, hfocus⟩
  unfold focusStep
  split
  · exact ⟨hmin, hcols, hfocus⟩
  · rename_i hne
    have hlen : 0 < st.columns.length := by
      cases h : st.columns with
      | nil => simp [h] at hne
      | cons _ _ => simp
    refine ⟨hmin, hcols, ?_⟩
    intro _
    dsimp only
    split
    · omega
    · exact Nat.lt_of_le_of_lt (Nat.min_le_right _ _) (by omega)

/-- Swap adjacent elements `i` and `i + 1` in a list when `i + 1 < xs.length`. -/
def swapAdjacent {α : Type} (xs : List α) (i : Nat) : List α :=
  match xs[i]?, xs[i + 1]? with
  | some a, some b => (xs.set i b).set (i + 1) a
  | _, _ => xs

theorem swapAdjacent_length {α : Type} (xs : List α) (i : Nat) :
    (swapAdjacent xs i).length = xs.length := by
  unfold swapAdjacent
  cases xs[i]? <;> cases xs[i + 1]? <;> simp

theorem swapAdjacent_mem {α : Type} {xs : List α} {i : Nat} {x : α}
    (hx : x ∈ swapAdjacent xs i) : x ∈ xs := by
  unfold swapAdjacent at hx
  cases h1 : xs[i]? with
  | none => simp [h1] at hx; exact hx
  | some a =>
    cases h2 : xs[i + 1]? with
    | none => simp [h1, h2] at hx; exact hx
    | some b =>
      simp only [h1, h2] at hx
      have ha : a ∈ xs := List.mem_of_getElem? h1
      have hb : b ∈ xs := List.mem_of_getElem? h2
      rcases List.mem_or_eq_of_mem_set hx with hx' | rfl
      · rcases List.mem_or_eq_of_mem_set hx' with hx'' | rfl
        · exact hx''
        · exact hb
      · exact ha

/-- Move the focused column one slot left (`dirRight = false`) or right (`dirRight = true`). -/
def swapColumns (st : StripState) (dirRight : Bool) : StripState :=
  if dirRight then
    if st.focusedCol + 1 < st.columns.length then
      { st with
        columns := swapAdjacent st.columns st.focusedCol
        focusedCol := st.focusedCol + 1 }
    else st
  else
    if 0 < st.focusedCol ∧ st.focusedCol < st.columns.length then
      { st with
        columns := swapAdjacent st.columns (st.focusedCol - 1)
        focusedCol := st.focusedCol - 1 }
    else st

theorem swapColumns_wf (st : StripState) (dirRight : Bool) (hwf : st.Wf) :
    (swapColumns st dirRight).Wf := by
  rcases hwf with ⟨hmin, hcols, hfocus⟩
  unfold swapColumns
  split
  · split
    · refine ⟨hmin, ?_, ?_⟩
      · intro c hc
        exact hcols c (swapAdjacent_mem hc)
      · intro _
        dsimp only
        rw [swapAdjacent_length]
        omega
    · exact ⟨hmin, hcols, hfocus⟩
  · split
    · refine ⟨hmin, ?_, ?_⟩
      · intro c hc
        exact hcols c (swapAdjacent_mem hc)
      · intro _
        dsimp only
        rw [swapAdjacent_length]
        omega
    · exact ⟨hmin, hcols, hfocus⟩

/-- Niri `consume-window-into-column`: pull the top pane from column `focusedCol + 1`
    into `focusedCol`, dropping the right neighbor if it becomes empty. -/
def consumeRightIntoFocused (st : StripState) : StripState :=
  let i := st.focusedCol
  match st.columns[i]?, st.columns[i + 1]? with
  | some cLeft, some cRight =>
    match cRight.panes with
    | [] => st
    | p :: rest =>
      let merged : Column :=
        { cLeft with
          panes := cLeft.panes ++ [p]
          activePane := cLeft.panes.length }
      let prefixCols := st.columns.take i
      let suffixCols := st.columns.drop (i + 2)
      let middleCols :=
        if rest.isEmpty then [merged]
        else
          let updatedRight : Column :=
            { cRight with panes := rest, activePane := Nat.min cRight.activePane (rest.length - 1) }
          [merged, updatedRight]
      { st with columns := prefixCols ++ middleCols ++ suffixCols }
  | _, _ => st

theorem consumeRightIntoFocused_wf (st : StripState) (hwf : st.Wf) :
    (consumeRightIntoFocused st).Wf := by
  rcases hwf with ⟨hmin, hcols, hfocus⟩
  unfold consumeRightIntoFocused
  dsimp only
  cases h1 : st.columns[st.focusedCol]? with
  | none =>
    exact ⟨hmin, hcols, hfocus⟩
  | some cLeft =>
    cases h2 : st.columns[st.focusedCol + 1]? with
    | none =>
      exact ⟨hmin, hcols, hfocus⟩
    | some cRight =>
      have hi : st.focusedCol < st.columns.length := by
        cases hlt : decide (st.focusedCol < st.columns.length)
        · have hge : st.columns.length ≤ st.focusedCol := by
            simp only [decide_eq_false_iff_not] at hlt; omega
          simp [List.getElem?_eq_none hge] at h1
        · exact of_decide_eq_true hlt
      dsimp only
      cases hpanes : cRight.panes with
      | nil => exact ⟨hmin, hcols, hfocus⟩
      | cons p rest =>
        dsimp only
        have hmerged :
            ({ cLeft with panes := cLeft.panes ++ [p], activePane := cLeft.panes.length } : Column).Wf := by
          refine ⟨by simp, by simp⟩
        cases hrest : rest with
        | nil =>
          simp only [List.isEmpty_nil, ↓reduceIte]
          refine ⟨hmin, ?_, ?_⟩
          · intro c hc
            simp only [List.mem_append, List.mem_singleton] at hc
            rcases hc with (hl | rfl) | hr
            · exact hcols c (List.mem_of_mem_take hl)
            · exact hmerged
            · exact hcols c (List.mem_of_mem_drop hr)
          · intro _
            simp only [List.length_append, List.length_singleton, List.length_take, List.length_drop]
            omega
        | cons r rs =>
          simp only [List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte]
          have hrightWf :
              ({ cRight with panes := r :: rs, activePane := Nat.min cRight.activePane ((r :: rs).length - 1) } : Column).Wf := by
            refine ⟨by simp, ?_⟩
            dsimp only
            exact Nat.lt_of_le_of_lt (Nat.min_le_right _ _) (by simp)
          refine ⟨hmin, ?_, ?_⟩
          · intro c hc
            simp only [List.mem_append, List.mem_cons, List.not_mem_nil, or_false] at hc
            rcases hc with (hl | rfl | rfl) | hr
            · exact hcols c (List.mem_of_mem_take hl)
            · exact hmerged
            · exact hrightWf
            · exact hcols c (List.mem_of_mem_drop hr)
          · intro _
            simp only [List.length_append, List.length_cons, List.length_nil, List.length_take, List.length_drop]
            omega

/-- Niri `expel-window-from-column`: if the focused column has ≥ 2 panes, pop
    its `activePane` into a new column immediately to the right and focus it. -/
def expelActiveFromFocused (st : StripState) : StripState :=
  let i := st.focusedCol
  match st.columns[i]? with
  | none => st
  | some c =>
    if c.panes.length < 2 then st
    else
      match c.panes[c.activePane]? with
      | none => st
      | some p =>
        let remaining := c.panes.eraseIdx c.activePane
        let updatedLeft : Column :=
          { c with
            panes := remaining
            activePane := Nat.min c.activePane (remaining.length - 1) }
        let newRight : Column :=
          { panes := [p], activePane := 0, width := c.width }
        let prefixCols := st.columns.take i
        let suffixCols := st.columns.drop (i + 1)
        { st with
          columns := prefixCols ++ [updatedLeft, newRight] ++ suffixCols
          focusedCol := i + 1 }

theorem expelActiveFromFocused_wf (st : StripState) (hwf : st.Wf) :
    (expelActiveFromFocused st).Wf := by
  rcases hwf with ⟨hmin, hcols, hfocus⟩
  unfold expelActiveFromFocused
  dsimp only
  cases h1 : st.columns[st.focusedCol]? with
  | none =>
    exact ⟨hmin, hcols, hfocus⟩
  | some c =>
    have hi : st.focusedCol < st.columns.length := by
      cases hlt : decide (st.focusedCol < st.columns.length)
      · have hge : st.columns.length ≤ st.focusedCol := by
          simp only [decide_eq_false_iff_not] at hlt; omega
        simp [List.getElem?_eq_none hge] at h1
      · exact of_decide_eq_true hlt
    have hcWf : c.Wf := hcols c (List.mem_of_getElem? h1)
    dsimp only
    split
    · exact ⟨hmin, hcols, hfocus⟩
    · rename_i hge2
      cases hp : c.panes[c.activePane]? with
      | none =>
        exact ⟨hmin, hcols, hfocus⟩
      | some p =>
        dsimp only
        have hremLen : (c.panes.eraseIdx c.activePane).length = c.panes.length - 1 :=
          List.length_eraseIdx_of_lt hcWf.2
        have hremPos : 0 < (c.panes.eraseIdx c.activePane).length := by omega
        have hremNe : c.panes.eraseIdx c.activePane ≠ [] := by
          intro hnil
          rw [hnil] at hremPos
          simp at hremPos
        have hleftWf :
            ({ c with
               panes := c.panes.eraseIdx c.activePane
               activePane := Nat.min c.activePane ((c.panes.eraseIdx c.activePane).length - 1) } : Column).Wf := by
          refine ⟨hremNe, ?_⟩
          dsimp only
          exact Nat.lt_of_le_of_lt (Nat.min_le_right _ _) (by omega)
        have hrightWf : ({ panes := [p], activePane := 0, width := c.width } : Column).Wf := by
          simp [Column.Wf]
        refine ⟨hmin, ?_, ?_⟩
        · intro col hcol
          simp only [List.mem_append, List.mem_cons, List.not_mem_nil, or_false] at hcol
          rcases hcol with (hl | rfl | rfl) | hr
          · exact hcols col (List.mem_of_mem_take hl)
          · exact hleftWf
          · exact hrightWf
          · exact hcols col (List.mem_of_mem_drop hr)
        · intro _
          simp only [List.length_append, List.length_cons, List.length_nil, List.length_take, List.length_drop]
          omega

/-! ## 4. Viewport Culling for GPUI Virtualization -/

/-- Return indices of columns intersecting the horizontal window `[camStart, camEnd)`. -/
def visibleColumns (cols : List Column) (viewportW minW gap camStart camEnd : Nat) : List Nat :=
  (List.range cols.length).filter fun i =>
    colLeft cols viewportW minW gap i < camEnd &&
    camStart < colRight cols viewportW minW gap i

/-- Every culled column index is valid and genuinely intersects `[camStart, camEnd)`. -/
theorem visibleColumns_sound (cols : List Column) (viewportW minW gap camStart camEnd i : Nat)
    (hi : i ∈ visibleColumns cols viewportW minW gap camStart camEnd) :
    i < cols.length ∧
    colLeft cols viewportW minW gap i < camEnd ∧
    camStart < colRight cols viewportW minW gap i := by
  unfold visibleColumns at hi
  rw [List.mem_filter, List.mem_range] at hi
  rcases hi with ⟨hlt, hpred⟩
  simp only [Bool.and_eq_true, decide_eq_true_eq] at hpred
  exact ⟨hlt, hpred.1, hpred.2⟩

end Emaki.CarouselStrip
