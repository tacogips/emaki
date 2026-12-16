import Verified

/-
  Oracle.lean: prints tagged vectors computed from the definitions in Verified.lean.
  The parent package tests (test_lean_vectors) recompute every row with the production
  procedures in arithmetic.odin, scheduler.odin and odin/rich, and compare all fields.

  Line grammar (single spaces):  <op>-<n> <op> <inputs...> = <outputs...>
  The first line is `# counts op=n ...`; the comparator checks it against the rows read.
  IDs are unique by construction (<op>-<index>).
-/

open Emaki.MediaPlayback

def decName : Dec → String
  | .wait => "wait"
  | .show => "show"
  | .look => "look"

def kindName : Kind → String
  | .frame => "frame"
  | .eof => "eof"
  | .failure => "failure"

def b2n (b : Bool) : Nat := if b then 1 else 0

def numberFrom (op : String) : Nat → List String → List String
  | _, [] => []
  | i, x :: xs => s!"{op}-{i} {x}" :: numberFrom op (i + 1) xs

def number (op : String) (ls : List String) : List String := numberFrom op 0 ls

def cross2 (xs ys : List Nat) : List (Nat × Nat) :=
  xs.flatMap (fun x => ys.map (fun y => (x, y)))

def cross3 (xs ys zs : List Nat) : List (Nat × Nat × Nat) :=
  xs.flatMap (fun x => ys.flatMap (fun y => zs.map (fun z => (x, y, z))))

def slots : List Nat :=
  [0, 1, 2, 3, 9, 10, 11, 99, 100, 333, 1000, 4294967296, 9007199254740992,
   18446744073709551, 18446744073709552, M - 1, M]

def rates : List Nat := [1, 2, 3, 10, 24, 30, 60, 1000, U32]

def gridRows : List String :=
  (cross2 slots rates).map fun (s, r) => s!"grid {s} {r} = {grid s r}"

def posRows : List String :=
  (cross2 slots (0 :: rates)).map fun (s, r) => s!"posms {s} {r} = {positionMs s r}"

def nextRows : List String :=
  [0, 1, 2, 4294967295, M - 2, M - 1, M].map fun s =>
    match succChecked s with
    | none => s!"next {s} = none"
    | some n => s!"next {s} = {n}"

def durations : List Nat := [0, 1, 999, 1000, 1001, 2200, 4294967296, M]
def estRates : List Nat := [1, 10, 30, 1000, U32]

def estRows : List String :=
  (cross2 durations estRates).map fun (d, r) => s!"est {d} {r} = {estimate d r}"

def seekTimes : List Nat := [0, 1, 500, 550, 999, 1000, 5000, M]

def seekRows : List String :=
  (cross3 [0, 1000, 1001, 2200] [10, 30] seekTimes).map fun (d, r, t) =>
    s!"seek {d} {r} {t} = {seekSlot t r (estimate d r)}"

def dims : List Nat := [0, 1, 2, 3, 16, 4096, 4097, 8192, 16384, 16385, 100000, U32]

def layoutRows : List String :=
  (cross2 dims dims).map fun (w, h) =>
    if packedOk w h then s!"layout {w} {h} = ok {4 * w} {4 * w * h}"
    else if w = 0 ∨ h = 0 then s!"layout {w} {h} = metadata"
    else s!"layout {w} {h} = overflow"

def nlayoutRows : List String :=
  (cross3 [0, 1, 3, 16] [0, 1, 2, 5] [0, 3, 4, 11, 12, 16, 64]).flatMap fun (w, h, st) =>
    let need := (h - 1) * st + 4 * w
    [need, need + 1, need - 1, 0].map fun acc =>
      if paddedOk w h st acc then s!"nlayout {w} {h} {st} {acc} = ok"
      else if w = 0 ∨ h = 0 then s!"nlayout {w} {h} {st} {acc} = metadata"
      else if st < 4 * w then s!"nlayout {w} {h} {st} {acc} = metadata"
      else s!"nlayout {w} {h} {st} {acc} = truncated"

def decRows : List String :=
  (cross3 [0, 98, 99, 100, 101, 200, 201, 334, 667, 668, 1000, 5000] [0, 100, 200, 333] [0, 100, 333]).flatMap
    fun (e, p, o) =>
      [(1, false), (100, false), (334, false), (100, true), (334, true)].map fun (res, pin) =>
        s!"dec {e} {p} {o} {res} {b2n pin} = {decName (presentDecision e p o res pin)}"

def initRows : List String :=
  (cross2 [1, 2, 3, 10, 24, 30] [0, 1, 33, 34, 99, 100, 101, 201, 1000]).flatMap fun (r, e) =>
    [false, true].map fun pin =>
      -- first frame at the request start: due is zero, resolution is ceil(1000/r)
      let res := (1000 + r - 1) / r
      s!"init {r} {e} {b2n pin} = {decName (presentDecision e 0 0 res pin)}"

def wakeRows : List String :=
  (cross3 [1, 2, 3, 10, 30] [0, 1, 5, 99, 100, 333] [0, 1, 5, 98, 99, 100, 101, 201, 700]).filterMap
    fun (r, e1, e2) =>
      let due := grid 1 r
      if e1 < due && e1 ≤ e2 then some s!"wake {r} {e1} {e2} = {decName (wakeDecision e2 due)}"
      else none

def lookRows : List String :=
  [Kind.frame, Kind.eof, Kind.failure].flatMap fun k =>
    [false, true].map fun v =>
      let r := match lookahead k v with
        | .releaseCandidate => "release"
        | .showCandidate => "show"
      s!"look {kindName k} {b2n v} = {r}"

def dropRows : List String :=
  [Kind.frame, Kind.eof, Kind.failure].flatMap fun k =>
    [false, true].map fun v => s!"drop {kindName k} {b2n v} = {b2n (dropIfNewer k v)}"

def main : IO Unit := do
  let groups : List (String × List String) :=
    [("grid", number "grid" gridRows), ("posms", number "posms" posRows),
     ("next", number "next" nextRows), ("est", number "est" estRows),
     ("seek", number "seek" seekRows), ("layout", number "layout" layoutRows),
     ("nlayout", number "nlayout" nlayoutRows), ("dec", number "dec" decRows),
     ("init", number "init" initRows), ("wake", number "wake" wakeRows),
     ("look", number "look" lookRows), ("drop", number "drop" dropRows)]
  let counts := groups.map fun (n, rs) => s!"{n}={rs.length}"
  IO.println ("# counts " ++ " ".intercalate counts)
  for (_, rs) in groups do
    for r in rs do
      IO.println r
