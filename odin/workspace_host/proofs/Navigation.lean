namespace Emaki.Navigation

-- A layout may resolve to a strip command or to no strip command. Only
-- absent layout data permits a positional fallback for non-arrow keys.
def route (physical : Nat) (layout : Option Nat) (arrow : Bool) : Nat :=
  if arrow then physical else layout.getD physical

theorem unmapped_does_not_steal (physical : Nat) :
    route physical (some 0) false = 0 := by rfl

theorem layout_independent_of_position (a b key : Nat) :
    route a (some key) false = route b (some key) false := by rfl

-- A camera is represented by a token. No shape or arithmetic assumptions
-- about the implementation of fit are needed to prove the update policy.
structure State where
  manual : Bool
  lastSize : Nat
  camera : Nat

def resize (fit : Nat → Nat) (s : State) (size : Nat) (drag : Bool) : State :=
  if !s.manual && !drag && s.lastSize != size then
    ⟨false, size, fit size⟩
  else s

theorem preserve_manual (fit : Nat → Nat) (size last camera : Nat) (drag : Bool) :
    resize fit ⟨true, last, camera⟩ size drag = ⟨true, last, camera⟩ := by
  simp [resize]

theorem defer_drag (fit : Nat → Nat) (s : State) (size : Nat) :
    resize fit s size true = s := by simp [resize]

theorem overview_to_normal (fit : Nat → Nat) (small full : Nat) :
    resize fit ⟨false, small, fit small⟩ full false = ⟨false, full, fit full⟩ := by
  by_cases h : small = full <;> simp [resize, h]

end Emaki.Navigation
