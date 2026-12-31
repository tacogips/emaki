import Verified

/-
  Vector generator for the typeset oracle test. Every expected value is computed by the audited
  definitions of Verified.lean. Nothing here reimplements them.

  Line formats (single spaces, "-" is an empty list, "x" is rejection). Booleans print 1 or 0.

    fits USED CAP AMOUNT R
    mul A B CAP R                 R is the product or x
    scale PT R                    R is the pixel count or x
    dims W H R
    raw W H CHANNELS R            R is the raw size or x
    alloc LIVE REQUEST R
    axis FIXED EXPECTED ACTUAL R
    fixedh BYTES LINES R
    page PAGES PIXELS BYTES W H ENCODED R   R is the three new totals joined by commas, or x
    fold CAP LIVE LIST R          R is the final live size or x
    ordinal AUTO PREV NUMBER R    R is the ordinal or x
    usable CONTENT GUTTER R       R is the width or x
    wrap WIDTH AVAIL R            R is the line count or x
    pageset PAGES TOTALS R
    rerun OLD ALLOWED R
    allow DEADLINE LIMIT SPENT R  R is the effective deadline
-/

open Emaki.Typeset

def M : Nat := 18446744073709551615
def MI : Nat := 9223372036854775807

def b2 (b : Bool) : String := if b then "1" else "0"
def o2 (o : Option Nat) : String := match o with | none => "x" | some v => toString v

def csv (xs : List Nat) : String :=
  if xs.isEmpty then "-" else String.intercalate "," (xs.map toString)

def fitsV (u c a : Nat) : String := s!"fits {u} {c} {a} {b2 (fits u c a)}"
def mulV (a b c : Nat) : String := s!"mul {a} {b} {c} {o2 (mulCapped a b c)}"
def scaleV (p : Nat) : String := s!"scale {p} {o2 (scalePx p)}"
def dimsV (w h : Nat) : String := s!"dims {w} {h} {b2 (dimsOk w h)}"
def rawV (w h c : Nat) : String := s!"raw {w} {h} {c} {o2 (rawSize w h c)}"
def allocV (l r : Nat) : String := s!"alloc {l} {r} {b2 (allocAdmit l r)}"
def axisV (f : Bool) (e a : Nat) : String := s!"axis {b2 f} {e} {a} {b2 (axisMatches f e a)}"
def fixedV (b l : Nat) : String := s!"fixedh {b} {l} {b2 (useFixedHeight b l)}"

def pageV (p x b w h e : Nat) : String :=
  let r := match admitPage ⟨p, x, b⟩ w h e with
    | none => "x"
    | some t => s!"{t.pages},{t.pixels},{t.bytes}"
  s!"page {p} {x} {b} {w} {h} {e} {r}"

def foldV (cap live : Nat) (ns : List Nat) : String :=
  s!"fold {cap} {live} {csv ns} {o2 (foldCap cap live ns)}"

def fitsVectors : List String :=
  [fitsV 0 0 0, fitsV 0 0 1, fitsV 0 10 10, fitsV 0 10 11, fitsV 10 10 0, fitsV 10 10 1, fitsV 11 10 0,
   fitsV 5 10 5, fitsV 5 10 6, fitsV M M 0, fitsV M M 1, fitsV 0 M M, fitsV 1 M M, fitsV 1 M (M - 1),
   fitsV (M - 1) M 1, fitsV (M - 1) M 2, fitsV 0 M 0, fitsV MI MI 0, fitsV MI MI 1, fitsV (M - 1) (M - 1) 1,
   fitsV 0 maxAlloc maxAlloc, fitsV 1 maxAlloc maxAlloc]

def mulVectors : List String :=
  [mulV 0 0 0, mulV 0 M 0, mulV M 0 0, mulV 1 1 0, mulV 1 1 1, mulV 2 3 5, mulV 2 3 6, mulV 3 2 6,
   mulV M 1 M, mulV 1 M M, mulV M 2 M, mulV 2 M M, mulV M M M, mulV 4294967296 4294967296 M,
   mulV 4294967295 4294967297 M, mulV 4294967295 4294967296 M, mulV 4294967296 4294967295 M,
   mulV 3037000500 3037000500 M, mulV 8192 8192 maxPixels, mulV 4000 4000 maxPixels, mulV 4001 4000 maxPixels,
   mulV 8192 1953 maxPixels, mulV 8192 1954 maxPixels, mulV 1 maxPixels maxPixels, mulV 2 maxPixels maxPixels,
   mulV 0 M 5, mulV MI 2 M, mulV MI 3 M]

def scaleVectors : List String :=
  [scaleV 0, scaleV 1, scaleV 14, scaleV 480, scaleV 720, scaleV 4095, scaleV 4096, scaleV 4097, scaleV 8192,
   scaleV M, scaleV MI]

def dimsVectors : List String :=
  [dimsV 0 0, dimsV 0 1, dimsV 1 0, dimsV 1 1, dimsV 8192 8192, dimsV 8193 1, dimsV 1 8193, dimsV 8192 1,
   dimsV 1 8192, dimsV M M, dimsV M 1, dimsV 1 M, dimsV MI 1, dimsV 8191 8191, dimsV 960 1440]

def rawVectors : List String :=
  [rawV 1 1 1, rawV 1 1 4, rawV 1 1 0, rawV 1 1 5, rawV 0 1 1, rawV 1 0 1, rawV 960 1440 4, rawV 960 1440 3,
   rawV 960 1440 1, rawV 8192 8192 4, rawV 8192 8192 1, rawV 8192 1 4, rawV 1 8192 4, rawV 8193 1 4,
   rawV 1 8193 4, rawV 4000 4000 4, rawV 4000 2000 4, rawV 8000 2000 4, rawV 8000 1999 4, rawV 3999 4000 4,
   rawV M 1 4, rawV 1 M 4, rawV M M M, rawV 1 1 M, rawV 1 1 maxPixels, rawV 2000 8192 4, rawV 1953 8192 4,
   rawV 1954 8192 4, rawV 1953 8192 1]

def allocVectors : List String :=
  [allocV 0 0, allocV 0 maxAlloc, allocV 0 (maxAlloc + 1), allocV maxAlloc 0, allocV maxAlloc 1,
   allocV (maxAlloc - 1) 1, allocV (maxAlloc - 1) 2, allocV (maxAlloc + 1) 0, allocV M 0, allocV M 1,
   allocV 0 M, allocV 1 M, allocV (M - 1) 1, allocV MI MI, allocV 1048576 1048576]

def axisVectors : List String :=
  [axisV true 480 960, axisV true 480 959, axisV true 480 961, axisV true 720 1440, axisV true 0 0,
   axisV true 4096 8192, axisV true 4097 8194, axisV true 4097 8192, axisV true M (M - 1),
   axisV true 1 2, axisV true 1 3, axisV false 480 960, axisV false 480 962, axisV false 480 963,
   axisV false 480 1, axisV false 480 0, axisV false 0 1, axisV false 0 2, axisV false 0 3, axisV false 4096 8194,
   axisV false 4096 8195, axisV false 4097 1, axisV false M M, axisV false 1 M, axisV false 14 56, axisV false 14 58,
   axisV false 14 59]

def fixedVectors : List String :=
  [fixedV 0 0, fixedV 3000 60, fixedV 3001 60, fixedV 3000 61, fixedV 3001 61, fixedV 2999 59, fixedV 0 61,
   fixedV 3001 0, fixedV M 0, fixedV 0 M, fixedV M M, fixedV 3000 0, fixedV 0 60]

def pageVectors : List String :=
  [pageV 0 0 0 1 1 1, pageV 0 0 0 0 1 1, pageV 0 0 0 1 0 1, pageV 0 0 0 1 1 0, pageV 0 0 0 8192 8192 1,
   pageV 0 0 0 4000 4000 1, pageV 0 0 0 4000 4001 1, pageV 0 0 0 8192 1953 1, pageV 0 0 0 8192 1954 1,
   pageV 31 0 0 1 1 1, pageV 32 0 0 1 1 1, pageV 33 0 0 1 1 1, pageV 31 15999999 0 1 1 1,
   pageV 31 15999999 0 1 2 1, pageV 0 16000000 0 1 1 1, pageV 0 0 maxPngTotal 1 1 1,
   pageV 0 0 (maxPngTotal - 1) 1 1 1, pageV 0 0 (maxPngTotal - 1) 1 1 2, pageV 0 0 0 1 1 maxPngTotal,
   pageV 0 0 0 1 1 (maxPngTotal + 1), pageV 0 0 1 1 1 maxPngTotal, pageV 5 100 200 960 1440 12345,
   pageV 0 0 0 M 1 1, pageV 0 0 0 1 M 1, pageV 0 0 0 M M 1, pageV 0 0 0 1 1 M, pageV 0 0 M 1 1 1,
   pageV 0 M 0 1 1 1, pageV M 0 0 1 1 1, pageV 0 0 0 4294967296 4294967296 1,
   pageV 31 0 0 8192 1953 1, pageV 0 8000000 0 4000 2000 1, pageV 0 8000001 0 4000 2000 1]

def foldVectors : List String :=
  [foldV 10 0 [], foldV 10 0 [10], foldV 10 0 [11], foldV 10 0 [5, 5], foldV 10 0 [5, 6], foldV 10 0 [0, 0, 0],
   foldV 10 10 [0], foldV 10 10 [1], foldV 10 11 [], foldV 10 11 [0], foldV maxEmit 0 [maxEmit],
   foldV maxEmit 0 [maxEmit, 1], foldV maxEmit 0 [524288, 524288], foldV maxEmit 0 [524288, 524289],
   foldV maxEmit 1 [maxEmit - 1], foldV maxEmit 1 [maxEmit], foldV maxNodes 0 (List.replicate 65536 1),
   foldV maxNodes 0 (List.replicate 65537 1), foldV maxAlloc 0 [maxAlloc], foldV maxAlloc 0 [maxAlloc, 1],
   foldV maxAlloc 0 [80000000, 80000000], foldV maxAlloc 0 [80000000, 87772160, 1], foldV maxAlloc 0 [87772160, 80000000],
   foldV M 0 [M], foldV M 0 [M, 1], foldV M 0 [M - 1, 1], foldV M 0 [M - 1, 2], foldV M 1 [M - 1],
   foldV M 1 [M], foldV M 0 [M, 0], foldV M M [0], foldV M M [1], foldV MI 0 [MI, MI], foldV MI 0 [MI, MI, 1],
   foldV M 0 [MI, MI, 1], foldV M 0 [MI, MI, 2], foldV M 0 [4294967296, 4294967296, M - 8589934592],
   foldV M 0 [4294967296, 4294967296, M - 8589934591], foldV maxPixels 0 [8000000, 8000000],
   foldV maxPixels 0 [8000000, 8000001], foldV maxDecode 0 [32000000, 32000000], foldV maxDecode 0 [32000000, 32000001]]

def ordinalV (a : Bool) (p n : Nat) : String := s!"ordinal {b2 a} {p} {n} {o2 (itemOrdinal a p n)}"
def usableV (c g : Nat) : String := s!"usable {c} {g} {o2 (usableWidth c g)}"
def wrapV (w a : Nat) : String := s!"wrap {w} {a} {o2 (wrapLines w a)}"

def ordinalVectors : List String :=
  [ordinalV true 0 0, ordinalV true 1 0, ordinalV true 4095 0, ordinalV true 4096 0, ordinalV true 4097 0,
   ordinalV true M 0, ordinalV false 0 0, ordinalV false 0 1, ordinalV false 0 4096, ordinalV false 0 4097,
   ordinalV false 0 M, ordinalV false M 7, ordinalV true MI M]

def usableVectors : List String :=
  [usableV 0 0, usableV 1 0, usableV 452 40, usableV 452 120, usableV 452 451, usableV 452 452, usableV 452 453,
   usableV 0 M, usableV M 0, usableV M M, usableV M (M - 1), usableV (M - 1) M]

def wrapVectors : List String :=
  [wrapV 0 0, wrapV 1 0, wrapV 0 332, wrapV 1 332, wrapV 332 332, wrapV 333 332, wrapV 664 332, wrapV 665 332,
   wrapV M 1, wrapV M 2, wrapV M M, wrapV (M - 1) M, wrapV 1 M, wrapV M 0]

def pagesetV (files : List (Nat × Nat)) : String :=
  let total := (files.headD (0, 0)).2
  s!"pageset {csv (files.map Prod.fst)} {csv (files.map Prod.snd)} {b2 (pageSet files total)}"

def rerunV (old new : Nat) : String := s!"rerun {old} {new} {b2 (rerun old new)}"

def allowV (deadline limit spent : Nat) : String :=
  s!"allow {deadline} {limit} {spent} {allowance deadline limit spent}"

def guardVectors : List String :=
  [pagesetV [], pagesetV [(1, 1)], pagesetV [(1, 2)], pagesetV [(2, 2), (1, 2)],
   pagesetV [(1, 2), (1, 2)], pagesetV [(2, 2), (1, 1)], pagesetV [(0, 1)],
   pagesetV [(1, 0)], pagesetV [(2, 1)], pagesetV [(1, M)], pagesetV [(M, 1)],
   pagesetV ((List.range 32).map (fun p => (p + 1, 32))),
   pagesetV ((List.range 33).map (fun p => (p + 1, 33))),
   rerunV 0 0, rerunV 0 1, rerunV 1 1, rerunV 1 2, rerunV 1 3, rerunV 50 100,
   rerunV 50 101, rerunV M M, rerunV MI M, rerunV (MI + 1) M, rerunV MI (M - 1),
   allowV 0 0 0, allowV 1 0 0, allowV 0 1 0, allowV 10 20 10, allowV 10 20 11,
   allowV 10 20 20, allowV 10 20 21, allowV M M M, allowV M M 0, allowV M M 1, allowV M M (M - 1)]

def main : IO Unit := do
  for l in fitsVectors ++ mulVectors ++ scaleVectors ++ dimsVectors ++ rawVectors ++ allocVectors ++
      axisVectors ++ fixedVectors ++ pageVectors ++ foldVectors ++ ordinalVectors ++ usableVectors ++
      wrapVectors ++ guardVectors do
    IO.println l
