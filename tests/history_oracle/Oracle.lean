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
/-- A saturation row runs the cached-counter model and prints both live stacks, oldest first. -/
def runCached (budget : Nat) (ops : List Nat) : String :=
  let step (c : History.Cached) (op : Nat) : History.Cached :=
    if op == 0 then { c with hist := (c.hist.undo.map Prod.snd).getD c.hist }
    else if op == 1 then { c with hist := (c.hist.redo.map Prod.snd).getD c.hist }
    else c.push { beforeDoc := [], afterDoc := [], beforeSel := {anchor := 0, head := 0}, afterSel := {anchor := 0, head := 0}, bytes := op }
  let c := ops.foldl step { hist := History.History.empty budget, total := 0 }
  let charges (es : List History.HistoryEntry) := " ".intercalate (es.reverse.map (toString ·.bytes))
  s!"[{charges c.hist.done}] [{charges c.hist.undone}] {c.total} {bit c.hist.reduced}"
def main : IO Unit := do
  let input ← IO.getStdin
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    let text := line.trimAscii.toString
    let result := match text.splitOn " " with
      | "cached" :: budget :: ops => runCached budget.toNat! (ops.map String.toNat!)
      | _ => runHistory text
    if result.isEmpty then throw (IO.userError "invalid history row")
    IO.println result
