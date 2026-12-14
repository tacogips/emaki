/-
  Source-byte to display-byte mapping for `odin/metalview/display.odin` (syntax color).

  Model: one row is a list of valid scalars with positive source byte widths. The display
  emission of a scalar depends only on the incoming column and on whether it is the last
  scalar of a row followed by LF (the omitted CR of CRLF). `S i` and `D i` are the byte
  lengths of the first `i` source scalars and of their emissions. The pair table of
  `display_map_init` is `build`, the accumulating loop of the Odin procedure.

  Proved (core Lean only; no Mathlib, no sorry, no new axioms):
    * `emit_length`          emission is one length per scalar
    * `build_get`            entry i of the table is exactly (S i, D i)
    * `build_strict`         S strictly increases (positive widths)
    * `build_mono`           D is non-decreasing
    * `fwd_build`            forward lookup at S i returns D i
    * `take_sum_split`       [D i, D j) is the sum of the emissions of scalars [i, j)
    * `d_mono`, `d_adjacent` ordered, disjoint source intervals map to ordered disjoint
                             display intervals; coverage is preserved by partition
    * `step_zero_iff`        a scalar emits zero bytes only as the omitted CR
  Round 2 (review finding 3):
    * `emit_drop`, `emit_take`, `slice_emit`, `slice_width`
                             [D i, D j) is exactly the emission of scalars [i, j) under the
                             column reached after i scalars and the original row context
    * `zero_only_final_cr`   equal adjacent D occurs only at the omitted final CR
    * `inv_build_earliest`   the Odin inverse lookup (`invFirst`) returns S k for the least k
                             with D k = D i: ties resolve to the earliest source boundary
    * `mapped_tokens_wf`     ordered/disjoint in-bounds scalar tokens map to ordered, disjoint,
                             in-bounds display intervals; empty removal leaves nonempty sorted
                             intervals and the covered byte count unchanged
                             (`tok_sorted_map`, `tok_sorted_dropEmpty`, `mem_dropEmpty`,
                             `coverage_dropEmpty`, `fwd_at_boundary`)
  Not proved (differential tests in syntax_test.odin and syntax_regress_test.odin): UTF-8
  decoding, machine arithmetic, Odin binary-search equivalence, token validation order,
  native shaping, grapheme projection.
-/

namespace Emaki.Syntax

inductive K where
  | tab
  | cr
  | brk
  | ord
  deriving Repr, DecidableEq

structure Sc where
  w : Nat
  k : K

/-- Display bytes and next column of one scalar at column `c`. `omitCR` is true only for the
last scalar of a row that is followed by LF. A tab emits `4 - c % 4` spaces, an omitted CR
nothing, any other hard break U+FFFD (3 bytes), an ordinary scalar its own bytes. -/
def step (c : Nat) (omitCR : Bool) (s : Sc) : Nat × Nat :=
  match s.k with
  | K.tab => (4 - c % 4, c + (4 - c % 4))
  | K.cr => if omitCR then (0, c) else (3, c + 1)
  | K.brk => (3, c + 1)
  | K.ord => (s.w, c + 1)

/-- Per-scalar display byte lengths, threading the column. -/
def emit (hasLf : Bool) : Nat → List Sc → List Nat
  | _, [] => []
  | c, s :: t => (step c (hasLf && t.isEmpty) s).1 :: emit hasLf (step c (hasLf && t.isEmpty) s).2 t

theorem emit_length (hasLf : Bool) : ∀ (l : List Sc) (c : Nat), (emit hasLf c l).length = l.length
  | [], _ => by simp [emit]
  | s :: t, c => by simp [emit, emit_length hasLf t]

/-- The pair table built by the accumulating loop of `display_map_init`. -/
def build : Nat → Nat → List Nat → List Nat → List (Nat × Nat)
  | s, d, a :: as, b :: bs => (s, d) :: build (s + a) (d + b) as bs
  | s, d, _, _ => [(s, d)]

theorem build_head (s d : Nat) (sw dl : List Nat) : ∃ r, build s d sw dl = (s, d) :: r := by
  cases sw <;> cases dl <;> simp [build]

theorem build_get : ∀ (sw dl : List Nat) (s d i : Nat), sw.length = dl.length → i ≤ sw.length →
    (build s d sw dl)[i]? = some (s + (sw.take i).sum, d + (dl.take i).sum)
  | [], [], s, d, i, _, hi => by
      have h0 : i = 0 := by simp at hi; omega
      subst h0
      simp [build]
  | a :: as, b :: bs, s, d, 0, _, _ => by simp [build]
  | a :: as, b :: bs, s, d, i + 1, h, hi => by
      have h' : as.length = bs.length := by simpa using h
      have hi' : i ≤ as.length := by simpa using hi
      have ih := build_get as bs (s + a) (d + b) i h' hi'
      simp only [build, List.getElem?_cons_succ, List.take_succ_cons, List.sum_cons]
      rw [ih]
      simp only [Option.some.injEq, Prod.mk.injEq]
      omega
  | [], _ :: _, _, _, _, h, _ => by simp at h
  | _ :: _, [], _, _, _, h, _ => by simp at h

def StrictFst : List (Nat × Nat) → Prop
  | [] => True
  | [_] => True
  | p :: q :: r => p.1 < q.1 ∧ StrictFst (q :: r)

def MonoSnd : List (Nat × Nat) → Prop
  | [] => True
  | [_] => True
  | p :: q :: r => p.2 ≤ q.2 ∧ MonoSnd (q :: r)

theorem build_strict : ∀ (sw dl : List Nat) (s d : Nat), (∀ a ∈ sw, 0 < a) →
    StrictFst (build s d sw dl)
  | [], [], s, d, _ => by simp [build, StrictFst]
  | [], _ :: _, s, d, _ => by simp [build, StrictFst]
  | _ :: _, [], s, d, _ => by simp [build, StrictFst]
  | a :: as, b :: bs, s, d, h => by
      have ha : 0 < a := h a (by simp)
      have ht : ∀ x ∈ as, 0 < x := fun x hx => h x (by simp [hx])
      have ih := build_strict as bs (s + a) (d + b) ht
      obtain ⟨r, hr⟩ := build_head (s + a) (d + b) as bs
      simp only [build]
      rw [hr] at ih ⊢
      simp only [StrictFst]
      exact ⟨by omega, ih⟩

theorem build_mono : ∀ (sw dl : List Nat) (s d : Nat), MonoSnd (build s d sw dl)
  | [], [], s, d => by simp [build, MonoSnd]
  | [], _ :: _, s, d => by simp [build, MonoSnd]
  | _ :: _, [], s, d => by simp [build, MonoSnd]
  | a :: as, b :: bs, s, d => by
      have ih := build_mono as bs (s + a) (d + b)
      obtain ⟨r, hr⟩ := build_head (s + a) (d + b) as bs
      simp only [build]
      rw [hr] at ih ⊢
      simp only [MonoSnd]
      exact ⟨by omega, ih⟩

/-- Forward lookup: the display byte of the last table entry whose source byte is at most `x`
(`display_of_source`). `best` is the value before any entry matched. -/
def fwd (best : Nat) : List (Nat × Nat) → Nat → Nat
  | [], _ => best
  | p :: r, x => if p.1 ≤ x then fwd p.2 r x else best

theorem fwd_build : ∀ (sw dl : List Nat) (best s d i : Nat), sw.length = dl.length →
    i ≤ sw.length → (∀ a ∈ sw, 0 < a) →
    fwd best (build s d sw dl) (s + (sw.take i).sum) = d + (dl.take i).sum
  | [], [], best, s, d, i, _, hi, _ => by
      have h0 : i = 0 := by simp at hi; omega
      subst h0
      simp [build, fwd]
  | a :: as, b :: bs, best, s, d, 0, _, _, hp => by
      have ha : 0 < a := hp a (by simp)
      obtain ⟨r, hr⟩ := build_head (s + a) (d + b) as bs
      simp only [build, hr, fwd, List.take_zero, List.sum_nil]
      simp <;> omega
  | a :: as, b :: bs, best, s, d, i + 1, h, hi, hp => by
      have h' : as.length = bs.length := by simpa using h
      have hi' : i ≤ as.length := by simpa using hi
      have ht : ∀ x ∈ as, 0 < x := fun x hx => hp x (by simp [hx])
      have ih := fwd_build as bs d (s + a) (d + b) i h' hi' ht
      have hx : s + ((a :: as).take (i + 1)).sum = s + a + (as.take i).sum := by
        simp only [List.take_succ_cons, List.sum_cons]
        omega
      rw [hx]
      simp only [build, fwd]
      have hle : s ≤ s + a + (as.take i).sum := by omega
      rw [ite_eq_left hle, ih]
      simp only [List.take_succ_cons, List.sum_cons]
      omega
  | [], _ :: _, _, _, _, _, h, _, _ => by simp at h
  | _ :: _, [], _, _, _, _, h, _, _ => by simp at h

/-- [D i, D j) is exactly the sum of the emissions of scalars [i, j). -/
theorem take_sum_split : ∀ (l : List Nat) (i j : Nat), i ≤ j →
    (l.take j).sum = (l.take i).sum + ((l.drop i).take (j - i)).sum
  | [], i, j, _ => by simp
  | a :: as, 0, j, _ => by simp
  | a :: as, i + 1, 0, h => by omega
  | a :: as, i + 1, j + 1, h => by
      have ih := take_sum_split as i j (by omega)
      simp only [List.take_succ_cons, List.drop_succ_cons, List.sum_cons, Nat.add_sub_add_right]
      omega

/-- D is monotone in the scalar index. -/
theorem d_mono (l : List Nat) (i j : Nat) (h : i ≤ j) :
    (l.take i).sum ≤ (l.take j).sum := by
  have := take_sum_split l i j h
  omega

/-- Disjoint ordered source intervals [i1,j1) and [i2,j2) with j1 ≤ i2 map to ordered,
disjoint display intervals, and partitions cover: the lengths add. -/
theorem d_adjacent (l : List Nat) (i j k : Nat) (h1 : i ≤ j) (h2 : j ≤ k) :
    (l.take k).sum - (l.take i).sum =
      ((l.take j).sum - (l.take i).sum) + ((l.take k).sum - (l.take j).sum) := by
  have a := d_mono l i j h1
  have b := d_mono l j k h2
  omega

/-- A scalar emits zero bytes only as the omitted CR: equal adjacent display bytes occur
only at an omission, never for tabs, other hard breaks or ordinary scalars. -/
theorem step_zero_iff (c : Nat) (omitCR : Bool) (s : Sc) (hw : 0 < s.w) :
    (step c omitCR s).1 = 0 ↔ (s.k = K.cr ∧ omitCR = true) := by
  have hm : c % 4 < 4 := Nat.mod_lt c (by decide)
  cases hk : s.k <;> cases omitCR <;> simp [step, hk] <;> omega

/-! ### Slices: `[D i, D j)` is the emission of scalars `[i, j)` in its row context -/

/-- Column reached after the first `i` scalars of the row `xs`, starting at column `c`, with the
omission context of the whole row (only the row's last scalar can be an omitted CR). -/
def colAt (hasLf : Bool) : Nat → List Sc → Nat → Nat
  | c, _, 0 => c
  | c, [], _ + 1 => c
  | c, s :: t, i + 1 => colAt hasLf (step c (hasLf && t.isEmpty) s).2 t i

/-- Dropping `i` emissions equals emitting the suffix under the incoming column. The omission
flag depends only on whether the tail is empty, so the row context is unchanged. -/
theorem emit_drop (hasLf : Bool) : ∀ (xs : List Sc) (c i : Nat),
    (emit hasLf c xs).drop i = emit hasLf (colAt hasLf c xs i) (xs.drop i)
  | xs, c, 0 => by simp [colAt]
  | [], c, i + 1 => by simp [emit]
  | s :: t, c, i + 1 => by
      have ih := emit_drop hasLf t (step c (hasLf && t.isEmpty) s).2 i
      simp only [emit, colAt, List.drop_succ_cons]
      exact ih

theorem flag_key (hasLf : Bool) (s : Sc) (t : List Sc) (n : Nat) (h : n ≤ t.length) :
    ((hasLf && decide (n + 1 = (s :: t).length)) && (List.take n t).isEmpty) = (hasLf && t.isEmpty) := by
  cases n with
  | zero => cases t <;> simp
  | succ m =>
    cases t with
    | nil => simp at h
    | cons a b => simp

/-- A prefix of the emissions is the emission of the prefix, where the prefix ends the row
(and may omit a CR) only when it is the whole row. -/
theorem emit_take (hasLf : Bool) : ∀ (xs : List Sc) (c n : Nat), n ≤ xs.length →
    (emit hasLf c xs).take n = emit (hasLf && decide (n = xs.length)) c (xs.take n)
  | [], c, n, _ => by simp [emit]
  | s :: t, c, 0, _ => by simp [emit]
  | s :: t, c, n + 1, h => by
      have h' : n ≤ t.length := by simp at h; omega
      have ih := emit_take hasLf t (step c (hasLf && t.isEmpty) s).2 n h'
      have key := flag_key hasLf s t n h'
      have key2 : (hasLf && decide (n + 1 = (s :: t).length)) = (hasLf && decide (n = t.length)) := by
        simp
      simp only [emit, List.take_succ_cons]
      rw [key, key2, ih]

/-- The emissions of source scalars `[i, j)` of a row are exactly the display bytes
`[D i, D j)`: the slice of the full emission equals the emission of the slice started at the
column reached after `i` scalars, with the original row context (the omitted CR only when the
slice reaches the end of the row). -/
theorem slice_emit (hasLf : Bool) (xs : List Sc) (c i j : Nat) (hij : i ≤ j) (hj : j ≤ xs.length) :
    ((emit hasLf c xs).drop i).take (j - i) =
      emit (hasLf && decide (j = xs.length)) (colAt hasLf c xs i) ((xs.drop i).take (j - i)) := by
  have hlen : j - i ≤ (xs.drop i).length := by rw [List.length_drop]; omega
  rw [emit_drop, emit_take hasLf (xs.drop i) _ (j - i) hlen]
  have h : decide (j - i = (xs.drop i).length) = decide (j = xs.length) := by
    rw [List.length_drop]
    by_cases hc : j = xs.length
    · simp [hc]
    · have hn : ¬ (j - i = xs.length - i) := by omega
      rw [decide_eq_false hn, decide_eq_false hc]
  rw [h]

/-- Width of the slice: `D j - D i`. -/
theorem slice_width (l : List Nat) (i j : Nat) (h : i ≤ j) :
    ((l.drop i).take (j - i)).sum = (l.take j).sum - (l.take i).sum := by
  have := take_sum_split l i j h
  omega

/-! ### Zero-width display bytes occur only at the omitted final CR -/

/-- Equal adjacent `D` (a zero emission) happens only for the last scalar of a row followed by
LF, and only when that scalar is a CR. -/
theorem zero_only_final_cr (hasLf : Bool) : ∀ (xs : List Sc) (c i : Nat), (∀ s ∈ xs, 0 < s.w) →
    (emit hasLf c xs)[i]? = some 0 →
      i + 1 = xs.length ∧ hasLf = true ∧ ∃ s, xs[i]? = some s ∧ s.k = K.cr
  | [], c, i, _, h => by simp [emit] at h
  | s :: t, c, 0, hp, h => by
      have hz : (step c (hasLf && t.isEmpty) s).1 = 0 := by simpa [emit] using h
      obtain ⟨hk, ho⟩ := (step_zero_iff c (hasLf && t.isEmpty) s (hp s (by simp))).1 hz
      cases t with
      | nil =>
        have h1 : hasLf = true := by simpa using ho
        exact ⟨by simp, h1, s, by simp, hk⟩
      | cons a b => simp at ho
  | s :: t, c, i + 1, hp, h => by
      have h' : (emit hasLf (step c (hasLf && t.isEmpty) s).2 t)[i]? = some 0 := by
        simpa [emit] using h
      have ht : ∀ x ∈ t, 0 < x.w := fun x hx => hp x (by simp [hx])
      obtain ⟨h1, h2, s', h3, h4⟩ := zero_only_final_cr hasLf t _ i ht h'
      exact ⟨by rw [List.length_cons]; omega, h2, s', by simpa using h3, h4⟩

/-! ### Inverse lookup: the earliest source boundary sharing a display byte -/

/-- `source_of_display` after its flooring step: the source offset of the FIRST table entry
whose display byte is not below `f` (the Odin lower-bound search). -/
def invFirst : List (Nat × Nat) → Nat → Nat
  | [], _ => 0
  | p :: r, f => if p.2 < f then invFirst r f else p.1

/-- For the pair table of a row, the inverse of `D i` is `S k` for the least `k` with
`D k = D i`: ties (zero-width entries) resolve to the earliest source boundary. -/
theorem inv_build_earliest : ∀ (sw dl : List Nat) (s d i : Nat), sw.length = dl.length →
    i ≤ sw.length →
    ∃ k, k ≤ i ∧ (dl.take k).sum = (dl.take i).sum ∧
      (∀ j, j < k → (dl.take j).sum < (dl.take i).sum) ∧
      invFirst (build s d sw dl) (d + (dl.take i).sum) = s + (sw.take k).sum
  | [], [], s, d, i, _, hi => by
      have h0 : i = 0 := by simp at hi; omega
      subst h0
      exact ⟨0, Nat.le_refl 0, rfl, fun j hj => absurd hj (Nat.not_lt_zero j), by simp [build, invFirst]⟩
  | a :: as, b :: bs, s, d, 0, _, _ => by
      exact ⟨0, Nat.le_refl 0, rfl, fun j hj => absurd hj (Nat.not_lt_zero j), by simp [build, invFirst]⟩
  | a :: as, b :: bs, s, d, i + 1, h, hi => by
      have h' : as.length = bs.length := by simpa using h
      have hi' : i ≤ as.length := by simpa using hi
      obtain ⟨k, hk, he, hl, hr⟩ := inv_build_earliest as bs (s + a) (d + b) i h' hi'
      have hsum : ((b :: bs).take (i + 1)).sum = b + (bs.take i).sum := by
        simp only [List.take_succ_cons, List.sum_cons]
      rw [hsum]
      by_cases hpos : 0 < b + (bs.take i).sum
      · refine ⟨k + 1, by omega, ?_, ?_, ?_⟩
        · simp only [List.take_succ_cons, List.sum_cons]
          omega
        · intro j hj
          cases j with
          | zero =>
            simp only [List.take_zero, List.sum_nil]
            omega
          | succ j' =>
            simp only [List.take_succ_cons, List.sum_cons]
            have := hl j' (by omega)
            omega
        · have e : d + (b + (bs.take i).sum) = d + b + (bs.take i).sum := by omega
          have hc : d < d + (b + (bs.take i).sum) := by omega
          simp only [build, invFirst, ite_eq_left hc]
          rw [e, hr]
          simp only [List.take_succ_cons, List.sum_cons]
          omega
      · have hz : b + (bs.take i).sum = 0 := by omega
        refine ⟨0, Nat.zero_le _, ?_, fun j hj => absurd hj (Nat.not_lt_zero j), ?_⟩
        · simp only [List.take_zero, List.sum_nil]
          omega
        · have hc : ¬ (d < d + (b + (bs.take i).sum)) := by omega
          simp only [build, invFirst, ite_eq_right hc]
          simp
  | [], _ :: _, _, _, _, h, _ => by simp at h
  | _ :: _, [], _, _, _, h, _ => by simp at h

/-- The design example `a TAB 界 CR` (followed by LF): emissions, pairs and the earliest tie. -/
example : emit true 0 [⟨1, K.ord⟩, ⟨1, K.tab⟩, ⟨3, K.ord⟩, ⟨1, K.cr⟩] = [1, 3, 3, 0] := by decide
example : build 0 0 [1, 1, 3, 1] [1, 3, 3, 0] = [(0, 0), (1, 1), (2, 4), (5, 7), (6, 7)] := by decide
example : invFirst (build 0 0 [1, 1, 3, 1] [1, 3, 3, 0]) 7 = 5 := by decide

/-! ### Mapped token lists: order, disjointness, bounds, empty removal and coverage -/

/-- Tokens are scalar-index intervals `(from, to)`; `TokSorted p l` says they are ordered,
non-reversed and pairwise disjoint (each starts at or after the previous end, and after `p`). -/
def TokSorted : Nat → List (Nat × Nat) → Prop
  | _, [] => True
  | p, (a, b) :: r => p ≤ a ∧ a ≤ b ∧ TokSorted b r

/-- Map both endpoints through the same monotone display function `D`. -/
def mapTok (D : Nat → Nat) (t : Nat × Nat) : Nat × Nat := (D t.1, D t.2)

/-- Drop empty display intervals `[x, x)`. -/
def dropEmpty : List (Nat × Nat) → List (Nat × Nat)
  | [] => []
  | p :: r => if p.1 < p.2 then p :: dropEmpty r else dropEmpty r

/-- Total width of a token list. -/
def coverage : List (Nat × Nat) → Nat
  | [] => 0
  | p :: r => (p.2 - p.1) + coverage r

theorem tok_weaken : ∀ (l : List (Nat × Nat)) (p q : Nat), TokSorted p l → q ≤ p → TokSorted q l
  | [], _, _, _, _ => by simp [TokSorted]
  | (a, b) :: r, p, q, h, hq => by
      simp only [TokSorted] at h ⊢
      obtain ⟨h1, h2, h3⟩ := h
      exact ⟨by omega, h2, h3⟩

theorem tok_sorted_map (D : Nat → Nat) (hD : ∀ i j, i ≤ j → D i ≤ D j) :
    ∀ (l : List (Nat × Nat)) (p : Nat), TokSorted p l → TokSorted (D p) (l.map (mapTok D))
  | [], p, _ => by simp [TokSorted]
  | (a, b) :: r, p, h => by
      simp only [TokSorted] at h
      obtain ⟨h1, h2, h3⟩ := h
      have ih := tok_sorted_map D hD r b h3
      simp only [List.map_cons, mapTok, TokSorted]
      exact ⟨hD _ _ h1, hD _ _ h2, ih⟩

theorem tok_sorted_dropEmpty : ∀ (l : List (Nat × Nat)) (p : Nat), TokSorted p l →
    TokSorted p (dropEmpty l)
  | [], p, _ => by simp [dropEmpty, TokSorted]
  | (a, b) :: r, p, h => by
      simp only [TokSorted] at h
      obtain ⟨h1, h2, h3⟩ := h
      have ih := tok_sorted_dropEmpty r b h3
      by_cases hab : a < b
      · simp only [dropEmpty, ite_eq_left hab, TokSorted]
        exact ⟨h1, h2, ih⟩
      · simp only [dropEmpty, ite_eq_right hab]
        exact tok_weaken (dropEmpty r) b p ih (by omega)

theorem mem_dropEmpty : ∀ (l : List (Nat × Nat)) (p : Nat × Nat), p ∈ dropEmpty l →
    p ∈ l ∧ p.1 < p.2
  | [], p, h => by simp [dropEmpty] at h
  | q :: r, p, h => by
      by_cases hq : q.1 < q.2
      · simp only [dropEmpty, ite_eq_left hq, List.mem_cons] at h
        rcases h with h | h
        · subst h
          exact ⟨by simp, hq⟩
        · have := mem_dropEmpty r p h
          exact ⟨by simp [this.1], this.2⟩
      · simp only [dropEmpty, ite_eq_right hq] at h
        have := mem_dropEmpty r p h
        exact ⟨by simp [this.1], this.2⟩

/-- Removing empty intervals preserves the covered byte count: an empty interval is exactly
one of width zero. -/
theorem coverage_dropEmpty : ∀ l : List (Nat × Nat), coverage (dropEmpty l) = coverage l
  | [] => by simp [dropEmpty]
  | p :: r => by
      have ih := coverage_dropEmpty r
      by_cases h : p.1 < p.2
      · simp [dropEmpty, coverage, h, ih]
      · simp [dropEmpty, coverage, h, ih] <;> omega

/-- `D i = (dl.take i).sum` is monotone and the pair table's forward lookup at `S i` returns
it (`fwd_build`), so tokens at scalar boundaries map through the same function as the Odin
lookups. -/
theorem fwd_at_boundary (sw dl : List Nat) (i : Nat) (h : sw.length = dl.length)
    (hi : i ≤ sw.length) (hp : ∀ a ∈ sw, 0 < a) :
    fwd 0 (build 0 0 sw dl) ((sw.take i).sum) = (dl.take i).sum := by
  have := fwd_build sw dl 0 0 0 i h hi hp
  simpa using this

/-- Ordered, disjoint, in-bounds scalar tokens map to ordered, disjoint, in-bounds display
intervals; after empty removal every remaining interval is nonempty, still ordered and in
bounds, and the covered byte count is unchanged. -/
theorem mapped_tokens_wf (dl : List Nat) (n : Nat) (l : List (Nat × Nat))
    (hs : TokSorted 0 l) (hb : ∀ p ∈ l, p.2 ≤ n) :
    TokSorted ((dl.take 0).sum) (dropEmpty (l.map (mapTok (fun i => (dl.take i).sum)))) ∧
    (∀ p ∈ dropEmpty (l.map (mapTok (fun i => (dl.take i).sum))),
        p.1 < p.2 ∧ p.2 ≤ (dl.take n).sum) ∧
    coverage (dropEmpty (l.map (mapTok (fun i => (dl.take i).sum)))) =
      coverage (l.map (mapTok (fun i => (dl.take i).sum))) := by
  have hD : ∀ i j, i ≤ j → (dl.take i).sum ≤ (dl.take j).sum :=
    fun i j h => d_mono dl i j h
  refine ⟨?_, ?_, coverage_dropEmpty _⟩
  · exact tok_sorted_dropEmpty _ _ (tok_sorted_map (fun i => (dl.take i).sum) hD l 0 hs)
  · intro p hp
    obtain ⟨hm, hlt⟩ := mem_dropEmpty _ p hp
    obtain ⟨q, hq, hqp⟩ := List.mem_map.1 hm
    subst hqp
    exact ⟨hlt, hD _ _ (hb q hq)⟩

end Emaki.Syntax
