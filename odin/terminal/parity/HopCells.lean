/-
  Integer pixel model for terminal/view/hop_cells.odin. One scan reserves
  equal-width rectangles at nondecreasing y. A slot represents the left
  edge and exclusive bottom of the latest occupant. Snapping, font metrics,
  finite arithmetic and Metal execution are checked outside this model.
-/
namespace HopCells

structure Point where
  x : Nat
  y : Nat

structure Clip where
  left : Nat
  top : Nat
  right : Nat
  bottom : Nat

def Inside (c : Clip) (w h : Nat) (p : Point) : Prop :=
  c.left ≤ p.x ∧ c.top ≤ p.y ∧ p.x + w ≤ c.right ∧ p.y + h ≤ c.bottom

def ApartX (w : Nat) (a b : Point) : Prop :=
  a.x + w ≤ b.x ∨ b.x + w ≤ a.x

def Apart (w h : Nat) (a b : Point) : Prop :=
  ApartX w a b ∨ a.y + h ≤ b.y ∨ b.y + h ≤ a.y

def Nearby (a b : Nat) : Prop := a ≤ b + 1 ∧ b ≤ a + 1

theorem farRight {w x y : Nat} (pos : 0 < w) (far : x / w + 1 < y / w) :
    x + w ≤ y := by
  have upper := Nat.lt_mul_of_div_lt (Nat.lt_succ_self (x / w)) pos
  have gap := Nat.mul_le_mul_right w (show x / w + 1 + 1 ≤ y / w by omega)
  rw [Nat.add_mul, Nat.one_mul, ← Nat.succ_eq_add_one] at gap
  have lower := Nat.div_mul_le_self y w
  omega

theorem sameSlot {w : Nat} (pos : 0 < w) (a b : Point)
    (eq : a.x / w = b.x / w) : ¬ ApartX w a b := by
  have ax := Nat.lt_mul_of_div_lt (Nat.lt_succ_self (a.x / w)) pos
  have bx := Nat.lt_mul_of_div_lt (Nat.lt_succ_self (b.x / w)) pos
  have al := Nat.div_mul_le_self a.x w
  have bl := Nat.div_mul_le_self b.x w
  rw [eq, Nat.succ_mul] at ax
  rw [Nat.succ_mul] at bx
  rw [eq] at al
  unfold ApartX
  omega

abbrev Slots := Nat → Option Point

-- Every still-live rectangle must be represented. No clearing is required
-- for expired entries because acceptance checks their exclusive bottom.
def Covered (w h y : Nat) (s : Slots) (xs : List Point) : Prop :=
  ∀ q ∈ xs, y < q.y + h → s (q.x / w) = some q

def Accept (w h : Nat) (s : Slots) (p : Point) : Prop :=
  ∀ k, Nearby (p.x / w) k → ∀ q, s k = some q → p.y < q.y + h → ApartX w p q

def put (w : Nat) (s : Slots) (p : Point) : Slots :=
  fun k => if k = p.x / w then some p else s k

theorem preserves (c : Clip) (w h : Nat) (pos : 0 < w) (p : Point)
    (s : Slots) (xs : List Point)
    (prior : ∀ q ∈ xs, Inside c w h q)
    (disjoint : xs.Pairwise (Apart w h))
    (live : Covered w h p.y s xs)
    (fits : Inside c w h p)
    (accepted : Accept w h s p) :
    (∀ q ∈ p :: xs, Inside c w h q) ∧
    (p :: xs).Pairwise (Apart w h) ∧
    (∀ y, p.y ≤ y → Covered w h y (put w s p) (p :: xs)) := by
  have sep : ∀ q ∈ xs, p.y < q.y + h → ApartX w p q := by
    intro q mem active
    by_cases near : Nearby (p.x / w) (q.x / w)
    · exact accepted _ near q (live q mem active) active
    · unfold Nearby at near
      by_cases lt : p.x / w + 1 < q.x / w
      · exact Or.inl (farRight pos lt)
      · exact Or.inr (farRight pos (by omega))
  refine ⟨?_, List.pairwise_cons.mpr ⟨?_, disjoint⟩, ?_⟩
  · intro q mem
    rcases List.mem_cons.mp mem with rfl | old
    · exact fits
    · exact prior q old
  · intro q mem
    by_cases active : p.y < q.y + h
    · exact Or.inl (sep q mem active)
    · exact Or.inr (Or.inr (by omega))
  · intro y later q mem active
    rcases List.mem_cons.mp mem with rfl | old
    · simp [put]
    · have still : p.y < q.y + h := by omega
      have different : q.x / w ≠ p.x / w := by
        intro eq
        exact sameSlot pos p q eq.symm (sep q old still)
      simp [put, different, live q old still]

theorem shrink (c : Clip) (w h u : Nat) (a b : Point) (narrow : u ≤ w)
    (fits : Inside c w h a) (sep : Apart w h a b) :
    Inside c u h a ∧ Apart u h a b := by
  unfold Inside at *
  unfold Apart ApartX at *
  omega

end HopCells

namespace HopCells

instance (w : Nat) (a b : Point) : Decidable (ApartX w a b) := by
  unfold ApartX
  infer_instance

instance (w h : Nat) (a b : Point) : Decidable (Apart w h a b) := by
  unfold Apart
  infer_instance

-- Evaluate the independent all-pairs specification in document order.
-- The production sweep stores at most one point per horizontal bucket.
def vectors : IO Unit := do
  for width in [11, 22, 33] do
    let mut prior : List Point := []
    for i in [:1024] do
      let p : Point := ⟨(997 - i * 13 % 997) % 500, i / 29 * 9⟩
      let ok := prior.all (fun q => decide (Apart width 17 p q))
      IO.println s!"cell {width} {i} {p.x} {p.y} {if ok then 1 else 0}"
      if ok then prior := p :: prior

end HopCells
