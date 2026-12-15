import Verified

/-
  Vector generator for odin/document_view. Every expected value comes from the audited
  definitions of Verified.lean. Lines (single spaces, all Nat; booleans as 0/1):

    extend   cursor lines sep len lf limit ok start end first count
    localize a b s e ok la lb
    anchor   bottom hasEntry first count rel absLine docLines kind line
             kind: 0 bottom, 1 noLines, 2 entry, 3 absolute, 4 overflow

  A failing decision prints zeros after `ok = 0`. The Odin test compares status and every field
  against the private production helpers.
-/

open Emaki.DocumentView

def maxInt : Nat := 9223372036854775807

def bit (b : Bool) : String := if b then "1" else "0"

def kindNum : AKind → Nat
  | .bottom => 0
  | .noLines => 1
  | .entry => 2
  | .absolute => 3
  | .overflow => 4

def extendVec (cursor lines sep len lf limit : Nat) : String :=
  if extendOk cursor lines sep len lf limit then
    s!"extend {cursor} {lines} {sep} {len} {lf} {limit} 1 {extStart cursor sep} {extEnd cursor sep len} {lines} {extCount lf}"
  else
    s!"extend {cursor} {lines} {sep} {len} {lf} {limit} 0 0 0 0 0"

def localizeVec (a b s e : Nat) : String :=
  match localize a b s e with
  | some (la, lb) => s!"localize {a} {b} {s} {e} 1 {la} {lb}"
  | none => s!"localize {a} {b} {s} {e} 0 0 0"

def anchorVec (bottom he : Bool) (first count rel absLine docLines : Nat) : String :=
  let k := anchorKind bottom he first count rel docLines
  let line := anchorLine absLine first count rel docLines k
  s!"anchor {bit bottom} {bit he} {first} {count} {rel} {absLine} {docLines} {kindNum k} {line}"

def extendVectors : List String := Id.run do
  let mut out : List String := []
  for cursor in [0, 1, 2, 5] do
    for lines in [0, 1, 5] do
      for sep in [0, 1] do
        for len in [0, 1, 5, 7] do
          for lf in [0, 1, 4] do
            for limit in [5, 8, 100] do
              out := out ++ [extendVec cursor lines sep len lf limit]
  -- directed vectors at the signed maximum and next to it, plus the documented "ab" successor
  let big : List (Nat × Nat × Nat × Nat × Nat × Nat) :=
    [(2, 1, 1, 9, 1, maxInt), (0, 0, 0, 0, 0, maxInt), (maxInt, 0, 1, 0, 0, maxInt),
     (maxInt - 1, 0, 1, 0, 0, maxInt), (maxInt - 1, 0, 1, 1, 0, maxInt), (0, 0, 0, maxInt, 0, maxInt),
     (0, 0, 0, maxInt + 1, 0, maxInt), (0, maxInt - 1, 0, 0, 0, maxInt), (0, maxInt, 0, 0, 0, maxInt),
     (0, 0, 0, 0, maxInt, maxInt), (0, 0, 0, 0, maxInt - 1, maxInt), (0, 0, 0, 0, 0, 0)]
  for (c, l, s, n, lf, lim) in big do
    out := out ++ [extendVec c l s n lf lim]
  return out

def localizeVectors : List String := Id.run do
  let mut out : List String := []
  for a in [0, 1, 2, 3, 4] do
    for b in [0, 1, 2, 3, 4] do
      for s in [0, 1, 2, 3, 4] do
        for e in [0, 1, 2, 3, 4] do
          out := out ++ [localizeVec a b s e]
  out := out ++ [localizeVec maxInt maxInt 0 maxInt, localizeVec maxInt maxInt 1 maxInt,
                 localizeVec 18446744073709551615 18446744073709551615 0 18446744073709551615]
  return out

def anchorVectors : List String := Id.run do
  let mut out : List String := []
  for bottom in [false, true] do
    for he in [false, true] do
      for first in [0, 4, 9, u64max] do
        for count in [0, 1, 2, 5] do
          for rel in [0, 1, 3, u64max] do
            for absLine in [0, 7, 20] do
              for docLines in [0, 1, 10] do
                out := out ++ [anchorVec bottom he first count rel absLine docLines]
  return out

def main : IO Unit := do
  for l in extendVectors do IO.println l
  for l in localizeVectors do IO.println l
  for l in anchorVectors do IO.println l
