/-
  Emaki/Rich.lean: Formal specification of Emaki rich text mode:
  inline styles, block layout, embedded media elements (Image, Video, DrawingCanvas)
  at U+FFFC placeholders, measurement bounds, edit mapping, and JSON round-trip.
-/

import Emaki.Doc
import Emaki.Decor
import Emaki.PageView

namespace Emaki.Rich

open Emaki.Doc
open Emaki.Decor
open Emaki.PageView

/-- Placeholder character U+FFFC for embedded rich elements. -/
def objectReplacementChar : Char := Char.ofNat 0xFFFC

/-- Display mode for an embedded element (`README.md` §emaki/rich). -/
inductive ElementDisplay where
  | inline
  | block
  deriving Repr, DecidableEq

/-- Initial display mode when embedding a multi-page PDF book inside a document/Markdown view. -/
inductive PdfEmbedView where
  | reader
  | catalog
  deriving Repr, DecidableEq

/-- Page selection for embedded PDFs (1-based inclusive page numbers). -/
inductive PdfPageSpec where
  | single (page : Nat)
  | range  (fromPage toPage : Nat)
  | all
  deriving Repr, DecidableEq

def PdfPageSpec.Wf : PdfPageSpec → Prop
  | .single p     => 1 ≤ p
  | .range lo hi  => 1 ≤ lo ∧ lo ≤ hi
  | .all          => True

def clampPdfPageSpec : PdfPageSpec → PdfPageSpec
  | .single p     => .single (max 1 p)
  | .range lo hi  =>
    let lo' := max 1 lo
    .range lo' (max lo' hi)
  | .all          => .all

theorem clampPdfPageSpec_wf (spec : PdfPageSpec) : (clampPdfPageSpec spec).Wf := by
  cases spec with
  | single p => unfold clampPdfPageSpec PdfPageSpec.Wf; omega
  | range lo hi => unfold clampPdfPageSpec PdfPageSpec.Wf; dsimp only; omega
  | all => trivial

/-- Kind of embedded rich media/interactive element. -/
inductive MediaKind where
  | image   (src : String) (alt : String)
  | video   (src : String) (poster : Option String) (durationMs : Nat)
  | canvas  (canvasId : Nat)
  | pdfPage (src : String) (page : Nat) (crop : Option NormRect)
  | pdfBook (src : String) (pages : PdfPageSpec) (view : PdfEmbedView)
  deriving Repr, DecidableEq

/-- Well-formedness of embedded media payloads (e.g. 1-based PDF pages, positive-area crop). -/
def MediaKind.Wf : MediaKind → Prop
  | .image _ _           => True
  | .video _ _ _         => True
  | .canvas _            => True
  | .pdfPage _ page crop =>
    1 ≤ page ∧ match crop with | some r => r.PosArea | none => True
  | .pdfBook _ pages _   => pages.Wf

/-- Measurement bounds for an embedded element (`README.md` §emaki/rich):
    `0 < width ≤ 4000`, `0 < height ≤ 10000`, `ascent ≤ height`. -/
structure ElementMetrics where
  width  : Nat
  height : Nat
  ascent : Nat
  deriving Repr, DecidableEq

def ElementMetrics.Wf (m : ElementMetrics) : Prop :=
  0 < m.width ∧ m.width ≤ 4000 ∧
  0 < m.height ∧ m.height ≤ 10000 ∧
  m.ascent ≤ m.height

def clampMetrics (w h a : Nat) : ElementMetrics :=
  let w' := max 1 (min w 4000)
  let h' := max 1 (min h 10000)
  let a' := min a h'
  { width := w', height := h', ascent := a' }

theorem clampMetrics_wf (w h a : Nat) : (clampMetrics w h a).Wf := by
  unfold clampMetrics ElementMetrics.Wf
  dsimp only
  omega

/-- Inline rich style span over `[fromPos, toPos)`. -/
structure RichSpan where
  fromPos   : Nat
  toPos     : Nat
  inclusive : Bool
  bold      : Option Bool
  italic    : Option Bool
  underline : Option Bool
  strike    : Option Bool
  fontSize  : Option Nat  -- clamped to 1..400
  color     : Option Rgba
  highlight : Option Rgba
  deriving Repr, DecidableEq

def clampFontSize (sz : Nat) : Nat := max 1 (min sz 400)

theorem clampFontSize_bounds (sz : Nat) :
    1 ≤ clampFontSize sz ∧ clampFontSize sz ≤ 400 := by
  unfold clampFontSize; omega

def RichSpan.Wf (s : RichSpan) (docLen : Nat) : Prop :=
  s.fromPos ≤ s.toPos ∧ s.toPos ≤ docLen ∧
  match s.fontSize with
  | some sz => 1 ≤ sz ∧ sz ≤ 400
  | none    => True

/-- Map a rich inline span through an edit.
    Inclusive spans expand at their right boundary (`Assoc.after`), non-inclusive shrink (`Assoc.before`). -/
def mapRichSpan (e : Edit) (s : RichSpan) : Option RichSpan :=
  let from' := mapPos e .after s.fromPos
  let to'   := mapPos e (if s.inclusive then .after else .before) s.toPos
  if from' ≥ to' then none
  else some { s with fromPos := from', toPos := to' }

theorem mapRichSpan_wf (doc : List Char) (e : Edit) (s s' : RichSpan)
    (he : e.Wf doc.length) (hs : s.Wf doc.length)
    (hmap : mapRichSpan e s = some s') :
    s'.Wf (applyEdit doc e).length := by
  rcases hs with ⟨h1, h2, hfs⟩
  dsimp only [mapRichSpan] at hmap
  by_cases hge : mapPos e .after s.fromPos ≥ mapPos e (if s.inclusive then .after else .before) s.toPos
  · simp [hge] at hmap
  · simp [hge] at hmap
    subst hmap
    unfold RichSpan.Wf
    dsimp only
    refine ⟨by omega, ?_, hfs⟩
    exact mapPos_le_newLen doc e (if s.inclusive then .after else .before) s.toPos he h2

/-- Block text alignment. -/
inductive BlockAlign where
  | left
  | center
  | right
  | justify
  deriving Repr, DecidableEq

/-- Block layout attributes (`README.md` §emaki/rich). -/
structure BlockLayout where
  align       : BlockAlign
  indent      : Nat  -- 0..4000
  spaceBefore : Nat  -- 0..4000
  spaceAfter  : Nat  -- 0..4000
  headingLevel : Nat -- 0 = paragraph, 1..6 = heading
  deriving Repr, DecidableEq

def clampBlockSpacing (v : Nat) : Nat := min v 4000

theorem clampBlockSpacing_le (v : Nat) : clampBlockSpacing v ≤ 4000 :=
  Nat.min_le_right _ _

def BlockLayout.Wf (b : BlockLayout) : Prop :=
  b.indent ≤ 4000 ∧ b.spaceBefore ≤ 4000 ∧ b.spaceAfter ≤ 4000 ∧ b.headingLevel ≤ 6

def clampBlockLayout (b : BlockLayout) : BlockLayout :=
  { align := b.align
  , indent := min b.indent 4000
  , spaceBefore := min b.spaceBefore 4000
  , spaceAfter := min b.spaceAfter 4000
  , headingLevel := min b.headingLevel 6 }

theorem clampBlockLayout_wf (b : BlockLayout) : (clampBlockLayout b).Wf := by
  unfold clampBlockLayout BlockLayout.Wf
  dsimp only
  omega

/-- Explicit `Option Bool` override: higher-priority explicit `false` overrides inherited `true`. -/
def resolveOptBool (inherited override : Option Bool) : Option Bool :=
  match override with
  | some v => some v
  | none   => inherited

theorem resolveOptBool_explicit_false (inherited : Option Bool) :
    resolveOptBool inherited (some false) = some false := rfl

/-- Embedded rich element anchored at a U+FFFC offset in the document. -/
structure RichElement where
  id      : Nat
  pos     : Nat
  display : ElementDisplay
  media   : MediaKind
  metrics : ElementMetrics
  deriving Repr, DecidableEq

def RichElement.Wf (el : RichElement) (docLen : Nat) : Prop :=
  el.pos < docLen ∧ el.metrics.Wf ∧ el.media.Wf

/-- Document-level invariant (`src/rich/store.ts:251`):
    every rich element is well-formed, anchored at a U+FFFC placeholder,
    and all element IDs and anchor positions are pairwise unique. -/
def RichDocWf (doc : List Char) (elements : List RichElement) : Prop :=
  (∀ el ∈ elements, el.Wf doc.length ∧ doc[el.pos]? = some objectReplacementChar) ∧
  (elements.map (·.id)).Nodup ∧
  (elements.map (·.pos)).Nodup

/-- Map an embedded element anchor through an edit; dropped if its placeholder offset is deleted. -/
def mapRichElement (e : Edit) (el : RichElement) : Option RichElement :=
  if e.fromPos ≤ el.pos ∧ el.pos < e.toPos then
    none
  else
    some { el with pos := mapPos e .after el.pos }

theorem mapRichElement_wf (doc : List Char) (e : Edit) (el el' : RichElement)
    (he : e.Wf doc.length) (hel : el.Wf doc.length)
    (hmap : mapRichElement e el = some el') :
    el'.Wf (applyEdit doc e).length := by
  rcases hel with ⟨hpos, hm, hmed⟩
  rcases he with ⟨hft, htl⟩
  dsimp only [mapRichElement] at hmap
  split at hmap
  · cases hmap
  · next hnot =>
    injection hmap with heq
    subst heq
    refine ⟨?_, hm, hmed⟩
    rw [applyEdit_length doc e ⟨hft, htl⟩]
    dsimp only [mapPos]
    repeat (split <;> try omega)

/-- Appending a placeholder cannot move an existing well-formed anchor. -/
theorem mapRichElement_append (n : Nat) (el : RichElement) (h : el.pos < n) :
    mapRichElement ⟨n, n, [objectReplacementChar]⟩ el = some el := by
  simp [mapRichElement, mapPos, h, Nat.not_le.mpr h]

/-- Only a nonempty span inclusive at the old end absorbs the placeholder.
    Positions here count characters. The Rust implementation counts UTF-8 bytes. -/
theorem mapRichSpan_append (n : Nat) (s : RichSpan)
    (hne : s.fromPos < s.toPos) (hend : s.toPos ≤ n) :
    mapRichSpan ⟨n, n, [objectReplacementChar]⟩ s =
      some (if s.inclusive && s.toPos == n then { s with toPos := n + 1 } else s) := by
  have hf : s.fromPos < n := by omega
  have hn : ¬ s.fromPos ≥ s.toPos := by omega
  rcases Nat.lt_or_eq_of_le hend with ht | ht
  · simp [mapRichSpan, mapPos, hf, ht, hn, Nat.ne_of_lt ht]
  · have hfn : ¬ s.fromPos ≥ n := by omega
    have hfn' : ¬ s.fromPos ≥ n + 1 := by omega
    cases hi : s.inclusive <;> simp [mapRichSpan, mapPos, hf, ht, hi, hfn, hfn']
    rw [← hi, ← ht]

end Emaki.Rich
