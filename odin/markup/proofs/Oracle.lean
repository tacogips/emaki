import Verified

/-
  Vector generator for odin/markup/oracle. Every expected value is computed by the audited
  definitions of Verified.lean; nothing here is an independent reimplementation.

  Line formats (one vector per line, single spaces; "-" is an empty hex string):

    step   i n p s w           stepWidth i n p s = w
    budget used cap amount b   admitD used cap amount = b (0/1)
    merge  have last at b      pieceMerges have last at = b (0/1)
    lf     hex count           lfCount of the bytes
    split  hex,hex,... total   the sum of lfCount over the disjoint chunks
    doc    hex line off        a document whose last paragraph starts after the earlier chunks:
                               its anchor line is the LF count of the consumed prefix and its
                               anchor offset is the prefix length (the last chunk is "Z")
    roman  hex value           romanValue of the digits (bytes in reading order)
    cont   an ae av bn be bv ok xn xv yn yv
                               continues of (numbering, enclosure, value) pairs; the result
                               fields are 0 when ok = 0
-/

open Emaki.Markup

def hexDigit (n : Nat) : Char :=
  if n < 10 then Char.ofNat (48 + n) else Char.ofNat (87 + n)

def hexByte (b : Nat) : String :=
  String.singleton (hexDigit (b / 16)) ++ String.singleton (hexDigit (b % 16))

def hexOf (bs : List Nat) : String :=
  if bs.isEmpty then "-" else String.join (bs.map hexByte)

def bit (b : Bool) : String := if b then "1" else "0"

def maxInt : Nat := 9223372036854775807

def smalls : List Nat := [0, 1, 2, 3, 4, 5]

def stepVectors : List String := Id.run do
  let mut out : List String := []
  for i in smalls do
    for n in smalls do
      for p in smalls do
        for s in smalls do
          out := out ++ [s!"step {i} {n} {p} {s} {stepWidth i n p s}"]
  -- directed vectors at the signed maximum and next to it
  let big : List (Nat × Nat × Nat × Nat) :=
    [(0, maxInt, maxInt, 1), (0, maxInt, 0, 4), (maxInt - 1, maxInt, 5, 3),
     (maxInt - 1, maxInt, 0, 0), (maxInt, maxInt, 1, 1), (0, maxInt, maxInt - 1, 2),
     (maxInt - 3, maxInt, 4, 4), (maxInt - 3, maxInt, 5, 4), (maxInt - 3, maxInt, 5, 5)]
  for (i, n, p, s) in big do
    out := out ++ [s!"step {i} {n} {p} {s} {stepWidth i n p s}"]
  return out

def budgetVectors : List String := Id.run do
  let mut out : List String := []
  for used in smalls do
    for cap in smalls do
      for amount in smalls do
        out := out ++ [s!"budget {used} {cap} {amount} {bit (admitD used cap amount)}"]
  let big : List (Nat × Nat × Nat) :=
    [(maxInt, maxInt, 0), (maxInt, maxInt, 1), (0, maxInt, maxInt), (1, maxInt, maxInt),
     (maxInt - 1, maxInt, 1), (maxInt - 1, maxInt, 2)]
  for (u, c, a) in big do
    out := out ++ [s!"budget {u} {c} {a} {bit (admitD u c a)}"]
  return out

def mergeVectors : List String := Id.run do
  let mut out : List String := []
  for h in [false, true] do
    for l in [0, 1, 2, 3] do
      for a in [0, 1, 2, 3] do
        out := out ++ [s!"merge {bit h} {l} {a} {bit (pieceMerges h l a)}"]
  return out

-- UTF-8 bytes of 日本語 and 😀 are written out by hand.
def jp : List Nat := [0xE6, 0x97, 0xA5, 0xE6, 0x9C, 0xAC, 0xE8, 0xAA, 0x9E]
def emoji : List Nat := [0xF0, 0x9F, 0x98, 0x80]

def lfSamples : List (List Nat) :=
  [[], [10], [13, 10], [97, 10, 10, 98], [10, 10, 10], [13], [13, 13, 10], jp, jp ++ [13, 10] ++ jp,
   emoji ++ [10] ++ emoji, [0, 10, 0]]

def lfVectors : List String :=
  lfSamples.map (fun bs => s!"lf {hexOf bs} {lfCount bs}")

def splitSamples : List (List (List Nat)) :=
  [[[97, 10], [98, 10], [99]], [[10], [10], [10]], [[13], [10]], [jp, [13, 10], jp, [10]],
   [[], [10], []]]

def splitVectors : List String :=
  splitSamples.map (fun cs =>
    s!"split {String.intercalate "," (cs.map hexOf)} {lines 0 cs}")

-- Documents: earlier chunks each end with a blank line, then the paragraph "Z".
def blankLf : List Nat := [10, 10]
def blankCrlf : List Nat := [13, 10, 13, 10]

def docChunks : List (List (List Nat)) :=
  [[], [[97] ++ blankLf], [[97] ++ blankLf, [98] ++ blankLf], [[97] ++ blankCrlf, [98] ++ blankCrlf],
   [jp ++ blankLf, emoji ++ blankCrlf], [[97, 10, 98] ++ blankLf, [99] ++ blankLf],
   [[10], [97] ++ blankLf], [[97] ++ blankLf, [10], [10], [98] ++ blankLf],
   [jp ++ [13, 10] ++ jp ++ blankCrlf, [97] ++ blankLf]]

def docVectors : List String :=
  docChunks.map (fun cs =>
    let prefixBytes := cs.flatten
    let src := prefixBytes ++ [90]
    s!"doc {hexOf src} {lines 0 cs} {prefixBytes.length}")

def romanLower : List Nat := [105, 118, 120, 108, 99, 100, 109]

def romanStrings : List (List Nat) :=
  let ones := romanLower.map (fun a => [a])
  let twos := romanLower.flatMap (fun a => romanLower.map (fun b => [a, b]))
  let threes := twos.flatMap (fun s => romanLower.map (fun c => s ++ [c]))
  ones ++ twos ++ threes ++
    [List.replicate 13 105, List.replicate 13 109, [109, 99, 109, 120, 99, 105, 118]]

def romanVectors : List String :=
  romanStrings.map (fun bs => s!"roman {hexOf bs} {romanValue bs.reverse}")

def contA : List Nat := (List.range 26).map (· + 1) ++ [50, 100, 500, 1000]

def contVectors : List String := Id.run do
  let mut out : List String := []
  for an in [0, 1, 2, 3, 4] do
    for ae in [0, 1, 2] do
      for bn in [0, 1, 2, 3, 4] do
        for be in [ae, (ae + 1) % 3] do
          for av in contA do
            for bv in ([1, 5, 10, av + 1, 100] : List Nat).eraseDups do
              let r := match continues ⟨an, ae, av⟩ ⟨bn, be, bv⟩ with
                | some (x, y) => s!"1 {x.num} {x.val} {y.num} {y.val}"
                | none => "0 0 0 0 0"
              out := out ++ [s!"cont {an} {ae} {av} {bn} {be} {bv} {r}"]
  return out

def attrCode (s : Attr) : Nat := Attr.all.findIdx (· == s)

/-- The complete table of `attr_step`. -/
def attrVectors : List String :=
  Attr.all.flatMap (fun s => (List.range 256).map (fun c =>
    s!"attr {attrCode s} {c} {attrCode (attrStep s c)}"))

def pipeWords : Nat → List (List Nat)
  | 0 => [[]]
  | n + 1 => (pipeWords n).flatMap (fun w => [124, 92, 97].map (· :: w))

def pipeVectors : List String :=
  ((List.range 7).flatMap pipeWords ++
    [jp ++ [124, 92, 124] ++ emoji, List.replicate 31 92 ++ [124, 124],
     List.replicate 32 92 ++ [124]]).map fun bs =>
    let cuts := pipeCuts false 0 bs
    let offsets := if cuts.isEmpty then "-" else String.intercalate "," (cuts.map toString)
    s!"pipe {hexOf bs} {offsets}"

def main : IO Unit := do
  for l in stepVectors ++ budgetVectors ++ mergeVectors ++ lfVectors ++ splitVectors ++ docVectors ++
      romanVectors ++ contVectors ++ attrVectors ++ pipeVectors do
    IO.println l
