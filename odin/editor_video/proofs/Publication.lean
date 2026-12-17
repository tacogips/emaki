-- This theorem covers only the Boolean publication decision. The caller must
-- establish the four facts and preserve receipt and command ownership.
def publication (live current terminal receipt : Bool) : Bool :=
  live && current && terminal && receipt

theorem publication_contract (live current terminal receipt : Bool) :
    publication live current terminal receipt = true ↔
      live = true ∧ current = true ∧ terminal = true ∧ receipt = true := by
  cases live <;> cases current <;> cases terminal <;> cases receipt <;> decide

#print axioms publication_contract
