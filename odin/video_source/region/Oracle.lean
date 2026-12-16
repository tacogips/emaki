import Verified

open Emaki.VideoSource.Region

def number (b : Bool) : Nat := if b then 1 else 0

def main : IO Unit := do
  -- Boundary identities: zero owner, maximal valid key, maximal index,
  -- old generation, replaced request, and a matching second slot.
  for scenario in [:6] do
    for p in [:3] do
      for op in [:3] do
        let phase := [Phase.vacant, .ready, .bound][p]?.getD .vacant
        let operation := [Operation.current, .discard, .poll][op]?.getD .current
        let result := match receiptGate (scenario != 0) (scenario != 2 && scenario != 3) phase (scenario != 4) operation with
          | .ok => 0
          | .owner => 1
          | .stale => 2
          | .duplicate => 3
          | .phase => 4
        IO.println s!"receipt_edge {scenario} {p} {op} | {result}"
  -- Status 0 is Ok; 1..8 represent the reviewed failure observations,
  -- including Phase. Preserve the primary status through cleanup.
  for status in [:9] do
    for encoded in [:2] do
      for success in [:2] do
        let effect := decideRegion .ready (status == 0) (encoded == 1)
        let (ticket, retired) := if effect.cancel then
          cancelTicket ⟨effect.phase, 0, status⟩ (success == 1)
          else (⟨effect.phase, 0, status⟩, false)
        let phase := match ticket.phase with
          | .vacant => 0
          | .ready => 1
          | .bound => 2
        IO.println s!"composed {status} {encoded} {success} | {ticket.primary} {phase} {number effect.bound} {number effect.cancel} {number retired} {number (ticket.phase != .vacant)} {number (!retired)} {number (ticket.phase == .bound)}"
  -- Each bit independently alters owner, index, generation, stamp or route.
  for mask in [:1024] do
    for p in [:3] do
      for op in [:3] do
        let owner := mask % 2 == 0
        let identity := (mask / 2) % 2 == 0 && (mask / 4) % 2 == 0 && (mask / 512) % 2 == 0
        let key := (mask / 8) % 64 == 0
        let phase := [Phase.vacant, .ready, .bound][p]?.getD .vacant
        let operation := [Operation.current, .discard, .poll][op]?.getD .current
        let result := match receiptGate owner identity phase key operation with
          | .ok => 0
          | .owner => 1
          | .stale => 2
          | .duplicate => 3
          | .phase => 4
        IO.println s!"receipt {mask} {p} {op} | {result}"
  for handles in [:2] do
    for c in [:16] do
      let capacity := c + 1
      for used in [:capacity + 2] do
        let result := if handles == 0 then 1 else if used >= capacity then 2 else 0
        IO.println s!"preflight {handles} {capacity} {used} | {result}"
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
