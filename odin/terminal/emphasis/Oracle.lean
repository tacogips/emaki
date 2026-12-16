import Mapping

/- Output key, alpha, flags, omission and exact binary32 RGB payloads.
   FG is (216,222,233)/255. The consumer checks both incoming alpha values. -/

open Mapping

def fg : Nat × Nat × Nat := (1062787289, 1063182047, 1063905770)
def payloads : List (String × (Nat × Nat × Nat)) :=
  [("fg", fg), ("x", (1048576000, 1056964608, 1061158912)),
   ("black", (0, 0, 0)), ("white", (1065353216, 1065353216, 1065353216))]

def b2 (b : Bool) : String := if b then "1" else "0"

def rows : List String := Id.run do
  let mut out : List String := []
  for (name, rgb) in payloads do
    for h in [false, true] do
      for b in [false, true] do
        for i in [false, true] do
          let s : Style := { hidden := h, bold := b, italic := i, rgb := rgb, isFg := rgb == fg }
          let r := rowInk s
          out := out ++ [s!"{b2 h}{b2 b}{b2 i}.{name} {r.alpha} {r.flags} {b2 r.skip} {r.rgb.1} {r.rgb.2.1} {r.rgb.2.2}"]
  return out

def main : IO Unit := do
  for r in rows do
    IO.println r
