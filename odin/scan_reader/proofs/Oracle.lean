import Verified

/-
  Oracle.lean: the only IO driver. It prints machine-readable rows computed from the
  definitions of `Verified.lean`. The tests under `tests/scan_reader` recompute every row
  with the production procedures of `order.odin` and compare every field.

  Row grammar (single spaces, the value follows the last " = "):
    ext <name> = 1|0
    stem <name> = <n>
    order <name>,<name>,... = <rank>,<rank>,...   ranks in input order
  The first line is `# counts ext=n stem=n order=n`.
-/

open Emaki.ScanReader

def bytesOf (s : String) : Bytes := s.toUTF8.toList.map (fun b => b.toNat)

def b2n (b : Bool) : Nat := if b then 1 else 0

def names : List String :=
  [ "a.png", "a.PNG", "a.jpg", "a.JPG", "a.jpeg", "A.b.JpEg", "a.webp", "a.WEBP", "10.JPG", "2.png",
    ".png", "a.png.", "a.", "a", ".", "..", "a.txt", "a.pngx", "a.pn", "x.ocr.json", "猫.PNG", "猫 の ページ.jpeg",
    "a.b.c.webp", "..png", ".a.png", "png", "a.jpg.bak", "a. png", "a.JpG" ]

def orders : List (List String) :=
  [ ["10.JPG", "2.png", "A.b.JpEg", "a.WEBP"],
    ["a.WEBP", "A.b.JpEg", "2.png", "10.JPG"],
    ["b.png", "a.png", "c.png"],
    ["a.png", "a.jpg", "a.jpeg", "a.webp", "a.PNG"],
    ["a.png", "a.b.png", "a.a.png", "a-.png", "a_.png"],
    ["猫.png", "z.png", "é.png", "e.png"],
    ["page 10.png", "page 2.png", "page 1.png"],
    ["x.png"] ]

def orderRow (l : List String) : String :=
  let paths := l.map bytesOf
  let ranks := paths.map (fun p => rank paths p)
  s!"order {String.intercalate "," l} = {String.intercalate "," (ranks.map toString)}"

def main : IO Unit := do
  let ext := names.map (fun n => s!"ext {n} = {b2n (isImage (bytesOf n))}")
  let stem := (names.filter (fun n => isImage (bytesOf n))).map (fun n => s!"stem {n} = {stemLen (bytesOf n)}")
  let ord := orders.map orderRow
  IO.println s!"# counts ext={ext.length} stem={stem.length} order={ord.length}"
  for r in ext do IO.println r
  for r in stem do IO.println r
  for r in ord do IO.println r
