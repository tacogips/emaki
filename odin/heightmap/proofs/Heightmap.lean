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

These small lemmas pin down the facts the Odin port relies on. The prefix identity and the
search partition are proved below; float behavior remains Odin-side tests (see
implementation.md). -/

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

/-! ### The sparse prefix and its search

`fill_prefix` accumulates one signed delta per sparse entry, and `line_at_height` finds the
entry by an upper-bound search over `line * lineHeight + prefix[j]`. These are exact statements
about integers. The binary32 implementation matches them only where every quantity is
representable (integers below `2 ^ 24`); rounding elsewhere is not modeled. -/

/-- What one entry adds to the plain `lineHeight` slot; negative for a shorter text height. -/
def delta (lh : Nat) (b : BlockEntry) : Int :=
  (b.above : Int) + b.below + (b.textHeight.getD lh : Int) - lh

def deltaSum (lh : Nat) : List BlockEntry → Int
  | [] => 0
  | b :: bs => delta lh b + deltaSum lh bs

/-- `fill_prefix`: each element is the previous one plus the next delta. -/
def fillPrefix (lh : Nat) (acc : Int) : List BlockEntry → List Int
  | [] => [acc]
  | b :: bs => acc :: fillPrefix lh (acc + delta lh b) bs

theorem fillPrefix_get (lh : Nat) (blocks : List BlockEntry) (acc : Int) (j : Nat)
    (hj : j ≤ blocks.length) :
    (fillPrefix lh acc blocks)[j]? = some (acc + deltaSum lh (blocks.take j)) := by
  induction blocks generalizing acc j with
  | nil =>
    have : j = 0 := by simpa using hj
    subst this; simp [fillPrefix, deltaSum]
  | cons b bs ih =>
    cases j with
    | zero => simp [fillPrefix, deltaSum]
    | succ k =>
      simp only [fillPrefix, List.getElem?_cons_succ, List.take_succ_cons, deltaSum]
      rw [ih (acc + delta lh b) k (by simpa using hj)]
      congr 1; omega

theorem filter_below_empty {l : Nat} {blocks : List BlockEntry}
    (h : ∀ b ∈ blocks, l ≤ b.line) : blocks.filter (fun b => b.line < l) = [] := by
  rw [List.filter_eq_nil_iff]
  intro b hb
  have := h b hb
  simp; omega

/-- Passing line `l` adds the delta of the entry on it, if there is one. -/
theorem deltaSum_step (lh n l : Nat) (blocks : List BlockEntry) (wf : BlocksWf n blocks) :
    deltaSum lh (blocks.filter (fun b => b.line < l + 1)) =
      deltaSum lh (blocks.filter (fun b => b.line < l)) +
        (match findBlock blocks l with | some b => delta lh b | none => 0) := by
  induction blocks with
  | nil => simp [findBlock, deltaSum]
  | cons x xs ih =>
    obtain ⟨_, _, later, rest⟩ := wf
    by_cases under : x.line < l
    · have miss : findBlock (x :: xs) l = findBlock xs l := by
        have : (x.line == l) = false := by simp; omega
        simp [findBlock, this]
      have under' : x.line < l + 1 := by omega
      simp only [List.filter_cons, under, under', decide_true, ↓reduceIte, deltaSum, miss]
      rw [ih rest]; omega
    · have none_below : xs.filter (fun b => b.line < l) = [] :=
        filter_below_empty (fun b hb => by have := later b hb; omega)
      have none_next : xs.filter (fun b => b.line < l + 1) = [] :=
        filter_below_empty (fun b hb => by have := later b hb; omega)
      by_cases here : x.line = l
      · have hit : findBlock (x :: xs) l = some x := by simp [findBlock, here]
        simp [here, none_below, none_next, hit, deltaSum]
      · have miss : findBlock (x :: xs) l = none := by
          have all : ∀ b ∈ x :: xs, ¬ (b.line == l) = true := by
            intro b hb
            rcases List.mem_cons.mp hb with rfl | hb
            · simpa using here
            · have := later b hb; simp; omega
          exact List.find?_eq_none.mpr all
        have past : ¬ x.line < l + 1 := by omega
        simp [under, past, none_below, none_next, miss, deltaSum]

theorem Heightmap.slotHeight_delta (hm : Heightmap) (l : Nat) :
    (hm.slotHeight l : Int) = hm.lineHeight +
      (match findBlock hm.blocks l with | some b => delta hm.lineHeight b | none => 0) := by
  unfold Heightmap.slotHeight Heightmap.blockAbove Heightmap.textHeight Heightmap.blockBelow delta
  cases findBlock hm.blocks l <;> simp <;> omega

/-- The slot sum is the plain height plus the deltas of the entries before the line. -/
theorem Heightmap.lineStart_eq_deltas (hm : Heightmap) (hwf : hm.Wf) (l : Nat) :
    (hm.lineStart l : Int) = (l : Int) * hm.lineHeight +
      deltaSum hm.lineHeight (hm.blocks.filter (fun b => b.line < l)) := by
  induction l with
  | zero =>
    have none : hm.blocks.filter (fun b => b.line < 0) = [] :=
      filter_below_empty (fun _ _ => Nat.zero_le _)
    rw [none]; simp [Heightmap.lineStart, deltaSum]
  | succ k ih =>
    rw [Heightmap.lineStart, Int.natCast_add, ih, hm.slotHeight_delta,
      deltaSum_step hm.lineHeight hm.lineCount k hm.blocks hwf.2, Int.natCast_add,
      Int.add_mul]
    omega

/-- In a sorted list the entries before the line of entry `j` are the first `j`. -/
theorem filter_before_entry (n : Nat) (blocks : List BlockEntry) (wf : BlocksWf n blocks)
    (j : Nat) (hj : j < blocks.length) :
    blocks.filter (fun b => b.line < blocks[j].line) = blocks.take j := by
  induction blocks generalizing j with
  | nil => simp at hj
  | cons x xs ih =>
    obtain ⟨_, _, later, rest⟩ := wf
    cases j with
    | zero =>
      exact filter_below_empty (fun b hb => by
        rcases List.mem_cons.mp hb with rfl | hb
        · exact Nat.le_refl _
        · exact Nat.le_of_lt (later b hb))
    | succ k =>
      have hk : k < xs.length := by simpa using hj
      have first : x.line < xs[k].line := later _ (List.getElem_mem hk)
      simp only [List.getElem_cons_succ, List.filter_cons, first, decide_true, ↓reduceIte,
        List.take_succ_cons]
      rw [ih rest k hk]

/-- `line * lineHeight + prefix[j]`, the start `line_at_height` compares. -/
def Heightmap.sparseStart (hm : Heightmap) (j : Nat) : Int :=
  match hm.blocks[j]? with
  | some b => (b.line : Int) * hm.lineHeight + ((fillPrefix hm.lineHeight 0 hm.blocks)[j]?.getD 0)
  | none => 0

/-- The signed prefix accumulation gives the slot sum at every sparse entry. -/
theorem Heightmap.sparse_start_eq_sum (hm : Heightmap) (hwf : hm.Wf) (j : Nat)
    (hj : j < hm.blocks.length) :
    hm.sparseStart j = (hm.lineStart hm.blocks[j].line : Int) := by
  unfold Heightmap.sparseStart
  rw [List.getElem?_eq_getElem hj, hm.lineStart_eq_deltas hwf,
    filter_before_entry hm.lineCount hm.blocks hwf.2 j hj]
  simp only [fillPrefix_get hm.lineHeight hm.blocks 0 j (Nat.le_of_lt hj), Option.getD_some]
  omega

theorem blocksWf_lines_increase (n : Nat) (blocks : List BlockEntry) (wf : BlocksWf n blocks)
    (i j : Nat) (hij : i < j) (hj : j < blocks.length) :
    (blocks[i]'(Nat.lt_trans hij hj)).line < blocks[j].line := by
  induction blocks generalizing i j with
  | nil => simp at hj
  | cons x xs ih =>
    obtain ⟨_, _, later, rest⟩ := wf
    cases j with
    | zero => omega
    | succ k =>
      have hk : k < xs.length := by simpa using hj
      cases i with
      | zero => exact later _ (List.getElem_mem hk)
      | succ m => exact ih rest m k (by omega) hk

theorem Heightmap.sparse_start_mono (hm : Heightmap) (hwf : hm.Wf) (i j : Nat) (hij : i < j)
    (hj : j < hm.blocks.length) : hm.sparseStart i < hm.sparseStart j := by
  rw [hm.sparse_start_eq_sum hwf i (Nat.lt_trans hij hj), hm.sparse_start_eq_sum hwf j hj]
  exact Int.ofNat_lt.mpr (hm.lineStart_strict_mono hwf
    (blocksWf_lines_increase hm.lineCount hm.blocks hwf.2 i j hij hj))

/-- The search loop of `line_at_height`: the first entry whose start exceeds `y`. -/
def upperBound (start : Nat → Int) (y : Int) (low high : Nat) : Nat :=
  if h : low < high then
    let mid := low + (high - low) / 2
    if start mid ≤ y then upperBound start y (mid + 1) high
    else upperBound start y low mid
  else low
termination_by high - low

theorem upperBound_partition (start : Nat → Int) (y : Int) (n : Nat)
    (mono : ∀ i j, i < j → j < n → start i < start j) (low high : Nat)
    (order : low ≤ high) (inside : high ≤ n)
    (below : ∀ i, i < low → start i ≤ y) (above : ∀ i, high ≤ i → i < n → y < start i) :
    upperBound start y low high ≤ n ∧ (∀ i, i < upperBound start y low high → start i ≤ y) ∧
      (∀ i, upperBound start y low high ≤ i → i < n → y < start i) := by
  rw [upperBound]
  split
  · rename_i open_range
    have mid_low : low ≤ low + (high - low) / 2 := by omega
    have mid_high : low + (high - low) / 2 < high := by omega
    dsimp only
    split
    · rename_i fits
      refine upperBound_partition start y n mono _ high (by omega) inside ?_ above
      intro i hi
      by_cases at_mid : i = low + (high - low) / 2
      · rw [at_mid]; exact fits
      · have := mono i (low + (high - low) / 2) (by omega) (by omega)
        omega
    · rename_i over
      refine upperBound_partition start y n mono low _ mid_low (by omega) below ?_
      intro i hi hn
      by_cases at_mid : i = low + (high - low) / 2
      · rw [at_mid]; omega
      · have := mono (low + (high - low) / 2) i (by omega) hn
        omega
  · have closed : low = high := by omega
    exact ⟨by omega, below, fun i hi hn => above i (by omega) hn⟩
termination_by high - low

/-- The upper-bound search splits the sparse starts at `y`. -/
theorem Heightmap.upper_bound_partitions_starts (hm : Heightmap) (hwf : hm.Wf) (y : Int) :
    let r := upperBound hm.sparseStart y 0 hm.blocks.length
    r ≤ hm.blocks.length ∧ (∀ i, i < r → hm.sparseStart i ≤ y) ∧
      (∀ i, r ≤ i → i < hm.blocks.length → y < hm.sparseStart i) :=
  upperBound_partition hm.sparseStart y hm.blocks.length
    (fun i j hij hj => hm.sparse_start_mono hwf i j hij hj) 0 _ (Nat.zero_le _) (Nat.le_refl _)
    (fun _ h => absurd h (Nat.not_lt_zero _)) (fun _ h hn => absurd hn (Nat.not_lt.mpr h))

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
