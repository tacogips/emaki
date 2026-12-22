import Verified

/- Prints `rate A B = R` rows from the proved definition. The vector program
   recomputes each row through the production probe. -/

open Emaki.FfmpegSource

def operands : List Nat :=
  [0, 1, 2, 3, 4, 5, 25, 29, 30, 31, 59, 60, 61, 1000, 1001, 30000, 60000,
   9223372036854775807, M - 1, M]

def rows : List String :=
  operands.flatMap fun a => operands.map fun b => s!"rate {a} {b} = {inferredRate a b}"

def main : IO Unit := do
  for row in rows do
    IO.println row
