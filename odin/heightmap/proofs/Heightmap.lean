/-
  Emaki/Heightmap.lean: Formal specification of sparse block heights, variable text heights,
  lineTop/lineAtHeight inversion, and viewport scroll clamping (`odin/heightmap`).
-/

namespace Emaki.Heightmap

/-- Region within a line's vertical slot. -/
inductive LineRegion where
  | above
  | text
  | below
  deriving Repr, DecidableEq

/-- Sparse override for a single 0-based line. -/
structure BlockEntry where
  line       : Nat
  above      : Nat
  below      : Nat
  textHeight : Option Nat
  deriving Repr, DecidableEq

/-- Heightmap model matching `odin/heightmap`. -/
structure Heightmap where
  lineHeight : Nat
  lineCount  : Nat
  blocks     : List BlockEntry
  deriving Repr, DecidableEq

/-- Entries are strictly sorted by `line`, in bounds, and have positive custom heights. -/
def BlocksWf (lineCount : Nat) : List BlockEntry → Prop
  | []      => True
  | b :: bs =>
    b.line < lineCount ∧
    (match b.textHeight with | some h => 0 < h | none => True) ∧
    (∀ b' ∈ bs, b.line < b'.line) ∧
    BlocksWf lineCount bs

def Heightmap.Wf (hm : Heightmap) : Prop :=
  0 < hm.lineHeight ∧ BlocksWf hm.lineCount hm.blocks

/-- Lookup the optional block entry for line `l`. -/
def findBlock (blocks : List BlockEntry) (l : Nat) : Option BlockEntry :=
  blocks.find? (fun b => b.line == l)

def Heightmap.blockAbove (hm : Heightmap) (l : Nat) : Nat :=
  match findBlock hm.blocks l with
  | some b => b.above
  | none   => 0

def Heightmap.blockBelow (hm : Heightmap) (l : Nat) : Nat :=
  match findBlock hm.blocks l with
  | some b => b.below
  | none   => 0

def Heightmap.textHeight (hm : Heightmap) (l : Nat) : Nat :=
  match findBlock hm.blocks l with
  | some b => b.textHeight.getD hm.lineHeight
  | none   => hm.lineHeight

/-- Total vertical height occupied by line `l` (`above + textHeight + below`). -/
def Heightmap.slotHeight (hm : Heightmap) (l : Nat) : Nat :=
  hm.blockAbove l + hm.textHeight l + hm.blockBelow l

theorem findBlock_mem {blocks : List BlockEntry} {l : Nat} {b : BlockEntry}
    (h : findBlock blocks l = some b) : b ∈ blocks :=
  List.mem_of_find?_eq_some h

theorem blocksWf_textHeight_pos {n : Nat} {blocks : List BlockEntry} {b : BlockEntry}
    (hwf : BlocksWf n blocks) (hmem : b ∈ blocks) :
    match b.textHeight with | some h => 0 < h | none => True := by
  induction blocks with
  | nil => cases hmem
  | cons x xs ih =>
    rcases hwf with ⟨_, hth, _, hxs⟩
    rcases List.mem_cons.mp hmem with rfl | htail
    · exact hth
    · exact ih hxs htail

theorem Heightmap.textHeight_pos (hm : Heightmap) (l : Nat) (hwf : hm.Wf) :
    0 < hm.textHeight l := by
  rcases hwf with ⟨hlh, hbwf⟩
  unfold Heightmap.textHeight
  cases hf : findBlock hm.blocks l with
  | none => exact hlh
  | some b =>
    have hmem := findBlock_mem hf
    have hpos := blocksWf_textHeight_pos hbwf hmem
    cases hb : b.textHeight with
    | none => simp [hb]; exact hlh
    | some h => simp [hb] at hpos ⊢; exact hpos

theorem Heightmap.slotHeight_pos (hm : Heightmap) (l : Nat) (hwf : hm.Wf) :
    0 < hm.slotHeight l := by
  have := hm.textHeight_pos l hwf
  unfold Heightmap.slotHeight
  omega

/-- Top y-coordinate of line `l`'s slot (including `above` widgets). -/
def Heightmap.lineStart (hm : Heightmap) : Nat → Nat
  | 0     => 0
  | l + 1 => hm.lineStart l + hm.slotHeight l

/-- Top y-coordinate of line `l`'s text region. -/
def Heightmap.lineTop (hm : Heightmap) (l : Nat) : Nat :=
  hm.lineStart l + hm.blockAbove l

/-- Total content height of all lines. -/
def Heightmap.totalHeight (hm : Heightmap) : Nat :=
  hm.lineStart hm.lineCount

theorem Heightmap.lineStart_strict_mono (hm : Heightmap) (hwf : hm.Wf) {a b : Nat} (h : a < b) :
    hm.lineStart a < hm.lineStart b := by
  induction b with
  | zero => omega
  | succ k ih =>
    have hpos := hm.slotHeight_pos k hwf
    by_cases hak : a = k
    · subst hak; simp [Heightmap.lineStart]; omega
    · have := ih (by omega)
      simp [Heightmap.lineStart]
      omega

theorem Heightmap.lineStart_mono (hm : Heightmap) (hwf : hm.Wf) {a b : Nat} (h : a ≤ b) :
    hm.lineStart a ≤ hm.lineStart b := by
  by_cases heq : a = b
  · subst heq; exact Nat.le_refl _
  · exact Nat.le_of_lt (hm.lineStart_strict_mono hwf (by omega))

theorem Heightmap.lineTop_strict_mono (hm : Heightmap) (hwf : hm.Wf) {a b : Nat} (h : a < b) :
    hm.lineTop a < hm.lineTop b := by
  have h1 : hm.lineTop a < hm.lineStart (a + 1) := by
    have hth := hm.textHeight_pos a hwf
    simp [Heightmap.lineTop, Heightmap.lineStart, Heightmap.slotHeight]
    omega
  have h2 : hm.lineStart (a + 1) ≤ hm.lineStart b :=
    hm.lineStart_mono hwf (by omega)
  have h3 : hm.lineStart b ≤ hm.lineTop b := by
    simp [Heightmap.lineTop]
  omega

/-- Classify y within line `l`'s slot. -/
def classifyInSlot (hm : Heightmap) (l y : Nat) : LineRegion :=
  let start := hm.lineStart l
  let aboveEnd := start + hm.blockAbove l
  let textEnd := aboveEnd + hm.textHeight l
  if y < aboveEnd then .above
  else if y < textEnd then .text
  else .below

/-- Linear search specification for `lineAtHeight` (equivalent to binary search on sorted slots). -/
def findLineFrom (hm : Heightmap) (y : Nat) : Nat → Nat × LineRegion
  | 0     => (0, .text)
  | k + 1 =>
    let l := hm.lineCount - (k + 1)
    if y < hm.lineStart (l + 1) then
      (l, classifyInSlot hm l y)
    else
      findLineFrom hm y k

def Heightmap.lineAtHeight (hm : Heightmap) (y : Nat) : Nat × LineRegion :=
  if hm.lineCount = 0 then (0, .text)
  else if y ≥ hm.totalHeight then (hm.lineCount - 1, .text)
  else findLineFrom hm y hm.lineCount

theorem findLineFrom_lt (hm : Heightmap) (y k : Nat) (hk : k ≤ hm.lineCount) (hpos : 0 < hm.lineCount) :
    (findLineFrom hm y k).1 < hm.lineCount := by
  induction k with
  | zero => simp [findLineFrom]; exact hpos
  | succ m ih =>
    dsimp only [findLineFrom]
    split
    · omega
    · exact ih (by omega)

theorem Heightmap.lineAtHeight_lt (hm : Heightmap) (y : Nat) (hpos : 0 < hm.lineCount) :
    (hm.lineAtHeight y).1 < hm.lineCount := by
  unfold Heightmap.lineAtHeight
  split
  · omega
  · split
    · omega
    · exact findLineFrom_lt hm y hm.lineCount (Nat.le_refl _) hpos

theorem findLineFrom_hit (hm : Heightmap) (hwf : hm.Wf) (l y k : Nat)
    (hk : k ≤ hm.lineCount) (hl : hm.lineCount - k ≤ l) (hlc : l < hm.lineCount)
    (hlo : hm.lineStart l ≤ y) (hhi : y < hm.lineStart (l + 1)) :
    findLineFrom hm y k = (l, classifyInSlot hm l y) := by
  induction k with
  | zero => omega
  | succ m ih =>
    dsimp only [findLineFrom]
    by_cases hEq : hm.lineCount - (m + 1) = l
    · rw [hEq]
      simp [hhi]
    · have hlt : hm.lineCount - (m + 1) < l := by omega
      have hge : hm.lineStart (hm.lineCount - (m + 1) + 1) ≤ y := by
        have := hm.lineStart_mono hwf (a := hm.lineCount - (m + 1) + 1) (b := l) (by omega)
        omega
      have hnot : ¬ (y < hm.lineStart (hm.lineCount - (m + 1) + 1)) := by omega
      simp [hnot]
      exact ih (by omega) (by omega)

/-- `lineAtHeight` is the exact inverse of `lineTop` on every valid line! -/
theorem Heightmap.lineAtHeight_lineTop (hm : Heightmap) (hwf : hm.Wf) (l : Nat)
    (hl : l < hm.lineCount) :
    hm.lineAtHeight (hm.lineTop l) = (l, .text) := by
  have hth := hm.textHeight_pos l hwf
  have hlo : hm.lineStart l ≤ hm.lineTop l := by simp [Heightmap.lineTop]
  have hhi : hm.lineTop l < hm.lineStart (l + 1) := by
    simp [Heightmap.lineTop, Heightmap.lineStart, Heightmap.slotHeight]; omega
  have hltTotal : hm.lineTop l < hm.totalHeight := by
    have := hm.lineStart_mono hwf (a := l + 1) (b := hm.lineCount) (by omega)
    unfold Heightmap.totalHeight
    omega
  unfold Heightmap.lineAtHeight
  have hne : hm.lineCount ≠ 0 := by omega
  have hnotge : ¬ (hm.lineTop l ≥ hm.totalHeight) := by omega
  simp [hne, hnotge]
  rw [findLineFrom_hit hm hwf l (hm.lineTop l) hm.lineCount (Nat.le_refl _) (by omega) hl hlo hhi]
  simp [classifyInSlot, Heightmap.lineTop]
  omega

/-- Maximum valid scrollTop given total content height and viewport height. -/
def maxScroll (totalHeight viewportHeight : Nat) : Nat :=
  totalHeight - viewportHeight

/-- Clamp scrollTop to `[0, maxScroll]`. -/
def clampScroll (totalHeight viewportHeight scrollTop : Nat) : Nat :=
  min scrollTop (maxScroll totalHeight viewportHeight)

theorem clampScroll_le (totalHeight viewportHeight scrollTop : Nat) :
    clampScroll totalHeight viewportHeight scrollTop ≤ maxScroll totalHeight viewportHeight :=
  Nat.min_le_right _ _

/-- Visible line range `[fromLine, toLine)` for a viewport `[scrollTop, scrollTop + viewportHeight)`. -/
def Heightmap.visibleRange (hm : Heightmap) (scrollTop viewportHeight : Nat) : Nat × Nat :=
  if hm.lineCount = 0 then (0, 0)
  else
    let fromLine := (hm.lineAtHeight scrollTop).1
    let lastLine := (hm.lineAtHeight (scrollTop + viewportHeight)).1
    let toLine := min hm.lineCount (max fromLine (lastLine + 1))
    (fromLine, toLine)

theorem Heightmap.visibleRange_wf (hm : Heightmap) (scrollTop viewportHeight : Nat) :
    let r := hm.visibleRange scrollTop viewportHeight
    r.1 ≤ r.2 ∧ r.2 ≤ hm.lineCount := by
  unfold Heightmap.visibleRange
  split
  · simp
  · next hne =>
    have hpos : 0 < hm.lineCount := by omega
    have h1 := hm.lineAtHeight_lt scrollTop hpos
    dsimp
    omega

/-! ### Port obligations stated against the Nat model

These small lemmas pin down the facts the Odin port relies on; the prefix identity,
binary-search partition and float behavior remain Odin-side tests (see implementation.md). -/

/-- Slot recurrence: `S(i+1) − S(i) = A(i) + T(i) + D(i)` including unlisted lines. -/
theorem Heightmap.lineStart_succ (hm : Heightmap) (l : Nat) :
    hm.lineStart (l + 1) = hm.lineStart l + hm.slotHeight l := rfl

theorem Heightmap.lineStart_le_lineTop (hm : Heightmap) (l : Nat) :
    hm.lineStart l ≤ hm.lineTop l := by
  simp [Heightmap.lineTop]

/-- Empty maps answer `(0, text)` for every height. -/
theorem Heightmap.lineAtHeight_empty (hm : Heightmap) (y : Nat) (h : hm.lineCount = 0) :
    hm.lineAtHeight y = (0, .text) := by
  unfold Heightmap.lineAtHeight
  simp [h]

/-- At or beyond the total the last line's text is reported. -/
theorem Heightmap.lineAtHeight_ge_total (hm : Heightmap) (y : Nat) (hc : hm.lineCount ≠ 0)
    (hy : hm.totalHeight ≤ y) :
    hm.lineAtHeight y = (hm.lineCount - 1, .text) := by
  unfold Heightmap.lineAtHeight
  simp [hc, hy]

theorem clampScroll_le_scroll (totalHeight viewportHeight scrollTop : Nat) :
    clampScroll totalHeight viewportHeight scrollTop ≤ scrollTop :=
  Nat.min_le_left _ _

/-- The line key is the first component. The payload and its validity predicate
    are opaque, so this argument also covers rejected floating-point updates. -/
def lastValid {α : Type} (valid : Nat × α → Bool) (line : Nat) :
    List (Nat × α) → Option (Nat × α)
  | [] => none
  | x :: xs => (lastValid valid line xs).or
      (if valid x && x.1 == line then some x else none)

theorem lastValid_after {α : Type} (valid : Nat × α → Bool) (line : Nat)
    (xs : List (Nat × α)) (after : ∀ y ∈ xs, line < y.1) :
    lastValid valid line xs = none := by
  induction xs with
  | nil => rfl
  | cons x xs ih =>
    simp only [List.forall_mem_cons] at after
    simp [lastValid, ih after.2, Nat.ne_of_gt after.1]

/-- With strictly increasing line numbers, streaming the valid entries in
    input order returns the same value per line as last-valid-wins lookup. -/
theorem sorted_text_lookup {α : Type} (valid : Nat × α → Bool) (line : Nat)
    (xs : List (Nat × α)) (ordered : xs.Pairwise (fun x y => x.1 < y.1)) :
    (xs.filter valid).find? (fun x => x.1 == line) = lastValid valid line xs := by
  induction xs with
  | nil => rfl
  | cons x xs ih =>
    obtain ⟨after, tail⟩ := List.pairwise_cons.mp ordered
    by_cases ok : valid x = true
    · by_cases hit : x.1 = line
      · subst line
        simp [lastValid, ok, lastValid_after valid x.1 xs after]
      · simp [lastValid, ok, hit, ih tail]
    · simp [lastValid, ok, ih tail]

end Emaki.Heightmap
