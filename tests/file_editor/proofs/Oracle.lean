import Verified

/-
  Vector generator for odin/file_editor. Every expected value comes from the audited
  definitions of Verified.lean. Lines (single spaces, all Nat, booleans as 0/1):

    discard dirty force choice result          choice: 0 decline, 1 accept, 2 failed
    auth    live granted requested target result   operations: 0 open, 1 save,
                                                   2 saveAsExisting, 3 saveAsCreate
    ticket  pending pid pgen id gen owner result
    dirty   a b result                         a and b are small byte-string codes:
                                               0 "", 1 "a", 2 "ab", 3 "b"

  The Odin test compares each result with the public production decision.
-/

open Emaki.FileEditor

def bit (b : Bool) : String := if b then "1" else "0"

def choiceOf : Nat → Choice
  | 0 => Choice.decline
  | 1 => Choice.accept
  | _ => Choice.failed

def opOf : Nat → Op
  | 0 => Op.openDoc
  | 1 => Op.save
  | 2 => Op.saveAsExisting
  | _ => Op.saveAsCreate

def bytesOf : Nat → List Nat
  | 0 => []
  | 1 => [97]
  | 2 => [97, 98]
  | _ => [98]

def discardVectors : List String := Id.run do
  let mut out : List String := []
  for dirty in [false, true] do
    for force in [false, true] do
      for c in [0, 1, 2] do
        out := out ++ [s!"discard {bit dirty} {bit force} {c} {bit (discardPermitted dirty force (choiceOf c))}"]
  return out

def authVectors : List String := Id.run do
  let mut out : List String := []
  for live in [false, true] do
    for g in [0, 1, 2, 3] do
      for r in [0, 1, 2, 3] do
        for t in [false, true] do
          out := out ++ [s!"auth {bit live} {g} {r} {bit t} {bit (writeAuthorized live (opOf g) (opOf r) t)}"]
  return out

def ticketVectors : List String := Id.run do
  let mut out : List String := []
  for p in [false, true] do
    for pid in [0, 3] do
      for pgen in [1, 2] do
        for id in [0, 3, 4] do
          for gen in [1, 2] do
            for o in [false, true] do
              out := out ++ [s!"ticket {bit p} {pid} {pgen} {id} {gen} {bit o} {bit (ticketValid p pid pgen id gen o)}"]
  return out

def dirtyVectors : List String := Id.run do
  let mut out : List String := []
  for a in [0, 1, 2, 3] do
    for b in [0, 1, 2, 3] do
      out := out ++ [s!"dirty {a} {b} {bit (isDirty (bytesOf a) (bytesOf b))}"]
  return out

def main : IO Unit := do
  for l in discardVectors do IO.println l
  for l in authVectors do IO.println l
  for l in ticketVectors do IO.println l
  for l in dirtyVectors do IO.println l
