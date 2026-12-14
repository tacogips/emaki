import Emaki.Doc
open Emaki
def runDoc (line : String) : String :=
  match (line.splitOn " ").map String.toNat! with
  | [f, t, pos, scalar] =>
    let e : Doc.Edit := { fromPos := f, toPos := t, insert := [Char.ofNat scalar] }
    let result := Doc.applyEdit ['a', '漢', '😀', 'b'] e
    let selection := (Doc.Selection.mk (pos + 2) pos).clamp 4
    let range := (Doc.Range.mk (min f pos) (max t pos)).mapThrough e
    " ".intercalate (([Doc.mapPos e .before pos, Doc.mapPos e .after pos, selection.anchor, selection.head, range.fromPos, range.toPos, result.length] ++ result.map Char.toNat).map toString)
  | _ => ""
def main : IO Unit := do
  let input ← IO.getStdin
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    let result := runDoc line.trimAscii.toString
    if result.isEmpty then throw (IO.userError "invalid document row")
    IO.println result
