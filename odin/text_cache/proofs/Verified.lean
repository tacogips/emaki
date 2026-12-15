/-
  odin/text_cache proofs.

  Mathematical statements about the arithmetic and ownership decisions of the
  store. No admits, no sorry, no new axioms. Whether the Odin helpers
  (`admission_fits`, `is_recent`, `succ_checked`, `pow2_at_least`,
  `native_estimate`) compute these functions is an empirical question answered
  by the exact-arithmetic tests in cache_test.odin; allocator behaviour, native
  lifetimes and Unicode shaping are not claimed here.
-/

namespace Emaki.TextCache

/-- The largest u64. -/
def U64MAX : Nat := 18446744073709551615

/-! ## Contract 3: admission arithmetic -/

/-- The guarded decision of `admission_fits` over naturals. Every subtraction
    is guarded by the preceding conjunct, so no fixed-width step can wrap. -/
def fits (R F B C D : Nat) : Prop :=
  F ≤ R ∧ R ≤ B ∧ C ≤ B - (R - F) ∧ D ≤ (B - (R - F)) - C

/-- With `F ≤ R ≤ B`, the guarded test is exactly `R - F + C + D ≤ B`. -/
theorem fits_iff (R F B C D : Nat) (hFR : F ≤ R) (hRB : R ≤ B) :
    fits R F B C D ↔ R - F + C + D ≤ B := by
  unfold fits
  constructor
  · intro h
    obtain ⟨_, _, h3, h4⟩ := h
    omega
  · intro h
    refine ⟨hFR, hRB, ?_, ?_⟩ <;> omega

/-- A rejected precondition never admits. -/
theorem fits_requires_preconditions (R F B C D : Nat) (h : fits R F B C D) : F ≤ R ∧ R ≤ B := by
  exact ⟨h.1, h.2.1⟩

/-- No intermediate value of the guarded evaluation exceeds its inputs, so with
    u64 inputs no step can overflow: `R - F` and `B - (R - F)` are at most `R`
    and `B`, and the remaining room after charging `C` is at most `B`. -/
theorem guard_no_overflow (R F B C : Nat) (hB : B ≤ U64MAX) (hFR : F ≤ R) (hRB : R ≤ B) :
    R - F ≤ U64MAX ∧ B - (R - F) ≤ U64MAX ∧ (B - (R - F)) - C ≤ U64MAX := by
  unfold U64MAX at *
  refine ⟨?_, ?_, ?_⟩ <;> omega

/-- Admission never leaves the retained charge above the budget:
    the final charge `R - F + C + D` is at most `B`. -/
theorem admitted_charge_within_budget (R F B C D : Nat) (hFR : F ≤ R) (hRB : R ≤ B)
    (h : fits R F B C D) : R - F + C + D ≤ B :=
  (fits_iff R F B C D hFR hRB).mp h

/-- The index delta is never negative: capacity only grows during a trial
    (`cap2 = max cap ...`), so `cap2 * 8 - cap * 8 + cap * 8 = cap2 * 8`. -/
theorem delta_exact (cap cap2 : Nat) (h : cap ≤ cap2) :
    (cap2 * 8 - cap * 8) + cap * 8 = cap2 * 8 := by
  omega

/-- Checked addition below u64. -/
def addChecked (a b : Nat) : Option Nat :=
  if b ≤ U64MAX - a then some (a + b) else none

theorem addChecked_spec (a b s : Nat) (ha : a ≤ U64MAX) (h : addChecked a b = some s) :
    s = a + b ∧ s ≤ U64MAX := by
  unfold addChecked at h
  split at h
  · rename_i hb
    simp at h
    subst h
    unfold U64MAX at *
    omega
  · simp at h

theorem addChecked_none (a b : Nat) (ha : a ≤ U64MAX) (h : addChecked a b = none) :
    U64MAX < a + b := by
  unfold addChecked at h
  split at h
  · simp at h
  · rename_i hb
    unfold U64MAX at *
    omega

/-- Checked multiplication by a constant coefficient. -/
def mulChecked (k n : Nat) : Option Nat :=
  if k = 0 then some 0 else if n ≤ U64MAX / k then some (k * n) else none

theorem mulChecked_spec (k n s : Nat) (h : mulChecked k n = some s) :
    s = k * n ∧ s ≤ U64MAX := by
  unfold mulChecked at h
  split at h
  · rename_i hk
    simp at h
    subst h
    subst hk
    simp
  · rename_i hk
    split at h
    · rename_i hn
      simp at h
      subst h
      refine ⟨rfl, ?_⟩
      have := Nat.mul_div_le U64MAX k
      have h2 : k * n ≤ k * (U64MAX / k) := Nat.mul_le_mul_left k hn
      omega
    · simp at h

/-! ## Contracts 5 and 6: clocks and age -/

/-- Checked successor below a ceiling (epoch, ticket serial, pins, ids, edges). -/
def succChecked (v lim : Nat) : Option Nat :=
  if lim ≤ v then none else some (v + 1)

theorem succChecked_spec (v lim s : Nat) (h : succChecked v lim = some s) :
    s = v + 1 ∧ s ≤ lim := by
  unfold succChecked at h
  split at h
  · simp at h
  · rename_i hn
    simp at h
    omega

/-- The successor never wraps: at the ceiling it refuses. -/
theorem succChecked_at_ceiling (v lim : Nat) (h : lim ≤ v) : succChecked v lim = none := by
  unfold succChecked
  simp [h]

/-- Repeated successors from any start stay at or below the ceiling. -/
theorem succChecked_bounded (v lim s : Nat)
    (h : succChecked v lim = some s) : s ≤ lim :=
  (succChecked_spec v lim s h).2

/-- `is_recent` by ordered subtraction. -/
def isRecent (epoch last : Nat) : Prop :=
  last ≤ epoch ∧ epoch - last ≤ 2

/-- Age two is recent, age three is stale, and a future epoch is never recent. -/
theorem recent_iff (epoch last : Nat) : isRecent epoch last ↔ last ≤ epoch ∧ epoch ≤ last + 2 := by
  unfold isRecent
  constructor <;> intro h <;> omega

theorem stale_at_age_three (last : Nat) : ¬ isRecent (last + 3) last := by
  unfold isRecent
  omega

theorem recent_at_age_two (last : Nat) : isRecent (last + 2) last := by
  unfold isRecent
  omega

/-! ## Contract 6: progress inside a strictly increasing lattice -/

/-- One wrap step over a strictly increasing lattice `lat`. `start = lat i` is
    a stop, `j` indexes the greatest stop at or before the suggested end, and
    a floor that does not advance is replaced by the next stop. -/
def nextStop (lat : Nat → Nat) (i j : Nat) : Nat :=
  if lat i < lat j then lat j else lat (i + 1)

theorem nextStop_progress (lat : Nat → Nat) (hmono : ∀ n, lat n < lat (n + 1)) (i j : Nat) :
    lat i < nextStop lat i j := by
  unfold nextStop
  split
  · assumption
  · exact hmono i

/-! ## Contracts 1 and 2: identity and ownership -/

/-- Key equality is equality of the ordered components. -/
structure Key where
  size : Nat
  runs : List Nat
  deriving DecidableEq

theorem key_eq_iff (a b : Key) : (a.size = b.size ∧ a.runs = b.runs) ↔ a = b := by
  cases a
  cases b
  simp

/-- Number of edges to parent `p` among the parent pointers of the child set. -/
def edgesTo (p : Nat) : List Nat → Nat
  | [] => 0
  | q :: qs => (if q = p then 1 else 0) + edgesTo p qs

/-- Remove one child pointer. -/
def removeOne (p : Nat) : List Nat → List Nat
  | [] => []
  | q :: qs => if q = p then qs else q :: removeOne p qs

/-- A live child keeps at least one edge on its parent, even when both are
    retired and the parent has no direct pin. -/
theorem parent_edge_of_child (p : Nat) : ∀ (ps : List Nat), p ∈ ps → 0 < edgesTo p ps
  | [], h => by cases h
  | q :: qs, h => by
    by_cases hq : q = p
    · simp [edgesTo, hq]; omega
    · have hp : p ∈ qs := by
        rcases List.mem_cons.mp h with h1 | h2
        · exact absurd h1.symm hq
        · exact h2
      have ih := parent_edge_of_child p qs hp
      simp [edgesTo, hq]
      exact ih

/-- Removing one child removes exactly one edge of its parent. -/
theorem remove_child_one_edge (p : Nat) : ∀ (ps : List Nat), p ∈ ps →
    edgesTo p (removeOne p ps) + 1 = edgesTo p ps
  | [], h => by cases h
  | q :: qs, h => by
    by_cases hq : q = p
    · simp [removeOne, edgesTo, hq, Nat.add_comm]
    · have hp : p ∈ qs := by
        rcases List.mem_cons.mp h with h1 | h2
        · exact absurd h1.symm hq
        · exact h2
      have ih := remove_child_one_edge p qs hp
      simp [removeOne, edgesTo, hq]
      exact ih

/-- Removing a child of `p` leaves the edge count of every other parent. -/
theorem remove_child_other_edges (p r : Nat) (hr : r ≠ p) :
    ∀ (ps : List Nat), edgesTo r (removeOne p ps) = edgesTo r ps
  | [] => by simp [removeOne]
  | q :: qs => by
    by_cases hq : q = p
    · subst q
      simp [removeOne, edgesTo, Ne.symm hr]
    · have ih := remove_child_other_edges p r hr qs
      simp [removeOne, edgesTo, hq, ih]

/-- A shape may be reclaimed only when it is retired, has no pins and no edges. -/
def reclaimable (pins edges : Nat) (visible : Bool) : Prop :=
  pins = 0 ∧ edges = 0 ∧ visible = false

/-- Transitive parent protection: if `p` is the parent pointer of a child, the
    parent is not reclaimable, whatever its own pins and visibility. -/
theorem pinned_child_blocks_parent_reclaim (p : Nat) (ps : List Nat) (hmem : p ∈ ps)
    (pins : Nat) (visible : Bool) : ¬ reclaimable pins (edgesTo p ps) visible := by
  intro h
  have := parent_edge_of_child p ps hmem
  unfold reclaimable at h
  omega

/-- Incoming references are active tickets plus live child edges; a node with
    none is unreachable and may be deleted. -/
def incoming (pins edges : Nat) : Nat := pins + edges

theorem zero_incoming_iff (pins edges : Nat) : incoming pins edges = 0 ↔ pins = 0 ∧ edges = 0 := by
  unfold incoming
  omega

/-! ## Contract 3: accounting of unique allocations -/

/-- Sum of the complete charges of live nodes. -/
def sumL : List Nat → Nat
  | [] => 0
  | c :: cs => c + sumL cs

/-- Every node's charge is part of the retained sum, so reclaiming it cannot
    underflow. -/
theorem charge_le_sum (c : Nat) : ∀ (cs : List Nat), c ∈ cs → c ≤ sumL cs
  | [], h => by cases h
  | d :: ds, h => by
    rcases List.mem_cons.mp h with h1 | h2
    · subst h1
      simp [sumL]
    · have ih := charge_le_sum c ds h2
      simp [sumL]
      omega

/-- Reclaiming one node subtracts its charge exactly once. -/
theorem reclaim_subtracts_once (c : Nat) : ∀ (cs : List Nat), c ∈ cs →
    sumL (removeOne c cs) + c = sumL cs
  | [], h => by cases h
  | d :: ds, h => by
    by_cases hd : d = c
    · simp [removeOne, sumL, hd, Nat.add_comm]
    · have hc : c ∈ ds := by
        rcases List.mem_cons.mp h with h1 | h2
        · exact absurd h1.symm hd
        · exact h2
      have ih := reclaim_subtracts_once c ds hc
      simp [removeOne, sumL, hd]
      omega

/-- Removing a node leaves every other identity available for later eviction. -/
theorem keep_other (v w : Nat) (hne : w ≠ v) : ∀ xs, w ∈ xs → w ∈ removeOne v xs
  | [], h => by cases h
  | x :: xs, h => by
    by_cases hx : x = v
    · subst x
      simpa [removeOne, hne] using h
    · simp only [removeOne, ite_eq_right hx, List.mem_cons]
      exact (List.mem_cons.mp h).imp_right (keep_other v w hne xs)

/-- Erasing a live identity debits its charge, including when charges coincide. -/
theorem debit (cost : Nat → Nat) (v : Nat) : ∀ xs, v ∈ xs →
    sumL ((removeOne v xs).map cost) + cost v = sumL (xs.map cost)
  | [], h => by cases h
  | x :: xs, h => by
    by_cases hx : x = v
    · subst x
      simp [removeOne, sumL, Nat.add_comm]
    · have hv : v ∈ xs := (List.mem_cons.mp h).resolve_left (Ne.symm hx)
      have ih := debit cost v xs hv
      simp [removeOne, hx, sumL]
      omega

/-- Victims are distinct node identities, not distinct byte sizes. Each
    victim must still be present when its turn comes. -/
theorem freed_le_retained (cost : Nat → Nat) (victims live : List Nat)
    (hsub : ∀ v, v ∈ victims → v ∈ live) (hdistinct : victims.Nodup) :
    sumL (victims.map cost) ≤ sumL (live.map cost) := by
  induction victims generalizing live with
  | nil => simp [sumL]
  | cons v vs ih =>
    obtain ⟨fresh, rest⟩ := List.nodup_cons.mp hdistinct
    have hdebit := debit cost v live (hsub v (by simp))
    have sub : ∀ w, w ∈ vs → w ∈ removeOne v live := by
      intro w hw
      have hne : w ≠ v := by
        intro e
        exact fresh (e ▸ hw)
      exact keep_other v w hne live (hsub w (List.mem_cons_of_mem v hw))
    have htail := ih (removeOne v live) sub rest
    simp only [List.map_cons, sumL]
    omega

end Emaki.TextCache
