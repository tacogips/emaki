import CodeIme

/-
  Vectors for the Code pane splice and settlement, all computed by the audited definitions of
  CodeIme.lean. Documents are hex UTF-8 bytes, "-" when empty.

    splice a z start stop insert rebuilt
    settle older budget before after refused depth effects retryDepth cancelDepth

  `older` is 1 when one earlier entry is retained. `refused` is 1 when the preview stays.
  The last two are the undo depths after the budget is restored and the settlement retried,
  and after the preview is cancelled instead.
-/

open Emaki.Workspace.CodeIme

def bytes (s : String) : List Nat := s.toUTF8.toList.map UInt8.toNat

def hexDigit (n : Nat) : Char := "0123456789abcdef".toList.getD n '?'

def hex (s : List Nat) : String :=
  if s.isEmpty then "-"
  else String.ofList (s.flatMap fun b => [hexDigit (b / 16), hexDigit (b % 16)])

def pairs : List (String × String) :=
  [("¢", "Ģ"), ("ab¢cd", "abĢcd"), ("À", "Ā"), ("aなz", "aんz"), ("A😀Z", "A😁Z"),
   ("😀😀", "😀😁😀"), ("😀", "😀😀"), ("", ""), ("", "a¢"), ("a¢", ""), ("same ¢", "same ¢"),
   ("aaa", "aaaa"), ("aaaa", "aa"), ("éé", "é"), ("¢¢¢", "¢Ģ¢"), ("A😀é Z", "A😀かなZ")]

def spliceVector (p : String × String) : String :=
  let a := bytes p.1
  let z := bytes p.2
  let r := replacement a z
  s!"splice {hex a} {hex z} {r.start} {r.stop} {hex r.insert} {hex (spliced a r)}"

def seed : String := "A😀e\u0301Z"

/- The documents of the replayed scenarios: without an older entry the kana replace the
accented letter, with one that letter has already become "x" and the kana follow it. -/
def scenarios : List (Bool × String × String) :=
  [(false, seed, "A😀かなZ"), (true, "A😀xZ", "A😀xかなZ"), (false, seed, seed)]

def large : Nat := 33554432

def settleVectors : List String := Id.run do
  let mut out : List String := []
  for (older, before, after) in scenarios do
    let older_entry := (bytes seed, bytes "A😀xZ")
    let newest := charge (bytes before).length (bytes after).length
    let earlier := cost List.length older_entry
    for budget in [0, newest - 1, newest, newest + earlier - 1, newest + earlier] do
      let start : Budgeted (List Nat) :=
        { committed := bytes before, preview := some (bytes after),
          undo := if older then [older_entry] else [], redo := [], effects := 0 }
      let done := settleIn budget List.length start
      let retried := settleIn large List.length done
      let refused := if done.preview.isSome then 1 else 0
      out := out ++ [s!"settle {if older then 1 else 0} {budget} {hex (bytes before)} {hex (bytes after)} {refused} {done.undo.length} {done.effects} {retried.undo.length} {start.undo.length}"]
  return out

def main : IO Unit := do
  for p in pairs do IO.println (spliceVector p)
  for l in settleVectors do IO.println l
