/-
  odin/sprite_cache proofs: the arithmetic decisions shared by admission and native creation.

  Scope. `fitsGuard` is the exact guard-then-subtract shape of `fits_budget`; `pixI` is the
  product form of `checked_pixel_bytes` over unbounded integers. Both are total, reject every
  negative input first (so no signed value is converted to unsigned) and never wrap. Proved:

  * `fitsGuard_iff`: with nonnegative inputs, positive capacity and limit, the guarded decision is
    exactly the mathematical post-add bounds `count + 1 ≤ capacity ∧ retained + charge ≤ limit`;
  * `fits_representable`: when it succeeds with every input at most the signed maximum, the
    subtraction `limit - retained` and both updates (`count + 1`, `retained + charge`) are
    representable, and each guarded subtraction stays nonnegative;
  * `victim_subtraction`: removing a live victim's charge from the retained total, and one from
    the count, is safe;
  * `pixI_spec`: the stride product criterion, including zero stride and zero height, and its
    rejection of negative inputs; `pixI_in_range` and `pixI_within_pixels` give the result's bounds.

  NOT proved here: that the Odin procedures compute these functions (the oracle compares both
  exhaustively over small domains and at directed signed-maximum, adjacent and overflow vectors,
  see odin/sprite_cache/oracle), allocation behavior, GPU lifetime and the hash. `main` prints
  the vectors generated from exactly these definitions: `lean --run Verified.lean`.

  No `sorry`, no `admit`, no `axiom`.
-/

namespace Emaki.SpriteCache

/-- `fits_budget`: negative inputs and nonpositive limits are rejected before any subtraction,
    then the full count and an overdrawn total, then `charge ≤ limit - retained`. -/
def fitsGuard (count capacity retained limit charge : Int) : Bool :=
  if count < 0 ∨ capacity ≤ 0 ∨ limit ≤ 0 ∨ retained < 0 ∨ charge < 0 then false
  else if count ≥ capacity ∨ retained > limit then false
  else decide (charge ≤ limit - retained)

theorem fitsGuard_iff (count capacity retained limit charge : Int) :
    fitsGuard count capacity retained limit charge = true ↔
      (0 ≤ count ∧ 0 < capacity ∧ 0 ≤ retained ∧ 0 < limit ∧ 0 ≤ charge ∧
        count + 1 ≤ capacity ∧ retained + charge ≤ limit) := by
  unfold fitsGuard
  by_cases c0 : (count < 0 ∨ capacity ≤ 0 ∨ limit ≤ 0 ∨ retained < 0 ∨ charge < 0)
  · simp only [c0, ↓reduceIte]
    constructor
    · intro hh
      simp at hh
    · intro _
      omega
  · simp only [c0, ↓reduceIte]
    by_cases c1 : (count ≥ capacity ∨ retained > limit)
    · simp only [c1, ↓reduceIte]
      constructor
      · intro hh
        simp at hh
      · intro _
        omega
    · simp only [c1, ↓reduceIte]
      simp only [decide_eq_true_eq]
      omega

/-- After the guards the subtraction cannot go below zero, and every update is representable in
    a signed 64-bit integer when the inputs are. -/
theorem fits_representable (count capacity retained limit charge : Int)
    (hcap : capacity ≤ 9223372036854775807) (hlim : limit ≤ 9223372036854775807)
    (h : fitsGuard count capacity retained limit charge = true) :
    0 ≤ limit - retained ∧ limit - retained ≤ 9223372036854775807 ∧
      count + 1 ≤ 9223372036854775807 ∧ 0 ≤ retained + charge ∧
      retained + charge ≤ 9223372036854775807 := by
  have hh := (fitsGuard_iff count capacity retained limit charge).mp h
  omega

/-- Removing a live victim from the accounting is safe: its charge is part of the retained total
    and it is one of the live entries. -/
theorem victim_subtraction (count retained victim : Int) (hcount : 1 ≤ count) (hv : 0 ≤ victim)
    (hvr : victim ≤ retained) :
    0 ≤ retained - victim ∧ retained - victim ≤ retained ∧ 0 ≤ count - 1 ∧ count - 1 < count := by
  omega

/-- `checked_pixel_bytes` in product form: reject negatives, a positive width without stride,
    return zero for zero stride or height, otherwise require a positive width whose row fits the
    stride and whose total fits both the signed maximum and the pixel length. -/
def pixI (width height stride len : Int) : Option Int :=
  if width < 0 ∨ height < 0 ∨ stride < 0 ∨ len < 0 then none
  else if 0 < width ∧ stride = 0 then none
  else if stride = 0 ∨ height = 0 then some 0
  else if width = 0 ∨ 4 * width > 9223372036854775807 ∨ stride < 4 * width ∨
      height * stride > 9223372036854775807 ∨ height * stride > len then none
  else some (height * stride)

theorem pixI_spec (width height stride len v : Int) :
    pixI width height stride len = some v ↔
      (0 ≤ width ∧ 0 ≤ height ∧ 0 ≤ stride ∧ 0 ≤ len ∧ ¬ (0 < width ∧ stride = 0) ∧
        (((stride = 0 ∨ height = 0) ∧ v = 0) ∨
          (0 < stride ∧ 0 < height ∧ 0 < width ∧ 4 * width ≤ stride ∧
            height * stride ≤ 9223372036854775807 ∧ height * stride ≤ len ∧ v = height * stride))) := by
  unfold pixI
  split
  · simp only [reduceCtorEq, false_iff]
    omega
  split
  · simp only [reduceCtorEq, false_iff]
    omega
  split
  · rw [Option.some.injEq]
    omega
  -- With a positive row count the product bound also bounds the stride.
  have hm : stride ≤ height * stride := by
    have h := Int.mul_le_mul_of_nonneg_right (show (1 : Int) ≤ height by omega)
      (show 0 ≤ stride by omega)
    simpa using h
  split
  · simp only [reduceCtorEq, false_iff]
    omega
  · rw [Option.some.injEq]
    omega

/-- A successful result is a nonnegative signed value that is at most the signed maximum and the
    available pixel bytes. -/
theorem pixI_in_range (width height stride len v : Int) (h : pixI width height stride len = some v) :
    0 ≤ v ∧ v ≤ 9223372036854775807 ∧ v ≤ len := by
  obtain ⟨_, hh', hs, _, _, _⟩ := (pixI_spec width height stride len v).mp h
  have hm : 0 ≤ height * stride := Int.mul_nonneg hh' hs
  omega

/-- The product is the exact byte count and each row holds the whole width. -/
theorem pixI_within_pixels (width height stride len v : Int) (h : pixI width height stride len = some v)
    (hpos : 0 < v) : 4 * width ≤ stride ∧ 0 < width ∧ v = height * stride := by
  have hh := (pixI_spec width height stride len v).mp h
  omega

/-- Zero stride or zero height retains zero bytes after the sign guards. -/
theorem pixI_zero (width height len : Int) (_hw : 0 ≤ width) (hh : 0 ≤ height) (hl : 0 ≤ len)
    (hz : width = 0) : pixI width height 0 len = some 0 := by
  rw [pixI_spec]
  omega

theorem pixI_negative (width height stride len : Int) (h : width < 0 ∨ height < 0 ∨ stride < 0 ∨ len < 0) :
    pixI width height stride len = none := by
  unfold pixI
  simp only [h, ↓reduceIte]

theorem fitsGuard_negative (count capacity retained limit charge : Int)
    (h : count < 0 ∨ capacity ≤ 0 ∨ limit ≤ 0 ∨ retained < 0 ∨ charge < 0) :
    fitsGuard count capacity retained limit charge = false := by
  unfold fitsGuard
  simp only [h, ↓reduceIte]

/-! ## Vector generator -/

def rangeI (lo hi : Int) : List Int :=
  (List.range (Int.toNat (hi - lo + 1))).map (fun (i : Nat) => lo + (i : Int))

def flag (b : Bool) : Nat := if b then 1 else 0

def signedMax : Int := 9223372036854775807

def fitsDirected : List (Int × Int × Int × Int × Int) :=
  [ (0, 1, 0, signedMax, signedMax), (0, 1, 1, signedMax, signedMax), (0, 1, signedMax, signedMax, 0),
    (0, 1, signedMax, signedMax, 1), (0, 1, signedMax - 1, signedMax, 1), (0, 1, signedMax - 1, signedMax, 2),
    (signedMax, signedMax, 0, 1, 0), (signedMax - 1, signedMax, 0, 1, 1), (0, signedMax, 0, signedMax, 0),
    (-1, 1, 0, 1, 0), (0, 1, 0, 1, signedMax), (0, 1, 0, 1, -signedMax), (0, 2, 0, signedMax, signedMax),
    (1, 2, signedMax, signedMax, 0), (0, 1, 0, signedMax, signedMax - 1) ]

def pixDirected : List (Int × Int × Int × Int) :=
  [ (signedMax / 4, 1, signedMax / 4 * 4, signedMax), (signedMax / 4 + 1, 1, signedMax, signedMax),
    (1, signedMax, 4, signedMax), (1, signedMax / 4, 4, signedMax), (1, signedMax / 4 + 1, 4, signedMax),
    (1, 2, signedMax, signedMax), (0, 5, 0, 0), (0, 0, 7, 0), (1, 1, 0, 9), (2, 2, 8, 16), (2, 2, 8, 15),
    (1, 1, 3, 9), (1, 3, signedMax / 3, signedMax), (1, 3, signedMax / 3 + 1, signedMax),
    (signedMax, 1, signedMax, signedMax), (1, 1, signedMax, signedMax), (1, 1, signedMax, signedMax - 1) ]

def pixLine (w h s l : Int) : String :=
  match pixI w h s l with
  | some v => s!"pix {w} {h} {s} {l} 1 {v}"
  | none => s!"pix {w} {h} {s} {l} 0 0"

def fitsLine (c cap r lim ch : Int) : String :=
  s!"fits {c} {cap} {r} {lim} {ch} {flag (fitsGuard c cap r lim ch)}"

def vectors : IO Unit := do
  for c in rangeI (-1) 4 do
    for cap in rangeI (-1) 4 do
      for r in rangeI (-1) 6 do
        for lim in rangeI (-1) 6 do
          for ch in rangeI (-1) 6 do
            IO.println (fitsLine c cap r lim ch)
  for (c, cap, r, lim, ch) in fitsDirected do
    IO.println (fitsLine c cap r lim ch)
  for w in rangeI (-1) 6 do
    for h in rangeI (-1) 6 do
      for s in rangeI (-1) 28 do
        for l in rangeI (-1) 28 do
          IO.println (pixLine w h s l)
  for (w, h, s, l) in pixDirected do
    IO.println (pixLine w h s l)

end Emaki.SpriteCache

def main : IO Unit := Emaki.SpriteCache.vectors
