import Std.Tactic

/- An abstract contract for the failed painter transfer. It does not prove
   that the Odin adapter obtains terminal proof or implements this model. -/
namespace Emaki.VideoPass.Quarantine

inductive State where
  | uncertain | quarantined | retirementFailed | retired
  deriving DecidableEq

inductive Event where
  | transferFailed | terminalRetired | terminalRetirementFailed | other
  deriving DecidableEq

def step (state : State) (event : Event) : State :=
  match state, event with
  | .uncertain, .transferFailed => .quarantined
  | .quarantined, .terminalRetired => .retired
  | .quarantined, .terminalRetirementFailed => .retirementFailed
  | s, _ => s

theorem failed_transfer_keeps_hold :
    step .uncertain .transferFailed = .quarantined := by decide

theorem quarantine_releases_only_on_terminal_retirement (event : Event) :
    step .quarantined event = .retired → event = .terminalRetired := by
  cases event <;> decide

theorem failed_retirement_cannot_retry (event : Event) :
    step .retirementFailed event = .retirementFailed := by
  cases event <;> decide

end Emaki.VideoPass.Quarantine
