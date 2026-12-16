/-
  Mapping.lean: the resolved-style to Gekko-ink mapping `row_ink` of
  odin/terminal/view/ink.odin as a total function, with an independent specification.

  Model.  A resolved style is (hidden, bold, italic, rgb) where rgb is an opaque payload
  `Nat` triple standing for the three color channels, and `isFg` says whether the triple
  equals the theme foreground. Input alpha is ignored by the production procedure, so the
  model has none. The output is (rgb, alpha, flags, omit) with alpha in {0, 1}.
  Gekko flag bits: Oblique = 1, Bold = 2 (distinct from terminal attribute bits).

  Proved for arbitrary payloads, no admit, no sorry, no new axiom:
    rgb survives; alpha = 0 iff hidden; Bold iff visible and bold; Oblique iff visible and
    italic; no other bit occurs; the four visible cases; omission iff the result is plain FG.

  Limits (stated, not hidden). This proves the mapping only. Color resolution (`pen_style`),
  Unicode projection, f32 arithmetic, Gekko shaping, pixels and native lifetimes are covered
  by executable tests and the vector comparison in `Oracle.lean`, which samples the Odin
  implementation and does not prove it.
-/

namespace Mapping

structure Style where
  hidden : Bool
  bold   : Bool
  italic : Bool
  rgb    : Nat × Nat × Nat
  isFg   : Bool
  deriving Repr

structure Ink where
  rgb   : Nat × Nat × Nat
  alpha : Nat
  flags : Nat
  skip  : Bool
  deriving Repr

def oblique : Nat := 1
def boldBit : Nat := 2

def visFlags (s : Style) : Nat :=
  (if s.italic then oblique else 0) + (if s.bold then boldBit else 0)

def flagsOf (s : Style) : Nat := if s.hidden then 0 else visFlags s

def alphaOf (s : Style) : Nat := if s.hidden then 0 else 1

/-- The production mapping: copy rgb, hide or show, derive flags, decide omission. -/
def rowInk (s : Style) : Ink :=
  { rgb := s.rgb
    alpha := alphaOf s
    flags := flagsOf s
    skip := s.isFg && alphaOf s == 1 && flagsOf s == 0 }

/-- Specification predicates, written without reference to `rowInk`'s definition path. -/
def hasOblique (f : Nat) : Bool := f % 2 == 1
def hasBold (f : Nat) : Bool := (f / 2) % 2 == 1

theorem rgb_survives (s : Style) : (rowInk s).rgb = s.rgb := rfl

theorem alpha_zero_iff_hidden (s : Style) :
    (rowInk s).alpha = 0 ↔ s.hidden = true := by
  cases h : s.hidden <;> simp [rowInk, alphaOf, h]

theorem alpha_is_binary (s : Style) : (rowInk s).alpha = 0 ∨ (rowInk s).alpha = 1 := by
  cases h : s.hidden <;> simp [rowInk, alphaOf, h]

theorem bold_iff_visible_and_bold (s : Style) :
    hasBold (rowInk s).flags = (!s.hidden && s.bold) := by
  cases hh : s.hidden <;> cases hb : s.bold <;> cases hi : s.italic <;>
    simp [rowInk, flagsOf, visFlags, hasBold, oblique, boldBit, hh, hb, hi]

/-- The slant theorem: Oblique is present exactly when the style is visible and italic. -/
theorem oblique_iff_visible_and_italic (s : Style) :
    hasOblique (rowInk s).flags = (!s.hidden && s.italic) := by
  cases hh : s.hidden <;> cases hb : s.bold <;> cases hi : s.italic <;>
    simp [rowInk, flagsOf, visFlags, hasOblique, oblique, boldBit, hh, hb, hi]

theorem no_other_bits (s : Style) : (rowInk s).flags < 4 := by
  cases hh : s.hidden <;> cases hb : s.bold <;> cases hi : s.italic <;>
    simp [rowInk, flagsOf, visFlags, oblique, boldBit, hh, hb, hi]

theorem hidden_has_no_flags (s : Style) (h : s.hidden = true) : (rowInk s).flags = 0 := by
  simp [rowInk, flagsOf, h]

theorem visible_plain (s : Style) (h : s.hidden = false) (b : s.bold = false) (i : s.italic = false) :
    (rowInk s).flags = 0 := by
  simp [rowInk, flagsOf, visFlags, h, b, i]

theorem visible_bold (s : Style) (h : s.hidden = false) (b : s.bold = true) (i : s.italic = false) :
    (rowInk s).flags = boldBit := by
  simp [rowInk, flagsOf, visFlags, h, b, i]

theorem visible_italic (s : Style) (h : s.hidden = false) (b : s.bold = false) (i : s.italic = true) :
    (rowInk s).flags = oblique := by
  simp [rowInk, flagsOf, visFlags, h, b, i]

theorem visible_both (s : Style) (h : s.hidden = false) (b : s.bold = true) (i : s.italic = true) :
    (rowInk s).flags = oblique + boldBit := by
  simp [rowInk, flagsOf, visFlags, h, b, i, oblique, boldBit]

theorem skip_iff_plain_fg (s : Style) :
    (rowInk s).skip = true ↔ (s.isFg = true ∧ s.hidden = false ∧ s.bold = false ∧ s.italic = false) := by
  cases hh : s.hidden <;> cases hb : s.bold <;> cases hi : s.italic <;> cases hf : s.isFg <;>
    simp [rowInk, flagsOf, visFlags, alphaOf, oblique, boldBit, hh, hb, hi, hf]

end Mapping
