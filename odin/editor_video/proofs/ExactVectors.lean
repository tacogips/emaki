import Seek
import Publication

-- Unbounded integer oracle, including invalid and empty placements.
def axisResult (lo hi a b n : Int) : String :=
  if n < 1 ∨ n > 16384 ∨ lo < -(2^52) ∨ hi > 2^52 ∨ lo > hi ∨
      a < 0 ∨ b > n ∨ a > b then "Invalid 0 0 0 0"
  else
    let left := max a lo
    let right := min b hi
    if left < right then s!"Visible {lo} {hi-lo} {left} {right-left}"
    else "Empty 0 0 0 0"

def main : IO Unit := do
  for duration in ([0,1,999999,1000000,2^32,2^64-1] : List Nat) do
    for units in ([0,1,499999,500000,999999,1000000,1000001,2^32-1] : List Nat) do
      IO.println s!"seek {duration} {units} {seek duration units}"
  for a in [false,true] do
    for b in [false,true] do
      for c in [false,true] do
        for d in [false,true] do
          IO.println s!"publish {a} {b} {c} {d} {publication a b c d}"
  let edges : List Int := [-(2^52)-1,-(2^52),-1,0,1,2,16383,16384,2^52,2^52+1]
  for lo in edges do
    for hi in edges do
      for (a,b,n) in ([(0,1,1),(1,1,1),(1,2,16384),(0,16384,16384),
          (-1,1,1),(0,2,1),(1,0,1),(0,0,0),(0,1,16385)] : List (Int × Int × Int)) do
        IO.println s!"axis {lo} {hi} {a} {b} {n} {axisResult lo hi a b n}"
