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

def entries : List Nat → List Heightmap.BlockEntry
  | line :: above :: below :: th :: rest => {line, above, below, textHeight := some th} :: entries rest
  | _ => []

/-- A list row: every line start and the total, then per height `0..total+1` the inverse and the
visible range from that scroll position. -/
def runList (lh count viewport : Nat) (rest : List Nat) : String :=
  let hm : Heightmap.Heightmap := { lineHeight := lh, lineCount := count, blocks := entries rest }
  let starts := (List.range (count + 1)).map hm.lineStart
  let queries := (List.range (hm.totalHeight + 2)).flatMap fun y =>
    let (l, region) := hm.lineAtHeight y
    let r := match region with | .above => 0 | .text => 1 | .below => 2
    let (first, last) := hm.visibleRange y viewport
    [l, r, first, last]
  " ".intercalate ((starts ++ queries).map toString)

def main : IO Unit := do
  let input ← IO.getStdin
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    let text := line.trimAscii.toString
    let result := match text.splitOn " " with
      | "list" :: lh :: count :: viewport :: rest =>
        runList lh.toNat! count.toNat! viewport.toNat! (rest.map String.toNat!)
      | _ => runHeightmap text
    if result.isEmpty then throw (IO.userError "invalid heightmap row")
    IO.println result
