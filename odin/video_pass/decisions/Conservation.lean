import Std.Tactic

/- Abstract accounting for the two bounded receipt slots. This model concerns
   counts only; it does not establish identity, ordering, or native ownership. -/
namespace Emaki.VideoPass.Conservation

structure Counts where
  imports : Nat
  retirements : Nat
  ready : Nat
  bound : Nat
  retains : Nat
  releases : Nat

def balanced (s : Counts) : Prop :=
  s.imports = s.retirements + s.ready + s.bound ∧
  s.retains = s.releases + s.bound ∧ s.ready + s.bound ≤ 2

def reserveReady (s : Counts) : Counts :=
  { s with imports := s.imports + 1, ready := s.ready + 1 }

def issue (s : Counts) : Counts :=
  { s with ready := s.ready - 1, bound := s.bound + 1, retains := s.retains + 1 }

def cancelReady (s : Counts) : Counts :=
  { s with ready := s.ready - 1, retirements := s.retirements + 1 }

def retireBound (s : Counts) : Counts :=
  { s with bound := s.bound - 1, retirements := s.retirements + 1, releases := s.releases + 1 }

theorem initial_balanced : balanced ⟨0, 0, 0, 0, 0, 0⟩ := by
  simp [balanced]

theorem reserve_preserves (s : Counts) (h : balanced s)
    (capacity : s.ready + s.bound < 2) : balanced (reserveReady s) := by
  simp [balanced, reserveReady] at *
  omega

theorem issue_preserves (s : Counts) (h : balanced s)
    (ready : 0 < s.ready) : balanced (issue s) := by
  simp [balanced, issue] at *
  omega

theorem cancel_preserves (s : Counts) (h : balanced s)
    (ready : 0 < s.ready) : balanced (cancelReady s) := by
  simp [balanced, cancelReady] at *
  omega

theorem retire_preserves (s : Counts) (h : balanced s)
    (bound : 0 < s.bound) : balanced (retireBound s) := by
  simp [balanced, retireBound] at *
  omega

end Emaki.VideoPass.Conservation
