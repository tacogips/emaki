namespace BoundaryLayout

abbrev Text := List Char
abbrev Width := Char → Nat

def bytes (c : Char) : Nat :=
  if c.toNat < 128 then 1 else if c.toNat < 2048 then 2
  else if c.toNat < 65536 then 3 else 4

def units (c : Char) : Nat := if c.toNat < 65536 then 1 else 2

def native (c : Char) : Char :=
  if c.toNat ∈ [10, 11, 12, 13, 133, 8232, 8233] then Char.ofNat 8203 else c

def total (w : Width) : Text → Nat
  | [] => 0
  | c :: t => w c + total w t

theorem replacement (t : Text) : total units (t.map native) = total units t := by
  induction t with
  | nil => rfl
  | cons c t ih =>
    simp only [List.map_cons, total, ih]
    unfold native
    split
    · rename_i h
      simp at h
      have e : c.toNat < 65536 := by omega
      rw [show units c = 1 by simp [units, e]]
      rfl
    · rfl

-- Consume complete scalars only. This is the prefix selected by upper_bound - 1.
def cut (w : Width) : Text → Nat → Text
  | [], _ => []
  | c :: t, n => if n < w c then [] else c :: cut w t (n - w c)

def positive (w : Width) := ∀ c, 0 < w c

theorem up : positive units := by intro c; unfold units; split <;> decide
theorem bp : positive bytes := by intro c; unfold bytes; repeat first | decide | split

theorem zero (w : Width) (h : positive w) (t : Text) : cut w t 0 = [] := by
  cases t with
  | nil => rfl
  | cons c t => simp [cut, h c]

theorem split_cut (w : Width) (t : Text) (n : Nat) :
    ∃ s, t = cut w t n ++ s := by
  induction t generalizing n with
  | nil => exact ⟨[], rfl⟩
  | cons c t ih =>
    rw [cut]
    split
    · exact ⟨c :: t, rfl⟩
    · obtain ⟨s, hs⟩ := ih (n - w c)
      exact ⟨s, congrArg (List.cons c) hs⟩

theorem shift (w : Width) (p s : Text) (d : Nat) :
    cut w (p ++ s) (total w p + d) = p ++ cut w s d := by
  induction p with
  | nil => simp [total]
  | cons c p ih =>
    simp only [List.cons_append, total, Nat.add_assoc]
    rw [cut, ite_eq_right (by omega), Nat.add_sub_cancel_left, ih]

theorem exact_cut (w : Width) (h : positive w) (p s : Text) :
    cut w (p ++ s) (total w p) = p := by
  simpa [zero w h] using shift w p s 0

def toByte (t : Text) (u : Nat) := total bytes (cut units t u)
def toUnit (t : Text) (b : Nat) := total units (cut bytes t b)
def project (t : Text) (u : Nat) : Option Nat :=
  if toUnit t (toByte t u) = u then some (toByte t u) else none

theorem round_trips (p s : Text) :
    toByte (p ++ s) (total units (p.map native)) = total bytes p ∧
    toUnit (p ++ s) (total bytes p) = total units p := by
  simp [replacement, toByte, toUnit, exact_cut units up, exact_cut bytes bp]

theorem accepted (p s : Text) :
    project (p ++ s) (total units p) = some (total bytes p) := by
  simp [project, toByte, toUnit, exact_cut units up, exact_cut bytes bp]

theorem scalar_alignment (t : Text) (u b : Nat) :
    project t u = some b ↔ ∃ p s, t = p ++ s ∧ u = total units p ∧ b = total bytes p := by
  constructor
  · intro h
    unfold project at h
    split at h
    · rename_i he
      obtain ⟨s, hs⟩ := split_cut units t u
      refine ⟨cut units t u, s, hs, ?_, (Option.some.inj h).symm⟩
      exact he.symm.trans (by
        unfold toUnit toByte
        rw [show cut bytes t (total bytes (cut units t u)) = cut units t u from
          congrArg (fun x => cut bytes x (total bytes (cut units t u))) hs |>.trans
            (exact_cut bytes bp _ _)])
    · contradiction
  · rintro ⟨p, s, rfl, rfl, rfl⟩
    exact accepted p s

theorem endpoints (t : Text) :
    project t 0 = some 0 ∧ project t (total units t) = some (total bytes t) :=
  ⟨accepted [] t, by simpa using accepted t []⟩

theorem interior (p s : Text) (c : Char) (d : Nat) (lo : 0 < d) (hi : d < units c) :
    project (p ++ c :: s) (total units p + d) = none := by
  unfold project toByte toUnit
  rw [shift, cut, ite_eq_left hi, List.append_nil, exact_cut bytes bp, ite_eq_right (by omega)]

theorem beyond (t : Text) (u : Nat) (h : total units t < u) : project t u = none := by
  have e : cut units t u = t := by
    have a := shift units t [] (u - total units t)
    rw [show total units t + (u - total units t) = u by omega] at a
    simpa [cut] using a
  have f : cut bytes t (total bytes t) = t := by simpa using exact_cut bytes bp t []
  simp [project, toByte, toUnit, e, f, Nat.ne_of_lt h]

theorem monotone (t : Text) (u v : Nat) (h : u ≤ v) : toByte t u ≤ toByte t v := by
  unfold toByte
  induction t generalizing u v with
  | nil => exact Nat.le_refl 0
  | cons c t ih =>
    rw [cut, cut]
    split
    · exact Nat.zero_le _
    · rw [ite_eq_right (by omega), total, total]
      exact Nat.add_le_add_left (ih _ _ (by omega)) _

theorem strict (t : Text) (u v a b : Nat) (h : u < v)
    (ha : project t u = some a) (hb : project t v = some b) : a < b := by
  have m := monotone t u v (Nat.le_of_lt h)
  simp [project] at ha hb
  rcases ha with ⟨hu, rfl⟩
  rcases hb with ⟨hv, rfl⟩
  exact Nat.lt_of_le_of_ne m (fun e => Nat.ne_of_lt h (hu.symm.trans ((congrArg (toUnit t) e).trans hv)))

-- Each row is (input, answers at 0 through native length + 1 inclusive).
def vectors : List (String × List (Option Nat)) :=
  ["", "abc", "日😀本", "e\u0301x", "a\n😀\u0085界", "\u2028\r\u000b\u000c\u2029",
   "👩‍💻", "אa"].map fun x =>
    (x, (List.range (total units (x.toList.map native) + 2)).map (project x.toList))

end BoundaryLayout
