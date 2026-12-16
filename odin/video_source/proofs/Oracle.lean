import Verified
open Emaki.VideoSource

def fields (xs : List Nat) := String.intercalate " " (xs.map toString)
def emit (tag : String) (xs ys : List Nat) : IO Unit :=
  IO.println (tag ++ " " ++ fields xs ++ " | " ++ fields ys)

def routeRow (i : Input) : IO Unit :=
  let key := [i.prefer,i.present,i.bgra,i.planar,i.isOpaque,i.surface,i.planes,
    i.w,i.h,i.iw,i.ih,i.ow,i.oh,i.rotation,i.l,i.r,i.t,i.b,i.pitch,i.size]
  emit "route" key (match classify i with
    | .reject => [0,0,i.fault,0,0]
    | .direct => [1,0,0,i.startByte,i.spanBytes]
    | .software => [2,i.reason,0,i.startByte,i.spanBytes])

def bit (mask n : Nat) := mask / 2^n % 2

def routes : IO Unit := do
  for m in [:64] do
    routeRow {prefer := bit m 0, rotation := bit m 1, isOpaque := bit m 2, surface := bit m 3, l := bit m 4, ow := 2 + bit m 5, size := 32}
  let u := 2^64-1
  let s := 2^63-1
  let cases : List Input := [
    {}, {present := 0, planar := 1}, {planar := 1}, {bgra := 0}, {planes := 1},
    {iw := 1}, {ih := 0}, {rotation := 2}, {rotation := 3}, {rotation := 255},
    {ow := 0}, {oh := 0}, {size := 23}, {size := 0}, {pitch := 7}, {pitch := 0},
    {l := 1, size := 28}, {r := 2}, {t := 1, size := 40}, {b := 2},
    {l := 1, r := 2, t := 3, b := 4, pitch := 24, size := 108},
    {l := 1, r := 2, t := 3, b := 4, pitch := 24, size := 107},
    {l := u, r := u}, {t := u, b := u}, {b := s}, {r := 2^61},
    {t := 1, pitch := s, size := s}, {pitch := s-8, size := s},
    {pitch := s, size := s}, {pitch := s+1}, {size := u}, {pitch := u, size := u},
    {ow := 4096, oh := 4096}, {ow := 4097, oh := 4096},
    {ow := 2^32-1, oh := 2^32-1}, {pitch := 65537, size := 65545}]
  for i in cases do routeRow i
  for n in [0,1,16383,16384,16385,2^32-1] do
    routeRow {w := n, iw := n, ow := n, pitch := 4*n, size := 8*n}
    routeRow {h := n, ih := n, oh := n, size := 16*n}

def boolean (p : Bool) : Nat := if p then 1 else 0

def decisions : IO Unit := do
  for p in [:3] do
    let phase := [Phase.vacant, .ready, .bound][p]?.getD .vacant
    for flag in [:2] do
      let done := cancelRetires phase (flag == 1)
      emit "cancel" [p,flag] [if done then 0 else p, boolean done, 0]
      for r in [:4] do
        let result := [Completion.pending, .ok, .gpuError, .otherError][r]?.getD .pending
        let retired := retires phase result
        emit "poll" [p,r,flag] [if retired then 0 else p, boolean retired,
          boolean (mayPublish phase result true (flag == 1))]
    for op in [:3] do
      -- Low bits corrupt owner, slot and generation. Higher bits independently
      -- corrupt each stamp field or the route, even on already retired slots.
      for m in [:1024] do
        let status := if bit m 0 = 1 then 1 else if m%16 ≠ 0 then 2
          else if p = 0 then 3 else if m ≥ 16 then 2
          else if p = 1 ∧ op ≠ 1 then 4 else 0
        emit "receipt" [p,op,m] [status]
  for handles in [:2] do
    for used in [:4] do
      emit "preflight" [handles,used,2] [if handles = 0 then 1 else if used ≥ 2 then 2 else 0]
  for refs in [:17] do
    for drops in [:refs+2] do
      emit "refs" [refs,drops] [1+refs-drops, if drops = refs+1 then 1 else 0]

def payloads : IO Unit := do
  -- 2x2 payload. Native descriptor, RGBA bytes and callback presence vary independently.
  for kind in [0,1,2,255] do
    for m in [:64] do
      for n in [0,15,16,2^63,2^64-1] do
        let value := if bit m 0 = 0 then 11 else if bit m 1 = 1 then 2
          else if kind = 0 then
            if bit m 2 = 0 ∧ bit m 3 = 1 ∧ bit m 4 = 0 ∧ (n = 0 ∨ n = 16) then 0 else 2
          else if kind ≠ 1 ∨ bit m 2 = 0 ∨ bit m 3 = 1 ∨ bit m 5 = 1 then 2
          -- The native size must fit a signed slice before validating the
          -- positive pitch against the minimum row and the accessible span.
          else if n ≥ 2^63 then 9 else if bit m 4 = 1 then 2 else if n < 16 then 7 else 0
        emit "payload" [kind,m,n] [value]
  for m in [:512] do
    let acceptable := bit m 8 = 0 ∧ m%32 = 0 ∧ (bit m 5 = 0 ∨ bit m 6 = 0)
    emit "opacity" [m] [if acceptable then 1 else 0]

def main : IO Unit := do
  routes
  decisions
  payloads
