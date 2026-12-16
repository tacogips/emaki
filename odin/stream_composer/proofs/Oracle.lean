import Verified

open Emaki.StreamComposer

def bit (b : Bool) : Nat := if b then 1 else 0
def gateNum : Gate → Nat | .blocked => 0 | .empty => 1 | .send => 2
def actionNum : Action → Nat | .publish => 0 | .clear => 1 | .discard => 2
def releaseNum : Release → Nat | .hold => 0 | .complete => 1 | .abandon => 2

def row (name : String) (xs : List Nat) : IO Unit :=
  IO.println (String.intercalate "\t" (name :: xs.map toString))

def flags : List Bool := [false, true]
def max64 : Nat := 18446744073709551615
def limit : Nat := 9223372036854775807 / 20

def main : IO Unit := do
  let mut id := 0
  for ready in flags do
    for marked in flags do
      for bytes in [0, 1, max64] do
        row "submit_gate" [id, bit ready, bit marked, bytes, gateNum (submitGate ready marked bytes)]
        id := id + 1
  id := 0
  for n in [0, 1, max64 - 1, max64] do
    let (i, after, ok) := issue n max64
    row "issue" [id, n, i, after, bit ok]
    id := id + 1
  id := 0
  for found in flags do
    for assistant in flags do
      for streaming in flags do
        row "live" [id, bit found, bit assistant, bit streaming, bit (live found assistant streaming)]
        id := id + 1
  id := 0
  for ok in flags do
    for residual in flags do
      row "settle_submit" [id, bit ok, bit residual, actionNum (settle ok residual)]
      id := id + 1
  id := 0
  for (a, b) in [(0, 0), (1, 2), (limit - 1, 1), (limit, 1), (1, limit), (max64, max64)] do
    let (points, ok) := extent a b limit
    row "extent" [id, a, b, points, bit ok]
    id := id + 1
  id := 0
  for h in [0, 1, 2, 3, 4294967295] do
    let (upper, lower) := split h
    row "split" [id, h, upper, lower]
    id := id + 1
  id := 0
  for (want, total, viewport, follow) in [(0, 0, 0, false), (7, 5, 9, false), (2, 10, 3, false), (8, 10, 3, false), (2, 10, 3, true), (max64, max64, 0, false)] do
    row "clamp_top" [id, want, total, viewport, bit follow, clampTop want total viewport follow]
    id := id + 1
  id := 0
  for m in flags do
    for e in flags do
      for r in flags do
        for s in flags do
          for c in flags do
            row "retire" [id, bit m, bit e, bit r, bit s, bit c, releaseNum (retire m e r s c)]
            id := id + 1
