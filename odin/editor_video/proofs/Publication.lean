-- This theorem covers only the Boolean publication decision. The caller must
-- establish the four facts and preserve receipt and command ownership.
def publication (live current terminal receipt : Bool) : Bool :=
  live && current && terminal && receipt

theorem publication_contract (live current terminal receipt : Bool) :
    publication live current terminal receipt = true ↔
      live = true ∧ current = true ∧ terminal = true ∧ receipt = true := by
  cases live <;> cases current <;> cases terminal <;> cases receipt <;> decide

-- Losing any one authority is sufficient to suppress publication, including
-- after a command completed successfully but its placement was revoked.
theorem publication_revoked (live current terminal receipt : Bool)
    (revoked : live = false ∨ current = false ∨ terminal = false ∨ receipt = false) :
    publication live current terminal receipt = false := by
  cases hp : publication live current terminal receipt with
  | false => rfl
  | true =>
    have facts := (publication_contract live current terminal receipt).mp hp
    rcases revoked with h | h | h | h <;> simp_all

#print axioms publication_contract
#print axioms publication_revoked
