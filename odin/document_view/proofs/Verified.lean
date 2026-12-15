/-
  odin/document_view proofs: the integer decisions behind entry layout, block membership,
  block-local ranges and scroll-anchor line choice.

  Each definition mirrors one private production helper of odin/document_view/model.odin:

  * `extendOk`, `extStart`, `extEnd`, `extCount` - `extend_extent`: place the next entry after
    `cursor` bytes and `lines` cumulative lines. `sep` is 1 when an entry precedes it (the
    separator LF belongs to neither content range) and 0 otherwise;
  * `lineIn`      - `line_in_entry`: membership by guarded subtraction;
  * `localize`    - `localize`: block-local offsets of an absolute `[a, b)` inside `[s, e]`;
  * `anchorKind`, `anchorLine` - `decide_anchor_line`: bottom, no lines, surviving entry with a
    clamped relative line, absent entry with a clamped absolute line, or overflow detected before
    the addition.

  Inputs are the Nat values the production code uses after its own sign checks; `limit` is the
  checked bound (max(int) in production).

  NOT proved here and covered by native tests, the Oracle vector comparison and the Quint replay:
  UTF-8 scalar boundaries, the binary searches, the f32 bottom threshold and heights, allocator
  behaviour, publication order and the controller.
-/

namespace Emaki.DocumentView

/-- One checked entry extension succeeds exactly when the separator, the content end and the line
    end all fit the bound. -/
def extendOk (cursor lines sep len lf limit : Nat) : Bool :=
  decide (cursor + sep + len ≤ limit ∧ 1 + lf ≤ limit ∧ lines + (1 + lf) ≤ limit)

def extStart (cursor sep : Nat) : Nat := cursor + sep
def extEnd (cursor sep len : Nat) : Nat := cursor + sep + len
def extCount (lf : Nat) : Nat := 1 + lf

theorem extendOk_iff (cursor lines sep len lf limit : Nat) :
    extendOk cursor lines sep len lf limit = true ↔
      (cursor + sep + len ≤ limit ∧ 1 + lf ≤ limit ∧ lines + (1 + lf) ≤ limit) := by
  unfold extendOk
  rw [decide_eq_true_iff]

/-- The separator step alone: it must fit before the content is considered. -/
theorem extend_separator_fits (cursor lines sep len lf limit : Nat)
    (h : extendOk cursor lines sep len lf limit = true) : cursor + sep ≤ limit := by
  rw [extendOk_iff] at h
  omega

theorem extend_count_pos (lf : Nat) : 1 ≤ extCount lf := by
  unfold extCount
  omega

theorem extend_end_ge_start (cursor sep len : Nat) : extStart cursor sep ≤ extEnd cursor sep len := by
  unfold extStart extEnd
  omega

theorem extend_content_length (cursor sep len : Nat) : extEnd cursor sep len - extStart cursor sep = len := by
  unfold extStart extEnd
  omega

/-- Adjacent entries own disjoint line intervals that cover the cumulative count: the next entry
    starts exactly where this one ends. -/
theorem extend_lines_contiguous (first lf : Nat) : first + extCount lf = first + (1 + lf) := by
  simp [extCount]

/-- The next entry's content starts after the previous end plus exactly one separator. -/
theorem extend_next_start (cursor sep len : Nat) :
    extStart (extEnd cursor sep len) 1 = extEnd cursor sep len + 1 := by
  simp [extStart]

def lineIn (line first count : Nat) : Bool :=
  decide (first ≤ line ∧ line - first < count)

theorem lineIn_iff (line first count : Nat) :
    lineIn line first count = true ↔ (first ≤ line ∧ line < first + count) := by
  unfold lineIn
  rw [decide_eq_true_iff]
  omega

theorem last_line_in_entry (first count : Nat) (h : 0 < count) :
    lineIn (first + (count - 1)) first count = true := by
  rw [lineIn_iff]
  omega

/-- Two intervals [f1, f1+c1) and [f1+c1, f1+c1+c2) never share a line. -/
theorem adjacent_lines_disjoint (line f1 c1 c2 : Nat)
    (h1 : lineIn line f1 c1 = true) : lineIn line (f1 + c1) c2 = false := by
  rw [lineIn_iff] at h1
  unfold lineIn
  rw [decide_eq_false_iff_not]
  omega

def localize (a b s e : Nat) : Option (Nat × Nat) :=
  if s ≤ a ∧ a ≤ b ∧ b ≤ e then some (a - s, b - s) else none

theorem localize_some_iff (a b s e : Nat) :
    (localize a b s e).isSome = true ↔ (s ≤ a ∧ a ≤ b ∧ b ≤ e) := by
  unfold localize
  split <;> simp_all

theorem localize_reconstruct (a b s e la lb : Nat) (h : localize a b s e = some (la, lb)) :
    la + s = a ∧ lb + s = b ∧ lb ≤ e - s := by
  unfold localize at h
  split at h
  · simp at h
    omega
  · simp at h

inductive AKind where
  | bottom
  | noLines
  | entry
  | absolute
  | overflow
  deriving DecidableEq, Repr

def u64max : Nat := 18446744073709551615

def anchorKind (bottom hasEntry : Bool) (first count rel docLines : Nat) : AKind :=
  if bottom = true then .bottom
  else if docLines = 0 then .noLines
  else if hasEntry = true ∧ 0 < count then
    (if u64max < first + min rel (count - 1) then .overflow else .entry)
  else .absolute

def anchorLine (absLine first count rel docLines : Nat) (k : AKind) : Nat :=
  match k with
  | .entry => min (first + min rel (count - 1)) (docLines - 1)
  | .absolute => min absLine (docLines - 1)
  | _ => 0

theorem anchorKind_bottom (hasEntry : Bool) (first count rel docLines : Nat) :
    anchorKind true hasEntry first count rel docLines = .bottom := by
  simp [anchorKind]

theorem anchorKind_noLines (hasEntry : Bool) (first count rel docLines : Nat) (hd : docLines = 0) :
    anchorKind false hasEntry first count rel docLines = .noLines := by
  simp [anchorKind, hd]

theorem anchorKind_entry (first count rel docLines : Nat) (hd : docLines ≠ 0) (hc : 0 < count)
    (hno : ¬ u64max < first + min rel (count - 1)) :
    anchorKind false true first count rel docLines = .entry := by
  simp [anchorKind, hd, hc, hno]

theorem anchorKind_overflow (first count rel docLines : Nat) (hd : docLines ≠ 0) (hc : 0 < count)
    (hov : u64max < first + min rel (count - 1)) :
    anchorKind false true first count rel docLines = .overflow := by
  simp [anchorKind, hd, hc, hov]

theorem anchorKind_absolute_noEntry (first count rel docLines : Nat) (hd : docLines ≠ 0) :
    anchorKind false false first count rel docLines = .absolute := by
  simp [anchorKind, hd]

theorem anchorKind_absolute_emptyEntry (first rel docLines : Nat) (hd : docLines ≠ 0) :
    anchorKind false true first 0 rel docLines = .absolute := by
  simp [anchorKind, hd]

/-- A surviving entry's line is clamped to the last document line. -/
theorem anchor_entry_in_document (absLine first count rel docLines : Nat) (hd : 0 < docLines) :
    anchorLine absLine first count rel docLines .entry < docLines := by
  simp only [anchorLine]
  omega

theorem anchor_absolute_in_document (absLine first count rel docLines : Nat) (hd : 0 < docLines) :
    anchorLine absLine first count rel docLines .absolute < docLines := by
  simp only [anchorLine]
  omega

/-- When the entry's line fits the document, the chosen line lies inside the entry with the
    relative line clamped to `count - 1`. -/
theorem anchor_entry_inside_entry (absLine first count rel docLines : Nat) (hc : 0 < count)
    (hfit : first + (count - 1) < docLines) :
    first ≤ anchorLine absLine first count rel docLines .entry ∧
      anchorLine absLine first count rel docLines .entry < first + count := by
  simp only [anchorLine]
  omega

/-- An absent entry's absolute line is only clamped. -/
theorem anchor_absolute_exact (absLine first count rel docLines : Nat) (h : absLine < docLines) :
    anchorLine absLine first count rel docLines .absolute = absLine := by
  simp only [anchorLine]
  omega

end Emaki.DocumentView
