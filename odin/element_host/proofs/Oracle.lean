/-
  Vector generator for odin/element_host. Deliberately independent of Verified.lean: the
  definitions below are written separately (a closed-form offset formula instead of the
  accumulator recursion, and a list-difference queue instead of the filter) so that agreement
  between the proofs, this oracle and production is evidence rather than a tautology.

  Lines (single spaces; lists are comma separated, `-` is empty):

    offset  <literal byte lengths> <anchor offsets>
              first length may be 0; every later length is at least 1 (it contains the line ending
              that precedes its anchor)
    fifo    <n> <retired ids> <fifo ids>
              n mounted rows, ids 0..n-1, mounted in id order and deleted by one report
    restore <f> <l> <r> <retired ids> <fifo ids>
              f tombstones (ids 0..f-1), l live mounts (ids 100..), one report keeps only fifo[r]
              (r >= f means none is restored)
-/

def tomb : Nat := 16

def csv (xs : List Nat) : String :=
  if xs.isEmpty then "-" else String.intercalate "," (xs.map toString)

-- closed form: position k = (sum of the first k+1 lengths) + 3 * k
def sumFirst (lens : List Nat) (n : Nat) : Nat := (lens.take n).foldl (· + ·) 0

def offsets (lens : List Nat) : List Nat :=
  (List.range lens.length).map (fun k => sumFirst lens (k + 1) + 3 * k)

def offsetVec (lens : List Nat) : String :=
  s!"offset {csv lens} {csv (offsets lens)}"

def split (q : List Nat) : List Nat × List Nat :=
  let keep := if q.length > tomb then tomb else q.length
  (q.take (q.length - keep), q.drop (q.length - keep))

def fifoVec (n : Nat) : String :=
  let (ret, kept) := split (List.range n)
  s!"fifo {n} {csv ret} {csv kept}"

def restoreVec (f l r : Nat) : String :=
  let fifo := List.range f
  let live := (List.range l).map (fun i => i + 100)
  let restored := if r < f then [r] else []
  let kept := fifo.filter (fun x => !(restored.contains x))
  let (ret, tail) := split (kept ++ live)
  s!"restore {f} {l} {r} {csv ret} {csv tail}"

def offsetLens : List (List Nat) :=
  [[0], [1], [2], [5], [0, 1], [3, 1], [0, 2], [2, 2, 2], [0, 1, 1], [10, 1, 7, 2],
   [1, 1, 1, 1, 1, 1, 1, 1], [1000, 1, 1000], [0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
   [4, 30, 2, 9, 1, 1, 64]]

def fifoSizes : List Nat := [0, 1, 2, 3, 14, 15, 16, 17, 18, 31, 32, 33, 40, 64]

def restoreVectors : List String := Id.run do
  let mut out : List String := []
  for f in [0, 1, 2, 15, 16] do
    for l in [0, 1, 2, 3, 17] do
      for r in [0, 1, 15, 99] do
        out := out ++ [restoreVec f l r]
  return out

-- Independent decision for a single reported key. Numeric selectors encode valid UTF-8
-- byte strings; selectors 0/1 are equal-length unequal strings and 2 is a prefix.
def admissionVec (rev id queryRev queryId host kind payload : Nat) : String :=
  let decision := if host == 0 && rev == queryRev && id == queryId && kind == 0 && payload == 0 then 1 else 0
  s!"admit {rev} {id} {queryRev} {queryId} {host} {kind} {payload} {decision}"

def admissionVectors : List String := Id.run do
  let mut out := []
  for n in [0, 18446744073709551615] do
    out := out ++ [admissionVec n n n n 0 0 0,
      admissionVec n n n n 1 0 0, admissionVec n n n n 0 1 0,
      admissionVec n n n n 0 0 1, admissionVec n n n n 0 0 2]
  out := out ++ [admissionVec 0 0 1 0 0 0 0, admissionVec 0 0 0 1 0 0 0,
    admissionVec 18446744073709551615 18446744073709551615 0 18446744073709551615 0 0 0,
    admissionVec 18446744073709551615 18446744073709551615 18446744073709551615 0 0 0 0]
  return out

def allVectors : List String :=
  admissionVectors ++ (offsetLens.map offsetVec) ++ (fifoSizes.map fifoVec) ++ restoreVectors

def main : IO Unit := do
  for line in allVectors.eraseDups do
    IO.println line
