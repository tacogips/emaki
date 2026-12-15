import Verified
open PageCatalog

/-
  Evaluates the proved definitions of Verified.lean on case lines read from a
  file and prints `ID RESULT` per case. check.py compares these rows with the
  public Odin procedures (compare/main.odin) case by case. Usage:
    lean --run Oracle.lean CASES
  Only IO lives here; every computed value comes from Verified.lean.

  Case lines (single spaces, decimal numbers):
    A ID COUNT START END INDEX          absolutePage            -> V | -
    L ID COUNT START END PAGE           localPage               -> V | -
    P ID COUNT START END COLS A B       pagesForRows            -> LO HI | -
    W ID COUNT START END COLS ROW       rowPages                -> LO HI | -
    V ID COUNT START END COLS SCROLL H  visibleRows then pagesForRows at card 120,
                                        gap 0 (stride 160)      -> F L LO HI | -
    N ID K                              norm k, norm (1024 - k) -> X Y
  Canonical documents come from `canon` (the `document` constructor).
-/

def doc (count s e : Nat) : Doc := canon count s e

def pair? : Option (Nat × Nat) → String → String
  | some (a, b), id => s!"{id} {a} {b}"
  | none, id => s!"{id} -"

def one? : Option Nat → String → String
  | some v, id => s!"{id} {v}"
  | none, id => s!"{id} -"

def evalLine : List String → Except String String
  | ["A", id, count, s, e, i] => do
      let some c := count.toNat? | throw "bad count"
      let some s' := s.toNat? | throw "bad start"
      let some e' := e.toNat? | throw "bad end"
      let some i' := i.toNat? | throw "bad index"
      pure (one? (absolutePage (doc c s' e') i') id)
  | ["L", id, count, s, e, p] => do
      let some c := count.toNat? | throw "bad count"
      let some s' := s.toNat? | throw "bad start"
      let some e' := e.toNat? | throw "bad end"
      let some p' := p.toNat? | throw "bad page"
      pure (one? (localPage (doc c s' e') p') id)
  | ["P", id, count, s, e, cols, a, b] => do
      let some c := count.toNat? | throw "bad count"
      let some s' := s.toNat? | throw "bad start"
      let some e' := e.toNat? | throw "bad end"
      let some k := cols.toNat? | throw "bad cols"
      let some a' := a.toNat? | throw "bad a"
      let some b' := b.toNat? | throw "bad b"
      pure (pair? (pagesForRows (doc c s' e') k a' b') id)
  | ["W", id, count, s, e, cols, r] => do
      let some c := count.toNat? | throw "bad count"
      let some s' := s.toNat? | throw "bad start"
      let some e' := e.toNat? | throw "bad end"
      let some k := cols.toNat? | throw "bad cols"
      let some r' := r.toNat? | throw "bad row"
      pure (pair? (rowPages (doc c s' e') k r') id)
  | ["V", id, count, s, e, cols, scroll, h] => do
      let some c := count.toNat? | throw "bad count"
      let some s' := s.toNat? | throw "bad start"
      let some e' := e.toNat? | throw "bad end"
      let some k := cols.toNat? | throw "bad cols"
      let some sc := scroll.toNat? | throw "bad scroll"
      let some hh := h.toNat? | throw "bad height"
      let d := doc c s' e'
      if k = 0 then
        pure s!"{id} -"
      else
        let (f, l) := visibleRows (d.stop - d.start) k sc hh 160
        match pagesForRows d k f l with
        | some (lo, hi) => pure s!"{id} {f} {l} {lo} {hi}"
        | none => pure s!"{id} -"
  | ["N", id, k] => do
      let some kk := k.toInt? | throw "bad k"
      pure s!"{id} {norm kk} {norm (1024 - kk)}"
  | _ => throw "unknown case family"

def main (args : List String) : IO UInt32 := do
  let some path := args.head? | do
      IO.eprintln "usage: Oracle CASES"
      return 2
  let text ← IO.FS.readFile path
  let out ← IO.getStdout
  let mut bad : Nat := 0
  let mut done : Nat := 0
  for raw in text.splitOn "\n" do
    let t := (raw.splitOn " ").filter (fun s => s != "")
    if t.isEmpty then
      continue
    match evalLine t with
    | .ok s =>
      out.putStrLn s
      done := done + 1
    | .error e =>
      IO.eprintln s!"ERR {raw}: {e}"
      bad := bad + 1
  out.flush
  IO.eprintln s!"oracle: cases={done} bad={bad}"
  return (if bad == 0 && done > 0 then 0 else 1)
