import Std

namespace SpacePaint

-- Integer side of admission, after checked finite ceil. Zero means rejection.
def raster (w h : Nat) : Nat :=
  if 0 < w ∧ w ≤ 4096 ∧ 0 < h ∧ h ≤ 4096 then 4 * w * h else 0

theorem raster_exact (w h : Nat) (ok : raster w h ≠ 0) :
    0 < w ∧ w ≤ 4096 ∧ 0 < h ∧ h ≤ 4096 ∧
    raster w h = 4 * w * h ∧ raster w h ≤ 67108864 := by
  by_cases a : 0 < w ∧ w ≤ 4096 ∧ 0 < h ∧ h ≤ 4096
  · rw [raster, ite_eq_left a]
    exact ⟨a.1, a.2.1, a.2.2.1, a.2.2.2, rfl,
      Nat.mul_le_mul (Nat.mul_le_mul_left 4 a.2.1) a.2.2.2⟩
  · simp [raster, a] at ok

structure Usage where
  count : Nat
  bytes : Nat
  deriving DecidableEq

-- One bank, including invalid but allocated textures. Free victims first.
def reserve (u : Usage) (w h : Nat) : Option Usage :=
  let b := raster w h
  if b ≠ 0 ∧ u.count < 32 ∧ u.bytes ≤ 134217728 - b then
    some ⟨u.count + 1, u.bytes + b⟩
  else none

def Fits (u : Usage) : Prop := u.count ≤ 32 ∧ u.bytes ≤ 134217728

theorem reserve_safe (u v : Usage) (w h : Nat) (ok : reserve u w h = some v) :
    Fits v ∧ v.count = u.count + 1 ∧ v.bytes = u.bytes + 4 * w * h ∧
    0 < w ∧ w ≤ 4096 ∧ 0 < h ∧ h ≤ 4096 := by
  simp only [reserve] at ok
  split at ok
  · rename_i a
    obtain ⟨hw, wmax, hh, hmax, cost, bound⟩ := raster_exact w h a.1
    have fitsBytes : u.bytes + raster w h ≤ 134217728 := by
      calc
        _ ≤ (134217728 - raster w h) + raster w h := Nat.add_le_add_right a.2.2 _
        _ = 134217728 := Nat.sub_add_cancel (Nat.le_trans bound (by decide))
    cases ok
    exact ⟨⟨a.2.1, fitsBytes⟩, rfl, congrArg (u.bytes + ·) cost, hw, wmax, hh, hmax⟩
  · contradiction

def book (u : Usage) : List (Nat × Nat) → Option Usage
  | [] => some u
  | (w,h) :: rest =>
    match reserve u w h with
    | none => none
    | some v => book v rest

theorem book_safe (xs : List (Nat × Nat)) (u v : Usage) (a : Fits u)
    (ok : book u xs = some v) : Fits v ∧ v.count = u.count + xs.length := by
  induction xs generalizing u with
  | nil =>
    simp only [book] at ok
    cases ok
    exact ⟨a, rfl⟩
  | cons x xs ih =>
    obtain ⟨w,h⟩ := x
    cases e : reserve u w h with
    | none => simp [book, e] at ok
    | some m =>
      have r := reserve_safe u m w h e
      simp only [book, e] at ok
      have b := ih m r.1 ok
      refine ⟨b.1, ?_⟩
      rw [b.2, r.2.1, List.length_cons]
      omega

theorem two_banks (u v : Usage) (a : Fits u) (b : Fits v) :
    u.count + v.count ≤ 64 ∧ u.bytes + v.bytes ≤ 268435456 := by
  unfold Fits at *
  omega

-- Phase 0 idle, 1 reserved, 2 encoded, 3 discard only, 4 submitted.
-- Extent is an injective encoding of two validated positive target axes.
structure Slot where
  phase : Nat
  gen : Nat
  extent : Nat
  deriving DecidableEq

-- op 0 acquire, 1 encode, 2 abort, 3 submit, 4 poll.
-- Evidence 0 unavailable/partial/pending, 1 success, 2 terminal error on poll.
def step (s : Slot) (cap op token size obs : Nat) : Slot :=
  if op = 0 then
    if s.phase = 0 ∧ s.gen < cap ∧ 0 < size ∧ obs = 1 then
      ⟨1, s.gen + 1, size⟩
    else s
  else if token ≠ s.gen ∨ token = 0 then s
  else if op = 1 ∧ s.phase = 1 then
    {s with phase := if obs = 1 then 2 else 3}
  else if op = 2 ∧ 1 ≤ s.phase ∧ s.phase ≤ 3 ∧ obs = 1 then
    {s with phase := 0}
  else if op = 3 ∧ s.phase = 2 ∧ obs = 1 then
    {s with phase := 4}
  else if op = 4 ∧ s.phase = 4 ∧ (obs = 1 ∨ obs = 2) then
    {s with phase := 0}
  else s

def Valid (s : Slot) (cap : Nat) : Prop :=
  s.phase ≤ 4 ∧ s.gen ≤ cap ∧ (s.phase ≠ 0 → 0 < s.gen ∧ 0 < s.extent)

def pin (s : Slot) : Nat := if s.phase = 0 then 0 else s.gen

theorem pending_abort (s : Slot) (cap token size : Nat) :
    step s cap 2 token size 0 = s := by
  simp [step]

theorem preserves (s : Slot) (cap op token size obs : Nat) (h : Valid s cap) :
    Valid (step s cap op token size obs) cap := by
  unfold Valid at *
  unfold step
  split
  · split
    · try simp only
      omega
    · exact h
  · split
    · exact h
    · split
      · split <;> (try simp only) <;> omega
      · split
        · try simp only
          omega
        · split
          · try simp only
            omega
          · split
            · try simp only
              omega
            · exact h

theorem stale (s : Slot) (cap op token size obs : Nat)
    (event : op ≠ 0) (old : token ≠ s.gen) :
    step s cap op token size obs = s := by
  simp [step, event, old]

theorem live_identity (s : Slot) (cap op token size obs : Nat) (busy : s.phase ≠ 0) :
    (step s cap op token size obs).gen = s.gen ∧
    (step s cap op token size obs).extent = s.extent := by
  simp only [step]
  split
  · simp [busy]
  · split
    · exact ⟨rfl, rfl⟩
    · split
      · exact ⟨rfl, rfl⟩
      · split
        · exact ⟨rfl, rfl⟩
        · split
          · exact ⟨rfl, rfl⟩
          · split <;> exact ⟨rfl, rfl⟩

theorem submitted_pin (s : Slot) (cap op token size obs : Nat)
    (h : Valid s cap) (sent : s.phase = 4) :
    let t := step s cap op token size obs
    (op = 4 ∧ token = s.gen ∧ (obs = 1 ∨ obs = 2) ∧ pin t = 0) ∨
    (t = s ∧ pin t = s.gen ∧ t.extent = s.extent ∧ pin t > 0) := by
  have pos := (h.2.2 (by omega)).1
  dsimp only
  by_cases done : op = 4 ∧ token = s.gen ∧ (obs = 1 ∨ obs = 2)
  · left
    exact ⟨done.1, done.2.1, done.2.2, by
      simp [pin, step, sent, done.1, done.2.1, done.2.2, Nat.ne_of_gt pos]⟩
  · have same : step s cap op token size obs = s := by
      by_cases eq : token = s.gen
      · have bad : ¬(op = 4 ∧ (obs = 1 ∨ obs = 2)) :=
          fun d => done ⟨d.1, eq, d.2⟩
        simp [step, sent, eq, Nat.ne_of_gt pos, bad]
      · by_cases acq : op = 0
        · simp [step, sent, acq]
        · exact stale s cap op token size obs acq eq
    right
    simp [same, pin, sent, pos]

theorem fresh_pin (s : Slot) (cap size : Nat) (idle : s.phase = 0)
    (room : s.gen < cap) (nz : 0 < size) :
    pin (step s cap 0 0 size 1) = s.gen + 1 := by
  simp [step, idle, room, nz, pin]

def vectors : List Nat :=
  let a := step ⟨0,0,0⟩ 4 0 0 1 1
  let b := step a 4 1 1 0 1
  let c := step b 4 3 1 0 1
  [raster 0 1, raster 4096 4096, raster 4097 1, raster 17 19,
   (reserve ⟨31,67108864⟩ 4096 4096).isSome.toNat,
   (reserve ⟨31,67108865⟩ 4096 4096).isSome.toNat,
   (reserve ⟨32,0⟩ 1 1).isSome.toNat,
   a.phase, b.phase, c.phase, pin (step c 4 4 0 0 1),
   pin (step c 4 4 1 0 0), pin (step c 4 4 1 0 2)]

theorem vector_values : vectors =
    [0,67108864,0,1292,1,0,0,1,2,4,1,1,0] := by decide

end SpacePaint
