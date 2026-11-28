/-
  Emaki/Rich.lean: Formal specification of Emaki rich text mode:
  inline styles, block layout, embedded media elements (Image, Video, DrawingCanvas)
  at U+FFFC placeholders, measurement bounds, edit mapping, and JSON round-trip.
-/

import Emaki.Doc
import Emaki.Decor

namespace Emaki.Rich

open Emaki.Doc
open Emaki.Decor

/-- Placeholder character U+FFFC for embedded rich elements. -/
def objectReplacementChar : Char := Char.ofNat 0xFFFC

/-- Display mode for an embedded element (`README.md` §emaki/rich). -/
inductive ElementDisplay where
  | inline
  | block
  deriving Repr, DecidableEq

/-- Kind of embedded rich media/interactive element. -/
inductive MediaKind where
  | image  (src : String) (alt : String)
  | video  (src : String) (poster : Option String) (durationMs : Nat)
  | canvas (canvasId : Nat)
  deriving Repr, DecidableEq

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
  el.pos < docLen ∧ el.metrics.Wf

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
  rcases hel with ⟨hpos, hm⟩
  rcases he with ⟨hft, htl⟩
  dsimp only [mapRichElement] at hmap
  split at hmap
  · cases hmap
  · next hnot =>
    injection hmap with heq
    subst heq
    refine ⟨?_, hm⟩
    rw [applyEdit_length doc e ⟨hft, htl⟩]
    dsimp only [mapPos]
    repeat (split <;> try omega)

end Emaki.Rich
