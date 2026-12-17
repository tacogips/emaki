import Verified

/-
  Vector generator for the cache oracle test. Every expected value is computed by the audited
  definitions of Verified.lean; nothing here reimplements them.

  Line formats (single spaces, "-" is an empty list, "x" is rejection):

    plan COUNT ENTRY TOTAL USED CHARGE QUEUE K NEWQUEUE NEWBYTES
        plan l queue used charge = some K, the queue after is NEWQUEUE (retained suffix, then the
        candidate) and its exact byte count NEWBYTES; or `x - x` when rejected
    fold LIMIT LENGTHS RESULT
        chargeOf limit lengths 0 = some RESULT, or `x`
-/

open Emaki.MarkupCache

def maxInt : Nat := 9223372036854775807
def E : Nat := 8388608
def T : Nat := 16777216

def csv (xs : List Nat) : String :=
  if xs.isEmpty then "-" else String.intercalate "," (xs.map toString)

def planVector (l : Limits) (cs : List Nat) (used charge : Nat) : String :=
  let head := s!"plan {l.count} {l.entry} {l.total} {used} {charge} {csv cs}"
  match plan l cs used charge with
  | none => s!"{head} x - x"
  | some k =>
    let q := cs.drop k ++ [charge]
    s!"{head} {k} {csv q} {sumL q}"

def pv (l : Limits) (cs : List Nat) (charge : Nat) : String :=
  planVector l cs (sumL cs) charge

def foldVector (limit : Nat) (ns : List Nat) : String :=
  match chargeOf limit ns 0 with
  | none => s!"fold {limit} {csv ns} x"
  | some s => s!"fold {limit} {csv ns} {s}"

def prod : Limits := ⟨32, E, T⟩
def design : Limits := ⟨2, 18, 27⟩
def huge : Limits := ⟨2, maxInt, maxInt⟩

def planVectors : List String :=
  -- empty queue around the entry limit
  [0, 1, E - 1, E, E + 1].map (pv prod []) ++
  -- zero-cost entries against the count cap
  [pv prod (List.replicate 31 0) 0, pv prod (List.replicate 32 0) 0, pv prod (List.replicate 32 0) 1,
   pv prod (List.replicate 32 0) E, pv prod (List.replicate 31 0) E] ++
  -- two maximal entries fill the aggregate budget
  [pv prod [E, E] 0, pv prod [E, E] 1, pv prod [E, E] E, pv prod [E, E - 1] 1, pv prod [E, E - 1] 2,
   pv prod [E, E - 1] E, pv prod [E - 1, E] E, pv prod [E, 1] E, pv prod [E, 1] (E - 1)] ++
  -- several zero heads before two large pages, and split pages
  [pv prod [0, 0, 0, E, E] 1, pv prod [0, 0, 0, E, E] E, pv prod [0, 0, 0, E, E] 0,
   pv prod [E, 0, 0, E] 1, pv prod [4194304, 4194304, 4194304, 4194304] 4194305] ++
  -- the design limits (2, 18, 27)
  [pv design [] 0, pv design [] 9, pv design [] 18, pv design [] 19, pv design [0, 0] 0,
   pv design [18, 9] 9, pv design [9, 18] 18, pv design [9, 18] 19, pv design [18] 9, pv design [18, 9] 0,
   pv design [9, 9] 18, pv design [0, 18] 18, pv design [0, 9] 18, pv design [0, 0] 18] ++
  -- native scalar guards at the signed maximum
  [pv huge [] 0, pv huge [] maxInt, pv huge [maxInt] 0, pv huge [maxInt] 1, pv huge [maxInt - 1] 1,
   pv huge [maxInt - 1] 2, pv huge [0, maxInt] 1, pv huge [1, maxInt - 1] 1, pv huge [1, maxInt - 1] 2] ++
  -- inconsistent or oversized input is rejected without eviction
  [planVector prod [5] 4 1, planVector prod [5] 6 1, planVector prod [E, E, 1] (2 * E + 1) 1,
   planVector prod (List.replicate 33 0) 0 0, planVector prod [] 1 0, planVector prod [] (T + 1) 0,
   planVector ⟨0, E, T⟩ [] 0 0, planVector ⟨33, E, T⟩ [] 0 0, planVector ⟨2, T + 1, T⟩ [] 0 0]

def foldVectors : List String :=
  [foldVector E [], foldVector E [E], foldVector E [E, 1], foldVector E [E - 1, 1], foldVector E [1, E - 1],
   foldVector E [0, 0, 0], foldVector E [E + 1], foldVector E [4194304, 4194304], foldVector E [4194304, 4194305],
   foldVector 27 [9, 18], foldVector 27 [9, 19], foldVector 27 [18, 9], foldVector 27 [27], foldVector 27 [28],
   foldVector 27 [0, 27], foldVector 27 [27, 0], foldVector 27 [27, 1],
   foldVector maxInt [maxInt], foldVector maxInt [maxInt - 1, 1], foldVector maxInt [maxInt, 1],
   foldVector maxInt [maxInt, 0], foldVector maxInt [maxInt - 1, 2]]

def main : IO Unit := do
  for l in planVectors ++ foldVectors do
    IO.println l
