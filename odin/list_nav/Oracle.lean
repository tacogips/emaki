import ListNav
open ListNav

/-
  Evaluates the proved definitions of ListNav.lean on case lines read from
  stdin and prints `ID RESULT` per case. check.py compares these lines with
  the public Odin procedures case by case. Usage:
    lean --run Oracle.lean INT_BITS < cases.txt
  Every operand and result must be representable in INT_BITS signed bits.

  Case lines (tokens separated by single spaces):
    K ID NAME MASK COMPOSING        key routing, MASK nonzero means modified
    S ID CUR N FORWARD              step, CUR is - for nil
    A ID QHEX SHOWNHEX SEL N        activation, equality of the injective hex
                                    encodings is byte equality, . is empty
    F ID MATCHES NONEMPTY SEL N     activation with caller flags
-/

def inRange (lo hi v : Int) : Bool := decide (lo ≤ v ∧ v ≤ hi)

def optOk (lo hi : Int) (o : Option Int) : Bool :=
  match o with
  | none => true
  | some v => inRange lo hi v

def parseOpt (s : String) : Option (Option Int) :=
  if s == "-" then some none else (s.toInt?).map some

def bit (s : String) : Option Bool :=
  if s == "0" then some false else if s == "1" then some true else none

def cmdText : Cmd → String
  | .pass => "P"
  | .up => "U"
  | .down => "D"
  | .activate => "A"

def keyOf (s : String) : Key :=
  if s == "up" then Key.up
  else if s == "down" then Key.down
  else if s == "enter" then Key.enter
  else Key.other

def showOpt : Option Int → String
  | none => "-"
  | some v => toString v

def evalLine (lo hi : Int) : List String → Except String String
  | ["K", cid, name, mask, comp] => do
      let some m := mask.toNat? | throw "bad mask"
      let some c := bit comp | throw "bad flag"
      pure (cid ++ " " ++ cmdText (listKey (keyOf name) (m != 0) c))
  | ["S", cid, cur, n, fwd] => do
      let some c := parseOpt cur | throw "bad selection"
      let some nn := n.toInt? | throw "bad length"
      let some f := bit fwd | throw "bad flag"
      unless optOk lo hi c && inRange lo hi nn do throw "operand out of range"
      let r := step c nn f
      unless optOk lo hi r do throw "result out of range"
      pure (cid ++ " " ++ showOpt r)
  | ["A", cid, q, shown, s, n] => do
      let some c := parseOpt s | throw "bad selection"
      let some nn := n.toInt? | throw "bad length"
      unless optOk lo hi c && inRange lo hi nn do throw "operand out of range"
      let r := activation (q == shown) (q != ".") c nn
      unless optOk lo hi r do throw "result out of range"
      pure (cid ++ " " ++ showOpt r)
  | ["F", cid, m, ne, s, n] => do
      let some mm := bit m | throw "bad flag"
      let some nne := bit ne | throw "bad flag"
      let some c := parseOpt s | throw "bad selection"
      let some nn := n.toInt? | throw "bad length"
      unless optOk lo hi c && inRange lo hi nn do throw "operand out of range"
      let r := activation mm nne c nn
      unless optOk lo hi r do throw "result out of range"
      pure (cid ++ " " ++ showOpt r)
  | _ => throw "unknown case family"

def main (args : List String) : IO UInt32 := do
  let some bits := args.head?.bind String.toNat? | do
      IO.eprintln "usage: Oracle INT_BITS"
      return 2
  let lo : Int := -((2 : Int) ^ (bits - 1))
  let hi : Int := (2 : Int) ^ (bits - 1) - 1
  let stdin ← IO.getStdin
  let out ← IO.getStdout
  let mut bad : Nat := 0
  let mut done : Nat := 0
  repeat
    let raw ← stdin.getLine
    if raw.isEmpty then break
    let line := (raw.splitOn "\n").headD ""
    let t := (line.splitOn " ").filter (fun s => s != "")
    if t.isEmpty then continue
    match evalLine lo hi t with
    | .ok s =>
      out.putStrLn s
      done := done + 1
    | .error e =>
      IO.eprintln s!"ERR {line}: {e}"
      bad := bad + 1
  out.flush
  IO.eprintln s!"oracle: cases={done} bad={bad} bits={bits}"
  return (if bad == 0 && done > 0 then 0 else 1)
