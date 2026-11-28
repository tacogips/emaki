/-
  Emaki/Decor.lean: Formal specification of decorations (marks, line formats),
  edit mapping, and plain/rich precedence resolution (`src/decor/*`, README §Decorations).
-/

import Emaki.Doc

namespace Emaki.Decor

open Emaki.Doc

/-- RGBA color with 8-bit channels (0..255). -/
structure Rgba where
  r : UInt8
  g : UInt8
  b : UInt8
  a : UInt8
  deriving Repr, DecidableEq

inductive FontWeight where
  | normal
  | bold
  deriving Repr, DecidableEq

inductive FontStyle where
  | normal
  | italic
  deriving Repr, DecidableEq

/-- A static mark over `[fromPos, toPos)`. -/
structure Mark where
  fromPos     : Nat
  toPos       : Nat
  hasMinWidth : Bool
  color       : Option Rgba
  background  : Option Rgba
  fontWeight  : Option FontWeight
  fontStyle   : Option FontStyle
  opacity     : Nat  -- 0..1000 fixed-point (1000 = 1.0)
  deriving Repr, DecidableEq

def Mark.Wf (m : Mark) (len : Nat) : Prop :=
  m.fromPos ≤ m.toPos ∧ m.toPos ≤ len ∧ m.opacity ≤ 1000

/-- Map a mark through an edit (`src/decor/marks.ts`):
    `from` maps with `.after` (+1), `to` maps with `.before` (-1).
    Drops collapsed marks unless `hasMinWidth` is true. -/
def mapMark (e : Edit) (m : Mark) : Option Mark :=
  let from' := mapPos e .after m.fromPos
  let to'   := mapPos e .before m.toPos
  if from' ≥ to' && !m.hasMinWidth then
    none
  else
    some { m with fromPos := from', toPos := max from' to' }

theorem mapMark_wf (doc : List Char) (e : Edit) (m m' : Mark)
    (he : e.Wf doc.length) (hm : m.Wf doc.length)
    (hmap : mapMark e m = some m') :
    m'.Wf (applyEdit doc e).length := by
  rcases hm with ⟨h1, h2, hop⟩
  dsimp only [mapMark] at hmap
  split at hmap
  · cases hmap
  · injection hmap with heq
    subst heq
    refine ⟨Nat.le_max_left _ _, ?_, hop⟩
    have hf := mapPos_le_newLen doc e .after m.fromPos he (by omega)
    have ht := mapPos_le_newLen doc e .before m.toPos he h2
    exact Nat.max_le.mpr ⟨hf, ht⟩

/-- Line format anchored at a document offset (`src/decor/line-formats.ts`). -/
structure LineFormat where
  pos        : Nat
  color      : Option Rgba
  background : Option Rgba
  fontWeight : Option FontWeight
  fontStyle  : Option FontStyle
  opacity    : Nat  -- 0..1000
  deriving Repr, DecidableEq

/-- Precedence helper: later (higher-priority) `some` overrides earlier value. -/
def overrideOpt {α : Type} (base top : Option α) : Option α :=
  match top with
  | some v => some v
  | none   => base

/-- Plain-mode text color precedence: `default < syntax < line < mark`. -/
def resolvePlainColor (defaultColor syntaxColor lineColor markColor : Option Rgba) : Option Rgba :=
  overrideOpt (overrideOpt (overrideOpt defaultColor syntaxColor) lineColor) markColor

/-- Rich-mode text color precedence:
    `default < syntax < blockText < inline < line < mark`. -/
def resolveRichColor
    (defaultColor syntaxColor blockTextColor inlineColor lineColor markColor : Option Rgba) :
    Option Rgba :=
  overrideOpt
    (overrideOpt
      (overrideOpt
        (overrideOpt (overrideOpt defaultColor syntaxColor) blockTextColor)
        inlineColor)
      lineColor)
    markColor

/-- Plain-mode font weight precedence: `default < line < mark`. -/
def resolvePlainFontWeight (defaultW lineW markW : Option FontWeight) : Option FontWeight :=
  overrideOpt (overrideOpt defaultW lineW) markW

theorem resolvePlainColor_mark_wins (d s l : Option Rgba) (c : Rgba) :
    resolvePlainColor d s l (some c) = some c := rfl

theorem resolvePlainColor_line_over_syntax (d s : Option Rgba) (c : Rgba) :
    resolvePlainColor d s (some c) none = some c := rfl

theorem resolvePlainColor_syntax_over_default (d : Option Rgba) (c : Rgba) :
    resolvePlainColor d (some c) none none = some c := rfl

theorem resolveRichColor_mark_wins (d s b i l : Option Rgba) (c : Rgba) :
    resolveRichColor d s b i l (some c) = some c := rfl

theorem resolveRichColor_inline_over_block (d s b : Option Rgba) (c : Rgba) :
    resolveRichColor d s b (some c) none none = some c := rfl

/-- Fixed-point opacity multiplication (0..1000). -/
def combineOpacity (a b : Nat) : Nat :=
  (a * b) / 1000

theorem combineOpacity_le (a b : Nat) (ha : a ≤ 1000) (hb : b ≤ 1000) :
    combineOpacity a b ≤ 1000 := by
  unfold combineOpacity
  have hmul : a * b ≤ 1000 * 1000 := Nat.mul_le_mul ha hb
  omega

theorem combineOpacity_comm (a b : Nat) :
    combineOpacity a b = combineOpacity b a := by
  simp [combineOpacity, Nat.mul_comm]

theorem combineOpacity_one (a : Nat) :
    combineOpacity a 1000 = a := by
  simp [combineOpacity]

end Emaki.Decor
