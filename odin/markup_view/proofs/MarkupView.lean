/-! Arithmetic of odin/markup_view. Lengths are integers: 1/64 point units for columns
and thousandths of the text size for baseline shifts. -/
namespace MarkupView

inductive Align | left | center | right

/-- Mirrors `cell_pads` in table.odin. -/
def before (a : Align) (column width : Nat) : Nat :=
  match a with
  | .left => 0
  | .center => (column - width) / 2
  | .right => column - width

def after (a : Align) (column width : Nat) : Nat := (column - width) - before a column width

/-- Both pads and the cell fill the column exactly. -/
theorem pads_fill (a : Align) (c w : Nat) (h : w ≤ c) : before a c w + w + after a c w = c := by
  cases a <;> simp only [before, after] <;> omega

theorem left_starts_at_column (c w : Nat) : before .left c w = 0 := rfl

theorem right_ends_at_column (c w : Nat) (h : w ≤ c) : before .right c w + w = c := by
  simp only [before]; omega

/-- The two sides of a centred cell differ by at most one unit. -/
theorem center_is_even (c w : Nat) :
    before .center c w ≤ after .center c w ∧ after .center c w ≤ before .center c w + 1 := by
  simp only [before, after]; omega

/-- With ascent `a` and descent `d` of the row in thousandths of the text size and a line
height of 1.25, glyphs scaled by 0.65 stay inside the row when raised by 0.35 and when
lowered by 0.15. The scaled face may have a smaller ascent `a'` or descent `d'`. -/
theorem raised_fits (a a' d : Nat) (ha : a' ≤ a) (h : 15 * a + 50 * d ≤ 27500) :
    2 * (100 * 350 + 65 * a') ≤ 2 * (100 * a) + 100 * (1250 - (a + d)) := by omega

theorem lowered_fits (a d d' : Nat) (hd : d' ≤ d) (hs : a + d ≤ 1250) (h : 50 * a + 15 * d ≤ 47500) :
    2 * (100 * 150 + 65 * d') ≤ 2 * (100 * d) + 100 * (1250 - (a + d)) := by omega

/-- Rows of the shipped Helvetica face, with and without the Hiragino fallback. -/
theorem shipped_faces_fit :
    ∀ m ∈ [(771, 230), (880, 120), (880, 230)],
      15 * m.1 + 50 * m.2 ≤ 27500 ∧ m.1 + m.2 ≤ 1250 ∧ 50 * m.1 + 15 * m.2 ≤ 47500 := by decide

/-- Widths under cap `c`, with one more unit for the first `extra` capped columns. -/
def share (c : Nat) : Nat → List Nat → List Nat
  | _, [] => []
  | extra, n :: ns => if c < n ∧ 0 < extra then (c + 1) :: share c (extra - 1) ns else min n c :: share c extra ns

def capped (c : Nat) (ns : List Nat) : Nat := (ns.filter fun n => decide (c < n)).length
def level (c : Nat) (ns : List Nat) : Nat := (ns.map fun n => min n c).sum

theorem share_sum (c : Nat) (ns : List Nat) : ∀ extra, extra ≤ capped c ns → (share c extra ns).sum = level c ns + extra := by
  induction ns with
  | nil => intro e h; simp [capped] at h; simp [share, level, h]
  | cons n ns ih =>
    intro e h
    unfold share
    by_cases hc : c < n
    · simp only [capped, List.filter_cons, hc, decide_true, ite_true, List.length_cons] at h
      by_cases he : 0 < e
      · have := ih (e - 1) (by simp only [capped]; omega)
        simp only [hc, he, and_self, ite_true, List.sum_cons, this, level, List.map_cons]
        omega
      · have := ih e (by simp only [capped]; omega)
        rw [ite_eq_right (by omega)]
        simp only [List.sum_cons, this, level, List.map_cons]; omega
    · simp only [capped, List.filter_cons, hc, decide_false] at h
      have := ih e (by simpa [capped] using h)
      rw [ite_eq_right (by omega)]
      simp only [List.sum_cons, this, level, List.map_cons]; omega

/-- No column is wider than its content and none falls below the smaller of content and cap. -/
theorem share_bounds (c : Nat) (ns : List Nat) : ∀ (extra i w n : Nat), (share c extra ns)[i]? = some w → ns[i]? = some n → min n c ≤ w ∧ w ≤ n := by
  induction ns with
  | nil => intro e i w n h1 h2; simp at h2
  | cons m ns ih =>
    intro e i w n h1 h2
    unfold share at h1
    cases i with
    | zero =>
      simp at h2; subst h2
      split at h1 <;> simp at h1 <;> omega
    | succ i =>
      simp at h2
      split at h1
      · simp at h1; exact ih _ _ _ _ h1 h2
      · simp at h1; exact ih _ _ _ _ h1 h2

theorem level_step (c : Nat) (ns : List Nat) : level (c + 1) ns = level c ns + capped c ns := by
  induction ns with
  | nil => rfl
  | cons n ns ih =>
    simp only [level, capped, List.map_cons, List.sum_cons, List.filter_cons] at ih ⊢
    by_cases h : c < n
    · simp only [h, decide_true, ite_true, List.length_cons]; omega
    · simp only [h, decide_false]; simp; omega

/-- With the largest cap that fits, the columns use the pane exactly. -/
theorem share_fills (c avail : Nat) (ns : List Nat) (h1 : level c ns ≤ avail) (h2 : avail < level (c + 1) ns) :
    (share c (avail - level c ns) ns).sum = avail := by
  rw [share_sum c ns _ (by rw [level_step] at h2; omega)]; omega

/-! ### Columns with a least width

A column is a pair `(lo, hi)`: its least width and its natural width. `clamp` is its width under
the common cap `c`. `give` adds one unit to the first `extra` columns that still grow at `c`. -/

def clamp (p : Nat × Nat) (c : Nat) : Nat := max p.1 (min p.2 c)
def grows (p : Nat × Nat) (c : Nat) : Bool := decide (p.1 ≤ c ∧ c < p.2)
def fill (c : Nat) (ps : List (Nat × Nat)) : Nat := (ps.map fun p => clamp p c).sum
def growing (c : Nat) (ps : List (Nat × Nat)) : Nat := (ps.filter fun p => grows p c).length

def give (c : Nat) : Nat → List (Nat × Nat) → List Nat
  | _, [] => []
  | extra, p :: ps =>
    if grows p c = true ∧ 0 < extra then (clamp p c + 1) :: give c (extra - 1) ps
    else clamp p c :: give c extra ps

/-- When the least widths fit, a column moves between its least and its natural width. Else the
least widths themselves are capped, so a short word stays whole beside a long one. -/
def band (avail : Nat) (ps : List (Nat × Nat)) : List (Nat × Nat) :=
  if (ps.map Prod.fst).sum ≤ avail then ps else ps.map fun p => (0, p.1)

theorem clamp_step (p : Nat × Nat) (c : Nat) :
    clamp p (c + 1) = clamp p c + (if grows p c = true then 1 else 0) := by
  simp only [clamp, grows, decide_eq_true_eq]; split <;> omega

theorem fill_step (c : Nat) (ps : List (Nat × Nat)) : fill (c + 1) ps = fill c ps + growing c ps := by
  induction ps with
  | nil => rfl
  | cons p ps ih =>
    have h := clamp_step p c
    simp only [fill, growing, List.map_cons, List.sum_cons, List.filter_cons] at ih ⊢
    by_cases g : grows p c = true
    · simp only [g, ite_true, List.length_cons] at h ⊢; omega
    · simp only [g] at h ⊢; simp at h ⊢; omega

theorem fill_mono (ps : List (Nat × Nat)) {c d : Nat} (h : c ≤ d) : fill c ps ≤ fill d ps := by
  induction h with
  | refl => exact Nat.le_refl _
  | step _ ih => rw [fill_step]; omega

theorem give_sum (c : Nat) (ps : List (Nat × Nat)) :
    ∀ extra, extra ≤ growing c ps → (give c extra ps).sum = fill c ps + extra := by
  induction ps with
  | nil => intro e h; simp [growing] at h; simp [give, fill, h]
  | cons p ps ih =>
    intro e h
    unfold give
    by_cases g : grows p c = true
    · simp only [growing, List.filter_cons, g, ite_true, List.length_cons] at h
      by_cases he : 0 < e
      · have := ih (e - 1) (by simp only [growing]; omega)
        rw [ite_eq_left ⟨g, he⟩]
        simp only [List.sum_cons, this, fill, List.map_cons]; omega
      · have := ih e (by simp only [growing]; omega)
        rw [ite_eq_right (by omega)]
        simp only [List.sum_cons, this, fill, List.map_cons]; omega
    · have := ih e (by simpa [growing, List.filter_cons, g] using h)
      rw [ite_eq_right (by simp [g])]
      simp only [List.sum_cons, this, fill, List.map_cons]; omega

/-- The sum never exceeds the width, and uses all of it while a column can still grow. -/
theorem give_fills (c avail : Nat) (ps : List (Nat × Nat)) (h1 : fill c ps ≤ avail)
    (h2 : avail < fill (c + 1) ps) : (give c (avail - fill c ps) ps).sum = avail := by
  rw [give_sum c ps _ (by rw [fill_step] at h2; omega)]; omega

/-- No column below its least width and none above its natural width. -/
theorem give_bounds (c : Nat) (ps : List (Nat × Nat)) (ho : ∀ p ∈ ps, p.1 ≤ p.2) :
    ∀ (extra i w : Nat) (p : Nat × Nat), (give c extra ps)[i]? = some w → ps[i]? = some p →
      p.1 ≤ w ∧ w ≤ p.2 ∧ clamp p c ≤ w ∧ w ≤ clamp p (c + 1) := by
  induction ps with
  | nil => intro e i w p h1 h2; simp at h2
  | cons q ps ih =>
    intro e i w p h1 h2
    have hq := ho q (by simp)
    have ih := ih (fun p hp => ho p (by simp [hp]))
    unfold give at h1
    cases i with
    | zero =>
      simp at h2; subst h2
      split at h1 <;> simp at h1 <;> subst h1 <;> simp_all only [clamp, grows, decide_eq_true_eq] <;> omega
    | succ i =>
      simp at h2
      split at h1
      · simp at h1; exact ih _ _ _ _ h1 h2
      · simp at h1; exact ih _ _ _ _ h1 h2

/-- At cap zero every column has its least width: the search starts from a cap that fits. -/
theorem fill_zero (ps : List (Nat × Nat)) : fill 0 ps = (ps.map Prod.fst).sum := by
  simp [fill, clamp]

theorem band_fits (avail : Nat) (ps : List (Nat × Nat)) : fill 0 (band avail ps) ≤ avail := by
  unfold band
  split
  · rw [fill_zero]; assumption
  · have : ∀ qs : List (Nat × Nat), fill 0 (qs.map fun p => (0, p.1)) = 0 := by
      intro qs
      induction qs with
      | nil => rfl
      | cons q qs ih => simp only [fill, List.map_cons, List.sum_cons, clamp] at ih ⊢; omega
    rw [this]; exact Nat.zero_le _

/-- The cap does not depend on how it is searched. -/
theorem cap_unique (avail c d : Nat) (ps : List (Nat × Nat))
    (c1 : fill c ps ≤ avail) (c2 : avail < fill (c + 1) ps)
    (d1 : fill d ps ≤ avail) (d2 : avail < fill (d + 1) ps) : c = d := by
  rcases Nat.lt_trichotomy c d with h | h | h
  · have := fill_mono ps (show c + 1 ≤ d from h); omega
  · exact h
  · have := fill_mono ps (show d + 1 ≤ c from h); omega

/-- The cap does not depend on the order of the columns. -/
theorem fill_perm (c : Nat) {ps qs : List (Nat × Nat)} (h : ps.Perm qs) : fill c ps = fill c qs := by
  induction h with
  | nil => rfl
  | cons _ _ ih => simp only [fill, List.map_cons, List.sum_cons] at ih ⊢; omega
  | swap _ _ _ => simp only [fill, List.map_cons, List.sum_cons]; omega
  | trans _ _ a b => exact a.trans b

/-- A wider pane makes no column narrower: more spare units at the same cap. -/
theorem give_extra_mono (c : Nat) (ps : List (Nat × Nat)) : ∀ (e f i v w : Nat), e ≤ f →
    (give c e ps)[i]? = some v → (give c f ps)[i]? = some w → v ≤ w := by
  induction ps with
  | nil => intro e f i v w _ h1; simp [give] at h1
  | cons p ps ih =>
    intro e f i v w h h1 h2
    unfold give at h1 h2
    by_cases g : grows p c = true <;> by_cases he : 0 < e <;> by_cases hf : 0 < f <;>
      simp only [g, he, hf, and_self, and_true, and_false, ite_true, ite_false] at h1 h2 <;>
      first
      | omega
      | (cases i with
         | zero => simp at h1 h2; omega
         | succ i => simp at h1 h2; exact ih _ _ _ _ _ (by omega) h1 h2)

theorem clamp_mono (p : Nat × Nat) {c d : Nat} (h : c ≤ d) : clamp p c ≤ clamp p d := by
  simp only [clamp]; omega

/-- A wider pane makes no column narrower: a higher cap. -/
theorem give_cap_mono (c d : Nat) (ps : List (Nat × Nat)) (ho : ∀ p ∈ ps, p.1 ≤ p.2) (h : c < d)
    (e f i v w : Nat) (p : Nat × Nat) (hp : ps[i]? = some p)
    (h1 : (give c e ps)[i]? = some v) (h2 : (give d f ps)[i]? = some w) : v ≤ w := by
  have a := (give_bounds c ps ho e i v p h1 hp).2.2.2
  have b := (give_bounds d ps ho f i w p h2 hp).2.2.1
  have := clamp_mono p (show c + 1 ≤ d from h)
  omega

/-- And across the width at which the least widths start to fit: capped least widths are at most
the least width, and from there on no column is below it. -/
theorem band_mono (c d : Nat) (ps : List (Nat × Nat)) (ho : ∀ p ∈ ps, p.1 ≤ p.2)
    (e f i v w : Nat) (p : Nat × Nat) (hp : ps[i]? = some p)
    (h1 : (give c e (ps.map fun p => (0, p.1)))[i]? = some v)
    (h2 : (give d f ps)[i]? = some w) : v ≤ w := by
  have a := (give_bounds c (ps.map fun p => (0, p.1)) (by intro q hq; simp only [List.mem_map] at hq; obtain ⟨r, _, rfl⟩ := hq; exact Nat.zero_le _) e i v (0, p.1) h1 (by simp [hp])).2.1
  have b := (give_bounds d ps ho f i w p h2 hp).1
  simp at a; omega

/-- Without least widths this is the sharing of before. -/
theorem give_without_least (c : Nat) (ns : List Nat) :
    ∀ extra, give c extra (ns.map fun n => (0, n)) = share c extra ns := by
  induction ns with
  | nil => intro e; rfl
  | cons n ns ih =>
    intro e
    simp only [List.map_cons, give, share, ih, grows, clamp, decide_eq_true_eq]
    by_cases h : c < n ∧ 0 < e
    · rw [ite_eq_left ⟨⟨Nat.zero_le _, h.1⟩, h.2⟩, ite_eq_left h]; congr 1; omega
    · rw [ite_eq_right (fun g => h ⟨g.1.2, g.2⟩), ite_eq_right h]; congr 1

/-! ### No short rest of a broken word

Positions are indexes of caret stops. `bs` holds the breaks inside one word from the last to the
first and `limit` is the end of the word. -/

def pull (limit : Nat) : List Nat → List Nat
  | [] => []
  | b :: bs => if b + 3 ≤ limit then b :: bs else (limit - 3) :: pull (limit - 3) bs

/-- The piece after the last break has three stops. -/
theorem pull_tail (limit b : Nat) (bs : List Nat) (h : 3 ≤ limit) :
    ∀ x, (pull limit (b :: bs)).head? = some x → x + 3 ≤ limit := by
  intro x hx
  unfold pull at hx
  split at hx <;> simp at hx <;> omega

/-- A break only moves back, so a line before a moved break becomes shorter and still fits. -/
theorem pull_back (bs : List Nat) : ∀ (limit i b x : Nat), bs[i]? = some b →
    (pull limit bs)[i]? = some x → x ≤ b := by
  induction bs with
  | nil => intro l i b x h; simp at h
  | cons a bs ih =>
    intro l i b x h1 h2
    unfold pull at h2
    split at h2
    · rw [h1] at h2; simp at h2; omega
    · cases i with
      | zero => simp at h1 h2; omega
      | succ i => simp at h1 h2; exact ih _ _ _ _ h1 h2

theorem pull_length (bs : List Nat) : ∀ limit, (pull limit bs).length = bs.length := by
  induction bs with
  | nil => intro l; rfl
  | cons a bs ih => intro l; unfold pull; split <;> simp [ih]

/-- Every piece from the last to the second has at least three stops. -/
def spaced (limit : Nat) : List Nat → Prop
  | [] => True
  | b :: bs => b + 3 ≤ limit ∧ spaced b bs

theorem spaced_mono (bs : List Nat) {a b : Nat} (h : a ≤ b) (s : spaced a bs) : spaced b bs := by
  cases bs with
  | nil => trivial
  | cons c cs => exact ⟨by have := s.1; omega, s.2⟩

/-- Only the piece after the last break may be short before; none is short after. -/
theorem pull_spaced (bs : List Nat) : ∀ (limit b : Nat), spaced b bs → 3 * (bs.length + 1) ≤ limit →
    spaced limit (pull limit (b :: bs)) := by
  induction bs with
  | nil =>
    intro l b _ h
    unfold pull; split
    · exact ⟨by assumption, trivial⟩
    · simp only [pull]; exact ⟨by simp at h; omega, trivial⟩
  | cons c cs ih =>
    intro l b s h
    unfold pull; split
    · exact ⟨by assumption, s⟩
    · refine ⟨by simp at h; omega, ih _ _ s.2 (by simp at h ⊢; omega)⟩

end MarkupView
