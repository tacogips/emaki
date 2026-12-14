/-
  Visible row mapping for `odin/metalview`: candidate interval, slot lookup,
  cache reuse across a window shift and local hit offsets. Rows and indices are Nat.
  Scope: arithmetic only. f32 inversion, shaping, allocation and GPU output are not modelled.
-/

namespace Emaki.MetalView

structure Win where
  F : Nat
  T : Nat
  deriving Repr, DecidableEq

/-- `heightmap.visible_range` for N lines with top owner `a` and bottom owner `b`. -/
def mk (N a b : Nat) : Win := ⟨a, min N (max a (b + 1))⟩

def Win.count (w : Win) : Nat := w.T - w.F

/-- Slot of document row `r`, if it is a candidate. -/
def lookup (w : Win) (r : Nat) : Option Nat :=
  if w.F ≤ r ∧ r < w.T then some (r - w.F) else none

theorem mk_bounds (N a b : Nat) (ha : a < N) (_hb : b < N) :
    (mk N a b).F ≤ (mk N a b).T ∧ (mk N a b).T ≤ N := by
  dsimp only [mk]; omega

theorem mk_ordered (N a b : Nat) (hab : a ≤ b) (hb : b < N) :
    (mk N a b).T = b + 1 := by
  dsimp only [mk]; omega

/-- 1. every slot maps to an in-range row that looks up to the same slot. -/
theorem slot_row (N a b i : Nat) (ha : a < N) (hb : b < N)
    (hi : i < (mk N a b).count) :
    (mk N a b).F ≤ (mk N a b).F + i ∧ (mk N a b).F + i < (mk N a b).T ∧
      (mk N a b).T ≤ N ∧ (mk N a b).F + i < N ∧
      lookup (mk N a b) ((mk N a b).F + i) = some i := by
  have h := mk_bounds N a b ha hb
  unfold Win.count at hi
  unfold lookup
  refine ⟨by omega, by omega, h.2, by omega, ?_⟩
  rw [ite_eq_left (by omega)]
  congr 1; omega

/-- 2. lookup is exactly the inverse of `row i = F + i`: no aliases, strict order. -/
theorem lookup_iff (w : Win) (r i : Nat) :
    lookup w r = some i ↔ i < w.count ∧ w.F + i = r := by
  unfold lookup Win.count
  by_cases h : w.F ≤ r ∧ r < w.T
  · rw [ite_eq_left h]
    constructor
    · intro e; cases e; omega
    · intro e; congr 1; omega
  · rw [ite_eq_right h]
    constructor
    · intro e; cases e
    · intro e; omega

theorem lookup_none (w : Win) (r : Nat) (h : w.T ≤ w.F) : lookup w r = none := by
  unfold lookup; rw [ite_eq_right (by omega)]

theorem row_injective (w : Win) (i j : Nat) (_hi : i < w.count) (_hj : j < w.count)
    (e : w.F + i = w.F + j) : i = j := by omega

/-- 3. reuse of old slot `j` for new slot `i` after a shift to `[G,U)`. -/
theorem reuse (old new : Win) (i j : Nat) (_hi : i < new.count)
    (hj : lookup old (new.F + i) = some j) : old.F + j = new.F + i := by
  have := (lookup_iff old (new.F + i) j).1 hj
  exact this.2

theorem reuse_iff (old new : Win) (i j : Nat) (hi : i < new.count) :
    lookup old (new.F + i) = some j ↔
      (old.F ≤ new.F + i ∧ new.F + i < old.T ∧
       new.F ≤ new.F + i ∧ new.F + i < new.T ∧ j = new.F + i - old.F) := by
  rw [lookup_iff]
  unfold Win.count at *
  omega

/-- 4. local hit offset in a source interval `[p,q)`; includes `p = q`. -/
theorem hit_offset (p q k : Nat) (hpq : p ≤ q) (hk : k ≤ q - p) :
    p ≤ p + k ∧ p + k ≤ q ∧ (p + k) - p = k := by omega

end Emaki.MetalView
