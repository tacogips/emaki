import Verified

/-
  Oracle.lean: the only IO driver. It prints machine-readable rows computed from the
  definitions of `Verified.lean`; `page_images` package tests recompute each row with the
  production procedures in `arith.odin` and compare every field.

  Row grammar (single spaces):  <id> <op> <inputs...> = <outputs...>
  The first line is `# counts op=n ...`; the comparator checks it against the rows it saw.
  A word-step miss is written `-` in the hit position.
-/

open Emaki.PageImages

def tagName : Tag → String
  | .ok => "ok"
  | .cancelled => "cancelled"
  | .outOfRange => "page_out_of_range"
  | .zeroAxis => "zero_axis"
  | .overflow => "overflow"

def b2n (b : Bool) : Nat := if b then 1 else 0

def numberFrom (op : String) : Nat → List String → List String
  | _, [] => []
  | i, x :: xs => s!"{op}-{i} {x}" :: numberFrom op (i + 1) xs

def number (op : String) (ls : List String) : List String := numberFrom op 0 ls

def cross2 (xs ys : List Nat) : List (Nat × Nat) :=
  xs.flatMap (fun x => ys.map (fun y => (x, y)))

def u32max : Nat := 4294967295
def u64max : Nat := 18446744073709551615

def sizes : List Nat :=
  [0, 1, 2, 24, 32, 1024, 1025, 4095, 4096, 4097, 16383, 16384, 16385, 65536, 100000, u32max]

def admitRows : List String :=
  (cross2 sizes sizes).map fun (w, h) =>
    let t := targetAdmit w h
    let bytes := if t = Tag.ok then targetBytes w h else 0
    s!"admit {w} {h} = {tagName t} {bytes}"

def smallSizes : List Nat := [0, 1, 32, 16384, 16385, u32max]

def entryRows : List String :=
  ([false, true].flatMap fun c =>
    [false, true].flatMap fun p =>
      (cross2 smallSizes smallSizes).map fun (w, h) =>
        s!"entry {b2n c} {b2n p} {w} {h} = {tagName (renderEntry c p w h)}")

def axes : List Nat := [1, 2, 3, 7, 40, 100, 400, 2000, 32768]
def targets : List Nat := [1, 2, 7, 100, 16384]

def edgeRows : List String :=
  let fixed : List (Nat × Nat × Nat × Nat) :=
    [(4000, 3000, 32, 24), (400, 100, 100, 100), (2000, 40, 40, 40), (12, 16, 120, 160),
     (7, 3, 2, 2), (3000, 4000, 24, 32), (16, 12, 160, 120), (3, 7, 2, 2)]
  let grid := (cross2 axes axes).flatMap fun (d, e) =>
    (cross2 targets targets).map fun (w, h) => (d, e, w, h)
  (fixed ++ grid).map fun (d, e, w, h) =>
    s!"edge {d} {e} {w} {h} = {thumbEdge d e w h}"

def bytes : List Nat := (List.range 256)

def unpremulRows : List String :=
  bytes.flatMap fun p => bytes.map fun a => s!"unpremul {p} {a} = {unpremul p a}"

def hitStr : Option Nat → String
  | none => "-"
  | some n => toString n

def wstepRows : List String :=
  let lens := [0, 1, 3, 7, 10]
  let hits : List (Option Nat) := [none, some 0, some 1, some 3, some 6, some 10, some 11]
  let wls := [0, 1, 3, 7, 11]
  lens.flatMap fun len =>
    (List.range (len + 2)).flatMap fun c =>
      hits.flatMap fun hit =>
        wls.map fun wl =>
          match wordStep len c hit wl with
          | none => s!"wstep {len} {c} {hitStr hit} {wl} = 0 0 0 {c}"
          | some (s, e, n) => s!"wstep {len} {c} {hitStr hit} {wl} = 1 {s} {e} {n}"

def counts : List Nat :=
  [0, 1, 2, 4294967296, u64max - 2, u64max - 1, u64max]

def retainRows : List String :=
  counts.map fun old =>
    match retainDecision old with
    | none => s!"retain {old} = 0 {old}"
    | some nv => s!"retain {old} = 1 {nv}"

def dropRows : List String :=
  counts.map fun old =>
    match dropDecision old with
    | none => s!"drop {old} = 0 0 0"
    | some (nv, last) => s!"drop {old} = 1 {b2n last} {nv}"

def offsetRows : List String :=
  let small :=
    (cross2 [1, 2, 3, 4] [1, 2, 3, 4]).flatMap fun (w, h) =>
      (cross2 (List.range 6) (List.range 6)).map fun (x, y) => (w, h, x, y)
  let big : List (Nat × Nat × Nat × Nat) :=
    [(16384, 1024, 16383, 1023), (16384, 1024, 16384, 0), (16384, 1024, 0, 1024), (4096, 4096, 4095, 4095)]
  (small ++ big).map fun (w, h, x, y) =>
    if x < w ∧ y < h then s!"offset {w} {h} {x} {y} = 1 {4 * (y * w + x)}"
    else s!"offset {w} {h} {x} {y} = 0 0"

def capVals : List Nat := [0, 1, 2, 9223372036854775808, u64max]

def capacityRows : List String :=
  capVals.flatMap fun used =>
    capVals.flatMap fun add =>
      capVals.map fun limit =>
        s!"capacity {used} {add} {limit} = {b2n (decide (used ≤ limit ∧ add ≤ limit - used))}"

def srcVals : List Nat := [0, 1, 2, 2048, 2049, 8192, 8193, 32767, 32768, 32769]

def srcRows : List String :=
  (cross2 srcVals srcVals).map fun (w, h) =>
    s!"srcadmit {w} {h} = {b2n (decide (0 < w ∧ 0 < h ∧ w ≤ 32768 ∧ h ≤ 32768 ∧ w * h ≤ 67108864))}"

def main : IO Unit := do
  let groups : List (String × List String) :=
    [("admit", admitRows), ("entry", entryRows), ("edge", edgeRows), ("unpremul", unpremulRows),
     ("wstep", wstepRows), ("retain", retainRows), ("drop", dropRows), ("offset", offsetRows),
     ("capacity", capacityRows), ("srcadmit", srcRows)]
  let header := groups.foldl (fun acc (op, rows) => acc ++ s!" {op}={rows.length}") "# counts"
  IO.println header
  for (op, rows) in groups do
    for r in number op rows do
      IO.println r
