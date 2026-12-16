import Verified

open Emaki.VideoSource.Region

def number (b : Bool) : Nat := if b then 1 else 0

def main : IO Unit := do
  for p in [:3] do
    for ok in [:2] do
      for encoded in [:2] do
        let phase := [Phase.vacant, .ready, .bound][p]?.getD .vacant
        let effect := decideRegion phase (ok == 1) (encoded == 1)
        let resultPhase := match effect.phase with
          | .vacant => 0
          | .ready => 1
          | .bound => 2
        IO.println s!"region {p} {ok} {encoded} | {resultPhase} {number effect.bound} {number effect.cancel}"
    let phase := [Phase.vacant, .ready, .bound][p]?.getD .vacant
    for success in [:2] do
      let (ticket, retired) := cancelTicket ⟨phase, 0, 0⟩ (success == 1)
      let resultPhase := match ticket.phase with
        | .vacant => 0
        | .ready => 1
        | .bound => 2
      IO.println s!"cancel {p} {success} | {resultPhase} {number retired} 0"
    for result in [:4] do
      for fresh in [:2] do
        let observation := [PollResult.pending, .ok, .gpuError, .otherError][result]?.getD .pending
        let effect := poll phase observation (fresh == 1)
        let resultPhase := match effect.phase with
          | .vacant => 0
          | .ready => 1
          | .bound => 2
        IO.println s!"poll {p} {result} {fresh} | {resultPhase} {number effect.retired} {number effect.publishable}"
