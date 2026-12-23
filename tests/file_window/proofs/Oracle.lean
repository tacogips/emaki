import Verified

/-
  Boundary vectors from the audited `step`. One line per case, all naturals:
    step phase request busy marked live base answer permitted nextPhase close release
  The Odin test compares every line with `lifecycle_step`.
-/

open Emaki.FileWindow

def bit (b : Bool) : String := if b then "1" else "0"

def phaseOf : Nat → Phase
  | 0 => Phase.live
  | 1 => Phase.closing
  | _ => Phase.released

def phaseCode : Phase → Nat
  | Phase.live => 0
  | Phase.closing => 1
  | Phase.released => 2

def requestOf : Nat → Request
  | 0 => Request.close
  | 1 => Request.complete
  | _ => Request.other

def answerOf : Nat → Answer
  | 0 => Answer.decline
  | 1 => Answer.accept
  | _ => Answer.failed

def bytesOf : Nat → List Nat
  | 0 => []
  | 1 => [97]
  | _ => [98]

def vectors : List String := Id.run do
  let mut out : List String := []
  for p in [0, 1, 2] do
    for r in [0, 1, 2] do
      for busy in [false, true] do
        for marked in [false, true] do
          for l in [0, 1, 2] do
            for k in [0, 1, 2] do
              for a in [0, 1, 2] do
                for perm in [false, true] do
                  let res := step ⟨phaseOf p, 7, bytesOf l, bytesOf k⟩ (requestOf r) ⟨busy, marked, answerOf a, perm⟩
                  out := out ++ [s!"step {p} {r} {bit busy} {bit marked} {l} {k} {a} {bit perm} {phaseCode res.1.phase} {bit res.2.close} {bit res.2.release}"]
  return out

def main : IO Unit := do
  for l in vectors do IO.println l
