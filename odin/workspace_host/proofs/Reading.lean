namespace Emaki.Reading

structure Binding where
  owner : Nat
  generation : Nat
  source : Nat
  deriving DecidableEq

structure Reader where
  binding : Binding
  count : Nat
  current : Nat

def activate (r : Reader) (origin : Binding) (page : Nat) : Reader :=
  if origin = r.binding ∧ page < r.count then { r with current := page } else r

theorem reject_reopened (r : Reader) (old : Binding) (p : Nat)
    (h : old.generation ≠ r.binding.generation) : activate r old p = r := by
  have ne : old ≠ r.binding := fun e => h (congrArg Binding.generation e)
  simp [activate, ne]

theorem reject_foreign (r : Reader) (origin : Binding) (p : Nat)
    (h : origin ≠ r.binding) : activate r origin p = r := by simp [activate, h]

theorem navigate (r : Reader) (p : Nat) (hp : p < r.count) :
    activate r r.binding p = { r with current := p } := by simp [activate, hp]

theorem preserves_binding_and_bounds (r : Reader) (origin : Binding) (p : Nat)
    (live : r.current < r.count) :
    (activate r origin p).binding = r.binding ∧
    (activate r origin p).current < (activate r origin p).count := by
  unfold activate
  split
  · rename_i accepted
    exact ⟨rfl, accepted.2⟩
  · exact ⟨rfl, live⟩

end Emaki.Reading

namespace Emaki.Embed

-- A range uses zero-based local indices. The selected index belongs to
-- the pane, independent of which frame slot is free.
def turn (i count : Nat) (down up : Int) : Nat :=
  if down ≠ up then i
  else if up = 1 ∧ i + 1 < count then i + 1
  else if up = -1 ∧ 0 < i then i - 1
  else i

theorem inside (i count : Nat) (down up : Int) (h : i < count) :
    turn i count down up < count := by
  unfold turn
  repeat' first | split | omega

theorem mismatch (i count : Nat) (down up : Int) (h : down ≠ up) :
    turn i count down up = i := by simp [turn, h]

theorem roundtrip (i count : Nat) (h : i + 1 < count) :
    turn (turn i count 1 1) count (-1) (-1) = i := by
  simp [turn, h]

theorem last (n : Nat) : turn n (n + 1) 1 1 = n := by simp [turn]

end Emaki.Embed
