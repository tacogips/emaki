/-
  Justify.lean: proofs for the stateless parts of `odin/justify`.

  Reviewed against Emaki 6937479572a8e8fa83aecd514469fa73a44d409d
  (crates/emaki-core/src/justify/{solve,pretty}.rs), adapted from Anomaly's
  Rune (https://github.com/anomalyco/rune, MIT, Copyright Anomaly),
  rune-justify and rune-text/src/layout/pretty.rs, via Emaki
  emaki-core::justify.

  Scope. Everything below is an executable model over Nat with explicit
  hypotheses; it uses Lean core only (no Mathlib, no sorry, no new axioms).
  Proved here:
    1. greedy extension: the chosen end lies in [start+1, n] (also after a
       failed first extension) and the outer loop yields a contiguous
       nonempty partition of [0, n);
    2. strict progress of flattened solve slots (a predecessor lies in a
       strictly smaller prefix): the reverse traversal ends below the slot
       count within `n` steps and, reversed, is an ordered partition of
       [0, n);
    3. layered pretty slots: a reachable (l, e) reconstructs exactly l edges
       from (0, 0); translation and prefix splice preserve coverage and the
       greedy line count;
    4. minimum selection: the strict-< relaxation scan picks a proposal that
       is a member, minimal, and the earliest among equals; it is absent iff
       there is no proposal; this lifts to a prefix DP and to the ordered
       terminal scan;
    5. ordinary success keeps its winner, absence selects emergency, both
       passes absent leave the default first final slot, and failed pretty
       selection or any bypass returns the original greedy partition.
  Not proved here (needs separate review and the executable tests): the
  early-exit pruning equivalence, binary64 evaluation order, exceptional
  (infinite or NaN) scores, memory safety, and the Odin correspondence.
  Finite scores are modelled as Nat ranks and unreachable as `none`; the
  rounded per-line scores are supplied by the caller as functions.
-/

namespace Justify

/-! ### Ordered partitions -/

/-- `Part l a b`: `l` is a chain of nonempty half-open ranges covering `[a, b)`. -/
inductive Part : List (Nat × Nat) → Nat → Nat → Prop
  | nil {a : Nat} : Part [] a a
  | cons {s e b : Nat} {rest : List (Nat × Nat)} :
      s < e → Part rest e b → Part ((s, e) :: rest) s b

theorem Part.single {s e : Nat} (h : s < e) : Part [(s, e)] s e :=
  Part.cons h Part.nil

theorem Part.append {l1 l2 : List (Nat × Nat)} {a b c : Nat} (h1 : Part l1 a b) :
    Part l2 b c → Part (l1 ++ l2) a c := by
  induction h1 with
  | nil =>
    intro h2
    first
      | exact h2
      | simpa using h2
  | cons hlt _ ih =>
    intro h2
    exact Part.cons hlt (ih h2)

/-! ### 1. Greedy extension and the outer loop -/

/-- `fits start e` abstracts `natural(start, e) <= width`. Fuel `n` suffices. -/
def grow (fits : Nat → Nat → Bool) (n start : Nat) : Nat → Nat → Nat
  | 0, e => e
  | fuel + 1, e =>
      if e < n ∧ fits start (e + 1) = true then grow fits n start fuel (e + 1) else e

theorem grow_zero (fits : Nat → Nat → Bool) (n start e : Nat) :
    grow fits n start 0 e = e := by
  first
    | rfl
    | simp [grow]

theorem grow_succ_pos (fits : Nat → Nat → Bool) (n start k e : Nat)
    (hc : e < n ∧ fits start (e + 1) = true) :
    grow fits n start (k + 1) e = grow fits n start k (e + 1) := by
  first
    | simp [grow, hc]
    | (unfold grow; rw [ite_eq_left hc])

theorem grow_succ_neg (fits : Nat → Nat → Bool) (n start k e : Nat)
    (hc : ¬ (e < n ∧ fits start (e + 1) = true)) :
    grow fits n start (k + 1) e = e := by
  first
    | simp [grow, hc]
    | (unfold grow; rw [ite_eq_right hc])

/-- The chosen end stays within [e, n] for any current end e <= n. -/
theorem grow_bounds (fits : Nat → Nat → Bool) (n start : Nat) (fuel : Nat) :
    ∀ e, e ≤ n → e ≤ grow fits n start fuel e ∧ grow fits n start fuel e ≤ n := by
  induction fuel with
  | zero =>
    intro e h
    rw [grow_zero]
    exact ⟨Nat.le_refl e, h⟩
  | succ k ih =>
    intro e h
    by_cases hc : e < n ∧ fits start (e + 1) = true
    · rw [grow_succ_pos fits n start k e hc]
      obtain ⟨h1a, h1b⟩ := ih (e + 1) hc.1
      exact ⟨by omega, h1b⟩
    · rw [grow_succ_neg fits n start k e hc]
      exact ⟨Nat.le_refl e, h⟩

/-- For start < n the chosen end is in [start+1, n], even when the first
extension fails (an oversized single word). -/
theorem greedy_end_range (fits : Nat → Nat → Bool) (n start : Nat) (h : start < n) :
    start + 1 ≤ grow fits n start n (start + 1) ∧ grow fits n start n (start + 1) ≤ n :=
  grow_bounds fits n start n (start + 1) h

/-- The outer greedy loop with fuel; it emits the ranges `(start, end)`. -/
def chunks (fits : Nat → Nat → Bool) (n : Nat) : Nat → Nat → List (Nat × Nat)
  | 0, _ => []
  | fuel + 1, start =>
      if start < n then
        (start, grow fits n start n (start + 1)) ::
          chunks fits n fuel (grow fits n start n (start + 1))
      else []

theorem chunks_zero (fits : Nat → Nat → Bool) (n start : Nat) :
    chunks fits n 0 start = [] := by
  first
    | rfl
    | simp [chunks]

theorem chunks_succ_pos (fits : Nat → Nat → Bool) (n k start : Nat) (h : start < n) :
    chunks fits n (k + 1) start =
      (start, grow fits n start n (start + 1)) ::
        chunks fits n k (grow fits n start n (start + 1)) := by
  first
    | simp [chunks, h]
    | (unfold chunks; rw [ite_eq_left h])

theorem chunks_succ_neg (fits : Nat → Nat → Bool) (n k start : Nat) (h : ¬ start < n) :
    chunks fits n (k + 1) start = [] := by
  first
    | simp [chunks, h]
    | (unfold chunks; rw [ite_eq_right h])

/-- Contiguous nonempty coverage; induction on `n - start` through the fuel. -/
theorem chunks_part (fits : Nat → Nat → Bool) (n : Nat) :
    ∀ (fuel start : Nat), n - start ≤ fuel → start ≤ n →
      Part (chunks fits n fuel start) start n := by
  intro fuel
  induction fuel with
  | zero =>
    intro start hf hs
    have h : start = n := by omega
    rw [chunks_zero, h]
    exact Part.nil
  | succ k ih =>
    intro start hf hs
    by_cases hlt : start < n
    · obtain ⟨hb1, hb2⟩ := grow_bounds fits n start n (start + 1) hlt
      have hrest := ih (grow fits n start n (start + 1)) (by omega) hb2
      rw [chunks_succ_pos fits n k start hlt]
      exact Part.cons (by omega) hrest
    · have h : start = n := by omega
      rw [chunks_succ_neg fits n k start hlt, h]
      exact Part.nil

/-- The whole greedy pass with fuel n covers [0, n) with nonempty contiguous ranges. -/
theorem greedy_partition (fits : Nat → Nat → Bool) (n : Nat) :
    Part (chunks fits n n 0) 0 n :=
  chunks_part fits n n 0 (by omega) (by omega)

/-! ### 2. Strict progress of flattened slots -/

/-- Slot `s` belongs to prefix `s / S`. The stored predecessor of every slot
that is not in prefix zero must lie in a strictly smaller prefix (the update
rule only stores a source whose start is smaller than the destination end;
the default predecessor 0 is prefix 0). -/
def stop (S : Nat) (prev : Nat → Nat) : Nat → Nat → Nat
  | 0, s => s
  | fuel + 1, s => if S ≤ s then stop S prev fuel (prev s) else s

/-- The ranges of the reverse traversal, already in ascending order. -/
def trace (S : Nat) (prev : Nat → Nat) : Nat → Nat → List (Nat × Nat)
  | 0, _ => []
  | fuel + 1, s =>
      if S ≤ s then trace S prev fuel (prev s) ++ [(prev s / S, s / S)] else []

theorem stop_zero (S : Nat) (prev : Nat → Nat) (s : Nat) : stop S prev 0 s = s := by
  first
    | rfl
    | simp [stop]

theorem stop_succ_pos (S : Nat) (prev : Nat → Nat) (k s : Nat) (h : S ≤ s) :
    stop S prev (k + 1) s = stop S prev k (prev s) := by
  first
    | simp [stop, h]
    | (unfold stop; rw [ite_eq_left h])

theorem stop_succ_neg (S : Nat) (prev : Nat → Nat) (k s : Nat) (h : ¬ S ≤ s) :
    stop S prev (k + 1) s = s := by
  first
    | simp [stop, h]
    | (unfold stop; rw [ite_eq_right h])

theorem trace_zero (S : Nat) (prev : Nat → Nat) (s : Nat) : trace S prev 0 s = [] := by
  first
    | rfl
    | simp [trace]

theorem trace_succ_pos (S : Nat) (prev : Nat → Nat) (k s : Nat) (h : S ≤ s) :
    trace S prev (k + 1) s = trace S prev k (prev s) ++ [(prev s / S, s / S)] := by
  first
    | simp [trace, h]
    | (unfold trace; rw [ite_eq_left h])

theorem trace_succ_neg (S : Nat) (prev : Nat → Nat) (k s : Nat) (h : ¬ S ≤ s) :
    trace S prev (k + 1) s = [] := by
  first
    | simp [trace, h]
    | (unfold trace; rw [ite_eq_right h])

theorem lt_of_div_zero {S s : Nat} (hS : 0 < S) (h : s / S = 0) : s < S := by
  have h1 := Nat.div_add_mod s S
  have h2 := Nat.mod_lt s hS
  rw [h] at h1
  omega

/-- The reverse traversal leaves the slot grid (slot < S, prefix 0) within
`s / S` steps, so within `n` steps from a terminal slot of prefix n. -/
theorem stop_lt (S : Nat) (hS : 0 < S) (prev : Nat → Nat)
    (hprog : ∀ s, S ≤ s → prev s / S < s / S) :
    ∀ (fuel s : Nat), s / S ≤ fuel → stop S prev fuel s < S := by
  intro fuel
  induction fuel with
  | zero =>
    intro s h
    rw [stop_zero]
    exact lt_of_div_zero hS (Nat.eq_zero_of_le_zero h)
  | succ k ih =>
    intro s h
    by_cases hs : S ≤ s
    · rw [stop_succ_pos S prev k s hs]
      have hp := hprog s hs
      exact ih (prev s) (by omega)
    · rw [stop_succ_neg S prev k s hs]
      omega

/-- The traversal always forms a chain of nonempty ranges ending at `s / S`. -/
theorem trace_part (S : Nat) (prev : Nat → Nat)
    (hprog : ∀ s, S ≤ s → prev s / S < s / S) :
    ∀ (fuel s : Nat), Part (trace S prev fuel s) (stop S prev fuel s / S) (s / S) := by
  intro fuel
  induction fuel with
  | zero =>
    intro s
    rw [trace_zero, stop_zero]
    exact Part.nil
  | succ k ih =>
    intro s
    by_cases hs : S ≤ s
    · rw [trace_succ_pos S prev k s hs, stop_succ_pos S prev k s hs]
      exact Part.append (ih (prev s)) (Part.single (hprog s hs))
    · rw [trace_succ_neg S prev k s hs, stop_succ_neg S prev k s hs]
      exact Part.nil

/-- Reversed, the traversal from a terminal slot of prefix `s / S = n` is an
ordered partition of [0, n). -/
theorem trace_covers (S : Nat) (hS : 0 < S) (prev : Nat → Nat)
    (hprog : ∀ s, S ≤ s → prev s / S < s / S) (fuel s : Nat) (hf : s / S ≤ fuel) :
    Part (trace S prev fuel s) 0 (s / S) := by
  have h := trace_part S prev hprog fuel s
  have hlt := stop_lt S hS prev hprog fuel s hf
  have h0 : stop S prev fuel s / S = 0 := Nat.div_eq_of_lt hlt
  rw [h0] at h
  exact h

/-- The number of reconstructed lines never exceeds the fuel (n). -/
theorem trace_length_le (S : Nat) (prev : Nat → Nat) :
    ∀ (fuel s : Nat), (trace S prev fuel s).length ≤ fuel := by
  intro fuel
  induction fuel with
  | zero =>
    intro s
    rw [trace_zero]
    first
      | simp
      | exact Nat.le_refl _
  | succ k ih =>
    intro s
    by_cases hs : S ≤ s
    · rw [trace_succ_pos S prev k s hs]
      have := ih (prev s)
      simp only [List.length_append, List.length_cons, List.length_nil]
      omega
    · rw [trace_succ_neg S prev k s hs]
      simp

/-! ### 3. Layered pretty slots, translation and splice -/

/-- `pv l e` is the stored predecessor of cell (l, e). A cell is reachable when
it is the origin, or its stored predecessor is a reachable cell of the previous
row with a strictly smaller word index. -/
inductive Reach (pv : Nat → Nat → Nat) : Nat → Nat → Prop
  | origin : Reach pv 0 0
  | step {l e : Nat} : Reach pv l (pv (l + 1) e) → pv (l + 1) e < e → Reach pv (l + 1) e

/-- Follow `l` stored predecessors backwards, oldest range first. -/
def back (pv : Nat → Nat → Nat) : Nat → Nat → List (Nat × Nat)
  | 0, _ => []
  | l + 1, e => back pv l (pv (l + 1) e) ++ [(pv (l + 1) e, e)]

theorem back_zero (pv : Nat → Nat → Nat) (e : Nat) : back pv 0 e = [] := by
  first
    | rfl
    | simp [back]

theorem back_succ (pv : Nat → Nat → Nat) (l e : Nat) :
    back pv (l + 1) e = back pv l (pv (l + 1) e) ++ [(pv (l + 1) e, e)] := by
  first
    | rfl
    | simp [back]

/-- A reachable (l, e) reconstructs exactly l edges from (0, 0) to (0, e). -/
theorem reach_back {pv : Nat → Nat → Nat} {l e : Nat} (h : Reach pv l e) :
    Part (back pv l e) 0 e ∧ (back pv l e).length = l := by
  induction h with
  | origin =>
    rw [back_zero]
    exact ⟨Part.nil, rfl⟩
  | @step l e hr hlt ih =>
    rw [back_succ]
    refine ⟨Part.append ih.1 (Part.single hlt), ?_⟩
    rw [List.length_append, ih.2] <;> simp

/-- Translate ranges by `a` (the frozen prefix offset). -/
def shift (a : Nat) (l : List (Nat × Nat)) : List (Nat × Nat) :=
  l.map (fun r => (a + r.1, a + r.2))

theorem shift_length (a : Nat) (l : List (Nat × Nat)) : (shift a l).length = l.length := by
  unfold shift
  simp

theorem shift_part {a : Nat} {l : List (Nat × Nat)} {x y : Nat} (h : Part l x y) :
    Part (shift a l) (a + x) (a + y) := by
  induction h with
  | nil =>
    exact Part.nil
  | @cons s e b rest hlt hrest ih =>
    show Part ((a + s, a + e) :: shift a rest) (a + s) (a + b)
    exact Part.cons (by omega) ih

/-- Prefix splice: a frozen greedy prefix over [0, a) followed by a translated
tail over [0, m) covers [0, a + m) and has the summed line count. -/
theorem splice_part {pre tail : List (Nat × Nat)} {a m : Nat}
    (hp : Part pre 0 a) (ht : Part tail 0 m) :
    Part (pre ++ shift a tail) 0 (a + m) ∧
      (pre ++ shift a tail).length = pre.length + tail.length := by
  have h1 := shift_part (a := a) ht
  rw [Nat.add_zero] at h1
  refine ⟨Part.append hp h1, ?_⟩
  rw [List.length_append, shift_length]

/-- Pretty reconstruction: with the frozen prefix of `pl` greedy lines over
[0, a) and a reachable terminal (t, m) with `a + m = n` and `pl + t = lc`, the
rebuilt paragraph is an ordered partition of [0, n) with the greedy count `lc`. -/
theorem pretty_rebuild {pv : Nat → Nat → Nat} {pre : List (Nat × Nat)} {a pl t m n lc : Nat}
    (hp : Part pre 0 a) (hpl : pre.length = pl) (hr : Reach pv t m)
    (han : a + m = n) (hlc : pl + t = lc) :
    Part (pre ++ shift a (back pv t m)) 0 n ∧
      (pre ++ shift a (back pv t m)).length = lc := by
  obtain ⟨hb, hl⟩ := reach_back hr
  obtain ⟨h1, h2⟩ := splice_part hp hb
  rw [han] at h1
  refine ⟨h1, ?_⟩
  rw [h2, hpl, hl]
  exact hlc

/-! ### 4. Minimum selection by strict-< relaxation -/

section Selection

variable {α : Type}

/-- Fold proposals `(score, id)` in order into the current cell `cur`
(`none` is +infinity); a proposal replaces the cell only when strictly smaller. -/
def pick : Option (Nat × α) → List (Nat × α) → Option (Nat × α)
  | cur, [] => cur
  | none, x :: xs => pick (some x) xs
  | some y, x :: xs => if x.1 < y.1 then pick (some x) xs else pick (some y) xs

theorem pick_nil (cur : Option (Nat × α)) : pick cur [] = cur := by
  first
    | rfl
    | simp [pick]

theorem pick_none_cons (x : Nat × α) (xs : List (Nat × α)) :
    pick none (x :: xs) = pick (some x) xs := by
  first
    | rfl
    | simp [pick]

theorem pick_some_cons_lt {y x : Nat × α} {xs : List (Nat × α)} (h : x.1 < y.1) :
    pick (some y) (x :: xs) = pick (some x) xs := by
  first
    | simp [pick, h]
    | (unfold pick; rw [ite_eq_left h])

theorem pick_some_cons_ge {y x : Nat × α} {xs : List (Nat × α)} (h : ¬ x.1 < y.1) :
    pick (some y) (x :: xs) = pick (some y) xs := by
  first
    | simp [pick, h]
    | (unfold pick; rw [ite_eq_right h])

theorem pick_some_ne_none :
    ∀ (ps : List (Nat × α)) (y : Nat × α), pick (some y) ps ≠ none := by
  intro ps
  induction ps with
  | nil =>
    intro y h
    rw [pick_nil] at h
    cases h
  | cons x xs ih =>
    intro y h
    by_cases hlt : x.1 < y.1
    · rw [pick_some_cons_lt hlt] at h
      exact ih x h
    · rw [pick_some_cons_ge hlt] at h
      exact ih y h

/-- Absent iff no proposal and no current cell. -/
theorem pick_eq_none :
    ∀ (ps : List (Nat × α)) (cur : Option (Nat × α)),
      pick cur ps = none → cur = none ∧ ps = [] := by
  intro ps
  induction ps with
  | nil =>
    intro cur h
    rw [pick_nil] at h
    exact ⟨h, rfl⟩
  | cons x xs ih =>
    intro cur h
    exfalso
    cases cur with
    | none =>
      rw [pick_none_cons] at h
      exact pick_some_ne_none xs x h
    | some y =>
      by_cases hlt : x.1 < y.1
      · rw [pick_some_cons_lt hlt] at h
        exact pick_some_ne_none xs x h
      · rw [pick_some_cons_ge hlt] at h
        exact pick_some_ne_none xs y h

theorem pick_of_nil_none : pick (none : Option (Nat × α)) [] = none := pick_nil none

/-- The winner is the current cell or a proposal. -/
theorem pick_mem :
    ∀ (ps : List (Nat × α)) (cur : Option (Nat × α)) (w : Nat × α),
      pick cur ps = some w → cur = some w ∨ w ∈ ps := by
  intro ps
  induction ps with
  | nil =>
    intro cur w h
    rw [pick_nil] at h
    exact Or.inl h
  | cons x xs ih =>
    intro cur w h
    cases cur with
    | none =>
      rw [pick_none_cons] at h
      rcases ih (some x) w h with h1 | h1
      · have hx : x = w := Option.some.inj h1
        right
        rw [← hx]
        exact List.mem_cons.mpr (Or.inl rfl)
      · right
        exact List.mem_cons.mpr (Or.inr h1)
    | some y =>
      by_cases hlt : x.1 < y.1
      · rw [pick_some_cons_lt hlt] at h
        rcases ih (some x) w h with h1 | h1
        · have hx : x = w := Option.some.inj h1
          right
          rw [← hx]
          exact List.mem_cons.mpr (Or.inl rfl)
        · right
          exact List.mem_cons.mpr (Or.inr h1)
      · rw [pick_some_cons_ge hlt] at h
        rcases ih (some y) w h with h1 | h1
        · exact Or.inl h1
        · right
          exact List.mem_cons.mpr (Or.inr h1)

/-- The winner is minimal against the current cell and every proposal. -/
theorem pick_min :
    ∀ (ps : List (Nat × α)) (cur : Option (Nat × α)) (w : Nat × α),
      pick cur ps = some w →
        (∀ y, cur = some y → w.1 ≤ y.1) ∧ (∀ x ∈ ps, w.1 ≤ x.1) := by
  intro ps
  induction ps with
  | nil =>
    intro cur w h
    rw [pick_nil] at h
    refine ⟨?_, ?_⟩
    · intro y hy
      rw [h] at hy
      have hyw : w = y := Option.some.inj hy
      rw [hyw]
      exact Nat.le_refl _
    · intro x hx
      simp at hx
  | cons x xs ih =>
    intro cur w h
    cases cur with
    | none =>
      rw [pick_none_cons] at h
      obtain ⟨h1, h2⟩ := ih (some x) w h
      refine ⟨?_, ?_⟩
      · intro y hy
        cases hy
      · intro z hz
        rcases List.mem_cons.mp hz with hz | hz
        · rw [hz]
          exact h1 x rfl
        · exact h2 z hz
    | some y =>
      by_cases hlt : x.1 < y.1
      · rw [pick_some_cons_lt hlt] at h
        obtain ⟨h1, h2⟩ := ih (some x) w h
        have hwx : w.1 ≤ x.1 := h1 x rfl
        refine ⟨?_, ?_⟩
        · intro y' hy'
          have hyy : y = y' := Option.some.inj hy'
          rw [← hyy]
          omega
        · intro z hz
          rcases List.mem_cons.mp hz with hz | hz
          · rw [hz]
            exact hwx
          · exact h2 z hz
      · rw [pick_some_cons_ge hlt] at h
        obtain ⟨h1, h2⟩ := ih (some y) w h
        have hwy : w.1 ≤ y.1 := h1 y rfl
        refine ⟨?_, ?_⟩
        · intro y' hy'
          have hyy : y = y' := Option.some.inj hy'
          rw [← hyy]
          exact hwy
        · intro z hz
          rcases List.mem_cons.mp hz with hz | hz
          · rw [hz]
            omega
          · exact h2 z hz

/-- A current cell no proposal beats is kept, so later ties never replace it. -/
theorem pick_keeps :
    ∀ (ps : List (Nat × α)) (y : Nat × α), (∀ x ∈ ps, y.1 ≤ x.1) →
      pick (some y) ps = some y := by
  intro ps
  induction ps with
  | nil =>
    intro y _
    exact pick_nil (some y)
  | cons x xs ih =>
    intro y h
    have hx : y.1 ≤ x.1 := h x (List.mem_cons.mpr (Or.inl rfl))
    have hge : ¬ x.1 < y.1 := by omega
    rw [pick_some_cons_ge hge]
    exact ih y (fun z hz => h z (List.mem_cons.mpr (Or.inr hz)))

/-- Earliest among equals: if the first proposal is minimal (ties included)
it wins from an empty cell. -/
theorem pick_first_min (x : Nat × α) (xs : List (Nat × α)) (h : ∀ z ∈ xs, x.1 ≤ z.1) :
    pick none (x :: xs) = some x := by
  rw [pick_none_cons]
  exact pick_keeps xs x h

/-- The winner splits the scan: everything before it is strictly worse,
everything after it is at least as bad (so ties go to the earliest proposal),
and it strictly beat the starting cell. -/
theorem pick_decomp :
    ∀ (ps : List (Nat × α)) (cur : Option (Nat × α)) (w : Nat × α),
      pick cur ps = some w →
        (cur = some w ∧ ∀ y ∈ ps, w.1 ≤ y.1) ∨
        (∃ pre post, ps = pre ++ w :: post ∧ (∀ y ∈ pre, w.1 < y.1) ∧
          (∀ y ∈ post, w.1 ≤ y.1) ∧ ∀ c0, cur = some c0 → w.1 < c0.1) := by
  intro ps
  induction ps with
  | nil =>
    intro cur w h
    rw [pick_nil] at h
    left
    refine ⟨h, ?_⟩
    intro y hy
    simp at hy
  | cons x xs ih =>
    intro cur w h
    cases cur with
    | none =>
      rw [pick_none_cons] at h
      rcases ih (some x) w h with ⟨h1, h2⟩ | ⟨pre, post, h1, h2, h3, h4⟩
      · right
        have hx : x = w := Option.some.inj h1
        refine ⟨[], xs, ?_, ?_, h2, ?_⟩
        · simp [hx]
        · intro y hy
          simp at hy
        · intro c0 hc
          cases hc
      · right
        have hwx : w.1 < x.1 := h4 x rfl
        refine ⟨x :: pre, post, ?_, ?_, h3, ?_⟩
        · simp [h1]
        · intro y hy
          rcases List.mem_cons.mp hy with hy | hy
          · rw [hy]
            exact hwx
          · exact h2 y hy
        · intro c0 hc
          cases hc
    | some y0 =>
      by_cases hlt : x.1 < y0.1
      · rw [pick_some_cons_lt hlt] at h
        rcases ih (some x) w h with ⟨h1, h2⟩ | ⟨pre, post, h1, h2, h3, h4⟩
        · right
          have hx : x = w := Option.some.inj h1
          refine ⟨[], xs, ?_, ?_, h2, ?_⟩
          · simp [hx]
          · intro y hy
            simp at hy
          · intro c0 hc
            have hyc : y0 = c0 := Option.some.inj hc
            have e1 : w.1 = x.1 := by rw [hx]
            have e2 : c0.1 = y0.1 := by rw [hyc]
            omega
        · right
          have hwx : w.1 < x.1 := h4 x rfl
          refine ⟨x :: pre, post, ?_, ?_, h3, ?_⟩
          · simp [h1]
          · intro y hy
            rcases List.mem_cons.mp hy with hy | hy
            · rw [hy]
              exact hwx
            · exact h2 y hy
          · intro c0 hc
            have hyc : y0 = c0 := Option.some.inj hc
            have e2 : c0.1 = y0.1 := by rw [hyc]
            omega
      · rw [pick_some_cons_ge hlt] at h
        rcases ih (some y0) w h with ⟨h1, h2⟩ | ⟨pre, post, h1, h2, h3, h4⟩
        · left
          have hw : y0 = w := Option.some.inj h1
          have e : w.1 = y0.1 := by rw [hw]
          refine ⟨h1, ?_⟩
          intro y hy
          rcases List.mem_cons.mp hy with hy | hy
          · rw [hy]
            omega
          · exact h2 y hy
        · right
          have hw : w.1 < y0.1 := h4 y0 rfl
          refine ⟨x :: pre, post, ?_, ?_, h3, ?_⟩
          · simp [h1]
          · intro y hy
            rcases List.mem_cons.mp hy with hy | hy
            · rw [hy]
              omega
            · exact h2 y hy
          · intro c0 hc
            have hyc : y0 = c0 := Option.some.inj hc
            have e2 : c0.1 = y0.1 := by rw [hyc]
            omega

end Selection

/-! ### Lift to the prefix DP -/

/-- Start candidates for end `e`, newest first: `e-1, ..., 0`. -/
def desc : Nat → List Nat
  | 0 => []
  | k + 1 => k :: desc k

theorem mem_desc : ∀ (e s : Nat), s ∈ desc e ↔ s < e := by
  intro e
  induction e with
  | zero =>
    intro s
    simp [desc]
  | succ k ih =>
    intro s
    have h : desc (k + 1) = k :: desc k := by
      first
        | rfl
        | simp [desc]
    rw [h, List.mem_cons, ih s]
    omega

/-- The proposals into end `e` in scan order: each reachable start `s` (a cell
with a selected score `best s = some c`) offers `(c + w s e, s)` where
`w s e` is the supplied rounded transition score. Unreachable starts offer
nothing. -/
def props (best : Nat → Option Nat) (w : Nat → Nat → Nat) (e : Nat) (ss : List Nat) :
    List (Nat × Nat) :=
  ss.filterMap (fun s => (best s).map (fun c => (c + w s e, s)))

theorem mem_props (best : Nat → Option Nat) (w : Nat → Nat → Nat) (e : Nat)
    (ss : List Nat) (x : Nat × Nat) :
    x ∈ props best w e ss ↔
      ∃ s c0, s ∈ ss ∧ best s = some c0 ∧ x = (c0 + w s e, s) := by
  unfold props
  rw [List.mem_filterMap]
  constructor
  · rintro ⟨a, ha, hfa⟩
    cases hb : best a with
    | none =>
      rw [hb] at hfa
      first
        | (simp at hfa)
        | cases hfa
    | some c0 =>
      rw [hb] at hfa
      have hx : (c0 + w a e, a) = x := Option.some.inj hfa
      exact ⟨a, c0, ha, hb, hx.symm⟩
  · rintro ⟨s, c0, hs, hb, hx⟩
    refine ⟨s, hs, ?_⟩
    rw [hb, hx] <;> rfl

/-- With the DP cell `best e` holding the selected winner `(score, pred e)`
of the ordered relaxations, the selected predecessor is a real incoming edge,
the score is minimal over all visited transitions, and the winner is the
earliest minimal proposal in scan order. The hypotheses `hdp` are the explicit
finite-score assumption: scores are Nat ranks and each cell records the pick. -/
theorem dp_selects (best : Nat → Option Nat) (pred : Nat → Nat) (w : Nat → Nat → Nat)
    (hdp : ∀ e, 0 < e →
      pick none (props best w e (desc e)) = (best e).map (fun c => (c, pred e)))
    (e c : Nat) (he : 0 < e) (hc : best e = some c) :
    (∃ c0, best (pred e) = some c0 ∧ pred e < e ∧ c = c0 + w (pred e) e) ∧
    (∀ s c', s < e → best s = some c' → c ≤ c' + w s e) ∧
    (∃ pre post, props best w e (desc e) = pre ++ (c, pred e) :: post ∧
      (∀ y ∈ pre, c < y.1) ∧ (∀ y ∈ post, c ≤ y.1)) := by
  have hsel : pick none (props best w e (desc e)) = some (c, pred e) := by
    rw [hdp e he, hc] <;> rfl
  refine ⟨?_, ?_, ?_⟩
  · rcases pick_mem _ none _ hsel with h | h
    · cases h
    · obtain ⟨s, c0, hs, hb, hx⟩ := (mem_props best w e (desc e) _).mp h
      have hpair := Prod.mk.inj hx
      have h1 : c = c0 + w s e := hpair.1
      have h2 : pred e = s := hpair.2
      rw [h2]
      exact ⟨c0, hb, (mem_desc e s).mp hs, h1⟩
  · intro s c' hs hb
    have hmem : (c' + w s e, s) ∈ props best w e (desc e) :=
      (mem_props best w e (desc e) _).mpr ⟨s, c', (mem_desc e s).mpr hs, hb, rfl⟩
    exact (pick_min _ none _ hsel).2 _ hmem
  · rcases pick_decomp _ none _ hsel with ⟨h, _⟩ | ⟨pre, post, h1, h2, h3, _⟩
    · cases h
    · exact ⟨pre, post, h1, h2, h3⟩

/-- The cell is absent iff no start offered a proposal. -/
theorem dp_absent (best : Nat → Option Nat) (pred : Nat → Nat) (w : Nat → Nat → Nat)
    (hdp : ∀ e, 0 < e →
      pick none (props best w e (desc e)) = (best e).map (fun c => (c, pred e)))
    (e : Nat) (he : 0 < e) (hn : best e = none) :
    ∀ s c', s < e → best s = some c' → False := by
  intro s c' hs hb
  have hsel : pick none (props best w e (desc e)) = none := by
    rw [hdp e he, hn] <;> rfl
  obtain ⟨_, hps⟩ := pick_eq_none _ none hsel
  have hmem : (c' + w s e, s) ∈ props best w e (desc e) :=
    (mem_props best w e (desc e) _).mpr ⟨s, c', (mem_desc e s).mpr hs, hb, rfl⟩
  rw [hps] at hmem
  simp at hmem

/-! ### Terminal scan and pass selection -/

/-- Scores with `none` as +infinity: `better a b` is strict `a < b`. -/
def better : Option Nat → Option Nat → Bool
  | some x, some y => decide (x < y)
  | some _, none => true
  | none, _ => false

theorem better_irrefl (a : Option Nat) : better a a = false := by
  cases a <;> simp [better]

theorem better_trans (a b c : Option Nat) :
    better a b = true → better b c = true → better a c = true := by
  intro h1 h2
  cases a <;> cases b <;> cases c <;> simp [better] at h1 h2 ⊢ <;> omega

theorem not_better_trans (a b c : Option Nat) :
    better a b = false → better b c = false → better a c = false := by
  intro h1 h2
  cases a <;> cases b <;> cases c <;> simp [better] at h1 h2 ⊢ <;> omega

/-- The terminal scan (`cheapest`): first strictly smallest slot, scanning the
remaining indices in order from the current best. -/
def scan (costs : Nat → Option Nat) : Nat → List Nat → Nat
  | best, [] => best
  | best, i :: is =>
      if better (costs i) (costs best) = true then scan costs i is else scan costs best is

theorem scan_nil (costs : Nat → Option Nat) (best : Nat) : scan costs best [] = best := by
  first
    | rfl
    | simp [scan]

theorem scan_cons_better (costs : Nat → Option Nat) (best i : Nat) (is : List Nat)
    (h : better (costs i) (costs best) = true) :
    scan costs best (i :: is) = scan costs i is := by
  first
    | simp [scan, h]
    | (unfold scan; rw [ite_eq_left h])

theorem scan_cons_keep (costs : Nat → Option Nat) (best i : Nat) (is : List Nat)
    (h : better (costs i) (costs best) = false) :
    scan costs best (i :: is) = scan costs best is := by
  have hn : ¬ (better (costs i) (costs best) = true) := by simp [h]
  first
    | simp [scan, h]
    | (unfold scan; rw [ite_eq_right hn])

theorem scan_mem (costs : Nat → Option Nat) :
    ∀ (is : List Nat) (best : Nat), scan costs best is = best ∨ scan costs best is ∈ is := by
  intro is
  induction is with
  | nil =>
    intro best
    rw [scan_nil]
    exact Or.inl rfl
  | cons i is ih =>
    intro best
    by_cases h : better (costs i) (costs best) = true
    · rw [scan_cons_better costs best i is h]
      rcases ih i with h1 | h1
      · right
        rw [h1]
        exact List.mem_cons.mpr (Or.inl rfl)
      · right
        exact List.mem_cons.mpr (Or.inr h1)
    · have h' : better (costs i) (costs best) = false := by simpa using h
      rw [scan_cons_keep costs best i is h']
      rcases ih best with h1 | h1
      · exact Or.inl h1
      · right
        exact List.mem_cons.mpr (Or.inr h1)

/-- No scanned slot (including the starting one) is strictly better than the result. -/
theorem scan_min (costs : Nat → Option Nat) :
    ∀ (is : List Nat) (best j : Nat), (j = best ∨ j ∈ is) →
      better (costs j) (costs (scan costs best is)) = false := by
  intro is
  induction is with
  | nil =>
    intro best j hj
    rw [scan_nil]
    rcases hj with hj | hj
    · rw [hj]
      exact better_irrefl _
    · simp at hj
  | cons i is ih =>
    intro best j hj
    by_cases h : better (costs i) (costs best) = true
    · rw [scan_cons_better costs best i is h]
      rcases hj with hj | hj
      · -- j = best: costs i < costs best and the result is not better than i
        have hi : better (costs i) (costs (scan costs i is)) = false := ih i i (Or.inl rfl)
        rw [hj]
        cases hb : better (costs best) (costs (scan costs i is))
        · rfl
        · have := better_trans _ _ _ h hb
          rw [this] at hi
          cases hi
      · rcases List.mem_cons.mp hj with hj | hj
        · rw [hj]
          exact ih i i (Or.inl rfl)
        · exact ih i j (Or.inr hj)
    · have h' : better (costs i) (costs best) = false := by simpa using h
      rw [scan_cons_keep costs best i is h']
      rcases hj with hj | hj
      · exact ih best j (Or.inl hj)
      · rcases List.mem_cons.mp hj with hj | hj
        · rw [hj]
          exact not_better_trans _ _ _ h' (ih best best (Or.inl rfl))
        · exact ih best j (Or.inr hj)

/-- All remaining slots infinite: the scan keeps its starting (first) slot. -/
theorem scan_all_none (costs : Nat → Option Nat) :
    ∀ (is : List Nat) (best : Nat), (∀ j ∈ is, costs j = none) → scan costs best is = best := by
  intro is
  induction is with
  | nil =>
    intro best _
    exact scan_nil costs best
  | cons i is ih =>
    intro best h
    have hi : costs i = none := h i (List.mem_cons.mpr (Or.inl rfl))
    have hk : better (costs i) (costs best) = false := by
      rw [hi] <;> rfl
    rw [scan_cons_keep costs best i is hk]
    exact ih best (fun j hj => h j (List.mem_cons.mpr (Or.inr hj)))

/-- Some slot is finite. -/
def anyFinite (costs : Nat → Option Nat) : List Nat → Bool
  | [] => false
  | j :: js =>
      match costs j with
      | none => anyFinite costs js
      | some _ => true

theorem anyFinite_nil (costs : Nat → Option Nat) : anyFinite costs [] = false := by
  first
    | rfl
    | simp [anyFinite]

theorem anyFinite_cons_none (costs : Nat → Option Nat) (j : Nat) (js : List Nat)
    (h : costs j = none) : anyFinite costs (j :: js) = anyFinite costs js := by
  simp [anyFinite, h]

theorem anyFinite_cons_some (costs : Nat → Option Nat) (j : Nat) (js : List Nat) (c : Nat)
    (h : costs j = some c) : anyFinite costs (j :: js) = true := by
  simp [anyFinite, h]

theorem anyFinite_true (costs : Nat → Option Nat) :
    ∀ (l : List Nat), anyFinite costs l = true → ∃ j, j ∈ l ∧ ∃ c, costs j = some c := by
  intro l
  induction l with
  | nil =>
    intro h
    rw [anyFinite_nil] at h
    cases h
  | cons j js ih =>
    intro h
    cases hc : costs j with
    | some c =>
      exact ⟨j, List.mem_cons.mpr (Or.inl rfl), c, hc⟩
    | none =>
      rw [anyFinite_cons_none costs j js hc] at h
      obtain ⟨k, hk, hk2⟩ := ih h
      exact ⟨k, List.mem_cons.mpr (Or.inr hk), hk2⟩

theorem anyFinite_false (costs : Nat → Option Nat) :
    ∀ (l : List Nat), anyFinite costs l = false → ∀ j ∈ l, costs j = none := by
  intro l
  induction l with
  | nil =>
    intro _ j hj
    simp at hj
  | cons j js ih =>
    intro h k hk
    cases hc : costs j with
    | some c =>
      rw [anyFinite_cons_some costs j js c hc] at h
      cases h
    | none =>
      rw [anyFinite_cons_none costs j js hc] at h
      rcases List.mem_cons.mp hk with hk | hk
      · rw [hk]
        exact hc
      · exact ih h k hk

/-- A finite slot anywhere in the scanned range makes the scan pick a finite slot. -/
theorem scan_finite (costs : Nat → Option Nat) (best : Nat) (is : List Nat)
    (j : Nat) (hj : j = best ∨ j ∈ is) (c : Nat) (hc : costs j = some c) :
    costs (scan costs best is) ≠ none := by
  intro hnone
  have h := scan_min costs is best j hj
  rw [hnone, hc] at h
  simp [better] at h

/-- Pass selection over the final slots `hd :: rest`. Pass 0 is ordinary,
pass 1 emergency (retried even for Strict). -/
def selectFinal (c0 c1 : Nat → Option Nat) (hd : Nat) (rest : List Nat) : Nat × Nat :=
  if anyFinite c0 (hd :: rest) = true then (0, scan c0 hd rest)
  else (1, scan c1 hd rest)

/-- Ordinary success keeps its winner, and the winner is finite. -/
theorem ordinary_keeps (c0 c1 : Nat → Option Nat) (hd : Nat) (rest : List Nat)
    (h : anyFinite c0 (hd :: rest) = true) :
    selectFinal c0 c1 hd rest = (0, scan c0 hd rest) ∧
      c0 (scan c0 hd rest) ≠ none := by
  have hs : selectFinal c0 c1 hd rest = (0, scan c0 hd rest) := by
    unfold selectFinal
    rw [ite_eq_left h]
  refine ⟨hs, ?_⟩
  obtain ⟨j, hj, c, hc⟩ := anyFinite_true c0 _ h
  have hj' : j = hd ∨ j ∈ rest := by
    rcases List.mem_cons.mp hj with h1 | h1
    · exact Or.inl h1
    · exact Or.inr h1
  exact scan_finite c0 hd rest j hj' c hc

/-- Absence in the ordinary pass selects the emergency pass. -/
theorem absence_selects_emergency (c0 c1 : Nat → Option Nat) (hd : Nat) (rest : List Nat)
    (h : anyFinite c0 (hd :: rest) = false) :
    selectFinal c0 c1 hd rest = (1, scan c1 hd rest) := by
  have hn : ¬ (anyFinite c0 (hd :: rest) = true) := by simp [h]
  unfold selectFinal
  rw [ite_eq_right hn]

/-- Both passes absent: the default first final slot is selected, in the
emergency pass (Rust then follows the stored predecessors from it). -/
theorem both_absent_default (c0 c1 : Nat → Option Nat) (hd : Nat) (rest : List Nat)
    (h0 : anyFinite c0 (hd :: rest) = false) (h1 : ∀ j ∈ rest, c1 j = none) :
    selectFinal c0 c1 hd rest = (1, hd) := by
  rw [absence_selects_emergency c0 c1 hd rest h0]
  rw [scan_all_none c1 rest hd h1]

/-! ### 5. Pretty fallback -/

/-- `bypass`: height < 2, max_tail_lines < 2, multi-word or wide last line,
or m <= t. `finite`: the terminal cell is finite. -/
def prettyResult (greedy rebalanced : List (Nat × Nat)) (bypass finite : Bool) :
    List (Nat × Nat) :=
  if (bypass || !finite) = true then greedy else rebalanced

theorem pretty_bypass (greedy rebalanced : List (Nat × Nat)) (finite : Bool) :
    prettyResult greedy rebalanced true finite = greedy := by
  unfold prettyResult
  simp

theorem pretty_nonfinite (greedy rebalanced : List (Nat × Nat)) (bypass : Bool) :
    prettyResult greedy rebalanced bypass false = greedy := by
  unfold prettyResult
  simp

/-- Whatever branch is taken the result is an ordered partition of [0, n) with
the greedy line count, provided the rebalanced candidate is (see `pretty_rebuild`). -/
theorem pretty_result_partition (greedy rebalanced : List (Nat × Nat)) (bypass finite : Bool)
    (n lc : Nat) (hg : Part greedy 0 n) (hgl : greedy.length = lc)
    (hr : Part rebalanced 0 n) (hrl : rebalanced.length = lc) :
    Part (prettyResult greedy rebalanced bypass finite) 0 n ∧
      (prettyResult greedy rebalanced bypass finite).length = lc := by
  unfold prettyResult
  by_cases h : (bypass || !finite) = true
  · rw [ite_eq_left h]
    exact ⟨hg, hgl⟩
  · rw [ite_eq_right h]
    exact ⟨hr, hrl⟩

end Justify
