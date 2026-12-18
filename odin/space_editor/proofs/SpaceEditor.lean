import Std

namespace SpaceEditor

-- One focused panel may hold both a pointer and an IME preview.
structure Session where
  live : List Nat
  focus : Nat
  pointer : Nat
  mark : Bool
  deriving DecidableEq

def Valid (s : Session) : Prop :=
  (s.focus = 0 ∧ s.pointer = 0 ∧ s.mark = false) ∨
  (s.focus ≠ 0 ∧ s.focus ∈ s.live)

def blur (s : Session) : Session := ⟨s.live, 0, 0, false⟩

def remove (s : Session) (i : Nat) : Session :=
  let t := if s.focus = i then blur s else s
  { t with live := s.live.filter (fun j => j != i) }

def route (s : Session) (p : Nat) : Option Nat :=
  if p ≠ 0 ∧ s.pointer = p then some s.focus else none

theorem removal_valid (s : Session) (i : Nat) (h : Valid s) :
    Valid (remove s i) := by
  by_cases eq : s.focus = i
  · left
    simp [remove, eq, blur]
  · rcases h with idle | active
    · left
      simpa [remove, eq] using idle
    · right
      simp [remove, eq, active.1, active.2]

theorem routed_live (s : Session) (p i : Nat) (h : Valid s)
    (hit : route s p = some i) : i ∈ s.live := by
  unfold route at hit
  split at hit
  · rename_i hp
    have e : s.focus = i := Option.some.inj hit
    rw [← e]
    rcases h with idle | active
    · exact False.elim (hp.1 (hp.2.symm.trans idle.2.1))
    · exact active.2
  · contradiction

theorem no_late_drag (s : Session) (i p : Nat) (h : Valid s) :
    route (remove s i) p ≠ some i := by
  intro hit
  have mem := routed_live _ _ _ (removal_valid s i h) hit
  simp [remove] at mem

-- Exactly one row on each side for every key in their union.
def once (xs : List Nat) (k : Nat) : Bool :=
  xs.filter (fun x => x == k) == [k]

def aligned (planes docs : List Nat) : Bool :=
  (planes ++ docs).all fun k => once planes k && once docs k

theorem unique_join (planes docs : List Nat) (ok : aligned planes docs = true)
    (k : Nat) (present : k ∈ planes ∨ k ∈ docs) :
    planes.filter (fun x => x == k) = [k] ∧
    docs.filter (fun x => x == k) = [k] := by
  have both := List.all_eq_true.mp ok k (List.mem_append.mpr present)
  simpa [once] using both

def publish (old planes docs : List Nat) : List Nat :=
  if aligned planes docs then planes else old

theorem reject_missing (old planes docs : List Nat) (k : Nat)
    (live : k ∈ planes) (missing : k ∉ docs) :
    publish old planes docs = old := by
  unfold publish
  split
  · rename_i ok
    have one := (unique_join planes docs ok k (.inl live)).2
    have mem : k ∈ docs.filter (fun x => x == k) := by
      rw [one]
      exact List.mem_cons_self
    exact False.elim (missing (List.mem_filter.mp mem).1)
  · rfl

theorem removal_vector :
    route (remove ⟨[1,2],2,1,true⟩ 2) 1 = none := by decide

theorem join_vectors :
    aligned [1,3] [3,1] = true ∧ aligned [1,3] [1,1] = false ∧
    aligned [1,3] [1,3,3] = false := by decide

end SpaceEditor
