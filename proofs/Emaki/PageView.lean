/-
  Emaki/PageView.lean: Formal specification for the PDF & Scanned-Page-Image Viewer core:
  - Scale-invariant page-normalized coordinates (`0..10000` fixed-point `[0.0, 1.0]`)
    guaranteeing highlights & selections map in-bounds at ANY card or zoomed page size
  - Freehand lasso selection with sentence-boundary expansion (`expandToSentence`)
  - Unified PageSource model for PDF pages and Scanned Page Images + optional Companion OCR.
-/

namespace Emaki.PageView

/-- Scale factor for normalized page coordinates (`10000 = 1.0`). -/
def normScale : Nat := 10000

/-- Normalized axis-aligned rectangle in `[0..10000] × [0..10000]`. -/
structure NormRect where
  x0 : Nat
  y0 : Nat
  x1 : Nat
  y1 : Nat
  deriving Repr, DecidableEq

def NormRect.Wf (r : NormRect) : Prop :=
  r.x0 ≤ r.x1 ∧ r.x1 ≤ normScale ∧ r.y0 ≤ r.y1 ∧ r.y1 ≤ normScale

/-- Strict positive-area normalized rectangle (rejects zero-width/zero-height crops & targets). -/
def NormRect.PosArea (r : NormRect) : Prop :=
  r.x0 < r.x1 ∧ r.x1 ≤ normScale ∧ r.y0 < r.y1 ∧ r.y1 ≤ normScale

/-- Pixel-space rectangle on a rendered page of dimensions `(pageW, pageH)`. -/
structure PxRect where
  x0 : Nat
  y0 : Nat
  x1 : Nat
  y1 : Nat
  deriving Repr, DecidableEq

/-- Ceiling division `(a * w + normScale - 1) / normScale` clamped to `w` so non-empty
    highlights never collapse to `0×0` pixels on small 120px photo-catalog cards. -/
def scaleCeil (a w : Nat) : Nat :=
  min w ((a * w + normScale - 1) / normScale)

/-- Project a normalized rectangle onto a rendered page of arbitrary size `(pageW, pageH)`:
    floors `(x0, y0)` and ceils `(x1, y1)` so non-empty highlights remain visible at card scale. -/
def NormRect.toPx (r : NormRect) (pageW pageH : Nat) : PxRect :=
  { x0 := (r.x0 * pageW) / normScale
  , y0 := (r.y0 * pageH) / normScale
  , x1 := scaleCeil r.x1 pageW
  , y1 := scaleCeil r.y1 pageH }

theorem div_le_scaleCeil {a b w : Nat} (hab : a ≤ b) (hb : b ≤ normScale) :
    (a * w) / normScale ≤ scaleCeil b w := by
  unfold scaleCeil
  have hle_w : (a * w) / normScale ≤ w := by
    have ha : a ≤ normScale := Nat.le_trans hab hb
    have hmul : a * w ≤ normScale * w := Nat.mul_le_mul_right w ha
    have hdiv := Nat.div_le_div_right (c := normScale) hmul
    have hpos : 0 < normScale := by decide
    rwa [Nat.mul_div_cancel_left w hpos] at hdiv
  have hle_ceil : (a * w) / normScale ≤ (b * w + normScale - 1) / normScale := by
    apply Nat.div_le_div_right
    have := Nat.mul_le_mul_right w hab
    have hpos : 1 ≤ normScale := by decide
    omega
  exact Nat.le_min.mpr ⟨hle_w, hle_ceil⟩

/-- Scale-invariance bounds theorem: projecting any well-formed normalized highlight/selection
    onto ANY card or zoomed page size `(pageW, pageH)` produces a valid in-bounds pixel rect. -/
theorem NormRect.toPx_in_bounds (r : NormRect) (pageW pageH : Nat) (hwf : r.Wf) :
    let p := r.toPx pageW pageH
    p.x0 ≤ p.x1 ∧ p.x1 ≤ pageW ∧ p.y0 ≤ p.y1 ∧ p.y1 ≤ pageH := by
  rcases hwf with ⟨hx, hx1, hy, hy1⟩
  dsimp only [NormRect.toPx]
  exact ⟨div_le_scaleCeil hx hx1, Nat.min_le_left _ _, div_le_scaleCeil hy hy1, Nat.min_le_left _ _⟩

theorem div_lt_scaleCeil {a b w : Nat} (hab : a < b) (hb : b ≤ normScale) (hw : 0 < w) :
    (a * w) / normScale < scaleCeil b w := by
  unfold scaleCeil
  have hpos : 0 < normScale := by decide
  have ha : a < normScale := Nat.lt_of_lt_of_le hab hb
  have hlt_w : (a * w) / normScale < w := by
    rw [Nat.div_lt_iff_lt_mul hpos]
    calc a * w < normScale * w := Nat.mul_lt_mul_of_pos_right ha hw
      _ = w * normScale := Nat.mul_comm _ _
  have hlt_ceil : (a * w) / normScale < (b * w + normScale - 1) / normScale := by
    have hmul : a * w + w ≤ b * w := by
      calc a * w + w = (a + 1) * w := by rw [Nat.succ_mul]
        _ ≤ b * w := Nat.mul_le_mul_right w hab
    have hq : (a * w) / normScale * normScale ≤ a * w := Nat.div_mul_le_self _ _
    have hbn : ((a * w) / normScale + 1) * normScale ≤ b * w + normScale - 1 := by
      rw [Nat.add_mul, Nat.one_mul]
      omega
    have hdiv := Nat.div_le_div_right (c := normScale) hbn
    rw [Nat.mul_div_cancel _ hpos] at hdiv
    omega
  exact Nat.lt_min.mpr ⟨hlt_w, hlt_ceil⟩

/-- Positive-area preservation: any positive-area highlight stays strictly >= 1×1 px
    on any positive-dimension card or page. -/
theorem NormRect.toPx_pos_area (r : NormRect) (pageW pageH : Nat)
    (hpos : r.PosArea) (hw : 0 < pageW) (hh : 0 < pageH) :
    let p := r.toPx pageW pageH
    p.x0 < p.x1 ∧ p.y0 < p.y1 := by
  rcases hpos with ⟨hx, hx1, hy, hy1⟩
  dsimp only [NormRect.toPx]
  exact ⟨div_lt_scaleCeil hx hx1 hw, div_lt_scaleCeil hy hy1 hh⟩

/-- Sentence terminator predicate supporting both Latin and Japanese punctuation. -/
def isSentenceEnd (c : Char) : Bool :=
  c == '.' || c == '!' || c == '?' || c == '。' || c == '！' || c == '？' || c == '\n'

/-- Scan backward from `idx` to find the start of the enclosing sentence (`≤ idx`). -/
def scanSentenceStart (chars : List Char) : Nat → Nat
  | 0     => 0
  | k + 1 =>
    match chars[k]? with
    | some c => if isSentenceEnd c then k + 1 else scanSentenceStart chars k
    | none   => scanSentenceStart chars k

theorem scanSentenceStart_le (chars : List Char) (k : Nat) :
    scanSentenceStart chars k ≤ k := by
  induction k with
  | zero => simp [scanSentenceStart]
  | succ m ih =>
    unfold scanSentenceStart
    cases chars[m]? with
    | none => dsimp only; omega
    | some c =>
      dsimp only
      split <;> omega

/-- Scan forward from `idx` (up to `fuel` steps) to include the end of the enclosing sentence. -/
def scanSentenceEnd (chars : List Char) (idx : Nat) : Nat → Nat
  | 0     => min idx chars.length
  | fuel + 1 =>
    match chars[idx]? with
    | none   => chars.length
    | some c =>
      if isSentenceEnd c then min (idx + 1) chars.length
      else scanSentenceEnd chars (idx + 1) fuel

theorem scanSentenceEnd_ge_and_le (chars : List Char) (idx fuel : Nat) (h : idx ≤ chars.length) :
    idx ≤ scanSentenceEnd chars idx fuel ∧ scanSentenceEnd chars idx fuel ≤ chars.length := by
  induction fuel generalizing idx with
  | zero =>
    simp [scanSentenceEnd]
    omega
  | succ m ih =>
    unfold scanSentenceEnd
    cases hget : chars[idx]? with
    | none =>
      dsimp only
      exact ⟨h, Nat.le_refl _⟩
    | some c =>
      dsimp only
      by_cases hlt : idx < chars.length
      · split
        · omega
        · have ⟨h1, h2⟩ := ih (idx + 1) (by omega)
          omega
      · have hnone : chars[idx]? = none := List.getElem?_eq_none (by omega)
        rw [hnone] at hget
        cases hget

/-- Expand a partial lasso/drag selection `[selFrom, selTo)` to the full enclosing sentence(s).
    For non-empty spans (`f < t`), forward scanning starts at `t - 1` so selecting `"One."`
    (`[0, 4)` in `"One. Two."`) stays `[0, 4)` rather than spilling into `"Two."`. -/
def expandToSentence (chars : List Char) (selFrom selTo : Nat) : Nat × Nat :=
  let f := min selFrom chars.length
  let t := min (max f selTo) chars.length
  let expFrom := scanSentenceStart chars f
  let expTo :=
    if f < t then
      let endIdx := t - 1
      max t (scanSentenceEnd chars endIdx (chars.length - endIdx))
    else
      scanSentenceEnd chars t (chars.length - t)
  (expFrom, expTo)

/-- Concrete regression test from Codex review: selecting `"One."` (`[0, 4)`) in `"One. Two."`
    does NOT spill into `"Two."`. -/
theorem expandToSentence_exact_sentence :
    expandToSentence "One. Two.".toList 0 4 = (0, 4) := by
  decide

/-- Sentence expansion always contains the original selection and stays within `chars.length`. -/
theorem expandToSentence_contains (chars : List Char) (selFrom selTo : Nat)
    (hft : selFrom ≤ selTo) (htl : selTo ≤ chars.length) :
    let res := expandToSentence chars selFrom selTo
    res.1 ≤ selFrom ∧ selTo ≤ res.2 ∧ res.2 ≤ chars.length := by
  unfold expandToSentence
  have hf : min selFrom chars.length = selFrom := Nat.min_eq_left (by omega)
  have ht : min (max selFrom selTo) chars.length = selTo := by omega
  dsimp only
  rw [hf, ht]
  have hstart := scanSentenceStart_le chars selFrom
  by_cases hlt : selFrom < selTo
  · simp only [hlt, ↓reduceIte]
    have ⟨_, hend2⟩ := scanSentenceEnd_ge_and_le chars (selTo - 1) (chars.length - (selTo - 1)) (by omega)
    refine ⟨hstart, Nat.le_max_left _ _, Nat.max_le.mpr ⟨htl, hend2⟩⟩
  · simp only [hlt, ↓reduceIte]
    have ⟨hend1, hend2⟩ := scanSentenceEnd_ge_and_le chars selTo (chars.length - selTo) htl
    exact ⟨hstart, hend1, hend2⟩

/-- Unified page kind: vector PDF page OR scanned page image with optional companion OCR layer. -/
inductive PageSourceKind where
  | pdf
  | scannedImage (hasCompanionOcr : Bool)
  deriving Repr, DecidableEq

/-- Whether text selection & sentence expansion are available on a page. -/
def PageSourceKind.supportsTextSelection : PageSourceKind → Bool
  | .pdf                  => true
  | .scannedImage hasOcr  => hasOcr

theorem scanned_without_ocr_no_text_selection :
    (PageSourceKind.scannedImage false).supportsTextSelection = false := rfl

theorem scanned_with_ocr_enables_text_selection :
    (PageSourceKind.scannedImage true).supportsTextSelection = true := rfl

end Emaki.PageView
