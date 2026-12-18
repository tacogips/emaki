import Std

namespace Space

-- IDs are unique insertion serials. Centre values preserve exact order.
-- sample a b is the ordered pair of depths at the common overlap centroid,
-- absent for negligible overlap, failed intersections or numerical ties.
abbrev Sample := Nat → Nat → Option (Nat × Nat)

def edge (sample : Sample) (a b : Nat) : Bool :=
  match sample a b with
  | none => false
  | some (x,y) => x > y

def ready (s : Sample) (xs : List Nat) (b : Nat) : Bool :=
  !(xs.any fun a => edge s a b)

def choose (s : Sample) (a : Nat) (xs : List Nat) : Nat :=
  ((a :: xs).find? (ready s (a :: xs))).getD a

theorem member (s : Sample) (a : Nat) (xs : List Nat) :
    choose s a xs ∈ a :: xs := by
  unfold choose
  cases h : (a :: xs).find? (ready s (a :: xs)) with
  | none => exact List.mem_cons_self
  | some b => exact List.mem_of_find?_eq_some h

theorem fallback (s : Sample) (a : Nat) (xs : List Nat)
    (blocked : ∀ b ∈ a :: xs, ¬ ready s (a :: xs) b) :
    choose s a xs = a := by
  unfold choose
  rw [List.find?_eq_none.mpr blocked]
  rfl

theorem progress (s : Sample) (a : Nat) (xs : List Nat) :
    ((a :: xs).erase (choose s a xs)).length = xs.length := by
  have h := (List.perm_cons_erase (member s a xs)).length_eq
  exact Nat.succ.inj h.symm

def emit (s : Sample) : Nat → List Nat → List Nat
  | 0, _ => []
  | _+1, [] => []
  | n+1, a :: xs =>
    let b := choose s a xs
    b :: emit s n ((a :: xs).erase b)

theorem complete (s : Sample) (n : Nat) (xs : List Nat) (h : xs.length = n) :
    (emit s n xs).Perm xs := by
  induction n generalizing xs with
  | zero => simp [List.length_eq_zero_iff.mp h, emit]
  | succ n ih =>
    cases xs with
    | nil => simp at h
    | cons a xs =>
      exact (List.Perm.cons (choose s a xs)
        (ih _ ((progress s a xs).trans (Nat.succ.inj h)))).trans
          (List.perm_cons_erase (member s a xs)).symm

def priority (depth : Nat → Nat) (a b : Nat) : Bool :=
  depth a > depth b || (depth a == depth b && a <= b)

def place (d : Nat → Nat) (a : Nat) : List Nat → List Nat
  | [] => [a]
  | b :: xs => if priority d a b then a :: b :: xs else b :: place d a xs

def rank (d : Nat → Nat) : List Nat → List Nat
  | [] => []
  | a :: xs => place d a (rank d xs)

theorem placed (d : Nat → Nat) (a : Nat) (xs : List Nat) :
    (place d a xs).Perm (a :: xs) := by
  induction xs with
  | nil => exact .refl _
  | cons b xs ih =>
    rw [place]
    split
    · exact .refl _
    · exact (ih.cons b).trans (.swap a b xs)

theorem ranked (d : Nat → Nat) (xs : List Nat) : (rank d xs).Perm xs := by
  induction xs with
  | nil => exact .refl _
  | cons a xs ih => exact (placed d a _).trans (ih.cons a)

def paint (s : Sample) (depth : Nat → Nat) (ids : List Nat) : List Nat :=
  emit s ids.length (rank depth ids)

theorem permutation (s : Sample) (depth : Nat → Nat) (ids : List Nat) :
    (paint s depth ids).Perm ids := by
  have p := ranked depth ids
  exact (complete s _ _ p.length_eq).trans p

theorem unique (s : Sample) (depth : Nat → Nat) (ids : List Nat) (h : ids.Nodup) :
    (paint s depth ids).Nodup :=
  (permutation s depth ids).nodup_iff.mpr h

def eligible (shown inside hit : Nat → Bool) (i : Nat) : Bool :=
  shown i && inside i && hit i

def pick (order : List Nat) (ok : Nat → Bool) := order.reverse.find? ok

-- Independent specification takes the last eligible element of forward paint.
theorem foremost (order : List Nat) (ok : Nat → Bool) :
    pick order ok = (order.filter ok).getLast? := by
  unfold pick
  rw [← List.head?_reverse, ← List.filter_reverse]
  exact List.head?_filter.symm

theorem noMiss (s : Sample) (depth : Nat → Nat) (ids : List Nat) (ok : Nat → Bool) :
    pick (paint s depth ids) ok = none ↔ ∀ i ∈ ids, ¬ ok i := by
  simp [pick, List.find?_eq_none, (permutation s depth ids).mem_iff]

def overlap : Sample
  | 12, 3 => some (960,980)
  | 3, 12 => some (980,960)
  | _, _ => none

def centres (i : Nat) := if i == 12 then 1000 else 980

def ring (a b : Nat) : Option (Nat × Nat) :=
  if (a+1)%3 == b then some (2,1)
  else if (b+1)%3 == a then some (1,2) else none

def allHit : Nat → Bool := fun _ => true

theorem tilted :
    paint overlap centres [12,3] = [3,12] ∧
    pick (paint overlap centres [12,3]) allHit = some 12 ∧
    pick (paint (fun _ _ => none) centres [12,3]) allHit = some 3 := by decide +kernel

theorem tied : paint (fun _ _ => some (7,7)) (fun _ => 7) [3,1,2] = [1,2,3] := by decide +kernel

theorem cyclic : paint ring (fun i => if i == 2 then 3 else 1) [1,0,2] = [2,0,1] := by decide +kernel

theorem hidden :
    pick (paint overlap centres [12,3]) (eligible (· != 12) allHit allHit) = some 3 ∧
    pick (paint overlap centres [12,3]) (eligible (· != 12) (· != 3) allHit) = none := by decide +kernel

end Space
