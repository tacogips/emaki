import odin.heightmap.proofs.Heightmap
open Emaki
def runHeightmap (line : String) : String :=
  match (line.splitOn " ").map String.toNat! with
  | [lh, count, block, above, below, th, query, y, scroll, viewport] =>
    let hm : Heightmap.Heightmap := { lineHeight := lh, lineCount := count, blocks := [{line := block, above, below, textHeight := some th}] }
    let (l, region) := hm.lineAtHeight y
    let r := match region with | .above => 0 | .text => 1 | .below => 2
    let (first, last) := hm.visibleRange scroll viewport
    s!"{hm.lineTop query} {hm.totalHeight} {l} {r} {first} {last} {Heightmap.clampScroll hm.totalHeight viewport scroll}"
  | _ => ""

def main : IO Unit := do
  let input ← IO.getStdin
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    let result := runHeightmap line.trimAscii.toString
    if result.isEmpty then throw (IO.userError "invalid heightmap row")
    IO.println result
