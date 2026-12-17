import Verified

/-
  Vector generator for odin/document_host. Every expected value comes from the audited
  definitions of Verified.lean. Lines (single spaces, all Nat, booleans as 0/1):

    checked start len limit ok end
    fit     w h avail fit ok fw fh
    stack   total h limit ok sum
    floor   request position        over the fixed unit list [0,1,2,4,5,6,8]
    count   previous digit capped   (except absent count followed by zero)
    admission changed latest used expected (changed selects one identity field)
    window    clipTop clipBottom first last   over fixed bands [(0,10),(10,10),(25,10),(40,5)]
    inter     enc(ax0) enc(ay0) enc(ax1) enc(ay1) enc(bx0) enc(by0) enc(bx1) enc(by1) ok x0 y0 x1 y1
              (enc = value + 1000; ok box is the max/min intersection, fields 0 on miss)
    stop      case winner                     over the fixed StopKey cases below
-/

open Emaki.DocumentHost

def maxI32 : Nat := 2147483647
def maxU64 : Nat := 18446744073709551615

def bit (b : Bool) : String := if b then "1" else "0"

def checkedVec (s l lim : Nat) : String :=
  if checkedOk s l lim then s!"checked {s} {l} {lim} 1 {checkedEnd s l}"
  else s!"checked {s} {l} {lim} 0 0"

def fitVec (w h a : Nat) (f : Bool) : String :=
  if 1 ≤ w ∧ 1 ≤ h ∧ 1 ≤ a then
    let fw := fitW w a f
    s!"fit {w} {h} {a} {bit f} 1 {fw} {fitH h w fw}"
  else s!"fit {w} {h} {a} {bit f} 0 0 0"

def stackVec (t h lim : Nat) : String :=
  if stackOk t h lim then s!"stack {t} {h} {lim} 1 {t + h}" else s!"stack {t} {h} {lim} 0 0"

def units : List Nat := [0, 1, 2, 4, 5, 6, 8]

def floorVec (r : Nat) : String := s!"floor {r} {floorPos units (min r 8)}"

def checkedVectors : List String := Id.run do
  let mut out : List String := []
  for s in [0, 1, 5, 8, 9] do
    for l in [0, 1, 3, 8, 9] do
      for lim in [0, 5, 8] do
        out := out ++ [checkedVec s l lim]
  for (s, l) in [(maxU64, 0), (maxU64, 1), (maxU64 - 1, 1), (maxU64 - 1, 2), (0, maxU64), (1, maxU64)] do
    out := out ++ [checkedVec s l maxU64]
  return out

def fitVectors : List String := Id.run do
  let mut out : List String := []
  for w in [0, 1, 3, 20, 200, 1000] do
    for h in [0, 1, 7, 33] do
      for a in [0, 1, 20, 200, 4000] do
        for f in [false, true] do
          out := out ++ [fitVec w h a f]
  return out

def stackVectors : List String := Id.run do
  let mut out : List String := []
  for t in [0, 1, 100, maxI32 - 1, maxI32] do
    for h in [0, 1, 2, 100] do
      out := out ++ [stackVec t h maxI32]
  return out

def floorVectors : List String := (List.range 13).map floorVec

def countVectors : List String := Id.run do
  let mut out : List String := []
  for c in [0, 1, 9, 999, 1000, 9999, 10000] do
    for d in [0, 1, 5, 9] do
      if c != 0 || d != 0 then
        out := out ++ [s!"count {c} {d} {capCount c d}"]
  return out

def admissionVectors : List String := Id.run do
  let mut out : List String := []
  for changed in List.range 8 do
    let current : PublicationIdentity := ⟨1, 2, 3, 4, 5, if changed = 7 then 0 else 6⟩
    let candidate : PublicationIdentity := match changed with
      | 1 => { current with lifetime := 0 }
      | 2 => { current with sourceEpoch := 0 }
      | 3 => { current with generation := 0 }
      | 4 => { current with geometry := 0 }
      | 5 => { current with textRevision := 0 }
      | 6 => { current with serial := 0 }
      | _ => current
    for latest in [0, 6, 7] do
      for used in [false, true] do
        out := out ++ [s!"admission {changed} {latest} {bit used} {bit (admission current candidate latest used)}"]
  return out


def bandY : Nat → Int
  | 0 => 0
  | 1 => 10
  | 2 => 25
  | _ => 40

def bandH : Nat → Int
  | 3 => 5
  | _ => 10

/-- Cut indices of the fixed bands for a clip, by direct search (the
    production binary search in geometry.odin must agree on ordered bands). -/
def rowWindowVec (t b : Int) : String :=
  if ¬ t < b then s!"window {t + 1000} {b + 1000} 0 0"
  else
    let first := (List.range 4).findIdx (fun i => decide (t < bandY i + bandH i))
    let last := (List.range 4).findIdx (fun i => decide (b ≤ bandY i))
    s!"window {t + 1000} {b + 1000} {first} {last}"

def windowVectors : List String :=
  (List.range 12).flatMap (fun ti =>
    (List.range 13).map (fun bi =>
      rowWindowVec (Int.ofNat ti * 5 - 10) (Int.ofNat bi * 5 - 10)))

def enc (v : Int) : Nat := (v + 1000).toNat

def interVec (ax0 ay0 ax1 ay1 bx0 by0 bx1 by1 : Int) : String :=
  let x0 := max ax0 bx0
  let y0 := max ay0 by0
  let x1 := min ax1 bx1
  let y1 := min ay1 by1
  if x0 < x1 ∧ y0 < y1 then
    s!"inter {enc ax0} {enc ay0} {enc ax1} {enc ay1} {enc bx0} {enc by0} {enc bx1} {enc by1} 1 {enc x0} {enc y0} {enc x1} {enc y1}"
  else
    s!"inter {enc ax0} {enc ay0} {enc ax1} {enc ay1} {enc bx0} {enc by0} {enc bx1} {enc by1} 0 0 0 0 0"

def interVectors : List String := [
  interVec 0 0 10 10 5 5 20 20,
  interVec 0 0 10 10 10 0 20 10,
  interVec (-5) (-5) 5 5 0 0 3 3,
  interVec 0 0 0 0 0 0 10 10,
  interVec 5 5 5 9 0 0 10 10,
  interVec 0 0 10 10 20 20 30 30,
  interVec (-10) 0 (-5) 10 (-20) (-10) 0 10,
  interVec 3 3 3 3 3 3 3 3,
]

def stopCases : List (List StopKey) := [
  [⟨5, 10, 0, 0⟩, ⟨3, 20, 0, 1⟩, ⟨3, 15, 1, 2⟩],
  [⟨2, 10, 1, 0⟩, ⟨2, 10, 0, 5⟩, ⟨2, 10, 0, 3⟩],
  [⟨0, 5, 0, 0⟩],
  [⟨7, 1, 0, 2⟩, ⟨7, 1, 0, 1⟩, ⟨9, 0, 0, 0⟩],
]

def stopWinner (l : List StopKey) : Nat :=
  match chooseStop l with
  | some w => (l.findIdx (fun s => decide (s = w)))
  | none => 999

def stopVectors : List String :=
  (stopCases.zipIdx).map (fun (l, i) => s!"stop {i} {stopWinner l}")

def main : IO Unit := do
  for l in checkedVectors do IO.println l
  for l in fitVectors do IO.println l
  for l in stackVectors do IO.println l
  for l in floorVectors do IO.println l
  for l in countVectors do IO.println l
  for l in admissionVectors do IO.println l
  for l in windowVectors do IO.println l
  for l in interVectors do IO.println l
  for l in stopVectors do IO.println l
