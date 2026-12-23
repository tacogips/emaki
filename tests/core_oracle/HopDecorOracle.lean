import Decor

/-
  Independent Lean stream of the seeded hop and decor rows of
  lean_oracle/hop_decor.rs at 6937479. It advances its own seed and builds its
  own inputs and answers. Nothing is read from the Odin driver. Decor answers
  come from the reviewed model in odin/decor/proofs/Decor.lean on scalar
  indices. Each line is `input TAB answer`.
-/

open Emaki.Decor

def advance (s : UInt64) : UInt64 :=
  let s := s ^^^ (s <<< 13)
  let s := s ^^^ (s >>> 7)
  s ^^^ (s <<< 17)

def seeds : Nat → UInt64 → List Nat
  | 0, _ => []
  | n + 1, s =>
    let next := advance s
    next.toNat :: seeds n next

def nums (xs : List Nat) : String := " ".intercalate (xs.map toString)

def alphabet : List Char := "asdghklqwertyuiopzxcvbnmfj".toList

/-- Expand the last leaf into its children until there are enough, then truncate. -/
partial def expand (count : Nat) (labels : List (List Char)) : List (List Char) :=
  if count ≤ labels.length then labels.take count else
    match labels.getLast? with
    | none => []
    | some last => expand count (labels.dropLast ++ alphabet.map (fun k => last ++ [k]))

abbrev Pairs := List (Nat × List Char)

def encodePairs (pairs : Pairs) : List Nat :=
  pairs.flatMap fun (p, l) => p :: l.length :: l.map Char.toNat

inductive Step where
  | pending (pairs : Pairs)
  | jump (pos : Nat)
  | cancel

def feed : Pairs → List Char → Step
  | pairs, [] => .pending pairs
  | pairs, key :: rest =>
    let next : Pairs := pairs.filterMap fun (p, l) =>
      match l with
      | head :: tail => if head == key then some (p, tail) else none
      | [] => none
    if next.isEmpty then .cancel else
      match next.find? (fun x => x.2.isEmpty) with
      | some hit => .jump hit.1
      | none => feed next rest

def encodeStep : Step → String
  | .pending pairs => nums (0 :: pairs.length :: encodePairs pairs)
  | .jump pos => nums [1, pos]
  | .cancel => "2"

/-- Word targets of `漢` followed by copies of ` word` sit at scalar 2 + 5r. -/
def hopRow (i seed : Nat) : String :=
  let count := 3 + seed % 35
  let labels := expand count (alphabet.map (fun k => [k]))
  let pairs : Pairs := ((List.range count).zip labels).map fun (r, l) => (2 + 5 * r, l)
  let picked := labels.getD ((seed / 2 ^ 8) % count) []
  let keys : List Char := match i % 4 with
    | 0 => []
    | 1 => picked.take 1
    | 2 => picked
    | _ => ['!']
  let input := nums (count :: encodePairs pairs ++ keys.length :: keys.map Char.toNat)
  s!"{input}\t{encodeStep (feed pairs keys)}"

/-- Nine scalar boundaries of `a漢😀bc￼de` and one inserted scalar. -/
def decorRow (i seed : Nat) : String :=
  let a := seed % 9
  let b := (seed / 2 ^ 8) % 9
  let c := (seed / 2 ^ 16) % 9
  let d := (seed / 2 ^ 24) % 9
  let f := min a b
  let t := max a b
  let mf := min c d
  let mt := max c d
  let keep := i % 2 == 0
  let alpha := 250 * ((seed / 2 ^ 32) % 5)
  let beta := 250 * ((seed / 2 ^ 40) % 5)
  let opacity := combineOpacity alpha beta
  let answer := match mapMark ⟨f, t, 1⟩ ⟨mf, mt, keep, 0⟩ with
    | some m => nums [1, m.fromPos, m.toPos, opacity]
    | none => nums [0, opacity]
  s!"{nums [f, t, mf, mt, if keep then 1 else 0, alpha, beta]}\t{answer}"

def emit (row : Nat → Nat → String) : IO Unit := do
  for (i, seed) in (List.range 240).zip (seeds 240 0x0123456789abcdef) do
    IO.println (row i seed)

def main (args : List String) : IO UInt32 := do
  match args with
  | ["hop"] => emit hopRow; return 0
  | ["decor"] => emit decorRow; return 0
  | _ => IO.eprintln "usage: HopDecorOracle.lean hop|decor"; return 2
