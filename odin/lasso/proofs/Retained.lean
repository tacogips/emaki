namespace Retained

-- Published runs and expanded text slices live in block-local UTF-8 bytes.
def marked (block id a b lo hi : Nat) : Prop :=
  block = id ∧ a < b ∧ lo < hi ∧ a < hi ∧ lo < b

theorem exact (block id a b lo hi : Nat) :
    marked block id a b lo hi ↔
      block = id ∧ ∃ byte, a ≤ byte ∧ byte < b ∧ lo ≤ byte ∧ byte < hi := by
  unfold marked
  constructor
  · intro h
    exact ⟨h.1, max a lo, by omega⟩
  · rintro ⟨h, x, hx⟩
    exact ⟨h, by omega⟩

theorem adjacent (id a b c : Nat) : ¬ marked id id a b b c := by
  unfold marked
  omega

theorem isolated (block id a b lo hi : Nat) (different : block ≠ id) :
    ¬ marked block id a b lo hi := fun h => different h.1

end Retained
