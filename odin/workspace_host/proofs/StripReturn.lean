-- Checked after Workspace.lean in the same Lean compilation unit.
namespace Emaki.Workspace

-- Host-local receipt. The lifetime key and input interval remain owned by
-- the workspace, distinct from the strip's registration and operation.
structure StripReturn where
  registration : Nat
  token : Nat
  source : Nat
  serial : Nat
  deriving DecidableEq

def finishLifecycle (scope : CallbackScope) (saved : StripReturn)
    (returned : Option StripReturn) (busy : Bool) (depth k i : Nat) : CallbackScope :=
  if busy = false ∧ depth = 0 ∧ returned = some saved then
    unwindCallback scope k saved.token i
  else scope

theorem incomplete_return_retains_registration (a : TerminalAuthorization)
    (saved : StripReturn) (returned : Option StripReturn) (busy : Bool)
    (depth k i c p r : Nat) (s : Ledger) (gone : Bool)
    (early : busy = true ∨ depth ≠ 0 ∨ returned ≠ some saved) :
    releaseAfterScope a.owner.key c p r s gone
      (finishLifecycle ⟨none, some a⟩ saved returned busy depth k i) = 0 := by
  have miss : ¬(busy = false ∧ depth = 0 ∧ returned = some saved) := by
    rintro ⟨rfl, rfl, rfl⟩
    simp at early
  rw [finishLifecycle, ite_eq_right miss]
  exact (pinned_scope_defers_release a c p r s gone).2

theorem exact_return_checks_workspace_identity (a : TerminalAuthorization)
    (saved : StripReturn) (k i : Nat) :
    finishLifecycle ⟨none, some a⟩ saved (some saved) false 0 k i =
      if terminalScopeMatches a k saved.token i then ⟨none, none⟩ else ⟨none, some a⟩ := by
  simp [finishLifecycle, unwindCallback]

end Emaki.Workspace
