import Std.Tactic

/- This is an independent Boolean specification of the two-entry publication
   gate. The caller is responsible for the truth of each observation and for
   maintaining the resource accounting represented by debtFree. -/
namespace Emaki.VideoPass.Publication

structure Entry where
  issued : Bool
  retired : Bool
  publishable : Bool
  current : Bool

def entryReady (e : Entry) : Bool :=
  !e.issued || (e.retired && e.publishable && e.current)

def allowed (encoded terminal painter debtFree authority sameGeneration : Bool)
    (first second : Entry) : Bool :=
  encoded && terminal && painter && debtFree && authority && sameGeneration &&
    entryReady first && entryReady second

-- Each issued entry, including the second, must pass all three checks.
theorem entry_ready_iff (e : Entry) :
    entryReady e = true ↔
      e.issued = false ∨
        (e.retired = true ∧ e.publishable = true ∧ e.current = true) := by
  cases e with
  | mk issued retired publishable current =>
    cases issued <;> cases retired <;> cases publishable <;> cases current <;>
      decide

theorem publication_contract
    (encoded terminal painter debtFree authority sameGeneration : Bool)
    (first second : Entry) :
    allowed encoded terminal painter debtFree authority sameGeneration first second = true ↔
      encoded = true ∧ terminal = true ∧ painter = true ∧ debtFree = true ∧
      authority = true ∧ sameGeneration = true ∧
      (first.issued = false ∨
        (first.retired = true ∧ first.publishable = true ∧ first.current = true)) ∧
      (second.issued = false ∨
        (second.retired = true ∧ second.publishable = true ∧ second.current = true)) := by
  simp [allowed, entry_ready_iff, and_assoc]

end Emaki.VideoPass.Publication
