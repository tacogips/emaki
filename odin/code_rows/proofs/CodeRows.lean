/-
  Model of `odin/code_rows`: the soft wrap break walk, the row that owns a cluster position,
  the line splice of the row index, the pending count and the map from a y to a line and row.

  `n` clusters are numbered from zero. `space i` says that cluster `i` is white space and
  `fits a e` that the clusters `[a, e)` fit the wrap width. `fits` is abstract: nothing here
  depends on monotonic or additive widths, so the theorems hold for shaped text.

  Not proved: the positions Core Text reports, f32 rounding and that the byte comparison of
  `sync` yields the split `P, X, S`. The Odin tests cover those.
-/

namespace Emaki.CodeRows

/-- The break chosen at an overflowing cluster `i`: the last candidate of the row, else `i`. -/
def pick (start i : Nat) : Option Nat → Nat
  | some c => if start < c ∧ c ≤ i then c else i
  | none => i

theorem pick_gt {start i : Nat} (cand : Option Nat) (h : start < i) : start < pick start i cand := by
  cases cand with
  | none => exact h
  | some c => simp only [pick]; split <;> omega

theorem pick_le {start i : Nat} (cand : Option Nat) : pick start i cand ≤ i := by
  cases cand with
  | none => exact Nat.le_refl i
  | some c => simp only [pick]; split <;> omega

/-- The greedy walk. It returns the breaks after `start`, ending with `n`. A break rewinds the
    walk to the new row start, so the measure is lexicographic in the row start and the cursor. -/
def walk (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool)
    (start i : Nat) (cand : Option Nat) (seen : Bool) : List Nat :=
  if _h : i < n then
    if space i then walk n space fits start (i + 1) cand seen
    else
      let cand' := if seen && (decide (0 < i) && space (i - 1)) then some i else cand
      if _hb : start < i ∧ fits start (i + 1) = false then
        pick start i cand' :: walk n space fits (pick start i cand') (pick start i cand') none false
      else walk n space fits start (i + 1) cand' true
  else [n]
termination_by (n - start, n - i)
decreasing_by
  · exact Prod.Lex.right _ (by omega)
  · exact Prod.Lex.left _ _ (Nat.sub_lt_sub_left (by omega) (pick_gt _ _hb.1))
  · exact Prod.Lex.right _ (by omega)

def breaks (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool) : List Nat :=
  if n = 0 then [0, 0] else 0 :: walk n space fits 0 0 none false

/-- Every non-space cluster of the row after its first one fits. -/
def FitsRow (space : Nat → Bool) (fits : Nat → Nat → Bool) (a b : Nat) : Prop :=
  ∀ j, a < j → j < b → space j = false → fits a (j + 1) = true

/-- The row could not take more: some non-space cluster at or after its end does not fit, and the
    break is that cluster or the start of the word that holds it. -/
def Greedy (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool) (a b : Nat) : Prop :=
  ∃ e, space e = false ∧ b ≤ e ∧ e < n ∧ fits a (e + 1) = false ∧
    (b = e ∨ (space b = false ∧ space (b - 1) = true))

/-- The rows from `a` to the end of the line. -/
inductive Good (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool) : Nat → List Nat → Prop
  | last {a} : a < n → FitsRow space fits a n → Good n space fits a [n]
  | cons {a b rest} : a < b → b < n → FitsRow space fits a b → Greedy n space fits a b →
      Good n space fits b rest → Good n space fits a (b :: rest)

/-- The state of the walk. -/
structure Inv (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool)
    (start i : Nat) (cand : Option Nat) : Prop where
  started : start < n
  ordered : start ≤ i
  bounded : i ≤ n
  fitted : FitsRow space fits start i
  word : ∀ c, cand = some c →
    start < c ∧ c ≤ i ∧ space c = false ∧ space (c - 1) = true

theorem walk_good (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool)
    (start i : Nat) (cand : Option Nat) (seen : Bool)
    (inv : Inv n space fits start i cand)
    (occupied : seen = true → start < i) :
    Good n space fits start (walk n space fits start i cand seen) := by
  induction start, i, cand, seen using walk.induct (n := n) (space := space) (fits := fits) with
  | case1 start i cand seen h hs ih =>
      rw [walk, dite_eq_left h, ite_eq_left hs]
      refine ih ⟨inv.started, by have := inv.ordered; omega, by omega, ?_, ?_⟩ ?_
      · intro j h1 h2 h3
        rcases Nat.lt_succ_iff_lt_or_eq.mp h2 with h4 | h4
        · exact inv.fitted j h1 h4 h3
        · subst h4; simp [hs] at h3
      · intro c hc
        obtain ⟨w1, w2, w3, w4⟩ := inv.word c hc
        exact ⟨w1, by omega, w3, w4⟩
      · intro hseen; have := occupied hseen; omega
  | case2 start i cand seen h hs cand' hb ih =>
      have hns : space i = false := by simpa using hs
      rw [walk, dite_eq_left h, ite_eq_right hs]
      simp only []
      rw [dite_eq_left hb]
      have hgt : start < pick start i cand' := pick_gt cand' hb.1
      have hle : pick start i cand' ≤ i := pick_le cand'
      have hword : pick start i cand' = i ∨
          (space (pick start i cand') = false ∧ space (pick start i cand' - 1) = true) := by
        match hc : cand' with
        | none => left; simp [pick]
        | some c =>
            simp only [pick]
            split
            next hin =>
              have : c = i ∨ cand = some c := by
                simp only [cand'] at hc
                split at hc
                next => left; injection hc with hc; exact hc.symm
                next => right; exact hc
              rcases this with h5 | h5
              · left; exact h5
              · obtain ⟨_, _, w3, w4⟩ := inv.word c h5
                right; exact ⟨w3, w4⟩
            next => left; rfl
      refine Good.cons hgt (Nat.lt_of_le_of_lt hle h) ?_ ?_ ?_
      · intro j h1 h2 h3
        exact inv.fitted j h1 (Nat.lt_of_lt_of_le h2 hle) h3
      · refine ⟨i, hns, hle, h, hb.2, ?_⟩
        rcases hword with h5 | h5
        · left; exact h5
        · right; exact h5
      · refine ih ⟨Nat.lt_of_le_of_lt hle h, Nat.le_refl _, Nat.le_of_lt (Nat.lt_of_le_of_lt hle h), ?_, ?_⟩ ?_
        · intro j h1 h2 _; omega
        · intro c hc; cases hc
        · intro hf; cases hf
  | case3 start i cand seen h hs cand' hb ih =>
      have hns : space i = false := by simpa using hs
      rw [walk, dite_eq_left h, ite_eq_right hs]
      simp only []
      rw [dite_eq_right hb]
      refine ih ⟨inv.started, by have := inv.ordered; omega, by omega, ?_, ?_⟩ ?_
      · intro j h1 h2 h3
        rcases Nat.lt_succ_iff_lt_or_eq.mp h2 with h4 | h4
        · exact inv.fitted j h1 h4 h3
        · subst h4
          cases hf : fits start (j + 1) with
          | true => rfl
          | false => exact absurd ⟨h1, hf⟩ hb
      · intro c hc
        simp only [cand'] at hc
        split at hc
        next hcond =>
          injection hc with hc
          subst hc
          simp only [Bool.and_eq_true, decide_eq_true_eq] at hcond
          exact ⟨occupied hcond.1, by omega, hns, hcond.2.2⟩
        next =>
          obtain ⟨w1, w2, w3, w4⟩ := inv.word c hc
          exact ⟨w1, by omega, w3, w4⟩
      · intro _; have := inv.ordered; omega
  | case4 start i cand seen h =>
      rw [walk, dite_eq_right h]
      have hi : i = n := by have := inv.bounded; omega
      exact Good.last inv.started (hi ▸ inv.fitted)

theorem breaks_good (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool) (h : 0 < n) :
    ∃ rest, breaks n space fits = 0 :: rest ∧ Good n space fits 0 rest := by
  refine ⟨walk n space fits 0 0 none false, by simp [breaks, show n ≠ 0 by omega], ?_⟩
  refine walk_good n space fits 0 0 none false ⟨h, Nat.le_refl _, by omega, ?_, ?_⟩ ?_
  · intro j h1 h2 _; omega
  · intro c hc; cases hc
  · intro hf; cases hf

theorem good_lower {n space fits a l} (g : Good n space fits a l) : ∀ x ∈ l, a < x := by
  induction g with
  | last h _ => intro x hx; simp at hx; omega
  | cons h _ _ _ _ ih =>
      intro x hx
      rcases List.mem_cons.mp hx with rfl | hx
      · exact h
      · exact Nat.lt_trans h (ih x hx)

theorem good_sorted {n space fits a l} (g : Good n space fits a l) :
    (a :: l).Pairwise (· < ·) ∧ (a :: l).getLast? = some n := by
  induction g with
  | last h _ => simp [h]
  | cons h hb _ _ g ih =>
      refine ⟨List.pairwise_cons.mpr ⟨?_, ih.1⟩, ?_⟩
      · intro x hx
        rcases List.mem_cons.mp hx with rfl | hx
        · exact h
        · exact Nat.lt_trans h (good_lower g x hx)
      · rw [List.getLast?_cons_cons]; exact ih.2

/-- The result starts at 0, ends at `n` and increases strictly. An empty line has one empty row. -/
theorem breaks_cover (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool) :
    (n = 0 → breaks n space fits = [0, 0]) ∧
    (breaks n space fits).head? = some 0 ∧
    (breaks n space fits).getLast? = some n ∧
    (0 < n → (breaks n space fits).Pairwise (· < ·)) := by
  by_cases h : n = 0
  · subst h; simp [breaks]
  · obtain ⟨rest, he, g⟩ := breaks_good n space fits (by omega)
    obtain ⟨s, l⟩ := good_sorted g
    rw [he]
    exact ⟨fun h0 => absurd h0 h, by simp, l, fun _ => s⟩

/-- `a` and `b` are neighbours in `l`. -/
def Adjacent (a b : Nat) (l : List Nat) : Prop := ∃ pre post, l = pre ++ a :: b :: post

theorem good_adjacent {n space fits s l} (g : Good n space fits s l) :
    ∀ a b, Adjacent a b (s :: l) →
      FitsRow space fits a b ∧ (b < n → Greedy n space fits a b) := by
  induction g with
  | last h f =>
      intro a b ⟨pre, post, he⟩
      cases pre with
      | nil =>
          simp at he
          obtain ⟨rfl, rfl, _⟩ := he
          exact ⟨f, fun h => absurd h (Nat.lt_irrefl _)⟩
      | cons x pre =>
          cases pre with
          | nil => simp at he
          | cons y pre => simp at he
  | cons h hb f gr _ ih =>
      intro a b ⟨pre, post, he⟩
      cases pre with
      | nil =>
          simp at he
          obtain ⟨rfl, rfl, _⟩ := he
          exact ⟨f, fun _ => gr⟩
      | cons x pre =>
          rw [List.cons_append, List.cons.injEq] at he
          exact ih a b ⟨pre, post, he.2⟩

theorem breaks_fit (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool) (a b : Nat)
    (h : Adjacent a b (breaks n space fits)) : FitsRow space fits a b := by
  by_cases h0 : n = 0
  · subst h0
    obtain ⟨pre, post, he⟩ := h
    have hb : b = 0 := by
      have : b ∈ breaks 0 space fits := by rw [he]; simp
      simpa [breaks] using this
    intro j _ h2 _; omega
  · obtain ⟨rest, he, g⟩ := breaks_good n space fits (by omega)
    rw [he] at h
    exact (good_adjacent g a b h).1

theorem breaks_greedy (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool) (a b : Nat)
    (h : Adjacent a b (breaks n space fits)) (hb : b < n) : Greedy n space fits a b := by
  obtain ⟨rest, he, g⟩ := breaks_good n space fits (by omega)
  rw [he] at h
  exact (good_adjacent g a b h).2 hb

/-- A row owns a position from its start up to its end; the last row also owns the end. -/
def Owns (n a b p : Nat) : Prop := a ≤ p ∧ (p < b ∨ (b = n ∧ p = n))

instance (n a b p : Nat) : Decidable (Owns n a b p) := by unfold Owns; exact inferInstance

def owners (n p : Nat) : Nat → List Nat → Nat
  | _, [] => 0
  | a, b :: rest => (if Owns n a b p then 1 else 0) + owners n p b rest

theorem owners_below {n space fits s l} (g : Good n space fits s l) (p : Nat) (h : p < s) :
    owners n p s l = 0 := by
  induction g with
  | @last a _ _ =>
      have : ¬ Owns n a n p := fun o => by have := o.1; omega
      simp [owners, this]
  | @cons a b rest hab _ _ _ _ ih =>
      have : ¬ Owns n a b p := fun o => by have := o.1; omega
      simp only [owners, ite_eq_right this, Nat.zero_add]
      exact ih (by omega)

theorem good_owner {n space fits s l} (g : Good n space fits s l) (p : Nat)
    (h1 : s ≤ p) (h2 : p ≤ n) : owners n p s l = 1 := by
  induction g with
  | last ha _ =>
      have : Owns n _ n p := ⟨h1, by rcases Nat.lt_or_eq_of_le h2 with h | h <;> simp [h]⟩
      simp [owners, this]
  | @cons a b rest hab hbn _ _ g ih =>
      by_cases hp : p < b
      · have : Owns n a b p := ⟨h1, Or.inl hp⟩
        simp only [owners, ite_eq_left this, owners_below g p hp]
      · have : ¬ Owns n a b p := by
          intro o
          rcases o.2 with h3 | h3
          · exact hp h3
          · omega
        simp only [owners, ite_eq_right this, Nat.zero_add]
        exact ih (by omega)

/-- Every cluster position `0 .. n` has exactly one row; an inner break belongs to the later one. -/
theorem row_owner_unique (n : Nat) (space : Nat → Bool) (fits : Nat → Nat → Bool) (p : Nat)
    (h : p ≤ n) : ∃ rest, breaks n space fits = 0 :: rest ∧ owners n p 0 rest = 1 := by
  by_cases h0 : n = 0
  · subst h0
    refine ⟨[0], by simp [breaks], ?_⟩
    have hp : p = 0 := by omega
    subst hp
    simp [owners, Owns]
  · obtain ⟨rest, he, g⟩ := breaks_good n space fits (by omega)
    exact ⟨rest, he, good_owner g p (Nat.zero_le _) h⟩

/-! ## The line splice of the row index -/

/-- A stored count is pending (zero) or the count of its line. -/
def CountsOk (f : α → Nat) (rows : List Nat) (lines : List α) : Prop :=
  rows.length = lines.length ∧ ∀ i (h1 : i < rows.length) (h2 : i < lines.length),
    rows[i] = 0 ∨ rows[i] = f lines[i]

def splice (rows : List Nat) (keep old fresh : Nat) : List Nat :=
  rows.take keep ++ List.replicate fresh 0 ++ rows.drop (keep + old)

theorem countsOk_append {f : α → Nat} {r1 r2 : List Nat} {l1 l2 : List α}
    (a : CountsOk f r1 l1) (b : CountsOk f r2 l2) : CountsOk f (r1 ++ r2) (l1 ++ l2) := by
  refine ⟨by simp [a.1, b.1], ?_⟩
  intro i h1 h2
  have hl := a.1
  by_cases h : i < r1.length
  · rw [List.getElem_append_left h, List.getElem_append_left (by omega)]
    exact a.2 i h (by omega)
  · rw [List.getElem_append_right (by omega), List.getElem_append_right (by omega)]
    have h1' : i - r1.length < r2.length := by simp at h1; omega
    have h2' : i - l1.length < l2.length := by simp at h2; omega
    have e : i - r1.length = i - l1.length := by omega
    have := b.2 (i - r1.length) h1' (by omega)
    simpa [e] using this

/-- Replacing the changed interval keeps every kept count right and leaves the new lines pending. -/
theorem splice_exact (f : α → Nat) (pre old fresh post : List α) (rows : List Nat)
    (h : CountsOk f rows (pre ++ old ++ post)) :
    CountsOk f (splice rows pre.length old.length fresh.length) (pre ++ fresh ++ post) := by
  have hlen : rows.length = pre.length + old.length + post.length := by
    have := h.1; simp at this; omega
  have hpre : CountsOk f (rows.take pre.length) pre := by
    refine ⟨by simp; omega, ?_⟩
    intro i h1 h2
    have h1' : i < rows.length := by simp at h1; omega
    have := h.2 i h1' (by simp; omega)
    rw [List.getElem_take]
    rwa [List.getElem_append_left (by simp; omega), List.getElem_append_left h2] at this
  have hfresh : CountsOk f (List.replicate fresh.length 0) fresh := by
    refine ⟨by simp, ?_⟩
    intro i h1 _
    left; simp
  have hpost : CountsOk f (rows.drop (pre.length + old.length)) post := by
    refine ⟨by simp; omega, ?_⟩
    intro i h1 h2
    have h1' : pre.length + old.length + i < rows.length := by simp at h1; omega
    have := h.2 _ h1' (by simp; omega)
    rw [List.getElem_drop]
    rw [List.getElem_append_right (by simp)] at this
    simpa using this
  exact countsOk_append (countsOk_append hpre hfresh) hpost

/-! ## Settling -/

def pendingCount (rows : List Nat) : Nat := rows.count 0

theorem settle_step (rows : List Nat) (i v : Nat) (h : i < rows.length) (hp : rows[i] = 0)
    (hv : 0 < v) : pendingCount (rows.set i v) + 1 = pendingCount rows := by
  have hpos : 0 < rows.count 0 := List.count_pos_iff.mpr (hp ▸ List.getElem_mem h)
  simp only [pendingCount, List.count_set h, hp, BEq.rfl, ite_true]
  have : (v == 0) = false := by simp; omega
  simp [this]; omega

/-- Setting a pending line lowers `pending` by one, and with nothing pending every count is right. -/
theorem settle_terminates (f : α → Nat) (rows : List Nat) (lines : List α)
    (ok : CountsOk f rows lines) :
    (∀ i v (h : i < rows.length), rows[i] = 0 → 0 < v →
      pendingCount (rows.set i v) + 1 = pendingCount rows) ∧
    (pendingCount rows = 0 → ∀ i (h1 : i < rows.length) (h2 : i < lines.length),
      rows[i] = f lines[i]) := by
  refine ⟨fun i v h hp hv => settle_step rows i v h hp hv, ?_⟩
  intro h0 i h1 h2
  rcases ok.2 i h1 h2 with h | h
  · have : (0 : Nat) ∈ rows := h ▸ List.getElem_mem h1
    have := List.count_pos_iff.mpr this
    simp only [pendingCount] at h0; omega
  · exact h

/-! ## From a y position to a line and a row -/

/-- The top of line `l` in row units times the row height `h`. -/
def lineStart (counts : List Nat) (h l : Nat) : Nat := (counts.take l).sum * h

def lineAt (h : Nat) : List Nat → Nat → Nat × Nat
  | [], _ => (0, 0)
  | c :: cs, y =>
      if y < c * h then (0, y / h)
      else
        let p := lineAt h cs (y - c * h)
        (p.1 + 1, p.2)

/-- The statement form of `Heightmap.lineAtHeight_lineTop`, with rows inside a line. -/
theorem row_inverse (counts : List Nat) (h l r d : Nat) (hl : l < counts.length)
    (hr : r < counts[l]) (hd : d < h) :
    lineAt h counts (lineStart counts h l + r * h + d) = (l, r) := by
  induction counts generalizing l with
  | nil => simp at hl
  | cons c cs ih =>
      cases l with
      | zero =>
          simp only [lineStart, List.take_zero, List.sum_nil, Nat.zero_mul, Nat.zero_add]
          have hrc : r < c := by simpa using hr
          have hy : r * h + d < c * h := by
            have : (r + 1) * h ≤ c * h := Nat.mul_le_mul_right h hrc
            rw [Nat.add_mul, Nat.one_mul] at this
            omega
          have hq : (r * h + d) / h = r := by
            rw [Nat.add_comm, Nat.add_mul_div_right _ _ (by omega : 0 < h), Nat.div_eq_of_lt hd]
            omega
          simp [lineAt, hy, hq]
      | succ l =>
          have hstart : lineStart (c :: cs) h (l + 1) = c * h + lineStart cs h l := by
            simp [lineStart, Nat.add_mul]
          have hge : ¬ c * h + lineStart cs h l + r * h + d < c * h := by omega
          have e : c * h + lineStart cs h l + r * h + d - c * h = lineStart cs h l + r * h + d := by
            omega
          simp only [lineAt, hstart, ite_eq_right hge, e]
          rw [ih l (by simpa using hl) (by simpa using hr)]

end Emaki.CodeRows
