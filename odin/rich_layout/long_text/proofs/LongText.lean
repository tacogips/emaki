namespace LongText

-- Coordinates are absolute prefix lengths. For shaping use prepared bytes,
-- for a break suggestion use display UTF-16. Only admitted stops are candidates.
def snap (limit : Nat) : List Nat → Nat
  | [] => 0
  | x :: xs => max (if x ≤ limit then x else 0) (snap limit xs)

theorem safeSnap (l : Nat) (s : List Nat) :
    snap l s ≤ l ∧ (snap l s = 0 ∨ snap l s ∈ s) ∧
    ∀ x ∈ s, x ≤ l → x ≤ snap l s := by
  induction s with
  | nil => simp [snap]
  | cons a s ih =>
    obtain ⟨ub, mem, best⟩ := ih
    rw [snap]
    split
    · rename_i ha
      constructor
      · omega
      constructor
      · simp only [List.mem_cons]
        rcases mem with h | h
        · right; left; omega
        · by_cases b : a ≤ snap l s
          · exact .inr (.inr (by rw [Nat.max_eq_right b]; exact h))
          · right; left; omega
      · intro x hx h
        rcases List.mem_cons.mp hx with rfl | m
        · omega
        · have := best x m h
          omega
    · rename_i ha
      simp only [Nat.zero_max]
      refine ⟨ub, mem.imp_right (List.mem_cons_of_mem a), ?_⟩
      intro x hx h
      rcases List.mem_cons.mp hx with rfl | m
      · omega
      · exact best x m h

def finish (s : List Nat) (cap start last : Nat) :=
  snap (min last (start + cap)) s

theorem progress (s : List Nat) (c a n : Nat)
    (fits : ∃ b ∈ s, a < b ∧ b ≤ n ∧ b - a ≤ c) :
    let b := finish s c a n
    b ∈ s ∧ a < b ∧ b ≤ n ∧ b - a ≤ c ∧ n - b < n - a := by
  obtain ⟨x, hx, ha, hn, hc⟩ := fits
  unfold finish
  obtain ⟨ub, mem, best⟩ := safeSnap (min n (a+c)) s
  have := best x hx (by omega)
  exact ⟨mem.resolve_left (by omega), by omega, by omega, by omega, by omega⟩

-- none is a hard failure, never a prefix advertised as complete.
abbrev Span := Nat × Nat
def windows (s : List Nat) (c n a : Nat) : Option (List Span) :=
  if a = n then some []
  else
    let b := finish s c a n
    if _h : a < b ∧ b ≤ n then
      (windows s c n b).map ((a,b) :: ·)
    else none
termination_by n - a
decreasing_by omega

-- Exactly one half-open owner for each byte. Pairwise separation also
-- excludes duplicate occurrences of the same nonempty interval.
def Valid (s : List Nat) (c n a : Nat) (ws : List Span) : Prop :=
  (∀ w ∈ ws, a ≤ w.1 ∧ w.1 < w.2 ∧ w.2 ≤ n ∧ w.2 - w.1 ≤ c ∧
    w.1 ∈ s ∧ w.2 ∈ s) ∧
  ws.Pairwise (fun p q => p.2 ≤ q.1) ∧
  ∀ x, a ≤ x → x < n → ∃ w ∈ ws, w.1 ≤ x ∧ x < w.2

theorem partition (s : List Nat) (c n : Nat)
    (room : ∀ i ∈ s, i < n → ∃ j ∈ s, i < j ∧ j ≤ n ∧ j - i ≤ c)
    (a : Nat) (ha : a ∈ s) (le : a ≤ n) :
    ∃ ws, windows s c n a = some ws ∧ Valid s c n a ws := by
  rw [windows]
  by_cases e : a = n
  · subst a
    exact ⟨[], by simp, by simp [Valid]⟩
  let b := finish s c a n
  obtain ⟨hb, ab, bn, cap, dec⟩ := progress s c a n (room a ha (by omega))
  obtain ⟨ws, hw, bounds, sep, cover⟩ := partition s c n room b hb bn
  refine ⟨(a,b)::ws, ?_, ?_, ?_, ?_⟩
  · simp only [ite_eq_right e, dite_eq_left (And.intro ab bn), hw, Option.map_some, b]
  · intro w m
    rcases List.mem_cons.mp m with rfl | m
    · exact ⟨Nat.le_refl a, ab, bn, cap, ha, hb⟩
    · exact ⟨Nat.le_trans (Nat.le_of_lt ab) (bounds w m).1, (bounds w m).2⟩
  · exact List.pairwise_cons.mpr ⟨fun w m => (bounds w m).1, sep⟩
  · intro x ax xn
    by_cases h : x < b
    · exact ⟨(a,b), by simp, ax, h⟩
    obtain ⟨w, m, wx⟩ := cover x (Nat.le_of_not_lt h) xn
    exact ⟨w, List.mem_cons_of_mem _ m, wx⟩
termination_by n - a
decreasing_by exact dec

theorem oversized (s : List Nat) (c n a : Nat) (lt : a < n)
    (gap : ∀ b ∈ s, a < b → n < b ∨ c < b - a) :
    windows s c n a = none := by
  have h : ¬ (a < finish s c a n ∧ finish s c a n ≤ n) := by
    unfold finish
    obtain ⟨ub, mem, _⟩ := safeSnap (min n (a+c)) s
    intro p
    have := gap _ (mem.resolve_left (by omega)) p.1
    omega
  rw [windows, ite_eq_right (Nat.ne_of_lt lt)]
  exact dite_eq_right h

abbrev Offset := Nat × Nat
def relative (base p : Offset) : Offset := (p.1 - base.1, p.2 - base.2)
def absolute (base p : Offset) : Offset := (base.1 + p.1, base.2 + p.2)

theorem restore (base p : Offset) (x : base.1 ≤ p.1) (y : base.2 ≤ p.2) :
    absolute base (relative base p) = p := by
  simp [absolute, relative, Nat.add_sub_of_le x, Nat.add_sub_of_le y]

theorem rebase (base p : Offset) : relative base (absolute base p) = p := by
  simp [relative, absolute]

-- UTF-8 and UTF-16 prefixes grow together on the exact source lattice.
theorem uniqueProjection (p q : Offset)
    (ordered : (p.1 < q.1 ∧ p.2 < q.2) ∨ p = q ∨ (q.1 < p.1 ∧ q.2 < p.2)) :
    p.1 = q.1 ↔ p.2 = q.2 := by
  rcases ordered with h | rfl | h <;> omega

#eval windows [0,4,7,10,13,16] 7 16 0
#eval windows [0,4,7] 3 7 0
#eval windows [0] 4 0 0
#eval snap 3 [0,2,5,6]
#eval relative (101,50) (108,53)
#eval absolute (101,50) (7,3)
end LongText
