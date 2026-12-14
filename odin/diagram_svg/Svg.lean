/-
  Svg.lean: exact models of the two byte-level and geometric invariants of
  `odin/diagram_svg/svg.odin` / `xml.odin`.

  1. XML escaping. `escape` maps the five markup characters to the complete predefined
     entities and every other code point to itself. It distributes over concatenation, emits no
     raw `<`, `>`, `"` or `'`, and each special character becomes exactly its entity.
     Odin's `put_escaped` is the run-copying form of the same function.
  2. The viewBox fold. The optional rectangle after each item is the union of every
     contributed (already stroke-expanded) rectangle; the result encloses all of them, an empty
     scene falls back to the origin, and nonnegative padding keeps the enclosure.

  3. Well-ordered rectangles: every contribution has min <= max, so the fold and the padded
     result do too (printed width and height are never negative).
  4. The halfway rule of the shortest-digit formatter: Rust rounds an exact tie up, half-even
     formatters only when the last digit is odd, and the two differ only on exact ties with an
     even last digit (number.odin implements the Rust rule).

  Scope. Statements are about `List Nat` code points, `Nat` digit arithmetic and unbounded `Int`
  coordinates, i.e. exact arithmetic with the original operation order. NOT covered here (tested
  natively and against Rust instead): UTF-8 decoding and the XML Char range, f64 rounding and
  the digit search itself, flattening, routing, sorting, allocation and ownership.

  No `sorry`, no `axiom`.
-/

namespace Emaki.DiagramSvg

/-! ## Escaping -/

def entAmp : List Nat := [38, 97, 109, 112, 59] -- &amp;
def entLt : List Nat := [38, 108, 116, 59] -- &lt;
def entGt : List Nat := [38, 103, 116, 59] -- &gt;
def entQuot : List Nat := [38, 113, 117, 111, 116, 59] -- &quot;
def entApos : List Nat := [38, 97, 112, 111, 115, 59] -- &apos;

/-- Escape one code point: & < > " ' in that order of test. -/
def escapeCp (a : Nat) : List Nat :=
  if a = 38 then entAmp
  else if a = 60 then entLt
  else if a = 62 then entGt
  else if a = 34 then entQuot
  else if a = 39 then entApos
  else [a]

def escape (s : List Nat) : List Nat := s.flatMap escapeCp

theorem escape_nil : escape [] = [] := by
  simp [escape]

theorem escape_cons (a : Nat) (s : List Nat) :
    escape (a :: s) = escapeCp a ++ escape s := by
  simp [escape]

/-- Escaping distributes over concatenation (the single-scan, run-copy implementation is
    sound for any split point). -/
theorem escape_append (a b : List Nat) : escape (a ++ b) = escape a ++ escape b := by
  simp [escape, List.flatMap_append]

theorem escape_amp : escapeCp 38 = entAmp := by decide
theorem escape_lt : escapeCp 60 = entLt := by decide
theorem escape_gt : escapeCp 62 = entGt := by decide
theorem escape_quot : escapeCp 34 = entQuot := by decide
theorem escape_apos : escapeCp 39 = entApos := by decide

/-- Every other code point is copied unchanged. -/
theorem escapeCp_other (a : Nat) (h1 : a ≠ 38) (h2 : a ≠ 60) (h3 : a ≠ 62)
    (h4 : a ≠ 34) (h5 : a ≠ 39) : escapeCp a = [a] := by
  simp [escapeCp, h1, h2, h3, h4, h5]

/-- No code point of an escaped character is a raw markup delimiter other than `&`, which
    only starts a complete entity (see the entity theorems above). -/
theorem escapeCp_safe (a c : Nat) (hc : c ∈ escapeCp a) :
    c ≠ 60 ∧ c ≠ 62 ∧ c ≠ 34 ∧ c ≠ 39 := by
  by_cases h1 : a = 38
  · subst h1
    have : escapeCp 38 = entAmp := by decide
    rw [this] at hc
    simp [entAmp] at hc
    omega
  · by_cases h2 : a = 60
    · subst h2
      have : escapeCp 60 = entLt := by decide
      rw [this] at hc
      simp [entLt] at hc
      omega
    · by_cases h3 : a = 62
      · subst h3
        have : escapeCp 62 = entGt := by decide
        rw [this] at hc
        simp [entGt] at hc
        omega
      · by_cases h4 : a = 34
        · subst h4
          have : escapeCp 34 = entQuot := by decide
          rw [this] at hc
          simp [entQuot] at hc
          omega
        · by_cases h5 : a = 39
          · subst h5
            have : escapeCp 39 = entApos := by decide
            rw [this] at hc
            simp [entApos] at hc
            omega
          · rw [escapeCp_other a h1 h2 h3 h4 h5] at hc
            simp at hc
            omega

/-- Every code point either maps to itself (and is none of the five markup characters) or maps
    to exactly one complete predefined entity. There is no third behaviour. -/
theorem escapeCp_cases (a : Nat) :
    (escapeCp a = [a] ∧ a ≠ 38 ∧ a ≠ 60 ∧ a ≠ 62 ∧ a ≠ 34 ∧ a ≠ 39) ∨
    escapeCp a = entAmp ∨ escapeCp a = entLt ∨ escapeCp a = entGt ∨
    escapeCp a = entQuot ∨ escapeCp a = entApos := by
  by_cases h1 : a = 38
  · subst h1
    right; left
    decide
  · by_cases h2 : a = 60
    · subst h2
      right; right; left
      decide
    · by_cases h3 : a = 62
      · subst h3
        right; right; right; left
        decide
      · by_cases h4 : a = 34
        · subst h4
          right; right; right; right; left
          decide
        · by_cases h5 : a = 39
          · subst h5
            right; right; right; right; right
            decide
          · left
            exact ⟨escapeCp_other a h1 h2 h3 h4 h5, h1, h2, h3, h4, h5⟩

/-- The escaped text contains no raw `<`, `>`, `"` or `'`: it cannot close an attribute or
    open a tag. -/
theorem escape_safe (s : List Nat) :
    ∀ c ∈ escape s, c ≠ 60 ∧ c ≠ 62 ∧ c ≠ 34 ∧ c ≠ 39 := by
  intro c hc
  simp only [escape, List.mem_flatMap] at hc
  obtain ⟨a, _, ha⟩ := hc
  exact escapeCp_safe a c ha

/-! ## The viewBox fold -/

structure Rect where
  x0 : Int
  y0 : Int
  x1 : Int
  y1 : Int

def Rect.union (a b : Rect) : Rect :=
  ⟨min a.x0 b.x0, min a.y0 b.y0, max a.x1 b.x1, max a.y1 b.y1⟩

def Rect.expand (r : Rect) (p : Int) : Rect :=
  ⟨r.x0 - p, r.y0 - p, r.x1 + p, r.y1 + p⟩

/-- `outer` encloses `inner`. -/
def Rect.Encloses (outer inner : Rect) : Prop :=
  outer.x0 ≤ inner.x0 ∧ outer.y0 ≤ inner.y0 ∧ inner.x1 ≤ outer.x1 ∧ inner.y1 ≤ outer.y1

theorem encloses_refl (r : Rect) : r.Encloses r := by
  unfold Rect.Encloses
  omega

theorem encloses_trans {a b c : Rect} (h1 : a.Encloses b) (h2 : b.Encloses c) :
    a.Encloses c := by
  unfold Rect.Encloses at *
  omega

theorem union_left (a b : Rect) : (a.union b).Encloses a := by
  unfold Rect.Encloses Rect.union
  dsimp only
  omega

theorem union_right (a b : Rect) : (a.union b).Encloses b := by
  unfold Rect.Encloses Rect.union
  dsimp only
  omega

theorem expand_encloses (r : Rect) (p : Int) (hp : 0 ≤ p) : (r.expand p).Encloses r := by
  unfold Rect.Encloses Rect.expand
  dsimp only
  omega

/-- Add one contribution to the optional rectangle (Odin `include`). -/
def incl (acc : Option Rect) (r : Rect) : Option Rect :=
  match acc with
  | none => some r
  | some a => some (a.union r)

/-- The optional rectangle after all contributions, in traversal order. -/
def fold (rs : List Rect) : Option Rect := rs.foldl incl none

theorem foldl_encloses (rs : List Rect) :
    ∀ acc : Rect, ∃ f, rs.foldl incl (some acc) = some f ∧ f.Encloses acc ∧
      ∀ r ∈ rs, f.Encloses r := by
  induction rs with
  | nil =>
    intro acc
    exact ⟨acc, rfl, encloses_refl acc, by simp⟩
  | cons r rs ih =>
    intro acc
    obtain ⟨f, hf, hacc, hall⟩ := ih (acc.union r)
    refine ⟨f, ?_, ?_, ?_⟩
    · simpa [List.foldl, incl] using hf
    · exact encloses_trans hacc (union_left acc r)
    · intro x hx
      rcases List.mem_cons.mp hx with h | h
      · subst h
        exact encloses_trans hacc (union_right acc x)
      · exact hall x h

/-- No contribution: no rectangle (the Odin fallback then starts at the origin). -/
theorem fold_nil : fold [] = none := rfl

/-- The fold of a nonempty list is a rectangle enclosing every contribution. -/
theorem fold_encloses (r : Rect) (rs : List Rect) :
    ∃ f, fold (r :: rs) = some f ∧ ∀ x ∈ r :: rs, f.Encloses x := by
  obtain ⟨f, hf, hacc, hall⟩ := foldl_encloses rs r
  refine ⟨f, ?_, ?_⟩
  · simpa [fold, List.foldl, incl] using hf
  · intro x hx
    rcases List.mem_cons.mp hx with h | h
    · subst h
      exact hacc
    · exact hall x h

/-- Origin fallback, then one expansion by the padding (already clamped to be nonnegative). -/
def viewRect (rs : List Rect) (pad : Int) : Rect :=
  ((fold rs).getD ⟨0, 0, 0, 0⟩).expand pad

theorem view_empty (pad : Int) : viewRect [] pad = ⟨-pad, -pad, pad, pad⟩ := by
  simp [viewRect, fold_nil, Rect.expand]

/-- With nonnegative padding the final viewBox rectangle encloses every contribution. -/
theorem view_encloses (rs : List Rect) (pad : Int) (hp : 0 ≤ pad) :
    ∀ x ∈ rs, (viewRect rs pad).Encloses x := by
  intro x hx
  cases rs with
  | nil => simp at hx
  | cons r rs =>
    obtain ⟨f, hf, hall⟩ := fold_encloses r rs
    have hv : viewRect (r :: rs) pad = f.expand pad := by
      simp [viewRect, hf]
    rw [hv]
    exact encloses_trans (expand_encloses f pad hp) (hall x hx)

/-! ## Well-ordered rectangles

The Odin fold only ever unions and expands rectangles that come from `rect_from_points`, so each
contribution has `min ≤ max` on both axes. That property is preserved by the whole fold and by the
nonnegative padding, so the printed width and height are never negative. -/

/-- `min ≤ max` on both axes. -/
def Rect.Ordered (r : Rect) : Prop := r.x0 ≤ r.x1 ∧ r.y0 ≤ r.y1

theorem union_ordered (a b : Rect) (ha : a.Ordered) (hb : b.Ordered) :
    (a.union b).Ordered := by
  unfold Rect.Ordered at ha hb ⊢
  unfold Rect.union
  dsimp only
  omega

theorem expand_ordered (r : Rect) (p : Int) (hp : 0 ≤ p) (hr : r.Ordered) :
    (r.expand p).Ordered := by
  unfold Rect.Ordered at hr ⊢
  unfold Rect.expand
  dsimp only
  omega

/-- A rectangle that encloses an ordered rectangle is itself ordered. -/
theorem encloses_ordered {f r : Rect} (h : f.Encloses r) (hr : r.Ordered) : f.Ordered := by
  unfold Rect.Encloses at h
  unfold Rect.Ordered at hr ⊢
  omega

/-- The printed rectangle is ordered whenever every contribution is and the padding is
    nonnegative; the empty scene is the padded origin. -/
theorem view_ordered (rs : List Rect) (pad : Int) (hp : 0 ≤ pad)
    (hrs : ∀ r ∈ rs, r.Ordered) : (viewRect rs pad).Ordered := by
  cases rs with
  | nil =>
    rw [view_empty]
    unfold Rect.Ordered
    dsimp only
    omega
  | cons r rs =>
    obtain ⟨f, hf, hall⟩ := fold_encloses r rs
    have hv : viewRect (r :: rs) pad = f.expand pad := by
      simp [viewRect, hf]
    rw [hv]
    have hr : r.Ordered := hrs r (by simp)
    have hfo : f.Ordered := encloses_ordered (hall r (by simp)) hr
    exact expand_ordered f pad hp hfo

/-! ## Halfway rounding of the shortest digits

After the shortest digit count `n` is fixed, both neighbours of the exact value (the truncation
and the truncation plus one unit) may lie in the round-trip interval. Scale the dropped tail and
the unit by two: `tail2 = 2 * tail`, `unit` = one unit of the last kept digit. Rust takes the
upper neighbour exactly when the tail is at least half a unit, so an exact tie goes UP whatever the
last kept digit is. Half-even formatters (Go, Odin `strconv`) take the upper neighbour on a tie only
when the last digit is odd. The two rules agree except on exact ties with an even last digit, which
is where the Odin `put_num` could not use `strconv`. The Odin code is `tail >= 5` on the first
dropped digit of an exact decimal expansion, i.e. `unit ≤ tail2`. -/

/-- Rust: round up iff the tail is at least half a unit. -/
def rustUp (unit tail2 : Nat) : Prop := unit ≤ tail2

/-- Half-even: round up iff the tail is above half, or exactly half with an odd last digit. -/
def evenUp (unit tail2 last : Nat) : Prop :=
  unit < tail2 ∨ (unit = tail2 ∧ last % 2 = 1)

/-- The rules differ only on an exact tie whose last kept digit is even. -/
theorem rust_vs_even (unit tail2 last : Nat) :
    (rustUp unit tail2 ∧ ¬ evenUp unit tail2 last) ↔ (unit = tail2 ∧ last % 2 = 0) := by
  unfold rustUp evenUp
  omega

/-- Away from ties the rules coincide. -/
theorem rust_eq_even_off_tie (unit tail2 last : Nat) (h : unit ≠ tail2) :
    (rustUp unit tail2 ↔ evenUp unit tail2 last) := by
  unfold rustUp evenUp
  omega

/-- A tie always rounds up under the Rust rule. -/
theorem rust_tie_up (unit : Nat) : rustUp unit unit := by
  unfold rustUp
  omega

end Emaki.DiagramSvg
