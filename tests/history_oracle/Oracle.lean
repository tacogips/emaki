import Emaki.History
open Emaki
def bit (b : Bool) : Nat := if b then 1 else 0
def runHistory (line : String) : String :=
  match (line.splitOn " ").map String.toNat! with
  | budget :: ops =>
    let step (h : History.History) (op : Nat) : History.History :=
      if op == 0 then (h.undo.map Prod.snd).getD h
      else if op == 1 then (h.redo.map Prod.snd).getD h
      else h.push { beforeDoc := [], afterDoc := [], beforeSel := {anchor := 0, head := 0}, afterSel := {anchor := 0, head := 0}, bytes := op }
    let h := ops.foldl step (History.History.empty budget)
    s!"{h.done.length} {h.undone.length} {h.totalBytes} {bit h.reduced}"
  | _ => ""
def main : IO Unit := do
  let input ← IO.getStdin
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    let result := runHistory line.trimAscii.toString
    if result.isEmpty then throw (IO.userError "invalid history row")
    IO.println result
