import Verified
open CatalogView

/-
  Evaluates the proved definitions of Verified.lean on case lines read from stdin and prints one
  result line per case, echoing the input tokens. check.py compares these lines with the public
  Odin procedures and with an independent Python reference, case by case.

    W START STOP ID LENGTH        window_slot       result  S OFFSET | N
    F START STOP COLS FOCUS DIR   focus_step        DIR 0 left 1 right 2 up 3 down
    N S R D H M                   nearest_offset    result  integer
-/

def dirOf : Nat → Option Dir
  | 0 => some Dir.left
  | 1 => some Dir.right
  | 2 => some Dir.up
  | 3 => some Dir.down
  | _ => none

def showOpt : Option Nat → String
  | none => "N"
  | some v => "S " ++ toString v

def evalLine : List String → Except String String
  | ["W", a, b, c, d] => do
      let some s := a.toNat? | throw "bad start"
      let some e := b.toNat? | throw "bad stop"
      let some i := c.toNat? | throw "bad id"
      let some l := d.toNat? | throw "bad length"
      pure ("W " ++ a ++ " " ++ b ++ " " ++ c ++ " " ++ d ++ " = " ++ showOpt (windowSlot s e i l))
  | ["F", a, b, c, d, e] => do
      let some s := a.toNat? | throw "bad start"
      let some t := b.toNat? | throw "bad stop"
      let some k := c.toNat? | throw "bad cols"
      let some f := d.toNat? | throw "bad focus"
      let some dn := e.toNat? | throw "bad dir"
      let some dir := dirOf dn | throw "bad dir"
      pure ("F " ++ a ++ " " ++ b ++ " " ++ c ++ " " ++ d ++ " " ++ e ++ " = " ++
        showOpt (focusStep s t k f dir))
  | ["N", a, b, c, d, e] => do
      let some s := a.toInt? | throw "bad s"
      let some r := b.toInt? | throw "bad row"
      let some st := c.toInt? | throw "bad stride"
      let some h := d.toInt? | throw "bad height"
      let some m := e.toInt? | throw "bad max"
      let lo := r * st
      let hi := (r + 1) * st
      pure ("N " ++ a ++ " " ++ b ++ " " ++ c ++ " " ++ d ++ " " ++ e ++ " = " ++
        toString (nearestAB s lo hi h m))
  | _ => throw "unknown case line"

partial def loop (h : IO.FS.Stream) (n : Nat) : IO UInt32 := do
  let line ← h.getLine
  if line.isEmpty then
    IO.eprintln ("oracle: cases=" ++ toString n)
    return 0
  let t : String := line.map (fun c => if c == '\n' || c == '\r' || c == '\t' then ' ' else c)
  let toks := (t.splitOn " ").filter (fun x => x ≠ "")
  if toks.isEmpty then
    loop h n
  else
    match evalLine toks with
    | .ok s =>
        IO.println s
        loop h (n + 1)
    | .error e =>
        IO.eprintln ("oracle: " ++ e ++ ": " ++ String.intercalate " " toks)
        return 1

def main : IO UInt32 := do
  let stdin ← IO.getStdin
  loop stdin 0
