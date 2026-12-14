import Offsets
open Emaki.Mac

def prefixes : Array String := #["", "é\n", "日本語\r\n", "😀😀\n"]
def segments : Array String := #["", "text", "a😀猫", "e\u0301", "👩‍💻\t🦎",
  String.ofList ([0, 127, 128, 2047, 2048].map Char.ofNat),
  String.ofList ([65535, 65536, 1114111].map Char.ofNat)]

def main : IO Unit := do
  for pre in prefixes do
    for segment in segments do
      let translate := docTr pre.toList segment.toList
      for start in [:13] do
        for count in [:13] do
          match translate start, translate (start + count) with
          | some a, some b => IO.println s!"{a} {b}"
          | _, _ => IO.println "invalid"
