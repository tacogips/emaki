/-
  Grid.lean: the drop mathematics of odin/bento_grid, with proofs.

  Scope. Rows are lists of distinct ids (`Nat` stands for the opaque u64 id).
  `moveTo` is the executable specification of one drop, written the way the
  design states it: remove the dragged id and shed only the emptied rows,
  search the remaining rows for the anchor, split them into prefix, anchor row
  and suffix, and splice the replacement from the placement table
  (`place`). Nothing about a successful split or about the resulting
  permutation is assumed.

  Proved here (all on `moveTo`):

    * the table equations, including the same-row case and the full-row
      fallback (`place_*`), and three worked examples from the design;
    * the anchor search succeeds when the anchor is a member different from
      the dragged id (`moveTo_total`), is a genuine split of the rows
      (`findAnchor_split`) and is unique when ids are unique (`anchor_unique`);
    * the dragged id occurs exactly once in the result (`moveTo_count_dragged`);
    * the sequence of every other id is unchanged, hidden ids included
      (`moveTo_strip_seq`), hence the result is a permutation of the input
      (`moveTo_conserves`), the hidden subsequence is equal
      (`moveTo_hidden_order`) and the visible projection loses only the
      dragged id's position (`moveTo_visible_projection`);
    * every output row has one or two ids (`moveTo_widths`);
    * a rejected drop leaves the rows unchanged and a committed drop equals
      its preview (`commit_reject`, `commit_preview`).

  Not covered: the Odin indexing, f32 geometry, hit classification, the
  session protocol, allocation, and the equivalence between these definitions
  and the Odin source. Those rely on the native tests, the Quint model and the
  replay. No `sorry`, `admit` or axiom is used.
-/

namespace Emaki.BentoGrid

/-- Placement kinds, in the numbering of the Odin enum. -/
inductive Kind where
  | before
  | after
  | left
  | right
  deriving DecidableEq, Repr

abbrev Rows := List (List Nat)

/-! ## Definitions -/

def flat : Rows → List Nat
  | [] => []
  | r :: rs => r ++ flat rs

def strip (d : Nat) : List Nat → List Nat
  | [] => []
  | x :: xs => if x = d then strip d xs else x :: strip d xs

def cnt (x : Nat) : List Nat → Nat
  | [] => 0
  | y :: ys => (if y = x then 1 else 0) + cnt x ys

def sel (p : Nat → Bool) : List Nat → List Nat
  | [] => []
  | x :: xs => if p x then x :: sel p xs else sel p xs

/-- Remove `d` from every row and shed only the rows that became empty. -/
def removeD (d : Nat) : Rows → Rows
  | [] => []
  | r :: rs => if strip d r = [] then removeD d rs else strip d r :: removeD d rs

/-- First row holding `a`, with the rows before and after it. -/
def findAnchor (a : Nat) : Rows → Option (Rows × List Nat × Rows)
  | [] => none
  | r :: rs =>
    if a ∈ r then some ([], r, rs)
    else match findAnchor a rs with
      | none => none
      | some (p, b, s) => some (r :: p, b, s)

/-- Replacement for the anchor row `b` (already stripped of `d`). -/
def place : Kind → Nat → List Nat → Rows
  | .before, d, b => [[d], b]
  | .after, d, b => [b, [d]]
  | .left, d, b => if b.length < 2 then [d :: b] else [[d], b]
  | .right, d, b => if b.length < 2 then [b ++ [d]] else [b, [d]]

/-- One drop: `none` when the anchor is not found after removal. -/
def moveTo (k : Kind) (d a : Nat) (rows : Rows) : Option Rows :=
  match findAnchor a (removeD d rows) with
  | none => none
  | some (p, b, s) => some (p ++ place k d b ++ s)

/-- The committed rows: a rejected drop changes nothing. -/
def commit (k : Kind) (d a : Nat) (rows : Rows) : Rows :=
  match moveTo k d a rows with
  | none => rows
  | some r => r

/-! ## The placement table -/

theorem place_before (d a : Nat) : place .before d [a] = [[d], [a]] := by simp [place]
theorem place_after (d a : Nat) : place .after d [a] = [[a], [d]] := by simp [place]
theorem place_left_single (d a : Nat) : place .left d [a] = [[d, a]] := by simp [place]
theorem place_right_single (d a : Nat) : place .right d [a] = [[a, d]] := by simp [place]
theorem place_before_pair (d a b : Nat) : place .before d [a, b] = [[d], [a, b]] := by simp [place]
theorem place_after_pair (d a b : Nat) : place .after d [a, b] = [[a, b], [d]] := by simp [place]
/-- Full-row fallback: a left drop on a pair starts a new row before it. -/
theorem place_left_pair (d a b : Nat) : place .left d [a, b] = [[d], [a, b]] := by simp [place]
/-- Full-row fallback: a right drop on a pair starts a new row after it. -/
theorem place_right_pair (d a b : Nat) : place .right d [a, b] = [[a, b], [d]] := by simp [place]

/-- Moving B right of A in `[A],[B]` changes grouping and keeps the flat order. -/
example : moveTo .right 2 1 [[1], [2]] = some [[1, 2]] := by decide
/-- Moving B left of A in `[A,B]` reverses the pair because removal frees a slot. -/
example : moveTo .left 2 1 [[1, 2]] = some [[2, 1]] := by decide
/-- With B hidden, C left of A projects before filtering: `[C],[A,B]`. -/
example : moveTo .left 3 1 [[1, 2], [3]] = some [[3], [1, 2]] := by decide

/-! ## Lists -/

theorem flat_append : ∀ p q : Rows, flat (p ++ q) = flat p ++ flat q
  | [], q => by simp [flat]
  | r :: rs, q => by
    simp only [List.cons_append, flat]
    rw [flat_append rs q, List.append_assoc]

theorem cnt_append (x : Nat) : ∀ l m : List Nat, cnt x (l ++ m) = cnt x l + cnt x m
  | [], m => by simp [cnt]
  | y :: ys, m => by
    simp only [List.cons_append, cnt]
    rw [cnt_append x ys m]
    exact (Nat.add_assoc _ _ _).symm

theorem strip_append (d : Nat) : ∀ l m : List Nat, strip d (l ++ m) = strip d l ++ strip d m
  | [], m => by simp [strip]
  | y :: ys, m => by
    by_cases h : y = d <;> simp [strip, h, strip_append d ys m]

theorem strip_of_not_mem (d : Nat) : ∀ l : List Nat, d ∉ l → strip d l = l
  | [], _ => rfl
  | y :: ys, h => by
    have hy : y ≠ d := fun e => h (by simp [e])
    have hys : d ∉ ys := fun e => h (List.mem_cons_of_mem _ e)
    simp [strip, hy, strip_of_not_mem d ys hys]

theorem not_mem_strip (d : Nat) : ∀ l : List Nat, d ∉ strip d l
  | [] => by simp [strip]
  | y :: ys => by
    by_cases h : y = d
    · simp [strip, h, not_mem_strip d ys]
    · simp [strip, h, not_mem_strip d ys, Ne.symm h]

theorem mem_strip_of (d x : Nat) (hx : x ≠ d) : ∀ l : List Nat, x ∈ l → x ∈ strip d l
  | [], h => absurd h (by simp)
  | y :: ys, h => by
    by_cases hy : y = d
    · have hxy : x ∈ ys := by
        rcases List.mem_cons.mp h with e | e
        · exact absurd (e.trans hy) hx
        · exact e
      have e1 : strip d (y :: ys) = strip d ys := by simp [strip, hy]
      rw [e1]
      exact mem_strip_of d x hx ys hxy
    · have e1 : strip d (y :: ys) = y :: strip d ys := by simp [strip, hy]
      rw [e1]
      rcases List.mem_cons.mp h with e | e
      · exact List.mem_cons.mpr (Or.inl e)
      · exact List.mem_cons.mpr (Or.inr (mem_strip_of d x hx ys e))

theorem strip_length_le (d : Nat) : ∀ l : List Nat, (strip d l).length ≤ l.length
  | [] => by simp [strip]
  | y :: ys => by
    have ih := strip_length_le d ys
    by_cases h : y = d
    · simp [strip, h] <;> omega
    · simp [strip, h] <;> omega

theorem cnt_of_not_mem (x : Nat) : ∀ l : List Nat, x ∉ l → cnt x l = 0
  | [], _ => rfl
  | y :: ys, h => by
    have hy : y ≠ x := fun e => h (by simp [e])
    have hys : x ∉ ys := fun e => h (List.mem_cons_of_mem _ e)
    simp [cnt, hy, cnt_of_not_mem x ys hys]

theorem cnt_pos_of_mem (x : Nat) : ∀ l : List Nat, x ∈ l → 0 < cnt x l
  | [], h => absurd h (by simp)
  | y :: ys, h => by
    by_cases hy : y = x
    · simp [cnt, hy] <;> omega
    · have hxy : x ∈ ys := by
        rcases List.mem_cons.mp h with e | e
        · exact absurd e.symm hy
        · exact e
      have ih := cnt_pos_of_mem x ys hxy
      simp [cnt, hy] <;> omega

theorem cnt_strip_self (d : Nat) : ∀ l : List Nat, cnt d (strip d l) = 0
  | [] => by simp [strip, cnt]
  | y :: ys => by
    have ih := cnt_strip_self d ys
    by_cases h : y = d
    · simp [strip, h, ih]
    · simp [strip, cnt, h, ih]

theorem cnt_strip_ne (x d : Nat) (h : x ≠ d) : ∀ l : List Nat, cnt x (strip d l) = cnt x l
  | [] => by simp [strip, cnt]
  | y :: ys => by
    have ih := cnt_strip_ne x d h ys
    by_cases hy : y = d
    · subst hy
      simp [strip, cnt, Ne.symm h, ih]
    · by_cases hx : y = x
      · simp [strip, cnt, h, hx, ih]
      · simp [strip, cnt, hy, hx, ih]

theorem sel_strip (p : Nat → Bool) (d : Nat) (hd : p d = false) :
    ∀ l : List Nat, sel p (strip d l) = sel p l
  | [] => by simp [strip, sel]
  | y :: ys => by
    have ih := sel_strip p d hd ys
    by_cases hy : y = d
    · subst hy
      simp [strip, sel, hd, ih]
    · simp [strip, sel, hy, ih]

theorem strip_sel (p : Nat → Bool) (d : Nat) :
    ∀ l : List Nat, strip d (sel p l) = sel p (strip d l)
  | [] => by simp [strip, sel]
  | y :: ys => by
    have ih := strip_sel p d ys
    by_cases hy : y = d
    · subst y
      by_cases hp : p d = true <;> simp [strip, sel, hp, ih]
    · by_cases hp : p y = true
      · simp [strip, sel, hy, hp, ih]
      · simp [strip, sel, hy, hp, ih]

/-! ## Removal and the anchor search -/

theorem flat_removeD (d : Nat) : ∀ rs : Rows, flat (removeD d rs) = strip d (flat rs)
  | [] => by simp [removeD, flat, strip]
  | r :: rs => by
    have ih := flat_removeD d rs
    by_cases h : strip d r = []
    · simp [removeD, flat, h, ih, strip_append]
    · simp [removeD, flat, h, ih, strip_append]

/-- A successful search is a split of the rows around a row holding `a`. -/
theorem findAnchor_split (a : Nat) :
    ∀ (rs p : Rows) (b : List Nat) (s : Rows),
      findAnchor a rs = some (p, b, s) → rs = p ++ b :: s ∧ a ∈ b
  | [], p, b, s, h => by
    have e : findAnchor a [] = none := by simp [findAnchor]
    rw [e] at h
    cases h
  | r :: rs, p, b, s, h => by
    by_cases ha : a ∈ r
    · have e : findAnchor a (r :: rs) = some ([], r, rs) := by simp [findAnchor, ha]
      rw [e] at h
      cases h
      exact ⟨rfl, ha⟩
    · cases hr : findAnchor a rs with
      | none =>
        have e : findAnchor a (r :: rs) = none := by simp [findAnchor, ha, hr]
        rw [e] at h
        cases h
      | some t =>
        obtain ⟨p', b', s'⟩ := t
        have e : findAnchor a (r :: rs) = some (r :: p', b', s') := by
          simp [findAnchor, ha, hr]
        rw [e] at h
        have ih := findAnchor_split a rs p' b' s' hr
        cases h
        exact ⟨congrArg (List.cons r) ih.1, ih.2⟩

/-- The search succeeds whenever the anchor is a member. -/
theorem findAnchor_total (a : Nat) :
    ∀ rs : Rows, a ∈ flat rs → ∃ t, findAnchor a rs = some t
  | [], h => absurd h (by simp [flat])
  | r :: rs, h => by
    by_cases ha : a ∈ r
    · exact ⟨([], r, rs), by simp [findAnchor, ha]⟩
    · have h2 : a ∈ r ∨ a ∈ flat rs := by simpa [flat] using h
      have h' : a ∈ flat rs := by
        rcases h2 with e | e
        · exact absurd e ha
        · exact e
      obtain ⟨⟨p, b, s⟩, hr⟩ := findAnchor_total a rs h'
      exact ⟨(r :: p, b, s), by simp [findAnchor, ha, hr]⟩

/-- Uniqueness: when every id occurs at most once, the anchor is in exactly
the located row. -/
theorem anchor_unique (a : Nat) (rs p : Rows) (b : List Nat) (s : Rows)
    (hf : findAnchor a rs = some (p, b, s)) (hu : cnt a (flat rs) ≤ 1) :
    a ∉ flat p ∧ a ∉ flat s := by
  obtain ⟨hsplit, ha⟩ := findAnchor_split a rs p b s hf
  have hb : 0 < cnt a b := cnt_pos_of_mem a b ha
  have hc : cnt a (flat rs) = cnt a (flat p) + (cnt a b + cnt a (flat s)) := by
    rw [hsplit, flat_append, cnt_append]
    simp [flat, cnt_append]
  have hp0 : cnt a (flat p) = 0 := by omega
  have hs0 : cnt a (flat s) = 0 := by omega
  constructor
  · intro e
    have := cnt_pos_of_mem a _ e
    omega
  · intro e
    have := cnt_pos_of_mem a _ e
    omega

/-! ## Decomposition of a drop -/

theorem moveTo_decomp {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) :
    ∃ p b s, removeD d rows = p ++ b :: s ∧ a ∈ b ∧ out = p ++ place k d b ++ s := by
  unfold moveTo at h
  cases hf : findAnchor a (removeD d rows) with
  | none =>
    rw [hf] at h
    have h' : (none : Option Rows) = some out := h
    cases h'
  | some t =>
    obtain ⟨p, b, s⟩ := t
    rw [hf] at h
    have hs := findAnchor_split a _ p b s hf
    have h' : some (p ++ place k d b ++ s) = some out := h
    exact ⟨p, b, s, hs.1, hs.2, (Option.some.inj h').symm⟩

/-- The pieces of a drop, with `d` absent from all three. -/
theorem moveTo_clean {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) :
    ∃ p b s, a ∈ b ∧ out = p ++ place k d b ++ s ∧ d ∉ flat p ∧ d ∉ b ∧ d ∉ flat s ∧
      flat p ++ (b ++ flat s) = strip d (flat rows) ∧
      removeD d rows = p ++ b :: s := by
  obtain ⟨p, b, s, hr, ha, ho⟩ := moveTo_decomp h
  have hfe : flat (p ++ b :: s) = flat p ++ (b ++ flat s) := by
    simp [flat_append, flat]
  have hflat : flat p ++ (b ++ flat s) = strip d (flat rows) := by
    rw [← hfe, ← hr, flat_removeD]
  have hnd : d ∉ flat p ++ (b ++ flat s) := by
    rw [hflat]
    exact not_mem_strip d _
  refine ⟨p, b, s, ha, ho, ?_, ?_, ?_, hflat, hr⟩
  · exact fun e => hnd (List.mem_append.mpr (Or.inl e))
  · exact fun e => hnd (List.mem_append.mpr (Or.inr (List.mem_append.mpr (Or.inl e))))
  · exact fun e => hnd (List.mem_append.mpr (Or.inr (List.mem_append.mpr (Or.inr e))))

/-- The search succeeds from distinct members: nothing is assumed about a
successful split. -/
theorem moveTo_total (k : Kind) (d a : Nat) (rows : Rows) (hne : a ≠ d)
    (ha : a ∈ flat rows) : ∃ out, moveTo k d a rows = some out := by
  have hmem : a ∈ flat (removeD d rows) := by
    rw [flat_removeD]
    exact mem_strip_of d a hne _ ha
  obtain ⟨⟨p, b, s⟩, hf⟩ := findAnchor_total a _ hmem
  exact ⟨p ++ place k d b ++ s, by simp [moveTo, hf]⟩

/-! ## The placement is a splice of the dragged id -/

theorem strip_flat_place (k : Kind) (d : Nat) (b : List Nat) (hb : d ∉ b) :
    strip d (flat (place k d b)) = b := by
  cases k <;> (try by_cases h : b.length < 2) <;>
    simp [place, flat, strip, strip_append, strip_of_not_mem d b hb, h]

theorem place_count_dragged (k : Kind) (d : Nat) (b : List Nat) (hb : d ∉ b) :
    cnt d (flat (place k d b)) = 1 := by
  cases k <;> (try by_cases h : b.length < 2) <;>
    simp [place, flat, cnt, cnt_append, cnt_of_not_mem d b hb, h]

theorem place_widths (k : Kind) (d : Nat) (b : List Nat)
    (hb : b ≠ [] ∧ b.length ≤ 2) : ∀ r ∈ place k d b, r ≠ [] ∧ r.length ≤ 2 := by
  intro r hr
  cases k
  · simp only [place, List.mem_cons, List.not_mem_nil, or_false] at hr
    rcases hr with h | h
    · subst h
      simp
    · subst h
      exact hb
  · simp only [place, List.mem_cons, List.not_mem_nil, or_false] at hr
    rcases hr with h | h
    · subst h
      exact hb
    · subst h
      simp
  · by_cases hl : b.length < 2
    · simp only [place, hl, ↓reduceIte, List.mem_cons, List.not_mem_nil, or_false] at hr
      subst hr
      simp only [List.length_cons]
      refine ⟨by simp, by omega⟩
    · simp only [place, hl, ↓reduceIte, List.mem_cons, List.not_mem_nil, or_false] at hr
      rcases hr with h | h
      · subst h
        simp
      · subst h
        exact hb
  · by_cases hl : b.length < 2
    · simp only [place, hl, ↓reduceIte, List.mem_cons, List.not_mem_nil, or_false] at hr
      subst hr
      refine ⟨by simp, ?_⟩
      simp only [List.length_append, List.length_cons, List.length_nil]
      omega
    · simp only [place, hl, ↓reduceIte, List.mem_cons, List.not_mem_nil, or_false] at hr
      rcases hr with h | h
      · subst h
        exact hb
      · subst h
        simp

/-! ## Properties of a drop -/

/-- Deleting the dragged id from the result leaves exactly the old sequence
without it, so every other id, hidden ones included, keeps its relative order. -/
theorem moveTo_strip_seq {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) :
    strip d (flat out) = strip d (flat rows) := by
  obtain ⟨p, b, s, _ha, ho, hdp, hdb, hds, hflat, _hr⟩ := moveTo_clean h
  have hf : flat out = flat p ++ (flat (place k d b) ++ flat s) := by
    rw [ho, flat_append, flat_append, List.append_assoc]
  rw [hf, strip_append, strip_append, strip_of_not_mem d _ hdp,
    strip_flat_place k d b hdb, strip_of_not_mem d _ hds, hflat]

/-- The dragged id occurs exactly once in the result. -/
theorem moveTo_count_dragged {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) : cnt d (flat out) = 1 := by
  obtain ⟨p, b, s, _ha, ho, hdp, hdb, hds, _hflat, _hr⟩ := moveTo_clean h
  have hf : flat out = flat p ++ (flat (place k d b) ++ flat s) := by
    rw [ho, flat_append, flat_append, List.append_assoc]
  rw [hf, cnt_append, cnt_append, cnt_of_not_mem d _ hdp, cnt_of_not_mem d _ hds,
    place_count_dragged k d b hdb]

/-- Id conservation: when the dragged id was present once, every id occurs as
often in the result as before, so the flattening is a permutation. -/
theorem moveTo_conserves {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) (hd : cnt d (flat rows) = 1) :
    ∀ x, cnt x (flat out) = cnt x (flat rows) := by
  intro x
  by_cases hx : x = d
  · subst hx
    rw [moveTo_count_dragged h, hd]
  · rw [← cnt_strip_ne x d hx (flat out), moveTo_strip_seq h, cnt_strip_ne x d hx]

/-- Hidden members keep their order: the subsequence selected by any predicate
that excludes the dragged id is unchanged. -/
theorem moveTo_hidden_order {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) (p : Nat → Bool) (hd : p d = false) :
    sel p (flat out) = sel p (flat rows) := by
  rw [← sel_strip p d hd (flat out), moveTo_strip_seq h, sel_strip p d hd]

/-- The visible projection (any predicate) changes only by the dragged id. -/
theorem moveTo_visible_projection {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) (p : Nat → Bool) :
    strip d (sel p (flat out)) = strip d (sel p (flat rows)) := by
  rw [strip_sel, strip_sel, moveTo_strip_seq h]

/-- Row widths: removal never widens a row, and the table only emits one or
two ids. -/
theorem removeD_widths (d : Nat) :
    ∀ rs : Rows, (∀ r ∈ rs, r ≠ [] ∧ r.length ≤ 2) →
      ∀ r ∈ removeD d rs, r ≠ [] ∧ r.length ≤ 2
  | [], _, r, hr => absurd hr (by simp [removeD])
  | r0 :: rs, hall, r, hr => by
    have hrest : ∀ x ∈ rs, x ≠ [] ∧ x.length ≤ 2 := fun x hx => hall x (List.mem_cons_of_mem _ hx)
    have h0 := hall r0 (List.mem_cons_self ..)
    by_cases h : strip d r0 = []
    · have e : removeD d (r0 :: rs) = removeD d rs := by simp [removeD, h]
      rw [e] at hr
      exact removeD_widths d rs hrest r hr
    · have e : removeD d (r0 :: rs) = strip d r0 :: removeD d rs := by simp [removeD, h]
      rw [e] at hr
      rcases List.mem_cons.mp hr with hh | hh
      · subst hh
        have hle := strip_length_le d r0
        obtain ⟨_, h02⟩ := h0
        exact ⟨h, by omega⟩
      · exact removeD_widths d rs hrest r hh

theorem moveTo_widths {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) (hw : ∀ r ∈ rows, r ≠ [] ∧ r.length ≤ 2) :
    ∀ r ∈ out, r ≠ [] ∧ r.length ≤ 2 := by
  obtain ⟨p, b, s, _ha, ho, _hdp, _hdb, _hds, _hflat, hr⟩ := moveTo_clean h
  have hrem := removeD_widths d rows hw
  rw [hr] at hrem
  intro r hmem
  rw [ho] at hmem
  rcases List.mem_append.mp hmem with h1 | h1
  · rcases List.mem_append.mp h1 with h2 | h2
    · exact hrem r (List.mem_append.mpr (Or.inl h2))
    · have hb := hrem b (List.mem_append.mpr (Or.inr (List.mem_cons_self ..)))
      exact place_widths k d b hb r h2
  · exact hrem r (List.mem_append.mpr (Or.inr (List.mem_cons_of_mem _ h1)))

/-! ## Rejection and preview agreement -/

/-- A rejected drop is the identity on the persisted rows. -/
theorem commit_reject {k : Kind} {d a : Nat} {rows : Rows}
    (h : moveTo k d a rows = none) : commit k d a rows = rows := by
  simp [commit, h]

/-- Committing a valid preview produces exactly the projected rows. -/
theorem commit_preview {k : Kind} {d a : Nat} {rows out : Rows}
    (h : moveTo k d a rows = some out) : commit k d a rows = out := by
  simp [commit, h]

end Emaki.BentoGrid
